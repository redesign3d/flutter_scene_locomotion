# flutter_scene_locomotion

<p>
  <a href="https://github.com/redesign3d/flutter_scene_locomotion/releases"><img alt="Version 0.0.0" src="https://img.shields.io/badge/version-0.0.0-315478"></a>
  <!-- Enable after publication on pub.dev
  <a href="https://pub.dev/packages/flutter_scene_locomotion"><img alt="pub.dev" src="https://img.shields.io/pub/v/flutter_scene_locomotion"></a>
  -->
  <a href="https://github.com/redesign3d/flutter_scene_locomotion/actions/workflows/verify.yml"><img alt="CI on main" src="https://img.shields.io/github/actions/workflow/status/redesign3d/flutter_scene_locomotion/verify.yml?branch=main&amp;label=CI"></a>
  <a href="#license"><img alt="Code license MIT" src="https://img.shields.io/badge/license-MIT-22863a"></a>
  <a href="https://github.com/redesign3d/flutter_scene_locomotion/stargazers"><img alt="GitHub stars" src="https://img.shields.io/github/stars/redesign3d/flutter_scene_locomotion?style=flat"></a>
</p>

<p>
  <img alt="macOS supported" src="https://img.shields.io/badge/macOS-supported-315478?style=flat&amp;logo=apple&amp;logoColor=white">
  <img alt="iOS supported" src="https://img.shields.io/badge/iOS-supported-315478?style=flat&amp;logo=apple&amp;logoColor=white">
  <img alt="Android supported" src="https://img.shields.io/badge/Android-supported-315478?style=flat&amp;logo=android&amp;logoColor=white">
  <img alt="Web supported" src="https://img.shields.io/badge/Web-supported-315478?style=flat&amp;logo=googlechrome&amp;logoColor=white">
</p>

<p>First planned release · <a href="https://semver.org/">0.1.0-beta</a></p>

Build animated characters and props for Flutter Scene with skeletal animation
graphs, motion matching, layered actions, collision-aware movement and foot IK.
Use the four-clip mixer for a simple character or compose a custom graph.

