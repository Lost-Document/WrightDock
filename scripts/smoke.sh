#!/bin/bash
# Checks the running dock against the real Mac: windows, picks, Back, the
# switcher, halves, a saved layout, opening and closing, rows holding still.
#
# It drives the dock through its debug channel and uses one scratch TextEdit
# window, so your own windows aren't moved. For about a minute Solo and "Click
# again puts it away" are switched off and TextEdit comes forward now and then;
# both settings are put back at the end, and so is the app you were in.
#
#   scripts/smoke.sh            checks the copy that's running
#   scripts/smoke.sh --crash    also kills the dock hard, to check that the
#                               macOS Dock and Tab come back, then reopens it
#   scripts/smoke.sh --only Splits,Search
#                               just those parts (they take turns with the same
#                               dock and keyboard, so never two at once)
set -uo pipefail
ONLY=""; [[ "${1:-}" == "--only" ]] && ONLY=",${2:-},"
want() { [[ -z "$ONLY" || "$ONLY" == *",$1,"* ]]; }
cd "$(dirname "$0")/.."

APP="$(pgrep -fl 'WrightDock.app/Contents/MacOS/WrightDock$' | head -1 | cut -d' ' -f2-)"
if [[ -z "$APP" ]]; then echo "WrightDock isn't running."; exit 1; fi
DUMP="$HOME/Library/Caches/WrightDock-dump.txt"
WORK="$(mktemp -d)"
TE="app:/System/Applications/TextEdit.app"
PASS=0; FAIL=0; CA=""

# Commands for the window in front are only sent while that's the scratch one:
# if you've gone to another app meanwhile, your window isn't touched.
ctl() {
    if [[ "$1" == tilefront:* && "$(front)" != "TextEdit" ]]; then echo "        (left out $1: $(front) is in front)"; return; fi
    "$APP" --ctl "$1"
}
dump() { rm -f "$DUMP"; ctl dump; for _ in 1 2 3 4 5 6 7 8 9 10; do [[ -s "$DUMP" ]] && break; sleep 0.1; done; }
field() { dump; grep -o "$1=[^ ]*" "$DUMP" | head -1 | cut -d= -f2-; }
has() { dump; grep -q -- "$1" "$DUMP"; }
front() { osascript -e 'tell application "System Events" to get name of first process whose frontmost is true' 2>/dev/null; }
tewidth() { osascript -e 'tell application "System Events" to tell process "TextEdit" to get item 1 of (get size of window 1)' 2>/dev/null; }
tey() { osascript -e 'tell application "System Events" to tell process "TextEdit" to get item 2 of (get position of window 1)' 2>/dev/null; }
tex() { osascript -e 'tell application "System Events" to tell process "TextEdit" to get item 1 of (get position of window 1)' 2>/dev/null; }
ok() { if eval "$2"; then PASS=$((PASS + 1)); echo "  ok    $1"; else FAIL=$((FAIL + 1)); echo "  FAIL  $1"; echo "        (in front: $(front); the dock says: $(grep -o 'front=[0-9/]*' "$DUMP" 2>/dev/null | head -1) $(grep -o 'expanded=[a-z]* key=[a-z]*' "$DUMP" 2>/dev/null | head -1))"; fi; }
# For things the Mac does in its own time: looks for up to five seconds.
soon() { local n; for n in 1 2 3 4 5 6 7 8 9 10; do if eval "$2"; then break; fi; sleep 0.5; done; ok "$1" "$2"; }
near() { [[ -n "$1" && -n "$2" ]] && (( $1 - $2 <= 3 && $2 - $1 <= 3 )); }

defaults write dev.osama.verticaldock v2.debug -bool true
SOLO="$(defaults read dev.osama.verticaldock v2.solo 2>/dev/null || echo 0)"
FOLLOW="$(defaults read dev.osama.verticaldock v2.soloFollows 2>/dev/null || echo 1)"
AGAIN="$(defaults read dev.osama.verticaldock v2.clickAgainPutsAway 2>/dev/null || echo 0)"
GAP="$(defaults read dev.osama.verticaldock v2.gap 2>/dev/null || echo none)"
SNAP="$(defaults read dev.osama.verticaldock v2.snap 2>/dev/null || echo 1)"
WIDTH="$(defaults read dev.osama.verticaldock v2.width 2>/dev/null || echo regular)"
DENSITY="$(defaults read dev.osama.verticaldock v2.density 2>/dev/null || echo regular)"
EDGE="$(defaults read dev.osama.verticaldock v2.edge 2>/dev/null || echo right)"
HOVER="$(defaults read dev.osama.verticaldock v2.openOnHover 2>/dev/null || echo 1)"
RED="$(defaults read dev.osama.verticaldock v2.redQuits 2>/dev/null || echo 0)"
GREEN="$(defaults read dev.osama.verticaldock v2.greenFills 2>/dev/null || echo 0)"
KEPT="$(defaults export dev.osama.verticaldock - | python3 -c "import plistlib,sys;print('|'.join(plistlib.loads(sys.stdin.buffer.read()).get('v2.fullScreenApps',[])))" 2>/dev/null)"
ADDED="$(defaults read dev.osama.verticaldock v2.tileAdded 2>/dev/null || echo 1)"
BARS="$(defaults read dev.osama.verticaldock v2.handles 2>/dev/null || echo 1)"
ROOM="$(defaults read dev.osama.verticaldock v2.makeRoom 2>/dev/null || echo 1)"
ORDER="$(defaults export dev.osama.verticaldock - | python3 -c "import plistlib,sys;print('|'.join(plistlib.loads(sys.stdin.buffer.read()).get('v2.order',[])))" 2>/dev/null)"
WAS="$(front)"

# Takes apart the splits made here: new since the start, with TextEdit in them. Never yours.
ids() { dump; grep -o 'split:[A-F0-9-]*' "$DUMP" | sort -u; }
SPLITS="$(ids)"
unsplit() {
    local r
    for r in $(comm -13 <(echo "$SPLITS") <(ids)); do
        awk -v id="$r" 'index($0, id) {on = 1; print; next} on && / pane=/ {print; next} {on = 0}' "$DUMP" | grep -q "TextEdit\|vd-" && { ctl "ungroup:$r"; sleep 0.6; dump; }
    done
}

