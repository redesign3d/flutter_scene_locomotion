# Motion matching

[Locomotion](README.md) / Guides

A character heading for a sharp turn may have several plausible next poses. Motion matching searches for a candidate that agrees with the current pose and intended path. Keep a state machine for rules such as a locked interaction. Keep an authored gait available when the search has no valid result.

## Bake the search data

Start with the skeleton and motion files from [Importing motion](Importing-motion.md). Here a recipe sits beside `skeleton.json`. Replace the filenames with the actual clip paths. Both example takes are in place, so the velocity supplies their intended travel in metres per second.

```json
{
  "rig": "skeleton.json",
  "sources": [
    {"file": "clips/walk.motion", "velocity": [0, 0, -1.5]},
    {"file": "clips/run.motion", "velocity": [0, 0, -4.0]}
  ]
}
```

From the Locomotion repository root run these authoring commands with the path to your recipe. The output folder must exist.

```sh
dart run bin/build_pose_database.dart build motion/recipe.json motion/travel.slp
dart run bin/build_pose_database.dart inspect motion/travel.slp
dart run bin/build_pose_database.dart validate motion/recipe.json motion/travel.slp
```

`validate` rebakes and compares the database. Rebuild when skeleton, content, sampling rate, features or weights change. A database indexes poses and trajectories. The clip payloads still come from the motion library.

## Connect a streamed search

Declare the baked database in the app assets. Decode its bytes using `PoseDatabase.decode(bytes, skeleton: rig)`. This fragment assumes a compatible `library`, a retained `fallback` clip and a fresh binding.

```dart
final plan = AnimationGraph(
  id: 'travel-search',
  nodes: [
    Clip('gait', fallback.id),
    MotionMatch('search', fallback: 'gait'),
  ],
  output: 'search',
).compile(skeleton: rig, clips: [fallback], library: library);
final player = plan.createInstance(binding: binding);
player.attachDatabase('search', database);
```

The node ID must match the one used for attachment. The database supplies candidates. Before each simulation step, tell that node which movement the character wants. Without an intent the graph keeps using the fallback.

```dart
player.matchIntent('search', localVelocity: const V3(0, 0, -1.5));
player.step(1 / 120);
```

This requests forward walking at 1.5 m/s. Replace the constant with desired actor-local velocity. Call `player.apply()` once before drawing after the fixed steps. In an existing motor loop, supply intent before `propose` and keep its existing stepping path. The [streaming recipe](../../example/lib/recipes.dart) shows cleanup on failure. Dispose the instance before closing the library.

## Provide the right trajectory

Observe collision-resolved placement and the pre-IK pose in `TrajectoryHistory`. For prediction, use a copy of the motor and a detached collision world if moving supports affect the result. Alternatively, supply future `PathSample` values relative to the current actor. Do not advance the live world a second time to answer a prediction query.

The default descriptor samples a short past and future around the actor. A teleport, a long gap or a new support makes prior velocity misleading. Mark discontinuities explicitly. If a turn keeps picking forward poses, inspect local axes and the future samples first. If it switches every step, inspect hold time, cooldown and the cost threshold. The [database format](../../doc/formats/pose_database.md) covers search channels, mirroring, filters and revisions.

---

← [Actions and recovery](Actions-and-recovery.md) · [Diagnostics and replay](Diagnostics-and-replay.md) →
