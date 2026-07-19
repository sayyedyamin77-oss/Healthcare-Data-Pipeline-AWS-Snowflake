# Healthcare Claims & Patient Analytics Platform
## Implementation Guide — Run This On Your Own AWS + Snowflake Setup

## Prerequisites
- AWS CLI configured (`aws configure`) — same account you used for your finance project is fine
- Snowflake account with `ACCOUNTADMIN` access (trial account works: signup.snowflake.com)
- Python 3.8+, `pip install faker`
- SnowSQL or Snowsight web UI to run `.sql` files

---

## Step-by-Step Sequence

### Step 1 — Generate the data
```bash
cd healthcare_project
python3 generate_healthcare_data.py
```
This creates `output/patients.csv`, `output/providers.csv`, `output/admissions.csv`,
`output/claims.json`, `output/lab_results.csv`. Already tested — works out of the box.

### Step 2 — Edit your bucket name
Open `01_aws_setup.sh` and `02_snowflake_setup_phase2_3.sql`.
Replace `healthcare-raw-zone-yamin01` everywhere with **your own globally unique bucket name**
(S3 bucket names are unique across ALL AWS accounts worldwide, not just yours).

### Step 3 — Run AWS setup
```bash
chmod +x 01_aws_setup.sh
./01_aws_setup.sh
```
This creates the bucket, folder structure, IAM role (with a placeholder trust policy),
attaches S3 permissions, and uploads your generated files. **Copy the IAM Role ARN
it prints at the end** — you need it in Step 4.

### Step 4 — Create the Storage Integration in Snowflake
Open `02_snowflake_setup_phase2_3.sql` in Snowsight. Before running the
`CREATE STORAGE INTEGRATION` statement, replace `<YOUR_AWS_ACCOUNT_ID>` in the
`STORAGE_AWS_ROLE_ARN` value with your real AWS account ID (from Step 3's output).

Run the `CREATE STORAGE INTEGRATION` and then `DESC INTEGRATION healthcare_s3_int;`.
From the output, copy:
- `STORAGE_AWS_IAM_USER_ARN` → paste into `aws_iam_trust_policy.json` → `Principal.AWS`
- `STORAGE_AWS_EXTERNAL_ID` → paste into `aws_iam_trust_policy.json` → `Condition.sts:ExternalId`

**This is the exact step where the angle-bracket JSON formatting mistake happened
on your finance project — double check there are no `<` `>` characters left in the
final JSON, only the real copied values.**

Then update the trust policy in AWS:
```bash
aws iam update-assume-role-policy \
  --role-name snowflake_healthcare_role \
  --policy-document file://aws_iam_trust_policy.json
```

### Step 5 — Run the rest of Phase 2/3 SQL
Continue running the rest of `02_snowflake_setup_phase2_3.sql` top to bottom:
file formats → stages → `LIST @STG_PATIENTS` (confirm you can see your files) →
RAW tables → pipes → manual first `COPY INTO` to test the whole chain works.

### Step 6 — Wire up S3 Event Notifications (for auto-ingest)
This is what makes new files auto-load without you manually running COPY INTO.
1. Run `SHOW PIPES IN SCHEMA RAW;` in Snowflake — copy the `notification_channel`
   value for each pipe (it's an SQS queue ARN Snowflake manages for you).
2. In AWS Console → S3 → your bucket → **Properties → Event notifications → Create**.
3. Create one event notification per prefix (`patients/`, `claims/`, etc.), event
   type = `All object create events`, destination = SQS queue, paste the matching
   `notification_channel` ARN.
4. Test: upload a new file to any prefix, wait ~1 minute, then
   `SELECT COUNT(*) FROM RAW.PATIENTS;` — count should increase without you
   running anything manually.

### Step 7 — Streams, Tasks, SCD2
Run `03_snowflake_streams_scd2.sql` top to bottom. This creates the CDC streams,
the SCD2 stored procedure for `dim_patient`, the claims-flattening procedure, and
the scheduled Tasks. Use the `EXECUTE TASK` lines to test immediately instead of
waiting 5 minutes.

### Step 8 — Security & RBAC
Run `04_snowflake_security_rbac.sql`. Note: the `ALTER TABLE ... SET MASKING POLICY`
and `ADD ROW ACCESS POLICY` lines are commented out here because those tables
don't exist yet — they get applied for real at the end of the next file.

### Step 9 — MART + Anomaly Detection
Run `05_snowflake_mart_anomaly.sql`. This builds the star schema, applies masking/
row-access policies, and runs the 3 fraud/anomaly detection rules. End of this file
has ready-to-use business summary queries — screenshot these results for your resume/
portfolio README.

### Step 10 — (Optional) Streamlit Dashboard
Once Step 9 works, tell me and I'll build the Streamlit app on top of `MART.FACT_CLAIMS`
— same pattern as your NL2SQL project, just pointed at this new database.

---

## Troubleshooting Checklist
| Symptom | Likely Cause |
|---|---|
| `LIST @STG_PATIENTS` returns nothing | Storage integration ARN/External ID not updated in AWS trust policy yet, or bucket name mismatch |
| Snowpipe not auto-loading new files | S3 event notification not pointed at the right SQS ARN, or wrong prefix |
| `COPY INTO` errors on claims.json | Check `JSON_FORMAT` has `STRIP_OUTER_ARRAY = FALSE` since the file is NDJSON, not a single JSON array |
| Task shows `SKIPPED` in history | Normal — means the stream had no new data at that scheduled time, this is expected/desired behavior |
| Masking policy shows unmasked to everyone | You're likely still on `ACCOUNTADMIN` role which is intentionally in the "see everything" list — switch to `ANALYST_ROLE` to verify masking |

---

## What to Say in the Interview (quick recap)
See the earlier blueprint doc for the full STAR pitch. Short version: this is a
self-built portfolio project (synthetic data) demonstrating Snowpipe ingestion,
Streams/Tasks CDC, SCD2, Dynamic Data Masking, Row Access Policies, and clustering —
built separately from your production financial-services experience at TCS.
