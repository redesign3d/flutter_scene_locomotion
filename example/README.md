# Motion workshop

Switch on **Character controls** to use WASD, hold Shift to sprint or Q to strafe,
drag to turn, press Space to jump and C to toggle crouch. **Fall** gives physics
control. Once the character settles, **Get up** requests a clearance check and
the corresponding recovery. **Respawn** clears support locks and physical state.
The view follows the character. The collision course is simulated off camera.
[Playground](lib/scenarios/gameplay.dart) also accepts an external motor frame.

On a phone or touch browser, enable **Character controls** on a playable course.
Drag the left stick to walk and push to its rim to sprint. Swipe the view to
turn, and use the right buttons to crouch, aim or jump. The top-right button
returns to the workshop panels.

Run from the root of flutter_scene_locomotion with Xcode or the Android SDK and the pinned Flutter SDK on PATH.

```sh
flutter pub get
bash tool/verify_consumer.sh --demo
```

The launcher creates a temporary host with Flutter GPU enabled. It copies the files in this directory and points the host at the package in this checkout. macOS is the default device; set `DEVICE` to an iOS or Android device or simulator ID to run there. Exit Flutter to remove that host. Edit the sources here and relaunch to test edits.

## What to try

* Watch the ten-second script. The character changes speed and direction, waves, carries, reacts and jumps. The first reach is cancelled. Only the second reach should increment the prop counter. The colored contact indicator follows foot events.
* Switch off **Scripted sequence**. Set speed and heading independently, aim the head and try **wave** while walking. **hit** plays on another layer. **interact** takes full-body control. Try cancelling before contact and releasing during the hold.
* Choose **¼×** and **Pause** for slow inspection. Save during the hold, release, restore and release again. The host restores the movement input history, counters and action ID alongside the graph checkpoint.

The workshop uses KayKit's CC0 Knight and Barbarian characters and their embedded locomotion takes; see [asset provenance](assets/models/README.md). [The script and authored tracks](lib/scenarios/actions.dart) supply supplemental graph actions. The example loads [versioned JSON](assets/graphs/workshop.json) using only public runtime APIs. To change the graph, edit its Dart authoring function and regenerate the JSON from the repository root.

```sh
flutter test --no-pub test/graph/export_workshop.dart
```

See the [graph contract](../doc/formats/graph.md) for user-defined rigs and clips. The demo supplies synthetic vertical motion and grounded inputs. It does not simulate a physics world.

## Optional local capture check

Use this separate test with your own compatible Y Bot FBX exports called Walking, Standing Up, Change Direction and Jump. Include the skin in Walking. You need Blender, FFmpeg and macOS.

```sh
export BLENDER_BIN="/Applications/Blender.app/Contents/MacOS/Blender"
bash tool/verify_local_motion.sh "$HOME/Downloads/mixamo"
```

This imports a separate library, binds it to the exported character and renders a 13-second in-place sequence through the graph. The name mapping and height checks are specific to those four takes. The generated inputs, library, 390 PNGs, playback.json and playback.mp4 stay in ignored `build/private-motion/`. Keep them local. The workshop, automated fixtures and CI work without these files.
