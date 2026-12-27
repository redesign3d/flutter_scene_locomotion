#!/usr/bin/env bash
# Resolve the application twice in isolation. No repository lockfile edits.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
workspace="$(mktemp -d)"
trap 'rm -rf "$workspace"' EXIT
cd "$workspace"
flutter create --platforms=web,macos --no-pub --project-name motion_workshop app
cd app
cp -R "$root/example/lib/." lib/
cp -R "$root/example/assets" assets
if [[ "${1:-}" = "--demo" ]]; then
  sed "s|path: \.\.$|path: $root|" "$root/example/pubspec.yaml" > pubspec.yaml
  flutter pub get
  flutter run -d macos --enable-flutter-gpu
  exit
fi
mkdir -p integration_test
sed 's|../../example/lib/|package:motion_workshop/|g' "$root/test/consumer/offline.dart" > integration_test/offline_test.dart
/usr/libexec/PlistBuddy -c 'Add :FLTEnableFlutterGPU bool true' macos/Runner/Info.plist
/usr/libexec/PlistBuddy -c 'Set :com.apple.security.app-sandbox false' macos/Runner/DebugProfile.entitlements
cp -R "$root/test/import/e2e/configs" "$root/test/import/e2e/fixtures" .
for version in '^0.25.0' '0.25.0'; do
  sed -e "s|path: \.\.$|path: $root|" -e "s|flutter_scene: .*|flutter_scene: $version|" "$root/example/pubspec.yaml" > pubspec.yaml
  flutter pub get --offline
  grep -A7 '^  flutter_scene:' pubspec.lock
  dart run scene_locomotion:import --config configs/e2e_glb_bundle.json --output bundle
  flutter test --no-pub -d macos integration_test/offline_test.dart
  if [[ "$version" = '^0.25.0' ]]; then
    flutter build web --no-pub --no-wasm-dry-run
  fi
done
