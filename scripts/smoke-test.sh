#!/usr/bin/env bash
# Waits until Flux reports that every app in every cluster is healthy. It asks
# Azure, not the cluster, so the pipeline needs no access to Kubernetes.
set -euo pipefail
here="$(dirname "$0")"
# shellcheck source=scripts/common.sh
source "$here/common.sh"

clusters=$(terraform -chdir="$here/../infra" output -json clusters | jq -r '.[] | [.name, .id] | @tsv')
[[ -n "$clusters" ]] || fail "Terraform reports no clusters."

while IFS=$'\t' read -r name id; do
  url="https://management.azure.com$id/providers/Microsoft.KubernetesConfiguration/fluxConfigurations/apps?api-version=2023-05-01"
  state=""
  for ((attempt = 1; attempt <= ${ATTEMPTS:-40}; attempt++)); do
    state=$(az rest --method get --url "$url" --query properties.complianceState --output tsv)
    [[ "$state" == "Compliant" ]] && break
    echo "$name: $state (attempt $attempt)" >&2
    sleep "${RETRY_SECONDS:-30}"
  done
  if [[ "$state" != "Compliant" ]]; then
    az rest --method get --url "$url" --query "properties.statuses[].statusConditions[].message" --output tsv >&2
    fail "The apps on $name did not become healthy."
  fi
  echo "- $name: every app is healthy"
done <<<"$clusters"
