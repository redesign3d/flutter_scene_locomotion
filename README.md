# scene_locomotion

Local Flutter Scene package for a controllable character. It mixes four
in-place clips on a single rig through Flutter Scene’s animation player.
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
complete integration. No Atmos dependency or model assets are required by
this package.

## Development plan

The [implementation backlog](implementation-backlog.md) covers the planned
animation graph runtime, import pipeline, gameplay layers, character controllers
and motion matching. Start with [SL-001](implementation-backlog.md#sl-001)
to preserve the current mixer’s behavior before extending it.
