"""
Healthcare Claims & Patient Analytics Platform
Phase 1: Synthetic Data Generator

Generates 4 realistic (but 100% FAKE) datasets that simulate hospital/insurance
source systems:
  - patients.csv       (from EHR system)
  - admissions.csv     (from EHR system)
  - claims.json        (from claims/insurance system - JSON because real claims
                        systems usually export nested/semi-structured data)
  - lab_results.csv    (from lab system)

Run:
    python3 generate_healthcare_data.py

Output goes into ./output/ folder, ready to be uploaded to S3.
"""

import csv
import json
import os
import random
from datetime import datetime, timedelta

from faker import Faker

fake = Faker()
Faker.seed(42)      # reproducible fake data
random.seed(42)

OUTPUT_DIR = "output"
NUM_PATIENTS = 5000
NUM_PROVIDERS = 50
NUM_ADMISSIONS = 8000
NUM_CLAIMS = 12000
NUM_LAB_RESULTS = 15000

ICD10_CODES = [
    ("E11.9", "Type 2 diabetes mellitus without complications"),
    ("I10", "Essential (primary) hypertension"),
    ("J45.909", "Unspecified asthma, uncomplicated"),
    ("M54.5", "Low back pain"),
    ("N39.0", "Urinary tract infection, site not specified"),
    ("J18.9", "Pneumonia, unspecified organism"),
    ("I25.10", "Atherosclerotic heart disease"),
    ("K21.9", "Gastro-esophageal reflux disease"),
    ("F32.9", "Major depressive disorder, single episode"),
    ("S72.001A", "Fracture of femur, initial encounter"),
]

CLAIM_STATUSES = ["APPROVED", "DENIED", "PENDING", "PARTIALLY_APPROVED"]
LAB_TESTS = [
    ("CBC", "Complete Blood Count", "cells/mcL", 4000, 11000),
    ("GLU", "Blood Glucose", "mg/dL", 70, 140),
    ("HBA1C", "Hemoglobin A1C", "%", 4.0, 9.5),
    ("CHOL", "Total Cholesterol", "mg/dL", 120, 260),
    ("CREAT", "Creatinine", "mg/dL", 0.5, 1.6),
]

HOSPITALS = ["HOSP_A", "HOSP_B", "HOSP_C"]


def random_date(start_days_ago=730, end_days_ago=0):
    start = datetime.now() - timedelta(days=start_days_ago)
    end = datetime.now() - timedelta(days=end_days_ago)
    delta = end - start
    return start + timedelta(seconds=random.randint(0, int(delta.total_seconds())))


def gen_patients():
    patients = []
    for i in range(1, NUM_PATIENTS + 1):
        dob = fake.date_of_birth(minimum_age=1, maximum_age=95)
        patients.append({
            "patient_id": f"PAT{i:06d}",
            "first_name": fake.first_name(),
            "last_name": fake.last_name(),
            "dob": dob.isoformat(),
            "ssn": fake.ssn(),
            "gender": random.choice(["M", "F", "O"]),
            "address": fake.address().replace("\n", ", "),
            "phone": fake.phone_number(),
            "insurance_id": f"INS{random.randint(1000, 9999)}",
            "hospital_id": random.choice(HOSPITALS),
            "last_updated": datetime.now().isoformat(),
        })
    return patients


def gen_providers():
    providers = []
    for i in range(1, NUM_PROVIDERS + 1):
        providers.append({
            "provider_id": f"PROV{i:04d}",
            "provider_name": f"Dr. {fake.last_name()}",
            "specialty": random.choice(
                ["Cardiology", "General Medicine", "Orthopedics",
                 "Endocrinology", "Pulmonology", "Emergency Medicine"]
            ),
            "hospital_id": random.choice(HOSPITALS),
        })
    return providers


