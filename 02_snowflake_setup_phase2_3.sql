-- =====================================================================
-- PHASE 2: Snowflake Foundation (Warehouse, Database, Schemas)
-- Run as ACCOUNTADMIN or SYSADMIN
-- =====================================================================

USE ROLE SYSADMIN;

CREATE WAREHOUSE IF NOT EXISTS HEALTHCARE_WH
  WAREHOUSE_SIZE = 'XSMALL'
  AUTO_SUSPEND = 60
  AUTO_RESUME = TRUE
  INITIALLY_SUSPENDED = TRUE
  COMMENT = 'Warehouse for healthcare claims analytics pipeline';

CREATE DATABASE IF NOT EXISTS HEALTHCARE_DB
  COMMENT = 'Healthcare claims + patient analytics platform';

USE DATABASE HEALTHCARE_DB;
CREATE SCHEMA IF NOT EXISTS RAW;
CREATE SCHEMA IF NOT EXISTS REFINED;
CREATE SCHEMA IF NOT EXISTS MART;

USE WAREHOUSE HEALTHCARE_WH;

-- =====================================================================
-- PHASE 2b: Storage Integration (connects Snowflake to your S3 bucket)
-- Run as ACCOUNTADMIN
-- =====================================================================
USE ROLE ACCOUNTADMIN;

CREATE STORAGE INTEGRATION healthcare_s3_int
  TYPE = EXTERNAL_STAGE
  STORAGE_PROVIDER = 'S3'
  ENABLED = TRUE
  STORAGE_AWS_ROLE_ARN = 'arn:aws:iam::<YOUR_AWS_ACCOUNT_ID>:role/snowflake_healthcare_role'
  STORAGE_ALLOWED_LOCATIONS = ('s3://healthcare-raw-zone-yamin01/');

-- IMPORTANT: this next command reveals values you must copy into your
-- AWS IAM Trust Policy (aws_iam_trust_policy.json) BEFORE this integration
-- will actually work. This is the exact step where you had the angle-bracket
-- mistake last time on the finance project - copy the RAW VALUES only,
-- do not leave any placeholder text in the JSON.
DESC INTEGRATION healthcare_s3_int;
-- Look for these two rows in the output and copy their "property_value":
--   STORAGE_AWS_IAM_USER_ARN   -> put this in trust policy "Principal.AWS"
--   STORAGE_AWS_EXTERNAL_ID    -> put this in trust policy "Condition.sts:ExternalId"
-- Then update the IAM role's trust policy in AWS console/CLI:
--   aws iam update-assume-role-policy --role-name snowflake_healthcare_role \
--       --policy-document file://aws_iam_trust_policy.json

-- =====================================================================
-- PHASE 2c: File Formats
-- =====================================================================
USE ROLE SYSADMIN;
USE SCHEMA HEALTHCARE_DB.RAW;

CREATE OR REPLACE FILE FORMAT CSV_FORMAT
  TYPE = 'CSV'
  FIELD_DELIMITER = ','
  SKIP_HEADER = 1
  FIELD_OPTIONALLY_ENCLOSED_BY = '"'
  NULL_IF = ('', 'NULL');

CREATE OR REPLACE FILE FORMAT JSON_FORMAT
  TYPE = 'JSON'
  STRIP_OUTER_ARRAY = FALSE;  -- our claims.json is NDJSON (one object per line)

-- =====================================================================
-- PHASE 2d: External Stages (one per source folder)
-- =====================================================================
CREATE OR REPLACE STAGE STG_PATIENTS
  URL = 's3://healthcare-raw-zone-yamin01/patients/'
  STORAGE_INTEGRATION = healthcare_s3_int
  FILE_FORMAT = CSV_FORMAT;

CREATE OR REPLACE STAGE STG_PROVIDERS
  URL = 's3://healthcare-raw-zone-yamin01/providers/'
  STORAGE_INTEGRATION = healthcare_s3_int
  FILE_FORMAT = CSV_FORMAT;

CREATE OR REPLACE STAGE STG_ADMISSIONS
  URL = 's3://healthcare-raw-zone-yamin01/admissions/'
  STORAGE_INTEGRATION = healthcare_s3_int
  FILE_FORMAT = CSV_FORMAT;

CREATE OR REPLACE STAGE STG_CLAIMS
  URL = 's3://healthcare-raw-zone-yamin01/claims/'
  STORAGE_INTEGRATION = healthcare_s3_int
  FILE_FORMAT = JSON_FORMAT;

CREATE OR REPLACE STAGE STG_LAB_RESULTS
  URL = 's3://healthcare-raw-zone-yamin01/lab_results/'
  STORAGE_INTEGRATION = healthcare_s3_int
  FILE_FORMAT = CSV_FORMAT;

-- Quick sanity check before moving on - you should see your uploaded files:
LIST @STG_PATIENTS;
LIST @STG_CLAIMS;

