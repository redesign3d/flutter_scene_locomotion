#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../build/graph-evidence"
for rate in 1 4; do
  ffmpeg -loglevel error -y -framerate "120/$rate" -i interruption/%04d.png -c:v libx264 -crf 15 -pix_fmt yuv420p "interruption-$rate.mp4"
  ffmpeg -loglevel error -y -framerate "30/$rate" -i movie/%04d.png -c:v libx264 -crf 15 -pix_fmt yuv420p "workshop-$rate.mp4"
  ffmpeg -loglevel error -y -framerate "30/$rate" -i original/%04d.png -framerate "30/$rate" -i codec2/%04d.png -filter_complex "hstack" -c:v libx264 -crf 15 -pix_fmt yuv420p "compression-$rate.mp4"
  ffmpeg -loglevel error -y -framerate "30/$rate" -i ../action-frames/linear/%04d.png -framerate "30/$rate" -i ../action-frames/inertial/%04d.png -filter_complex hstack -c:v libx264 -crf 15 -pix_fmt yuv420p "transitions-$rate.mp4"
done
