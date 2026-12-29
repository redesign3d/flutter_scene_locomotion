#!/usr/bin/env bash
set -euo pipefail
if (( $# != 2 )); then
  echo "Usage: $0 UE5_RIG.fbx MIXAMO_RIG.fbx" >&2
  exit 64
fi
mkdir -p build/private-motion
for family in rigify ue5 mixamo; do
  case "$family" in
    rigify) source=rigify; mode=blender ;;
    ue5) source="$1"; mode=blender-local ;;
    mixamo) source="$2"; mode=blender ;;
  esac
  output="build/private-motion/$family-rig.json"
  "${BLENDER_BIN:-blender}" --background --factory-startup --python-exit-code 1 \
    --python tool/blender/profile_probe.py -- "$source" "$output" "$mode" > "$output.log"
  "${DART_BIN:-dart}" run tool/profile_probe.dart "$output" "$family"
done
