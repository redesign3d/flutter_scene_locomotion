# Public API and runtime boundaries

This document records the runtime contract established by SL-002. It separates
the portable animation core from Flutter Scene rendering and authoring/CLI code,
and defines the public lifecycle that later stories build on.

## Public entry points

Public runtime types are exported from `package:scene_locomotion/scene_locomotion.dart`.
The legacy `Gait` and `LocomotionMixer` API remains defined in that file with
unchanged signatures, defaults and behavior.

| Concern | Entry point (SL-002) | Notes |
|---|---|---|
| Diagnostics | `Diagnostic`, `DiagnosticSeverity`, `SceneLocomotionException` | `stage`, stable `code`, `severity`, `message`, optional `resourceId`, `nodeId`, `fieldPath`, `remediation`; `toJson()` is stable. |
| Pose/rig data | `SkeletonDefinition`, `SkeletonJointInput`, `SkeletonJoint`, `SkinPalette`, `SkinPaletteInput`, `PoseBuffer`, pose math helpers | Owned by SL-003/SL-004 and re-exported; pure Dart. |
| Clips and storage | `MotionClip`, `ClipSampler`, `MotionManifest`, `MotionClipCodec` | Owned by SL-005/SL-006 and re-exported from the public barrel; pure Dart and web-safe. |
| Build a library | `MotionLibrary.open({required SkeletonDefinition skeleton, required MotionByteSource source, required String manifestPath, MotionLibraryOptions options = const MotionLibraryOptions()})` | Typed entry point fixed by the Epic A contract; implemented by SL-007 in `lib/src/animation/motion_library.dart` with `MotionByteSource` (exported from `lib/src/flutter_scene/asset_source.dart`). Exercised at runtime through the public barrel (open, alias resolve, acquire/lease, release, dispose) by `test/api/public_surface_test.dart`. |
| Compile a graph | `AnimationGraph(id:, parameterSchema:, skeletonFingerprint:).compile(skeleton:, parameters:) -> CompiledGraph` | Validates graph id, schema uniqueness, rig fingerprint and parameter values. `parameterSchema` is copied to an unmodifiable list at construction, so later caller mutation cannot change compile validation. |
| Create an instance | `CompiledGraph.createInstance({PoseBinding? binding})` or `AnimationInstance(compiledGraph, binding: ...)` | One immutable `CompiledGraph` may serve many instances; each instance owns its clocks, step counter and pose buffer. |
| Bind | `instance.bind(PoseBinding)`, `instance.detach()`, `instance.binding`, `instance.state` | `PoseBinding` is the only rendering seam consumed by `AnimationInstance`. |
| Step | `instance.step(dt)` | Advances the simulation clock once. `dt` must be finite and `> 0`. |
| Commit | `instance.commit()` / `instance.apply()` | Calls `PoseBinding.commitPose(PoseBuffer)` once. Never advances clocks. |
| Seek | `instance.seek(seconds)` | Sets the clock without simulating skipped time and without changing `stepCount`. |
| Reset | `instance.reset()` | Clears elapsed time, step count and pause; resets the output pose to the rig rest reference; keeps the binding attached. |
| Snapshot | `instance.snapshot()` | Immutable `AnimationSnapshot` with graph/rig ids, lifecycle state, clock, step count and pause flag. Allowed after disposal for inspection. |
| Dispose | `instance.dispose()` | Terminal, idempotent; detaches an attached borrowed binding so its model is restored and no stale writes can happen. |
| Pause/resume | `instance.pause()`, `instance.resume()` | Paused `step` validates `dt` but does not advance. |
| Rendering binding | `FlutterSceneBinding implements PoseBinding` | Owned by SL-008; not part of SL-002 implementation. |

Minimal consumer (see `test/api/public_surface_test.dart`):

