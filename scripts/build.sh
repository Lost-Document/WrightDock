#!/bin/bash
# Builds dist/VerticalDock.app with SwiftPM and signs it. No Xcode project needed.
set -euo pipefail
source "$(dirname "$0")/common.sh"

swift build -c release "${FLAGS[@]}"
BIN="$(swift build -c release "${FLAGS[@]}" --show-bin-path)/VerticalDock"
APP="$PWD/dist/VerticalDock.app"

# Signing. macOS ties the Accessibility permission to who signed the app. With
# the same identity every build, you allow it once. Unsigned ("ad-hoc"), every
# build is a stranger and macOS asks again.
# Order: $VERTICALDOCK_SIGNING_IDENTITY, an Apple Development certificate, the
# local self-signed "PicPocket Local Signing" certificate, then ad-hoc.
IDENTITY="${VERTICALDOCK_SIGNING_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
    IDENTITY="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development:.*\)"/\1/p' | head -1)"
fi
if [[ -z "$IDENTITY" ]] && security find-identity -v -p codesigning | grep -q "PicPocket Local Signing"; then
    IDENTITY="PicPocket Local Signing"
fi
IDENTITY="${IDENTITY:--}"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/VerticalDock"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign "$IDENTITY" --identifier dev.osama.verticaldock "$APP"

if [[ "$IDENTITY" == "-" ]]; then
    echo "WARNING: no signing identity found, signed ad-hoc. macOS will ask for Accessibility again after every build."
fi
echo "Signed with: $IDENTITY"
echo "Built: $APP"
