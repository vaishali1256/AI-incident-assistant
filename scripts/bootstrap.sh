#!/usr/bin/env bash
# One-time setup. Creates nothing that costs money: sign-in identities, their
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

# Runs a command again if it fails, because new identities take a moment to
# appear everywhere in Azure.
retry() {
  local attempt
  for attempt in 1 2 3 4 5 6; do
    "$@" && return
    ((attempt == 6)) || sleep "${RETRY_SECONDS:-15}"
  done
  fail "This kept failing: $*"
}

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

echo "1/7 Turning on the Azure services the project uses"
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

echo "2/7 Creating the sign-in identity"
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

echo "3/7 Giving it access to this subscription only"
for role in "Contributor" "Storage Blob Data Contributor"; do
  retry az role assignment create --assignee-object-id "$principal" \
    --assignee-principal-type ServicePrincipal --role "$role" \
    --scope "/subscriptions/$subscription" --output none
done

# Terraform must give the cluster its own roles, such as pulling images. This
# lets the identity hand out only the roles listed here, and only to other
# service identities. It cannot make itself or a person an administrator.
role_ids=""
for role in "AcrPull" "Managed Identity Operator" "Network Contributor" "Key Vault Secrets User" \
  "Azure Service Bus Data Sender" "Azure Service Bus Data Receiver" "Azure Service Bus Data Owner" \
  "Search Service Contributor" "Search Index Data Contributor" "Search Index Data Reader" \
  "Cognitive Services OpenAI User" "Log Analytics Reader" "Storage Blob Data Contributor" "Storage Blob Data Owner"; do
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

echo "4/7 Letting Azure Monitor sign in to the alert receiver"
# This registration stands for the function that receives alerts. It has no
# password. Azure Monitor asks Entra ID for a token to it, and the function
# accepts only that token.
graph="https://graph.microsoft.com/v1.0"
azure_monitor="461e8683-5575-4561-ac7f-899cc907d62a" # Microsoft's "AzNS AAD Webhook"; the same in every tenant.
alert_role="6f2b1c0e-3d57-4a86-9e0b-2c8a51d4f7a3"    # Only has to be unique within this registration.

alert_client=$(az ad app list --display-name "$ALERT_APP" --query "[0].appId" --output tsv)
if [[ -z "$alert_client" ]]; then
  alert_client=$(az ad app create --display-name "$ALERT_APP" --sign-in-audience AzureADMyOrg --query appId --output tsv)
fi
alert_object=$(retry az ad app show --id "$alert_client" --query id --output tsv)
alert_settings=$(jq -n --arg uri "api://$alert_client" --arg role "$alert_role" '{
  identifierUris: [$uri],
  api: {requestedAccessTokenVersion: 2},
  appRoles: [{
    id: $role, value: "ActionGroupsSecureWebhook", displayName: "ActionGroupsSecureWebhook",
    description: "Lets Azure Monitor action groups send alerts", isEnabled: true, allowedMemberTypes: ["Application"]
  }]
}')
retry az rest --method patch --url "$graph/applications/$alert_object" --body "$alert_settings" --output none

# Prints the service principal of an application, and creates it if needed.
service_principal() {
  local found
  found=$(az ad sp list --filter "appId eq '$1'" --query "[0].id" --output tsv)
  [[ -n "$found" ]] || found=$(retry az ad sp create --id "$1" --query id --output tsv) || return 1
  echo "$found"
}
alert_principal=$(service_principal "$alert_client")
monitor_principal=$(service_principal "$azure_monitor")

assigned=$(az rest --method get --url "$graph/servicePrincipals/$monitor_principal/appRoleAssignments" \
  --query "value[?resourceId=='$alert_principal' && appRoleId=='$alert_role'] | [0].id" --output tsv)
if [[ -z "$assigned" ]]; then
  assignment=$(jq -n --arg principal "$monitor_principal" --arg resource "$alert_principal" --arg role "$alert_role" \
    '{principalId: $principal, resourceId: $resource, appRoleId: $role}')
  retry az rest --method post --url "$graph/servicePrincipals/$monitor_principal/appRoleAssignments" \
    --body "$assignment" --output none