```dart
import 'package:scene_locomotion/scene_locomotion.dart';

final compiled = AnimationGraph(
  id: 'locomotion',
  parameterSchema: const ['speed'],
  skeletonFingerprint: skeleton.fingerprint,
).compile(
  skeleton: skeleton,
  parameters: AnimationParameters({'speed': 1.5}),
);
final instance = compiled.createInstance(binding: binding);
instance.step(1 / 120);
instance.commit();
instance.dispose();
```

`AnimationGraph`, `CompiledGraph` and `AnimationParameters` fix the typed
execution boundary needed before SL-017/SL-018/SL-019. Node evaluation, state
machines, condition/trigger semantics, fixed-step accumulation and
render-interpolation scheduling are intentionally not implemented in SL-002.
`AnimationInstance` currently owns lifecycle, clock and a rest-reference pose
buffer; later stories replace/extend the evaluation path without changing this
lifecycle contract.

## Allowed import graph

| Layer | May import | Must not import |
|---|---|---|
| `lib/src/core/` (diagnostics, lifecycle/graph contract) | Dart `core`/`math`/`typed_data`/`convert`/`collection`; `lib/src/skeleton/`; `lib/src/animation/pose*` (and other portable data) | `dart:io`, `dart:ui`, `package:flutter/*`, `package:flutter_scene/*`, `lib/src/flutter_scene/`, `lib/src/import/`, `tool/`, `bin/` |
| `lib/src/skeleton/`, `lib/src/animation/pose*`, `motion_clip*`, `sampler*`, `lib/src/serialization/motion_*` | Same portable Dart libraries; `lib/src/core/diagnostics.dart`; each other | Rendering, widgets, device/file IO, Blender, process runners |
| `lib/src/flutter_scene/` | Public `package:flutter_scene/scene.dart` and public Flutter framework/plugin APIs (e.g. `flutter/services` for asset bytes) | `dart:io`, desktop process runners, authoring CLI, engine `src/` imports |
| `lib/src/import/`, `bin/`, `tool/blender/` (authoring/CLI) | `dart:io`, process execution, Blender, portable core/data | May not be imported by the runtime barrel or portable core |
| `test/`, `tool/fixtures/` | Test tooling, package public sources or `package:scene_locomotion/src/...` for module tests | Must not replace production paths with alternate evaluators |

`lib/scene_locomotion.dart` is the Flutter-facing runtime barrel: it exports the
portable core/data types plus the legacy Flutter Scene mixer. Its transitive
import graph must contain no `dart:io`, `dart:ffi`, desktop process runner, or
authoring/CLI import so Flutter web builds stay valid. The plain-Dart CLI smoke
entry (`tool/smoke.dart`) imports the portable core files directly because the
public barrel also carries the Flutter Scene legacy API.

Enforcement lives in the test-only dependency check
`test/api/dependency_check_test.dart` (not production code): the scanner rejects
`package:flutter_scene/src/...`, `package:flutter/src/...`, unknown packages
(another checkout), absolute paths, `../` escapes from `lib/`, and non-portable
imports from portable files. It also walks the runtime barrel graph and rejects
`dart:io`, `dart:ffi`, process-runner references and authoring/CLI paths.

Dependencies: `pubspec.yaml` declares `flutter` (sdk) and `flutter_scene` as
direct runtime dependencies. `vector_math` is a dev dependency pinned to
`^2.4.4` for SL-008 binding tests/integration; the running library does not
import it. SL-002 does not edit `analysis_options.yaml`; the orchestrator
restored it to the baseline `include: package:flutter_lints/flutter.yaml`
(the Flutter tooling may add `analyzer: exclude` entries during local
`flutter test`/build runs).

## Lifecycle

States: `LifecycleState.created`, `bound`, `disposed`. An instance with no
attached binding reports `created`; a retained binding that detached itself
also reports `created` and is dropped on the next `commit` or `bind`.

