-- =====================================================================
-- PHASE 6: Security & Compliance
-- Run as ACCOUNTADMIN (masking policies + role grants need elevated rights)
-- =====================================================================
USE ROLE ACCOUNTADMIN;
USE DATABASE HEALTHCARE_DB;

-- ---------------------------------------------------------------------
-- 6a. Role hierarchy (RBAC) - do this first so policies below can
-- reference these roles
-- ---------------------------------------------------------------------
CREATE ROLE IF NOT EXISTS DATA_ENGINEER_ROLE;   -- builds/maintains the pipeline
CREATE ROLE IF NOT EXISTS ANALYST_ROLE;         -- runs BI queries, sees MASKED PII
CREATE ROLE IF NOT EXISTS COMPLIANCE_ROLE;      -- audit team, sees UNMASKED PII

-- Standard Snowflake role hierarchy: tie custom roles under SYSADMIN
GRANT ROLE DATA_ENGINEER_ROLE TO ROLE SYSADMIN;
GRANT ROLE ANALYST_ROLE       TO ROLE SYSADMIN;
GRANT ROLE COMPLIANCE_ROLE    TO ROLE SYSADMIN;

GRANT USAGE ON WAREHOUSE HEALTHCARE_WH TO ROLE DATA_ENGINEER_ROLE;
GRANT USAGE ON WAREHOUSE HEALTHCARE_WH TO ROLE ANALYST_ROLE;
GRANT USAGE ON WAREHOUSE HEALTHCARE_WH TO ROLE COMPLIANCE_ROLE;

GRANT USAGE ON DATABASE HEALTHCARE_DB TO ROLE DATA_ENGINEER_ROLE;
GRANT USAGE ON DATABASE HEALTHCARE_DB TO ROLE ANALYST_ROLE;
GRANT USAGE ON DATABASE HEALTHCARE_DB TO ROLE COMPLIANCE_ROLE;

GRANT ALL ON SCHEMA HEALTHCARE_DB.RAW      TO ROLE DATA_ENGINEER_ROLE;
GRANT ALL ON SCHEMA HEALTHCARE_DB.REFINED  TO ROLE DATA_ENGINEER_ROLE;
GRANT ALL ON SCHEMA HEALTHCARE_DB.MART     TO ROLE DATA_ENGINEER_ROLE;

GRANT USAGE ON SCHEMA HEALTHCARE_DB.MART TO ROLE ANALYST_ROLE;
GRANT SELECT ON ALL TABLES IN SCHEMA HEALTHCARE_DB.MART TO ROLE ANALYST_ROLE;
GRANT SELECT ON FUTURE TABLES IN SCHEMA HEALTHCARE_DB.MART TO ROLE ANALYST_ROLE;

GRANT USAGE ON SCHEMA HEALTHCARE_DB.MART TO ROLE COMPLIANCE_ROLE;
GRANT SELECT ON ALL TABLES IN SCHEMA HEALTHCARE_DB.MART TO ROLE COMPLIANCE_ROLE;
GRANT SELECT ON FUTURE TABLES IN SCHEMA HEALTHCARE_DB.MART TO ROLE COMPLIANCE_ROLE;

-- Now assign these roles to actual Snowflake users, e.g.:
-- GRANT ROLE ANALYST_ROLE TO USER your_analyst_username;

-- ---------------------------------------------------------------------
-- 6b. Dynamic Data Masking - PII columns masked for everyone except
-- COMPLIANCE_ROLE
-- ---------------------------------------------------------------------
USE SCHEMA HEALTHCARE_DB.MART;

CREATE OR REPLACE MASKING POLICY ssn_mask AS (val STRING) RETURNS STRING ->
  CASE
    WHEN CURRENT_ROLE() IN ('COMPLIANCE_ROLE', 'ACCOUNTADMIN') THEN val
    ELSE 'XXX-XX-' || RIGHT(val, 4)
  END;

