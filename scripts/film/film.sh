#!/bin/bash
# Films the README's pictures: the real app and real windows, on a display of
# its own (stage.m) with the pointer and keys moved by hand.swift.
#
#   up [right]  quits your WrightDock, hides your apps, makes the stage, opens the
#           cast and a copy of WrightDock with settings and data of its own
#   down    puts everything back
#   clip <name> <seconds> [setup]   records while doing the steps on stdin
#   shot <name>                     a still of the stage, without the menu bar
#
# It takes over the pointer and keyboard, so hands off until it's done.
set -euo pipefail
cd "$(dirname "$0")/../.."
ROOT="$PWD"
T="$HOME/Library/Caches/WrightDockTools/stage"; mkdir -p "$T/out"
APP="$T/WrightDock.app/Contents/MacOS/WrightDock"
SUITE=dev.osama.verticaldock.stage
PROPS="$T/Lisbon"
CAST=com.apple.Safari,com.apple.TextEdit,com.apple.Preview,com.apple.finder,com.apple.calculator,com.apple.Dictionary,com.apple.Chess
BAR=31   # the menu bar, cropped off: it's full of your own icons

ctl() { "$APP" --ctl "$1"; }
# Where a row is, on the screen.
dump() { rm -f ~/Library/Caches/WrightDock-dump.txt; ctl dump; sleep 0.2; cat ~/Library/Caches/WrightDock-dump.txt; }
visible() { osascript -e 'tell application "System Events" to get name of every process whose background only is false and visible is true' | sed 's/, /\n/g'; }

# The app as it is, built to film (see Home.swift), signed like the installed
# copy so it has its Accessibility permission.
build() {
    (source scripts/common.sh; FLAGS[2]="$SCRATCH-demo"; swift build -c release --product WrightDock -Xswiftc -DDEMO "${FLAGS[@]}" | tail -1
     rm -rf "$T/WrightDock.app"; ditto /Applications/WrightDock.app "$T/WrightDock.app"
     cp "$SCRATCH-demo/release/WrightDock" "$APP")
    codesign --force --sign "$(codesign -dvv /Applications/WrightDock.app 2>&1 | sed -n 's/^Authority=//p' | head -1)" --identifier dev.osama.verticaldock "$T/WrightDock.app" 2>/dev/null
}
start() { open -n --env WRIGHTDOCK_CAST=$CAST "$T/WrightDock.app"; sleep 2.5; }

