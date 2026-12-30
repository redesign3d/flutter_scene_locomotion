# Authoring import (`dart run flutter_scene_locomotion:import`)

`bin/import.dart` rebuilds one character skeleton plus any number of
animation-only source files into a runtime-loadable motion library. It is an
authoring/desktop command: the pipeline lives under `lib/src/import/`, is not
exported from `lib/flutter_scene_locomotion.dart`, and is not shipped to Flutter web or
mobile.

## Quick start

```sh
dart run flutter_scene_locomotion:import \
  --skeleton assets/characters/y_bot.fbx \
  --animations assets/animations/ \
  --output assets/motion/ \
  --profile mixamo
```

Or with a versioned JSON configuration file:

```sh
dart run flutter_scene_locomotion:import --config import.json
```

Every run that publishes writes:

| Output | Content |
|---|---|
| `character.glb` | Skinned mesh-bearing character GLB exported from the skeleton source (`SourceAsset.characterGlbBytes`). |
| `skeleton.json` | Canonical normalized `SkeletonDefinition.toJson()` document. |
| `library.json` | Canonical `MotionManifest` JSON (`schemaVersion: 1`) whose entries point at `clips/<id>.motion`. |
| `clips/<id>.motion` | Clip payload from `MotionCompressor.compress` (codec 2), decodable by `MotionClipCodec` and `MotionLibrary`. |
| `import-report.json` | Actionable import report (schema below), or the path set by `--report`/`report`. |

Source files are only read. They are never modified, moved or deleted.

## CLI flags and precedence

Precedence is **explicit CLI flags > configuration file > documented defaults**.

| Flag | Meaning | Default |
|---|---|---|
| `--config <path>` | Versioned JSON configuration file (`schemaVersion: 1`). | none |
| `--skeleton <path>` | Character skeleton source (`.fbx`, `.glb`, `.gltf`). | required (CLI or config) |
| `--animations <path>` | Animation source file or directory. Repeatable; replaces configured `animations` when given. | if omitted, the skeleton source is also used as the animation source (embedded takes) |
| `--output <path>` | Output directory. | required (CLI or config) |
| `--profile <name>` | Rig profile passed to FBX import and normalization. | `mixamo` |
| `--blender <path>` | Blender executable for FBX sources. | `BLENDER_BIN`, `blender` on PATH, then common macOS app paths (resolved by `BlenderFbxImporter`) |
| `--dry-run` | Parse and plan; print every selected take with its clip ID; write no files. | `false` |
| `--strict` | Promote unresolved warnings to errors. | `false` |
| `--force` | Bypass the import cache: ignore cached artifacts and reconvert every output, then refresh the cache (recorded in the report). | `false` |
| `--report <path>` | Report file path. Must resolve inside the output directory and must not collide with generated paths (`character.glb`, `skeleton.json`, `library.json`, `clips/**`, reserved staging/object dirs) or traverse symlinks. | `<output>/import-report.json` |
| `-h`, `--help` | Print usage. | |

Relative CLI paths resolve from the process working directory. Relative paths
inside a configuration file resolve from the **configuration file directory**
(`skeleton`, `animations`, `output`, `report`, `blender` with a path separator,
and `clips[].source` path patterns).

Exit codes:

| Code | Meaning |
|---|---|
| `0` | Success (or dry-run plan with no errors). |
| `1` | Import failure: source/take conversion error, strict-mode promoted warning, missing tool for a required source, or destination/publish rejection. Previous outputs are left intact. |
| `2` | Usage or configuration error (unknown flag, invalid/missing configuration, unsupported `schemaVersion`). No files are written. |

## Configuration schema (`schemaVersion: 1`)

Unknown top-level or per-clip fields are rejected with
`import.config_unknown_field`; unsupported versions fail with
`import.config_unsupported_version`.

```json
{
  "schemaVersion": 1,
  "skeleton": "assets/characters/y_bot.fbx",
  "animations": ["assets/animations/"],
  "output": "assets/motion/",
  "profile": "mixamo",
  "blender": "/Applications/Blender.app/Contents/MacOS/Blender",
  "strict": false,
  "force": false,
  "dryRun": false,
  "report": "assets/motion/import-report.json",
  "includes": ["**/*.fbx", "**/*.glb"],
  "excludes": ["**/raw/**"],
  "takes": ["Walk*", "Run*"],
  "excludeTakes": ["*_old"],
  "sourceRigOverrides": {"mixamorig:Hips": "Hips"},
  "basis": {
    "rightAxis": "+X",
    "upAxis": "+Y",
    "forwardAxis": "-Z",
    "rightHanded": true,
    "unitScaleMetres": 1,
    "facingOffsetRadians": 0
  },
  "clips": [
    {
      "source": "assets/animations/walk.fbx",
      "take": "Walk",
      "clipId": "walk_loop",
      "loop": true,
      "trim": {"startSeconds": 0.1, "endSeconds": 0.9},
      "sourceRigOverride": {"arm_a": "LeftArm"},
      "semanticTags": ["locomotion", "walk"],
      "rootPolicy": {
        "policy": "inPlace",
        "extractPlanar": true,
        "extractVertical": false,
        "extractYaw": false,
        "keepLateralWeightShift": true
      },
      "contactPolicy": {
        "enabled": true,
        "settings": {"suppliedStrideMetres": 1.77},
        "overrides": {
          "contactWindows": [
            {
              "id": "contact.left.0",
              "side": "left",
              "startTime": 0.0,
              "endTime": 0.3,
              "loaded": true
            }
          ],
          "markers": [
            {"id": "footstep.left", "time": 0.0, "side": "left"}
          ],
          "strideMetres": 1.77
        }
      }
    }
  ]
}
```

### Top-level fields

| Field | Type | Default | Semantics |
|---|---|---|---|
| `schemaVersion` | integer | required | Must be `1`. |
| `skeleton` | string | required unless `--skeleton` | Character mesh/skeleton source: `.fbx`, `.glb` or `.gltf`. Must provide `character.glb` bytes. |
| `animations` | string array | `[]` | Files or directories. Empty means "use the skeleton source as the animation source" (imports embedded takes). |
| `output` | string | required unless `--output` | Output directory; must not be a file, contain any input source, or lie inside an animation input directory. |
| `profile` | string | `mixamo` | Non-empty rig profile name. |
| `blender` | string | module default | Path with a separator resolves from the config directory; bare name resolves on `PATH`. |
| `strict` | boolean | `false` | Promote unresolved warnings to errors. |
| `force` | boolean | `false` | Passed to the cache layer; recorded in the report. |
| `dryRun` | boolean | `false` | Plan and print selected takes without writing files. |
| `report` | string | `<output>/import-report.json` | Must resolve inside `output`. |
| `includes` | string array | `[]` | Glob patterns; a file must match at least one when non-empty. |
| `excludes` | string array | `[]` | Glob patterns; matching files are skipped. |
| `takes` | string array | `[]` | Take name/id glob include filter. |
| `excludeTakes` | string array | `[]` | Take name/id glob exclude filter. |
| `sourceRigOverrides` | object `string->string` | `{}` | Global source joint id/name to runtime joint id mapping passed to normalization (and to FBX import). |
| `basis` | object | parser default | Declared `SourceBasis` passed to glTF/BVH/FBX options. BVH has no declared axes/units, so a BVH source requires this field (otherwise `bvh.missing_basis` is reported). |
| `clips` | object array | `[]` | Per-take overrides. `clipOverrides` is accepted as an alias; using both is rejected. |

