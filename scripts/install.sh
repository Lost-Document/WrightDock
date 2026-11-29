#!/bin/bash
# Builds Vertical Dock, installs it to /Applications, and opens it there.
# After this, Spotlight and Launchpad find it, and "Open at login" points to
# /Applications/VerticalDock.app, a place that doesn't change between builds.
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/test.sh
./scripts/build.sh

# Quit any running copy (from dist/ or /Applications). It quits normally, so
# the macOS Dock and ⌘Tab are restored first; the new copy takes them again.
if pgrep -x VerticalDock >/dev/null 2>&1; then
    pkill -x VerticalDock || true
    for _ in $(seq 1 25); do pgrep -x VerticalDock >/dev/null 2>&1 || break; sleep 0.2; done
fi

DEST="/Applications/VerticalDock.app"
rm -rf "$DEST"
ditto "dist/VerticalDock.app" "$DEST"
codesign --verify --strict "$DEST"
open "$DEST"
echo "Installed and opened: $DEST"
