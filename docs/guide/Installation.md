# Installation

[Locomotion](README.md) / Getting started

There are two ways to start. Launch the workshop to explore a finished character, or create a Flutter app next to the repository to build the first character yourself.

## Launch the workshop

Check out the repository with an account that has read access. The project pins Flutter 3.50.4. Use that SDK on your path. The launcher runs on a Mac with Xcode and uses Apple's PlistBuddy even when Chrome is the target.

```sh
git clone https://github.com/redesign3d/flutter_scene_locomotion.git
cd flutter_scene_locomotion
flutter pub get
DEVICE=chrome bash tool/verify_consumer.sh --demo
```

For macOS, omit `DEVICE=chrome`. The [launcher](../../tool/verify_consumer.sh) prepares a temporary Flutter host and copies the example assets. Edit the repository's example files if you want to keep a change between runs.

Choose **Guided run → Direction changes** and press **M** to compare motion matching with authored blends. In **Free movement**, use WASD, Shift and Space. Drag to orbit. Press **P** to pause, **.** to step, **V** to inspect and **R** to reset. See [the full workshop index](../../doc/feature-index.md).

## Add Locomotion to a new app

From the repository's parent directory, run `flutter create motion_demo` and enter that folder. Add these entries to its existing `pubspec.yaml`. Version `0.0.0` is distributed from Git or a checkout. The package requires Dart 3.10 or later in the 3.x series and depends on Flutter Scene `^0.25.0`. The sample app uses `material_ui` for the Flutter shell and `vector_math` for camera vectors.

```yaml
dependencies:
  flutter:
    sdk: flutter
  material_ui: ^1.14.0
  flutter_scene: ^0.25.0
  vector_math: ^2.4.4
  flutter_scene_locomotion:
    path: ../flutter_scene_locomotion
```

For a Git dependency replace the `path` line with the following block indented under `flutter_scene_locomotion`. Use a reviewed commit ID in place of `main` when pinning a build.

```yaml
    git:
      url: https://github.com/redesign3d/flutter_scene_locomotion.git
      ref: main
```

Follow [Flutter Scene installation](https://fscene.dev/getting-started/installation/) for Flutter GPU on native targets. Web uses WebGL 2. Run `flutter pub get` in the app after editing the manifest. The next page copies a small example from the checkout, so keep that folder available even if your dependency comes from Git.

---

← [Welcome to Locomotion](README.md) · [Your first character](Your-first-character.md) →
