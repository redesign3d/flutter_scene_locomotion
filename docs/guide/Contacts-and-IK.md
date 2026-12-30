# Contacts and IK

[Locomotion](README.md) / Guides

A clip marker tells you when the source animation intended a step. A contact solve tells you where the foot landed in this world. Route a stone footstep, a wet footprint or a moving platform anchor from the solved result.

## Give the solver stance timing

The first knight's `Walking_A` conversion produces joint tracks only. With no contact windows, `player.contacts` has no stance weights. A moving foot would never request a plant. Before graph compilation, add loaded windows to the source take, or pass measured left and right weights directly to the solver each step.

Here is a starting point for a walk that begins on the left foot. This example uses the unprefixed Locomotion import. Replace the fractions with the times you observe in your clip. Each window is expressed in seconds.

```dart
final d = take.duration;
final walkWithPlants = MotionClip(
  id: take.id,
  skeletonFingerprint: take.skeletonFingerprint,
  duration: d,
  tracks: take.tracks,
  curves: take.curves,
  markers: take.markers,
  rootTrack: take.rootTrack,
  metadata: take.metadata,
  contactWindows: [
    ContactWindow(
      id: 'left', side: 'left', startTime: 0,
      endTime: .58 * d, loaded: true,
    ),
    ContactWindow(
      id: 'right', side: 'right', startTime: .5 * d,
      endTime: 1.08 * d, loaded: true,
    ),
  ],
);
```

Compile the graph with `clips: [walkWithPlants]` in place of `[take]`. The second plant wraps into the next cycle. When standing still with both feet on the floor, the [workshop](../../example/lib/scenarios/gameplay.dart) supplies `{'left': 1.0, 'right': 1.0}`. Keep the motor's grounded check, including when you supply weights directly.

## Finalize the pose

A `FootPlacement` solver needs a mapped skeleton, the support geometry and stance weights for the current take. The [gameplay example](../../example/lib/scenarios/gameplay.dart) constructs the solver and maintains its anchors. Replace the single `resolve` call in the motor example with this version, using `feet` from your setup.

```dart
player.resolve(
  ticket,
  actual: frame.actual,
  correct: (pose) {
    final contacts = feet.solve(
      pose,
      frame.actor,
      dt,
      player.contacts,
      grounded: frame.collision.grounded,
    );
    player.publishContacts(contacts);
  },
);
```

`publishContacts` belongs inside the correction callback while the proposal is active. The solver can adjust the pose before dispatch. A plant event is a transition. A sustained tyre load or a continuous skid needs a separate stream of state.

## Listen once per actor

```dart
final stopListening = player.listen((event) {
  if (event.kind != 'contact') return;
  final point = event.payload['point'];
  if (point is! List) return;
  final position = V3.read(List<num>.from(point));
  final material = event.payload['material'] ?? 'default';
  debugPrint('$material at ${position.xyz}');
});
```

Call `stopListening()` before despawning or replacing the actor. Re-registering every frame duplicates effects. Keep raw source markers for tooling when a solved contact is responsible for sound.

## Hand a footprint to Lightveil

The optional [Lightveil actor guide](https://github.com/redesign3d/flutter_scene_lightveil/wiki/Actor-contacts) uses a separate weather actor with sources. Put the bridge in your app. Pass the solved world point in metres, maintain an ID per foot and suppress load when it leaves support. Using one world-space actor per foot avoids converting two different local forward conventions. For a root-based bridge, Locomotion faces −Z and the Lightveil footprint convention faces +Z at zero yaw. Convert the actual world forward direction, including the model's basis.

If the print slides on a platform, inspect the support identity and transform at plant and release. A teleport or a new support invalidates the old anchor. Reset foot history before accepting the next contact.

## Choose a correction

Use `TwoBoneIK.geometry` when the host already owns the relevant transforms. Use `ProceduralPose` and `PoseConstraint` to order several corrections. Declare the joints each pass reads and writes. A shoulder correction feeding a hand reach must run before the hand solve. Keep corrections local to the actor and discard borrowed pose data after the callback.

---

← [Input and touch](Input-and-touch.md) · [Actions and recovery](Actions-and-recovery.md) →
