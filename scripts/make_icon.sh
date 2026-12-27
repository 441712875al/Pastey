#!/usr/bin/env bash
# Build assets/AppIcon.icns from scripts/make_icon.swift (requires Xcode command line tools).
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
swift scripts/make_icon.swift "$TMP/AppIcon.iconset"
iconutil -c icns "$TMP/AppIcon.iconset" -o assets/AppIcon.icns
echo "wrote assets/AppIcon.icns"
