# Diagnostics and replay

[Locomotion](README.md) / Reference

The fastest way to localize an animation fault is to find the first simulation step at which intent, collision and the displayed pose disagree.

## Record one actor

```dart
final recorder = AnimationDebugger(player, capacity: 240, seed: 7);
```

Attach once. During the simulation, add small host observations such as `recorder.host('surface', 'stone')`. After reproducing the issue, call `recorder.exportJson()` and then `recorder.dispose()`. Index zero is the oldest retained frame. At 120 fixed steps per second, 240 recorded steps span two seconds. A recorder keeps only a bounded window. A reset, seek or restore starts a fresh recording epoch.

Compare a source pose with the corrected result. If the source already diverges, inspect input history, clip versions, phase and graph state. If only the corrected pose diverges, inspect targets, support geometry and which step supplied the collision result. Only opt into `includeCorrections: true` when joint corrections are needed for replay. Keep asset paths and private user data out of host labels.

## Pause, save and resume

`player.pause()` holds playback. `player.seek(seconds)` changes the animation clock. Apply the result when you want to display it. `player.checkpoint()` produces graph state for a compatible `player.restore(data)`. Keep motor, support, input and physics state in the same save slot. A graph checkpoint cannot roll back a separately simulated world.

For a transient cancellation, `motor.checkpoint()` returns a rewind function. This is an in-memory operation, distinct from a serialized graph checkpoint.

## Budget distant actors

Assign a separate `CharacterQuality(rig)` to each player. Feed `observe` a delta and exactly one of distance in metres or projected size in pixels. Supply visibility and camera cuts. Full, reduced and offscreen tiers can sample at different rates. Preserve joints used for gameplay attachments. Compare a character entering and leaving the boundary before adjusting hysteresis or dwell time. A quality tier can also disable diagnostic recording.

| Symptom | First place to inspect |
| --- | --- |
| Rest pose forever | Is the player stepping? Does `commit()` return true? Is another player writing the same skeleton? |
| Feet slide while blocked | Compare input speed with accepted distance and the authored stride |
| Motion request never resolves | Inspect publication timing and pending leases |
| `motion.manifest_mismatch` | Deploy a matching manifest and its referenced clip payloads |
| `lifecycle/binding_skeleton_mismatch` | Compare rig fingerprints, joint counts and binding paths |
| `lifecycle/invalid_step_delta` | Use positive seconds for `step`. Send zero-duration view ticks through `update`. |
| Double footsteps | Check raw markers, solved contacts and the number of registered listeners |
| Pose jumps after respawn | Clear anchors, old motion history and any unfinished proposal |

See [performance guidance](../../docs/performance.md), the [workshop session](../../example/lib/scenarios/session.dart) and the [lifecycle error table](../../doc/api.md).

---

← [Motion matching](Motion-matching.md) · [API reference](API-reference.md) →