cleanup() {
    ctl pointer: >/dev/null 2>&1
    # Rows a stopped run left behind.
    dump; for r in $(grep -o 'layout:[A-F0-9-]*  "VDS[a-z]*2\{0,1\}"' "$DUMP" | cut -d' ' -f1); do ctl "remove:$r"; sleep 0.2; done
    unsplit
    osascript -e 'quit app "TextEdit" saving no' >/dev/null 2>&1
    pgrep -xq Calculator && [[ -n "$CA" ]] && { osascript -e 'quit app "Calculator"' >/dev/null 2>&1; true; }
    [[ "$SOLO" == "1" ]] && ctl set:solo=true || ctl set:solo=false
    [[ "$FOLLOW" == "1" ]] && ctl set:soloFollows=true || ctl set:soloFollows=false
    [[ "$AGAIN" == "1" ]] && ctl set:clickAgain=true || ctl set:clickAgain=false
    [[ "$SNAP" == "1" ]] && ctl set:snap=true || ctl set:snap=false
    [[ "$HOVER" == "1" ]] && ctl set:hover=true || ctl set:hover=false
    [[ "$RED" == "1" ]] && ctl set:redQuits=true || ctl set:redQuits=false
    [[ "$GREEN" == "1" ]] && ctl set:greenFills=true || ctl set:greenFills=false
    ctl "set:fullScreenApps=${KEPT:--}"
    [[ "$ROOM" == "1" ]] && ctl set:makeRoom=true || ctl set:makeRoom=false
    [[ "$ADDED" == "1" ]] && ctl set:tileAdded=true || ctl set:tileAdded=false
    [[ "$BARS" == "1" ]] && ctl set:handles=true || ctl set:handles=false
    ctl "order:$ORDER"
    ctl "set:gap=$GAP"; ctl "set:width=$WIDTH"; ctl "set:density=$DENSITY"; ctl "set:edge=$EDGE"
    [[ -n "$WAS" ]] && osascript -e "tell application \"$WAS\" to activate" >/dev/null 2>&1
    sleep 0.3
    defaults delete dev.osama.verticaldock v2.debug >/dev/null 2>&1
    rm -rf "$WORK"
}
trap cleanup EXIT

dump
if ! [[ -s "$DUMP" ]]; then echo "The dock didn't answer. Is this build new enough to have the debug channel?"; exit 1; fi
ok "Accessibility is allowed" 'has "access=true"'
ctl set:solo=false; ctl set:soloFollows=false; ctl set:clickAgain=false; ctl set:gap=none; ctl set:snap=true
# Your own windows are never moved: making room is only on where it's checked, with everything else hidden.
ctl set:makeRoom=false; ctl set:hover=true

echo "Windows"
echo scratch > "$WORK/vd-smoke.txt"
open -a TextEdit "$WORK/vd-smoke.txt"
# Waits for the row itself: a busy Mac can take a while to start an app.
for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do sleep 1; has "\[front\] $TE" && break; done; sleep 1
ok "a started app gets a row" "has '$TE'"
soon "and is marked in front" "has '\[front\] $TE'"

VIS="$(dump; grep -o 'visible=([^)]*)' "$DUMP" | tail -1)"
AREA_X="$(echo "$VIS" | sed -E 's/visible=\(([0-9.]+), .*/\1/' | cut -d. -f1)"
AREA_Y=$(( $(dump; sed -n 2p "$DUMP" | sed -E 's/.*screen=\(0.0, 0.0, [0-9.]+, ([0-9]+).*/\1/') - $(echo "$VIS" | sed -E 's/visible=\([0-9.]+, [0-9.]+, [0-9.]+, ([0-9]+).*/\1/') ))
AREA_H="$(echo "$VIS" | sed -E 's/visible=\([0-9.]+, [0-9.]+, [0-9.]+, ([0-9]+).*/\1/')"
SCREEN_W="$(sed -n 2p "$DUMP" | sed -E 's/.*screen=\(0.0, 0.0, ([0-9]+).*/\1/')"
AREA_W="$(echo "$VIS" | sed -E 's/visible=\([0-9.]+, [0-9.]+, ([0-9.]+), .*/\1/' | cut -d. -f1)"
HALF=$(( (AREA_W + 1) / 2 ))

if want "Back"; then
echo "Back"
osascript -e "tell application \"$WAS\" to activate" >/dev/null 2>&1; sleep 1.6
ctl "pick:$TE"; sleep 1.6
soon "a pick brings the app forward" '[[ "$(front)" == "TextEdit" ]]'
if [[ "$(defaults read dev.osama.verticaldock v2.back 2>/dev/null)" == "1" ]]; then
    ctl back; sleep 1.2
    soon "Back returns to the app before" '[[ "$(front)" == "$WAS" ]]'
    ctl back; sleep 1.2
    soon "and again flips back" '[[ "$(front)" == "TextEdit" ]]'
else
    echo "  skip  Back is off in Settings"
fi
fi

if want "Folders and files"; then
echo "Folders and files"
ctl "addpath:$WORK/vd-smoke.txt"; sleep 0.6
dump; PLACE="$(grep -o 'app:[^ ]*vd-smoke.txt' "$DUMP" | head -1)"
ok "a file can be kept in the dock" '[[ -n "$PLACE" ]]'
ctl "menu:$PLACE"; sleep 0.2
ok "its menu offers Open, Show in Finder, Move to Folder and Remove" 'has "menu=Open|Show_in_Finder|-|Move_to_Folder>{.*}|Remove_from_Dock|-|Add>{"'
ctl "newfolder:vd-smoke-shelf"; sleep 0.5
dump; SHELF="$(grep -o 'folder:[0-9A-F-]*  "vd-smoke-shelf"' "$DUMP" | head -1 | cut -d' ' -f1)"
ok "a folder can be made, and says it's empty" '[[ -n "$SHELF" ]] && has "$SHELF  \"vd-smoke-shelf\" open holds=0"'
ctl "drag:$PLACE>$SHELF=into"; sleep 0.6
ok "a row dropped on its heading goes in and shows under it" 'has "$SHELF  \"vd-smoke-shelf\" open holds=1" && has "\]   $PLACE"'
ctl "pick:$SHELF"; sleep 0.4
ok "closed, it's one row that still counts what it holds" 'has "$SHELF  \"vd-smoke-shelf\" closed holds=1" && ! has "$PLACE"'
ctl "pick:$SHELF"; sleep 0.4
ok "and open again, it's all there" 'has "\]   $PLACE"'
osascript -e "tell application \"$WAS\" to activate" >/dev/null 2>&1; sleep 1.2
ctl "pick:$PLACE"; sleep 1.6
soon "picking it opens it" '[[ "$(front)" == "TextEdit" ]]'
ctl "remove:$PLACE"; sleep 0.5
ok "and it can be removed" '! has "vd-smoke.txt\""'
ctl "remove:$SHELF"; sleep 0.4
ok "and so can the folder" '! has "vd-smoke-shelf"'
fi

