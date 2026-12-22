#!/usr/bin/env bash
# Shared settings. The other scripts load this file.
# shellcheck disable=SC2034
PROJECT="incident-assistant"
STATE_GROUP="rg-aia-state"
STATE_CONTAINER="tfstate"
STATE_KEY="session.tfstate"
LOCATION="eastus2"
GRANT_ROLE="Role Based Access Control Administrator"
CLUSTER_ROLE="Azure Kubernetes Service RBAC Cluster Admin"

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

# Prints the value of one tag on the state group, or nothing.
state_tag() {
  az group show --name "$STATE_GROUP" --query "tags.\"$1\"" --output tsv
}

state_exists() {
  local answer
  answer=$(az group exists --name "$STATE_GROUP") || fail "Could not ask Azure about $STATE_GROUP."
  [[ "$answer" == "true" ]]
}

state_account() {
  az storage account list --resource-group "$STATE_GROUP" --query "[0].name" --output tsv
}
