#!/usr/bin/env bash
# Prints expired=true when a session has passed its expiry time.
set -euo pipefail
# shellcheck source=scripts/common.sh
source "$(dirname "$0")/common.sh"

expired=false
if state_exists; then
  expires=$(state_tag expires-at)
  # A missing or unreadable time counts as expired, so nothing can stay on forever.
  if ! deadline=$(date -u -d "${expires:-missing}" +%s 2>/dev/null) || (($(date -u +%s) >= deadline)); then
    expired=true
  fi
  echo "Session expires at ${expires:-unknown}. Expired: $expired." >&2
else
  echo "No session is running." >&2
fi
echo "expired=$expired"