if want "Arranging"; then
echo "Arranging"
ctl "tile:$TE=left"; sleep 1.4
ok "Left Half is half the usable width" 'near "$(tewidth)" "$HALF"'
ok "and starts at its left edge" 'near "$(tex)" "$AREA_X"'
ctl tilefront:right; sleep 1.4
ok "arranging the window in front moves it right" 'near "$(tex)" "$((AREA_X + HALF))"'
ctl tilefront:left; sleep 1.4
ok "and back to the left" 'near "$(tex)" "$AREA_X"'
ctl tilefront:left; sleep 1.4
ok "the same key again makes it a third" 'near "$(tewidth)" "$(( (AREA_W + 1) / 3 ))"'
ctl tilefront:Bottom_Right; sleep 1.4
ok "a corner is a quarter of the screen" 'near "$(tewidth)" "$HALF" && near "$(tex)" "$((AREA_X + HALF))" && near "$(tey)" "$((AREA_Y + AREA_H / 2))"'
ctl set:gap=large; sleep 0.3; ctl tilefront:Left_Half; sleep 1.4
ok "a gap keeps windows off the edges" 'near "$(tex)" "$((AREA_X + 16))" && near "$(tewidth)" "$((HALF - 24))"'
ctl set:gap=none; sleep 0.3
fi

if want "Snapping"; then
echo "Snapping"
ctl tilefront:Centre; sleep 1.4
X0="$(tex)"; Y0="$(tey)"
ctl "snap:down=$((X0 + 120)),$((Y0 + 12))"
osascript -e "tell application \"System Events\" to tell process \"TextEdit\" to set position of window 1 to {$((X0 + 60)), $((Y0 + 40))}" >/dev/null 2>&1; sleep 0.4
ctl "snap:drag=$((X0 + 400)),$((Y0 + 300))"; sleep 0.2
ok "a window dragged in the open shows no outline" '[[ "$(field snap)" == "held" ]]'
ctl "snap:drag=$((SCREEN_W - 1)),700"; sleep 0.3
ok "at the right edge the outline is the right half" '[[ "$(field snap)" == "Right_Half" ]]'
ctl "snap:drag=$((SCREEN_W - 1)),30"; sleep 0.3
ok "near the corner it's the quarter" '[[ "$(field snap)" == "Top_Right" ]]'
ctl "snap:drag=$((SCREEN_W - 1)),700"; sleep 0.2
ctl snap:up; sleep 1.4
ok "letting go snaps it there" 'near "$(tex)" "$((AREA_X + HALF))" && near "$(tewidth)" "$HALF"'
ok "and the outline is gone" '[[ "$(field snap)" == "idle" ]]'
ctl "snap:down=$((AREA_X + HALF + 300)),400"; sleep 0.2
ctl "snap:drag=1,700"; sleep 0.3
ok "a drag that doesn't move the window never snaps" '[[ "$(field snap)" == "held" ]]'
ctl snap:up; sleep 0.3
ctl tilefront:Left_Half; sleep 1.4
fi

if want "Look"; then
echo "Look"
W0="$(field width)"; R0="$(field row)"
ctl set:width=wide; ctl set:density=compact; sleep 0.4
ok "Wide and Compact change the dock's sizes" '(( $(field width) > W0 || $(field row) < R0 ))'
ctl "set:width=$WIDTH"; ctl "set:density=$DENSITY"; sleep 0.3
# The other screen edge. The macOS Dock restarts twice here, to hold the strip's space there and back.
OTHER=right; [[ "$EDGE" == "right" ]] && OTHER=left
dockx() { dump; grep -o '^frame=([0-9.]*' "$DUMP" | head -1 | sed -E 's/frame=\(//' | cut -d. -f1; }
X0="$(dockx)"
ctl "set:edge=$OTHER"; sleep 3
ok "the other screen edge moves the dock there" '[[ "$(field edge)" == "$OTHER" && "$(dockx)" != "$X0" ]]'
ctl "set:edge=$EDGE"; sleep 3
ok "and back" '[[ "$(dockx)" == "$X0" ]]'
fi

if want "Layouts"; then
echo "Layouts"
# Only the scratch window is out, so the layout never holds one of yours.
ctl set:solo=true; ctl "pick:$TE"; sleep 1.5; ctl set:solo=false
ctl "tile:$TE=left"; sleep 1.2
ctl savelayout:VDSmoke; sleep 1
ok "saving a layout adds a row" 'has "\"VDSmoke\""'
LAYOUT="$(grep -o 'layout:[A-F0-9-]*' "$DUMP" | tail -1)"
ctl "tile:$TE=right"; sleep 1.4
ok "Right Half moves it right" 'near "$(tex)" "$((AREA_X + HALF))"'
ctl "pick:$LAYOUT"; sleep 4
ok "opening the layout puts it back" 'near "$(tex)" "$AREA_X"'

# Uses the layout above.
echo "Dragging and menus"
ctl savelayout:VDSmoke2; sleep 1
dump; SECOND="$(grep -o 'layout:[A-F0-9-]*' "$DUMP" | tail -1)"
order() { dump; grep -o 'layout:[A-F0-9-]*' "$DUMP" | grep -n -e "$LAYOUT" -e "$SECOND" | sed -E 's/^[0-9]+://' | tr '\n' ' '; }
ok "a second layout lands after the first" '[[ "$(order)" == "$LAYOUT $SECOND " ]]'
ctl open; sleep 0.5
ctl "drag:$SECOND>$LAYOUT=before"; sleep 0.6
ok "dragging a row above another moves it there" '[[ "$(order)" == "$SECOND $LAYOUT " ]]'
ctl "drag:$SECOND>$LAYOUT=after"; sleep 0.6
ok "and below it moves it back" '[[ "$(order)" == "$LAYOUT $SECOND " ]]'
ctl "menu:$SECOND"; sleep 0.2
ok "a layout's menu offers Open, Update, Rename and Remove" 'has "menu=Open.*Update.*Rename.*Remove"'
ctl "menu:$TE"; sleep 0.2
ok "an app's menu offers the halves, under Move & Resize" 'has "menu=.*Move_&_Resize>{Left_Half|Right_Half|Fill"'
ok "and Quit, with Force Quit behind it" 'has "menu=.*|Quit|Force_Quit$"'
ctl "menu:"; sleep 0.2
ok "the dock's own menu offers saving a layout and Settings" 'has "menu=New_Folder….*Save_Windows_as_Layout….*Settings…$"'
ctl close; sleep 0.4
ctl "remove:$SECOND"; sleep 0.4
ctl "remove:$LAYOUT"; sleep 0.5
ok "removing the layouts removes their rows" '! has "\"VDSmoke"'
fi

if want "Side by side by dragging"; then
echo "Side by side by dragging"
ctl set:solo=true; ctl "pick:$TE"; sleep 1.2; ctl set:solo=false
echo second > "$WORK/vd-smoke2.txt"
open -a TextEdit "$WORK/vd-smoke2.txt"
wins() { dump; grep 'win:[0-9]*  "vd-smoke' "$DUMP" | grep -o 'win:[0-9]*' | tr '\n' ' '; }
for _ in 1 2 3 4 5 6; do sleep 0.5; [[ "$(wins | wc -w)" -ge 2 ]] && break; done
# With "Prefer tabs: Always" the second document opens as a tab: give it its own window.
if [[ "$(wins | wc -w)" -lt 2 ]]; then
    osascript -e 'tell application "System Events" to tell process "TextEdit" to click menu item "Move Tab to New Window" of menu "Window" of menu bar 1' >/dev/null 2>&1
    for _ in 1 2 3 4 5 6 7 8; do sleep 0.5; [[ "$(wins | wc -w)" -ge 2 ]] && break; done
