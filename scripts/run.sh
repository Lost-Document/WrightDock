#!/bin/bash
# Quits a running copy, rebuilds, and opens the new build.
set -euo pipefail
cd "$(dirname "$0")/.."
if pgrep -x VerticalDock >/dev/null 2>&1; then
    pkill -x VerticalDock || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x VerticalDock >/dev/null 2>&1 || break; sleep 0.2; done
fi
./scripts/build.sh
open "dist/VerticalDock.app"
