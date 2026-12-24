#!/bin/bash
# Checks updating for real, start to finish: a throwaway app at version 1.0.0
# finds 1.0.1 in a feed on this Mac, checks its signatures, swaps itself and
# opens again. Then the same with a tampered image, which has to be refused.
# It has its own bundle id and no window, so your dock isn't involved.
set -euo pipefail
source "$(dirname "$0")/common.sh"
FLAGS[2]="$SCRATCH-demo"
swift build -c release --product VerticalDock -Xswiftc -DDEMO "${FLAGS[@]}" | tail -1
BIN="$SCRATCH-demo/release" ID="dev.osama.verticaldock.updatecheck"
WORK="$(mktemp -d)"; SERVER=""
cleanup() {
    [[ -n "$SERVER" ]] && kill "$SERVER" 2>/dev/null
    pkill -f "$WORK/" 2>/dev/null || true
    defaults delete "$ID" 2>/dev/null || true
    rm -rf "$WORK" "$HOME/Library/Caches/$ID" "$HOME/Library/HTTPStorages/$ID"
}
trap cleanup EXIT
security unlock-keychain -p "$(security find-generic-password -s "$KEYCHAIN_ITEM" -w)" "$SIGN_KEYCHAIN"
TOOLS="$(sparkle_tools)"
PORT=$(( 20000 + RANDOM % 20000 ))

app() { # folder, version, build
    local app="$1/VDUpdateCheck.app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks"
    cp "$BIN/VerticalDock" "$app/Contents/MacOS/"; ditto "$BIN/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
    cp Resources/Info.plist "$app/Contents/"
    local set=(/usr/libexec/PlistBuddy -c)
    "${set[@]}" "Set :CFBundleIdentifier $ID" -c "Set :CFBundleShortVersionString $2" -c "Set :CFBundleVersion $3" \
        -c "Set :SUFeedURL http://127.0.0.1:$PORT/appcast.xml" -c "Add :VDCheckLog string $WORK/log" \
        -c "Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true" "$app/Contents/Info.plist"
    codesign --force --deep --keychain "$SIGN_KEYCHAIN" --sign "$RELEASE_IDENTITY" "$app" 2>/dev/null
}
app "$WORK/new" 1.0.1 2
mkdir "$WORK/feed"
hdiutil create -quiet -volname VDUpdateCheck -srcfolder "$WORK/new" -format UDZO "$WORK/feed/app.dmg" 2>/dev/null
(umask 077; "$TOOLS/generate_keys" --account "$UPDATE_KEY" -x "$WORK/key" >/dev/null)
"$TOOLS/generate_appcast" --ed-key-file "$WORK/key" --maximum-deltas 0 --download-url-prefix "http://127.0.0.1:$PORT/" "$WORK/feed" >/dev/null
rm "$WORK/key"
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$WORK/feed" >/dev/null 2>"$WORK/asked" & SERVER=$!; disown

FAIL=0
try() { # what, the version it should end on
    : > "$WORK/log"; rm -rf "$WORK/old"; app "$WORK/old" 1.0.0 1
    defaults delete "$ID" 2>/dev/null || true
    open -g -n "$WORK/old/VDUpdateCheck.app"
    local i; for i in $(seq 1 50); do grep -q "running 1.0.1" "$WORK/log" && break; sleep 0.5; [[ "$2" == 1.0.0 && $i -ge 24 ]] && break; done
    local now; now="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$WORK/old/VDUpdateCheck.app/Contents/Info.plist")"
    if [[ "$now" == "$2" ]] && codesign --verify --deep --strict "$WORK/old/VDUpdateCheck.app"; then echo "  ok    $1"; else echo "  FAIL  $1 (it's $now)"; sed 's/^/        /' "$WORK/log"; FAIL=1; fi
    pkill -f "$WORK/old/" 2>/dev/null || true; sleep 0.5
}
try "an old copy updates itself and opens again" 1.0.1
grep -q "running 1.0.1" "$WORK/log" || { echo "  FAIL  the new version didn't open"; FAIL=1; }
printf 'x' | dd of="$WORK/feed/app.dmg" bs=1 seek=5000 conv=notrunc 2>/dev/null
: > "$WORK/asked"
try "a changed image is refused" 1.0.0
grep -q "GET /app.dmg" "$WORK/asked" || { echo "  FAIL  it never fetched the changed image, so nothing was refused"; FAIL=1; }
exit $FAIL
