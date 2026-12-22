#!/usr/bin/env bash
# Prints the first machine size this subscription can use for the cluster, in
# every zone and every region of the session. New subscriptions are often
# refused some sizes, and which ones differs from one subscription to another.
# Usage: pick-size.sh <practice|demo>
set -euo pipefail
here="$(dirname "$0")"
# shellcheck source=scripts/common.sh
source "$here/common.sh"

size="${1:?size is required}"
nodes=3
# General purpose sizes with 2 virtual CPUs and 8 GB of memory, best first.
# The last three are burstable: fine for practice, slower under steady load.
wanted="Standard_D2s_v5 Standard_D2as_v5 Standard_D2s_v6 Standard_D2as_v6
  Standard_D2ds_v5 Standard_D2ads_v5 Standard_D2ds_v6 Standard_D2ads_v6
  Standard_D2s_v4 Standard_D2as_v4 Standard_D2ds_v4 Standard_D2s_v3
  Standard_B2s_v2 Standard_B2as_v2 Standard_B2ms"

# Prints the wanted sizes that one region allows, best first.
usable() {
  local skus usage
  skus=$(mktemp)
  usage=$(mktemp)
  az vm list-skus --location "$1" --resource-type virtualMachines --all --output json >"$skus" ||
    fail "Could not list machine sizes in $1."
  az vm list-usage --location "$1" --output json >"$usage" || fail "Could not read the limits in $1."
  jq -nr --arg wanted "$wanted" --argjson nodes "$nodes" --slurpfile skus "$skus" --slurpfile usage "$usage" '
    def left($name): [$usage[0][] | select((.name.value | ascii_downcase) == ($name | ascii_downcase))
      | (.limit | tonumber) - (.currentValue | tonumber)][0] // 0;
    ($wanted | [splits("\\s+")]) as $order
    | $order[] as $name
    | [$skus[0][] | select(.name == $name)][0]
    | select(. != null)
    | select([.restrictions[]? | select(.type == "Location")] | length == 0)
    | ([.locationInfo[0].zones[]?] - [.restrictions[]? | select(.type == "Zone") | .restrictionInfo.zones[]?]) as $open
    | select((["1", "2", "3"] - $open) | length == 0)
    | ([.capabilities[] | select(.name == "vCPUs") | .value | tonumber][0] * $nodes) as $need
    | select(left("cores") >= $need and left(.family) >= $need)
    | .name' || fail "Could not read the answer for $1."
}

# Keep the size of a running session, so extending it never replaces nodes.
if state_exists; then
  kept=$(state_tag node-size)
  if [[ "$kept" == Standard_* ]]; then
    echo "$kept"
    exit 0
  fi
fi

regions=$(sed -n 's/^regions *= *\[\(.*\)\].*/\1/p' "$here/../infra/envs/$size.tfvars" | tr -d '"' | tr ',' ' ')
[[ -n "$regions" ]] || fail "No regions found for $size."

# Keep only the sizes that every region allows, still best first.
common=""
first=true
for region in $regions; do
  here_ok=$(usable "$region")
  echo "$region allows: ${here_ok//$'\n'/, }" >&2
  if [[ "$first" == true ]]; then
    common="$here_ok"
    first=false
  else
    common=$(grep -Fx -f <(echo "$here_ok") <<<"$common" || true)
  fi
done
choice=$(head -n 1 <<<"$common")

if [[ -z "$choice" ]]; then
  echo "No size works in: $regions. Looking at other regions, which takes a minute." >&2
  for region in centralus westus3 westus2 eastus southcentralus canadacentral; do
    other=$(usable "$region")
    echo "- $region allows: ${other//$'\n'/, }" >&2
  done
  fail "Nothing was built. Change the regions in infra/envs/$size.tfvars to one that allows a size, or ask for a higher limit in the Azure portal under Quotas > Compute."
fi

az group update --name "$STATE_GROUP" --set "tags.node-size=$choice" --output none
echo "$choice"
