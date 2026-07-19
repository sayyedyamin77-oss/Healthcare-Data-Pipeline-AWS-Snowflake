# 🏥 End-to-End Healthcare Data Pipeline (AWS + Snowflake)

This project implements a robust, enterprise-grade healthcare data pipeline that automates data generation, cloud ingestion, schema management, dynamic data tracking (SCD Type 2), and data-mart level anomaly detection.

## 🛠️ Architecture Overview
1. **Data Generation:** Python script generates synthetic healthcare datasets (Patients, Providers, Claims, etc.).
2. **Cloud Storage (Data Lake):** AWS S3 raw zones.
3. **Data Ingestion & Warehousing:** Snowflake (External Stages & CSV/JSON File Formats).
4. **Automation & CDC:** Snowflake Streams and Scheduled Tasks to handle Slowing Changing Dimensions (SCD Type 2).
5. **Security:** Role-Based Access Control (RBAC) with data masking.
6. **Analytics & Fraud Detection:** Analytical Data Marts for anomaly detection.

## 📂 Project Structure
* `generate_healthcare_data.py` - Python script for fake healthcare data generation.
* `01_aws_setup.sh` - Bash script for AWS S3 bucket and foundational structure.
* `02_snowflake_setup_phase2_3.sql` - Database initialization and data loading script.
* `03_snowflake_streams_scd2.sql` - Setup for capturing real-time delta changes (SCD2).
* `04_snowflake_security_rbac.sql` - Implementing secure access and data masking roles.
* `05_snowflake_mart_anomaly.sql` - Analytical layer for hospital fraud and data anomalies.

## 🚀 How to Run
1. Run the Python script to generate the synthetic data.
2. Configure your AWS CLI and run the commands to upload the files to S3.
3. Open Snowflake Web Interface (Snowsight) and execute the SQL scripts in chronological order (02 to 05).