up() {
    build
    clang -fobjc-arc -framework Cocoa -Wl,-undefined,dynamic_lookup scripts/film/stage.m -o "$T/stage"
    swiftc -O scripts/film/hand.swift -o "$T/hand" & swiftc -O scripts/film/frames.swift -o "$T/windows" & wait
    [[ -e "$T/up" ]] && { echo "It's up already."; exit 1; }
    "$T/windows" save "$T/places.txt"
    visible > "$T/visible.txt"
    osascript -e 'tell application "System Events" to get name of first process whose frontmost is true' > "$T/front.txt"
    osascript -e 'tell application "System Events" to tell appearance preferences to get dark mode' > "$T/dark.txt"
    touch "$T/up"
    pkill -x WrightDock || true
    while pgrep -xq WrightDock; do sleep 0.1; done
    osascript -e 'tell application "System Events" to set visible of (every process whose background only is false and name is not "Finder") to false' >/dev/null 2>&1 || true
    osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false'
    "$T/stage" ${1:-} > "$T/stage.log" 2>&1 &
    disown
    for _ in $(seq 50); do grep -q ready "$T/stage.log" && break; sleep 0.2; done
    grep -q ready "$T/stage.log" || { cat "$T/stage.log"; down; exit 1; }
    rm -rf "$PROPS"; cp -R scripts/film/props/Lisbon "$PROPS"
    rm -rf "$HOME/Library/Application Support/VerticalDock/stage"
    mkdir -p "$HOME/Library/Application Support/VerticalDock/stage"
    defaults delete $SUITE >/dev/null 2>&1 || true
    defaults write $SUITE v2.debug -bool true
    defaults write $SUITE v2.hideSystemDock -bool true
    python3 -I - "$PROPS" > "$HOME/Library/Application Support/VerticalDock/stage/dock.json" <<'P'
import json, sys, uuid
def app(name, path): return {"app": {"name": name, "path": path}, "children": [], "id": str(uuid.uuid4()).upper(), "isDivider": False, "isOpen": True}
s = "/System/Applications/"
print(json.dumps([app("Finder", "/System/Library/CoreServices/Finder.app"), app("Safari", "/Applications/Safari.app"), app("TextEdit", s + "TextEdit.app"),
                  app("Preview", s + "Preview.app"), app("Calculator", s + "Calculator.app"), app("Dictionary", s + "Dictionary.app"), app("Lisbon", sys.argv[1])]))
P
    (cd "$PROPS" && exec python3 -I -m http.server 8028 --bind 127.0.0.1 >/dev/null 2>&1) & disown
    sleep 1
    open -g -a Safari "http://localhost:8028/Lisbon%20by%20tram.html"
    open -g -a TextEdit "$PROPS/Packing list.rtf"
    open -g -a Preview "$PROPS/Tram map.png"
    open -g -a Calculator
    osascript -e "with timeout of 10 seconds
        tell application \"Finder\"
        open (POSIX file \"$PROPS\" as alias)
        delay 0.5
        set toolbar visible of window 1 to false
        set current view of window 1 to icon view
        end tell
        end timeout" >/dev/null
    osascript -e 'tell application "Finder" to get pathbar visible of window 1' > "$T/pathbar.txt"
    osascript -e 'tell application "Finder" to set pathbar visible of window 1 to false'
    sleep 1.5
    osascript scripts/film/tidy.applescript > "$T/hid.txt"
    start
}

down() {
    pkill -x WrightDock || true
    while pgrep -xq WrightDock; do sleep 0.1; done
    # What was hidden in Safari and Finder is shown again before they close.
    if [[ -s "$T/hid.txt" ]]; then
        local show=(); while IFS= read -r l; do [[ -n "$l" ]] && show+=("${l/Hide/Show}"); done < "$T/hid.txt"
        [[ ${#show[@]} -gt 0 ]] && osascript scripts/film/tidy.applescript "${show[@]}" >/dev/null || true
        osascript -e 'tell application "System Events" to set frontmost of process "Safari" to true' -e 'delay 0.4' -e 'tell application "System Events" to keystroke "w" using {command down, shift down}' || true
        rm "$T/hid.txt"
    fi
    pkill -f "http.server 8028" || true
    osascript -e "tell application \"Finder\" to set pathbar visible of window \"Lisbon\" to $(cat "$T/pathbar.txt" 2>/dev/null || echo false)" >/dev/null 2>&1 || true
    osascript -e 'tell application "Finder" to close window "Lisbon"' >/dev/null 2>&1 || true
    for a in Safari TextEdit Preview Calculator Dictionary Chess; do pgrep -xq $a && osascript -e "quit app \"$a\" saving no" >/dev/null 2>&1; done || true
    pkill -x stage || true
    sleep 2
    osascript -e "tell application \"System Events\" to tell appearance preferences to set dark mode to $(cat "$T/dark.txt")"
    while IFS= read -r a; do osascript -e "tell application \"System Events\" to set visible of process \"$a\" to true" >/dev/null 2>&1 || true; done < "$T/visible.txt"
    osascript -e "tell application \"System Events\" to set frontmost of process \"$(cat "$T/front.txt")\" to true" || true
    open /Applications/WrightDock.app
    rm -f "$T/up"
    sleep 2
    # A window of a hidden app keeps its place on the display that's gone.
    "$T/windows" restore "$T/places.txt"
}

shot() { screencapture -x -D1 "$T/out/$1.full.png"; ffmpeg -v error -y -i "$T/out/$1.full.png" -vf "crop=iw:ih-$((BAR * 2)):0:$((BAR * 2))" "$T/out/$1.png"; rm "$T/out/$1.full.png"; }

clutter() { osascript scripts/film/place.applescript Finder 60 420 420 260 Preview 330 50 420 380 TextEdit 60 60 430 380 Calculator 700 330 0 0 Safari 240 190 600 480; }

# One window, or an open menu, by itself.
window() { screencapture -x -o -l"$("$T/windows" id "$2" ${3:-})" "$T/out/$1.png"; }

clip() {
    rm -f "$T/out/$1.mov"
    screencapture -x -v -C -D1 -V $(($2 + 3)) "$T/out/$1.mov" & local rec=$!
    sleep 1.2
    "$T/hand"
    wait $rec
}

"$@"
