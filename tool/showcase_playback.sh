#!/usr/bin/env bash
# Left is authored, right is motion matching. Same motor and command stream.
set -euo pipefail
cd "$(dirname "$0")/../build/fg"
for course in tour changes; do
  ffmpeg -loglevel error -y -framerate 30 -i "$course-standard-authored/%04d.png" \
    -framerate 30 -i "$course-standard-search/%04d.png" -filter_complex 'hstack=inputs=2' \
    -pix_fmt yuv420p -crf 15 -c:v libx264 -threads 3 "$course.mp4"
  ffmpeg -loglevel error -y -i "$course.mp4" -vf 'setpts=4*PTS' \
    -pix_fmt yuv420p -crf 15 -c:v libx264 -threads 3 "$course-quarter.mp4"
done
