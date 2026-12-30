# Importing motion

[Locomotion](README.md) / Guides

A character export supplies the mesh and skeleton. An animation export supplies movement. Keep one stable character asset while adding takes so you can identify a bad clip without changing the bind pose.

## Choose a path

| Source | Recommended first step |
| --- | --- |
| A GLB with all takes embedded | Convert at setup with `EmbeddedAnimationAdapter` or import the character alone |
| Mixamo character and separate FBX actions | Export the character with skin, the compatible actions without skin and run the Blender bridge |
| Blender Rigify | Export a deform skeleton and baked actions. Inspect the exported hierarchy before mapping roles |
| BVH | Supply as an animation source with a separate supported character skeleton |

The importer runs on a development machine. Ship its processed assets to web or mobile. Keep private source motion and any generated assets subject to distribution limits outside public repositories.

## Import a Mixamo set

From the application root with the package resolved, put the skinned file in `source/y_bot.fbx` and takes in `source/actions/`. The command needs Blender for FBX conversion. Set `BLENDER_BIN` or pass `--blender` when the executable is outside the search path.

```sh
dart run flutter_scene_locomotion:import \
  --skeleton source/y_bot.fbx \
  --animations source/actions/ \
  --profile mixamo \
  --output assets/motion/ \
  --dry-run
```

Review the selected takes and clip IDs. Remove `--dry-run` and the preceding continuation character to publish the bundle. Add `--strict` when an unresolved warning should fail the import. Omitting `--animations` selects the skeleton source for embedded takes. When using `--config`, paths in the configuration resolve relative to the config file, and explicit CLI paths resolve from your working directory.

## Understand the outputs

| File | Consumer |
| --- | --- |
| `library.json` | Entry point for the generation and clip catalog |
| `character.glb` and `skeleton.json` | Visual model and normalized joint definitions |
| `clips/*.motion` | Encoded clip payloads |
| `import-report.json` | Take selection, warnings and diagnostics for the author |

Follow the paths referenced by the manifest, including any nested generation folders. Bundle the complete referenced set. Flutter's directory asset entries need separate declarations for nested directories. A simple flat export might use the following entries.

```yaml
flutter:
  assets:
    - assets/motion/
    - assets/motion/clips/
```

If your manifest points deeper, declare those directories too. Reopen through `MotionLibrary.openImported` so the character and skeleton come from the same publication. An old clip copied beside a newer manifest can fail the consistency checks.

## Preview private motion in the workshop

For a compatible Mixamo set, use the [configuration format](../../doc/import.md#configuration-schema-schemaversion-1) and choose unique clip IDs. From the package checkout put the config in `build/private-motion/config.json`, choose `bundle` as its relative output and run the following on macOS.

```sh
dart run flutter_scene_locomotion:import --config build/private-motion/config.json
bash tool/verify_consumer.sh --demo-local build/private-motion/bundle
```

Select **Local Mixamo** and open **Clip library**. Imported takes appear as `local.<id>`. The launcher copies the bundle into a temporary app and declares the nested asset directories there. See the [workshop instructions](../../doc/feature-index.md#use-your-own-mixamo-takes) for the local asset workflow.

## Resolve import problems in order

Check source units and rest pose, then the selected action, then the runtime role map. FBX normalization recognizes `mixamo`, `generic` and `raw`. The Rigify mapping is selected later. Standard BVH rotations are in degrees. Read the [format and importer manual](../../doc/import.md) for action selection, caching, strict mode and report paths.

---

← [Four-clip mixer](Four-clip-mixer.md) · [Libraries and loading](Libraries-and-loading.md) →
