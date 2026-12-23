#!/usr/bin/env bash
# Builds and publishes each app image, unless this exact version exists already.
set -euo pipefail
here="$(dirname "$0")"
# shellcheck source=scripts/common.sh
source "$here/common.sh"

ghcr_login
for app in "${APPS[@]}"; do
  image=$(app_image "$app")
  if docker manifest inspect "$image" >/dev/null 2>&1; then
    echo "$image already exists."
    continue
  fi
  # The label connects the package to this repository, so its workflows can read it.
  docker build --label "org.opencontainers.image.source=https://github.com/$GITHUB_REPOSITORY" \
    --tag "$image" "$here/../apps/$app"
  docker push "$image"
done
