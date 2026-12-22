#!/usr/bin/env bash
# Fails if the subscription still holds anything. Groups that carry this
# project's tag are deleted. Anything else is only reported, never deleted.
# Usage: verify-empty.sh [--allow-state]
set -euo pipefail
# shellcheck source=scripts/common.sh
source "$(dirname "$0")/common.sh"

allow_state="${1:-}"
problems=0

tagged=$(az group list --tag "project=$PROJECT" --query "[].name" --output tsv)
while read -r name; do
  [[ -z "$name" || "$name" == "$STATE_GROUP" ]] && continue
  echo "Deleting leftover group $name."
  az group delete --name "$name" --yes
done <<<"$tagged"

# Azure creates this group by itself when a virtual network exists.
if [[ "$(az group exists --name NetworkWatcherRG)" == "true" ]]; then
  others=$(az resource list --resource-group NetworkWatcherRG \
    --query "[?type!='Microsoft.Network/networkWatchers'].name" --output tsv)
  [[ -n "$others" ]] || az group delete --name NetworkWatcherRG --yes
fi

groups=$(az group list --query "[].name" --output tsv)
while read -r name; do
  [[ -z "$name" ]] && continue
  [[ "$allow_state" == "--allow-state" && "$name" == "$STATE_GROUP" ]] && continue
  echo "STILL THERE: resource group $name"
  problems=1
done <<<"$groups"

vaults=$(az keyvault list-deleted --resource-type vault --query "[].name" --output tsv)
accounts=$(az cognitiveservices account list-deleted --query "[].name" --output tsv)
workspaces=$(az monitor log-analytics workspace list-deleted-workspaces --query "[].name" --output tsv)
for name in $vaults $accounts $workspaces; do
  echo "STILL THERE: soft-deleted resource $name"
  problems=1
done

((problems == 0)) || fail "The subscription is not empty. See the list above."
if [[ "$allow_state" == "--allow-state" ]]; then
  echo "Only the Terraform state is left."
else
  echo "The subscription is empty."
fi
