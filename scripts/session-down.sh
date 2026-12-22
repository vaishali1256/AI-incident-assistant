#!/usr/bin/env bash
# Destroys the session. The state storage goes last, and only after the check
# that nothing else is left, so a failed run can always be retried.
set -euo pipefail
here="$(dirname "$0")"
# shellcheck source=scripts/common.sh
source "$here/common.sh"

if ! state_exists; then
  echo "No session is running. Checking for leftovers."
  "$here/verify-empty.sh"
  exit 0
fi

# If this run fails, the hourly expiry check will try again.
az group update --name "$STATE_GROUP" --set "tags.expires-at=$(date -u +%Y-%m-%dT%H:%M:%SZ)" --output none

size=$(state_tag size)
account=$(state_account)

if [[ -n "$account" ]]; then
  "$here/tf-init.sh"

  # A cancelled run can leave the state locked. The workflows never run two
  # session jobs at once, so a lock found here is always an old one.
  exists=$(az storage blob exists --account-name "$account" --container-name "$STATE_CONTAINER" \
    --name "$STATE_KEY" --auth-mode login --query exists --output tsv)
  if [[ "$exists" == "true" ]]; then
    lease=$(az storage blob show --account-name "$account" --container-name "$STATE_CONTAINER" \
      --name "$STATE_KEY" --auth-mode login --query properties.lease.state --output tsv)
    if [[ "$lease" == "leased" ]]; then
      echo "Clearing a lock left by an earlier run."
      az storage blob lease break --account-name "$account" --container-name "$STATE_CONTAINER" \
        --blob-name "$STATE_KEY" --auth-mode login --output none
    fi
  fi

  terraform -chdir="$here/../infra" destroy -input=false -auto-approve -var-file="envs/$size.tfvars"
fi

"$here/verify-empty.sh" --allow-state
az group delete --name "$STATE_GROUP" --yes
"$here/verify-empty.sh"
