# scene_locomotion

A Flutter Scene animation package with a four-clip character mixer and a
separate [motion import pipeline](doc/import.md) for GLB, glTF, BVH and FBX.
The [library API](doc/api.md#opening-an-imported-character) loads named clips
on demand and binds a sampled pose to a model. The [pose graph API](doc/formats/graph.md) adds typed inputs, state
machines, blend spaces, layered actions, fixed steps and checkpoints.

[Character movement and world interaction](doc/world.md) covers retargeting,
collision, terrain contacts, stride and interaction warps, physical animation
and recovery. [P1 verification](docs/verification/P1.md) records the current
coverage. The verification workflow is manual only.

## Motion workshop

The [interactive example](example/lib/main.dart) reads a serialized graph
and uses the articulated test model authored in this repository. Its
synthetic keyframe tracks are independent of any external capture library.
Follow the [example instructions](example/README.md) to switch between
scripted and interactive playback or inspect an action at quarter speed.
See the [verification record](docs/verification/P0.md) for gate status.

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

See [the demo controller](https://github.com/redesign3d/scene_lightveil/blob/main/example/lib/player_character.dart) for a
complete integration. The mixer has no Lightveil dependency.

## Development plan

The [implementation backlog](implementation-backlog.md) tracks the graph
runtime, gameplay layers, controllers and motion matching. See the
[runtime and import review](docs/verification/epics-a-b-review.md) for
which results have evidence and which still need verification.