fi
read -r WIN1 WIN2 <<< "$(wins)"
ok "a second window gives each its own row" '[[ -n "$WIN1" && -n "$WIN2" ]]'
ctl open; sleep 0.5
ctl "drag:$WIN1>$WIN2=into"; sleep 2
xs() { osascript -e 'tell application "System Events" to tell process "TextEdit" to get position of every window' 2>/dev/null | tr -d ' ' | awk -F, '{print $1" "$3}'; }
read -r XA XB <<< "$(xs)"
ok "dragging one window onto another puts them side by side" '{ near "$XA" "$AREA_X" && near "$XB" "$((AREA_X + HALF))"; } || { near "$XB" "$AREA_X" && near "$XA" "$((AREA_X + HALF))"; }'
ctl close; sleep 0.3
osascript -e 'tell application "TextEdit" to close (every window whose name contains "vd-smoke2") saving no' >/dev/null 2>&1
for _ in 1 2 3 4 5 6; do sleep 0.5; [[ "$(wins | wc -w)" -lt 2 ]] && break; done
unsplit
fi

if want "Splits"; then
echo "Splits"
CA="app:/System/Applications/Calculator.app"
vis() { osascript -e "tell application \"System Events\" to get visible of process \"$1\"" 2>/dev/null; }
geo() { osascript -e "tell application \"System Events\" to tell process \"$1\" to get {position, size} of window 1" 2>/dev/null | tr -d ' '; }
g() { geo "$1" | cut -d, -f"$2"; }
split() { dump; grep -o "splits=[^ ]*" "$DUMP" | cut -d= -f2 | tr '|' '\n' | grep "TextEdit"; }
CARD() { dump; grep -B2 "TextEdit.app" "$DUMP" | grep -o 'split:[A-F0-9-]*' | tail -1; }
WASROW="app:$(python3 -c 'import os,sys;print(os.path.realpath(sys.argv[1].rstrip("/")))' "$(osascript -e "POSIX path of (path to application \"$WAS\")" 2>/dev/null)")"
MID=$(( AREA_X + AREA_W / 2 ))
ctl set:solo=true
open -g -a Calculator
for _ in 1 2 3 4 5 6 7 8 9 10; do sleep 0.5; has "$CA" && break; done; sleep 0.5
osascript -e 'tell application "TextEdit" to activate' >/dev/null 2>&1; sleep 1
osascript -e 'tell application "System Events" to tell process "TextEdit" to set position of window 1 to {420, 260}' -e 'tell application "System Events" to tell process "TextEdit" to set size of window 1 to {700, 520}' >/dev/null 2>&1; sleep 0.5
BEFORE="$(geo TextEdit)"
ctl "pick:$TE"; sleep 1.5
ctl pointer:10,400; sleep 0.8
ctl "drag:$CA>$TE=into"; sleep 2.5
ctl pointer:; sleep 0.5
soon "dragging an app onto another makes a split of the two" '[[ "$(split)" == "TextEdit@0,0,50,100+Calculator@50,0,50,100" ]]'
S="$(CARD)"
ok "with a heading and a row for each pane" 'has "$S  \"Split_·_2_panes\"\|$S  \"Split · 2 panes\"" && has "TextEdit.app.*pane=0" && has "Calculator.app.*pane=1"'
soon "the one dropped on is at the left" 'near "$(g TextEdit 1)" "$AREA_X" && near "$(g TextEdit 3)" "$HALF"'
soon "and the other at the right, both out" '[[ "$(vis Calculator)" == "true" && "$(g Calculator 1)" -ge $(( MID - 3 )) ]]'
ok "the card is marked while it's out" 'has "\[front\] *$S"'
ctl "pick:$TE"; sleep 0.8
soon "a pane's row brings it by itself" '[[ "$(vis TextEdit)" == "true" && "$(vis Calculator)" == "false" && "$(front)" == "TextEdit" ]]'
soon "where it was before it joined" '[[ "$(geo TextEdit)" == "$BEFORE" ]]'
ok "and the card isn't marked then" 'has "\[none\] *$S"'
osascript -e 'tell application "System Events" to tell process "TextEdit" to set position of window 1 to {500, 300}' >/dev/null 2>&1; sleep 0.4
ctl "pick:$S"; sleep 0.8
soon "the heading brings the split back, tiled" '[[ "$(vis Calculator)" == "true" ]] && near "$(g TextEdit 1)" "$AREA_X" && near "$(g TextEdit 3)" "$HALF"'
ctl "pick:$TE"; sleep 0.8
soon "a place it was moved to by itself is kept" '[[ "$(g TextEdit 1)" == "500" && "$(g TextEdit 2)" == "300" ]]'
if [[ "$(defaults read dev.osama.verticaldock v2.back 2>/dev/null)" == "1" ]]; then
    ctl "pick:$S"; sleep 3
    ctl "pick:$WASROW"; sleep 0.8
    soon "something else puts the split away" '[[ "$(vis TextEdit)" == "false" && "$(vis Calculator)" == "false" ]]'
    ctl back; sleep 0.8
    soon "Back brings the whole split out again" '[[ "$(vis TextEdit)" == "true" && "$(vis Calculator)" == "true" ]] && near "$(g TextEdit 1)" "$AREA_X"'
    ctl back; sleep 0.8
    soon "and Back again leaves it" '[[ "$(front)" == "$WAS" ]]'
