#!/usr/bin/env bash
# Puts the four hub pages inside the iPhone app. Run before building it.
set -euo pipefail
R="$(cd "$(dirname "$0")/.." && pwd)"; T="$R/ios/ClaudeVision/Hub"; mkdir -p "$T"
for h in sistemas trabajo banca ocio; do cp "$R/hub/ui/$h.html" "$T/hub-$h.html"; done
cp "$R/hub/vendor/leaflet/leaflet.js" "$R/hub/vendor/leaflet/leaflet.css" "$T/"
echo "pages copied"
