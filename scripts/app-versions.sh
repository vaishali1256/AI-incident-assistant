#!/usr/bin/env bash
# Prints the image tag of every app as JSON, for Terraform.
set -euo pipefail
# shellcheck source=scripts/common.sh
source "$(dirname "$0")/common.sh"

result="{}"
for app in "${APPS[@]}"; do
  version=$(app_version "$app")
  result=$(jq -c --arg app "$app" --arg version "$version" '. + {($app): $version}' <<<"$result")
done
echo "$result"