-- =====================================================================
-- PHASE 3a: RAW Tables
-- =====================================================================
CREATE OR REPLACE TABLE RAW.PATIENTS (
  patient_id      STRING,
  first_name      STRING,
  last_name       STRING,
  dob             DATE,
  ssn             STRING,
  gender          STRING,
  address         STRING,
  phone           STRING,
  insurance_id    STRING,
  hospital_id     STRING,
  last_updated    TIMESTAMP_NTZ,
  _loaded_at      TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

CREATE OR REPLACE TABLE RAW.PROVIDERS (
  provider_id     STRING,
  provider_name   STRING,
  specialty       STRING,
  hospital_id     STRING,
  _loaded_at      TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

CREATE OR REPLACE TABLE RAW.ADMISSIONS (
  admission_id     STRING,
  patient_id       STRING,
  hospital_id      STRING,
  admit_date       TIMESTAMP_NTZ,
  discharge_date   TIMESTAMP_NTZ,
  diagnosis_code   STRING,
  diagnosis_desc   STRING,
  _loaded_at       TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

-- Claims stays as VARIANT (raw JSON) in RAW layer - this is standard practice:
-- never force-fit semi-structured source data into rigid columns until REFINED.
CREATE OR REPLACE TABLE RAW.CLAIMS (
  raw_data      VARIANT,
  _loaded_at    TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

CREATE OR REPLACE TABLE RAW.LAB_RESULTS (
  lab_id         STRING,
  patient_id     STRING,
  test_code      STRING,
  test_name      STRING,
  result_value   FLOAT,
  unit           STRING,
  result_date    TIMESTAMP_NTZ,
  _loaded_at     TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

-- =====================================================================
-- PHASE 3b: Snowpipe (auto-ingest from S3)
-- =====================================================================
CREATE OR REPLACE PIPE RAW.PIPE_PATIENTS
  AUTO_INGEST = TRUE
AS
  COPY INTO RAW.PATIENTS (patient_id, first_name, last_name, dob, ssn, gender,
                           address, phone, insurance_id, hospital_id, last_updated)
  FROM @STG_PATIENTS
  FILE_FORMAT = CSV_FORMAT;

CREATE OR REPLACE PIPE RAW.PIPE_PROVIDERS
  AUTO_INGEST = TRUE
AS
  COPY INTO RAW.PROVIDERS (provider_id, provider_name, specialty, hospital_id)
  FROM @STG_PROVIDERS
  FILE_FORMAT = CSV_FORMAT;

CREATE OR REPLACE PIPE RAW.PIPE_ADMISSIONS
  AUTO_INGEST = TRUE
AS
  COPY INTO RAW.ADMISSIONS (admission_id, patient_id, hospital_id, admit_date,
                             discharge_date, diagnosis_code, diagnosis_desc)
  FROM @STG_ADMISSIONS
  FILE_FORMAT = CSV_FORMAT;

CREATE OR REPLACE PIPE RAW.PIPE_CLAIMS
  AUTO_INGEST = TRUE
AS
  COPY INTO RAW.CLAIMS (raw_data)
  FROM @STG_CLAIMS
  FILE_FORMAT = JSON_FORMAT;

CREATE OR REPLACE PIPE RAW.PIPE_LAB_RESULTS
  AUTO_INGEST = TRUE
AS
  COPY INTO RAW.LAB_RESULTS (lab_id, patient_id, test_code, test_name,
                              result_value, unit, result_date)
  FROM @STG_LAB_RESULTS
  FILE_FORMAT = CSV_FORMAT;

-- Get the SQS ARN for each pipe - you need this to set up S3 Event Notifications
-- (see README Step 6). All 5 pipes can share ONE S3 event notification if they're
-- in the same bucket with different prefixes - just add all 5 SQS ARNs, OR simpler:
-- point the bucket's event notification at each pipe's specific prefix separately.
SHOW PIPES IN SCHEMA RAW;
-- Copy the "notification_channel" column value for each pipe - that's the SQS ARN.

-- =====================================================================
-- MANUAL FIRST LOAD (don't wait for auto-ingest while testing)
-- Run this once after files are uploaded to confirm the pipeline works end to end
-- =====================================================================
COPY INTO RAW.PATIENTS (patient_id, first_name, last_name, dob, ssn, gender,
                         address, phone, insurance_id, hospital_id, last_updated)
FROM @STG_PATIENTS FILE_FORMAT = CSV_FORMAT;

COPY INTO RAW.CLAIMS (raw_data)
FROM @STG_CLAIMS FILE_FORMAT = JSON_FORMAT;

-- Verify:
SELECT COUNT(*) FROM RAW.PATIENTS;
SELECT COUNT(*) FROM RAW.CLAIMS;
SELECT raw_data:claim_id::STRING, raw_data:billed_amount::FLOAT
FROM RAW.CLAIMS LIMIT 5;
