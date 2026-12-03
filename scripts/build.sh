#!/bin/bash
# Builds dist/VerticalDock.app with SwiftPM and signs it. No Xcode project needed.
set -euo pipefail
cd "$(dirname "$0")/.."

export CLANG_MODULE_CACHE_PATH="$PWD/.cache/clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.cache/swift"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$SWIFTPM_MODULECACHE_OVERRIDE"
# Build products live outside the project: inside it, something kept a second
# link to SwiftPM's build database and every build failed with a disk I/O error.
SCRATCH="$HOME/Library/Caches/VerticalDockBuild"
swift build --disable-sandbox -c release \
    --scratch-path "$SCRATCH" --cache-path "$PWD/.cache/swiftpm" --config-path "$PWD/.cache/config" --security-path "$PWD/.cache/security"

BIN="$(swift build -c release --show-bin-path --disable-sandbox --scratch-path "$SCRATCH" --cache-path "$PWD/.cache/swiftpm" --config-path "$PWD/.cache/config" --security-path "$PWD/.cache/security")/VerticalDock"
APP="$PWD/dist/VerticalDock.app"

# Signing. Vertical Dock asks for no privacy permissions (no Accessibility, no Screen
# Recording), so the rebuild-resets-permissions problem can't happen. A stable identity
# is still used when available so "Open at login" and any future permission stick.
# Order: $VERTICALDOCK_SIGNING_IDENTITY, an Apple Development cert, the local
# self-signed cert made for PicPocket, then ad-hoc.
IDENTITY="${VERTICALDOCK_SIGNING_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
    IDENTITY="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development:.*\)"/\1/p' | head -1)"
fi
if [[ -z "$IDENTITY" ]] && security find-certificate -c "PicPocket Local Signing" >/dev/null 2>&1; then
    IDENTITY="PicPocket Local Signing"
fi
IDENTITY="${IDENTITY:--}"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/VerticalDock"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign "$IDENTITY" --identifier dev.osama.verticaldock "$APP"

echo "Signed with: $IDENTITY"
echo "Built: $APP"