[Developer guide](docs/guide/README.md) · [GitHub Wiki](https://github.com/redesign3d/flutter_scene_locomotion/wiki) ·
[Your first character](docs/guide/Your-first-character.md) · [API reference](docs/guide/API-reference.md)

**Development preview** · [Release status](docs/verification/release.md) ·
[Feature and command index](doc/feature-index.md) ·
[Migration guide](doc/migration.md) ·
[Performance](docs/performance.md) · [API](doc/api.md)

## Run the workshop

Run the launcher on macOS with Flutter 3.50.4 and Xcode. It creates a
disposable host with Flutter GPU enabled and bundled character assets.

```sh
flutter pub get
bash tool/verify_consumer.sh --demo
```

For Chrome use `DEVICE=chrome bash tool/verify_consumer.sh --demo`. For iOS or
Android, set `DEVICE` to the target ID listed by `flutter devices` and install the
corresponding platform SDK.

Start with **Guided run**. Select **Direction changes** and press **M** to
compare search against authored blends. In **Free movement**, use WASD,
Shift and Space. Drag to orbit or use **Front**/**Side**/**Rear** presets.
Press P to pause, period to step, R to reset and V to inspect. Select
**Blend lab** to experiment with the action layers. The complete control,
feature and recipe index is in [doc/feature-index.md](doc/feature-index.md).
Use `bash tool/verify_consumer.sh --showcase` for the renderer and gameplay
showcase check.

## Supported platforms

| Platform | Status | Rendering |
| --- | --- | --- |
| macOS | Supported | Impeller / Flutter GPU |
| iOS | Supported | Impeller / Flutter GPU |
| Android | Supported | Impeller / Flutter GPU |
| Web | Supported | WebGL 2 |

## Install from Git

Access to the private repository is required. Pin a reviewed commit in
place of main for reproducible builds. The package uses Flutter Scene ^0.25.0.

```yaml
dependencies:
  flutter_scene_locomotion:
    git:
      url: https://github.com/redesign3d/flutter_scene_locomotion.git
      ref: main
```

## Build your own controller

1. [Import clips](doc/import.md) and [bind a character](doc/api.md#opening-an-imported-character).
2. Start with [runnable Dart recipes](example/lib/recipes.dart) for playback,
   a prop state machine, a tail, layered motion matching and
   contact routing. See the [feature index](doc/feature-index.md) for the
   feature-to-command map and [graph format](doc/formats/graph.md) for
   serialization.
3. [Bake a pose database](doc/formats/pose_database.md) for trajectory search.
   Keep the authored gait as fallback.
4. Connect [movement and contacts](doc/world.md). The [example session](example/lib/scenarios/session.dart)
   shows per-character quality, history and debugging.
5. Run `flutter test test/consumer/recipes_test.dart` to check the recipes.
   Hosted verification is manual only.

## Optional touch controls

Import `package:flutter_scene_locomotion/flutter_controls.dart` separately from the
animation APIs. Place `MobileCharacterControls` over the viewport in a `Stack`:

```dart
if (supportsCharacterTouchControls)
  MobileCharacterControls(
    focused: viewportFocus.hasFocus,
    onFocusRequested: viewportFocus.requestFocus,
    onMove: (axes, sprint) {
      devices.stick = V3(axes.dx, 0, axes.dy);
      devices.sprint = sprint;
    },
    onLook: (delta) => rotateCamera(delta),
    onJump: requestJump,
  ),
```

The axes use screen right/down; the stick preserves analog magnitude and the
outer ring requests sprint. The surrounding viewport must rebuild when its
focus changes. The first interaction after focus loss requests focus; held
input is cleared on focus loss, pointer cancellation, app deactivation,
disabling or disposal. Optional `onCrouch` and `onAim` callbacks add toggle
buttons. Screen readers can move or stop with the joystick's custom actions
and look using directional actions. The overlay confines its hit testing to
its viewport; place HUD buttons above it in the stack. The touch capability
helper recognizes iOS, Android and touch-capable web browsers, including
tablets. Hosts can choose a different visibility policy if needed.

The workshop expands the playable viewport on touch devices; its top-right
button returns to the workshop panel. Its input adapter queues a jump until the
next simulation step so a quick tap is not lost between frames.

## Four-clip character mixer

The mixer plays four in-place clips on one rig through Flutter Scene.
Each character needs its own model instance and mixer. The caller owns input,
movement, collision, foot IK and interactions with the world.

Both locomotion loops must begin at left foot contact. Measure the distance
covered between consecutive left contacts before removing forward travel.
Stance fraction is the portion of a full cycle each foot stays on the ground.
Jump times are seconds from the first frame of a single take that contains
the crouch, launch, flight, landing and recovery.

```dart
final mixer = LocomotionMixer(
  model,
  idle: 'Idle',
  walk: (name: 'Walk', strideMetres: 1.77, stanceFraction: .55),
  run: (name: 'Run', strideMetres: 2.79, stanceFraction: .28),
  jump: 'Jump',
  takeoffSeconds: 17 / 120,
  touchdownSeconds: 89 / 120,
);
```

1. Call `advance(dt, speed: horizontalSpeed)` for each simulation step.
   Use actual metres per second after collision resolution. During a jump
   pass `anticipation` from zero to one before launch and `flight` from zero
   to one in the air. Return to `flight: null` on touchdown.
2. Call `apply()` once per rendered frame before reading the bones.
   The mixer owns its own player. Registering the same clips on the model
   separately would allow the scene update to overwrite the pose.
3. Use `planted(left: true)` and `planted(left: false)` to gate foot IK or
   effects. Call `reset()` and `apply()` on respawn.

To migrate gradually, register the same takes in a library and build the
graph alongside the mixer. Transfer pose ownership to the graph once the
new controller drives the character. Keep proprietary motion files local.
See the [migration guide](doc/migration.md) for the mapping, saved-state
rules and optional local Y Bot/user-motion workflow through the same
importer.

[Implementation backlog](implementation-backlog.md) · [Verification workflow](.github/workflows/verify.yml)

## License

Package code is [MIT](LICENSE) © 2026 Simon Daeubler.
The workshop uses [KayKit Adventurers characters and motion clips](example/assets/models/README.md) under CC0 1.0.
