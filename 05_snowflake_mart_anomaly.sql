-- =====================================================================
-- PHASE 8: MART layer - star schema (facts + dimensions)
-- =====================================================================
USE ROLE SYSADMIN;
USE DATABASE HEALTHCARE_DB;
USE SCHEMA MART;

CREATE OR REPLACE TABLE MART.DIM_PATIENT AS
SELECT * FROM REFINED.DIM_PATIENT WHERE is_current = TRUE;

CREATE OR REPLACE TABLE MART.DIM_PROVIDER AS
SELECT * FROM RAW.PROVIDERS;

CREATE OR REPLACE TABLE MART.DIM_DIAGNOSIS (
  diagnosis_code STRING,
  diagnosis_desc STRING
);
INSERT INTO MART.DIM_DIAGNOSIS
SELECT DISTINCT diagnosis_code, diagnosis_desc FROM RAW.ADMISSIONS;

-- Fact table: grain = 1 row per claim
CREATE OR REPLACE TABLE MART.FACT_CLAIMS (
  claim_id          STRING,
  patient_id        STRING,
  provider_id       STRING,
  admission_id      STRING,
  hospital_id       STRING,
  billed_amount     FLOAT,
  approved_amount   FLOAT,
  claim_status      STRING,
  submit_date       TIMESTAMP_NTZ,
  decision_date     TIMESTAMP_NTZ,
  turnaround_days   NUMBER,
  diagnosis_code    STRING,
  is_flagged        BOOLEAN DEFAULT FALSE,
  flag_reason       STRING
)
CLUSTER BY (submit_date, hospital_id);
-- Why cluster on (submit_date, hospital_id)? Because the two most common
-- BI filters will be "this month's claims" and "for hospital X" - clustering
-- keeps matching rows physically co-located so Snowflake prunes micro-partitions
-- instead of scanning the whole table.

INSERT INTO MART.FACT_CLAIMS
  (claim_id, patient_id, provider_id, admission_id, hospital_id,
   billed_amount, approved_amount, claim_status, submit_date, decision_date,
   turnaround_days, diagnosis_code)
SELECT
  c.claim_id, c.patient_id, c.provider_id, c.admission_id,
  COALESCE(p.hospital_id, pr.hospital_id) AS hospital_id,
  c.billed_amount, c.approved_amount, c.claim_status,
  c.submit_date, c.decision_date,
  DATEDIFF('day', c.submit_date, c.decision_date) AS turnaround_days,
  c.diagnosis_code
FROM REFINED.CLAIMS c
LEFT JOIN MART.DIM_PATIENT p ON c.patient_id = p.patient_id
LEFT JOIN RAW.PROVIDERS pr ON c.provider_id = pr.provider_id;

CREATE OR REPLACE TABLE MART.FACT_ADMISSIONS (
  admission_id      STRING,
  patient_id        STRING,
  hospital_id       STRING,
  admit_date        TIMESTAMP_NTZ,
  discharge_date    TIMESTAMP_NTZ,
  length_of_stay    NUMBER,
  diagnosis_code    STRING
)
CLUSTER BY (admit_date, hospital_id);

INSERT INTO MART.FACT_ADMISSIONS
SELECT
  admission_id, patient_id, hospital_id, admit_date, discharge_date,
  DATEDIFF('day', admit_date, discharge_date) AS length_of_stay,
  diagnosis_code
FROM RAW.ADMISSIONS;

-- Now apply the masking + row access policies from Phase 6:
ALTER TABLE MART.DIM_PATIENT MODIFY COLUMN ssn SET MASKING POLICY ssn_mask;
ALTER TABLE MART.DIM_PATIENT MODIFY COLUMN first_name SET MASKING POLICY name_mask;
ALTER TABLE MART.DIM_PATIENT MODIFY COLUMN last_name SET MASKING POLICY name_mask;
ALTER TABLE MART.DIM_PATIENT MODIFY COLUMN dob SET MASKING POLICY dob_mask;
ALTER TABLE MART.FACT_CLAIMS ADD ROW ACCESS POLICY hospital_branch_policy ON (hospital_id);

-- =====================================================================
-- PHASE 7: Claims Anomaly / Fraud-pattern Flagging
-- =====================================================================

-- Rule 1: billed_amount is a statistical outlier for its diagnosis code
-- (more than 3 standard deviations above the mean -> possible overbilling)
UPDATE MART.FACT_CLAIMS f
SET is_flagged = TRUE, flag_reason = 'BILLED_AMOUNT_OUTLIER'
FROM (
  SELECT diagnosis_code,
         AVG(billed_amount) AS avg_amt,
         STDDEV(billed_amount) AS std_amt
  FROM MART.FACT_CLAIMS
  GROUP BY diagnosis_code
) stats
WHERE f.diagnosis_code = stats.diagnosis_code
  AND f.billed_amount > stats.avg_amt + 3 * stats.std_amt;

-- Rule 2: duplicate claim for the same patient + provider + submit_date
-- (possible double-billing / data entry duplication)
UPDATE MART.FACT_CLAIMS f
SET is_flagged = TRUE,
    flag_reason = CASE WHEN flag_reason IS NULL THEN 'DUPLICATE_CLAIM'
                        ELSE flag_reason || ',DUPLICATE_CLAIM' END
FROM (
  SELECT patient_id, provider_id, submit_date, COUNT(*) AS cnt
  FROM MART.FACT_CLAIMS
  GROUP BY patient_id, provider_id, submit_date
  HAVING COUNT(*) > 1
) dupes
WHERE f.patient_id = dupes.patient_id
  AND f.provider_id = dupes.provider_id
  AND f.submit_date = dupes.submit_date;

-- Rule 3: claim submitted with no matching admission but marked as inpatient-style
-- high billed_amount (>5000) with no admission_id -> data-quality / process gap
UPDATE MART.FACT_CLAIMS
SET is_flagged = TRUE,
    flag_reason = CASE WHEN flag_reason IS NULL THEN 'MISSING_ADMISSION_HIGH_VALUE'
                        ELSE flag_reason || ',MISSING_ADMISSION_HIGH_VALUE' END
WHERE admission_id IS NULL AND billed_amount > 5000;

-- Business-facing summary queries (use these in your dashboard / demo):
SELECT
  COUNT(*) AS total_claims,
  SUM(IFF(is_flagged, 1, 0)) AS flagged_claims,
  ROUND(100.0 * SUM(IFF(is_flagged, 1, 0)) / COUNT(*), 2) AS pct_flagged
FROM MART.FACT_CLAIMS;

SELECT hospital_id,
       ROUND(AVG(turnaround_days), 1) AS avg_turnaround_days,
       COUNT(*) AS total_claims
FROM MART.FACT_CLAIMS
WHERE turnaround_days IS NOT NULL
GROUP BY hospital_id
ORDER BY avg_turnaround_days DESC;

SELECT d.diagnosis_desc,
       COUNT(*) AS admission_count,
       ROUND(AVG(a.length_of_stay), 1) AS avg_length_of_stay
FROM MART.FACT_ADMISSIONS a
JOIN MART.DIM_DIAGNOSIS d ON a.diagnosis_code = d.diagnosis_code
GROUP BY d.diagnosis_desc
ORDER BY admission_count DESC;
