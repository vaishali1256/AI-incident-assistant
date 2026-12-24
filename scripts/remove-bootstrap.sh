#!/usr/bin/env bash
# Undoes bootstrap.sh, for when the project is finished for good.
# Usage: remove-bootstrap.sh <owner/repository>
set -euo pipefail
here="$(dirname "$0")"
# shellcheck source=scripts/common.sh
source "$here/common.sh"

repo="${1:?Give the GitHub repository}"
state_exists && fail "A session is still running. Run session down first."

subscription=$(az account show --query id --output tsv)
read -r -p "Remove the sign-in identities and budget from $subscription? Type yes: " answer
[[ "$answer" == "yes" ]] || fail "Stopped. Nothing was changed."

gh variable delete AZURE_READY --repo "$repo"
client=$(az ad app list --display-name "$PROJECT-github" --query "[0].appId" --output tsv)
if [[ -n "$client" ]]; then
  principal=$(az ad sp list --filter "appId eq '$client'" --query "[0].id" --output tsv)
  if [[ -n "$principal" ]]; then
    for role in "$GRANT_ROLE" "Storage Blob Data Contributor" "Contributor"; do
      az role assignment delete --assignee "$principal" --role "$role" --scope "/subscriptions/$subscription"
    done
  fi
  az ad app delete --id "$client"
fi
# Removing the registration also removes Azure Monitor's access to it.
alert_client=$(az ad app list --display-name "$ALERT_APP" --query "[0].appId" --output tsv)
if [[ -n "$alert_client" ]]; then
  az ad app delete --id "$alert_client"
  gh variable delete ALERT_APP_CLIENT_ID --repo "$repo"
  gh variable delete ALERT_APP_OBJECT_ID --repo "$repo"
fi
web_client=$(az ad app list --display-name "$WEB_APP" --query "[0].appId" --output tsv)
if [[ -n "$web_client" ]]; then
  az ad app delete --id "$web_client"
  gh variable delete WEB_APP_CLIENT_ID --repo "$repo"
fi
me=$(az ad signed-in-user show --query id --output tsv)
az role assignment delete --assignee "$me" --role "$CLUSTER_ROLE" --scope "/subscriptions/$subscription"
az rest --method delete --output none \
  --url "https://management.azure.com/subscriptions/$subscription/providers/Microsoft.Consumption/budgets/$PROJECT?api-version=2023-11-01"
for name in AZURE_CLIENT_ID AZURE_TENANT_ID AZURE_SUBSCRIPTION_ID; do
  gh secret delete "$name" --repo "$repo"
done
echo "Removed. You can now cancel the subscription in the Azure portal if you want to."
