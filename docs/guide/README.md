# Welcome to Locomotion

Start with a knight walking in place. Next, connect stride to distance, decide who moves the character through the world and let a planted foot trigger a sound. Each step uses the same public APIs that an application imports.

## Which route fits your project?

| Starting point | First stop | Then try |
| --- | --- | --- |
| A blank app and no animation files | [Installation](Installation.md) | [Your first character](Your-first-character.md) with the bundled knight |
| An existing GLB with idle, walk, run and one complete jump | [Four-clip mixer](Four-clip-mixer.md) | [Movement and collision](Movement-and-collision.md) |
| Separate Mixamo FBX files, Blender exports or BVH takes | [Importing motion](Importing-motion.md) | [Rig mapping and retargeting](Rig-mapping-and-retargeting.md) |
| A library of directional clips | [Animation graphs](Animation-graphs.md) | [Motion matching](Motion-matching.md) |
| A character that must interact with a real level | [Contacts and IK](Contacts-and-IK.md) | [Actions and recovery](Actions-and-recovery.md) |

These pages cover `flutter_scene_locomotion` on `main`. Use [Flutter Scene’s core concepts](https://fscene.dev/getting-started/core-concepts/) for nodes and rendering, and its [animation guide](https://fscene.dev/guides/animation/) for the underlying player. You can use Locomotion with your own level, weather system or collision backend.

## Getting started

- [Installation](Installation.md)
- [Your first character](Your-first-character.md)
- [Core concepts](Core-concepts.md)

## Guides

- [Four-clip mixer](Four-clip-mixer.md)
- [Importing motion](Importing-motion.md)
- [Libraries and loading](Libraries-and-loading.md)
- [Rig mapping and retargeting](Rig-mapping-and-retargeting.md)
- [Animation graphs](Animation-graphs.md)
- [Movement and collision](Movement-and-collision.md)
- [Input and touch](Input-and-touch.md)
- [Contacts and IK](Contacts-and-IK.md)
- [Actions and recovery](Actions-and-recovery.md)
- [Motion matching](Motion-matching.md)

## Reference

- [Diagnostics and replay](Diagnostics-and-replay.md)
- [API reference](API-reference.md)

## Examples worth keeping open

The [Motion Workshop](../../example/lib/main.dart) is a complete application. The smaller [Dart recipes](../../example/lib/recipes.dart) show one feature at a time, including a gate and a procedural tail. A rig does not have to be human to use graph playback.

---

[Installation](Installation.md) →
