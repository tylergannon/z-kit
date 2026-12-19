#!/bin/sh
# Run from the proof directory. Click real controls in the hidden SDL window.
set -eu
out=${1:-Relay.mp4}
frames=$(mktemp -d)
trap 'rm -f "$frames"/*.png && rmdir "$frames"' EXIT
SDL_VIDEODRIVER=dummy zig build run -- --replay "$frames" \
    850,40 100,565 770,562 880,295 990,384 220,210 760,295 \
    990,384 580,119 950,563 580,565 580,119 950,563
ffmpeg -nostdin -v error -n -framerate 1/2 -start_number 1 -i "$frames/%03d.png" \
    -vf 'fps=24,format=yuv420p' -c:v libx264 -crf 15 -preset fast \
    -movflags +faststart "$out"