fi

# Azure lets only an owner of the registration point an action group at it.
retry az ad app owner add --id "$alert_client" --owner-object-id "$principal"

echo "5/7 Setting up sign-in for the approval page"
# The page signs people in from the browser, so it needs no password either.
# Only people who are given a role here can open it.
web_scope="0b8d3f52-7c1e-4f69-a2d4-91e6b5c7a810"
web_approver="c4a7e9d1-2b36-4c58-8f0a-6d13e2b9f745"
web_viewer="d95b1f60-8e24-47a3-b7c9-3a50f8e61d2c"

web_client=$(az ad app list --display-name "$WEB_APP" --query "[0].appId" --output tsv)
if [[ -z "$web_client" ]]; then
  web_client=$(az ad app create --display-name "$WEB_APP" --sign-in-audience AzureADMyOrg --query appId --output tsv)
fi
web_object=$(retry az ad app show --id "$web_client" --query id --output tsv)
web_settings=$(jq -n --arg uri "api://$web_client" --arg scope "$web_scope" --arg approver "$web_approver" --arg viewer "$web_viewer" '
  def role($id; $name; $text): {id: $id, value: $name, displayName: $name, description: $text, isEnabled: true, allowedMemberTypes: ["User"]};
  {
    identifierUris: [$uri],
    spa: {redirectUris: ["http://localhost:8080/"]},
    api: {requestedAccessTokenVersion: 2, oauth2PermissionScopes: [{
      id: $scope, value: "access", type: "User", isEnabled: true,
      adminConsentDisplayName: "Use the incident assistant", adminConsentDescription: "Lets the page call its own server",
      userConsentDisplayName: "Use the incident assistant", userConsentDescription: "Lets the page call its own server"
    }]},
    appRoles: [
      role($approver; "Approver"; "Can approve or reject a proposed fix"),
      role($viewer; "Viewer"; "Can read incidents")
    ]
  }')
retry az rest --method patch --url "$graph/applications/$web_object" --body "$web_settings" --output none
web_principal=$(service_principal "$web_client")
retry az rest --method patch --url "$graph/servicePrincipals/$web_principal" \
  --body '{"appRoleAssignmentRequired": true}' --output none
# Agrees once, for everyone with a role, that the page may read who they are.
retry az ad app permission grant --id "$web_client" --api "$web_client" --scope access --output none
retry az ad app permission grant --id "$web_client" --api 00000003-0000-0000-c000-000000000000 \
  --scope openid profile offline_access --output none

assigned=$(az rest --method get --url "$graph/servicePrincipals/$web_principal/appRoleAssignedTo" \
  --query "value[?principalId=='$me' && appRoleId=='$web_approver'] | [0].id" --output tsv)
if [[ -z "$assigned" ]]; then
  assignment=$(jq -n --arg principal "$me" --arg resource "$web_principal" --arg role "$web_approver" \
    '{principalId: $principal, resourceId: $resource, appRoleId: $role}')
  retry az rest --method post --url "$graph/servicePrincipals/$web_principal/appRoleAssignedTo" \
    --body "$assignment" --output none
fi

echo "6/7 Setting the budget alert at \$$budget a month"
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

echo "7/7 Connecting the GitHub repository"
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
gh variable set ALERT_APP_CLIENT_ID --repo "$repo" --body "$alert_client"
gh variable set ALERT_APP_OBJECT_ID --repo "$repo" --body "$alert_object"
gh variable set WEB_APP_CLIENT_ID --repo "$repo" --body "$web_client"
gh variable set AZURE_READY --repo "$repo" --body true

echo
echo "Setup is complete. Next: GitHub > Actions > Session up > Run workflow."
[[ "$budget_ok" == true ]] ||
  echo "WARNING: the budget alert was not created. Add one in the Azure portal under Cost Management > Budgets."
