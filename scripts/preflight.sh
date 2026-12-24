#!/usr/bin/env bash
# Reads the saved plan and checks that Azure will allow it, so a session does
# not fail halfway through. Checks the role from bootstrap.sh, that Functions is
# offered in the region, that the machine size is offered in every zone, and that
# enough virtual CPUs are left.
set -euo pipefail
here="$(dirname "$0")"
# shellcheck source=scripts/common.sh
source "$here/common.sh"

subscription=$(az account show --query id --output tsv)
newest_role="090c5cfd-751d-490a-894a-3ce6f1109419" # Azure Service Bus Data Owner, added in phase 6.
granted=$(az role assignment list --scope "/subscriptions/$subscription" --role "$GRANT_ROLE" \
  --fill-principal-name false --query "[?contains(condition || '', '$newest_role')] | length(@)" --output tsv)
((granted > 0)) || fail "GitHub cannot assign every role this version needs. Run Session down, then scripts/bootstrap.sh again in Cloud Shell."

plan=$(terraform -chdir="$here/../infra" show -json session.tfplan)
location=$(jq -r 'first(.resource_changes[]
  | select(.type == "azurerm_function_app_flex_consumption" and (.change.actions | index("create")))
  | .change.after.location) // ""' <<<"$plan")
if [[ -n "$location" ]]; then
  offered=$(az functionapp list-flexconsumption-locations --query "[].name" --output tsv)
  tr -d ' ' <<<"${offered,,}" | grep -qx "$location" ||
    fail "Azure Functions Flex Consumption is not offered in $location. Nothing was built. Run Session down."
fi

clusters=$(jq -r '.resource_changes[]
  | select(.type == "azurerm_kubernetes_cluster" and (.change.actions | index("create")))
  | .change.after | [.location, .default_node_pool[0].vm_size, .default_node_pool[0].node_count,
      (.default_node_pool[0].zones | join(","))] | @tsv' <<<"$plan")
[[ -n "$clusters" ]] || { echo "No new cluster in this plan."; exit 0; }

problems=0
problem() {
  echo "PROBLEM: $*"
  problems=1
}

while IFS=$'\t' read -r location size count zones; do
  sku=$(az vm list-skus --location "$location" --size "$size" --resource-type virtualMachines --all --output json |
    jq --arg size "$size" '[.[] | select(.name == $size)][0]')
  if [[ "$sku" == "null" ]]; then
    problem "$size does not exist in $location."
    continue
  fi
  if jq -e '.restrictions[]? | select(.type == "Location")' <<<"$sku" >/dev/null; then
    problem "$size is not available to this subscription in $location."
    continue
  fi
  blocked=$(jq -r --arg zones "$zones" '($zones | split(",")) as $want
    | [.restrictions[]? | select(.type == "Zone") | .restrictionInfo.zones[]?]
    | map(select(. as $zone | $want | index($zone))) | unique | join(", ")' <<<"$sku")
  [[ -z "$blocked" ]] || problem "$size is not available in zone $blocked of $location."

  cpus=$(jq -r '.capabilities[] | select(.name == "vCPUs") | .value' <<<"$sku")
  family=$(jq -r .family <<<"$sku")
  need=$((cpus * count))
  usage=$(az vm list-usage --location "$location" --output json)
  for limit in cores "$family"; do
    left=$(jq -r --arg name "$limit" '[.[] | select((.name.value | ascii_downcase) == ($name | ascii_downcase))
      | (.limit | tonumber) - (.currentValue | tonumber)][0] // 0' <<<"$usage")
    if ((left < need)); then
      problem "$location needs $need virtual CPUs for $limit, but only $left are left."
    else
      echo "OK: $location needs $need virtual CPUs for $limit, and $left are left."
    fi
  done
done <<<"$clusters"

((problems == 0)) || fail "Nothing was built. Ask for a higher limit in the Azure portal under Quotas > Compute, or change node_size. Then run Session down."
