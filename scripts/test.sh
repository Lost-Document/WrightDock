#!/bin/bash
# Runs the checks for the dock's rules (Sources/DockChecks). Nothing opens,
# and your dock file and the macOS Dock are never touched.
set -euo pipefail
source "$(dirname "$0")/common.sh"
if ! OUT="$(swift build -c debug --product DockChecks "${FLAGS[@]}" 2>&1)"; then
    echo "$OUT" | grep -E "error" || echo "$OUT"
    echo "The checks didn't build."
    exit 1
fi
"$(swift build -c debug "${FLAGS[@]}" --show-bin-path)/DockChecks"