fi
ctl "pick:$S"; sleep 2.5
ctl set:makeRoom=true
X=$(( AREA_X + 200 )); Y=$(( AREA_Y + 300 ))
ctl "snap:down=$X,$Y"; sleep 0.3
osascript -e "tell application \"System Events\" to tell process \"TextEdit\" to set size of window 1 to {$(( AREA_W * 6 / 10 )), $AREA_H}" >/dev/null 2>&1; sleep 0.3
ctl snap:up; sleep 1.2
soon "making one pane wider moves the one beside it" '[[ "$(split)" == "TextEdit@0,0,60,100+Calculator@60,0,40,100" ]] && [[ "$(g Calculator 1)" -ge $(( AREA_X + AREA_W * 6 / 10 - 3 )) ]]'
ctl "evenout:$S"; sleep 1.2
ctl "snap:down=$X,$Y"; sleep 0.3
osascript -e "tell application \"System Events\" to tell process \"TextEdit\" to set position of window 1 to {$(( AREA_X + 700 )), $(( AREA_Y + 40 ))}" >/dev/null 2>&1; sleep 0.3
ctl "snap:drag=$(( MID + 300 )),$Y"; ctl snap:up; sleep 1.5
soon "a pane dragged onto another changes places with it" '[[ "$(split)" == "Calculator@0,0,50,100+TextEdit@50,0,50,100" ]] && near "$(g TextEdit 1)" "$MID"'
ctl "tile:$TE=left"; sleep 1.5
soon "a pane put in a half, and the other makes way" '[[ "$(split)" == "TextEdit@0,0,50,100+Calculator@50,0,50,100" ]] && near "$(g TextEdit 1)" "$AREA_X"'
ctl set:makeRoom=false
ctl switch; sleep 0.5
ok "the switcher starts on what was out before the split" '[[ "$(field selected)" != "$S" && "$(field selected)" != *TextEdit.app && "$(field selected)" != *Calculator.app && "$(field selected)" != "-" ]]'
ctl switchend; sleep 0.5
osascript -e 'quit app "Calculator"' >/dev/null 2>&1
for _ in 1 2 3 4 5 6; do pgrep -xq Calculator || break; sleep 0.5; done; sleep 0.5
ok "an app that quits keeps its pane" 'has "\[none\] *pane:.*\"Calculator\" pane=1"'
ctl "pick:$S"; sleep 0.8
soon "and the heading starts it again, in its tile" '[[ "$(vis Calculator)" == "true" && "$(g Calculator 1)" -ge $(( MID - 3 )) ]]'
ctl "menu:$S"; sleep 0.2
ok "the heading's menu" 'has "menu=Bring_Out|Even_Out|Rename…|Ungroup"'
ctl "ungroup:$S"; sleep 0.8
soon "ungrouped, each goes back to where it was by itself" '[[ -z "$(split)" && "$(g TextEdit 1)" == "500" && "$(g TextEdit 3)" == "700" ]]'
ctl "pick:$TE"; sleep 2
ctl "add:$CA"; sleep 0.8
soon "⌥-click puts an app beside what's out" '[[ "$(split)" == "TextEdit@0,0,50,100+Calculator@50,0,50,100" && "$(vis TextEdit)" == "true" && "$(vis Calculator)" == "true" ]]'
ctl "takeout:$CA"; sleep 0.8
soon "taking one out of two ends the split" '[[ -z "$(split)" ]]'
dump; ok "running apps are above the list, under no heading" '[[ "$(grep -n "header:apps\|header:end" "$DUMP" | head -1 | cut -d: -f1)" -gt "$(grep -n "$TE" "$DUMP" | head -1 | cut -d: -f1)" ]]'
ctl pointer:10,400; sleep 0.8
ctl "drag:$CA>$TE=before"; sleep 1
ctl pointer:; sleep 0.5; dump
ok "a running app can be dragged above another" '[[ "$(grep -n "$CA" "$DUMP" | head -1 | cut -d: -f1)" -lt "$(grep -n "$TE" "$DUMP" | head -1 | cut -d: -f1)" ]]'
osascript -e 'quit app "Calculator"' >/dev/null 2>&1
osascript -e 'tell application "TextEdit" to activate' >/dev/null 2>&1
ctl set:solo=false; sleep 0.5
fi

if want "Switcher"; then
echo "Switcher"
ctl switch; sleep 0.4
ok "the switcher opens the dock" '[[ "$(field switching)" == "true" && "$(field expanded)" == "true" ]]'
ok "starting on the app before" '[[ "$(field selection)" != "-" && "$(field selection)" != "0" ]]'
ctl switchend; sleep 0.6
ok "cancelling changes nothing" '[[ "$(front)" == "TextEdit" && "$(field switching)" == "false" ]]'

if [[ "$(field mode)" != "open" ]]; then
    echo "Opening and closing"
    ctl pointer:1,600; sleep 0.6
    ok "pointing at the edge opens it" '[[ "$(field expanded)" == "true" ]]'
    ctl pointer:900,600; sleep 0.9
    ok "leaving closes it" '[[ "$(field expanded)" == "false" ]]'
    ctl pointer:1,600; ctl pointer:900,600; sleep 0.6
    ok "passing by doesn't open it" '[[ "$(field expanded)" == "false" ]]'
    if [[ "$(field mode)" == "strip" ]]; then
        ctl set:hover=false; ctl pointer:1,600; sleep 0.8
        ok "with opening by pointing off, the strip stays a strip" '[[ "$(field expanded)" == "false" ]]'
        ctl open; sleep 0.5
        ok "and the keyboard still opens it" '[[ "$(field expanded)" == "true" ]]'
        ctl close; ctl pointer:900,600; ctl set:hover=true; sleep 0.6
    fi

    echo "Rows stay put"
    ctl pointer:1,600; sleep 3.4
    open -g -a Calculator; sleep 2.5
    ok "a new app's row waits while the pointer is on the dock" '! has "Calculator.app"'
    ctl pointer:900,600; sleep 1
    ok "and lands when it leaves" 'has "Calculator.app"'
    osascript -e 'quit app "Calculator"' >/dev/null 2>&1
fi
fi

if want "Search"; then
echo "Search"
ctl pointer:; sleep 0.5
ctl search; sleep 0.5
ok "search takes the keyboard" '[[ "$(field key)" == "true" ]]'
ctl query:textedi; sleep 0.4
ok "typing finds the app" "has '$TE'"
ctl query:; ctl close; sleep 0.6
ok "closing gives the keyboard back" '[[ "$(field key)" == "false" && "$(front)" == "TextEdit" ]]'
fi

if want "Show and hide"; then
echo "Show and hide"
CA="app:/System/Applications/Calculator.app"
# Both panes' apps at once: "true true" is all out, "false false" is all away.
both() { osascript -e 'tell application "System Events" to return ((visible of process "TextEdit") as text) & " " & ((visible of process "Calculator") as text)' 2>/dev/null; }
ctl set:solo=true; ctl set:clickAgain=true
open -g -a Calculator
for _ in 1 2 3 4 5 6 7 8 9 10; do sleep 0.5; has "$CA" && break; done; sleep 0.5
ctl pointer:10,400; sleep 0.8; ctl "drag:$CA>$TE=into"; sleep 2.5; ctl pointer:; sleep 1
S="$(dump; grep -B2 "TextEdit.app" "$DUMP" | grep -o 'split:[A-F0-9-]*' | tail -1)"
ok "a split of two to click on" '[[ -n "$S" && "$(both)" == "true true" ]]'
# It's out now. Clicks turn by turn put it away and bring it out, however
# fast they come; what's left standing after the last one is what counts.
for GAPS in 1 0.3 0.1; do
    BAD=""; WANT="true true"
    for CLICKS in 1 1 3 2 5; do
        for ((i = 0; i < CLICKS; i++)); do
            ctl "pick:$S"; sleep "$GAPS"
            [[ "$WANT" == "true true" ]] && WANT="false false" || WANT="true true"
        done
        sleep 1.4
        GOT="$(both)"
        # From here on, count from where it really is.
        [[ "$GOT" == "$WANT" ]] || { BAD="$BAD $CLICKS:${GOT// /,}"; WANT="$GOT"; }
    done
    ok "clicked every $GAPS s, all of it goes and all of it comes back${BAD:+ (wrong after$BAD)}" '[[ -z "$BAD" ]]'
    [[ "$(both)" == "true true" ]] || { ctl "pick:$S"; sleep 2; }
