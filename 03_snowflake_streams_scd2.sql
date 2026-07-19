-- =====================================================================
-- PHASE 4: Streams (Change Data Capture on RAW tables)
-- =====================================================================
USE DATABASE HEALTHCARE_DB;
USE SCHEMA RAW;

CREATE OR REPLACE STREAM RAW.PATIENTS_STREAM ON TABLE RAW.PATIENTS;
CREATE OR REPLACE STREAM RAW.CLAIMS_STREAM   ON TABLE RAW.CLAIMS;
CREATE OR REPLACE STREAM RAW.ADMISSIONS_STREAM ON TABLE RAW.ADMISSIONS;

-- A stream only holds "what changed since last time it was consumed" -
-- once a Task reads it (via DML), it resets automatically. This is the
-- core reason Streams+Tasks beat "just re-run a full COPY/SELECT every hour":
-- you only ever process the delta, not the whole table.

-- =====================================================================
-- PHASE 5: REFINED layer - dim_patient with SCD Type 2
-- =====================================================================
USE SCHEMA REFINED;

CREATE OR REPLACE TABLE REFINED.DIM_PATIENT (
  patient_sk       STRING DEFAULT UUID_STRING(),  -- surrogate key
  patient_id       STRING,                         -- natural/business key
  first_name       STRING,
  last_name        STRING,
  dob              DATE,
  ssn              STRING,
  gender           STRING,
  address          STRING,
  insurance_id     STRING,
  hospital_id      STRING,
  start_date       TIMESTAMP_NTZ,
  end_date         TIMESTAMP_NTZ,
  is_current       BOOLEAN
);

-- Stored procedure that does the SCD2 merge logic.
-- Logic: if patient_id already exists AND is_current, and address OR
-- insurance_id changed -> close out the old row (is_current = FALSE,
-- end_date = now) and insert a fresh row as the new "current" version.
-- If patient_id is brand new -> just insert.
CREATE OR REPLACE PROCEDURE REFINED.SP_MERGE_PATIENT_SCD2()
RETURNS STRING
LANGUAGE SQL
AS
$$
BEGIN
  -- Step 1: close out changed records
  UPDATE REFINED.DIM_PATIENT tgt
  SET is_current = FALSE,
      end_date = CURRENT_TIMESTAMP()
  FROM RAW.PATIENTS_STREAM src
  WHERE tgt.patient_id = src.patient_id
    AND tgt.is_current = TRUE
    AND (tgt.address <> src.address OR tgt.insurance_id <> src.insurance_id)
    AND src.METADATA$ACTION = 'INSERT';

  -- Step 2: insert new + changed records as fresh "current" rows
  INSERT INTO REFINED.DIM_PATIENT
    (patient_id, first_name, last_name, dob, ssn, gender, address,
     insurance_id, hospital_id, start_date, end_date, is_current)
  SELECT
    src.patient_id, src.first_name, src.last_name, src.dob, src.ssn,
    src.gender, src.address, src.insurance_id, src.hospital_id,
    CURRENT_TIMESTAMP(), NULL, TRUE
  FROM RAW.PATIENTS_STREAM src
  WHERE src.METADATA$ACTION = 'INSERT'
    AND NOT EXISTS (
      SELECT 1 FROM REFINED.DIM_PATIENT tgt
      WHERE tgt.patient_id = src.patient_id
        AND tgt.is_current = TRUE
        AND tgt.address = src.address
        AND tgt.insurance_id = src.insurance_id
    );

  RETURN 'SCD2 merge complete: ' || SQLROWCOUNT || ' rows affected';
END;
$$;

-- =====================================================================
-- PHASE 5b: REFINED layer - claims (flatten VARIANT to typed columns)
-- =====================================================================
CREATE OR REPLACE TABLE REFINED.CLAIMS (
  claim_id          STRING,
  patient_id        STRING,
  provider_id       STRING,
  admission_id      STRING,
  billed_amount     FLOAT,
  approved_amount   FLOAT,
  claim_status      STRING,
  submit_date       TIMESTAMP_NTZ,
  decision_date     TIMESTAMP_NTZ,
  diagnosis_code    STRING,
  _refined_at       TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

CREATE OR REPLACE PROCEDURE REFINED.SP_REFINE_CLAIMS()
RETURNS STRING
LANGUAGE SQL
AS
$$
BEGIN
  INSERT INTO REFINED.CLAIMS
    (claim_id, patient_id, provider_id, admission_id, billed_amount,
     approved_amount, claim_status, submit_date, decision_date, diagnosis_code)
  SELECT
    raw_data:claim_id::STRING,
    raw_data:patient_id::STRING,
    raw_data:provider_id::STRING,
    raw_data:admission_id::STRING,
    raw_data:billed_amount::FLOAT,
    raw_data:approved_amount::FLOAT,
    raw_data:claim_status::STRING,
    raw_data:submit_date::TIMESTAMP_NTZ,
    raw_data:decision_date::TIMESTAMP_NTZ,
    raw_data:diagnosis_code::STRING
  FROM RAW.CLAIMS_STREAM
  WHERE METADATA$ACTION = 'INSERT';

  RETURN 'Claims refined: ' || SQLROWCOUNT || ' rows';
END;
$$;

-- =====================================================================
-- PHASE 4b: Tasks (orchestration - runs the procedures on a schedule,
-- but ONLY when the stream actually has new data, so idle runs cost nothing)
-- =====================================================================
CREATE OR REPLACE TASK REFINED.TASK_REFINE_PATIENTS
  WAREHOUSE = HEALTHCARE_WH
  SCHEDULE = '5 MINUTE'
  WHEN SYSTEM$STREAM_HAS_DATA('RAW.PATIENTS_STREAM')
AS
  CALL REFINED.SP_MERGE_PATIENT_SCD2();

CREATE OR REPLACE TASK REFINED.TASK_REFINE_CLAIMS
  WAREHOUSE = HEALTHCARE_WH
  SCHEDULE = '5 MINUTE'
  WHEN SYSTEM$STREAM_HAS_DATA('RAW.CLAIMS_STREAM')
AS
  CALL REFINED.SP_REFINE_CLAIMS();

-- Tasks are created SUSPENDED by default - you must explicitly resume them:
ALTER TASK REFINED.TASK_REFINE_PATIENTS RESUME;
ALTER TASK REFINED.TASK_REFINE_CLAIMS RESUME;

-- To test immediately without waiting 5 minutes:
EXECUTE TASK REFINED.TASK_REFINE_PATIENTS;
EXECUTE TASK REFINED.TASK_REFINE_CLAIMS;

-- Check task run history:
SELECT * FROM TABLE(INFORMATION_SCHEMA.TASK_HISTORY())
ORDER BY SCHEDULED_TIME DESC LIMIT 10;

-- Verify SCD2 worked:
SELECT patient_id, address, insurance_id, start_date, end_date, is_current
FROM REFINED.DIM_PATIENT
ORDER BY patient_id LIMIT 10;
