#!/usr/bin/env bash
# Installs the code of the alert receiver, then checks that it is running and
# that a caller without a token is turned away.
set -euo pipefail
here="$(dirname "$0")"
# shellcheck source=scripts/common.sh
source "$here/common.sh"

intake=$(terraform -chdir="$here/../infra" output -json intake)
name=$(jq -r .name <<<"$intake")
group=$(jq -r .resource_group <<<"$intake")
host=$(jq -r .host <<<"$intake")

# The receiver uses its identity for storage. Terraform can also add an unusable
# key setting with this name, which would win over the identity.
az functionapp config appsettings delete --name "$name" --resource-group "$group" \
  --setting-names AzureWebJobsStorage --output none

package="$(mktemp -d)/intake.zip"
(cd "$here/../apps/intake" && zip -q "$package" host.json requirements.txt ./*.py)

# Azure installs the Python packages itself, on the system they will run on.
deployed=false
for ((attempt = 1; attempt <= ${ATTEMPTS:-5}; attempt++)); do
  if az functionapp deployment source config-zip --name "$name" --resource-group "$group" \
    --src "$package" --build-remote true --output none; then
    deployed=true
    break
  fi
  echo "The install did not work yet (attempt $attempt)." >&2
  sleep "${RETRY_SECONDS:-30}"
done
[[ "$deployed" == true ]] || fail "Could not install the alert receiver."

for ((attempt = 1; attempt <= ${ATTEMPTS:-20}; attempt++)); do
  functions=$(az functionapp function list --name "$name" --resource-group "$group" --query "[].name" --output tsv) || functions=""
  status=$(curl --silent --output /dev/null --write-out '%{http_code}' --max-time 30 \
    --request POST --data '{}' "https://$host/api/alerts") || status="no answer"
  if [[ "$functions" == *receive_alert* && "$status" == "401" ]]; then
    echo "- $name: running, and it refuses callers without a token"
    exit 0
  fi
  echo "$name: functions '$functions', anonymous call '$status' (attempt $attempt)" >&2
  sleep "${RETRY_SECONDS:-15}"
done
fail "The alert receiver is not ready. An anonymous call must answer 401, and it answered: $status."
