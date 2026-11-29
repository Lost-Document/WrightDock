#!/bin/bash
# Redraws the app icon from scripts/make-icon.swift into Resources/AppIcon.icns.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$PWD/.cache/clang"
swiftc -module-cache-path "$PWD/.cache/clang" scripts/make-icon.swift -o "$WORK/make-icon"
"$WORK/make-icon" "$WORK/AppIcon.iconset"
iconutil -c icns "$WORK/AppIcon.iconset" -o Resources/AppIcon.icns
cp "$WORK/AppIcon.iconset/icon_512x512@2x.png" Resources/AppIcon-preview.png
echo "Wrote Resources/AppIcon.icns"
