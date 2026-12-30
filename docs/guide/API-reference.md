# API reference

[Locomotion](README.md) / Reference

Use the public libraries below. Links into the source identify definitions and defaults. Example helpers such as `actorRig` and the workshop session belong to the example app.

| Dart entry point | Role |
| --- | --- |
| [flutter_scene_locomotion.dart](../../lib/flutter_scene_locomotion.dart) | Runtime motion, graph, world integration and Flutter Scene bindings |
| [flutter_controls.dart](../../lib/flutter_controls.dart) | Optional mobile controls and platform support predicate |
| [pose_database.dart](../../lib/pose_database.dart) | Renderer-independent pose database authoring |

## Runtime map

| Need | Types and source | First call |
| --- | --- | --- |
| Four embedded clips | [LocomotionMixer](../../lib/flutter_scene_locomotion.dart) | `advance` per step, `apply` before rendering |
| One embedded take | [EmbeddedAnimationAdapter](../../lib/src/flutter_scene/embedded_animation_adapter.dart) | `convertAnimation` |
| A bundled character | [MotionLibrary](../../lib/src/animation/motion_library.dart) | `openImported`, `acquire`, `release` on the lease |
| Exclusive model access | [FlutterSceneBinding](../../lib/src/flutter_scene/flutter_scene_binding.dart) | `bind`, then `createInstance(binding: ...)` on a compiled graph |
| Transition rules | [AnimationGraph and AnimationInstance](../../lib/src/core/lifecycle.dart), [pose nodes](../../lib/src/graph/nodes.dart) | `compile`, `createInstance`, `set`, `update` |
| Actions | [Montage](../../lib/src/montage/player.dart) | `playMontage` on the actor |
| Cross-rig playback | [HumanoidSkeleton](../../lib/src/skeleton/humanoid.dart), [SkeletonRetargeter](../../lib/src/retargeting/remap.dart) | `resolve`, then `bake` or `apply` |
| Character motor | [CharacterController](../../lib/src/controllers/character.dart), [RootAuthority](../../lib/src/root_motion/authority.dart) | `step`, then use accepted travel |
| Foot correction | [FootPlacement](../../lib/src/ik/foot_placement.dart) | `solve`, then `publishContacts` inside correction |
| Targeted motion | [MotionWarp](../../lib/src/motion_warping/target.dart) and [PhysicalAnimation](../../lib/src/physics/physical_animation.dart) | Set targets and resolve against the collision result |
| Motion selection | [PoseDatabase](../../lib/src/motion_matching/database.dart) and [trajectory inputs](../../lib/src/motion_matching/trajectory.dart) | `decode` or `bake`, then `attachDatabase` on the actor |
| Playback inspection | [AnimationDebugger](../../lib/src/graph/debug.dart), [CharacterQuality](../../lib/src/controllers/quality.dart) | Attach per actor, then `observe` on the quality policy |

## Authoring commands

Use [import](../../bin/import.dart) to convert motion, [profile](../../bin/profile.dart) to inspect joint mappings and [build_pose_database](../../bin/build_pose_database.dart) to prepare search data. The [command index](../../doc/feature-index.md) and [format reference](../../doc/formats/graph.md) describe the repository examples. Package code is [MIT](../../LICENSE). The supplied KayKit character assets have [their own credits and license](../../example/assets/models/README.md).

---

← [Diagnostics and replay](Diagnostics-and-replay.md)
