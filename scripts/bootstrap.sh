#!/usr/bin/env bash
# One-time setup. Creates nothing that costs money: a sign-in identity, its
# roles, a budget alert, and the GitHub settings that use them.
# Safe to run again.
# Usage: bootstrap.sh <owner/repository> <email for budget alerts> [monthly budget in USD]
set -euo pipefail
# shellcheck source=scripts/common.sh
source "$(dirname "$0")/common.sh"

repo="${1:?Give the GitHub repository, such as owner/incident-assistant}"
email="${2:?Give an email address for budget alerts}"
budget="${3:-100}"
[[ "$budget" =~ ^[0-9]+$ ]] || fail "The budget must be a whole number."
app_name="$PROJECT-github"

for tool in az gh jq; do
  command -v "$tool" >/dev/null || fail "$tool is not installed. Azure Cloud Shell has it."
done
az account show --output none || fail "Run az login first."
gh auth status >/dev/null || fail "Run gh auth login first."

subscription=$(az account show --query id --output tsv)
tenant=$(az account show --query tenantId --output tsv)
echo "Subscription: $(az account show --query name --output tsv) ($subscription)"

# Ending a session checks that the subscription is empty, so it must not be shared.
others=$(az group list --query "[?name!='$STATE_GROUP'].name" --output tsv)
if [[ -n "$others" ]]; then
  echo "$others"
  fail "This subscription already has the resource groups above. Use a new, empty subscription."
fi

read -r -p "Set up this subscription for $repo? Type yes: " answer
[[ "$answer" == "yes" ]] || fail "Stopped. Nothing was changed."

echo "1/5 Turning on the Azure services the project uses"
for provider in Microsoft.Storage Microsoft.OperationalInsights Microsoft.Insights \
  Microsoft.Network Microsoft.Compute Microsoft.ContainerService Microsoft.ContainerRegistry \
  Microsoft.KeyVault Microsoft.ManagedIdentity Microsoft.ServiceBus Microsoft.DocumentDB \
  Microsoft.Search Microsoft.CognitiveServices Microsoft.Web Microsoft.App Microsoft.Cdn \
  Microsoft.KubernetesConfiguration Microsoft.AlertsManagement Microsoft.Consumption; do
  az provider register --namespace "$provider" --output none
done
for provider in Microsoft.Storage Microsoft.OperationalInsights Microsoft.KeyVault Microsoft.CognitiveServices; do
  az provider register --namespace "$provider" --wait --output none
done

echo "2/5 Creating the sign-in identity"
client=$(az ad app list --display-name "$app_name" --query "[0].appId" --output tsv)
if [[ -z "$client" ]]; then
  client=$(az ad app create --display-name "$app_name" --sign-in-audience AzureADMyOrg --query appId --output tsv)
fi
principal=$(az ad sp list --filter "appId eq '$client'" --query "[0].id" --output tsv)
if [[ -z "$principal" ]]; then
  principal=$(az ad sp create --id "$client" --query id --output tsv)
fi

# GitHub repositories created after July 15, 2026 put permanent ID numbers in
# the sign-in subject, so nobody can take over the name later.
details=$(gh api "repos/$repo")
full_name=$(jq -r .full_name <<<"$details")
if [[ "$(jq -r .created_at <<<"$details")" > "2026-07-15T23:59:59Z" ]]; then
  subject=$(jq -r '"repo:\(.owner.login)@\(.owner.id)/\(.name)@\(.id):environment:azure"' <<<"$details")
else
  subject="repo:$full_name:environment:azure"
fi
credential=$(jq -n --arg subject "$subject" '{
  name: "github-azure-environment",
  issuer: "https://token.actions.githubusercontent.com",
  subject: $subject,
  audiences: ["api://AzureADTokenExchange"]
}')
existing=$(az ad app federated-credential list --id "$client" \
  --query "[?name=='github-azure-environment'].subject | [0]" --output tsv)
if [[ -z "$existing" ]]; then
  az ad app federated-credential create --id "$client" --parameters "$credential" --output none
elif [[ "$existing" != "$subject" ]]; then
  az ad app federated-credential update --id "$client" \
    --federated-credential-id github-azure-environment --parameters "$credential" --output none
fi

echo "3/5 Giving it access to this subscription only"
for role in "Contributor" "Storage Blob Data Contributor"; do
  # A new identity can take a moment to appear, so try a few times.
  for attempt in 1 2 3 4 5 6; do
    if az role assignment create --assignee-object-id "$principal" \
      --assignee-principal-type ServicePrincipal --role "$role" \
      --scope "/subscriptions/$subscription" --output none; then
      break
    fi
    ((attempt < 6)) || fail "Could not assign the role $role."
    sleep "${RETRY_SECONDS:-15}"
  done
