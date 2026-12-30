# Movement and collision

[Locomotion](README.md) / Guides

Input requests movement. A collision world decides how far the actor travels. The graph needs that accepted result to keep stride and contacts in step. Decide once who supplies horizontal travel, vertical movement and yaw.

## Create a simple floor

The reference world sweeps an upright box against oriented slabs. It can be used without meshes. Draw matching geometry in the renderer or connect a `CollisionWorld` implementation backed by your level.

```dart
final world = ReferenceWorld([
  Solid('floor', const V3(-8, -1, -8), const V3(8, 0, 8)),
  Solid('wall', const V3(-2, 0, -4), const V3(2, 2, -3.8)),
]);
final motor = CharacterController(world);
```

Scene units are metres, up is +Y and forward is −Z. Positive heading turns toward +X. The default `CharacterInput` uses the camera frame, so pass the current camera heading when rotating the view.

## Move the first knight

For the single in-place take, replace the original `player.update(seconds)` with a fixed simulation loop owned by the host. Keep `model` alongside `player` on the actor so both are available during the step. The snippets use unprefixed Locomotion types and `Vector3` from the first character. This fragment shows **one** step. The scene's model root is the placement parent of the mapped joints in the workshop asset. For a rig with an animated root, put the model under a separate placement node.

```dart
void stepWalk(double dt, CharacterInput input) {
  final rewind = motor.checkpoint();
  final frame = motor.step(dt, input);
  final ticket = player.propose(dt, distance: frame.actual.horizontal);
  if (ticket == null) {
    rewind();
    return;
  }
  player.placeActor(frame.actor);
  player.resolve(ticket, actual: frame.actual);
  final p = frame.actor.position;
  final q = frame.actor.rotation;
  model.position = Vector3(p.x, p.y, p.z);
  model.rotation = model.rotation..setValues(q.x, q.y, q.z, q.w);
}
```

Pass `const CharacterInput(move: V3(0, 0, -1))` to travel toward the wall with the default camera heading. Call `player.apply()` once before drawing after all simulation steps. The first graph always plays a walk, even at the wall. Add the previous page's `moving` input to switch to idle and use distance sync for stride. The [gameplay example](../../example/lib/scenarios/gameplay.dart) also rewinds gait, inputs and warp state when a step cannot complete.

## Choose root ownership

| Owner | Where accepted movement comes from |
| --- | --- |
| `MotionOwner.host` | Input and gravity or the application's movement result. This is the default for in-place clips. |
| `MotionOwner.controller` | The built-in motor consumes that channel of proposed clip motion. |
| `MotionOwner.extracted` | The application sweeps the extracted motion externally and reports the accepted result. |

For a root-driven action, reverse the request order. First call `player.propose(dt)`. Pass `ticket.motion` to `motor.step` using `RootAuthority` for the chosen axes. Then call `placeActor` and resolve once. Movement is local to the heading at the beginning of the step. Never apply the same translation again after collision.

A null ticket means paused playback or a pending load. Resolve each accepted ticket once. If a valid step is cancelled before resolution, call `player.reject(ticket)` and restore any host changes. A blocked move can still resolve successfully with zero horizontal travel. Release outstanding work before teleporting or seeking. See [movement and world interaction](../../doc/world.md).

---

← [Animation graphs](Animation-graphs.md) · [Input and touch](Input-and-touch.md) →
