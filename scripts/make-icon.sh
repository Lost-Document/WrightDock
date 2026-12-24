#!/bin/bash
# Redraws the app icon from scripts/make-icon.swift into Resources/AppIcon.icns.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$PWD/.cache/clang"
# Compiled together with the mark; top-level code has to be in a main.swift.
cp scripts/make-icon.swift "$WORK/main.swift"
swiftc -module-cache-path "$PWD/.cache/clang" Sources/DockCore/BrandMark.swift "$WORK/main.swift" -o "$WORK/make-icon"
"$WORK/make-icon" "$WORK/AppIcon.iconset"
iconutil -c icns "$WORK/AppIcon.iconset" -o Resources/AppIcon.icns
cp "$WORK/AppIcon.iconset/icon_512x512@2x.png" Resources/AppIcon-preview.png
echo "Wrote Resources/AppIcon.icns"
