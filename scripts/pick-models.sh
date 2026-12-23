#!/usr/bin/env bash
# Prints the AI models to deploy, as JSON for Terraform. New subscriptions have
# no quota for some models, so this takes the first one that Azure offers in
# the region, is not about to retire, and has quota left.
# Usage: pick-models.sh <practice|demo>
set -euo pipefail
here="$(dirname "$0")"
# shellcheck source=scripts/common.sh
source "$here/common.sh"

size="${1:?size is required}"
# Best first. All of them can answer in a fixed JSON format, which the app needs.
diagnosis="gpt-5.4-mini gpt-5-mini gpt-4.1-mini o4-mini gpt-4.1 gpt-4o-mini"
embeddings="text-embedding-3-small"
least=10  # Thousands of tokens a minute. Below this, one incident would wait.
most=100  # Enough for the scoring test.

region=$(grep -E '^regions' "$here/../infra/envs/$size.tfvars" | grep -oE '"[a-z0-9]+"' | head -n 1 | tr -d '"')
work=$(mktemp -d)

load() {
  [[ -s "$work/models" ]] && return
  az cognitiveservices model list --location "$region" --output json >"$work/models" ||
    fail "Could not list the AI models in $region."
  az cognitiveservices usage list --location "$region" --output json >"$work/usage" ||
    fail "Could not read the AI quota in $region."
}

# Prints name|version|capacity for each usable model among the wanted ones.
usable() {
  jq -nr --arg wanted "$1" --argjson least "$least" --argjson most "$most" \
    --arg soon "$(date -u -d '+7 days' +%Y-%m-%dT%H:%M:%SZ)" \
    --slurpfile models "$work/models" --slurpfile usage "$work/usage" '
    ($wanted | split(" "))[] as $name
    | [$models[0][] | select(.kind == "AIServices" or .kind == "OpenAI") | .model
        | select(.name == $name) | . as $model
        | .skus[]? | select(.name == "GlobalStandard")
        | select((.deprecationDate // "9999") > $soon)
        | {version: $model.version, usage: .usageName}]
      | unique | sort_by(.version) | reverse
    | .[] as $offer
    | ([$usage[0][] | select(.name.value == $offer.usage) | (.limit | tonumber) - (.currentValue | tonumber)][0] // 0
        | floor) as $left
    | select($left >= $least)
    | "\($name)|\($offer.version)|\([$left, $most] | min)"'
}

pick() {
  local tag="$1" wanted="$2" choice
  choice=$(state_tag "$tag")
  if [[ "$choice" != *"|"*"|"* ]]; then
    load
    choice=$(usable "$wanted" | head -n 1)
    if [[ -z "$choice" ]]; then
      echo "AI quota in $region that is above zero:" >&2
      jq -r '.[] | select((.limit | tonumber) > 0) | "  \(.name.value): \(.currentValue) of \(.limit) used"' "$work/usage" >&2
      fail "This subscription has no usable quota for: $wanted. Nothing was built. Ask for quota in the Azure portal under Foundry > Quota, then run Session up again."
    fi
    az group update --name "$STATE_GROUP" --set "tags.$tag=$choice" --output none
  fi
  jq -Rc 'split("|") | {name: .[0], version: .[1], capacity: (.[2] | tonumber)}' <<<"$choice"
}

first=$(pick ai-diagnosis "$diagnosis")
second=$(pick ai-embeddings "$embeddings")
jq -nc --argjson diagnosis "$first" --argjson embeddings "$second" '{diagnosis: $diagnosis, embeddings: $embeddings}'