| Operation | `created` | `bound` | `disposed` |
|---|---|---|---|
| `bind(validBinding)` | → `bound` | no-op if same; otherwise validates, claims new, detaches old → `bound` | throws `lifecycle/disposed_instance` |
| `bind(invalidBinding)` | throws; stays `created` | throws; stays `bound`, old binding untouched | throws `lifecycle/disposed_instance` |
| `detach()` | no-op | detaches binding → `created` | throws `lifecycle/disposed_instance` |
| `step(dt)` (`dt > 0` finite) | advances clock | advances clock | throws `lifecycle/disposed_instance` |
| `step(invalid dt)` | throws `lifecycle/invalid_step_delta` | throws; clock unchanged | throws `lifecycle/disposed_instance` |
| `seek(seconds >= 0)` | sets clock | sets clock | throws `lifecycle/disposed_instance` |
| `reset()` | clears clock/pause, rest pose | clears clock/pause, rest pose, keeps binding | throws `lifecycle/disposed_instance` |
| `pause()` / `resume()` | toggles pause | toggles pause | throws `lifecycle/disposed_instance` |
| `commit()` / `apply()` | returns `false` | writes pose if attached, else drops lost binding and returns `false` | throws `lifecycle/disposed_instance` |
| `snapshot()` | returns `created` snapshot | returns `bound` snapshot | returns `disposed` snapshot |
| `dispose()` | → `disposed` | detaches binding → `disposed` | no-op (safe double dispose) |

Behavioral notes:

- `step(dt)` while paused validates `dt` but does not advance `elapsedSeconds` or `stepCount`.
- `seek` does not change `stepCount`, does not emit events and does not commit.
- `reset` does not detach the binding and does not commit; the next `commit` writes the rest reference pose.
- A lost binding (the binding detached itself without `instance.detach()`) never receives a commit; `commit` returns `false` and the instance returns to `created`. Rebinding a new attached binding is safe.
- Rebinding validates the new binding's rig fingerprint and attachment before detaching the previous binding, so a rejected rebind leaves the existing binding attached and usable.
- `dispose` detaches the borrowed binding exactly once, then drops it. Calling `dispose` again is a no-op and does not call `detach` again.
- One binding should be owned by one instance; exclusive node ownership is additionally enforced by the concrete binding (SL-008).

Stable diagnostic codes (all `severity: error`):

| Stage | Code | Trigger |
|---|---|---|
| `lifecycle` | `disposed_instance` | Any mutating operation or bind/detach/commit on a disposed instance. |
| `lifecycle` | `invalid_step_delta` | `step(dt)` with non-finite or `<= 0` delta (`fieldPath: dt`). |
| `lifecycle` | `invalid_seek_time` | `seek(seconds)` with non-finite or negative time (`fieldPath: seconds`). |
| `lifecycle` | `binding_not_attached` | Binding with `isAttached == false` (`fieldPath: binding.isAttached`). |
| `lifecycle` | `binding_skeleton_mismatch` | Binding skeleton fingerprint or joint count differs from the compiled graph rig (`fieldPath: binding.skeleton`). |
| `graph` | `invalid_graph_id` | Blank graph id (`fieldPath: id`). |
| `graph` | `invalid_parameter_schema` | Empty or duplicate parameter name (`fieldPath: parameterSchema[i]`). |
| `graph` | `unknown_parameter` | Parameter value not declared by the graph (`fieldPath: parameters.<name>`). |
| `graph` | `non_finite_parameter` | Numeric parameter is NaN/Infinity (`fieldPath: parameters.<name>`). |
| `graph` | `skeleton_mismatch` | Graph's `skeletonFingerprint` differs from the compile rig (`fieldPath: skeletonFingerprint`). |

## Ownership rules

- **Immutable data:** `AnimationGraph`, `CompiledGraph`, `AnimationParameters`,
  `AnimationSnapshot`, `Diagnostic` and skeleton/clip definitions are immutable
  values. `AnimationParameters` copies its input map and exposes an unmodifiable
  view; `AnimationGraph.parameterSchema` copies its input list and exposes an
  unmodifiable list (so the constructor is non-const). Compiled graphs may be
  shared by many instances.
