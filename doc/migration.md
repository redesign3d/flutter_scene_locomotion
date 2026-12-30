# Moving from the four-clip mixer to an animation graph

The [four-clip mixer](../README.md#four-clip-character-mixer) still works for
an in-place character. Switch to a graph when you need authored transitions,
layered actions, motion matching or explicit root ownership. One model should
have one pose writer.

## Replace one character

1. **Keep the existing motor.** Record the accepted horizontal speed after
   collision, jump timing and placement. These are the inputs you previously
   passed to `LocomotionMixer.advance` and the model transform.
2. **Load the same takes.** Resolve the target skeleton, check the bind pose
   and choose in-place or extracted root motion during [import](import.md).
   Walk and run phase should begin on the same foot. Map unfamiliar bones
   and calibrate the basis using [Map and calibrate](world.md#map-and-calibrate).
3. **Start with one clip.** The [playOne recipe](../example/lib/recipes.dart)
   creates a graph with one `Clip` node, compiles it for a skeleton and creates
   an instance. You can try it without a renderer before supplying a
   `PoseBinding`. For a locomotion graph, see
   [makeGraph](../example/lib/scenarios/actions.dart).
4. **Choose the movement owner.** If the motor already advances the actor,
   do not add extracted travel to that position. Choose `RootAuthority` per
   axis. Use the [proposal and resolution sequence](world.md#select-one-movement-authority)
   for movement constrained by walls, steps or moving supports.
5. **Switch at a reset boundary.** Stop calling the old mixer's `advance` and
   `apply` methods and release the reference to it. Bind the graph to the
   model, initialize the motor and reset foot placement and actions together.
   A [course reset](../example/lib/scenarios/session.dart) also clears motion
   history and pending inputs.
6. **Present once per frame.** Complete all fixed steps before calling
   `AnimationInstance.apply`. Use the resolved contact event for a footprint.
   A gait phase or an authored clip marker alone cannot tell you where a
   foot met a moving surface.

## Map the old calls

| Previous API | Graph path |
| --- | --- |
| `idle`, `walk`, `run` and `jump` takes | Register motion clips and reference their IDs from nodes in a [Dart or JSON graph](formats/graph.md). |
| `advance(dt, speed: speed)` | Use `step` for direct playback. For collision-aware movement, call `propose`, move the motor once, place the actor and call `resolve` with actual travel. |
| `planted(left: true)` | Apply foot placement to the accepted pose and consume the final contact payload. |
| `apply()` | Commit a presented pose with `apply` or `commit`. Calling both would duplicate the write. |
| `reset()` | Reset the graph and its host state together. Reinitialize contacts on teleport. |

## Preserve a session

A graph checkpoint depends on the compiled layout, skeleton, library and
resident motion data. Keep the compatible assets available and reattach
the pose database for matching. Save the motor, props and input state
alongside the graph as shown in
[Playground.checkpoint](../example/lib/scenarios/gameplay.dart). Restore
listeners and presentation bindings in the host. A checkpoint contains
neither renderer objects nor the original motion bytes.

Use `replaceGraph` to migrate a compatible plan. Pass `fullReset: true` only
when discarding incompatible state is intentional. Keep your own rollback copy
until the replacement succeeds. Register custom nodes and predicates by
versioned name in `GraphRegistry` before loading a saved graph.

BVH files carry no axes or units, and standard BVH rotation channels are
degrees. Pass an explicit `basis` and `sourceId` to the Dart parser. Set
`radianChannels: true` only for an older source whose channels are already
radians, and regenerate the affected clips after changing either option.
Clearing a cache alone cannot convert units.

```dart
import 'package:flutter_scene_locomotion/bvh.dart';

final walk = BvhImporter.parse(
  bvhText,
  options: const BvhImportOptions(
    sourceId: 'walk-cycle',
    basis: SourceBasis(
      rightAxis: '+X',
      upAxis: '+Y',
      forwardAxis: '-Z',
      rightHanded: true,
      unitScaleMetres: 1.0,
    ),
    radianChannels: false,
  ),
);

// Older exporter whose rotation channels are radians.
final legacyWalk = BvhImporter.parse(
  legacyBvhText,
  options: const BvhImportOptions(
    sourceId: 'legacy-walk-cycle',
    basis: SourceBasis(
      rightAxis: '+X',
      upAxis: '+Y',
      forwardAxis: '-Z',
      rightHanded: true,
      unitScaleMetres: 1.0,
    ),
    radianChannels: true,
  ),
);
```

Replace the example `basis` with the source file's declared axes and unit scale.
Omitting it fails with `bvh.missing_basis`.

## Compare the two controllers

Replay the same inputs through both controllers. Start with a straight walk,
then an obstructed turn, a jump and a moving platform. Compare accepted root
travel, planted foot positions and final contact events. Add masked actions
and [motion matching](formats/pose_database.md) after the base movement agrees.
The [workshop guide](feature-index.md) links the playable controls, public
recipes and replay commands.
