# Motion workshop guide

See the [baked database recipe](baked_recipe.md) for offline selection, cache budgets and clip reloads.

Run these commands from the repository root on macOS with the pinned Flutter
SDK and Xcode. The launcher creates a temporary Flutter host, copies the
bundled example and points the host at the local package. Exit Flutter and
relaunch to pick up changes to the example.

```sh
flutter pub get
bash tool/verify_consumer.sh --demo
```

The default target is macOS. To open Chrome, use
`DEVICE=chrome bash tool/verify_consumer.sh --demo`. For another target,
choose its ID from `flutter devices` and set `DEVICE` to that value.
The launcher uses macOS tools even when the target is a browser or a phone.

## Try a course

| Goal | Controls | What to look for |
| --- | --- | --- |
| Follow a complete sequence | Start **Guided run**. Use **¼×** to slow it down. | The character walks, jumps, collides, reaches, falls and recovers. |
| Move the character | Select **Free movement**. Use WASD, Shift to sprint, Q to strafe, Space to jump, C to crouch and Z/E to turn. | Speed and the active support update as the motor accepts movement. |
| Check foot placement | Select **Ramp** or **Platform**. Toggle **Foot IK** and **Stride** separately. | Compare the feet with the slope or moving surface and watch the contact marks. |
| Compare movement policies | Select **Direction changes** and press **M** to toggle matching. Enable **Candidate costs**. | The same sequence of turns exposes search decisions and authored fallback. |
| Reach a prop | Select **Interaction**. Change the target distance and warp root ownership, then press **I** while free. | The switch counter changes on a successful reach. A blocked or cancelled reach leaves it unchanged. |
| Apply a physical impulse | In a movement course press **F**, wait for the body to settle, then press **G**. | Recovery depends on pose, rest and clearance. |
| Try an action layer | In **Blend lab**, turn off **Scripted sequence**. Set speed, heading and aim, then play **wave**, **carry**, **nod**, **hit** or **interact**. | Compare masked gestures with a full-body action. Try **Cancel** before contact and **Release** during a hold. |
| Restore a hold | In **Blend lab**, save during a hold, release it, restore and release again. | The controller restores the graph, inputs, counters and action ID together. |
| Swap takes and rigs | Preview a take in **Clip library**. Switch between Knight and Barbarian in **Profile and transitions**. | The selected rig receives the pose through its profile. Use **Use bundled rig** if a local import fails. |
| Change transitions | Adjust Move and Turn, then rebuild the graph. | Replay the same movement to see where transitions occur. |
| Change the view | Drag to orbit, use Front, Side or Rear and change Distance. Enable **Distance LOD**. | The camera follows the actor. The inspector reports tier and pose sampling changes. |
| Inspect a frame | Press **V** to record. Break on events or transitions, scrub and use the overlays. | Inspect the pose and copy replay JSON for [the trace player](../tool/replay.dart). |

Click the viewport for keyboard focus. **P** pauses, **.** advances a step and
**R** resets the course, placement, camera, inputs, action counters and marks.
Reset also returns playback to normal speed. Recording and distance LOD have
their own switches. Scripted courses and the labs ignore manual movement.
Fall, recovery and reach shortcuts apply outside the labs.

On a touch device, use the joystick in a playable course. Push to its rim to
sprint, swipe to look, and use the jump, crouch and aim buttons. The top-right
button returns to the workshop controls. See the [input adapter](../example/lib/input/character_input.dart).

## Copy a public recipe

Start with [recipes.dart](../example/lib/recipes.dart) for small examples and
[the session](../example/lib/scenarios/session.dart) for the full loop.

| Feature | Starting point | Observable result |
| --- | --- | --- |
| One take | `playOne` | Compile a clip against a skeleton, step it and optionally bind the result to a model. |
| Prop state machine | `gate` | A registered predicate combines key possession with proximity. The graph round-trips through JSON. |
| Non-humanoid chain | `tail` and `TailWave` | A custom `PoseExtension` animates selected links and saves or restores its phase. |
| Action overlays | [makeGraph and Workshop](../example/lib/scenarios/actions.dart) | Slots, montages and masks control which parts of the body an action owns. |
| Motion matching | `layeredSearch` and the [pose database guide](formats/pose_database.md) | Attach the database at the search node and retain an authored fallback. |
| Retargeting | [Showcase and ProfileBinding](../example/lib/scenarios/showcase.dart) | The binding maps a canonical pose to the selected proportions. See [calibration](world.md#map-and-calibrate). |
| Collision and root motion | [Playground](../example/lib/scenarios/gameplay.dart) and [Stage](../example/lib/scenarios/stage.dart) | The motor accepts travel against the same obstacle and support shapes drawn by the scene. |
| Contact events | `routeFootsteps` and [SurfaceConsumer](../example/lib/scenarios/gameplay.dart) | Read the final material and world point after the foot solve. Use them for a sound, mark or ripple and detach the listener before replacing the actor. |
| Debugging | [Inspector](../example/lib/debug/inspector.dart) | Recording and presentation overlays are separate from the simulation step. |

For a new state, edit the Dart graph in [actions.dart](../example/lib/scenarios/actions.dart),
supply its clip and transitions and regenerate the bundled
[workshop JSON](../example/assets/graphs/workshop.json) with
`flutter test --no-pub test/graph/export_workshop.dart`. This command rewrites
the fixture. See the [graph schema](formats/graph.md), [API lifecycle](api.md)
and [four-clip migration](migration.md).

## Use your own Mixamo takes

The workshop ships with redistributable [KayKit assets](../example/assets/models/README.md).
You can supply a skinned Y Bot walk and additional animation-only takes locally.
Create an [import configuration](import.md)
under `build/private-motion/`. Select the skinned file for the skeleton, use the
Mixamo profile and give each take a unique `clipId`. Paths inside the
configuration are relative to its directory. Set its output to `bundle`.
FBX conversion needs Blender.

```sh
dart run flutter_scene_locomotion:import --config build/private-motion/config.json
bash tool/verify_consumer.sh --demo-local build/private-motion/bundle
```

The launcher stages the imported bundle in the temporary host. **Local Mixamo**
loads it through `MotionLibrary.openImported` and exposes each take as
`local.<id>` in **Clip library**. Inspect the import report if binding fails.
Keep both the original files and the generated bundle out of Git.

The separate [four-take capture script](../tool/verify_local_motion.sh) has
specific filenames and overwrites its own generated bundle. Use a separate
output directory for custom imports if you also run that script.

## Related commands

The following commands are available from the repository root. The showcase
and web launcher modes use offline dependency resolution and need a populated
Flutter package cache.

| Command | Purpose |
| --- | --- |
| `flutter test --no-pub test/consumer/recipes_test.dart` | Exercise public consumers without rendering. |
| `flutter test --no-pub test/graph/recipe_test.dart` | Exercise graph extensions and authoring. |
| `flutter test --no-pub test/world/replay_test.dart` | Replay recorded movement and gameplay. |
| `flutter test --no-pub test/motion_matching/matching_test.dart` | Exercise candidate search. |
| `flutter test --no-pub test/quality/inspection_test.dart` | Exercise inspection and quality policies. |
| `bash tool/verify_consumer.sh --showcase` | Run the [macOS showcase](../test/consumer/showcase.dart) in a temporary host. The default output is `build/fg`. |
| `bash tool/verify_consumer.sh --web` | Export a web build to `build/fg/web`. |
