#!/usr/bin/env bash
# Manual only. No timing thresholds are applied to a shared CI runner.
set -euo pipefail
cd "$(dirname "$0")/.."
dest="${1:-build/performance}"
mkdir -p "$dest"
dart compile exe benchmarks/runtime/native.dart -o "$dest/actor"
dart compile js -O3 benchmarks/runtime/web.dart -o "$dest/actor.js"
dart compile exe benchmarks/search/oracle.dart -o "$dest/oracle"
dart compile exe benchmarks/runtime/diagnostics.dart -o "$dest/diagnostics"
dart compile exe benchmarks/runtime/stages.dart -o "$dest/stages"
"$dest/actor" > "$dest/desktop.json"
python3 tool/benchmark_browser.py "$dest/actor.js" "$dest/web.json" --chrome "${CHROME_EXECUTABLE:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
"$dest/oracle" > "$dest/search.json"
"$dest/diagnostics" > "$dest/diagnostics.json"
dart --enable-vm-service=0 benchmarks/runtime/allocations.dart | tail -1 > "$dest/allocations.json"
"$dest/stages" > "$dest/stages.json"
python3 tool/performance_report.py "$dest"
