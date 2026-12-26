#!/usr/bin/env bash
# Gives the app your own identifiers (Apple needs them to be unique).  bash scripts/set-id.sh com.yourname.atrio
set -euo pipefail
new="${1:-}"
[[ "$new" =~ ^[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z0-9-]+)+$ ]] || { echo "usage: bash scripts/set-id.sh com.yourname.atrio"; exit 1; }
cd "$(dirname "$0")/../ios"
grep -rl 'com\.example\.atrio' . | while read -r f; do NEW="$new" perl -pi -e 's/com\.example\.atrio/$ENV{NEW}/g' "$f"; echo "updated $f"; done
