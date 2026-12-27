#!/usr/bin/env bash
set -euo pipefail
mkdir -p build/private-motion
for family in rigify ue5 mixamo; do
  case "$family" in
    rigify) source=rigify ;;
    ue5) source="${1:-$HOME/Downloads/_SKM_Quinn.FBX}" ;;
    mixamo) source="${2:-$HOME/Downloads/mixamo/Walking.fbx}" ;;
  esac
  output="build/private-motion/$family-rig.json"
  "${BLENDER_BIN:-blender}" --background --factory-startup --python-exit-code 1 \
    --python tool/blender/profile_probe.py -- "$source" "$output" > "$output.log"
  dart run tool/profile_probe.dart "$output" "$family"
done
