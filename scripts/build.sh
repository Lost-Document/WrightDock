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
# Order: $VERTICALDOCK_SIGNING_IDENTITY; whoever signed the copy that's
# installed, since that's who you allowed; an Apple Development certificate;
# the local self-signed one; then ad-hoc.
IDENTITY="${VERTICALDOCK_SIGNING_IDENTITY:-}"
HAVE="$(security find-identity -v -p codesigning | sed -n 's/.*"\(.*\)"/\1/p')"
if [[ -z "$IDENTITY" ]]; then
    BEFORE="$(codesign -dvv /Applications/VerticalDock.app 2>&1 | sed -n 's/^Authority=//p' | head -1)"
    for name in "$BEFORE" "$(grep '^Apple Development:' <<< "$HAVE" | head -1)" "PicPocket Local Signing"; do
        if [[ -n "$name" ]] && grep -qxF "$name" <<< "$HAVE"; then IDENTITY="$name"; break; fi
    done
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
