#!/usr/bin/env bash
# Waits until the image of every app is published. Runs before anything is
# built in Azure, because the images workflow may still be busy after a merge.
set -euo pipefail
# shellcheck source=scripts/common.sh
source "$(dirname "$0")/common.sh"

ghcr_login
for app in "${APPS[@]}"; do
  image=$(app_image "$app")
  for ((attempt = 1; attempt <= ${ATTEMPTS:-20}; attempt++)); do
    if docker manifest inspect "$image" >/dev/null 2>&1; then
      echo "Found $image"
      continue 2
    fi
    echo "Waiting for $image (attempt $attempt)"
    sleep "${RETRY_SECONDS:-15}"
  done
  fail "$image was never published. Nothing was built in Azure. Run the Build images workflow, then try again."
done
