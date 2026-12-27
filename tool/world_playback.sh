#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../build/world-evidence"
ffmpeg -loglevel error -y -framerate 30 -i 'actor-1.0/%04d.png' \
  -framerate 30 -i 'actor-1.25/%04d.png' -filter_complex 'hstack=inputs=2' \
  -pix_fmt yuv420p -crf 15 -c:v libx264 comparison.mp4
ffmpeg -loglevel error -y -i comparison.mp4 -vf 'setpts=4*PTS' \
  -pix_fmt yuv420p -crf 15 -c:v libx264 quarter-speed.mp4
