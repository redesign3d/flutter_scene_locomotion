# Actions and recovery

[Locomotion](README.md) / Guides

A walking actor can wave without restarting the walk cycle. A reach toward a switch is harder because the target may move or become blocked. Use a montage for the gesture and add a world-space motion warp when an action needs to reach a physical target.

## Layer a gesture

`walk` and `wave` here are clips for the same skeleton. Choose a real upper-body joint name from the target rig for `spineName`. The mask includes its descendants.

```dart
final actionGraph = AnimationGraph(
  id: 'wave-while-walking',
  masks: {
    'upper': {'subtree': spineName},
  },
  nodes: [
    Clip('base', walk.id),
    AnimationSlot('hands', 'base', mask: 'upper'),
  ],
  actions: [
    Montage(
      'wave',
      'hands',
      entry: 'begin',
      tracks: {'main': wave.id},
      sections: {
        'begin': {'track': 'main'},
      },
    ),
  ],
  output: 'hands',
);
final actor = actionGraph
    .compile(skeleton: rig, clips: [walk, wave])
    .createInstance(binding: binding);
final action = actor.playMontage('wave');
```

Create this actor instead of a previous owner of the binding. Keep `action` if the host needs to track that request. Trigger it on the input edge. Reissuing the action every tick can queue or interrupt the current one. If the legs freeze, inspect the mask root and any root-motion claims on the slot.

## Reach a switch

1. Set a target with a stable identity and record the actor's current placement.
2. Use the active montage section's local time for the `MotionWarp` window. Split a step at the window boundary when needed.
3. Sweep the proposed displacement through collision. Resolve the warp with the accepted placement and finalized pose.
4. Read the terminal result once. A blocked reach should leave the switch unchanged even if the animation reaches its last frame.

To diagnose a miss, draw the intended socket and the solved hand together. A constant offset suggests a basis or calibration issue. An offset that appears only on a moving target suggests stale sampling.

## Recover after impact

For a localized hit, apply a partial drive to the affected chain. For a full takeover, seed `PhysicalAnimation` with two finalized poses and placements, supply body properties and a `PhysicsAdapter`, and let the simulation own the pelvis. Suppress authored step events while the simulation owns the pose. Choose an appropriate face-up or face-down get-up clip and require clearance to recover.

`PlanePhysics` is a horizontal-plane reference. For obstacles and irregular terrain, the host supplies the collision backend. Release physics resources on teardown and reset warp state for the next action. See the [interaction example](../../example/lib/scenarios/gameplay.dart) and [world integration notes](../../doc/world.md).

---

← [Contacts and IK](Contacts-and-IK.md) · [Motion matching](Motion-matching.md) →
