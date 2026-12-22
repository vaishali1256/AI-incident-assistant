#!/usr/bin/env bash
# Connects Terraform to this session's state storage.
set -euo pipefail
# shellcheck source=scripts/common.sh
source "$(dirname "$0")/common.sh"

state_exists || fail "No session is running. Run session up first."
account=$(state_account)
[[ -n "$account" ]] || fail "The state storage account is missing."

terraform -chdir="$(dirname "$0")/../infra" init -input=false -reconfigure \
  -backend-config="storage_account_name=$account" \
  -backend-config="container_name=$STATE_CONTAINER" \
  -backend-config="key=$STATE_KEY" \
  -backend-config="use_azuread_auth=true"
