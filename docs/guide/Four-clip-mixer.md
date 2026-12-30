# Four-clip mixer

[Locomotion](README.md) / Guides

Use `LocomotionMixer` when a skinned model already contains an idle, a walking cycle, a running cycle and a **single complete jump**. The first character's KayKit model uses separate jump sections. Keep that asset on the graph path or author a single jump take before following this guide.

## Calibrate the asset

1. Trim walk and run so each starts on a left heel strike and ends at the next left heel strike. Measure the distance travelled over that full cycle before removing forward motion.
2. Divide each foot's contact duration by the full cycle duration. Use the resulting fraction between zero and one as `stanceFraction`.
3. For the jump, record the source time of takeoff and touchdown. Leave visible anticipation before takeoff and recovery after touchdown.
4. Choose four distinct embedded take names. The sample values below describe a hypothetical rig whose jump was authored at 120 frames per second.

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

A full cycle lasting 1.18 seconds over 1.77 m corresponds to 1.5 m/s. If you enter one step's distance for that full cycle the feet cycle roughly twice as fast as intended. Tune the measured stride before adjusting blend speeds.

## Drive it after collision

```dart
void simulate(double dt, double travelledMetres) {
  mixer.advance(dt, speed: travelledMetres / dt);
}

void present() {
  mixer.apply();
  final leftInStance = mixer.planted(left: true);
  // Combine stance with a grounded check before emitting effects.
}
```

Pass positive `dt` and a nonnegative horizontal distance. Use the actual displacement after sliding against walls. The host moves and rotates the model. The mixer advances an independent animation player. Starting another player on those joints can overwrite its output.

During anticipation drive `anticipation` from zero to one. In the air provide `flight` from zero through 0.5 at the apex to one at contact. Pass `flight: null` after touchdown. A `planted` result alone cannot establish that the ground is within reach. On respawn call `reset()` and `apply()`.

For strafing, upper-body actions or multiple jump sections, move the takes into an [animation graph](Animation-graphs.md). The [migration guide](../../doc/migration.md) covers transferring pose ownership and saved state.

---

← [Core concepts](Core-concepts.md) · [Importing motion](Importing-motion.md) →
