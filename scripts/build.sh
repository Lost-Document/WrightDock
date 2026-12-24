#!/bin/bash
# Builds dist/VerticalDock.app with SwiftPM and signs it. No Xcode project needed.
#   --release   for Apple silicon and Intel, signed with the release certificate
set -euo pipefail
source "$(dirname "$0")/common.sh"

APP="$PWD/dist/VerticalDock.app"
RELEASE=""; [[ "${1:-}" == "--release" ]] && RELEASE=1

if [[ -n "$RELEASE" ]]; then
    # Sparkle is fetched once first; after that the two builds share nothing but the sources.
    for arch in arm64 x86_64; do
        mine=("${FLAGS[@]}"); mine[2]="$SCRATCH-$arch"; swift package resolve "${mine[@]}"
    done
    BINS=(); JOBS=()
    for arch in arm64 x86_64; do
        mine=("${FLAGS[@]}" --triple "$arch-apple-macosx14.0"); mine[2]="$SCRATCH-$arch"
        swift build -c release --product VerticalDock "${mine[@]}" & JOBS+=($!)
        BINS+=("$SCRATCH-$arch/$arch-apple-macosx/release")
    done
    for job in "${JOBS[@]}"; do wait "$job"; done
else
    swift build -c release --product VerticalDock "${FLAGS[@]}"
    BINS=("$(swift build -c release "${FLAGS[@]}" --show-bin-path)")
fi

# Signing. macOS ties the Accessibility permission to who signed the app. With
# the same identity every build, you allow it once. Unsigned ("ad-hoc"), every
# build is a stranger and macOS asks again.
# Order: $VERTICALDOCK_SIGNING_IDENTITY; whoever signed the copy that's
# installed, since that's who you allowed; the release certificate, if this Mac
# has it; an Apple Development certificate; then ad-hoc. A release is always
# signed with the release certificate, or the one named in the variable.
IDENTITY="${VERTICALDOCK_SIGNING_IDENTITY:-}"
[[ -n "$RELEASE" && -z "$IDENTITY" ]] && IDENTITY="$RELEASE_IDENTITY"
if [[ -z "$IDENTITY" ]]; then
    HAVE="$(security find-identity -v -p codesigning | sed -n 's/.*"\(.*\)"/\1/p')"
    [[ -e "$SIGN_KEYCHAIN" ]] && HAVE+=$'\n'"$RELEASE_IDENTITY"
    BEFORE="$(codesign -dvv /Applications/VerticalDock.app 2>&1 | sed -n 's/^Authority=//p' | head -1 || true)"
    for name in "$BEFORE" "$RELEASE_IDENTITY" "$(grep '^Apple Development:' <<< "$HAVE" | head -1)"; do
        if [[ -n "$name" ]] && grep -qxF "$name" <<< "$HAVE"; then IDENTITY="$name"; break; fi
    done
fi
IDENTITY="${IDENTITY:--}"
SIGN=(--force --sign "$IDENTITY")
if [[ "$IDENTITY" == "$RELEASE_IDENTITY" ]]; then
    [[ -e "$SIGN_KEYCHAIN" ]] || { echo "No release certificate on this Mac: run scripts/setup-signing.sh."; exit 1; }
    security unlock-keychain -p "$(security find-generic-password -s "$KEYCHAIN_ITEM" -w)" "$SIGN_KEYCHAIN"
    SIGN+=(--keychain "$SIGN_KEYCHAIN")
elif [[ "$IDENTITY" == "Developer ID Application:"* ]]; then
    SIGN+=(--options runtime --timestamp)   # what notarization asks for
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
lipo -create "${BINS[@]/%//VerticalDock}" -output "$APP/Contents/MacOS/VerticalDock"
if [[ -n "$RELEASE" ]]; then
    # Debug information names the folders it was built in, and so whoever built it.
    strip -S -x "$APP/Contents/MacOS/VerticalDock"
    if LC_ALL=C grep -qa "$HOME" "$APP/Contents/MacOS/VerticalDock"; then echo "The app still has paths from this Mac in it."; exit 1; fi
fi
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns LICENSE THIRD-PARTY.txt "$APP/Contents/Resources/"

# Sparkle, without what only sandboxed apps and compilers use.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
ditto "${BINS[0]}/Sparkle.framework" "$SPARKLE"
for part in XPCServices Headers PrivateHeaders Modules; do rm -rf "$SPARKLE/$part" "$SPARKLE/Versions/B/$part"; done
# From the inside out: each seal covers the ones within it.
codesign "${SIGN[@]}" "$SPARKLE/Versions/B/Autoupdate" "$SPARKLE/Versions/B/Updater.app" 2>/dev/null
codesign "${SIGN[@]}" "$SPARKLE" 2>/dev/null
codesign "${SIGN[@]}" --identifier dev.osama.verticaldock "$APP"
codesign --verify --deep --strict "$APP"

if [[ "$IDENTITY" == "-" ]]; then
    echo "WARNING: no signing identity found, signed ad-hoc. macOS will ask for Accessibility again after every build."
fi
echo "Signed with: $IDENTITY"
echo "Built: $APP ($(lipo -archs "$APP/Contents/MacOS/VerticalDock"))"
