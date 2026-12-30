# Installation

[Locomotion](README.md) / Getting started

There are two ways to start. Launch the workshop to explore a finished character, or create a Flutter app next to the repository to build the first character yourself.

## Launch the workshop

Check out the repository with an account that has read access. The project pins Flutter 3.50.4. Use that SDK on your path. The launcher runs on a Mac with Xcode and uses Apple's PlistBuddy even when Chrome is the target.

```sh
git clone https://github.com/redesign3d/flutter_scene_locomotion.git
cd flutter_scene_locomotion
flutter pub get
DEVICE=chrome bash tool/verify_consumer.sh --demo --release
```

The release build compiles before Chrome opens. Once in the browser, the workshop converts embedded clips and builds a motion database. For debugging, omit `--release`. In debug mode that preparation can take a minute or more, and the loading indicator may pause. For the default macOS launch, use `bash tool/verify_consumer.sh --demo`.

The [launcher](../../tool/verify_consumer.sh) prepares a temporary Flutter host and copies the example assets. Edit the repository's example files if you want to keep a change between runs.

The workshop starts in **Guided run**. Select **Direction changes** and press **M** to switch between motion matching and authored blends. Watch the **Motion matching** check mark while the same course repeats. The camera hides a roof or wall when it blocks your view of the character. The obstacle still participates in collision detection.

In **Free movement**, use WASD, Shift and Space. Drag to orbit. Press **P** to pause, **.** to step, **V** to inspect and **R** to reset. See [the full workshop index](../../doc/feature-index.md).

## Add Locomotion to a new app

For **Your first character**, keep a checkout for the model and rig helper. Start in the directory that should contain both projects. If you already cloned the repository for the workshop, return to its parent directory and skip the clone command.

```sh
git clone https://github.com/redesign3d/flutter_scene_locomotion.git
flutter create motion_demo
cd motion_demo
```

The two directories should be siblings. The path in the manifest is relative to `motion_demo/pubspec.yaml`. Locomotion version `0.0.0` requires Dart 3.10 or later in the 3.x series and depends on Flutter Scene `^0.25.0`.

In a fresh app, replace the `dependencies:` section of `pubspec.yaml` up to, but excluding, `dev_dependencies:`. Keep the rest of the file. In an existing app, merge the entries and keep any other dependencies you use. Flutter may already list `material_ui`. Update that line instead of adding a second copy.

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

Follow [Flutter Scene installation](https://fscene.dev/getting-started/installation/) for Flutter GPU on native targets. Chrome uses WebGL 2. If you use Git for the dependency, keep the sibling checkout for the example files and match its revision to the dependency.

Run the following command in `motion_demo`. Continue to **Your first character** to copy and register the assets.

```sh
flutter pub get
```

---

← [Welcome to Locomotion](README.md) · [Your first character](Your-first-character.md) →
