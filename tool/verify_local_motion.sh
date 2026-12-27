#!/usr/bin/env bash
# Optional private Y Bot smoke test. Never include these files in CI artifacts.
set -euo pipefail
cd "$(dirname "$0")/.."
dir=build/private-motion
mkdir -p "$dir"
python3 - "${1:-$HOME/Downloads/mixamo}" "$dir/mixamo.json" <<'PY'
import json
from pathlib import Path
import sys
files = {p.stem.casefold(): p.resolve() for p in Path(sys.argv[1]).iterdir()
         if p.suffix.lower() == ".fbx"}
clips = []
for role, name in [('walk', 'Walking'), ('turn', 'Change Direction'),
                   ('stand', 'Standing Up'), ('jump', 'Jump')]:
    path = files.get(name.casefold())
    if not path:
        raise SystemExit(f"Missing {name}.fbx in {sys.argv[1]}")
    clips.append(dict(source=str(path), clipId=role, loop=False, rootPolicy='inPlace'))
Path(sys.argv[2]).write_text(json.dumps(dict(schemaVersion=1,
    skeleton=clips[0]['source'], profile='mixamo',
    animations=[c['source'] for c in clips], output='bundle', clips=clips)))
PY
dart run bin/import.dart --config "$dir/mixamo.json" --blender "${BLENDER_BIN:-blender}" --force
flutter test --no-pub -d macos integration_test/local_motion.dart
ffmpeg -loglevel error -y -framerate 30 -i "$dir/frames/%04d.png" -frames:v 390 \
  -c:v libx264 -pix_fmt yuv420p -crf 15 "$dir/playback.mp4"
echo "$dir/playback.mp4"
