#!/usr/bin/env bash
# Destroy Terraform workspace infrastructure (Linux/macOS).
set -euo pipefail

ENVIRONMENT="${1:-}"
PROJECT_NAME="${2:-twin}"

if [[ ! "$ENVIRONMENT" =~ ^(dev|test|prod)$ ]]; then
  echo "Usage: $0 <dev|test|prod> [project_name]" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
TF_DIR="$ROOT_DIR/terraform"

command -v terraform >/dev/null 2>&1 || { echo "terraform not found in PATH" >&2; exit 1; }
command -v aws >/dev/null 2>&1 || { echo "aws CLI not found in PATH" >&2; exit 1; }

echo "Destroying $PROJECT_NAME ($ENVIRONMENT)..."

cd "$TF_DIR"
terraform init -input=false

if ! terraform workspace select "$ENVIRONMENT" 2>/dev/null; then
  echo "Workspace '$ENVIRONMENT' does not exist." >&2
  terraform workspace list
  exit 1
fi

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
FRONTEND_BUCKET="${PROJECT_NAME}-${ENVIRONMENT}-frontend-${ACCOUNT_ID}"
MEMORY_BUCKET="${PROJECT_NAME}-${ENVIRONMENT}-memory-${ACCOUNT_ID}"

echo "Emptying S3 buckets (if present)..."
for bucket in "$FRONTEND_BUCKET" "$MEMORY_BUCKET"; do
  if aws s3 ls "s3://${bucket}" >/dev/null 2>&1; then
    echo "  aws s3 rm --recursive s3://${bucket}"
    aws s3 rm "s3://${bucket}" --recursive
  fi
done

echo "Running terraform destroy..."
if [[ "$ENVIRONMENT" == "prod" && -f "prod.tfvars" ]]; then
  terraform destroy -var-file="prod.tfvars" -var="project_name=${PROJECT_NAME}" -var="environment=${ENVIRONMENT}" -auto-approve
else
  terraform destroy -var="project_name=${PROJECT_NAME}" -var="environment=${ENVIRONMENT}" -auto-approve
fi

echo "Destroy complete. To remove workspace: terraform workspace select default && terraform workspace delete $ENVIRONMENT"
