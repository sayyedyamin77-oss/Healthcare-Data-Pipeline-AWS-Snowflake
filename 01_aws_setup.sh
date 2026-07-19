#!/bin/bash
# =============================================================
# Phase 1 - AWS Setup Script
# Run this on YOUR machine where AWS CLI is configured
# (aws configure should already point to your account/region)
# =============================================================
set -e

# --- EDIT THESE 3 VALUES ---
BUCKET_NAME="healthcare-raw-zone-yamin01"   # must be globally unique, add your own suffix
REGION="ap-south-1"                          # Mumbai region - change if needed
ROLE_NAME="snowflake_healthcare_role"
# ----------------------------

echo "Step 1: Creating S3 bucket $BUCKET_NAME in $REGION ..."
aws s3api create-bucket \
  --bucket "$BUCKET_NAME" \
  --region "$REGION" \
  --create-bucket-configuration LocationConstraint="$REGION"

echo "Step 2: Creating folder structure ..."
for folder in patients providers admissions claims lab_results; do
  aws s3api put-object --bucket "$BUCKET_NAME" --key "$folder/"
done

echo "Step 3: Creating IAM role (trust policy will be updated AFTER Snowflake"
echo "         gives you the real ARN + External ID - see README Step 4)"
aws iam create-role \
  --role-name "$ROLE_NAME" \
  --assume-role-policy-document file://aws_iam_trust_policy.json

echo "Step 4: Attaching S3 permissions policy ..."
# First replace <YOUR_UNIQUE_SUFFIX> in aws_s3_permissions_policy.json with your real bucket name
aws iam put-role-policy \
  --role-name "$ROLE_NAME" \
  --policy-name "healthcare_s3_access" \
  --policy-document file://aws_s3_permissions_policy.json

echo "Step 5: Uploading generated data to S3 ..."
aws s3 cp output/patients.csv      "s3://$BUCKET_NAME/patients/patients.csv"
aws s3 cp output/providers.csv     "s3://$BUCKET_NAME/providers/providers.csv"
aws s3 cp output/admissions.csv    "s3://$BUCKET_NAME/admissions/admissions.csv"
aws s3 cp output/claims.json       "s3://$BUCKET_NAME/claims/claims.json"
aws s3 cp output/lab_results.csv   "s3://$BUCKET_NAME/lab_results/lab_results.csv"

echo ""
echo "IAM Role ARN (copy this - you'll need it in Snowflake SQL):"
aws iam get-role --role-name "$ROLE_NAME" --query 'Role.Arn' --output text

echo ""
echo "Done. Next: go to snowflake_setup.sql and run Phase 2 in Snowsight."
