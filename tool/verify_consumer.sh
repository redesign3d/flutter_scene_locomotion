#!/usr/bin/env bash
# Resolve the application twice in isolation. No repository lockfile edits.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
caller="$PWD"
workspace="$(mktemp -d)"
trap 'rm -rf "$workspace"' EXIT
cd "$workspace"
flutter create --platforms=web,macos,ios,android --no-pub --project-name motion_workshop app
cd app
cp -R "$root/example/lib/." lib/
cp -R "$root/example/assets" assets
/usr/libexec/PlistBuddy -c 'Add :FLTEnableFlutterGPU bool true' ios/Runner/Info.plist
python3 - <<'PY'
from pathlib import Path
p = Path('android/app/src/main/AndroidManifest.xml')
s = p.read_text()
if 'EnableFlutterGPU' not in s:
    s = s.replace("        <!-- Don't delete the meta-data below.", '        <meta-data android:name="io.flutter.embedding.android.EnableFlutterGPU" android:value="true" />\n        <!-- Don\'t delete the meta-data below.', 1)
    p.write_text(s)
PY
device="${DEVICE:-macos}"
showcase_output="${SHOWCASE_OUTPUT-$root/build/fg}"
mode="${1:-}"
if [[ "$mode" = "--demo" || "$mode" = "--demo-local" ]]; then
  sed "s|path: \.\.$|path: $root|" "$root/example/pubspec.yaml" > pubspec.yaml
  flags=()
  # Compile the browser workshop ahead of time for a quicker first scene.
  if [[ "$mode" = "--demo" && "${2:-}" = "--release" ]] ||
     [[ "$mode" = "--demo-local" && "${3:-}" = "--release" ]]; then
    flags+=(--release)
  fi
  if [[ "$mode" = "--demo-local" ]]; then
    bundle="${2:-$root/build/private-motion/bundle}"
    [[ "$bundle" = /* ]] || bundle="$caller/$bundle"
    [[ -f "$bundle/library.json" ]] || { echo "Provide an imported Mixamo bundle with library.json" >&2; exit 64; }
    cp -R "$bundle" assets/local
    # Declare each nested Flutter asset folder, without adding private content to Git.
    find assets/local -type d | LC_ALL=C sort | while read -r dir; do
      printf '    - %s/\n' "$dir" >> pubspec.yaml
    done
    flags+=(--dart-define=LOCAL_MOTION=true)
  fi
  flutter pub get
  flutter run -d "$device" --enable-flutter-gpu ${flags[@]+"${flags[@]}"}
  exit
fi
mkdir -p integration_test
sed 's|../../example/lib/|package:motion_workshop/|g' "$root/test/consumer/offline.dart" > integration_test/offline_test.dart
/usr/libexec/PlistBuddy -c 'Add :FLTEnableFlutterGPU bool true' macos/Runner/Info.plist
/usr/libexec/PlistBuddy -c 'Set :com.apple.security.app-sandbox false' macos/Runner/DebugProfile.entitlements
sed 's|../../example/lib/|package:motion_workshop/|g' "$root/test/consumer/showcase.dart" > integration_test/showcase_test.dart
cp -R "$root/test/import/e2e/configs" "$root/test/import/e2e/fixtures" .
cp -R "$root/test/fixtures/workshop" fixtures/workshop
# Add an extra animation-only source (jump.glb) to the motion folder.
cp "$root/test/import/e2e/fixtures/extras/jump.glb" fixtures/motions/jump.glb
for version in '^0.25.0' '0.25.0'; do
  sed -e "s|path: \.\.$|path: $root|" -e "s|flutter_scene: .*|flutter_scene: $version|" "$root/example/pubspec.yaml" > pubspec.yaml
  flutter pub get --offline
  grep -A7 '^  flutter_scene:' pubspec.lock
  if [[ "$mode" = "--showcase" || "$mode" = "--web" ]]; then
    if [[ "$mode" = "--showcase" ]]; then
      flutter test --no-pub -d macos --dart-define=SHOWCASE_OUTPUT="$showcase_output" integration_test/showcase_test.dart
    else
      flutter build web --no-pub --no-wasm-dry-run --no-web-resources-cdn
      mkdir -p "$root/build/fg/web"
      cp -R build/web/. "$root/build/fg/web/"
    fi
    exit
  fi
  dart run flutter_scene_locomotion:import --config configs/e2e_glb_bundle.json --output bundle
  flutter test --no-pub -d macos integration_test/offline_test.dart
  if [[ "$version" = '^0.25.0' ]]; then
    flutter test --no-pub -d macos --dart-define=SHOWCASE_OUTPUT="$showcase_output" integration_test/showcase_test.dart
    flutter build web --no-pub --no-wasm-dry-run --no-web-resources-cdn
    mkdir -p "$root/build/fg/web"
    cp -R build/web/. "$root/build/fg/web/"
  fi
done
