#!/usr/bin/env bash
# Shared settings. The other scripts load this file.
# shellcheck disable=SC2034
PROJECT="incident-assistant"
STATE_GROUP="rg-aia-state"
STATE_CONTAINER="tfstate"
STATE_KEY="session.tfstate"
LOCATION="eastus2"
GRANT_ROLE="Role Based Access Control Administrator"
ALERT_APP="$PROJECT-alerts"
WEB_APP="$PROJECT-web"
CLUSTER_ROLE="Azure Kubernetes Service RBAC Cluster Admin"

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

# Prints the value of one tag on the state group, or nothing.
state_tag() {
  az group show --name "$STATE_GROUP" --query "tags.\"$1\"" --output tsv
}

state_exists() {
  local answer
  answer=$(az group exists --name "$STATE_GROUP") || fail "Could not ask Azure about $STATE_GROUP."
  [[ "$answer" == "true" ]]
}

state_account() {
  az storage account list --resource-group "$STATE_GROUP" --query "[0].name" --output tsv
}

APPS=(shop worker web runner)

# The tag is Git's own fingerprint of the app's folder. The same code always
# has the same tag, and any change gives a new one.
app_version() {
  git -C "$(dirname "${BASH_SOURCE[0]}")/.." rev-parse "HEAD:apps/$1"
}

# Address of an app image in GitHub's registry, which allows only small letters.
app_image() {
  local version
  version=$(app_version "$1") || fail "apps/$1 is not in this commit."
  echo "ghcr.io/${GITHUB_REPOSITORY,,}/$1:$version"
}

# For commands that depend on services outside this repository.
try_again() {
  local attempt
  for attempt in 1 2 3; do
    "$@" && return
    ((attempt == 3)) || sleep "${RETRY_SECONDS:-30}"
  done
  fail "This kept failing: $*"
}

# Runs a command with one registry after the other in the variable BASES. Both
# hold the same official images, and GitHub's shared machines often reach the
# download limit of one of them.
with_bases() {
  local BASES
  for BASES in public.ecr.aws/docker/library mirror.gcr.io/library; do
    "$@" && return
    echo "This did not work with $BASES." >&2
  done
  return 1
}

build_image() {
  docker build --build-arg "BASES=$BASES" "$@"
}

ghcr_login() {
  docker login ghcr.io --username "$GHCR_USER" --password-stdin <<<"$GHCR_TOKEN" >/dev/null 2>&1 ||
    fail "Could not sign in to ghcr.io."
}
