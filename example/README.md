# Motion workshop

Start **Guided run** for a 13-second loop with movement, jump, wall collision,
layers, moving support, interaction, fall and recovery. Use **Direction changes**
to replay the same inputs with **Motion matching** on or off, **Free movement**
and the other courses for direct control, **Blend lab** for graph inputs and
action layers, and **Clip library** to preview loaded takes.

## Controls

- WASD moves, Shift sprints, Q strafes, Space jumps and C toggles crouch.
  Z/E turn and dragging orbits the view. The on-screen arrows and toggles send
  the same inputs and carry semantics labels.
- Pause (**P**), Step (`.`), Reset (**R**), Fall (**F**), Get up (**G**), Reach
  switch (**I**), match toggle (**M**) and debugger (**V**) are keyboard
  shortcuts. **¼×**, **½×** and **1×** change inspection playback speed without
  changing the fixed simulation step.
- **Fall** gives physics control. Once the character settles, **Get up**
  requests a clearance check and the corresponding recovery. **Reach switch**
  starts the interaction. Blocked or cancelled reaches do not increment the
  counter.
- The **View** panel has **Front**, **Side** and **Rear** presets, drag orbit,
  follow **Distance** and **Distance LOD**. **Inspection** records snapshots,
  breaks on events/transitions, scrubs, toggles source/overlays and copies a
  replay trace.
- **Profile and transitions** swaps the bundled Knight/Barbarian or the local
  Mixamo profile and adjusts the Move/Turn graph thresholds before rebuilding.
- Load or binding failures show the selected rig, remediation and exception
  text. **Use bundled rig** reloads the packaged character.

On a phone or touch browser, enable a playable course and use the joystick to
walk (push to the rim to sprint), swipe to look, and the right buttons to
crouch, aim or jump. The top-right button expands/returns the player viewport.

Run from the repository root on macOS with Xcode and the pinned Flutter SDK on PATH.

```sh
flutter pub get
bash tool/verify_consumer.sh --demo
```

The launcher creates a temporary host with Flutter GPU enabled. It copies the
files in this directory and points the host at the package in this checkout.
The default target is macOS. Set `DEVICE=chrome` for the browser or use the ID
of a configured mobile device or simulator. Exit Flutter to remove that host. Edit the sources
here and relaunch to test edits.

## What to try

- In **Blend lab**, switch off **Scripted sequence**. Set speed and heading
  independently and try **wave** while walking. **Hit** plays on another layer
  and **interact** takes full-body control. Cancel before contact and release
  during the hold.
- Select **¼×** and **Pause** for slow inspection. **Save** during the hold,
  release, **Restore** and release again. The host restores movement input
  history, counters and action ID alongside the graph checkpoint.
- Select **Direction changes** to compare the same fixed input stream through
  authored blends and motion matching.
- Press **V** or enable **Record** to inspect frames and copy a trace for
  `tool/replay.dart`.

The workshop uses KayKit's CC0 Knight and Barbarian characters and their
embedded locomotion takes. See [asset provenance](assets/models/README.md).
[The script and authored tracks](lib/scenarios/actions.dart) supply supplemental
graph actions. The example loads [versioned JSON](assets/graphs/workshop.json)
using only public runtime APIs. To change the graph, edit its Dart authoring
function and regenerate the JSON from the repository root.

```sh
flutter test --no-pub test/graph/export_workshop.dart
```

See the [feature and command index](../doc/feature-index.md), the
[graph contract](../doc/formats/graph.md), the [migration guide](../doc/migration.md)
and the [world contract](../doc/world.md). The gameplay courses use a character motor and collision shapes. The blend lab
supplies authored control inputs.

## Optional local motion

Import a local Mixamo bundle under `build/private-motion/bundle` with the
[import guide](../doc/import.md). The launcher copies it into the temporary host.

```sh
bash tool/verify_consumer.sh --demo-local build/private-motion/bundle
```

The launch copies `build/private-motion/bundle` into the disposable host and
selects **Local Mixamo**. Every imported clip appears as `local.<id>` in
**Clip library**. The import configuration, additional take IDs and error
diagnostics are documented in [import.md](../doc/import.md). Integration uses
`MotionLibrary.openImported` and the Mixamo profile as shown in
[showcase.dart](lib/scenarios/showcase.dart).

Separately, use this four-take Y Bot capture check with your own compatible
Walking, Standing Up, Change Direction and Jump FBX exports (include the skin
in Walking). You need Blender, FFmpeg and macOS.

```sh
export BLENDER_BIN="/Applications/Blender.app/Contents/MacOS/Blender"
bash tool/verify_local_motion.sh "$HOME/Downloads/mixamo"
```

That script imports a separate library, binds it to the exported character and
renders a 13-second in-place sequence through the graph. The name mapping and
height checks are specific to those four takes. Inputs, library, PNGs,
playback.json and playback.mp4 stay in ignored `build/private-motion/`. Keep
them local; the workshop, fixtures and CI work without these files.
