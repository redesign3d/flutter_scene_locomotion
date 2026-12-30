# Libraries and loading

[Locomotion](README.md) / Guides

A `MotionLibrary` looks up a clip by an ID or alias. A lease holds a decoded clip while a consumer needs it. A model binding gives a particular character exclusive ownership of its animated joints.

## Inspect one pose

Run this in an initialized scene. Use an actual ID from the import report in place of `walk`. The function samples a fixed moment and leaves the binding attached for the caller.

```dart
Future<FlutterSceneBinding> showPose(
  fs.Scene scene,
  MotionLibrary library,
  FlutterAssetMotionByteSource source,
) async {
  final model = await fs.Node.fromGlbBytes(
    await source.load(library.characterAssetPath),
  );
  final lease = await library.acquire('walk');
  try {
    final pose = PoseBuffer(library.skeleton);
    ClipSampler(lease.clip, skeleton: library.skeleton).sampleAt(pose, .25);
    final binding = FlutterSceneBinding.bind(
      modelRoot: model,
      skeleton: library.skeleton,
      scene: scene,
    );
    try {
      scene.add(model);
      binding.commitPose(pose);
      return binding;
    } catch (_) {
      binding.detach();
      rethrow;
    }
  } finally {
    lease.release();
  }
}
```

Open the library once at setup. Here `fs` is the Flutter Scene import from the first character.

```dart
final source = FlutterAssetMotionByteSource();
final library = await MotionLibrary.openImported(
  source: source,
  manifestPath: 'assets/motion/library.json',
);
final binding = await showPose(scene, library, source);
```

The sampled pose is copied into the nodes, so this one-time reader can release its lease immediately. A continuously playing actor should retain its leases for as long as it uses them. Detach this preview binding before giving the model to another player. Dispose the library after its final consumer releases it.

## Load during simulation

Default publication works with ordinary `await`. For deterministic tick boundaries, opt into `const MotionLibraryOptions(deferPublication: true)` on open.

1. Request the next clip without blocking the simulation.
2. Call `library.publishPending()` at the beginning of each simulation tick, including preload ticks.
3. Keep the last usable lease while the request is pending. Queue the switch for the next input snapshot when the future resolves.
4. Release the old lease after switching. On shutdown cancel pending work as appropriate and dispose the library.

Awaiting the request inside the only loop that can publish it creates a deadlock. If a clip appears stuck, inspect `library.clipIds` and the publication policy before changing the graph. See [loading and ownership](../../doc/api.md#opening-an-imported-character) and [the motion format](../../doc/formats/motion.md).

---

← [Importing motion](Importing-motion.md) · [Rig mapping and retargeting](Rig-mapping-and-retargeting.md) →
