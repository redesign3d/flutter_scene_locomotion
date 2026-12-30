# Rig mapping and retargeting

[Locomotion](README.md) / Guides

The importer reads the file. A rig profile identifies the joints that act as hips, feet, hands and spine for this character. Choose the mapping from the exported skeleton rather than the tool used to animate it.

## Inspect the target first

From the package checkout after resolving dependencies, run the profile tool on the normalized skeleton. Supply a real path to the imported file.

```sh
dart run bin/profile.dart /path/to/skeleton.json rigify
```

Compare the reported landmarks with the mesh at rest. A knee aimed backward, an upside-down hand or a missing hip is easier to diagnose here than after foot locking. Supply a JSON role-to-joint-path map as a third argument to override ambiguous names.

| Family | What to look for |
| --- | --- |
| `mixamo` | Named limbs and namespace prefixes |
| `rigify` | Deform bones, split limbs and independent roots after filtering controls |
| `ue4` and `ue5` | Different spine, neck, twist and helper layouts |
| `vrm` | Original glTF node indices and humanoid metadata mapped with `vrmBones` |
| `custom` | Explicit roles, including hips |
| `generic` | Ordered chains for non-humanoid motion |

## Move one take between rigs

Here `sourceRig` and `targetRig` are normalized skeleton definitions and `walk` belongs to the source skeleton.

```dart
final source = HumanoidSkeleton.resolve(sourceRig, RigFamily.mixamo);
final target = HumanoidSkeleton.resolve(targetRig, RigFamily.rigify);
final mapping = SkeletonRetargeter(source, target);
final transferred = mapping.bake(walk, hz: 60);
```

Compile the resulting clip against the target rig and bind a target model. Use direct evaluation for a live conversion, or bake once when the mapping is fixed. A host-owned cache needs to distinguish both rigs and all options.

For an A-pose versus T-pose difference, adjust local calibration rotations. For a global facing mismatch, inspect the basis and the actor's parent transform. Keep the driving placement at positive uniform scale. Check heel height at rest, mid-stance and full extension before using procedural correction.

The [workshop conversion](../../example/lib/scenarios/showcase.dart) demonstrates bringing local takes into a common graph. The [world guide](../../doc/world.md) describes profile capabilities and placement limits.

---

← [Libraries and loading](Libraries-and-loading.md) · [Animation graphs](Animation-graphs.md) →
