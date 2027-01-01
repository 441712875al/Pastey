#!/usr/bin/env bash
# 基于 assets/AppIconSource.png 生成标准 macOS 图标文件 assets/AppIcon.icns。
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
swift scripts/make_icon.swift "$TMP/AppIcon.iconset" "assets/AppIconSource.png" "docs/screenshots/icon.png"
iconutil -c icns "$TMP/AppIcon.iconset" -o assets/AppIcon.icns
echo "wrote assets/AppIcon.icns"
