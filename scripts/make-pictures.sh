#!/bin/bash
# Makes the README's pictures in docs/images: the dock's real view and rules
# over a made-up desktop (Sources/VerticalDock/Demo.swift). Nothing on your
# screen is touched or in them. Needs ffmpeg.
set -euo pipefail
source "$(dirname "$0")/common.sh"
FLAGS[2]="$SCRATCH-demo"
swift build -c release --product VerticalDock -Xswiftc -DDEMO "${FLAGS[@]}"
APP="$SCRATCH-demo/release/VerticalDock"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
mkdir -p docs/images
# Each is its own process and its own files, so they're made at the same time.
one() {
    DYLD_FRAMEWORK_PATH="$SCRATCH-demo/release" "$APP" --pictures "$WORK" "$1"
    [[ "$1" == hero ]] && { cp "$WORK"/hero-*.png docs/images/; return; }
    ffmpeg -v error -y -framerate 20 -i "$WORK/$1/%04d.png" \
        -vf "scale=1000:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=160:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" "docs/images/$1.gif"
}
JOBS=(); for name in hero splits search snap; do one "$name" & JOBS+=($!); done
for job in "${JOBS[@]}"; do wait "$job"; done
ls -lh docs/images
