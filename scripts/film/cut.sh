#!/bin/bash
# Turns the takes into docs/images: trims them, crops off the menu bar, makes GIFs. Needs ffmpeg.
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT="$HOME/Library/Caches/WrightDockTools/stage/out"
mkdir -p docs/images
ONLY=" $* "; want() { [[ "$ONLY" == "  " || "$ONLY" == *" $1 "* ]]; }   # cut.sh solo: just that one
cut() { # name from to
    want "$1" || return 0
    ffmpeg -v error -y -ss "$2" -to "$3" -i "$OUT/$1.mov" \
        -vf "crop=iw:ih-62:0:62,fps=15,scale=1000:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=200:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle" "docs/images/$1.gif"
}
still() { want "$1" || return 0; ffmpeg -v error -y -i "$OUT/$1.png" -vf "${3:+crop=$3,}scale=$2:-1:flags=lanczos" "docs/images/$1.png"; } # name width [crop w:h:x:y]
JOBS=()
cut solo 1.4 12.5 & JOBS+=($!)
cut splits 1.4 19.8 & JOBS+=($!)
cut places 1.4 16.4 & JOBS+=($!)
cut search 0.8 9.3 & JOBS+=($!)
cut snap 1.4 8 & JOBS+=($!)
cut switcher 0.9 6.5 & JOBS+=($!)
cut settings 1.2 13 & JOBS+=($!)
for look in light dark; do still "hero-$look" 1800 & JOBS+=($!); done
still menubar 860 860:940:920:0 & JOBS+=($!)
still rowmenu 860 860:940:1540:0 & JOBS+=($!)
for job in "${JOBS[@]}"; do wait "$job"; done
ls -lh docs/images
