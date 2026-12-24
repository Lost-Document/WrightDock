#!/bin/bash
# Checks, builds, installs to /Applications, and opens it there. "Open at
# login" then points to a place that doesn't change between builds.
set -euo pipefail
source "$(dirname "$0")/common.sh"
./scripts/test.sh
./scripts/build.sh
if pgrep -x WrightDock >/dev/null 2>&1; then
    pkill -x WrightDock || true
    for _ in $(seq 1 40); do pgrep -x WrightDock >/dev/null 2>&1 || break; sleep 0.2; done
fi
DEST="/Applications/WrightDock.app"
rm -rf "$DEST"
ditto "dist/WrightDock.app" "$DEST"
codesign --verify --strict "$DEST"
open "$DEST"
echo "Installed and opened: $DEST"