done

# Terraform must give the cluster its own roles, such as pulling images. This
# lets the identity hand out only the roles listed here, and only to other
# service identities. It cannot make itself or a person an administrator.
role_ids=""
for role in "AcrPull" "Managed Identity Operator" "Network Contributor" "Key Vault Secrets User" \
  "Azure Service Bus Data Sender" "Azure Service Bus Data Receiver" \
  "Search Index Data Contributor" "Search Index Data Reader" \
  "Cognitive Services OpenAI User" "Log Analytics Reader" "Storage Blob Data Contributor"; do
  id=$(az role definition list --name "$role" --query "[0].name" --output tsv)
  [[ -n "$id" ]] || fail "Azure has no role called $role."
  role_ids+="${role_ids:+, }$id"
done
limit() {
  echo "((!(ActionMatches{'Microsoft.Authorization/roleAssignments/$1'})) OR (@$2[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {$role_ids} AND @$2[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {'ServicePrincipal'}))"
}
condition="$(limit write Request) AND $(limit delete Resource)"
current=$(az role assignment list --scope "/subscriptions/$subscription" --role "$GRANT_ROLE" \
  --query "[?principalId=='$principal'].condition | [0]" --output tsv)
if [[ "$current" != "$condition" ]]; then
  if [[ -n "$current" ]]; then
    az role assignment delete --assignee "$principal" --role "$GRANT_ROLE" --scope "/subscriptions/$subscription"
  fi
  az role assignment create --assignee-object-id "$principal" --assignee-principal-type ServicePrincipal \
    --role "$GRANT_ROLE" --scope "/subscriptions/$subscription" \
    --condition "$condition" --condition-version "2.0" --output none
fi

# Owning the subscription does not include access inside a cluster, so give
# the person running this script that role.
me=$(az ad signed-in-user show --query id --output tsv)
az role assignment create --assignee-object-id "$me" --assignee-principal-type User \
  --role "$CLUSTER_ROLE" --scope "/subscriptions/$subscription" --output none

echo "4/5 Setting the budget alert at \$$budget a month"
budget_url="https://management.azure.com/subscriptions/$subscription/providers/Microsoft.Consumption/budgets/$PROJECT?api-version=2023-11-01"
budget_body=$(jq -n --argjson amount "$budget" --arg email "$email" --arg start "$(date -u +%Y-%m-01T00:00:00Z)" '{
  properties: {
    category: "Cost", amount: $amount, timeGrain: "Monthly", timePeriod: {startDate: $start},
    notifications: ([50, 80, 100] | map({
      key: "at\(.)percent",
      value: {enabled: true, operator: "GreaterThan", threshold: ., thresholdType: "Actual", contactEmails: [$email]}
    }) | from_entries)
  }
}')
budget_ok=true
if ! az rest --method get --url "$budget_url" --output none 2>/dev/null; then
  az rest --method put --url "$budget_url" --body "$budget_body" --output none || budget_ok=false
fi

echo "5/5 Connecting the GitHub repository"
reviewer=$(gh api user --jq .id)
jq -n '{deployment_branch_policy: {protected_branches: false, custom_branch_policies: true}}' |
  gh api --method PUT "repos/$repo/environments/azure" --input - >/dev/null
branches=$(gh api "repos/$repo/environments/azure/deployment-branch-policies" --jq '.branch_policies[].name')
if ! grep -qx main <<<"$branches"; then
  gh api --method POST "repos/$repo/environments/azure/deployment-branch-policies" -f name=main >/dev/null
fi
jq -n --argjson id "$reviewer" '{reviewers: [{type: "User", id: $id}]}' |
  gh api --method PUT "repos/$repo/environments/demo-approval" --input - >/dev/null
gh secret set AZURE_CLIENT_ID --repo "$repo" --body "$client"
gh secret set AZURE_TENANT_ID --repo "$repo" --body "$tenant"
gh secret set AZURE_SUBSCRIPTION_ID --repo "$repo" --body "$subscription"
gh variable set AZURE_READY --repo "$repo" --body true

echo
echo "Setup is complete. Next: GitHub > Actions > Session up > Run workflow."
[[ "$budget_ok" == true ]] ||
  echo "WARNING: the budget alert was not created. Add one in the Azure portal under Cost Management > Budgets."
