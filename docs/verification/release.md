# Release review · 0.1.0 development snapshot

**Blocked.** The [backlog](../../implementation-backlog.md), [P0](P0.md)
and [P1](P1.md) remain authoritative. [Epic E issues 1–10](https://github.com/redesign3d/flutter_scene_locomotion/issues)
remain open. Lightveil stayed at 668e1f0 with the ffb4e16 locomotion tree.

## Local verification

Flutter 3.50.4, Flutter Scene 0.25.0 and 0.25.1 in the isolated consumer.
The first CPU run timed out during the Blender comparison. The same test
passed alone and the clean rerun passed all 634 tests with the original limit.
Analysis passed after correcting a benchmark lint. Hosted verification was
not dispatched.

```sh
flutter pub get
flutter analyze
flutter test --exclude-tags gpu
dart run tool/smoke.dart
flutter test --enable-impeller --enable-flutter-gpu test/fixtures/gpu_fixture_check.dart
flutter test -d macos integration_test/binding_gpu_test.dart
flutter test -d macos integration_test/graph_gpu_test.dart
flutter test -d macos integration_test/gameplay_replay_test.dart
bash tool/verify_consumer.sh
bash tool/showcase_playback.sh
```

Use the Blender paths in [P0](P0.md). The native GPU tests, JS compilation
and Node smoke check passed. The generated models matched the checked-in
files. [Native playback](artifacts/p2/showcase.json) contains 1,650 frames
across five cases. Browser playback was observed in Chrome. The iPhone
[profile receipt](artifacts/p2/ios.json) covers the same five cases with
55 sampled readbacks. Wireless VM discovery failed, so the signed app ran
the assertions locally and wrote Documents/showcase.json. The temporary
app was removed. Local movies and private motion assets stay out of Git.

## Pending sign-off

- Complete the temporal review for SL-029 and the outstanding Epic E checks.
- Combine newly imported motion, matching, contacts, checkpoint restoration
  and rig changes in one fresh consumer. Current tests cover separate paths.
- Complete the criterion-by-criterion SL-046–054 review and predecessor
  audit. Check [allocation and GPU limits](../performance.md) and review
  realtime and quarter-speed footage before promoting the release.