done
ctl "ungroup:$S"; sleep 1
ctl set:solo=false; ctl set:clickAgain=false
osascript -e 'quit app "Calculator"' >/dev/null 2>&1
fi

if want "Panes"; then
echo "Panes"
CA="app:/System/Applications/Calculator.app"; DI="app:/System/Applications/Dictionary.app"
if pgrep -xq Dictionary; then echo "  (skipped: Dictionary is open, and it's used here)"; else
geo() { osascript -e "tell application \"System Events\" to tell process \"$1\" to get {position, size} of window 1" 2>/dev/null | tr -d ' '; }
g() { geo "$1" | cut -d, -f"$2"; }
tiles() { dump; grep -o "splits=[^ ]*" "$DUMP" | cut -d= -f2 | tr '|' '\n' | grep "TextEdit"; }
pct() { echo $(( AREA_W * $1 / 100 )); }
about() { [[ -n "$1" && -n "$2" ]] && (( $1 - $2 <= 30 && $2 - $1 <= 30 )); }
ctl set:solo=true; ctl set:makeRoom=true; ctl set:tileAdded=true; ctl set:handles=true
osascript -e 'tell application "System Events" to tell process "TextEdit" to set position of window 1 to {420, 260}' -e 'tell application "System Events" to tell process "TextEdit" to set size of window 1 to {700, 520}' >/dev/null 2>&1
open -g -a Calculator; open -g -a Dictionary
for _ in 1 2 3 4 5 6 7 8 9 10; do sleep 0.5; has "$DI" && has "$CA" && break; done
ctl "pick:$TE"; sleep 1.2; ctl tilefront:Left_Third; sleep 0.8
ctl "add:$CA"; sleep 0.3; ctl "add:$DI"; sleep 1.5
soon "added one after another: the snapped one stays, the others share the rest" '[[ "$(tiles)" == "TextEdit@0,0,33,100+Calculator@33,0,33,100+Dictionary@67,0,33,100" ]]'
soon "with a bar at each line between them" '[[ "$(field bars)" == "x33,x67" ]]'
ctl "bar:0=45"
soon "dragging a bar sizes both sides" '[[ "$(tiles)" == "TextEdit@0,0,45,100+Calculator@45,0,22,100+Dictionary@67,0,33,100" ]] && about "$(g TextEdit 3)" "$(pct 45)"'
T="$(tiles)"; D="$(geo Dictionary)"
mini() { osascript -e "tell application \"System Events\" to tell process \"$1\" to set value of attribute \"AXMinimized\" of window 1 to $2" >/dev/null 2>&1; }
sleep 0.8; mini Calculator true
soon "a pane minimized: the one beside it borrows its room" 'about "$(g TextEdit 3)" "$(pct 67)"'
ok "and the other stays put, and so do the tiles" '[[ "$(geo Dictionary)" == "$D" && "$(tiles)" == "$T" ]]'
ctl "pick:$CA"
soon "a click on its row: it's back, and so is everything" 'about "$(g TextEdit 3)" "$(pct 45)" && [[ "$(geo Dictionary)" == "$D" && "$(tiles)" == "$T" && "$(front)" == "Calculator" ]]'
sleep 1.2; osascript -e 'tell application "System Events" to set visible of process "Dictionary" to false'
soon "one hidden with its app lends its room too" '[[ "$(field bars)" == "x45" ]]'
osascript -e 'tell application "System Events" to set visible of process "Dictionary" to true'
soon "and gets it back by itself" '[[ "$(geo Dictionary)" == "$D" ]]'
osascript -e 'tell application "TextEdit" to activate'; sleep 0.8
PX=$(( AREA_X + 200 )); PY=$(( AREA_Y + 12 ))
ctl "snap:down=$PX,$PY"; sleep 0.2
osascript -e "tell application \"System Events\" to tell process \"TextEdit\" to set position of window 1 to {$(( AREA_X + 100 )), $(( AREA_Y + 90 ))}" >/dev/null; sleep 0.2
ctl "snap:drag=$(( PX + 100 )),$(( PY + 90 ))"; sleep 0.2
ok "dragging one loose shows where each will go" '[[ "$(field ghosts)" == "TextEdit,_out_of_the_split@"*",700,520+"*"Calculator@"*"Dictionary@"* ]]'
ctl snap:up; sleep 0.8
soon "let go, it has its own size, and the others close up" '[[ "$(g TextEdit 3),$(g TextEdit 4)" == "700,520" && -z "$(tiles)" ]] && about "$(g Dictionary 1)" "$(( AREA_X + $(pct 67) ))"'
read -r WX WY <<< "$(geo TextEdit | tr ',' ' ' | cut -d' ' -f1,2)"
ctl "snap:down=$(( WX + 200 )),$(( WY + 12 ))"; sleep 0.2
osascript -e "tell application \"System Events\" to tell process \"TextEdit\" to set position of window 1 to {$(( WX + 60 )), $WY}" >/dev/null; sleep 0.2
ctl "snap:drag=0,$(( AREA_Y + AREA_H / 2 ))"; sleep 0.2; ctl snap:up; sleep 1
soon "snapped to an edge, it joins them again" '[[ "$(tiles)" == "TextEdit@0,0,50,100+Calculator@50,0,50,50+Dictionary@50,50,50,50" || "$(tiles)" == "TextEdit@0,0,50,100+"*"@50,0,50,50+"*"@50,50,50,50" ]]'
dump; S="$(grep -o 'split:[A-F0-9-]*  "Split · 3' "$DUMP" | head -1 | cut -d' ' -f1)"; [[ -n "$S" ]] && ctl "ungroup:$S"; sleep 1
ctl set:tileAdded=false; ctl "pick:$TE"; sleep 1.2; B="$(geo TextEdit)"; ctl "add:$CA"; sleep 1.5
ok "with tiling off, an added app only comes out" '[[ -z "$(tiles)" && "$(geo TextEdit)" == "$B" && "$(osascript -e "tell application \"System Events\" to get visible of process \"Calculator\"")" == "true" ]]'
ctl set:tileAdded=true; ctl set:solo=false; ctl set:makeRoom=false
osascript -e 'quit app "Calculator"' -e 'quit app "Dictionary"' >/dev/null 2>&1
fi
fi

