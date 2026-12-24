#!/bin/bash
# The takes, one function each, on the stage film.sh puts up:
#   scripts/film/takes.sh solo splits …
# Places are the stage's own points, from its top left corner.
set -euo pipefail
cd "$(dirname "$0")/../.."
film() { scripts/film/film.sh "$@"; }
hand() { "$HOME/Library/Caches/WrightDockTools/stage/hand"; }

# The same start each time: loose windows, no splits, Safari in front.
start() {
    local r
    hand <<< "move 640 745 0.1"
    if pgrep -xq Dictionary; then osascript -e 'quit app "Dictionary"'; fi
    film ctl switchend; film ctl set:solo=false; film ctl set:clickAgain=true; film ctl set:switcher=off
    for r in $(film dump | grep -o 'split:[A-F0-9-]*' | sort -u); do film ctl "ungroup:$r"; done
    sleep 0.8; film clutter; sleep 0.6
}

solo() {
    start; film ctl set:solo=true; film ctl set:clickAgain=false
    film clip solo 14 <<'S'
move 1175 330 0.7
wait 0.4
move 1040 185 0.4
wait 0.2
click
wait 1.4
move 1040 125 0.4
click
wait 1.4
move 1040 155 0.4
hold
say ⌥ click
wait 0.7
click
wait 0.5
letgo
wait 0.8
say 
move 760 660 0.7
wait 1.2
S
}

splits() {
    start
    film clip splits 25 <<'S'
move 1175 330 0.6
wait 0.3
move 1040 155 0.4
wait 0.2
down
wait 0.2
drag 1040 140 0.3
drag 1036 127 0.4
wait 0.7
up
wait 1.3
move 1036 95 0.4
wait 0.2
down
wait 0.2
drag 1040 110 0.3
drag 1060 130 0.4
wait 0.7
up
wait 1.5
move 577 250 0.7
wait 0.4
down
drag 740 250 0.9
wait 0.2
up
wait 0.9
move 1175 330 0.6
wait 0.3
move 1090 100 0.4
click
wait 1.4
click
wait 1.5
S
}

# A split's windows by themselves: each where it was, and the split as it was.
places() {
    start
    film ctl "drag:app:/System/Applications/TextEdit.app>$(film dump | grep -o 'app:[^ ]*Safari.app' | head -1)=into"; sleep 1.5
    film ctl set:solo=true; film ctl set:clickAgain=false; sleep 0.5
    film ctl "pick:$(film dump | grep -o 'split:[A-F0-9-]*' | head -1)"; sleep 1.2
    film clip places 22 <<'S'
wait 0.6
move 1175 330 0.6
wait 0.3
move 1100 160 0.4
say Safari by itself
click
wait 1.5
move 1100 190 0.4
say TextEdit by itself
click
wait 1.3
move 330 76 0.7
down
drag 480 250 0.7
up
wait 0.5
move 1175 330 0.7
wait 0.2
move 1100 130 0.4
say The split
click
wait 1.6
move 1100 190 0.4
say TextEdit, where you left it
click
wait 1.6
move 1100 130 0.4
say The split
click
wait 1.8
say 
S
}

search() {
    start; film ctl set:solo=true
    film clip search 12 <<'S'
say ⌥ Space
wait 0.4
hold
key space
letgo
wait 0.7
say 
type dict
wait 0.9
say Return
key return
wait 1.8
say ⌥ Space, keep ⌥ held
hold
key space
wait 1.5
say ⌥ S
key s
wait 0.5
letgo
wait 1.2
say 
S
}

snap() {
    start; film ctl set:solo=false
    osascript scripts/film/place.applescript Safari 300 150 640 500 TextEdit 90 90 430 380
    for a in Finder Preview Calculator; do osascript -e "tell application \"System Events\" to set visible of process \"$a\" to false"; done
    sleep 0.6
    film clip snap 9 <<'S'
move 330 106 0.6
wait 0.2
down
drag 420 260 0.6
drag 1 390 0.7
wait 1.1
up
wait 1.8
S
}

switcher() {
    start; film ctl set:switcher=option
    film clip switcher 8 <<'S'
wait 0.3
hold
say ⌥ Tab
key tab
wait 0.8
key tab
wait 0.7
key tab
wait 0.8
letgo
wait 0.3
say 
wait 1.2
S
}

# Settings, changing the dock as you watch.
settings() {
    start; film ctl settings; sleep 1
    osascript -e 'tell application "System Events" to tell process "WrightDock" to set position of window "WrightDock" to {200, 80}'
    hand <<< $'move 338 106 0.2\nclick\nwait 0.4\nmove 640 745 0.2'
    film clip settings 14 <<'S'
move 736 204 0.6
wait 0.2
click
wait 0.7
key down
wait 0.2
key down
wait 0.3
key return
wait 1.1
move 736 339 0.5
click
wait 0.7
key down
wait 0.3
key return
wait 1.1
move 732 455 0.4
click
wait 1.1
move 418 106 0.6
click
wait 0.8
move 731 432 0.6
click
wait 1.2
S
    # The last tab and setting are remembered.
    film ctl set:mode=strip; film ctl set:textSize=regular; film ctl set:translucent=false; film ctl set:solo=false; film ctl closesettings
}

# The split the splits take ends with, light and dark, with the dock open.
hero() {
    local r look
    start
    film ctl "drag:app:/System/Applications/TextEdit.app>$(film dump | grep -o 'app:[^ ]*Safari.app')=into"; sleep 1.5
    r="$(film dump | grep -o 'split:[A-F0-9-]*' | head -1)"
    film ctl "drag:app:/System/Library/CoreServices/Finder.app>$r=into"; sleep 1.5
    for look in light dark; do
        osascript -e "tell application \"System Events\" to tell appearance preferences to set dark mode to $([[ $look == dark ]] && echo true || echo false)"
        sleep 2; hand <<< $'move 1175 560 0.3\nwait 0.6\nmove 1040 560 0.2\nwait 0.5'; film shot "hero-$look"
    done
    osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false'
}

stills() {
    start; film ctl set:solo=true; film ctl settings; sleep 1
    osascript -e 'tell application "System Events" to tell process "WrightDock" to set position of window "WrightDock" to {200, 80}'
    film window settings-dock WrightDock
    hand <<< $'move 418 106 0.2\nclick\nwait 0.8'
    film window settings-windows WrightDock
    film ctl closesettings
    (osascript -e 'with timeout of 3 seconds' -e 'tell application "System Events" to tell process "WrightDock" to click menu bar item 1 of menu bar 1' -e 'end timeout' >/dev/null 2>&1 &)
    sleep 1.2; film shot menubar; hand <<< "key escape"
    sleep 0.5; hand <<< $'move 1175 330 0.4\nwait 0.5\nmove 1000 125 0.3\nwait 0.2\nrightclick\nwait 0.8'
    film shot rowmenu; hand <<< $'key escape\nmove 600 740 0.3'
}

for take in "$@"; do "$take"; done