- **Borrowed views:** `AnimationInstance` owns its output `PoseBuffer` and lends
  it to `PoseBinding.commitPose` for the duration of the call only. Bindings
  must copy or apply synchronously and must not retain the buffer or assume its
  contents survive later steps/commits.
- **Borrowed binding:** An instance borrows its `PoseBinding`. It does not
  construct or dispose the binding object; `detach`/`dispose` call
  `PoseBinding.detach()` once so the model is restored and exclusive ownership
  is released. The caller remains responsible for the binding object's lifetime.
- **User callbacks:** `PoseBinding.commitPose` is the only user-implemented
  callback invoked synchronously by `AnimationInstance`; it must not re-enter
  the instance or advance clocks.
- **Pending requests:** Asynchronous content loads and completion callbacks
  belong to SL-007/SL-019. SL-002 fixes the rule they must follow: late
  completions check generation/ownership and never call into a disposed
  instance or a detached binding.
- **Detach/restore semantics:** `instance.detach()` and `instance.dispose()` call
  the binding's `detach`, which restores the model's original transforms and
  releases its nodes. A detached binding is never committed to. Rebinding
  requires a live (attached) binding; rejected rebinds perform no partial
  writes and leave the previous binding intact.
- **CLI isolation:** `tool/smoke.dart` runs in a plain Dart VM using the resolved
  package configuration and only imports portable core/skeleton/pose files. It
  is added by SL-002 because the story owns no other CLI path and requires
  plain-Dart CLI smoke evidence; authoring/CLI code must stay out of the
  runtime barrel.

## Verification

See `docs/verification/SL-002.md` for commands, measured outputs, import-graph
evidence, CLI smoke output and the Flutter web compilation check.

## Opening an imported character

Read the manifest first. This keeps the character, skeleton and motion paths
together even when a previous import stopped just before publishing its new
manifest. `MotionLibrary.open` remains available for an existing compatible rig.

```dart
final source = FlutterAssetMotionByteSource();
final library = await MotionLibrary.openImported(
  source: source,
  manifestPath: 'assets/motion/library.json',
);
final model = await Node.fromGlbBytes(
  await source.load(library.characterAssetPath),
);
final binding = FlutterSceneBinding.bind(
  modelRoot: model,
  skeleton: library.skeleton,
);
final lease = await library.acquire('walk');
try {
  final pose = PoseBuffer(library.skeleton);
  ClipSampler(lease.clip, skeleton: library.skeleton).sampleAt(pose, 0.25);
  binding.commitPose(pose);
} finally {
  lease.release();
}
```

Add the model to your Flutter Scene. Detach the binding and dispose the library
when their respective owners shut down. Deploy a stable bundle with all the
paths referenced by its manifest. Avoid concurrent directory replacement while
a live reader loads assets.

### Fixed-step consumers

Pass `options: const MotionLibraryOptions(deferPublication: true)` to
`openImported` or `open`. Request a clip ahead of time. Call
`library.publishPending()` once at the beginning of each simulation tick,
including during preload. Keep using the last valid lease until the replacement
future resolves. A future continuation runs after the synchronous tick, so
queue the switch for the next input snapshot. Waiting on a pending acquire
inside the only tick loop would prevent publication. Cancellation, disposal,
read errors and reset resolve failures independently of the clock. Standalone
tools default to immediate publication and can await directly.

The library rejects a stale or substituted clip with
`motion.manifest_mismatch`. ID, embedded content ID, duration and encoded byte
length must all match the catalog. Aliases resolve to the underlying ID.
Decoded tracks, curves, root arrays and nested metadata are read-only. Copy
them before editing. The per-clip cache charge is the larger of the encoded
length and decoded numeric array size. VM object overhead and allocator
behavior are outside the budget. The scratch figure is a configured allowance.