if want "Show desktop"; then
echo "Show desktop"
out() { osascript -e 'tell application "System Events" to get name of every process whose visible is true and background only is false and name is not "Finder"' 2>/dev/null; }
fwin() { osascript -e 'tell application "System Events" to tell process "Finder" to get value of attribute "AXMinimized" of (first window whose name is "vd-desk")' 2>/dev/null; }
ctl set:solo=false
mkdir -p "$WORK/vd-desk"; open -g "$WORK/vd-desk"; open -g -a Calculator; CA="app:/System/Applications/Calculator.app"; sleep 2
osascript -e 'tell application "TextEdit" to activate'; sleep 1
OUT="$(out)"
for N in 1 2; do
    ctl pick:action:desktop
    soon "everything is hidden ($N)" '[[ -z "$(out)" ]]'
    ok "and stays hidden, Finder's windows put away too" 'sleep 1; [[ -z "$(out)" && "$(fwin)" == "true" ]]'
    ctl pick:action:desktop
    soon "and all of it comes back, with the same app in front" '[[ "$(out)" == "$OUT" && "$(fwin)" == "false" && "$(front)" == "TextEdit" ]]'
done
# Hidden to begin with, as Solo leaves it.
fvis() { osascript -e 'tell application "System Events" to get visible of process "Finder"' 2>/dev/null; }
osascript -e 'tell application "System Events" to set visible of process "Finder" to false'; sleep 1
ctl pick:action:desktop
soon "with Finder hidden before, its windows don't show up" '[[ -z "$(out)" && "$(fwin)" == "true" ]]'
sleep 0.6; ctl pick:action:desktop; sleep 1.5
soon "and it's hidden again after" '[[ "$(out)" == "$OUT" && "$(fvis)" == "false" && "$(front)" == "TextEdit" ]]'
# A hidden app doesn't always say what windows it has, so Finder is brought out to look, and to close the scratch one.
osascript -e 'tell application "System Events" to set visible of process "Finder" to true'
soon "with its windows as they were" '[[ "$(fwin)" == "false" ]]'
osascript -e 'tell application "Finder" 
repeat while exists window "vd-desk"
close window "vd-desk"
end repeat
end tell' >/dev/null 2>&1
osascript -e 'quit app "Calculator"' >/dev/null 2>&1
fi

if want "Solo elsewhere"; then
echo "Solo elsewhere"
# Hides your other apps for a moment, as Solo does; they're shown again after.
vis() { osascript -e "tell application \"System Events\" to get visible of process \"$1\"" 2>/dev/null; }
followed() { dump; grep -o 'solofollowed=[0-9]*' "$DUMP" | cut -d= -f2; }
SHOWN="$(osascript -e 'tell application "System Events" to get name of every process whose visible is true and background only is false' 2>/dev/null)"
osascript -e 'tell application "TextEdit" to activate'; sleep 1
ctl set:solo=true; ctl set:soloFollows=true; sleep 2.2
N="$(followed)"
open -a Calculator
soon "an app started from elsewhere is followed" '[[ "$(followed)" -gt "$N" ]]'
soon "and the app that was out is hidden" '[[ "$(vis TextEdit)" == "false" && "$(vis Calculator)" == "true" ]]'
N="$(followed)"
open -a TextEdit
soon "a hidden app brought back from elsewhere is followed too" '[[ "$(followed)" -gt "$N" && "$(vis TextEdit)" == "true" && "$(vis Calculator)" == "false" ]]'
# Both out, as after an ⌥-click: going between them hides neither.
osascript -e 'tell application "System Events" to set visible of process "Calculator" to true'; sleep 2.5
osascript -e 'tell application "TextEdit" to activate'; sleep 2.5
N="$(followed)"
osascript -e 'tell application "Calculator" to activate'; sleep 1.5
ok "going between apps already out hides nothing" '[[ "$(followed)" == "$N" && "$(vis TextEdit)" == "true" && "$(vis Calculator)" == "true" ]]'
ctl set:soloFollows=false; sleep 0.3
osascript -e 'tell application "System Events" to set visible of process "Calculator" to false'; sleep 1
N="$(followed)"
open -a Calculator; sleep 2
ok "with the setting off, only the dock hides" '[[ "$(followed)" == "$N" && "$(vis TextEdit)" == "true" ]]'
osascript -e 'quit app "Calculator"' >/dev/null 2>&1
ctl set:solo=false
osascript -e "repeat with n in paragraphs of \"$(echo "$SHOWN" | sed 's/, /\\n/g')\"
try
tell application \"System Events\" to set visible of process (n as text) to true
end try
end repeat" >/dev/null 2>&1
osascript -e 'tell application "TextEdit" to activate' >/dev/null 2>&1; sleep 1
fi

# These two use the real pointer for a few seconds, and put it back.
if want "Names" || want "Red button" || want "Green button"; then
cat > "$WORK/mouse.swift" <<'SWIFT'
import AppKit
import ApplicationServices
let a = CommandLine.arguments
func post(_ t: CGEventType, _ p: CGPoint) { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap); usleep(60_000) }
let was = CGEvent(source: nil)!.location
switch a[1] {
case "click":
    let p = CGPoint(x: Double(a[2])!, y: Double(a[3])!)
    post(.mouseMoved, p); post(.leftMouseDown, p); usleep(120_000); post(.leftMouseUp, p); post(.mouseMoved, was)
default: // "sweep": down the strip; prints what the macOS Dock takes to be pointed at
    let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first!
    var kids: CFTypeRef?, picked: CFTypeRef?
    AXUIElementCopyAttributeValue(AXUIElementCreateApplication(dock.processIdentifier), kAXChildrenAttribute as CFString, &kids)
    let list = (kids as! [AXUIElement]).first!, h = CGDisplayBounds(CGMainDisplayID()).height
    var found = 0
    for y in stride(from: h * 0.15, to: h * 0.85, by: 24) {
        post(.mouseMoved, CGPoint(x: Double(a[2])!, y: y))
        if AXUIElementCopyAttributeValue(list, kAXSelectedChildrenAttribute as CFString, &picked) == .success, let n = picked as? [AXUIElement], !n.isEmpty { found += 1 }
    }
    post(.mouseMoved, was)
    print(found)
}
SWIFT
swiftc -o "$WORK/mouse" "$WORK/mouse.swift" 2>/dev/null
fi

