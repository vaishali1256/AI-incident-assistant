#!/usr/bin/env bash
# Moves the plan through the private state storage. Workflow artifacts in a
# public repository can be downloaded by other people, and a plan can hold secrets.
# Usage: plan-file.sh <save|load> <name>
set -euo pipefail
# shellcheck source=scripts/common.sh
source "$(dirname "$0")/common.sh"

action="${1:?save or load is required}"
name="${2:?name is required}"
file="$(dirname "$0")/../infra/session.tfplan"
account=$(state_account)
target=(--account-name "$account" --container-name "$STATE_CONTAINER" --name "$name"
  --file "$file" --auth-mode login --output none)

case "$action" in
  save) az storage blob upload "${target[@]}" --overwrite ;;
  load) az storage blob download "${target[@]}" ;;
  *) fail "Use save or load." ;;
esac