def gen_admissions(patients):
    admissions = []
    for i in range(1, NUM_ADMISSIONS + 1):
        patient = random.choice(patients)
        admit_date = random_date(730, 1)
        stay_days = random.randint(1, 14)
        discharge_date = admit_date + timedelta(days=stay_days)
        diag = random.choice(ICD10_CODES)
        admissions.append({
            "admission_id": f"ADM{i:07d}",
            "patient_id": patient["patient_id"],
            "hospital_id": patient["hospital_id"],
            "admit_date": admit_date.isoformat(),
            "discharge_date": discharge_date.isoformat(),
            "diagnosis_code": diag[0],
            "diagnosis_desc": diag[1],
        })
    return admissions


def gen_claims(patients, providers, admissions):
    claims = []
    for i in range(1, NUM_CLAIMS + 1):
        patient = random.choice(patients)
        provider = random.choice(providers)
        # ~70% of claims are tied to a real admission, 30% are outpatient (no admission)
        admission = random.choice(admissions) if random.random() < 0.7 else None
        submit_date = random_date(700, 1)
        decision_lag = random.randint(1, 45)
        billed = round(random.uniform(150, 25000), 2)
        status = random.choices(CLAIM_STATUSES, weights=[0.6, 0.15, 0.1, 0.15])[0]
        if status == "APPROVED":
            approved = billed
        elif status == "DENIED":
            approved = 0
        elif status == "PARTIALLY_APPROVED":
            approved = round(billed * random.uniform(0.3, 0.8), 2)
        else:
            approved = None  # pending

        claims.append({
            "claim_id": f"CLM{i:08d}",
            "patient_id": patient["patient_id"],
            "provider_id": provider["provider_id"],
            "admission_id": admission["admission_id"] if admission else None,
            "billed_amount": billed,
            "approved_amount": approved,
            "claim_status": status,
            "submit_date": submit_date.isoformat(),
            "decision_date": (submit_date + timedelta(days=decision_lag)).isoformat()
                              if status != "PENDING" else None,
            "diagnosis_code": admission["diagnosis_code"] if admission
                              else random.choice(ICD10_CODES)[0],
        })
    return claims


def gen_lab_results(patients):
    labs = []
    for i in range(1, NUM_LAB_RESULTS + 1):
        patient = random.choice(patients)
        test = random.choice(LAB_TESTS)
        result_val = round(random.uniform(test[3], test[4]), 1)
        labs.append({
            "lab_id": f"LAB{i:07d}",
            "patient_id": patient["patient_id"],
            "test_code": test[0],
            "test_name": test[1],
            "result_value": result_val,
            "unit": test[2],
            "result_date": random_date(700, 0).isoformat(),
        })
    return labs


def write_csv(records, filename):
    path = os.path.join(OUTPUT_DIR, filename)
    with open(path, "w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=records[0].keys())
        writer.writeheader()
        writer.writerows(records)
    print(f"  -> {path}  ({len(records)} rows)")


def write_json(records, filename):
    path = os.path.join(OUTPUT_DIR, filename)
    with open(path, "w") as f:
        for r in records:
            f.write(json.dumps(r) + "\n")   # newline-delimited JSON (NDJSON)
    print(f"  -> {path}  ({len(records)} rows, NDJSON format)")


def main():
    os.makedirs(OUTPUT_DIR, exist_ok=True)
    print("Generating synthetic healthcare data...")

    patients = gen_patients()
    providers = gen_providers()
    admissions = gen_admissions(patients)
    claims = gen_claims(patients, providers, admissions)
    labs = gen_lab_results(patients)

    write_csv(patients, "patients.csv")
    write_csv(providers, "providers.csv")
    write_csv(admissions, "admissions.csv")
    write_json(claims, "claims.json")       # NDJSON - matches Snowflake's preferred JSON load format
    write_csv(labs, "lab_results.csv")

    print("\nDone. Files are in ./output/ - ready to upload to S3.")


if __name__ == "__main__":
    main()