CREATE OR REPLACE MASKING POLICY name_mask AS (val STRING) RETURNS STRING ->
  CASE
    WHEN CURRENT_ROLE() IN ('COMPLIANCE_ROLE', 'ACCOUNTADMIN') THEN val
    ELSE LEFT(val, 1) || '***'
  END;

CREATE OR REPLACE MASKING POLICY dob_mask AS (val DATE) RETURNS DATE ->
  CASE
    WHEN CURRENT_ROLE() IN ('COMPLIANCE_ROLE', 'ACCOUNTADMIN') THEN val
    ELSE DATE_FROM_PARTS(YEAR(val), 1, 1)   -- keep only birth YEAR for analysts
  END;

-- Apply policies (run this AFTER dim_patient_mart / fact tables exist - see Phase 8 file)
-- ALTER TABLE MART.DIM_PATIENT MODIFY COLUMN ssn SET MASKING POLICY ssn_mask;
-- ALTER TABLE MART.DIM_PATIENT MODIFY COLUMN first_name SET MASKING POLICY name_mask;
-- ALTER TABLE MART.DIM_PATIENT MODIFY COLUMN last_name SET MASKING POLICY name_mask;
-- ALTER TABLE MART.DIM_PATIENT MODIFY COLUMN dob SET MASKING POLICY dob_mask;

-- ---------------------------------------------------------------------
-- 6c. Row Access Policy - hospital-level data isolation
-- An analyst tagged to HOSP_A should not see HOSP_B/HOSP_C patient rows
-- ---------------------------------------------------------------------
CREATE OR REPLACE ROW ACCESS POLICY hospital_branch_policy
  AS (hospital_id STRING) RETURNS BOOLEAN ->
  CURRENT_ROLE() IN ('COMPLIANCE_ROLE', 'ACCOUNTADMIN', 'DATA_ENGINEER_ROLE')
  OR EXISTS (
    SELECT 1 FROM HEALTHCARE_DB.REFINED.ANALYST_HOSPITAL_MAP m
    WHERE m.snowflake_role = CURRENT_ROLE()
      AND m.hospital_id = hospital_id
  );

-- Supporting mapping table: which analyst role can see which hospital
CREATE TABLE IF NOT EXISTS HEALTHCARE_DB.REFINED.ANALYST_HOSPITAL_MAP (
  snowflake_role STRING,
  hospital_id    STRING
);
-- Example: INSERT INTO ... VALUES ('ANALYST_ROLE_HOSP_A', 'HOSP_A');

-- Apply (again, run after MART fact/dim tables exist):
-- ALTER TABLE MART.FACT_CLAIMS ADD ROW ACCESS POLICY hospital_branch_policy ON (hospital_id);

-- ---------------------------------------------------------------------
-- 6d. Resource Monitor - admin-relevant cost control
-- ---------------------------------------------------------------------
CREATE OR REPLACE RESOURCE MONITOR healthcare_monthly_monitor
  WITH CREDIT_QUOTA = 50
  FREQUENCY = MONTHLY
  START_TIMESTAMP = IMMEDIATELY
  TRIGGERS
    ON 75 PERCENT DO NOTIFY
    ON 90 PERCENT DO NOTIFY
    ON 100 PERCENT DO SUSPEND;

ALTER WAREHOUSE HEALTHCARE_WH SET RESOURCE_MONITOR = healthcare_monthly_monitor;

-- ---------------------------------------------------------------------
-- 6e. Verify masking works - run these AS DIFFERENT ROLES to see the difference
-- ---------------------------------------------------------------------
-- USE ROLE ANALYST_ROLE;
-- SELECT ssn, first_name, dob FROM MART.DIM_PATIENT LIMIT 5;   -- masked
-- USE ROLE COMPLIANCE_ROLE;
-- SELECT ssn, first_name, dob FROM MART.DIM_PATIENT LIMIT 5;   -- unmasked
