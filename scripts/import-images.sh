#!/usr/bin/env bash
# Copies the app images into this session's registry, so the cluster needs
# nothing from outside Azure.
set -euo pipefail
here="$(dirname "$0")"
# shellcheck source=scripts/common.sh
source "$here/common.sh"
registry=$(terraform -chdir="$here/../infra" output -raw registry)

# The digest pins the exact Linux image, so the same bytes run every time.
az acr import --name "$registry" --force --image hello:1.0.0 \
  --source "mcr.microsoft.com/dotnet/samples@sha256:a0b3de3fe0a4c5e4260746c0413b5fc7ec2facab9010f912390e435f7fca8710"
echo "Copied hello:1.0.0 to $registry."

for app in "${APPS[@]}"; do
  image=$(app_image "$app")
  az acr import --name "$registry" --force --source "$image" --image "$app:${image##*:}" \
    --username "$GHCR_USER" --password "$GHCR_TOKEN"
  echo "Copied $app:${image##*:} to $registry."
done
