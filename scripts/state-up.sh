#!/usr/bin/env bash
# Creates the temporary storage for Terraform state and sets the expiry time.
# Running it again for the same session extends the expiry time.
# Usage: state-up.sh <practice|demo> <hours>
set -euo pipefail
# shellcheck source=scripts/common.sh
source "$(dirname "$0")/common.sh"

size="${1:?size is required}"
hours="${2:?hours is required}"
[[ "$size" == "practice" || "$size" == "demo" ]] || fail "size must be practice or demo."
[[ "$hours" =~ ^[1-5]$ ]] || fail "hours must be from 1 to 5. Run Session up again to extend a session."

tags=("project=$PROJECT" "size=$size")
if state_exists; then
  current=$(state_tag size)
  [[ "$current" == "$size" ]] || fail "A $current session is already running. Run session down first."
  # A running session keeps the machine size and the models it started with.
  for tag in node-size ai-diagnosis ai-embeddings; do
    kept=$(state_tag "$tag")
    [[ -z "$kept" || "$kept" == "None" ]] || tags+=("$tag=$kept")
  done
fi

expires=$(date -u -d "+${hours} hours" +%Y-%m-%dT%H:%M:%SZ)
az group create --name "$STATE_GROUP" --location "$LOCATION" \
  --tags "${tags[@]}" "expires-at=$expires" --output none

account=$(state_account)
if [[ -z "$account" ]]; then
  account="staia$(openssl rand -hex 6)"
  az storage account create --name "$account" --resource-group "$STATE_GROUP" \
    --location "$LOCATION" --sku Standard_LRS --kind StorageV2 \
    --min-tls-version TLS1_2 --allow-blob-public-access false \
    --allow-shared-key-access false --tags "project=$PROJECT" --output none
fi

# A new account can take a moment to accept requests.
for attempt in 1 2 3 4 5 6; do
  if az storage container create --name "$STATE_CONTAINER" --account-name "$account" \
    --auth-mode login --output none; then
    echo "Session size: $size. It expires at $expires (UTC)."
    exit 0
  fi
  echo "Storage is not ready yet (attempt $attempt of 6)."
  sleep "${RETRY_SECONDS:-20}"
done
fail "Could not create the state container in $account."
