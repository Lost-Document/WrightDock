#!/bin/bash
# Quits a running copy (it puts the macOS Dock back first), rebuilds, and opens the new build.
set -euo pipefail
source "$(dirname "$0")/common.sh"
./scripts/build.sh
if pgrep -x VerticalDock >/dev/null 2>&1; then
    pkill -x VerticalDock || true
    for _ in $(seq 1 40); do pgrep -x VerticalDock >/dev/null 2>&1 || break; sleep 0.2; done
fi
open "dist/VerticalDock.app"