if want "Names"; then
echo "Names"
ctl pointer:; ctl set:hover=false; sleep 0.6
read -r MIDX MIDY <<< "$(osascript -l JavaScript -e 'ObjC.import("AppKit"); var f=$.NSScreen.screens.objectAtIndex(0).frame.size; f.width+" "+f.height')"
X=20; [[ "$EDGE" == "right" ]] && X=$((MIDX - 20))
NAMED=""
# Down the whole strip, since TextEdit's row can be anywhere, until its name shows.
for ((Y = MIDY - 60; Y > 60; Y -= 20)); do ctl "pointer:$X,$Y"; sleep 0.15; N="$(field tag)"; [[ "$N" == TextEdit* ]] && { NAMED="$N"; break; }; done
ok "pointing at an icon on the strip shows its own name" '[[ "$NAMED" == TextEdit* ]]'
ctl pointer:; sleep 0.3
[[ "$(defaults read dev.osama.verticaldock v2.hideSystemDock 2>/dev/null)" == "1" ]] &&
    ok "the macOS Dock underneath doesn't notice the pointer" '[[ "$("$WORK/mouse" sweep $X)" == "0" ]]'
ctl set:hover=true
fi

if want "Red button"; then
echo "Red button"
red() { local at; at="$(osascript -e 'tell application "System Events" to tell process "TextEdit"
set b to first button of window 1 whose subrole is "AXCloseButton"
set {x, y} to position of b
set {w, h} to size of b
return ((x + w div 2) as text) & " " & ((y + h div 2) as text)
end tell')"; "$WORK/mouse" click $at; }
running() { pgrep -xq TextEdit; }
# Its files open as windows, not tabs: the red button closes a window with all its tabs.
file() { open -a TextEdit "$WORK/$1" --args -AppleWindowTabbingMode manual; sleep 1.5; }
# The dock's own decisions are what's checked, not only whether TextEdit is
# running: other utilities can quit an app with its last window too.
N() { field redbutton | cut -d: -f1; }
ctl set:redQuits=true
osascript -e 'quit app "TextEdit" saving no' >/dev/null 2>&1; sleep 1
file vd-smoke.txt; echo two > "$WORK/vd-two.txt"; file vd-two.txt
WAS_N="$(N)"; red
soon "with another window left, the app stays" '[[ "$(field redbutton)" == "$((WAS_N + 1)):windows" ]] && running'
WAS_N="$(N)"
# Through TextEdit's own menu: a typed ⌘W goes to whatever is in front, which may be yours.
osascript -e 'tell application "System Events" to tell process "TextEdit" to click (first menu item of menu 1 of menu bar item 3 of menu bar 1 whose value of attribute "AXMenuItemCmdChar" is "W" and value of attribute "AXMenuItemCmdModifiers" is 0)' >/dev/null; sleep 2
ok "⌘W on the last window isn't taken for the red button" '[[ "$(N)" == "$WAS_N" ]]'
file vd-smoke.txt; WAS_N="$(N)"; red
soon "the red button on the last window quits the app" '[[ "$(field redbutton)" == "$((WAS_N + 1)):quit" ]] && ! running'
ctl set:redQuits=false
file vd-smoke.txt; WAS_N="$(N)"; red; sleep 2
ok "with the setting off, nothing is decided" '[[ "$(N)" == "$WAS_N" ]]'
fi

if want "Green button"; then
echo "Green button"
green() { local at; at="$(osascript -e 'tell application "System Events" to tell process "TextEdit"
set b to first button of window 1 whose subrole is "AXFullScreenButton"
set {x, y} to position of b
set {w, h} to size of b
return ((x + w div 2) as text) & " " & ((y + h div 2) as text)
end tell')"; "$WORK/mouse" click $at; }
tefs() { osascript -e 'tell application "System Events" to tell process "TextEdit" to get value of attribute "AXFullScreen" of window 1' 2>/dev/null; }
G() { field greenbutton | cut -d: -f1; }
# The part before this can leave TextEdit running without a window.
open -a TextEdit "$WORK/vd-smoke.txt"; sleep 2
osascript -e 'tell application "TextEdit" to activate' >/dev/null 2>&1; sleep 0.8
# A place of its own that the dock didn't give it.
osascript -e "tell application \"System Events\" to tell process \"TextEdit\"
set position of window 1 to {$((AREA_X + 200)), $((AREA_Y + 150))}
set size of window 1 to {620, 480}
end tell" >/dev/null 2>&1; sleep 0.5
ctl set:greenFills=true; ctl set:fullScreenApps=-; sleep 0.6
ok "Settings can say the button is being answered" '[[ "$(field greenactive)" == "true" ]]'
WAS_G="$(G)"; green; sleep 1.6
ok "the green button fills the usable screen" 'near "$(tewidth)" "$AREA_W" && near "$(tex)" "$AREA_X"'
ok "on the desktop it was on, not full screen" '[[ "$(tefs)" == "false" && "$(field greenbutton)" == "$((WAS_G + 1)):fill" ]]'
green; sleep 1.6
ok "again puts the window back where it was" 'near "$(tewidth)" 620 && near "$(tex)" "$((AREA_X + 200))" && [[ "$(field greenbutton)" == "$((WAS_G + 2)):back" ]]'
ctl "set:fullScreenApps=/System/Applications/TextEdit.app"; sleep 0.4
WAS_G="$(G)"; green; sleep 2.5
soon "in an app kept full screen the button is macOS's own" '[[ "$(tefs)" == "true" && "$(G)" == "$WAS_G" ]]'
osascript -e 'tell application "System Events" to tell process "TextEdit" to set value of attribute "AXFullScreen" of window 1 to false' >/dev/null 2>&1; sleep 2.5
ctl set:fullScreenApps=-; ctl set:greenFills=false; sleep 0.4
WAS_G="$(G)"
ok "with the setting off, nothing answers it" '[[ "$(field greenactive)" == "false" ]]'
fi

if [[ "${1:-}" == "--crash" ]]; then
    echo "Crash safety"
    PID="$(pgrep -x WrightDock | head -1)"
    SCRIPT="$HOME/Library/Application Support/VerticalDock/v2/restore-dock.sh"
    MARK="$HOME/Library/Application Support/VerticalDock/v2/switcher-restore.json"
    HAD_DOCK=0; [[ -f "$SCRIPT" ]] && HAD_DOCK=1
    HAD_TAB=0; [[ -f "$MARK" ]] && HAD_TAB=1
    BUNDLE="${APP%/Contents/MacOS/WrightDock}"
    kill -9 "$PID"; sleep 5
    [[ $HAD_DOCK == 1 ]] && ok "the macOS Dock's settings were put back" '[[ ! -f "$SCRIPT" ]]'
    [[ $HAD_TAB == 1 ]] && ok "macOS's own Tab switcher was given back" '[[ ! -f "$MARK" ]]'
    open "$BUNDLE"; sleep 6
    APP="$BUNDLE/Contents/MacOS/WrightDock"
    ok "the dock is running again" 'pgrep -x WrightDock >/dev/null'
fi

echo
echo "$PASS passed, $FAIL failed."
[[ $FAIL == 0 ]]