Glob semantics: `**` crosses `/`, `*` and `?` do not. A pattern without `/`
matches the basename (so `*.glb` selects nested GLB files). Include/exclude
patterns match the path relative to the input directory, the basename and (when
the pattern contains `/`) the absolute path.

### Per-clip override fields (`clips[]`)

| Field | Type | Semantics |
|---|---|---|
| `source` | string | Optional source path or glob. Matches the absolute path, basename, path relative to the config directory, or a config-relative glob. Omitted matches every source. |
| `take` | string | Optional take id/name exact string or glob. Omitted matches every take. |
| `clipId` | string | Clip ID and `clips/<id>.motion` stem. Must be path-safe (no `/`, `\`, `:`, control characters, leading/trailing `.`, `.` or `..`). Case-insensitive collisions across selected takes fail with `import.clip_id_collision`. |
| `trim` | object | Seconds (`startSeconds`, `endSeconds`) or source frames (`startFrame`, `endFrame`, optional `sourceFps`, `sourceFrameInclusiveEnd` default `true`). Mixing seconds and frames is rejected. Frame trims use `trim.sourceFps` or the take's declared `sourceFps`. |
| `loop` | boolean | `true` runs `LoopSeamRepairer.repair` (rejects unrepaired bad cycles); `false`/omitted treats the clip as non-loop. |
| `sourceRigOverride` | object `string->string` | Per-take mapping merged over global `sourceRigOverrides` (per-clip wins). `sourceRigOverrides` is accepted as an alias; both is rejected. |
| `semanticTags` | string array | Stored in clip metadata `semanticTags`, manifest entry metadata, and the report. |
| `rootPolicy` | string or object | `none` disables extraction; `preserve`, `inPlace` (default), `exportedDelta` select `RootMotionPolicy`. Object fields: `enabled`, `policy`, `rootJointId`, `hipsJointId`, `extractPlanar` (default true), `extractVertical` (default false), `extractYaw` (default false), `keepLateralWeightShift` (default true). |
| `contactPolicy` | string or object | `auto`/`detect` or `true` enables detection; `none`/`off` or `false` disables. Object fields: `enabled`, `settings`, `overrides`. |

If a take matches more than one override, the take fails with
`import.ambiguous_override`. An override that matches no selected take emits
the warning `import.override_unmatched` (an error in `--strict` mode).

`contactPolicy.settings` accepts the physical-unit fields of
`ContactDetectionSettings` (`footHeightThresholdMetres`,
`horizontalSpeedThreshold`, `verticalSpeedThreshold`, `hysteresis`,
`minContactDurationSeconds`, `mergeGapSeconds`, `leftFootJointId`,
`rightFootJointId`, `leftHeelJointId`, `leftToeJointId`, `rightHeelJointId`,
`rightToeJointId`, `suppliedStrideMetres`, `suppliedScaleMetresPerUnit`,
`minConfidence`, `strideToleranceFraction`, `sampleRateHz`,
`groundHeightMetres`, `rootJointId`, `hipsJointId`,
`inPlaceTravelThresholdMetres`, `allowNonDistancePlayback`,
`simultaneousOnsetToleranceSeconds`). Unknown fields are rejected.

`contactPolicy.overrides` accepts `contactWindows` (`id`, `side`, `startTime`,
`endTime`, `loaded`), `markers` (`id`, `time`, optional `bone`, `side`,
`confidence`, `metadata`), `strideMetres`, and `metadata`. Explicit values
replace/augment detected values through `ContactDetector` and survive rebuilds
in the clip/report metadata.

### Defaults that affect conversion

| Setting | Default |
|---|---|
| `profile` | `mixamo` |
| `strict`, `force`, `dryRun` | `false` |
| `includes`, `excludes`, `takes`, `excludeTakes` | `[]` (import all discovered takes) |
| `loop` | `false` (no loop seam repair unless configured) |
| `trim` | none |
| `sourceRigOverride` | `{}` (global `sourceRigOverrides` still applies) |
| `rootPolicy` | enabled, `policy: inPlace`, `extractPlanar: true`, `extractVertical: false`, `extractYaw: false`, `keepLateralWeightShift: true` |
| `contactPolicy` | enabled `auto` with `ContactDetectionSettings` defaults; in-place locomotion without `suppliedStrideMetres` or `allowNonDistancePlayback: true` fails with `contacts.in_place_missing_stride` |

## Discovery and selection

1. Each `animations` input is resolved. A file is accepted directly; a
   directory is listed recursively for `.fbx`, `.glb`, `.gltf` and `.bvh`
   (case-insensitive extensions) and sorted lexicographically by normalized
   absolute path. Duplicate paths are de-duplicated. `includes`/`excludes`
   apply to directory files and explicit files in `animations`.
2. If `animations` is empty (or only contains the skeleton path), the skeleton
   source itself supplies the animation takes; filters are not applied to this
   implicit source.
3. The skeleton source is imported first and normalized with
   `SkeletonNormalizer.normalizeSkeleton`; its normalized
   `SkeletonDefinition` is used for every take and written to `skeleton.json`.
   For an FBX skeleton source, the canonical target skeleton is derived from
   the exported `character.glb` bytes using `GltfImporter` (GLB node paths,
   local rest TRS and inverse bind matrices) and normalized with the selected
   profile; non-skin armature wrapper nodes are omitted while their paths are
   retained in the kept joint paths. FBX takes are then normalized from their
   own source skeleton onto that target through `SkeletonNormalizer`'s rest
   correction/namespace mapping. This makes target paths and local rest match
   `character.glb` exactly so `FlutterSceneBinding.bind` succeeds without
   manual `jointOverrides`. GLB/glTF/BVH skeleton paths are unchanged.
4. For each discovered source, all takes are considered in file order after
   `takes`/`excludeTakes` filters. A successfully parsed animation source that
   selects no takes emits `import.no_takes_in_source` (warning; error in
   strict mode). Zero selected takes overall fails with `import.no_takes`.
5. Clip ID defaults to the take's raw `id` (falling back to `name`) and is
   replaced by a matching override's `clipId`. IDs are compared
   case-insensitively; any collision fails the affected takes with
   `import.clip_id_collision`.

## Conversion stages per take

Every stage calls the production module (no stubs or private evaluators):

1. `SkeletonNormalizer.normalizeTake` using the take's skeleton (or the asset
   skeleton), the asset basis, the target normalized skeleton, the selected
   profile and merged source rig overrides. For FBX targets derived from
   `character.glb`, the target supplies namespace/raw-path aliases for the
   source FBX skeleton so takes map onto the GLB target paths and rest frames.
   `requiresRetargeting` and `invalid` classifications fail with
   `import.not_compatible`.
2. `MotionClipTrimmer.trim` when `trim` is configured.
3. `RootMotionExtractor.extract` when `rootPolicy` is enabled.
4. `LoopSeamRepairer.repair(loop: true)` when `loop: true`.
5. `ContactDetector.detect` when `contactPolicy` is enabled.
6. Semantic tags and deterministic `metadata['import']` settings are attached,
   and the clip ID is set to the resolved clip ID.
7. `MotionCompressor.compress` produces the codec-2 payload and measured
   compression report. `MotionClipCodec.inspect` provides the content ID.

Any error in a stage fails that take and the whole job; other sources/takes are
still processed for report detail, but **no files are published**.

### Strict mode

`--strict` promotes every unresolved warning (severity `warning` diagnostics
from any stage, source or top-level warning such as `import.override_unmatched`
or `import.no_takes_in_source`) to an error by appending an
`import.strict_warning` diagnostic with severity `error`. The job exits `1`
and nothing is published. Original warnings remain in the report.

### Missing optional tools

Blender is only probed when an FBX source is actually selected. A run with only
GLB/glTF/BVH sources never invokes or requires Blender, even if `--blender`
names a missing path; the report records `toolVersions.blender.status =
notRequired`. If an FBX source is required and Blender is missing or
unsupported, that source fails with `import.blender_*` diagnostics; unrelated
sources are still parsed and reported per source, and the job exits `1` without
publishing.

## Output safety, staging and publish

Before conversion:

- `output` must not be an existing file (`import.output_is_file`).
- No input source file may equal or lie inside `output`
  (`import.output_overlaps_input`, `import.output_contains_input`).
- `output` must not equal or lie inside an animation input directory
  (`import.output_inside_input`) because published `character.glb` would be
  rediscovered as an input on the next run.
- Reported clip IDs must be path-safe (`import.invalid_clip_id`).
- The report path must resolve inside `output` (`import.report_outside_output`)
  and must not overwrite an input (`import.report_overlaps_input`). This
  rejects `../` report traversal and keeps report publication inside the
  atomic swap.
- The report path must not collide with any generated output path
  (`import.report_collides_output`): `character.glb`, `skeleton.json`,
  `library.json`, `import-cache.json`, anything under `clips/` or the
  `clips` directory itself, and the reserved `.import-staging`/`.import-objects`
  directories. This is rejected before conversion or staging so a report can
  never overwrite a payload while `outputs[]` claims the payload hash.
- Every generated path below `output` (fixed files, `clips` directory, the
  report path and planned `clips/<id>.motion` files, and reserved staging
  directories) is checked for symbolic links
  (`import.output_symlink_escape`, `import.report_symlink_escape`). Any
  symlink component under the output root is rejected, and the canonical
  report path must lie under the canonical output directory, so symlinked
  parent directories cannot escape the output tree. Existing conflicting file
  or directory types are rejected with `import.output_destination_invalid` or
  `import.report_destination_invalid`. All checks run before conversion and
  staging; failures leave previous outputs untouched and write nothing.

Every run that publishes stages files in `<output>/.import-staging/`
(`ImportStaging`). Existing targets are copied to `.import-staging/backup/`
and a journal (`.import-staging/journal.json`) is written before any output
path is touched. If an existing payload's bytes are changing, its old bytes
are first copied to an immutable object under `<output>/.import-objects/` and
an existing `library.json` that references that payload path is atomically
repointed to the immutable copy; the old manifest therefore never references
new payload bytes. Payloads are then atomically renamed in deterministic order
(`character.glb`, `clips/*.motion`, `skeleton.json`), `library.json` (the
manifest) is published last among library payloads, and `import-report.json`
is published after it. Unchanged outputs reused from the cache are never
restaged or rewritten. Previously owned clip paths that are no longer in the
manifest are pruned after the manifest publish if they still match the old
entry ID, content ID and size. Their bytes are backed up through the last
prune. A stale cache record alone never authorizes deletion. Unrelated files
remain untouched. Any failure before or during publish restores the
backed-up files, removes files created by the failed publish and discards the
staging/object directories. If the process dies after a payload rename but
before the manifest publish, the old manifest points at immutable old copies
and remains loadable through `MotionLibrary.openImported` immediately. Resolve
the character with `library.characterAssetPath` and use `library.skeleton`.
This matters when the rig itself changes. The loader reads the redirected
bundle paths from the old manifest. Reading fixed filenames independently
can mix generations. See [the runtime example](api.md#opening-an-imported-character).
When the writer stops after the manifest publish, the new canonical library
is complete and loadable. The next
import (`ImportStaging.open`) or `ImportStaging.recover(output)` rolls back to
the prior library or rolls forward the published one and removes staging and
object directories. The import cache file (`<output>.import-cache.json`) is
written atomically after a successful publish and is never part of the output
directory itself. A publish failure is reported as `import.publish_failed`.

Cancellation is cooperative: `ImportRunner.run(config, cancel: token)` accepts
an `ImportCancelToken`, the CLI wires `SIGINT` to an internal token, and the
token's future is passed to the Blender bridge so it kills and cleans up the
headless process. Cancellation stops at the next safe boundary, removes the
staging directory, leaves previous outputs byte-identical and exits `1` with
`import.cancelled`.

## Report schema (`import-report.json`, version 1)

The report is canonical sorted-key compact JSON. It is written inside the
staged output so it is published atomically with the assets; on failure no
report file is written to the output directory (the CLI prints error codes and
diagnostics to stderr and returns `1`).

```json
{
  "schemaVersion": 1,
  "result": "succeeded | failed | planned",
  "dryRun": false,
  "strict": false,
  "force": false,
  "profile": "mixamo",
  "output": "/abs/output",
  "settings": {
    "schemaVersion": 1,
    "config": "/abs/import.json",
    "skeleton": "/abs/char.glb",
    "animations": ["/abs/animations"],
    "output": "/abs/output",
    "report": "/abs/output/import-report.json",
    "profile": "mixamo",
    "strict": false,
    "force": false,
    "dryRun": false,
    "clips": []
  },
  "toolVersions": {
    "dart": "Dart VM version ...",
    "platform": "macos",
    "package": "0.1.0",
    "importSchema": 1,
    "blender": {"status": "notRequired | available | unsupported | unavailable",
                "executable": null, "version": null, "supported": false,
                "supportedVersions": []}
  },
  "skeleton": {
    "source": "/abs/char.glb",
    "format": "glb",
    "fingerprint": "<SkeletonDefinition fingerprint>",
    "jointCount": 14,
    "skinPaletteCount": 1,
    "targetSource": "character.glb (FBX targets only)",
    "basis": { "...SourceBasis.toJson()..." },
    "metadata": {"...NormalizedSkeleton.metadata..."}
  },
  "sources": [
    {
      "path": "/abs/source.glb",
      "format": "glb",
      "role": "skeleton | animations | skeleton+animations",
      "result": "succeeded | failed | planned",
      "takes": ["Idle", "Walk"],
      "diagnostics": []
    }
  ],
  "takes": [
    {
      "source": "/abs/source.glb",
      "takeId": "Walk",
      "takeName": "Walk",
      "clipId": "walk_loop",
      "profile": "mixamo",
      "result": "succeeded | failed | planned",
      "classification": "compatible",
      "mappingConfidence": 1.0,
      "durationSeconds": 1.0,
      "sourceFps": 0,
      "frameCount": 0,
      "settings": {
        "source": "/abs/source.glb",
        "sourceRef": "../fixtures/motions/walk.glb",
        "take": "Walk",
        "takeId": "Walk",
        "clipId": "walk_loop",
        "profile": "mixamo",
        "trim": {"startSeconds": 0.1, "endSeconds": 0.9},
        "loop": true,
        "sourceRigOverride": {},
        "semanticTags": ["locomotion"],
        "rootPolicy": {"enabled": true, "policy": "inPlace",
                       "extractPlanar": true, "extractVertical": false,
                       "extractYaw": false, "keepLateralWeightShift": true},
        "contactPolicy": {"enabled": true}
      },
      "output": {
        "path": "clips/walk_loop.motion",
        "byteLength": 4096,
        "sha256": "<lowercase sha256 hex>",
        "contentId": "<payload content id>"
      },
      "metadata": {
        "source": {"...NormalizedTake source metadata..."},
        "normalization": {"classification": "compatible",
                          "confidence": 1.0, "...": "..."},
        "rootMotion": {"policy": "inPlace", "cycleDisplacement": [0, 0, 0],
                       "...": "..."},
        "root": {"rootJointIndex": 2, "startTranslation": [0, 0, 0],
                 "startRotation": [0, 0, 0, 1],
                 "cycleDisplacement": [0, 0, 0], "unwrappedYaw": 0},
        "contacts": {"...ContactDetector metadata['contacts']..."},
        "contactSummary": {"strideMetres": 1.77, "confidence": 0.9,
                           "flags": [], "markerCount": 8,
                           "contactWindowCount": 4},
        "loopRepair": {"repaired": true, "seamPositionError": 0.0,
                       "seamRotationDegrees": 0.0},
        "semanticTags": ["locomotion"],
        "compression": {"codec": "slmotion-codec-2", "originalBytes": 8192,
                        "outputBytes": 4096, "originalKeyCount": 120,
                        "retainedKeyCount": 60,
                        "worstWorldErrorMetres": 0.0004,
                        "peakErrorMetres": 0.0004,
                        "rmsErrorMetres": 0.0002, "worstJoint": "LeftFoot",
                        "worstTimeSeconds": 0.42,
                        "decodeSampleMicroseconds": 120}
      },
      "diagnostics": []
    }
  ],
  "outputs": [
    {"path": "character.glb", "byteLength": 31584, "sha256": "..."},
    {"path": "skeleton.json", "byteLength": 1234, "sha256": "..."},
    {"path": "library.json", "byteLength": 2345, "sha256": "..."},
    {"path": "clips/walk_loop.motion", "byteLength": 4096, "sha256": "..."}
  ],
  "diagnostics": [],
  "errorCodes": []
}
```

Notes:

- `outputs` lists every generated asset with its SHA-256; the report itself is
  omitted because it cannot contain its own hash. `import-report.json` is
  still published in the output directory.
- `sources[].takes` lists clip IDs (or take IDs when no clip ID was assigned).
- `takes[].output` is present only for succeeded takes in a published run.
- Report provenance is absolute (`sources[].path`, `takes[].source`,
  `settings.source`); `settings.sourceRef` is the stable logical source
  reference. `library.json` entry metadata and cache-facing metadata use only
  logical relative references (`sourceRef`, `source.file`, `skeletonIdentity`),
  so the same source layout in different checkout/temp roots produces
  byte-identical `library.json`, clip payloads and dependency keys.
- `skeleton.targetSource` is `character.glb` when an FBX skeleton target was
  derived from the exported character GLB.
- Diagnostics are objects `{stage, code, severity, message, resourceId?,
  nodeId?, fieldPath?, remediation?}` (`severity` is `info`, `warning` or
  `error`).
- `errorCodes` is the unique list of error diagnostic codes in first-seen
  order. On failure the CLI prints these codes and every error diagnostic to
  stderr; no output files change.

## Dart API and integration points

All authoring types live under `lib/src/import/` and use relative internal
imports. Public entry points for an additive cache/delivery layer:

- `lib/src/import/source_model.dart` — canonical `SourceFormat`,
  `SourceBasis`, `SourceJoint`, `SourceSkin`, `SourceSkeleton`, `SourceEvent`,
  `SourceTrack`, `SourceTake`, `SourceAsset`.
- `lib/src/import/import_config.dart` — `ImportConfig`, `ImportCliOverrides`,
  `resolveImportConfig(...)`, `ImportTrim`, `ImportClipOverride`,
  `ImportRootPolicyConfig`, `ImportContactPolicyConfig`.
- `lib/src/import/import_report.dart` — `ImportReport`,
  `ImportSourceReport`, `ImportTakeReport`, `ImportOutputArtifact`,
  `ImportRunResult`.
- `lib/src/import/import_pipeline.dart` — `ImportRunner.run(ImportConfig,
  {ImportCancelToken? cancel})` returns `Future<ImportRunResult>`;
  `ImportCancelToken` exposes `cancel()`, `isCancelled` and `whenCancelled`
  for cooperative cancellation wired to Blender import and CLI `SIGINT`.
- `lib/src/import/import_cache.dart` also exposes
  `importCacheFilePath(output)`, `importTakeContentSha256(...)`,
  `importReferenceSkeletonSha256(...)` and `importFileSha256Hex(...)` for
  deterministic cache key/evidence tooling.
- `bin/import.dart` — `main(List<String>)` (installs the `SIGINT` cancellation
  handler) and `runImportCli(args, {out, err, workingDirectory, cancel})`
  returning the process exit code.

`ImportPipeline` output layout is fixed (`character.glb`, `skeleton.json`,
`library.json`, `clips/<id>.motion`, report). The SL-016 cache/delivery layer
adds `lib/src/import/import_cache.dart` (`ImportDependencyKey`,
`ImportCacheArtifact`, `ImportCache`, `ImportStaging`, `ImportRecoveryAction`)
and stores cache metadata in the sibling file
`<output>.import-cache.json`; the output directory keeps exactly the fixed
layout. `--dry-run` never reads or writes the cache.

## Common CLI error codes

| Code | Stage | Cause |
|---|---|---|
| `import.config_not_found` | config | Missing `--config` file. |
| `import.config_invalid_json` | config | Malformed JSON configuration. |
| `import.config_unsupported_version` | config | `schemaVersion` other than 1. |
| `import.config_unknown_field` | config | Unknown configuration key. |
| `import.config_invalid` | config | Invalid field type/range/pattern/trim/policy. |
| `import.config_missing_skeleton`, `import.config_missing_output` | config | Required input/output missing after CLI overrides. |
| `import.skeleton_not_found`, `import.source_not_found`, `import.no_sources` | discovery | Missing input path or zero selected source files. |
| `import.unsupported_skeleton_format`, `import.unsupported_format` | discovery | Unsupported extension. |
| `import.output_is_file`, `import.output_overlaps_input`, `import.output_contains_input`, `import.output_inside_input` | safety | Unsafe output destination. |
| `import.report_outside_output`, `import.report_overlaps_input` | safety | Report path escapes output or would overwrite input. |
| `import.report_collides_output` | safety | Report path collides with a generated output path (`character.glb`, `skeleton.json`, `library.json`, `import-cache.json`, `clips/**`, staging/object dirs). |
| `import.output_symlink_escape`, `import.report_symlink_escape` | safety | A generated path or the report traverses a symlink under output or resolves outside output. |
| `import.output_destination_invalid`, `import.report_destination_invalid` | safety | Existing output/report path has a conflicting file/directory type. |
| `import.clip_id_collision` | planning | Two selected takes share a clip ID case-insensitively. |
| `import.invalid_clip_id` | planning | Clip ID is not a safe file stem. |
| `import.ambiguous_override` | planning | A take matches multiple `clips[]` overrides. |
| `import.override_unmatched` | planning (warning) | Override matches no selected take. |
| `import.no_takes_in_source` | planning (warning) | Source contributes zero selected takes. |
| `import.no_takes` | planning | Zero takes selected overall. |
| `import.strict_warning` | strict | Warning promoted to error by `--strict`. |
| `import.missing_character_glb` | skeleton | Skeleton source has no skinned character GLB bytes. |
| `import.not_compatible` | take | Normalization classification requires retargeting/invalid. |
| `import.trim_missing_fps` | take | Frame trim without `sourceFps` or take frame rate. |
| `import.blender_unavailable`, `import.blender_unsupported` | tool | FBX requested but Blender missing/unsupported. |
| `import.cancelled` | cancellation | `SIGINT` or `ImportCancelToken.cancel()` cancelled the run; previous outputs remain intact and staging is cleaned. |
| `import.cache_write_failed` | cache (warning) | Outputs published but the sibling cache file could not be written; next run rebuilds it. |
| `import.publish_failed`, `import.filesystem_error`, `import.read_failed` | IO | Read or atomic publish failure. |

Module-specific diagnostics also pass through with their native codes (for
example `gltf.*`, `bvh.*`, `contacts.*`, `compression.*`) and are recorded in
the report.

## Fixture usage in tests

`test/import/cli*` tests use the authored, CC0 `test/fixtures/assets/tiny_character.glb`
fixture (see `test/fixtures/manifest.json`), the SL-011 format fixtures under
`test/import/formats/fixtures/`, the SL-010 FBX fixtures under
`test/import/fbx/fixtures/` and the SL-016 e2e FBX fixtures under
`test/import/e2e/fixtures/fbx/` (real Blender path). `test/import/cli_fbx_test.dart`
verifies the character-GLB target skeleton for `generic` and `mixamo` FBX
imports; `test/import/cli_pipeline_test.dart` covers no-Blender CLI behavior,
destination safety, deterministic output and failure recovery. No proprietary
captures, network fetches or Lightveil assets are used.

## Caching and incremental delivery (SL-016)

The import pipeline caches every output artifact by a complete dependency key
(`ImportDependencyKey`). A cache hit requires identical dependency material and
a file on disk whose byte length and SHA-256 still match the recorded content
hash; a stale, missing or corrupt cache file is treated as empty and rebuilt.

| Dependency category | Material hashed into the key |
|---|---|
| `source` | Stable logical source identity (`<config-relative path>` or basename) as the key and the production canonical **per-take content digest** as the value. The digest covers the take identity/timing/tracks/events, semantic metadata and its reference skeleton (not volatile source indices/absolute paths), so changing one take in a multi-take source invalidates only that clip while a shared reference-skeleton change invalidates every affected take. Skeleton/character artifacts use the skeleton source content hash. |
| `referencedFiles` | SHA-256 of external buffers referenced by `.gltf` sources (`buffers[].uri`, resolved relative to the `.gltf`). |
| `rig` | Stable logical skeleton identity (`<config-relative path>` or basename) + content hash, `profile`, `sourceRigOverrides`, optional `basis`, and the normalized skeleton fingerprint. |
| `converterVersions` | Pipeline/parser/normalizer/root/loop/contact/compressor version constants, the Blender executable setting and probed Blender version (when FBX sources are present). |
| `settings` | Effective per-clip settings from config/CLI (`clipId`, `take`, `profile`, `trim`, `loop`, `sourceRigOverride`, `semanticTags`, `rootPolicy`, `contactPolicy` with its `settings`), with `source` normalized to the stable logical source reference (never an absolute checkout/temp path). |
| `sidecars` | SHA-256 of out-of-band contact override payloads (`contactPolicy.overrides`, the sidecar override mechanism); authored overrides are supplied through config and hashed here. |

Invalidation is scoped by the key itself:

- **Unchanged reimport** does zero conversion work. Cached skeleton/character
  artifacts and per-source take discovery records reuse `skeleton.json`,
  `character.glb` and every `clips/<id>.motion` without rewriting them; the
  manifest (`library.json`), report and cache metadata are rebuilt from cached
  entries. FBX inputs still probe the Blender executable version to keep the
  `converterVersions` key truthful, but no FBX import/export runs.
- **One clip changes** (a take's animation content, trim/loop/tags/root/contact
  override): only that clip's per-take digest or settings key changes. Its
  source is parsed and only that clip is reconverted; unchanged takes in the
  same multi-take source and clips from any other source remain cache hits and
  keep their files untouched. `library.json` and report metadata are rewritten
  with the new entry.
- **A rest-rig change** (skeleton source content, profile, rig overrides, basis
  or a shared reference-skeleton change inside an animation source): the
  skeleton/character keys and every clip key that embeds the rig material or
  reference-skeleton digest change, so `character.glb`, `skeleton.json` and
  every dependent clip payload are regenerated and the manifest fingerprint
  updates.
- **Converter version changes** (including a different probed Blender version
  for FBX sources) invalidate every artifact whose key includes that stage.
- **A referenced external buffer changes** invalidates only clips from the
  `.gltf` source that references it.
- **Rename / removal / replacement**: renaming a `clipId` writes the new clip
  and prunes the old owned `clips/<oldId>.motion` after the manifest publish;
  removing a source/clip removes its entry and prunes its owned file;
  replacing a source file changes only the per-take digests of takes whose
  semantic content/reference skeleton changed, regenerating only those clips.
  Files not owned by the previous manifest or cache are never deleted.
- **Path independence**: keys and manifest metadata use logical relative source
  identities (config-relative path or basename) and relative output paths, so
  equivalent workspaces at different absolute roots produce byte-identical
  `library.json`/payloads and a moved workspace (including the sibling cache)
  stays a cache hit.
- **`--force`** bypasses all lookups (`force: true`), reconverts every artifact
  and rewrites the cache, while still preserving unrelated files.

### Cache file format (`<output>.import-cache.json`, schemaVersion 2)

The cache lives in the sibling file `<output>.import-cache.json`
(`importCacheFilePath`) so the published directory keeps exactly
`character.glb`, `skeleton.json`, `library.json`, `clips/<id>.motion` and the
report; the name `import-cache.json` inside the output remains reserved for
report-collision checks. It is canonical sorted-key JSON written atomically;
its `artifacts[]` records `kind` (`clip`, `character`, `skeleton`), `id`,
`path`, `key`, `contentHash`, `byteLength`, `duration`, `metadata`
(manifest/report metadata replayed on warm hits) and `dependencies`.
`metadata.sourceIndex` is keyed by `<logical source ref>|<format>|<source
content hash>` and stores each take's name/timing plus its canonical
per-take `digest`, so unchanged sources need not be parsed and partial
invalidation works on multi-take sources. Cache schema version 1 files from
earlier builds are ignored and rebuilt. The cache is authoring-side metadata
only: runtime `MotionLibrary` consumers never read it.

All cache/staging behavior is covered by `test/import/e2e/`:

- `import_cache_test.dart` — dependency key determinism and per-category
  invalidation (source, referenced files, rig, converter versions, settings,
  sidecars), per-take content digest isolation and shared reference-skeleton
  invalidation, sibling cache path/schema 2, file length/hash validation and
  corrupt/old-schema cache self-healing.
- `import_staging_test.dart` — manifest-last ordering, immutable old-payload
  repointing, owned-only stale pruning, unrelated-file preservation, rollback
  on failure, symlink containment rejection, real hard-crash recovery
  (child process exits mid-publish; prior manifest references immutable old
  bytes before recovery), and `ImportStaging.recover` rollback/roll-forward.
- `e2e_pipeline_test.dart` — cold/warm CLI floor, single-clip change, rest-rig
  change, multi-take per-clip invalidation, referenced-buffer/sidecar
  invalidation, converter-version invalidation, rename/removal/`--force`,
  failure/interruption recovery, add-one-clip from a new source, 500-entry
  batch, standalone consumer package with spaces/non-ASCII paths, cross-root
  deterministic library/payload bytes and cache hits after moving a workspace,
  cancellation (API, Blender, and `SIGINT`), sample configs, and mid-publish
  crash loadability through `MotionLibrary` before/after recovery.
- `e2e_fbx_test.dart` — real Blender FBX path: skinned Mixamo base plus
  animation-only takes, character-GLB target skeleton, target-rig sampling
  through `MotionLibrary`, warm cache, single-FBX invalidation and Blender
  cancellation.
- `renderer_load_check.dart` — explicit GPU-enabled check (`fvm flutter test
  --no-pub --enable-impeller --enable-flutter-gpu
  test/import/e2e/renderer_load_check.dart`) that loads the published GLB and
  FBX `character.glb` outputs through `Node.fromGlbBytes` +
  `FlutterSceneBinding` (FBX without `jointOverrides`), selects clips from
  `MotionLibrary` and commits sampled poses to the scene nodes. It renders
  640×480 RGBA frames at 0%, 25% and 50% and compares actions at 25%. Set
  `SL016_FRAME_DIR` to retain PNGs. The JSON reports include foreground
  counts, a repeated-frame noise baseline and pairwise pixel changes.
- `compat_fixes_test.dart` — F1 arbitrary non-axis quaternion
  `SkeletonDefinition` JSON round-trip and F2 float32 node rest TRS binding.
- `fixtures_manifest_test.dart` — fixture provenance/hash verification.

## Sample configurations and export guide (SL-016)

Ready-to-run sample configs live in `test/import/e2e/configs/` (paths resolve
relative to the config file directory; override `--output` to write elsewhere):

| Sample config | Inputs | Command |
|---|---|---|
| `e2e_glb_bundle.json` | Skinned GLB base + animation-only GLB folder (`walk`, `run`, `idle`) | `dart run flutter_scene_locomotion:import --config test/import/e2e/configs/e2e_glb_bundle.json --output build/glb_out` |
| `multi_take_glb.json` | One multi-take GLB (`step`, `wave`) | `dart run flutter_scene_locomotion:import --config test/import/e2e/configs/multi_take_glb.json --output build/multi_out` |
| `external_gltf.json` | External `.gltf` + `.bin` buffer | `dart run flutter_scene_locomotion:import --config test/import/e2e/configs/external_gltf.json --output build/ext_out` |
| `bvh.json` | BVH motion folder with declared `basis` | `dart run flutter_scene_locomotion:import --config test/import/e2e/configs/bvh.json --output build/bvh_out` |
| `skinned_mixamo_fbx.json` | Skinned Mixamo FBX base + animation-only FBX folder | `dart run flutter_scene_locomotion:import --config test/import/e2e/configs/skinned_mixamo_fbx.json --output build/fbx_out --blender /Applications/Blender.app/Contents/MacOS/Blender` |
| `batch_500_glb.json` | One 500-take GLB batch | `dart run flutter_scene_locomotion:import --config test/import/e2e/configs/batch_500_glb.json --output build/batch_out` |

### Export instructions

**Skin versus animation-only files**

- The `skeleton` input must be a skinned character: `.fbx` with mesh + armature
  + bind pose/weights, or a `.glb`/`.gltf` with a skinned mesh. Its mesh and
  skin are exported once to `character.glb`; the schema, rig and mesh are
  never copied per clip.
- Animation-only inputs carry no mesh (FBX armature + action(s), GLB/glTF
  animation channels over the same bone hierarchy, or BVH). They supply the
  reference skeleton for their take; for Mixamo-scale rigs include the full
  canonical humanoid hierarchy (`Hips, Spine, Spine1, Spine2, Neck, Head,
  Left/RightShoulder, UpperArm, LowerArm, Hand, UpperLeg, LowerLeg, Foot`), or
  normalization rejects the take as `requiresRetargeting`.
- One FBX file may contain several actions (use `takes`/`excludeTakes` or
  `clips[].take` globs to select/name them), or each take can be its own file
  in a folder discovered recursively in sorted order. The same applies to
  multi-take GLB files.
- BVH has no character mesh and no intrinsic units/axes: declare a top-level
  `basis` object in the config (`rightAxis`, `upAxis`, `forwardAxis`,
  `rightHanded`, `unitScaleMetres`, optional `facingOffsetRadians`) or BVH
  import fails with `bvh.missing_basis`. BVH joints must match the target rig
  hierarchy/proportions (P0 rejects cross-rig retargeting; see SL-036/037).

**Original versus in-place travel**

- `rootPolicy` defaults to `{enabled: true, policy: "inPlace", extractPlanar:
  true}`. Planar Hips travel is moved into the clip's `rootTrack` and removed
  from the pose; `extractVertical`/`extractYaw` opt into vertical/yaw
  extraction, `keepLateralWeightShift` keeps hip weight shift when extracting
  locomotion. The start transform, cycle displacement and unwrapped yaw are
  recorded in report/clip metadata `rootMotion`.
- `"policy": "preserve"` keeps all Hips motion in the pose tracks (no root
  track) for code-driven or world-authored playback.
- `"policy": "exportedDelta"` stores the extracted travel as a root delta for
  capture-driven movement.
- In-place locomotion without reliable speed/scale fails contact detection
  with `contacts.in_place_missing_stride` unless the clip supplies
  `contactPolicy.settings.suppliedStrideMetres` or explicitly opts into
  `allowNonDistancePlayback: true`. Choose which side owns displacement once
  (host collision or `rootTrack`) and never add both.
- Non-loop actions (jump, one-shot gestures) must set `"loop": false` (the
  default). Seam repair runs only when `"loop": true`; an unsuitable cycle is
  rejected instead of being flattened (`loop.seam_too_large` when the seam
  exceeds the repairable 0.05 m / 5° limit, `loop.seam_unrepaired` when no
  channel can be corrected within the window, or `loop.seam_rejected` when
  correction cannot satisfy the seam/velocity budgets; `loop.seam_over_budget`
  is a warning only when `rejectUnrepaired: false`).

**Frame rate**

- Keep the exporter frame rate consistent with the capture (30 fps, fractional
  29.97/30 fps, etc.). Each take records `sourceFps` and `frameCount` in the
  manifest/report metadata; frame-based trims (`startFrame`, `endFrame`) use
  the take's declared `sourceFps`, or `trim.sourceFps` when the source does
  not declare one. `endFrame` is inclusive by default
  (`sourceFrameInclusiveEnd: true`); switch to seconds trims when in doubt.
- Importing does not resample to a fixed rate: source times are preserved in
  seconds and compression honours the per-track error budgets.

**Namespaces**

- FBX bone names with Mixamo-style namespaces (`mixamorig:Hips`,
  `mixamorig1:Hips`, ...) are handled by `--profile mixamo` (the bridge strips
  the namespace prefix and the normalizer maps Mixamo aliases such as `Arm` →
  `LeftUpperArm`, `ForeArm` → `LeftLowerArm`, `UpLeg` → `LeftUpperLeg`,
  `Leg` → `LeftLowerLeg`). The pipeline derives the target skeleton from the
  exported `character.glb` bytes and keeps the raw GLB node paths (for example
  `MixamoRig/mixamorig:Hips`), dropping the non-skin armature wrapper as a
  controlled joint. Target local rest TRS and paths therefore match the
  published `character.glb`, so `FlutterSceneBinding.bind` succeeds without
  manual joint overrides.
- Stripping a namespace must not create duplicate bone names. Collisions fail
  with `normalize.namespace_collision`/`fbx.namespace_collision`; supply
  explicit `sourceRigOverrides` (`{"mixamorig1:Hips": "HipsAlt"}` or a full
  path key) to disambiguate. The Blender bridge accepts `--profile mixamo`
  (strip Mixamo namespace + Mixamo aliases), `generic` (pass-through names,
  no required humanoid joints; useful for custom/prop FBX rigs) and `raw`
  (preserve raw names verbatim). For FBX takes on the same rig, `generic`
  normalizes through the character-GLB target with namespace-tolerant path
  aliases, so unprefixed/`mixamorig:`/`mixamorig1:` spells of the same
  hierarchy map without a full Mixamo bone set.

**Per-clip overrides**

`clips[]` entries match `source` (glob against basename, relative path from
the config directory, or absolute path) and `take` (glob against take id or
name). They can set `clipId` (safe file stem; case-insensitive collisions
fail), `trim`, `loop`, `semanticTags`, `rootPolicy`, `contactPolicy`
(`settings` plus `overrides` contact windows/markers/stride/metadata, the
sidecar override channel), and `sourceRigOverride` (maps full source path or
raw name to target joint id/path). Top-level `includes`/`excludes` filter
source files; `takes`/`excludeTakes` filter takes. A take matching more than
one override is an `import.ambiguous_override` error. Use explicit `clipId`s
for single-take files if the source file may be replaced later: a source-only
override keeps the library clip ID stable when the underlying take changes,
so only that clip is invalidated and renamed content does not create a new
library ID.

**Troubleshooting**

| Symptom | Cause / fix |
|---|---|
| `normalize.missing_required_joint` / `normalize.invalid_parent` | Animation-only file lacks a required humanoid bone or uses a different hierarchy. Export the animation with the full matching rig or use `--profile generic` for complete custom rigs; provide `sourceRigOverrides` for renamed bones. |
| `normalize.requires_retargeting` (bone length/topology) | P0 rejects cross-rig retargeting. Use the character's own rig for takes or wait for SL-036/037; do not try to mask proportion differences with overrides. |
| `import.blender_unavailable` / `import.blender_unsupported` | FBX needs Blender 4.2 LTS or 5.x via `--blender`, `BLENDER_BIN`, PATH or the macOS app paths. GLB/BVH jobs do not require Blender. |
| `contacts.in_place_missing_stride` | In-place clip without measurable travel. Supply `contactPolicy.settings.suppliedStrideMetres` or set `allowNonDistancePlayback: true`; or import with `rootPolicy: preserve`/`exportedDelta`. |
| `contacts.sliding` warning | Foot landmarks moved faster than the threshold while near the ground. Check export scale/FPS or tune `contactPolicy.settings` thresholds; `--strict` turns it into an error. |
| `loop.seam_too_large` / `loop.seam_unrepaired` / `loop.seam_rejected` | Clip is not a clean loop: seam exceeds the repairable limit, no channel can be corrected in the window, or corrected seam/velocity budgets fail. Set `"loop": false` for one-shots/jumps/turns or fix the authored seam. |
| `import.clip_id_collision` | Two takes resolve to the same `clipId` (case-insensitive). Add explicit unique `clipId` overrides. |
| `import.output_inside_input` / `import.report_outside_output` | Output must be outside the animation input tree; the report must stay inside the output directory. |
| `import.report_collides_output` | `--report`/`report` points at `character.glb`, `skeleton.json`, `library.json`, `import-cache.json`, `clips/**` or the reserved staging/object directories. Use a distinct report path such as `import-report.json` or `reports/import.json`. |
| `import.output_symlink_escape` / `import.report_symlink_escape` | A generated output path or the report path traverses a symlink below the output directory or resolves outside it. Remove the symlink and use regular directories inside the output. |
| `import.output_destination_invalid` / `import.report_destination_invalid` | An existing generated path has the wrong type (for example a directory where a file is published, or a file where `clips/` is needed). Remove or rename the conflicting entry. |
| `import.cache_write_failed` warning | Outputs published but the sibling cache file could not be written (permissions/disk). The library is valid; the next run rebuilds the cache. |
| Warm run regenerates a clip unexpectedly | Its dependency key changed: the take's semantic content/reference skeleton, referenced external buffer, rig/profile/basis, converter/Blender version, clip settings or contact override. Inspect the cache artifact `dependencies` for that clip to see which category differs. Delete `<output>.import-cache.json` or use `--force` to force a full rebuild. |
| `skeleton.json` fingerprint mismatch on `SkeletonDefinition.fromJson` | Rest quaternions within 1e-12 of unit length are now preserved verbatim so round-trips are bit-stable (F1 fixed); if this still occurs the file was edited or produced by an older converter whose rotation is outside the unit tolerance. Regenerate the library. |
| `skeleton.incompatible_rest` binding a GLB character | Direct binding now accepts float32 scene-node rest quantization up to 0.1 mm / 0.05° / 1e-4 scale (F2 fixed). Larger differences mean a genuinely different rest pose or facing basis: check declared `basis` (`facingOffsetRadians`). FBX imports derive their target skeleton from the exported `character.glb` (raw GLB node paths and local rest), so `FlutterSceneBinding.bind` works without `jointOverrides` (F3 fixed). |
| Import appears stuck or needs a clean stop | Send `SIGINT` (Ctrl-C); the CLI cancels cooperatively, kills any running Blender import, cleans staging and leaves previous outputs intact (`import.cancelled`). API callers can pass an `ImportCancelToken`. |

### Standalone and incremental workflows

- Running from another working directory or a separate consumer package works
  as long as `flutter_scene_locomotion:import` resolves through that package's
  dependency graph (`dart run flutter_scene_locomotion:import --config ... --output
  ...`). All config-relative paths resolve from the config file directory, so
  the repository checkout is not the working directory. `test/import/e2e/
  e2e_pipeline_test.dart` creates a temporary consumer package with a path
  dependency (directory names include spaces and non-ASCII) and verifies cold
  + warm imports from it. Equivalent workspaces at different roots produce
  byte-identical `library.json`/payloads, and a moved workspace remains a
  cache hit.
- Adding one clip without touching Dart source or re-exporting the mesh: add a
  new animation-only source file to the motion folder (or a new take to a
  multi-take file), update the config only if you need an explicit `clipId` or
  overrides, and rerun the same command. `character.glb`, `skeleton.json` and
  unchanged clip files are reused from the cache; only the new clip and the
  manifest/report metadata are written. `test/import/e2e/e2e_pipeline_test.dart`
  exercises this with `extras/jump.glb` (3 → 4 clips, existing outputs
  untouched).

### FBX verification environment

Production imports accept the supported versions described above. The
cross-version tests compare two specific releases. Set `BLENDER_42_BIN` to
the Blender 4.2.2 executable, `BLENDER_53_BIN` to 5.3.0 and `BLENDER_BIN` to
the primary 4.2.2 executable for CLI tests. The hosted workflow provisions
both builds on Linux and the primary build for the macOS GPU test. The
distribution checksums come from the official
[4.2.2](https://download.blender.org/release/Blender4.2/blender-4.2.2.sha256)
and [5.3.0](https://download.blender.org/release/Blender5.3/blender-5.3.0.sha256)
release lists.

## Parse a single BVH take from Dart

Import the optional BVH library directly when the caller already owns the
source text. The importer takes an explicit source identifier, signed axes,
handedness and the length of one source unit in metres. The source below
uses the runtime convention of +X right, +Y up, −Z forward and metres.

```dart
import 'package:flutter_scene_locomotion/bvh.dart';

SourceAsset readStep(String text, {bool legacyRadians = false}) =>
    BvhImporter.parse(text, options: BvhImportOptions(
      sourceId: 'step',
      basis: SourceBasis.runtime,
      radianChannels: legacyRadians,
    ));
```

For centimetre offsets with the same axes, use
`const SourceBasis(rightAxis: '+X', upAxis: '+Y', forwardAxis: '-Z',
rightHanded: true, unitScaleMetres: 0.01)`. Keep degree rotations at the
default. Set the flag only if the original Euler channels were written
in radians. Rebuild normalized clips after a unit change. A parsed BVH
supplies animation and a source skeleton. Supply a separate skinned
character to render it.

## Paired-take probe and rendering


The paired-take probe (`tool/real_pair_probe.dart`) checks the requested files and target skeleton before starting Blender. It checks the source roles after importing the first clip.

- Required source clips default to `walking.fbx`, `running.fbx`,
  `left turn.fbx`, `stand to cover.fbx`, `cover to stand.fbx`, and
  `jumping up.fbx`. A missing clip reports the missing file, the required list,
  and the FBX files available in the source directory. Override the list with
  `--clips name1,name2,...`.
- The source and target rigs must map every required humanoid role: `hips`,
  `leftUpperLeg`, `leftLowerLeg`, `leftFoot`, `rightUpperLeg`,
  `rightLowerLeg`, `rightFoot`, `leftUpperArm`, `leftLowerArm`, `leftHand`,
  `rightUpperArm`, `rightLowerArm`, and `rightHand`. Missing roles list the
  required roles and available joint names. Map custom rigs with
  `--source-roles <roles.json>` or `--target-roles <roles.json>`, where the JSON
  object maps each role name to a joint path or unique bone name. Target family
  defaults to `ue5`. Override it with `--target-family`.
- Select Blender with `--blender <path>`, a positional `blender` argument, or
  `BLENDER_BIN`. A positional target scale and `--target-scale` override the
  default `1.15`.

Each row of the target rig JSON array names a joint with `name`, a
`parent` name or null for the root, `position` in metres, a local
`rotation` quaternion in XYZW order and three positive `scale` values.
For example, a partial target override can be
`{"hips":"Root/Pelvis","leftHand":"hand_l"}`. Unspecified roles use the
profile. The calibration pass reuses these overrides. The comparison
fixture requires the scaled target legs to be at least 20% longer than the
source legs.

```sh
dart run tool/real_pair_probe.dart --target-roles roles.json \
  --clips walking.fbx,running.fbx takes target.json pair.json
python3 tool/render_real_pair.py pair.json walking.fbx review
```

The renderer checks the exact clip name, joint roles, timestamps, contact
anchors and finite joint positions before drawing. It stages rendering
in a private temporary directory and replaces only the named outputs.
Keep the input captures and source takes local.

## Isolated stale-action probe

The [probe](../test/import/fbx/stale_curve_probe.py) builds its own rig,
one valid action and one action targeting a missing bone. Use matching
Blender 4.2.2 and 5.3.0 binaries. Set `BLENDER_42_BIN` and `BLENDER_53_BIN`
to their executable paths for the two-version fixture. `BLENDER_BIN` is a
fallback for the 4.2 path. To isolate one version on a machine configured
with these variables, run from the repository root and select its executable.

```sh
"$BLENDER_53_BIN" --background --factory-startup --disable-autoexec \
  --python-exit-code 1 --python test/import/fbx/stale_curve_probe.py -- \
  "$PWD/tool/blender/fbx_bridge.py" "$PWD/stale-result.json"
```

`ValidTake` has a valid channel and matches `StaleRig`. `StaleTake` includes
`GhostBone`, so enumeration marks it invalid with `missing_target_bones`
and no matching rig. Selecting it yields `invalid_action` naming the action
and missing target. Repair the bone path or remove the stale curve in the
authoring tool before re-exporting.
