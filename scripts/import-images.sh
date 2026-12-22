#!/usr/bin/env bash
# Copies the app images into this session's registry. The digest pins the exact Linux
# image, so the same bytes run every time.
set -euo pipefail
here="$(dirname "$0")"
registry=$(terraform -chdir="$here/../infra" output -raw registry)

az acr import --name "$registry" --force --image hello:1.0.0 \
  --source "mcr.microsoft.com/dotnet/samples@sha256:a0b3de3fe0a4c5e4260746c0413b5fc7ec2facab9010f912390e435f7fca8710"
echo "Copied hello:1.0.0 to $registry."
