#!/usr/bin/env bash
set -euo pipefail

PROFILE="${AWS_PROFILE:-}"
PROVIDER_ID="${PROVIDER_ID:-bedrock}"
VAULT_ADDR="${VAULT_ADDR:-http://127.0.0.1:8200}"
VAULT_MOUNT="${VAULT_MOUNT:-secret}"
VAULT_SECRETS_PATH="${VAULT_SECRETS_PATH:-codetether/providers}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
COMPOSE_FILE_PATH="${COMPOSE_FILE:-${WORKSPACE_ROOT}/keycloak/docker-compose.yml}"

usage() {
  cat <<'EOF'
Usage:
  aws-sso-bedrock-to-vault.sh --profile PROFILE [--provider-id bedrock] [--region REGION]

Behavior:
  1. Ensures local Vault is reachable at http://127.0.0.1:8200 (starts Docker Vault if needed)
  2. Ensures AWS SSO login for the selected AWS profile
  3. Exports temporary AWS credentials from AWS CLI
  4. Verifies Bedrock access with those credentials
  5. Writes the credentials to Vault for CodeTether at:
     secret/codetether/providers/<provider-id>

Environment overrides:
  AWS_PROFILE
  PROVIDER_ID
  VAULT_ADDR
  VAULT_MOUNT
  VAULT_SECRETS_PATH
  VAULT_TOKEN
  COMPOSE_FILE
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)
      PROFILE="$2"
      shift 2
      ;;
    --provider-id)
      PROVIDER_ID="$2"
      shift 2
      ;;
    --region)
      REGION_OVERRIDE="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "Missing required command: $1" >&2
    exit 1
  fi
}

require_cmd aws
require_cmd vault
require_cmd jq

if [[ -z "${PROFILE}" ]]; then
  echo "An AWS profile is required. Pass --profile or set AWS_PROFILE." >&2
  usage >&2
  exit 2
fi

if [[ "${VAULT_ADDR}" == "http://127.0.0.1:8200" && -z "${VAULT_TOKEN:-}" ]]; then
  VAULT_TOKEN="root"
fi

ensure_vault() {
  if VAULT_ADDR="${VAULT_ADDR}" VAULT_TOKEN="${VAULT_TOKEN:-}" vault status >/dev/null 2>&1; then
    return 0
  fi

  if [[ "${VAULT_ADDR}" != "http://127.0.0.1:8200" ]]; then
    echo "Vault is not reachable at ${VAULT_ADDR}" >&2
    exit 1
  fi

  if [[ ! -f "${COMPOSE_FILE_PATH}" ]]; then
    echo "Cannot find ${COMPOSE_FILE_PATH} to start local Vault" >&2
    exit 1
  fi

  require_cmd docker
  echo "Starting local Vault from ${COMPOSE_FILE_PATH}"
  docker compose -f "${COMPOSE_FILE_PATH}" up -d vault >/dev/null

  for _ in {1..20}; do
    if VAULT_ADDR="${VAULT_ADDR}" VAULT_TOKEN="${VAULT_TOKEN:-}" vault status >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done

  echo "Local Vault did not become ready at ${VAULT_ADDR}" >&2
  exit 1
}

ensure_sso_login() {
  if AWS_PAGER='' aws sts get-caller-identity --profile "${PROFILE}" >/dev/null 2>&1; then
    return 0
  fi

  echo "AWS SSO session for profile '${PROFILE}' is missing or expired. Running aws sso login..."
  AWS_PAGER='' aws sso login --profile "${PROFILE}"

  if ! AWS_PAGER='' aws sts get-caller-identity --profile "${PROFILE}" >/dev/null 2>&1; then
    echo "AWS SSO login succeeded but sts:get-caller-identity still failed for profile '${PROFILE}'" >&2
    exit 1
  fi
}

ensure_bedrock_access() {
  local region="$1"
  local access_key_id="$2"
  local secret_access_key="$3"
  local session_token="$4"

  if ! AWS_ACCESS_KEY_ID="${access_key_id}" \
       AWS_SECRET_ACCESS_KEY="${secret_access_key}" \
       AWS_SESSION_TOKEN="${session_token}" \
       AWS_REGION="${region}" \
       AWS_PAGER='' \
       aws bedrock list-foundation-models --region "${region}" >/dev/null 2>&1; then
    echo "The exported AWS credentials do not have valid Bedrock access in region '${region}'" >&2
    exit 1
  fi
}

ensure_vault
ensure_sso_login

REGION="${REGION_OVERRIDE:-$(AWS_PAGER='' aws configure get region --profile "${PROFILE}")}"
REGION="${REGION:-us-east-2}"

CREDS_JSON="$(AWS_PAGER='' aws configure export-credentials --profile "${PROFILE}" --format process)"
AWS_ACCESS_KEY_ID_VALUE="$(printf '%s' "${CREDS_JSON}" | jq -r '.AccessKeyId')"
AWS_SECRET_ACCESS_KEY_VALUE="$(printf '%s' "${CREDS_JSON}" | jq -r '.SecretAccessKey')"
AWS_SESSION_TOKEN_VALUE="$(printf '%s' "${CREDS_JSON}" | jq -r '.SessionToken')"

if [[ -z "${AWS_ACCESS_KEY_ID_VALUE}" || "${AWS_ACCESS_KEY_ID_VALUE}" == "null" ]]; then
  echo "AWS_ACCESS_KEY_ID was not exported for profile '${PROFILE}'" >&2
  exit 1
fi

if [[ -z "${AWS_SECRET_ACCESS_KEY_VALUE}" || "${AWS_SECRET_ACCESS_KEY_VALUE}" == "null" ]]; then
  echo "AWS_SECRET_ACCESS_KEY was not exported for profile '${PROFILE}'" >&2
  exit 1
fi

if [[ -z "${AWS_SESSION_TOKEN_VALUE}" || "${AWS_SESSION_TOKEN_VALUE}" == "null" ]]; then
  echo "AWS_SESSION_TOKEN was not exported for profile '${PROFILE}'" >&2
  exit 1
fi

ensure_bedrock_access \
  "${REGION}" \
  "${AWS_ACCESS_KEY_ID_VALUE}" \
  "${AWS_SECRET_ACCESS_KEY_VALUE}" \
  "${AWS_SESSION_TOKEN_VALUE}"

VAULT_PATH="${VAULT_MOUNT}/${VAULT_SECRETS_PATH}/${PROVIDER_ID}"

VAULT_ADDR="${VAULT_ADDR}" VAULT_TOKEN="${VAULT_TOKEN:-}" \
  vault kv put "${VAULT_PATH}" \
  aws_access_key_id="${AWS_ACCESS_KEY_ID_VALUE}" \
  aws_secret_access_key="${AWS_SECRET_ACCESS_KEY_VALUE}" \
  aws_session_token="${AWS_SESSION_TOKEN_VALUE}" \
  region="${REGION}" >/dev/null

echo "Stored refreshed AWS Bedrock credentials in Vault:"
echo "  path: ${VAULT_PATH}"
echo "  profile: ${PROFILE}"
echo "  region: ${REGION}"
