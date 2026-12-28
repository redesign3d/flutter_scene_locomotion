# flutter_scene_locomotion implementation backlog

**Goal** — Let a Flutter Scene application load one character, register any number of compatible motion captures and compose them into user-defined animation graphs. A game should be able to add swimming, a new gait, an interaction or an entirely different skeleton without changing the engine. A simple four-clip user must retain the existing API.

**Scope** — This is the implementation specification for the standalone [flutter_scene_locomotion repository](https://github.com/redesign3d/flutter_scene_locomotion). All issues start **Open**. This document describes intended behavior. No feature is complete because it appears here.

**Two exclusions** — No visual graph editor or node canvas in this release. No crowd system, crowd-specific batching, shared crowd poses or population simulation. Serializable graphs, live diagnostics, an interactive example, per-instance quality controls and independent characters sharing immutable assets **are required**.

## Delivery rules

- Work in `flutter_scene_locomotion` on top of `8e88e34`. Leave `flutter_scene_lightveil`, its subtree at `packages/flutter_scene_locomotion`, its lockfiles and its deployment untouched. No subtree update, dependency override, sibling path dependency or changes to the private research checkout. Exercise compatibility in this repository. A later consumer upgrade is a separate decision.
- Each `SL-xxx` section is one Jira story. Import its heading as summary, opening paragraph as description, chapter as epic, chapter priority as priority, **Requires** as blocking links, **Work** as subtasks, **Accept** as mandatory acceptance criteria and **Evidence** as the required demonstration. File paths designate ownership, including tests. No estimates. No optional stories. P0, P1 and P2 specify delivery order, not permission to stop.
- Status flow is **Open → In progress → Review → Done**. Use **Blocked** with a reproducible reason when a gate cannot run. A failing check, unavailable target machine, missing input, missing artifact or unexplained deviation cannot be marked Done. Reopen dependent claims affected by a regression. Record the actual failure and next corrective step.
- Implement in numeric order within each epic or follow the dependency links for independent work. Complete the previous priority gate before declaring the next priority complete. A gate requires **every** issue in its range. Do not merge unrelated rewrites into a story.
- A public API, example or schema change must include its consumer, tests and documentation in the same change. A class name, a demonstration using a different code path, hardcoded samples, TODOs, skipped tests, fallback to the old mixer or generated stubs do not count as implementation.
- No fixed clip catalog, switch over known motion names, assumed number of states, mandatory humanoid bone names, or clip-per-mesh duplication. Validate against explicit resource limits. A catalog of 500 clips is a test case, never a ceiling. Physical memory, source fidelity and actual skeleton compatibility still matter.
- Keep the package private (`publish_to: none`). No uploading captures, proprietary characters, credentials, raw FBX files or sibling-repository assets. Use authored or explicitly redistributable fixtures with provenance. Local user-supplied Mixamo files may exercise the integration path. A clean checkout must work without them, a network fetch of motion data or any other checkout.
- Preserve the Flutter Scene 0.25 API line, the repository's Flutter pin and Dart constraints. Check resolved and minimum supported versions. No engine fork, imports from another package's `src/`, global engine mutation, new cloud service, or new mandatory platform dependency. Review a proposed version or architecture change before depending on it.

### Agent handoff

See the [P2 release review](docs/verification/release.md). Epic E follow-up issues remain open.

[SL-036](https://github.com/redesign3d/flutter_scene_locomotion/issues/1) · [SL-037](https://github.com/redesign3d/flutter_scene_locomotion/issues/2) · [SL-038](https://github.com/redesign3d/flutter_scene_locomotion/issues/3) · [SL-039](https://github.com/redesign3d/flutter_scene_locomotion/issues/4) · [SL-040](https://github.com/redesign3d/flutter_scene_locomotion/issues/5) · [SL-041](https://github.com/redesign3d/flutter_scene_locomotion/issues/6) · [SL-042](https://github.com/redesign3d/flutter_scene_locomotion/issues/7) · [SL-043](https://github.com/redesign3d/flutter_scene_locomotion/issues/8) · [SL-044](https://github.com/redesign3d/flutter_scene_locomotion/issues/9) · [SL-045](https://github.com/redesign3d/flutter_scene_locomotion/issues/10)

The [P1 world report](docs/verification/P1.md) covers SL-036–045, including replay results, fixture provenance and outstanding checks. Read it alongside the relevant story before promoting any items. The manual workflow has not been dispatched for Epic E.

See [local verification through SL-035](docs/verification/P0.md) for reproduction, test results and outstanding gates. The [earlier A and B review](docs/verification/epics-a-b-review.md) explains the original failures. The new implementation reaches the graph and gameplay example. The local CPU suite, native renderer and clean consumer passed. The Linux CPU and macOS GPU jobs both passed at `e63ed7d` in [hosted run 52115442158](https://github.com/redesign3d/flutter_scene_locomotion/actions/runs/52115442158). Subsequent verification workflows are manual only. SL-029 remains **Blocked** on temporal review. Epic D is in **Review** pending that gate and the remaining acceptance checks.

Each SL-017–035 record links the production path, assertions and public traces. Checked work rows have an implementation path in the linked record. Checked acceptance rows require a verified result for every subcriterion. Unchecked rows remain for review even where the implementation is present. SL-001 has hosted evidence. SL-029 A1a and A2b still require the playback review. The [playback checklist](docs/verification/P0.md#native-readbacks) identifies the files and criteria. SL-036 begins the next feature epic. Keep external motion files and local recordings out of Git.

Read the delivery rules, engineering contract, the selected story and its predecessor reports. Use the ticket index below to locate the story. Do not copy this entire file into every agent handoff. For one story, extract from its `### SL-xxx` heading to the next heading.

1. Check the current revision, outstanding edits and every blocking link. A range such as `SL-009–015` includes **all** IDs from 009 through 015. Where an item refers to a later integration test, the earlier item must still prove its own behavior with an independent fixture.
2. Before implementation, assign IDs in document order to each work item (W1, W2, …) and acceptance row (A1, A2, …). Split compound rows into A1a, A1b, … in the verification report. Identify production entry point, input, failure mode, reference value and failing test for each. A single green test name cannot stand in for several unmeasured claims.
3. Build the production path, run the focused checks, inspect the output, fix failures and replay predecessor regressions. Use deterministic inputs and record sampling rate, physical units, calibration and reference frames. During review, do not accept a demo that builds its own private graph evaluator, solver or search implementation.
4. In the report, use one row per criterion with fields `ID | status | production path | command/test | expected | measured | artifact`. Record outstanding issues and reviewer even if blocked. Check a backlog box only when that exact item has evidence. Keep issue IDs stable.
5. Handoff with story ID, status, changed paths, tests actually run, measurements, gaps and next unblocked ID. For blocked hardware checks, keep the issue open and continue independent work. Never substitute a mock backend for the GPU sign-off.

**Delivery gates** — SL-029, SL-045 and SL-054 are cumulative. Run the initial suite against the pre-refactor mixer. Add the P0 checks to P1, then replay both before accepting P2. Compilation and verification inside this repository never require changing Lightveil. Its pinned source tree at planning time is `09057db7c1af81c95023a79aba6fbd7c76279ce9` in Lightveil commit `c9aaedd`. This is a reference for checking isolation, not a dependency on a second checkout.

### Definition of done for every story

- [ ] All work and acceptance items pass in production code reachable from the supported entry point. Every test uses that code. Independent reference calculations may live only in tests/tools.
- [ ] Include a positive fixture, a boundary or negative case and a regression that fails when the central behavior is removed. Use exact expectations for IDs, counts, orders and ownership. Floating checks use the budgets below or the stricter per-story limit. Assert finite values before comparing.
- [ ] For each story create `docs/verification/SL-xxx.md` with tested revision, environment, commands, fixture IDs and hashes, expected versus actual values per criterion, test paths and artifacts. Include raw machine-readable traces for numeric or performance claims. Link reproducible CI artifacts for large captures. Keep private captures local and provide equivalent shareable evidence using the redistributable rig.
- [ ] Trace at least one path from user input or imported file to the final dependent output. A parser test cannot prove rendered skinning. A still cannot prove smooth motion. A timing estimate cannot prove an optimization.
- [ ] Update public Dart docs, examples and migration notes. Run formatting, analysis, targeted tests and all downstream gate tests affected by the change. Use the complete suite at each gate. Record exact exclusions, unresolved failures and regressions. Do not loosen a threshold, shorten the fixture or silently change its reference to make a run pass.
- [ ] A reviewer can reproduce the evidence from a clean checkout and map every acceptance item to a passing assertion or artifact. Review numerical traces **and** real-time and quarter-speed playback for visual stories. Record the reviewer outcome before marking Done.

### Release sequence and ownership

| Priority | Epic | Issues | Exit condition |
|---|---|---|---|
| P0 | A · Runtime foundations | SL-001–008 | Public model binding, pose math, random access to a bounded working set |
| P0 | B · Motion import | SL-009–016 | Rebuild one rig and independent animation assets from source |
| P0 | C · User-defined graphs | SL-017–029 | Arbitrary graphs, locomotion, synchronization and legacy compatibility |
| P1 | D · Gameplay composition | SL-030–035 | Events, layered poses, montages and action arbitration |
| P1 | E · Character and world interaction | SL-036–045 | Retargeting, procedural posing, movement, IK and physical recovery |
| P2 | F · Motion matching | SL-046–049 | Deterministic trajectory-driven pose search and transitions |
| P2 | G · Diagnostics, performance and release | SL-050–054 | Reproducible diagnostics, benchmarks, examples and full sign-off |

### Ticket index

**A · Runtime foundations · P0**

- [SL-001](#sl-001) Freeze existing behavior and build the fixture harness
- [SL-002](#sl-002) Establish runtime boundaries and public lifecycle
- [SL-003](#sl-003) Index rigs without relying on unique display names
- [SL-004](#sl-004) Implement reusable local and component pose buffers
- [SL-005](#sl-005) Sample arbitrary animation clips and curve tracks
- [SL-006](#sl-006) Define versioned, animation-only storage
- [SL-007](#sl-007) Load, share and evict motion assets on demand
- [SL-008](#sl-008) Bind poses to Flutter Scene and verify actual skinning

**B · Motion import · P0**

- [SL-009](#sl-009) Ship a repeatable import CLI and source manifest
- [SL-010](#sl-010) Import FBX and Mixamo through headless Blender
- [SL-011](#sl-011) Support GLB, external glTF and BVH source data
- [SL-012](#sl-012) Normalize coordinates, rest transforms and mapping confidence
- [SL-013](#sl-013) Extract root motion and repair loop seams
- [SL-014](#sl-014) Derive contact windows, stride and semantic metadata
- [SL-015](#sl-015) Compress keyframes with measured error limits
- [SL-016](#sl-016) Validate batch import, caching and delivery

**C · User-defined graphs · P0**

- [SL-017](#sl-017) Define typed inputs, triggers and serializable conditions
- [SL-018](#sl-018) Compile directed pose graphs and extension nodes
- [SL-019](#sl-019) Implement deterministic instances and frame scheduling
- [SL-020](#sl-020) Round-trip graphs, extensions and live instance snapshots
- [SL-021](#sl-021) Implement clip players and general blend primitives
- [SL-022](#sl-022) Implement state machines and precise transition timing
- [SL-023](#sl-023) Support nesting, global transitions and interruptions
- [SL-024](#sl-024) Preserve velocity with inertial transitions
- [SL-025](#sl-025) Implement 1D blend spaces
- [SL-026](#sl-026) Implement triangulated 2D and directional blend spaces
- [SL-027](#sl-027) Synchronize phases, markers and planted feet
- [SL-028](#sl-028) Deliver a configurable locomotion graph and retain the legacy mixer
- [SL-029](#sl-029) Gate P0 with a clean consumer and adversarial library

**D · Gameplay composition · P1**

- [SL-030](#sl-030) Dispatch motion events and timed windows exactly once
- [SL-031](#sl-031) Implement weighted bone masks and layered poses
- [SL-032](#sl-032) Implement additive animation and aim offsets
- [SL-033](#sl-033) Author montages with sections, branching and notify windows
- [SL-034](#sl-034) Add named slots, action handles and priority arbitration
- [SL-035](#sl-035) Prove gameplay composition without combinatorial clips

**E · Character and world interaction · P1**

- [SL-036](#sl-036) Provide semantic rig profiles and explicit custom mapping
- [SL-037](#sl-037) Retarget captures across rigs and body proportions
- [SL-038](#sl-038) Integrate displacement exactly once through host collision
- [SL-039](#sl-039) Build an input-independent character controller
- [SL-040](#sl-040) Provide a procedural pose stage and reusable constraints
- [SL-041](#sl-041) Fit feet and pelvis to actual terrain and moving supports
- [SL-042](#sl-042) Warp stride and orientation during changes in intent
- [SL-043](#sl-043) Warp interactions to world targets
- [SL-044](#sl-044) Blend physical animation, ragdoll and recovery
- [SL-045](#sl-045) Gate P1 with a complete character interaction replay

**F · Motion matching · P2**

- [SL-046](#sl-046) Record pose history and predict future trajectories
- [SL-047](#sl-047) Bake a versioned searchable pose database
- [SL-048](#sl-048) Implement exact pose search, filtering and acceleration
- [SL-049](#sl-049) Integrate motion matching as an ordinary graph node

**G · Diagnostics, performance and release · P2**

- [SL-050](#sl-050) Deliver a runtime debugger and replay inspector
- [SL-051](#sl-051) Implement per-character quality and distance LOD
- [SL-052](#sl-052) Establish performance budgets and enforce active-only evaluation
- [SL-053](#sl-053) Ship the standalone showcase, documentation and migration recipes
- [SL-054](#sl-054) Final release gate and evidence audit

## Engineering contract

### Starting point and boundaries

At the starting revision, `lib/flutter_scene_locomotion.dart` contains `Gait`, `LocomotionMixer` and a private track wrapper. The mixer binds four distinct names on one Flutter Scene `Node`, seeks clips on a private `AnimationPlayer`, advances gait by speed and stride, and exposes a binary foot contact query. There is no generic graph, converter, pose database or standalone test suite. Lightveil currently owns Y Bot asset preparation, input, 120 Hz physics, foot IK, contacts and recovery. Use its [controller](https://github.com/redesign3d/flutter_scene_lightveil/blob/c9aaedd/example/lib/player_character.dart) and [baker](https://github.com/redesign3d/flutter_scene_lightveil/blob/c9aaedd/tool/bake_y_bot.py) as read-only behavior references. Their take lengths, bone names and frame cuts are not general importer rules.

Flutter Scene 0.25 exposes `Node`, `Skin`, `Animation`, `AnimationClip` and `AnimationPlayer`. The current engine player indexes its clips by animation name and visits registered bindings during update. Do not register an entire library there or assume it exposes a general random-access pose API. The graph needs independent cursors, joint masks, repeated use of the same source, additive deltas and control over when to write the final pose. Use the public adapter at the rendering boundary. Keep the existing private player available for compatibility.

| Layer | Owns | Must not own |
|---|---|---|
| `lib/src/skeleton/`, `animation/` | Immutable rigs, clips, markers, sample math, pose storage | Flutter widgets, mutable model state |
| `lib/src/graph/`, `state_machine/`, `blend_spaces/`, `montage/`, `events/` | Immutable definitions, compiled plans, per-instance state and update ordering | Direct scene writes, file IO during a tick |
| `lib/src/serialization/`, `retargeting/`, `motion_matching/` | Versioned formats, rig maps, searchable motion features | Importing Blender or private host code into runtime |
| `lib/src/controllers/`, `root_motion/`, `motion_warping/`, `ik/`, `physics/` | Motion proposals, collision feedback, constraints and physical pose blending | Keyboard bindings, weather or game-specific globals |
| `lib/src/flutter_scene/` | Bind, commit, clone, rebind, detach | Advancing gameplay clocks a second time |
| `bin/`, `tool/blender/`, `lib/src/import/` | Authoring CLI, source conversion, validation and baking | Shipping native executables to Flutter web or mobile |
| `example/`, `test/`, `integration_test/`, `benchmarks/` | Standalone consumer, fixtures, GPU evidence and repeatable measurements | Alternate runtime implementations used in place of product code |

### Required public surface

Names below are the API targets. Specify typed arguments and return values in SL-002. Equivalent internal file splits are acceptable. Public behavior and responsibility cannot drift.

| Concern | Public names |
|---|---|
| Data | `SkeletonDefinition`, `HumanoidSkeleton`, `SkeletonRetargeter`, `MotionClip`, `MotionLibrary`, `PoseBuffer`, `BoneMask` |
| Execution | `AnimationGraph`, `CompiledGraph`, `AnimationInstance`, `AnimationParameters`, `FlutterSceneBinding` |
| Nodes | `Clip`, `Blend`, `BlendByBool`, `BlendByEnum`, `StateMachine`, `Transition`, `InertialBlend`, `BlendSpace1D`, `BlendSpace2D`, `SyncGroup` |
| Layers and actions | `LayeredBlend`, `PoseLayer`, `AdditiveLayer`, `Montage`, `AnimationSlot`, `MotionEvent` |
| World | `CharacterController`, `RootMotionDelta`, `MotionWarp`, `ProceduralPose`, `LookAt`, `TwoBoneIK`, `FootPlacement`, `PhysicalAnimation` |
| Search and inspection | `TrajectoryPredictor`, `PoseDatabase`, `MotionMatching`, `AnimationDebugger`, `AnimationQuality` |
| Compatibility | Existing `Gait` and `LocomotionMixer` public signatures, defaults, errors, lifecycle and query behavior |

### Time, coordinates, pose and event invariants

1. Seconds, metres, metres per second and radians. Runtime basis is right-handed, +Y up, local −Z forward, +X right. Character heading increases toward +X from −Z. Convert to a right-handed Y rotation of negative heading once. Keep model-facing correction separate. A +Z-forward imported character needs one half-turn relative to this basis, never one per bone. For an authoring tool with other axes, record the basis and scale in import metadata.
2. Column-vector convention. Parent world × local gives joint world. A pose is joint-local translation, unit quaternion (x, y, z, w) and scale. Component space excludes actor placement. Preserve bind offsets, mesh skin indices, inverse binds, non-bone ancestors and authored scale. No Euler interpolation. Distinguish bind pose, authored rest pose, additive reference and last evaluated pose.
3. One immutable rig/library/compiled graph may serve many instances. Each instance owns clocks, playback cursors, transition history, event queues, procedural state, output buffers and its binding. One writer per driven joint. A graph may contain several players of the same source at different times.
4. Fixed simulation steps are authoritative. For the reference controller use 1/120 s. External callers may supply a different positive step. A presentation update can consume several steps and commit once. Advance clocks, roots, contacts, transitions, searches and events once per **simulation** step. Presentation interpolation never emits events or consumes triggers. Carry unprocessed time explicitly. Never silently drop it.
5. Freeze parameter inputs → resolve state, actions, weights, markers and time intervals → sample active source poses and roots → retarget into the target rig → compose graph layers and choose root authority → warp proposed root → submit displacement to host collision → apply actual result → run procedural, terrain and physical corrections → finalize contacts and events → retain previous/current output for render. Commit the final local pose once. Never add actor displacement to both hips and character root.
6. In-place movement uses the host's actual collision-resolved displacement. For clip-driven movement the proposed root must precede collision resolution. Use the previous committed movement for prediction, and reconcile with the actual step before locking feet. Avoid a dependency cycle between pose phase and root extraction.
7. For forward playback dispatch marker crossings in `(previous, current]`. Reverse uses `[current, previous)` in descending time order. Track unwrapped time including loop count. A marker at loop end and an equivalent marker at frame zero are one boundary occurrence per authored ID. Entry, manual seek, reset and replay behavior must be explicit. A sampled pose is never itself a gameplay event.
8. Test conventions by default use ≤0.1 mm positional error, ≤0.05° shortest-arc angular error, ≤0.0001 scale error, unit-quaternion norm error ≤0.00001 and ≤0.00001 normalized weight error for uncompressed synthetic math. Use double-precision independent references. Conversion, lossy compression, world interaction and performance use their explicit budgets below. Measure errors in world space as well as local space on end effectors.
9. Never silently invent a stride, contact, skeleton mapping or animation event when evidence is ambiguous. Fail the affected feature with a structured diagnosis and a documented explicit override. A caller may opt into a named fallback. Trace every fallback. Missing content cannot be counted as verified motion.

### Required reference graph and input scenarios

Use this as the common integration fixture across milestones. Keep the fixture data in the example and load it via public entry points. The graph below specifies behavior, not a fixed engine state enum. Also run the independent non-humanoid and prop examples to catch hardcoding.

| Inputs | Contract |
|---|---|
| `localRight`, `localForward`, `speed`, `verticalVelocity` | Signed projected horizontal components in m/s, nonnegative horizontal magnitude and signed vertical velocity. Positive forward projects onto local −Z. Use the actual displacement result, never normalized input axes as m/s. |
| `aimYaw`, `aimPitch`, `turnRate`, `acceleration` | Relative signed angles, actual turn rate and actual horizontal acceleration. Wrap only periodic inputs. |
| `grounded`, `crouching`, `aiming`, `stance`, `movementMode` | Boolean environment and intent flags, a typed stance enum and an extensible movement-mode enum. Disallow contradictory standing and crouched output when clearance blocks standing. |
| `jump`, `interact`, `hit` | Edge-triggered requests. Input deltas are visible to the next simulation step. A held key does not generate repeated edges. |
| `lookTarget`, `interactionTarget`, `support` | Validity explicitly accompanies targets and support identity. An absent target must be distinguishable from the world origin. |

| Layer | Required wiring and reason |
|---|---|
| Base | Grounded submachine selects a 1D forward gait or signed 2D aimed gait. Starts and stops take acceleration and current foot into account. Turns in place use heading error. All walking/running samples share a marker group. The idle clock is separate. |
| Air | Grounded jump request with clearance enters anticipation once. A launch marker requests one impulse. Loss of support without launch enters fall. Apex follows vertical velocity. Only actual support triggers a landing and impact severity chooses the clip. Buffered motion can interrupt recovery via an authored edge. |
| Gameplay | Use an independent upper-body slot masked from the spine, additive breathing, aimed neck/head and a reaction layer. An exclusive full-body action can claim root axes. A physical override supersedes the affected chains. Return control on explicit release. |
| Solvers | Resolve root authority and collisions, then bounded stride, pelvis and support correction, leg/hand IK and weighted physical override. Suppress conflicting constraints on physics-owned chains. Use final effector transforms for contacts. |
| Search | The authored locomotion branch and the search node use the same normalized trajectory inputs. Only the selected branch owns locomotion output. Active montages and airborne actions can inhibit reselection until their authored release. |

Use **one recorded input suite**, replayed without changing the controls to hide a failure. The following intervals are minimum coverage. Synchronize exact action edges to the corresponding event or condition in the trace and record the actual simulation tick.

| Case | Stimulus | Required observation |
|---|---|---|
| R1 | Rest 2 s, then sweep through 0, 1.5, 3, 5 and 8 m/s and back, dwelling one complete cycle at each gait | Expected neighboring weights, matching left/right markers, no phantom idle steps, continuous stop |
| R2 | Hold fixed actor aim and circle the movement vector across all octants twice, reverse at the angle seam, then rotate camera through four cardinal headings | No lateral inversion, seam jump, camera-driven unintended facing change or doubled root rotation |
| R3 | At rest and in sprint, press and hold jump through landing. Then walk off a ledge without pressing jump. Repeat with blocked headroom | One launch per valid request, no launch for drop or blocked request, no airborne load, actual contact selects landing |
| R4 | Start upper-body carry, aim, interrupt with reaction, trigger full-body interaction. Repeat with early cancellation and a blocked target | Unmasked gait continuity, correct winning action, no success before the valid hand contact, exactly one terminal result |
| R5 | Traverse slope, stairs and moving support, teleport, then fall and recover under an obstruction | Support-relative anchors, no cross-map sweep, no clearance bypass, stable recovery after obstruction clears |
| R6 | Enter two identical-speed turns with opposite future paths. Evict a candidate, force a late load, restore midway and replay | Different appropriate candidate choices, no obsolete jump, identical replay IDs and bounded sample/lease counts |
| R7 | Replace the graph with a compatible revision, then submit an invalid revision, detach and bind a second rig | Compatible state preserved by declared policy, invalid replacement leaves the current graph intact, no writes into the detached model |

P0 proves the core playback and graph portions of R1–R3 and R7 with recorded host inputs. P1 repeats those cases using live collision and completes R4, R5 and retargeting. P2 adds R6 and repeats the entire suite with debugging, quality policies and search toggles. These cases supplement every story-specific test.

## Epic A · Runtime foundations · P0

<a id="sl-001"></a>

### SL-001 · Freeze existing behavior and build the fixture harness

> **[Local follow-up](docs/verification/P0.md#reopened-work)** · The legacy baseline, fixture and native GPU tests passed locally. Both jobs passed in [hosted run 52115442158](https://github.com/redesign3d/flutter_scene_locomotion/actions/runs/52115442158) at `e63ed7d`.

**Requires** none. **Files** `test/legacy/`, `test/fixtures/`, `tool/fixtures/`, `.github/workflows/verify.yml`.

Protect current consumers before moving code. Make CPU pose verification independent of a GPU and separate it from tests of actual skinned meshes.

**Work**

- [x] Add Flutter test tooling, lint/format checks, deterministic fixture generation and a manifest recording source, rights, hash, axes, units, frame rate, duration and expected joints. Keep generated evidence separate from runtime assets.
- [x] Author a three-joint chain, a branched non-humanoid, two humanoids with distinct proportions/rest poses, a visible weighted mesh, and analytic motion curves. Include duplicate display names, a transformed ancestor, negative quaternion signs and a malformed input family. Make a tiny GLB with Idle, Walk, Run and Jump, independent of Y Bot.
- [x] Record baseline outputs before refactoring. Drive rest → walk → sprint → windup → flight → landing → stop → reset, plus a ledge drop without windup. Cover invalid names, duplicate clip arguments, zero durations, nonfinite values, invalid gait ranges and jump times.

**Accept**

- [x] A clean checkout runs tests without Lightveil. A 30 Hz and 60 Hz render schedule with identical fixed inputs yields identical phase, plant flags and final skeletal transforms. Two mixers on distinct models leave each other's clocks and transforms untouched.
- [x] A deliberate half-turn, double sample, swapped left/right marker and changed landing time each fail a named regression. GPU tests bind the actual mesh and skin. CPU-only fixtures may omit uploads but must retain the real hierarchy and tracks.

**Evidence** — fixture manifest, baseline trace and CI run with separate CPU and GPU labels.

<a id="sl-002"></a>

### SL-002 · Establish runtime boundaries and public lifecycle

**Requires** SL-001. **Files** `lib/flutter_scene_locomotion.dart`, `lib/src/`, `pubspec.yaml`, `doc/api.md`, `test/api/`.

Keep the engine usable from a Flutter app, and the authoring path usable by a command-line process.

**Work**

- [x] Define typed entry points for building a library, compiling a graph against rig and parameter schemas, creating instances, binding, stepping, committing, seeking, resetting, snapshotting and disposing. Keep the legacy imports working. Use direct dependencies for directly imported libraries.
- [x] Draw the allowed import graph. Isolate portable data/math and CLI entry points from `dart:ui`, widgets, rendering, Blender and device IO. Keep runtime web-safe. Introduce typed diagnostics containing stage, stable code, severity, resource ID, node or field path and remediation.
- [x] Define ownership of borrowed views, immutable data, user callbacks, pending requests and detach/restore semantics. Fail clearly on stepping a disposed instance. Double disposal is safe.

**Accept**

- [x] A consumer using only public imports compiles. A CLI smoke command starts in a plain Dart VM using the resolved package configuration. A Flutter web compilation cannot transitively import a desktop process runner.
- [x] API tests cover invalid lifecycle sequences, lost binding, independent disposal and safe rebind. A dependency check rejects imports from engine internals or another checkout.

**Evidence** — runnable minimal consumer, dependency check and lifecycle table.

<a id="sl-003"></a>

### SL-003 · Index rigs without relying on unique display names

**Requires** SL-002. **Files** `lib/src/skeleton/`, `test/skeleton/`.

Give every operation a stable joint identity independent of import order or a particular character.

**Work**

- [x] Build immutable parent-first arrays with stable paths, local rest TRS, inverse bind references, children ranges, roots, semantic tags and source-to-runtime index maps. Include transforms between skin joints. Preserve multiple skin palettes and shared joints.
- [x] Generate a deterministic compatibility fingerprint from versioned topology, ordered IDs, normalized units and rest data. Separate skeleton identity from mesh/material names. Resolve names once at compile/bind time. Disambiguate duplicates by explicit full paths or indices.
- [x] Validate cycles, missing parents, duplicate IDs, out-of-range palette entries, invalid matrices, singular transforms and unsupported shear. Distinguish unrelated scene nodes from required joints.

**Accept**

- [x] Reordered equivalent input yields the same normalized mapping and joint poses. Duplicate short names cannot silently select the first node. A changed parent or materially different rest transform fails direct binding and suggests retargeting.
- [x] Both humanoid and branched rigs reproduce independent rest-world matrices, including a scaled root and two skin palettes. No humanoid assumption exists in core indexing.

**Evidence** — topology and fingerprint fixtures, rest-world probe and negative diagnostic snapshots.

<a id="sl-004"></a>

### SL-004 · Implement reusable local and component pose buffers

**Requires** SL-003. **Files** `lib/src/animation/pose*`, `test/animation/pose*`.

Represent pose data independently of Flutter Scene so graph nodes can sample and blend without mutating a live model.

**Work**

- [x] Use contiguous typed arrays with fixed layouts for translation, rotation, scale and authored-channel bits. Support reset to reference, copy, partial writes, pose history, dirty ranges and sized instance-owned scratch buffers.
- [x] Implement local-to-component and component-to-local conversion, cached ancestor evaluation, stable normalized quaternion operations, safe inverse and shortest-arc interpolation including sign flips, small angles and near-180° rotations.
- [x] Specify aliasing rules. Reusing an output slot cannot corrupt a live input. Test nonuniform scale with matrix composition and explicitly diagnose transforms that cannot be represented as TRS.

**Accept**

- [x] A ten-level chain round-trips through component space within the synthetic budgets. Equivalent q and −q interpolate without spinning. Missing tracks start from the defined reference, never stale pool memory.
- [x] Repeated evaluation reuses allocated pose arrays. Stress a branch with two simultaneous readers and a zero-length direction. No cross-instance writes, nonfinite output or silent shear loss.

**Evidence** — numeric round-trip table, sign-flip fixture and allocation counters.

<a id="sl-005"></a>

### SL-005 · Sample arbitrary animation clips and curve tracks

**Requires** SL-004. **Files** `lib/src/animation/motion_clip.dart`, `lib/src/animation/sampler*`, `test/animation/sampler*`.

A MotionClip contains reusable animation data. Each playing node owns its own time and search cursor.

**Work**

- [x] Store stable ID, skeleton fingerprint, duration, sorted tracks, interpolation modes, TRS data, scalar control curves, contact windows, markers and optional root track. Validate times, component counts, finite values and target indices.
- [x] Support constant, STEP, LINEAR and glTF CUBICSPLINE including time-scaled tangents and normalized rotations. Allow nonuniform keys, omitted channels, trimmed ranges, variable rates, reverse, pause, looping and clamped one-shots. Define single-key behavior.
- [x] Use coherent cursor advancement for sequential playback and binary search for discontinuous seeks. Preserve loop count and direction independently of sampled local time. No scene writes.

**Accept**

- [x] An independent oracle matches keys, between-key samples, exact endpoints, large time jumps, multiple loops, negative playback and seek-after-reverse. Sparse channels preserve the reference. Duplicate or invalid times fail deterministically.
- [x] One source plays on two nodes at unrelated times and rates without overwriting either cursor. No clip name is used as the player identity.

**Evidence** — sample traces for every interpolation type and boundary fixture.

<a id="sl-006"></a>

### SL-006 · Define versioned, animation-only storage

> **[Local follow-up](docs/verification/P0.md#reopened-work)** · The manifest mismatch, same-rig substitution and decoded-array ownership regressions passed locally.

**Requires** SL-003, SL-005. **Files** `lib/src/serialization/motion_*`, `doc/formats/`, `test/serialization/`.

Make a large library inspectable without decoding its motion data. Allow rebuilding and migrating assets without repacking the character.

**Work**

- [x] Specify a versioned UTF-8 manifest and little-endian binary clip payloads. Include magic, major/minor, rig fingerprint, channel descriptors, counts, offsets, lengths, codecs, units, source timebase, root policy, metadata references and deterministic content identifiers. Store mesh, material and texture data only in the character asset.
- [x] Validate lengths, alignment, ranges, overflow, finite values, schema versions and fingerprint before constructing buffers. Define migration of known older revisions, safe handling of optional unknown fields and rejection of unsupported required fields.
- [x] Provide memory and byte-source decoders, lazy per-clip indexing, stable encode order and a human-readable inspection command. Keep platform paths and run timestamps out of deterministic payloads.

**Accept**

- [x] Round-trip lossless fixtures within SL-004 and SL-005 budgets. Rebuilding an unchanged clip yields identical bytes. Adding one clip leaves the character and unrelated payloads unchanged.
- [x] Truncation, invalid ranges, unsupported versions, wrong skeleton, corrupted data and unreasonable declared sizes fail before unbounded allocation. Reading a manifest alone loads zero pose tracks.

**Evidence** — annotated binary layout, stable fixtures, corruption tests and size breakdown.

<a id="sl-007"></a>

### SL-007 · Load, share and evict motion assets on demand

> **[Local follow-up](docs/verification/P0.md#reopened-work)** · Tick publication, cancellation, compressed accounting, shared reads and the 5 versus 500 player pressure case passed locally.

**Requires** SL-006. **Files** `lib/src/animation/motion_library*`, `lib/src/flutter_scene/asset_source*`, `test/library/`.

Separate a catalog of available motions from the small set contributing to a character this frame.

**Work**

- [x] Support Flutter asset bundles, in-memory sources and a caller-provided async byte source. Add IDs, tags, aliases with collision checks, lookup without decoding, preload groups, cancellation, retry and reference-counted leases.
- [x] Implement configurable byte-budgeted LRU eviction. Pin active transitions, montages and selected poses until their last reader releases. Account for decoder scratch, resident payloads and in-flight requests separately. Return explicit pressure when pins exceed budget.
- [x] Coalesce identical requests. On late completion after graph change, reset or disposal, check generation and ownership. Publish completed loads only at a simulation boundary. Pending content holds the last valid state or an explicitly configured substitute, never a silent bind pose.

**Accept**

- [x] Ten simultaneous requests for one clip perform one read. Cancelling one caller does not cancel other leases. A failed read is recoverable. Disposal during a read leaves no callback into a dead instance.
- [x] With 500 entries, three loaded players and a forced small budget, no inactive track is sampled. Released data becomes evictable, active data survives and the budget recovers after release. Two instances share decoded bytes and have independent state.

**Evidence** — deterministic fake-source trace, memory counters and an eviction/retry timeline.

<a id="sl-008"></a>

### SL-008 · Bind poses to Flutter Scene and verify actual skinning

> **[Local follow-up](docs/verification/P0.md#reopened-work)** · Seven landmark states passed locally. Playback review remains open.

**Requires** SL-004, SL-005, SL-007. **Files** `lib/src/flutter_scene/`, `integration_test/binding*`, `test/binding/`.

Bridge the graph to production renderer nodes. Support existing GLB animation users as well as external motion libraries.

**Work**

- [x] Bind a loaded model instance to indexed joints once. Save original local transforms and handle non-skeletal parents. Preserve scales, palettes and inverse bind matrices. Apply final transforms through supported node setters with correct invalidation. Do not overwrite model placement, sockets outside the rig, materials or unrelated animations.
- [x] Specify exclusive ownership of controlled transforms. Detect conflicting bindings within the package, require hosts to stop overlapping engine clips, and release cleanly. Support cloned models, hot rebind by fingerprint, reset and restoring the original pose.
- [x] Support embedded GLB/glTF takes through a public conversion adapter. Use the SL-001 embedded fixture here. SL-016 repeats the check with CLI output. Keep direct four-clip Node playback available. Do not scrape private engine resolvers or bind every available clip on the visible node.
- [x] Render an articulated two-material mesh under a translated, rotated and scaled parent using the actual Flutter Scene GPU path. Include two independently posed instances that share source data.

**Accept**

- [x] Compare CPU-calculated skin landmarks to projected rendered landmarks within 2 pixels at 1280×720 on a fixed camera. Show the rest pose, a bent limb and a nonzero actor yaw. Confirm a subsequent scene tick cannot overwrite or double-advance the graph.
- [x] Log one final commit per visible instance per presented frame. Hidden and detached cases have defined behavior. Rebinding after a model swap cannot write stale nodes. A clone's skin follows its own joint tree.

**Evidence** — rendered before/after frames, landmark measurements, draw path and binding lifecycle test.


## Epic B · Motion import · P0

<a id="sl-009"></a>

### SL-009 · Ship a repeatable import CLI and source manifest

> **[Local follow-up](docs/verification/P0.md#reopened-work)** · The FBX CLI, failure reports, publish rollback and crash recovery cases passed locally.

**Requires** SL-002, SL-006. **Files** `bin/import.dart`, `lib/src/import/`, `doc/import.md`, `test/import/cli*`.

Support the common workflow of one download with skin followed by a folder of animation-only files. No manual Blender work for a normal batch.

**Work**

- [x] Implement the following command and equivalent versioned configuration file. Expose `--config`, `--profile`, `--blender`, `--dry-run`, `--strict`, `--report` and `--force`. Define precedence as explicit CLI flags, then config, then documented defaults. Resolve relative config paths from the config file.
- [x] Discover nested supported files in stable order. Accept explicit includes, excludes, take names, clip IDs, trims, loop flags, source rig overrides, semantic tags and per-clip root/contact policies. Fail case-insensitive ID collisions. Preserve source files.
- [x] Define output `character.glb`, `skeleton.json`, `library.json`, `clips/<id>.motion` and `import-report.json`. Use a staging directory and publish atomically. Reject writes over inputs, path traversal and ambiguous destinations. Return nonzero on any failed required take.

```sh
dart run flutter_scene_locomotion:import \
  --skeleton assets/characters/y_bot.fbx \
  --animations assets/animations/ \
  --output assets/motion/ \
  --profile mixamo
```

**Accept**

- [x] Run from a consuming package with spaces and non-ASCII characters in paths. Dry run lists every selected take and writes no assets. Strict mode promotes unresolved warnings to errors. Failed jobs leave previous good outputs intact.
- [x] An actionable report records each source, take, selected profile, clip ID, settings, tool versions, result and diagnostics. Missing optional tools do not block unrelated formats.

**Evidence** — example config, command transcript, dry-run diff, error codes, failure recovery and report schema.

<a id="sl-010"></a>

### SL-010 · Import FBX and Mixamo through headless Blender

> **[Local follow-up](docs/verification/P0.md#reopened-work)** · Blender 4.2.2 and 5.3.0 passed locally. Linux execution is outstanding. The new synthetic centimetre test also checks height, forward displacement and bounce.

**Requires** SL-009. **Files** `tool/blender/`, `lib/src/import/fbx*`, `test/import/fbx*`.

Replace the Y Bot-specific frame and rig assumptions with a reproducible bridge. Support a skinned character file, an embedded take and animation-only files.

**Work**

- [x] Resolve the packaged bridge independently of current directory. Probe executable and supported version, record the tested version and fail unsupported configurations. Invoke Blender headless with factory startup, disabled auto-execution, explicit exit-on-script-error, isolated temporary files, cancellation and timeout. Pass arguments without a shell.
- [x] Enumerate rigs, mesh associations and actions. Require selection for ambiguous armatures or takes. Respect FBX pre/post-rotations, bind and rest transforms, pivots, bone roll, FPS including fractional rates and first/last frame inclusivity. Evaluate the actual animated dependency graph.
- [x] Export the character once with original weights, materials, bind data and nonanimated bones. Extract sampled transforms from animation-only sources with their reference skeletons. Support common Mixamo namespaces with and without prefixes, and explicit overrides for collisions.
- [x] Isolate Blender-specific code and test it separately. The runtime never shells out. Include a redistributable FBX test rig and two takes of different duration and frame rate.

**Accept**

- [x] One skinned FBX plus two unskinned FBXs produces one mesh-bearing character and all selected motions. An additional embedded action can be included or excluded. No reference to a 62-frame minimum, fixed FPS or hardcoded joint count is required.
- [x] Compare sampled world transforms against an independent Blender scene evaluation at endpoints, extrema and at least 20 interior times. Joint error ≤2 mm and rotation error ≤0.5° after coordinate conversion. A missing executable, invalid action, failed import or timeout reports the source and exits cleanly.

**Evidence** — bridge invocation, version matrix, source/converted landmark table and zero-mesh animation inspection.

<a id="sl-011"></a>

### SL-011 · Support GLB, external glTF and BVH source data

**Requires** SL-009. **Files** `lib/src/import/gltf*`, `lib/src/import/bvh*`, `test/import/formats/`.

Feed the same canonical representation from each format. A BVH can be a motion source without pretending it supplies a skinned character.

**Work**

- [x] Read GLB and glTF 2.0 animation data, embedded, data URI and external buffers. Respect offsets, strides, accessors, sparse overrides, skin-joint order, node TRS or matrices, multiple takes, shared samplers and independent time arrays. Preserve all supported interpolation modes. Resolve external references with a scoped caller-supplied resolver.
- [x] Parse BVH hierarchy, root translation, joint offsets, per-joint channel order, end sites, frame count and frame time. Support varying Euler orders. Require a declared unit/axis profile when absent. Make calibration/T-pose removal explicit.
- [x] Emit the same canonical source tracks and rig description used by the FBX path. Report unsupported required extensions and non-skeletal channels by name. Never silently omit a selected skeletal track.

**Accept**

- [x] Equivalent GLB and external glTF fixtures evaluate identically, including cubic interpolation. Two BVHs encoding the same motion in different rotation orders match within the uncompressed math budget after conversion.
- [x] Detect malformed buffers, unknown required extension, broken hierarchy, short frames, mixed sample counts and nonexistent take. Sample a matching-hierarchy BVH against known coordinates. Cross-rig BVH application belongs to SL-037. No Blender install is needed for pure GLB/glTF/BVH import.

**Evidence** — format fixtures, independent reference samples and failure matrix.

<a id="sl-012"></a>

### SL-012 · Normalize coordinates, rest transforms and mapping confidence

**Requires** SL-003, SL-010, SL-011. **Files** `lib/src/import/normalize*`, `lib/src/skeleton/profiles/`, `test/import/normalize*`.

Produce a canonical rig without losing the source pose or multiplying a basis correction through the chain.

**Work**

- [x] Record source basis, handedness, forward, units, scale, facing offset, hierarchy and bind-to-rest adjustment. Derive canonical transforms by converting parent and child consistently, including rotations and translation units. Preserve the conversion inverse for validation.
- [x] Resolve full path first, explicit alias second, then profile mapping. Recognize Mixamo naming variants. Detect namespace stripping collisions. Verify parent relationships, rest axes and bone lengths. Normalize quaternion sign continuity, including corresponding cubic tangent signs.
- [x] Classify each take as compatible, compatible with explicit rest correction, requiring retargeting or invalid. Correct matching-topology rest-axis differences using source-to-rest deltas and target rest frames. Require an authored map for uncertain correspondences. P0 must explicitly reject unresolved cross-rig cases until SL-036/037.

**Accept**

- [x] A one-metre forward move in a centimetre Z-up fixture and a metre Y-up fixture travels one metre along runtime −Z. A 90° turn, left-hand raise and asymmetric foot event remain on the correct side. A rotated parent does not cause a second facing correction.
- [x] Matched rest poses return the target reference with zero motion. A missing required bone, ambiguous duplicate or incompatible topology cannot produce plausible-looking partial playback. Diagnostics include both paths and required override.

**Evidence** — basis matrices, mapping report and four heading probes with bone labels.

<a id="sl-013"></a>

### SL-013 · Extract root motion and repair loop seams

**Requires** SL-012. **Files** `lib/src/import/root*`, `lib/src/import/loop*`, `test/import/root*`.

Preserve the relationship between pose and world travel so users can choose code-driven or capture-driven motion later.

**Work**

- [x] Support declared root node, explicit hips fallback, planar translation, optional vertical and yaw extraction, preserve, in-place and exported-delta policies. Keep lateral weight shift and vertical bounce when extracting locomotion. Store the start transform, cycle displacement and unwrapped yaw.
- [x] Trim by seconds or source frames with exact boundary samples. Rephase selected loops to authored contact markers. Preserve events, curves, root deltas and contact windows when trimming or rephasing. Distinguish an intentional repeated end frame from a unique sample.
- [x] Detect seam discontinuity in position, rotation and velocities. Correct small errors over an authored window without flattening interior motion. Reject unsuitable cycles or require an explicit non-loop setting. Do not repair a one-shot, turn or jump into a loop automatically.

**Accept**

- [x] Recompose pose plus extracted trajectory against the original before seam repair within 2 mm and 0.5°. Integrating a 1.77 m straight loop 100 times yields 177 m ±1 cm. A turning loop composes direction changes in the correct local frame.
- [x] Loop boundaries agree within 1 mm and 0.25° and have no isolated velocity spike above twice the largest adjacent interior difference on the smooth reference fixture. Show a deliberate bad cycle rejected. A jump retains exactly the requested vertical authority.

**Evidence** — original, extracted, recomposed and corrected traces across the seam with event placement.

<a id="sl-014"></a>

### SL-014 · Derive contact windows, stride and semantic metadata

**Requires** SL-013. **Files** `lib/src/import/contacts*`, `lib/src/animation/markers*`, `test/import/contacts*`.

Make gait synchronization and foot locking independent of arbitrary first frames and assumed 50% stance.

**Work**

- [x] Evaluate sole and heel/toe landmarks in reconstructed world space. Combine ground-relative height, horizontal and vertical speed, hysteresis, minimum duration and merge-gap limits. Specify thresholds in physical units, scale to rig where appropriate and expose all detector settings.
- [x] Detect left/right touchdown, flat support, toe-off, double support, flight and equivalent-foot cycle length. Measure stride from trajectory between matching contacts. Support irregular timing, multiple cycles, asymmetric motion and intervals crossing time zero.
- [x] Store marker ID, time, normalized time, bone, side, confidence and provenance. Accept authored edits and a sidecar override. In-place clips lacking reliable speed or scale require supplied stride or explicit non-distance playback. Do not generate locomotion markers for unrelated actions.

**Accept**

- [x] Against independently labeled walking, running, backward, shuffle and jump fixtures, contact edges are within two source frames, measured stride within 2%, and side order correct. Flight has zero loaded feet. Double support has two.
- [x] Low-confidence, sliding and stationary clips are flagged. An explicit override wins, survives rebuild and is visible in the report. Rotating the cycle start does not swap the stance foot.

**Evidence** — annotated plots, per-event time errors and a before/after override diff.

<a id="sl-015"></a>

### SL-015 · Compress keyframes with measured error limits

> **[Local follow-up](docs/verification/P0.md#reopened-work)** · Codec 2 lease and error checks passed. The native comparison measures 90 frame pairs. Playback review remains open.

**Requires** SL-006, SL-013, SL-014. **Files** `lib/src/import/compress*`, `lib/src/animation/decode*`, `benchmarks/compression/`.

Reduce storage and decode work without sacrificing hands, feet, root trajectories or event timing.

**Work**

- [x] Provide lossless and bounded-loss profiles. Remove constant channels and redundant interior keys. Implement quantized translation, scale and quaternion encodings with per-track bounds. Preserve exact marker times and mandatory extrema, contact boundaries and loop endpoints.
- [x] Reconstruct and evaluate the full hierarchy at source times and between keys. Test end effectors and long lever arms. Increase precision or retain original keys where the budget fails. Never trade root accumulation or visible foot sliding for a size target.
- [x] Decode directly into the caller's pose slots. Keep seek cost bounded. Record original bytes, output bytes, retained keys, codec, worst bone/time, peak and RMS errors and decode cost.

**Accept**

- [x] On the reference corpus, maximum world-space error ≤3 mm at wrists, feet and head, ≤5 mm elsewhere, local angular error ≤0.5°, scale error ≤0.001 and root error ≤1 mm per cycle. Marker sequence and timing remain exact.
- [x] A redundant linear track loses at least 80% of interior keys. A difficult high-frequency track automatically uses higher precision or lossless storage. Compare actual sizes and cold/warm sample costs on the same data.

**Evidence** — raw per-clip error table, slow-motion comparisons and reproducible codec benchmark.

<a id="sl-016"></a>

### SL-016 · Validate batch import, caching and delivery

> **[Local follow-up](docs/verification/P0.md#reopened-work)** · Stopped rig replacement, failed prune rollback, the 500-entry batch and native GLB and FBX readbacks passed locally. Hosted and playback evidence remain open.

**Requires** SL-007, SL-008, SL-009–015. **Files** `bin/import.dart`, `test/import/e2e/`, `doc/import.md`.

Prove the authoring pipeline works as a single supported product from a new checkout.

**Work**

- [x] Cache by source contents, referenced files, rig, converter versions, settings and sidecar hashes. Invalidate affected dependencies only. Publish manifest last. Handle rename, removal, replacement, cancellation and recovery of interrupted staging without deleting unrelated files.
- [x] Provide sample configs for a skinned Mixamo base plus motion folder, multi-take GLB, external glTF and BVH. Include export instructions for skin versus animation-only files, original versus in-place travel, FPS, namespaces, overrides and troubleshooting.
- [x] Build an end-to-end fixture from one skinned model and individually named motions. Load it using the public library and renderer adapter. Add one clip without editing Dart source or re-exporting the mesh.

**Accept**

- [x] Unchanged reimport does no conversion work. Changing a single clip regenerates only that clip and metadata that depends on it. A rest-rig change invalidates all dependent payloads. Interrupted import still leaves a usable prior library.
- [x] A cold run from the documented command, including an animation-only FBX, plays on the target rig. A 500-entry batch produces 500 distinct addressable IDs without copying the character. Verify standalone use outside the repository working directory.

**Evidence** — cold/warm transcripts, directory byte inventory, manifest diff, rendered action selection and failure recovery log.


## Epic C · User-defined graphs · P0

<a id="sl-017"></a>

### SL-017 · Define typed inputs, triggers and serializable conditions

> **[Review](docs/verification/SL-017.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-002. **Files** `lib/src/graph/parameters*`, `lib/src/graph/conditions*`, `test/graph/parameters*`.

Give gameplay code a predictable way to control state without making the graph poll the game or depend on a particular controller.

**Work**

- [x] Define float, integer, boolean, enum, vector, transform/target and one-shot trigger parameter descriptors. Require unique keys, typed defaults, explicit bounds and an authored clamp-or-error policy. Resolve to typed handles once. Offer name-based setters outside the hot path.
- [x] Add buffered writes and a read-only step snapshot. Conditions support comparisons, all/any/not groups, enum equality, time in state, normalized time, remaining seconds, marker crossing, grounded and velocity values through declared inputs. Expose rising/falling edges and hysteresis.
- [x] A trigger is consumed only by the selected transition or action, never by evaluating a guard. Default expiry is the end of one eligible simulation step. Support explicitly buffered triggers with a finite lifetime. Define behavior on pause, reset and failed asset readiness.
- [x] Provide a named pure predicate registry for Dart extensions. A raw closure may be used in a Dart-only graph. Export must reject unregistered closures with the node path. No code execution from serialized input.

**Accept**

- [x] Invalid writes, missing keys, NaN, wrong enum and conflicting declarations fail with path and expected type. Two readers see the same frozen values even if user code submits a change during event dispatch.
- [x] A losing transition cannot steal a jump trigger. A held key fires once. A buffered request expires exactly once. Equivalent Dart and data-defined conditions select the same state.

**Evidence** — parameter schema, trigger timeline and validation snapshots.

<a id="sl-018"></a>

### SL-018 · Compile directed pose graphs and extension nodes

> **[Review](docs/verification/SL-018.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-004, SL-007, SL-017. **Files** `lib/src/graph/compiler*`, `lib/src/graph/nodes/`, `test/graph/compiler*`.

Compile reusable immutable plans. Permit graphs for creatures, props and action-only programs without requiring an idle state or any locomotion-specific parameter.

**Work**

- [x] Define node ID, typed input and output ports, required resources, per-instance state layout, dependencies, update/evaluate phases and reset/dispose hooks. Support nested subgraphs, explicitly shared cached poses and parallel uses of a source clip with distinct clocks.
- [x] Validate unique IDs, root output, port types, missing references, rig compatibility and ownership. Detect pose-data cycles with the complete path. State transition cycles are legal and separate from pose dependencies.
- [x] Compile topology, parameter and joint indices, slot IDs, activity scheduling, lifetimes and reusable buffer assignments. A shared node advances at most once per step. Inactive branches receive no pose samples. Define freeze, reset-on-entry and advance-time-only policies explicitly.
- [x] Allow user-defined node factories registered by versioned type ID with validation, schema, resource budget and runtime factory. Forbid a custom evaluator from mutating a bound scene or its input pose.

**Accept**

- [x] A diamond graph evaluates its shared input once. Two independent Clip nodes referencing the same take produce distinct times. Reuse an inactive output buffer without corrupting either live branch.
- [x] Compile a user-defined procedural tail node and a graph with no humanoid or gait nodes. Reject recursive subgraphs, invalid ports and unknown extension versions before playback. Execution counters prove no tree walk or string resolution is required per bone.

**Evidence** — annotated compiled plan, scratch lifetimes, activity trace and invalid graph tests.

<a id="sl-019"></a>

### SL-019 · Implement deterministic instances and frame scheduling

> **[Review](docs/verification/SL-019.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-008, SL-018. **Files** `lib/src/graph/instance*`, `test/graph/scheduler*`.

Separate simulation from rendering. A host should be able to advance physics several times and present a single frame.

**Work**

- [x] Implement `AnimationInstance` with explicit `step`, `apply`, `reset`, `seek`, `pause`, `resume`, `dispose` and a documented simple `update` convenience wrapper. Define fixed-step accumulation and interpolation alpha. The wrapper must use the same path.
- [x] Expose phased motion proposal and resolution for a host collision callback. Reject double resolution and overlapping steps. Reuse previous/current poses and persist the last successful output across asynchronous loads. Queue callbacks after pose resolution.
- [x] On reset or teleport clear contacts, cached root deltas, event cursors, velocity history, pending transitions, warp targets and searches. Make detach and character replacement safe. Define a finite catch-up budget with observable backlog and explicit discontinuity handling.

**Accept**

- [x] Replay the same stamped inputs at 30, 60, 120 and irregular render rates for 60 simulated seconds, including a 250 ms hitch, frame omission and repeated presentation. State/marker logs agree exactly at matching simulation ticks, transforms remain within budget, and no movement occurs twice.
- [x] A zero presentation delta does not advance simulation. Invalid simulation deltas fail. Pause, seek, resume, dispose during load and immediate respawn produce no phantom motion, events or contacts.

**Evidence** — cross-schedule log comparison and a one-step lifecycle sequence diagram.

<a id="sl-020"></a>

### SL-020 · Round-trip graphs, extensions and live instance snapshots

> **[Review](docs/verification/SL-020.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-017–019. **Files** `lib/src/serialization/graph*`, `lib/src/serialization/snapshot*`, `doc/formats/graph.md`.

A game must be able to ship editable versioned graph data or author equivalent Dart nodes. Saving a game must not serialize renderer objects.

**Work**

- [x] Specify versioned JSON for graph ID, parameters, nodes, typed edges, state hierarchies, transitions, blend samples, markers, masks, slots, actions, root policy, procedural settings and extension IDs. Each later story must extend the schema, round-trip fixture and migration tests for its new features.
- [x] Separate immutable graph definition from an instance checkpoint. Checkpoint stable IDs, graph/rig/library fingerprints, step number, parameters, queued triggers, playback times, transitions, sync leaders, history required by smoothing and the event watermark. Include runtime state introduced later.
- [x] Validate before allocation and before swapping a live graph. Restore atomically after resources are available. Support compatible edits by stable IDs and an explicit full reset for incompatible edits. Reject unsupported versions and unknown required fields. Register migrations as pure transformations.

**Accept**

- [x] Dart → JSON → compiled instance produces the same sampled poses, events and active node IDs as the original. Canonical serialization is stable. Changing only declaration order cannot change priority unless explicitly defined as a tie-break.
- [x] Restore halfway through a transition and compare the next 240 steps with uninterrupted playback. Invalid restore leaves the previous instance usable. Live replacement of a malformed graph reports field-level errors and preserves the last good graph.

**Evidence** — schema, canonical fixtures, migration failure examples and replay comparison.

<a id="sl-021"></a>

### SL-021 · Implement clip players and general blend primitives

> **[Review](docs/verification/SL-021.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-005, SL-018–020. **Files** `lib/src/graph/nodes/clip*`, `lib/src/graph/nodes/blend*`, `test/graph/blends*`.

Provide the vocabulary needed for simple action playback and for complex nested graphs.

**Work**

- [x] Implement looping, one-shot, held-last, timed range, seekable, reversed and rate-controlled Clip nodes. Expose normalized time, loop count, completion, sync markers and curves. Support parameter-driven rate and explicit starting phase.
- [x] Implement weighted multi-input Blend, BlendByBool and BlendByEnum with per-branch fade durations, custom easing, fallback branch and inactive clock policy. Normalize contributions per authored channel. Specify reference contribution for missing tracks and a deterministic zero-weight rule.
- [x] Interpolate positions and scales consistently. For weighted quaternion blends, align hemispheres to a stable reference and normalize. Skip exact-zero branches before sampling. Separate time advancement from selecting event authority.

**Accept**

- [x] Validate 0%, 25%, 50%, 100%, unequal weight sums, sparse tracks, all-zero weights and q versus −q against independent results. A disjoint upper-body track cannot attenuate an unrelated lower-body track.
- [x] Toggle twice during a blend and switch enum values repeatedly. Observed transforms remain continuous and a one-shot completion is emitted once. A late load cannot replace a newer selection.

**Evidence** — numeric blend table, branch weights and independent cursor trace.

<a id="sl-022"></a>

### SL-022 · Implement state machines and precise transition timing

> **[Review](docs/verification/SL-022.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-017, SL-019–021. **Files** `lib/src/state_machine/`, `test/state_machine/basic*`.

States output arbitrary subgraphs. Transition rules are authored data, never a hardcoded switch over gameplay names.

**Work**

- [x] Implement entry state, named states, terminal states, explicit transitions, entry/update/exit notifications and restart versus resume on re-entry. Resolve a higher numeric priority first and stable transition ID second. Evaluate guards against one snapshot.
- [x] Support unconditional edges, condition groups, trigger gates, minimum residence, exit-time crossing, remaining-time gates, destination offsets, normalized phase preservation, fade duration, curves and zero-time cuts. Handle exact endpoints and gates crossed inside a large step. Advance remaining time in the destination.
- [x] During a crossfade, keep required source and destination clocks live. Define ownership of root delta and events. Reject zero-time cycles or stop with an explicit bounded-transition error and a trace of visited states.

**Accept**

- [x] A data-only graph implements grounded → jump → fall → land → grounded, including stepping off a ledge, held jump, early ground contact and an interrupted landing. A second non-character graph implements closed → opening → open → closing with the same evaluator.
- [x] Repeat at different tick partitions. Entry/exit events fire once, crossing an exit gate cannot miss it, equal-priority ties are deterministic and continuous transitions preserve the outgoing pose at their start.

**Evidence** — state tables, guard decisions and timed output traces for both graphs.

<a id="sl-023"></a>

### SL-023 · Support nesting, global transitions and interruptions

> **[Review](docs/verification/SL-023.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-022. **Files** `lib/src/state_machine/hierarchy*`, `test/state_machine/interrupt*`.

Handle a fast change of intent without resetting the actor to an unrelated animation frame.

**Work**

- [x] Allow compound states with local submachines, explicit entry/exit routes, shallow/deep history, subgraph reuse and local or ancestor-scoped any-state transitions. Define inner-to-outer resolution with explicit priority overrides.
- [x] Specify interruption policies for locked, source, destination and either side of a transition. A higher-priority forced transition may interrupt a normal one. Support self-transition opt-in, cooldowns and queued requests with expiry. Reject accidental recursive self-entry.
- [x] Capture the actual composed outgoing pose and velocity at interruption, retain only necessary history and release abandoned clip leases and events. Define exit order from leaf to common ancestor and entry order down to the new leaf.

**Accept**

- [x] Interrupt walk → run at 35% with stop, then hit reaction, then recovery. No visible bind frame, ghost marker, duplicate callback or leaked source. First sample after a continuous interruption equals the held pose within math tolerance.
- [x] Parent-level fall interrupts nested crouch/aim, then returns according to authored history. Repeated interruption stress keeps live source and buffer counts bounded. Conflicting eligible conditions report the winning rule.

**Evidence** — hierarchy trace, interruption frames and lease high-water marks.

<a id="sl-024"></a>

### SL-024 · Preserve velocity with inertial transitions

> **[Review](docs/verification/SL-024.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-004, SL-019, SL-023. **Files** `lib/src/graph/inertial*`, `test/graph/inertial*`.

Support a transition style that can stop sampling the outgoing clip while preserving motion continuity.

**Work**

- [x] Use consecutive fixed-step poses and valid timestamps to estimate translation, angular and scale velocity. Compute outgoing-minus-incoming offsets and velocity deltas in consistent local frames. Use shortest quaternion log/exp coordinates for rotation.
- [x] Implement a finite-duration decay meeting start offset and velocity and ending with zero offset and zero velocity. Support per-bone masks, durations and a bounded overshoot policy. Handle negligible rotation, near π, zero duration and unavailable history.
- [x] Rebase from current inertial output during re-interruption. Reset history at teleports or explicit cuts. Do not double-integrate extracted root displacement or prolong old event production.

**Accept**

- [x] For an unconstrained analytic fixture the initial pose is continuous, initial velocity agrees within 1% or 0.01 m/s and 0.02 rad/s at near-zero speeds, and the final pose/velocity match the destination. Compare measured derivatives with the analytic curve.
- [x] Demonstrate fast run → stop, turn reversal, interrupted action and history reset. After capture, former source sample count is zero unless separately active. No NaN or full-turn spin.

**Evidence** — per-joint displacement/velocity graphs and side-by-side linear versus inertial playback.

<a id="sl-025"></a>

### SL-025 · Implement 1D blend spaces

> **[Review](docs/verification/SL-025.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-021. **Files** `lib/src/blend_spaces/one_dimensional*`, `test/blend_spaces/one_dimensional*`.

Define arbitrary parameter positions, including uneven spacing, different playback scales and optional filtered input.

**Work**

- [x] Validate finite unique positions and nonempty sets. Pre-sort once. Resolve adjacent samples, exact hits, one-sample constants and explicit clamp or wrap policy. Support input smoothing with a time constant and reset behavior.
- [x] Provide per-sample playback scale, optional authored axis-to-speed mapping, group membership and weighted stride metadata. Retain the same node contract for speed, aiming pitch, fatigue or other inputs.
- [x] Expose raw and filtered values, active indices, normalized weights and sample times to the debugger.

**Accept**

- [x] For positions 0, 1.5, 3, 5 and 8, input 2.25 contributes exactly half from 1.5 and 3. Boundary and out-of-range behavior match policy. No other clips are sampled. A descending input sweep has no discontinuities.
- [x] Changing speed at runtime does not recreate players. Filtered results agree at matched simulation times. Unknown axes, repeated coordinates and invalid rates fail compilation.

**Evidence** — parameter sweep CSV and active-sample counts.

<a id="sl-026"></a>

### SL-026 · Implement triangulated 2D and directional blend spaces

> **[Review](docs/verification/SL-026.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-021, SL-025. **Files** `lib/src/blend_spaces/two_dimensional*`, `test/blend_spaces/two_dimensional*`.

Allow the designer to place samples freely. A regular grid or nearest-neighbor switch is insufficient.

**Work**

- [x] Precompute Delaunay triangulation for distinct samples with stable tie-breaking for cocircular sets. Cache adjacency and the last triangle. Evaluate barycentric weights, handle exact vertices and shared edges and project outside points to the nearest convex-hull segment.
- [x] Define one-point, two-point and collinear behavior by projection onto the valid subspace. Reject duplicates and nonfinite inputs. Handle nearly degenerate triangles with scale-aware tolerances. Never divide by an unvalidated area.
- [x] Support local lateral/forward velocity axes and speed/heading axes. Wrap periodic headings with seam-adjacent samples referring to the original players. Merge weights for duplicate periodic representations. Filter angles over the shortest arc and retain stable idle at zero velocity.

**Accept**

- [x] Verify vertex, midpoint, centroid, irregular grid, outside hull, collinear and tie cases against independent geometric references. Nonnegative weights sum to one. At most three contributors per ordinary query. Triangle crossings are continuous.
- [x] Complete a 360° sweep with eight walking directions, idle and several running speeds while facing stays fixed. Compare +179.9° and −179.9° near the seam. No duplicate samples, reversed lateral motion or snap. A newly added ninth non-grid sample participates without runtime edits.

**Evidence** — triangulation dump, weights along two crossing paths and rendered directional sweep.

<a id="sl-027"></a>

### SL-027 · Synchronize phases, markers and planted feet

> **[Review](docs/verification/SL-027.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-014, SL-021, SL-025, SL-026. **Files** `lib/src/animation/sync*`, `test/animation/sync*`.

Blend clips with different lengths, capture offsets, playback rates and stance ratios without changing the leading foot.

**Work**

- [x] Define SyncGroup with leader/follower eligibility, preferred leader priority, stable tie-breaks and hysteresis. Map the leader's ordered marker interval and local fraction into each follower's corresponding interval, including across wrap and left/right asymmetry.
- [x] Support distance-driven gait using actual displacement divided by effective stride, and time-driven groups using weighted duration. Preserve phase on leadership changes. Respect rate multipliers without accumulating drift. Define reverse mapping and independent upper-body groups.
- [x] Produce per-effector contact strengths and support flags. Supply an explicit normalized-time fallback for incomplete markers with a diagnostic. Incompatible marker orders must never silently swap feet. Only one authority emits a shared contact per crossing.

**Accept**

- [x] Blend a 1.77 m walk with a 2.79 m run beginning on opposite source frames. Markers align within one fixed step after rephasing. Ten speed ramps and leadership flips never repeat or skip a physical step. Verify genuine double-support and zero-support phases.
- [x] A perfectly blocked walk advances no distance-driven cycle. At low speed, adjust effective stride continuously within authored bounds. A time-driven breathing group still advances. Reset into mid-cycle emits no synthetic touchdown.

**Evidence** — unwrapped phases, leader history, contact strengths and emitted marker IDs over at least 100 gait cycles.

<a id="sl-028"></a>

### SL-028 · Deliver a configurable locomotion graph and retain the legacy mixer

> **[Review](docs/verification/SL-028.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-022–027. **Files** `lib/src/controllers/locomotion_graph*`, `lib/src/legacy/`, `example/assets/graphs/`, `test/legacy/`.

Use public nodes to build a complete example. A prebuilt recipe must not restrict other graphs.

**Work**

- [x] Supply configurable idle, walk, jog, run, sprint, crouch, eight-way strafing, start, stop, acceleration, deceleration, left/right turns in place, moving pivots, 180° reversal, jump anticipation, takeoff, rise, apex, fall and light/heavy landing. Use actual motion clips for starts/stops, pivots, turns and jumps. Include transitions into movement during recovery.
- [x] Expose velocity-facing and independent aim-facing modes. Compute heading-relative inputs from actual movement, grounded, vertical speed, turn rate, acceleration and requested stance. Author separate stationary and moving jump choices. Preserve turn direction on the ±π boundary. Do not use a time-only landing detector.
- [x] Keep existing Gait and LocomotionMixer behavior available and separately tested. Preserve validation, `phase`, `planted`, `advance`, `apply`, `reset`, default speeds and current argument semantics. Do not require old clients to reimport assets. Document migration and distinguish legacy limitations from graph capabilities.

**Accept**

- [x] An unchanged copy of the documented legacy consumer compiles and matches SL-001. The new example uses only public graph APIs. A designer adds swimming and a sixth speed sample using data and assets alone.
- [x] Show start from rest on either foot, slow analog motion, stop at a wall, crouched strafe, turn in place, diagonal sprint, sprint jump, ledge drop, landing into a turn and rapid reversal. A full input trace reproduces without scene or weather dependencies.

**Evidence** — runnable Dart and JSON examples, clip provenance, legacy comparison and scripted sequence video.

<a id="sl-029"></a>

### SL-029 · Gate P0 with a clean consumer and adversarial library

> **[Blocked](docs/verification/SL-029.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-001–028. **Files** `test/consumer/`, `integration_test/graph*`, `docs/verification/P0.md`.

Prove import → library → graph → model works with independent source assets, unknown graph layouts and repeatable timing.

**Work**

- [x] Build a new consuming Flutter app from a temporary directory. Resolve from the package under test, import a base and separate takes, load a serialized graph and run signed movement, jump and arbitrary prop sequences. Add a second graph without touching engine source.
- [x] Run minimum and resolved dependency tests, clean offline asset playback, desktop rendering and a web build. Record unsupported environments explicitly. Compare active counts on 5 and 500 registered clips with the same three active.

**Accept**

- [ ] All A–C cases pass. A malformed graph or missing required take fails with the exact ID before corrupting an existing instance. The visible character never resets to bind pose during a valid transition. No package runtime code references Lightveil assets or specific example names.
- [ ] New graph branch, source addition, custom node, replay, animation-only import and real GPU skinning are shown in one reproducible run. Every P0 issue has evidence. A handful of embedded clips is insufficient.

**Evidence** — gate report indexing the 28 story records, commands, builds, videos and negative cases.


## Epic D · Gameplay composition · P1

<a id="sl-030"></a>

### SL-030 · Dispatch motion events and timed windows exactly once

> **[Review](docs/verification/SL-030.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-029. **Files** `lib/src/events/`, `test/events/`.

Let gameplay react to clip, graph, sync and montage events without depending on frame rate, a particular renderer or animation name.

**Work**

- [x] Define immutable MotionEvent records with instance ID, graph node, clip/action ID, marker ID, phase, direction, unwrapped cycle, simulation stamp, typed payload, optional semantic bone and optional world transform. Support absolute-second and normalized authoring, point events, begin/update/end windows and cancellation reasons.
- [x] Enumerate all crossings including skipped intervals, phase remaps, reverse and repeated loops. Sort by crossing time, explicit priority and stable ID. Deduplicate only events explicitly sharing authority. Independent simultaneous left/right contacts must survive.
- [x] Add contribution thresholds, sync-leader authority, montage and interruption policies. Propagate authority through masks on the relevant bone. Resolve requested transforms from the final post-IK pose at the event's simulation step. Define quiet seeks by default and an explicit crossed-event replay mode.
- [x] Queue delivery until the step is complete. Listener writes affect the next step. Manage subscriptions, cancellation, pause, replay watermarks and dispose. No lingering window after cancellation, state exit or graph replacement.

**Accept**

- [x] A test crossing three loops in one update yields the independently enumerated IDs and order forward and backward. Markers at zero and end, a wrapped interval, paused reapplication, a seek and restored snapshot all obey the boundary contract.
- [x] Walk/run blends yield one left and one right impact per complete stride. A mid-action cancellation closes a window exactly once. A callback requesting another action cannot mutate the current traversal or lose the next action.

**Evidence** — expected versus emitted event stream, handler lifecycle and final effector positions.

<a id="sl-031"></a>

### SL-031 · Implement weighted bone masks and layered poses

> **[Review](docs/verification/SL-031.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-029, SL-030. **Files** `lib/src/skeleton/bone_mask*`, `lib/src/graph/nodes/layered*`, `test/graph/layers*`.

Support independent body regions, arbitrary branches and overlapping influences with deterministic composition.

**Work**

- [x] Build masks from joint paths, explicit weighted lists, semantic chains, subtree depth and feathering. Implement invert, union, intersection, exclusion and authored gradients. Resolve once against a rig fingerprint and reject ambiguous paths.
- [x] Implement LayeredBlend over a base and ordered PoseLayers. Specify blend order, mask × layer weight, missing-channel policy and local versus component-space rotation blending. Preserve unselected local transforms. Recompute affected descendants correctly. A masked parent can still move a descendant in world space.
- [x] Give layers independent state machines, timelines, sync groups and event filters. Default nonbase layers to no root ownership. Exclude inactive layers before sampling. Trace final effective per-bone contributions.

**Accept**

- [x] While a character runs, an upper-body action changes spine, arms and hands. Local hips and lower-limb transforms, contact order and trajectory agree with the base-only run. A head override affects only its mask in local space.
- [x] Verify numeric 0, 0.25, 0.5 and 1 influence, two overlapping feathered layers, reversed layer order, missing channels, partial chains and two incompatible rig fingerprints. Distinguish local and component rotation results with a rotated parent.

**Evidence** — per-bone contribution matrix, local/world comparisons and layered motion capture.

<a id="sl-032"></a>

### SL-032 · Implement additive animation and aim offsets

> **[Review](docs/verification/SL-032.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-031. **Files** `lib/src/animation/additive*`, `lib/src/graph/nodes/additive*`, `test/animation/additive*`.

Allow motion deltas such as breathing, recoil, aim and reactions to combine with changing locomotion.

**Work**

- [x] Support additive sources authored against rest, a chosen frame, a separate reference clip at matched phase or precomputed deltas. Validate compatible rig, reference coverage and scale. Define translation differences, rotation deltas and scale ratios. Reject singular references.
- [x] Support local and mesh/component-space rotation deltas. Document multiplication order and use a consistent hemisphere. Apply weighted deltas from identity and compose in authored order. Reconstruct parent-local transforms once after component operations.
- [x] Combine masks, curves, BlendSpace2D and additive pose layers. Provide authored pitch/yaw offsets with clamped limits. Default additive motion to no displacement or duplicate gameplay events. Expose a distinct opt-in for additive events.

**Accept**

- [x] Weight zero returns the base exactly. Weight one on the reference reconstructs the source. q and −q, nonuniform rest scale, a 90° rotated parent and two overlapping rotations match independent expected transforms.
- [x] Breathing, a short reaction, aiming and a running cycle coexist. After the reaction fades, the result matches uninterrupted breathing plus aim and running at the same time. Repeated loops accumulate no drift.

**Evidence** — additive reconstruction and drift table, ordered layer trace and short capture.

<a id="sl-033"></a>

### SL-033 · Author montages with sections, branching and notify windows

> **[Review](docs/verification/SL-033.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-030, SL-031. **Files** `lib/src/montage/definition*`, `lib/src/montage/player*`, `test/montage/sections*`.

Play structured actions without multiplying the number of base locomotion states.

**Work**

- [x] Define immutable Montage assets with named tracks, contiguous or explicitly separated timed clip ranges, offsets, rates, loop counts, blend-in/out profiles, sections and default/conditional next links. Validate referenced clips, windows and branch targets at compile time.
- [x] Support intro → repeatable body → outro, explicit jump to section, set-next-section, pause/resume, early release, completion and time remaining. Preserve substep remainder across section and clip boundaries. Declare a finite evaluation limit for malformed instant branch cycles.
- [x] Support montage-local markers and inherited clip events with explicit suppression and deduplication. Replace pending links only at defined boundaries. Document section jumps, event windows and root extraction across discontinuities.

**Accept**

- [x] Demonstrate reach → hold for three loops → release with a conditional alternative outro. Exact marker count, branch order and timing match at 30, 60 and irregular presentation rates. One overshooting step can finish several short sections.
- [x] Invalid section names, unbounded zero-time cycles, missing tracks and invalid range order fail with asset paths. A forced section change does not emit skipped events or synthesize the gap as root travel.

**Evidence** — montage JSON, branch timeline and frame-level marker assertions.

<a id="sl-034"></a>

### SL-034 · Add named slots, action handles and priority arbitration

> **[Review](docs/verification/SL-034.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-032, SL-033. **Files** `lib/src/montage/slots*`, `lib/src/graph/nodes/slot*`, `test/montage/arbitration*`.

Provide gameplay with a stable imperative action API while keeping pose placement in the graph.

**Work**

- [x] Implement AnimationSlot with passthrough input. Add `playMontage` returning an instance-scoped action handle with status, progress, section, queue/stop/cancel, priority, optional playback rate, interruptibility, masks and blend durations. Support named slot groups and simultaneous independent groups.
- [x] Define arbitration for higher priority, stable equal-priority ties, lower-priority queue/reject, bounded queue expiry, exclusive full-body requests, buffered release and interruption during blend-out. A handle cannot affect a later action reusing the same slot.
- [x] Preserve the current outgoing pose during replacement. Emit start, blend-out, interrupted, rejected, cancelled and completed outcomes with one terminal result per handle. On failure release leases, root authority, windows and affected constraints.

**Accept**

- [x] While running, play a wave and facial/head action in different groups, reject a lower-priority conflict, replace the wave with a hit, then interrupt both with an exclusive full-body action. Confirm request results, event order and bounded active counts.
- [x] Returning from an action resumes the continuously advanced base pose. Stopping a vanished handle is safe. Unbound slot, missing motion, disposal, late load and callback reentrancy have explicit tested outcomes.

**Evidence** — arbitration truth table, per-frame slot trace, action result counts and playback clip.

<a id="sl-035"></a>

### SL-035 · Prove gameplay composition without combinatorial clips

> **[Review](docs/verification/SL-035.md)** · See the record for the implemented paths, local results and pending checks.

**Requires** SL-030–034. **Files** `example/lib/scenarios/actions*`, `example/assets/graphs/`, `integration_test/actions*`.

Deliver a reusable example of multi-layer gameplay independent of the outdoor environment application.

**Work**

- [x] Use a directional locomotion base, upper-body carry or wave, additive breathing, aimed head, reaction and a named full-body interaction. Drive different combinations from the same sources. Add foot-down, hand-contact, landing and action-window consumers using the public event API.
- [x] Display the current action, blend, event IDs and resolved effect point. Draw a transient footprint or contact marker and change a prop's state on hand contact. Keep game behavior outside the runtime.
- [x] Include scripted and interactive paths. Serialize and restore in the middle of an overlay and an action loop. Include a cancellation before hand contact and an interrupted return to gait.

**Accept**

- [x] The event-driven prop activates once on actual contact, never on a cancelled reach. The same action asset works at rest, walking and running without action-specific locomotion takes. Motion graphs remain independent of example-specific types.
- [x] Compare restored versus uninterrupted phases, event IDs, action result and poses. Repeat on a second compatible model with no graph edits besides binding.

**Evidence** — graph files, input script, event recording and real renderer playback.

## Epic E · Character and world interaction · P1

<a id="sl-036"></a>

### SL-036 · Provide semantic rig profiles and explicit custom mapping

> **[Review](docs/verification/SL-036.md)** · Independent UE4 and VRM exports, additional exporter variants and anatomical overlays remain open.

**Requires** SL-012, SL-029. **Files** `lib/src/skeleton/humanoid*`, `lib/src/skeleton/profiles/`, `test/retargeting/profiles*`.

Identify segments by anatomical meaning without imposing one file naming pattern on every character.

**Work**

- [x] Supply distinct mapping profiles for Mixamo, UE4 mannequin, UE5 mannequin, Blender Rigify deform skeletons and VRM humanoid metadata. Support custom humanoid definitions and generic non-humanoid chain maps. Version profile data and identify tested variants. Profiles are mappings, not bundled proprietary meshes.
- [x] Resolve pelvis, spine chain, shoulders, neck, head, upper/lower limbs, ankle, toe, wrists, optional fingers, twists and auxiliary bones. Define functional requirements per capability. Missing fingers cannot block walking. Missing lower leg must block affected leg IK.
- [x] Support T/A reference pose calibration, differing forward axes, namespace handling, semantic left/right, optional helpers, multiple roots and virtual end effectors. Validate topology and scale. Emit mapping confidence and suggested manual patches in the CLI.
- [ ] Provide standalone fixtures for every profile with measured hierarchies, axes and characteristic twists or intermediates. Use permitted local rigs to check real exporter behavior. Record exporter/version coverage and unsupported variants honestly.

**Accept**

- [ ] Every profile resolves the expected side, joint roles, chains and rest landmarks in a topology-specific fixture. Mapping just a renamed Mixamo skeleton five times is insufficient. Verify against an independently exported representative rig per supported family.
- [x] A duplicate alias, skipped required parent, swapped hand and missing twist helper produce the documented error or warning. Custom mapping resolves a previously ambiguous case. Generic tail animation succeeds without humanoid validation.

**Evidence** — capability matrix, source provenance, path maps, calibrated skeleton overlays and error reports.

<a id="sl-037"></a>

### SL-037 · Retarget captures across rigs and body proportions

> **[Review](docs/verification/SL-037.md)** · Independent wrist roll and contact continuity on real capture pairs and parallel source and target playback are pending.

**Requires** SL-011, SL-036. **Files** `lib/src/retargeting/`, `lib/src/import/retarget*`, `test/retargeting/`.

Share animation data without copying source limb lengths or applying a foreign bind pose to the target.

**Work**

- [x] Compile a source → target remap with calibrated rest frames and per-chain scale. Transfer rotation deltas in matching bases. Preserve target segment offsets. Distribute twist and spine motion by configured weights. Define unmatched-joint behavior and maintain the original transforms of unsupported accessories.
- [x] Retarget root travel and pelvis height deliberately. Support preserve-world-distance and proportional-stride policies. Correct planted endpoints and hand anchors with constrained chain solving. Implement shared chain math here and reuse it in SL-040. Retarget side labels, contact markers, masks and root metadata consistently.
- [x] Provide offline bake and reusable runtime evaluation. Cache immutable remap data by both fingerprints and calibration settings. Share conversion math across paths. Report unsolvable or unreachable targets and expose the residual.

**Accept**

- [ ] Map walking, running, a turn, reach and jump between T-pose and A-pose humanoids with at least 20% leg-length difference, different spine counts and extra twists. Include BVH source and a non-Mixamo destination. No side inversion, wrist roll discontinuity or bone-length drift above 0.1%.
- [x] On reachable contacts, ankle drift ≤2 cm and hand residual ≤2 cm on the defined fixtures. Offline and runtime target poses agree within 2 mm and 0.5° before lossy encoding. Test both root policies, unreachable targets and a missing optional chain.

**Evidence** — parallel source/target renders, calibration files, per-chain measurements and offline/runtime residuals.

<a id="sl-038"></a>

### SL-038 · Integrate displacement exactly once through host collision

> **[Review](docs/verification/SL-038.md)** · The interval-level numerical tests use synthetic roots. A perspective trajectory comparison across a montage-to-vault ownership transfer remains to review.

**Requires** SL-013, SL-019, SL-027, SL-034, SL-037. **Files** `lib/src/root_motion/`, `test/root_motion/`.

Make root authority explicit across locomotion, montages, turns and jumps.

**Work**

- [x] Implement host-driven in-place, extracted-and-returned and controller-consumed movement policies. Select horizontal, vertical and yaw components separately. Allow animation-owned vault height and physics-owned jump height. Define local-to-world delta composition under arbitrary starting yaw.
- [x] Integrate between unwrapped times, including reverse, multiple loops, section changes and marker-aligned rate changes. Blend incremental displacements in a common frame. Avoid interpolating absolute roots from unrelated takes. Authoritative montage slots can override only declared components.
- [x] Submit a proposed RootMotionDelta with a unique step token. Host returns consumed displacement, facing and ground state. Reconcile animation phase, blocked progress, stride and contacts with the consumed motion. Define explicit behavior for rejected, partial and late results, teleport and seek.

**Accept**

- [x] Run straight, turning, looping and reversed clips at four headings. Compare world endpoint to independent composed deltas within 1 cm and 0.5° after ten cycles. In-place playback adds no extra travel. A 50% blocked trajectory moves exactly the accepted distance.
- [ ] A wall cannot be bypassed by root motion, montage or landing. Switching from velocity locomotion to an authored interaction and back creates no teleport, duplicate yaw, airborne double height, queued catch-up or phantom footstep.

**Evidence** — proposed/accepted trajectory overlays, displacement ledger and authority-transition tests.

<a id="sl-039"></a>

### SL-039 · Build an input-independent character controller

> **[Review](docs/verification/SL-039.md)** · The independent motor replay matches the built-in motor. Pointer capture and focus changes still need live UI review.

**Requires** SL-028, SL-038. **Files** `lib/src/controllers/`, `example/lib/input/`, `test/controllers/`.

Provide an optional complete motor and a documented adapter for hosts that already own movement. Keep input devices outside the animation framework.

**Work**

- [x] Define move vector, look direction, jump edge, sprint, crouch, aim, desired turn and movement mode inputs. Normalize analog magnitudes and diagonal movement. Support camera-relative and actor-relative input, independent aim, orientation-to-velocity, acceleration, braking, turn limits and air control.
- [x] Implement configurable gravity, launch windup, vertical launch, ledge fall, ground snap, slope limit, step height, ceiling check, jump buffering, coyote time, landing severity and crouch clearance. Held input cannot repeatedly jump. Keep speed selection, aim and transitions frame-rate independent.
- [x] Define a collision interface with swept capsule or equivalent continuous shape query, slide result, ground normal, clearance and moving platform transforms. Supply a working reference environment with walls, ramps, stairs, low ceiling, ledge and translating platform. Avoid point-only tests and tunneling.
- [x] Expose actual signed local velocity, heading error, vertical velocity, grounded state, acceleration and collision results to the graph. Include a device adapter in the example with keyboard, pointer and normalized analog inputs, focus loss and toggle/reset behavior.

**Accept**

- [x] At camera yaw 0°, 90°, 180° and 270°, forward/right match the camera basis. Diagonal maximum speed equals cardinal speed. Strafe preserves aim. Reversal decelerates and turns without snapping through the long arc.
- [ ] Demonstrate blocked sprint, slide, low step, rejected high step, nonwalkable slope, blocked stand, held jump, late jump, ledge fall, jump into ceiling, moving platform and reset. No repeated jumps, stale keys or charge through a thin wall. A host-supplied motor can drive the same graph with no built-in movement applied.

**Evidence** — scripted input replay, collision truth table, velocity/pose overlay and deterministic endpoint comparison.

<a id="sl-040"></a>

### SL-040 · Provide a procedural pose stage and reusable constraints

> **[Review](docs/verification/SL-040.md)** · Moving targets, rotated and scaled parent and release are exercised in joint space. A simultaneous walking and reaching visual review is pending.

**Requires** SL-031, SL-037. **Files** `lib/src/ik/`, `lib/src/graph/nodes/procedural*`, `test/ik/`.

Support custom code-driven animation after graph composition while keeping rigs reusable.

**Work**

- [x] Define ProceduralPose context exposing typed joint handles, pose space conversions, weighted constraints, read-only host targets and fixed-step history. Declare order, read/write dependencies, reset behavior and diagnostic reporting. Reject cycles and illegal scene writes.
- [x] Implement analytic two-bone IK with bend pole, reach clamping, optional effector orientation and no stretching by default. Implement multi-joint chain IK with convergence tolerance, maximum iterations and joint limits. Handle collinear, singular, near-straight and unreachable targets.
- [x] Implement LookAt, distributed neck/spine aim, joint angular limits, damped target tracking and hand placement against a moving prop. Provide local, component and world-space targets. Expose missing-target, target-removal and smooth weight-release policies.

**Accept**

- [x] Reachable two-bone targets converge within 2 mm and multi-joint targets within 5 mm. Segment-length variation ≤0.1%. Unreachable targets saturate at the valid limit and report residuals. Moving through full extension cannot reverse the pole arbitrarily.
- [ ] Demonstrate looking and reaching during walking with a rotated/scaled model parent. A vanishing target fades cleanly. Implement one custom constraint in consumer code using public registration only.

**Evidence** — target-versus-effector traces, singularity tests, pose-space comparisons and procedural extension example.

<a id="sl-041"></a>

### SL-041 · Fit feet and pelvis to actual terrain and moving supports

> **[Review](docs/verification/SL-041.md)** · The reference limbs have explicit sole offsets. Separate heel and toe roll inspection and temporal review of real takes are pending.

**Requires** SL-027, SL-030, SL-039, SL-040. **Files** `lib/src/ik/foot_placement*`, `test/ik/feet*`, `integration_test/terrain*`.

Correct captured motion where the rendered ground differs from the capture floor.

**Work**

- [x] Provide a ground-query interface returning hit position, normal, surface ID, support transform, material tag and validity. Sample heel and toe with configurable sole thickness, probe origin, reach and slope constraints. Make per-foot offsets rig-specific.
- [x] Derive stance from synchronized markers, blend strength, actual support and vertical clearance. Acquire anchors once, transfer heel to toe without discontinuity, store moving-platform anchors in support coordinates and release at toe-off, overreach, lost support, teleport or jump.
- [x] Solve bounded pelvis height for both legs before leg IK. Preserve natural knee poles and foot roll, blend toward local slope within limits and limit correction velocity. Apply swing clearance as needed. Avoid snapping hips to alternating step heights.
- [x] Expose weighted foot state, final contact point, normal, support ID and impact speed through MotionEvent. Use one canonical solved pose for debug skin, host effects and contacts. Suppress unsupported and airborne impacts.

**Accept**

- [x] Run flat ground, 15° slope, uneven stairs, edge with one unsupported foot, abruptly missing probe and a translating/rotating platform. Anchored mid-stance horizontal slip relative to support ≤1.5 cm and sole penetration ≤5 mm on reachable fixtures. Report excluded transfer frames and all unreachable frames explicitly.
- [x] Foot-down events alternate on a walk, allow valid double support, and cease during jump flight. No event on teleport or first sampled idle. A marker rendered at the contact lies within 1 cm of the solved surface location.

**Evidence** — foot trajectories in support coordinates, clearance statistics by phase, event log and slow-motion side/front captures.

<a id="sl-042"></a>

### SL-042 · Warp stride and orientation during changes in intent

> **[Review](docs/verification/SL-042.md)** · The isolated sweep uses known stance periods. A complete raw versus corrected turning replay through the wall, pivot and strafe sequence remains open.

**Requires** SL-026, SL-027, SL-039, SL-041. **Files** `lib/src/motion_warping/stride*`, `test/warping/stride*`.

Retain believable cadence under analog input, turning, braking and collision-constrained travel.

**Work**

- [x] Derive nominal gait speed from stride, duration and playback rate. Compute bounded cadence and spatial stride adjustments from actual speed. Separate an authored rate limit from allowed reach. Switch gait or stop when the requested correction is impossible.
- [x] Warp swing foot targets and pelvis orientation toward desired velocity while preserving a locked stance. Distribute yaw across lower body, spine and feet according to facing mode. Handle starts, pivots, sudden reversal, side steps and backpedaling. Respect intentional sideways or backward motion.
- [x] Combine corrections in a declared order with root resolution, support locks and final IK. Smooth changes over time. Do not accumulate residual travel during a stop or apply spatial correction twice.

**Accept**

- [x] Sweep from 0.6× to 1.4× nominal speeds on a rig configured to reach that range. Measure cadence, achieved travel, foot slip and knee angles. Mid-stance slip remains within SL-041. A request outside the supported range yields the declared clamp or gait switch.
- [ ] Stop against a wall, turn ±180°, resume and strafe around a corner. No moonwalk, crossed planted legs, duplicate impacts, sudden yaw flip or burst of delayed footsteps. Compare raw and warped results under identical input.

**Evidence** — per-step cadence/stride measurements, host displacement trace, A/B motion and clamp diagnostics.

<a id="sl-043"></a>

### SL-043 · Warp interactions to world targets

> **[Review](docs/verification/SL-043.md)** · The rendered sequence includes the grip pose. A visible door prop, moving support interaction and dedicated vault capture remain open.

**Requires** SL-033, SL-034, SL-038, SL-040, SL-042. **Files** `lib/src/motion_warping/target*`, `integration_test/interaction*`.

Adapt authored displacement and reach to a specific door handle, landing point, ledge or prop rather than requiring exact spawn positions.

**Work**

- [x] Add named windows on clips and montage sections with start/end, target transform, selected axes, facing policy, easing, translation and rotation limits and optional end effector. Support fixed targets, moving targets, local sockets and explicit target snapshots.
- [x] Predict remaining authored displacement in the correct frame. Distribute residual over the remaining window and compose through collision. Constrain hand or foot endpoints after the root is resolved. Define overlap precedence, cancellation, teleport, late target, lost target and blocked-target outcomes.
- [x] Emit target-reached, limited, obstructed and cancelled results with residual error. Gameplay success requires actual tolerance at the interaction marker. Never force the final world transform through an obstacle.

**Accept**

- [x] Demonstrate opening a door from three offsets and facing angles, aligning a moving handle and landing a vault on a chosen point. Reachable end error ≤2 cm and orientation error ≤2° on the reference assets. Outside the window, the original trajectory is unchanged except for accumulated accepted placement.
- [ ] A blocked door, disappearing target and cancellation halfway through a window leave no active constraint or false success event. Repeat with a different scale and moving support.

**Evidence** — root paths before/after, contact-time error table, obstruction traces and rendered interactions.

<a id="sl-044"></a>

### SL-044 · Blend physical animation, ragdoll and recovery

> **[Review](docs/verification/SL-044.md)** · Review both get-up clips and the interrupted handoff at both speeds. The reference backend supports a horizontal collision plane.

**Requires** SL-024, SL-039–041. **Files** `lib/src/physics/`, `example/lib/scenarios/physics*`, `test/physics/`.

Support localized physical reactions and full loss of control with a smooth return to authored movement. A procedural bounce alone does not satisfy this story.

**Work**

- [x] Define a physics adapter for bodies, mass, constraints, impulses, contact queries and bone-space conversion. Provide a functioning reference backend with gravity, angular limits, collisions and a repeatable fixed step. Map selected chains to bodies and keep unmapped bones on their animated parent.
- [x] Seed bodies from two finalized poses including actor motion. Support a weighted per-chain drive toward animation, localized hit impulses, full ragdoll and explicit handoff of pelvis/root ownership. Maintain one body simulation and one presentation pose.
- [x] Detect rest and orientation, distinguish face-up and face-down, select corresponding recovery clips, check capsule clearance and align the root to the grounded pelvis. Blend out physics with pose/velocity continuity. Support blocked recovery, interruption, reset, disposal and safe input resumption.
- [x] Define contact semantics for falling, resting, recovery and renewed locomotion. A limp body contacting a surface must not emit normal gait events.

**Accept**

- [ ] An arm impact produces weighted secondary motion while walking continues. A hard fall transfers velocity into a constrained ragdoll. Demonstrate both get-up directions, a blocked get-up that waits and successful recovery after clearance. A second hit can interrupt recovery.
- [x] Across 20 repeated scripted falls, all transforms remain finite, joint lengths stay within the documented 2% constraint tolerance after settling, no persistent penetration above 1 cm on the reference plane, and no discontinuous actor teleport at recovery. Disable/detach releases all bodies.

**Evidence** — velocity handoff and constraint error logs, front/back recovery video, blocked recovery and resource counts.

<a id="sl-045"></a>

### SL-045 · Gate P1 with a complete character interaction replay

> **[Blocked](docs/verification/SL-045.md)** · Cumulative gate remains blocked by SL-029, exporter evidence and outstanding playback reviews. The material consumer is an in-memory implementation.

**Requires** SL-029–044. **Files** `integration_test/gameplay_replay*`, `docs/verification/P1.md`.

Prove composed actions, real contacts, movement modes and physical overrides work together on the public runtime.

**Work**

- [x] Script two body proportions through idle → walk → sprint → jump → landing on uneven ground → aimed strafe → layered action → interrupted hit → door interaction → fall → recovery. Include blocked travel, a teleport and a moving support.
- [x] Feed solved contact events to a lightweight mock surface consumer producing marks and ripples. Use the same public event contract a weather package could use. Keep the environment repository unmodified.
- [x] Repeat at multiple presentation rates, record a checkpoint inside an action and replay from it. Compare a host-driven controller against the built-in controller on the same recorded actual movement.

**Accept**

- [ ] Every participating system passes its own numeric gates in the combined scenario. Pose, action and contact traces align to simulation steps. No impact duplicates, one-frame rest pose, lost constraint cleanup, movement applied twice or stale ownership after respawn.
- [ ] A full-body montage never leaks through a physical override. Returning to motion restores the intended graph and gameplay control. Both skeletons run the same graph definition with only rig profiles and proportions changed.

**Evidence** — combined traces, render sequences, resource ledger and linked verification records for all P1 stories.


## Epic F · Motion matching · P2

<a id="sl-046"></a>

### SL-046 · Record pose history and predict future trajectories

**Requires** SL-045. **Files** `lib/src/motion_matching/trajectory*`, `test/motion_matching/trajectory*`.

Represent where the character has been and where the player intends to go in the same frame used by the search database.

**Work**

- [ ] Keep a fixed-capacity timestamped history of actual collision-resolved root transforms, facing, velocities, selected local joint positions and velocities, gait phase and contacts. Derive search pose features from the pre-terrain animation pose and actual movement. Keep solved contact flags separately to avoid fitting persistent IK errors.
- [ ] Predict future positions, velocities and facing by stepping a copy of the motor's acceleration, braking and turn model. Accept an external planned path. Support a read-only collision predictor and moving supports. Never move a real body during prediction.
- [ ] Configure signed sample offsets. Default to past −0.4, −0.2, present 0 and future +0.2, +0.4, +0.6 seconds. Interpolate positions and shortest-arc directions. Express every sample in the current actor-local basis with explicit velocity units. Mark unavailable history and avoid zero-vector normalization.
- [ ] Clear/reseed history after teleport, attachment change or invalid time discontinuity. Provide deterministic behavior for a stationary actor, abrupt aim change, falling and insufficient samples.

**Accept**

- [ ] Independent straight path, constant turn and braking fixtures predict within 1 cm and 1° of the same analytic or stepped motor over 0.6 s. Compare the exact same input under four world headings and translated origins. Local feature vectors remain invariant within numeric tolerance.
- [ ] A blocked path changes the prediction before a simulated collision. Prediction has no side effects on the actor. Reset leaves no historical velocity spike and no access outside the ring.

**Evidence** — observed/predicted trajectory overlays, heading invariance and history-reset traces.

<a id="sl-047"></a>

### SL-047 · Bake a versioned searchable pose database

**Requires** SL-015, SL-016, SL-037, SL-046. **Files** `bin/build_pose_database.dart`, `lib/src/motion_matching/database*`, `doc/formats/pose_database.md`.

Produce real per-frame candidate data offline. A list of clip names and nominal speeds is insufficient for pose search.

**Work**

- [ ] Define a versioned feature schema shared by prediction, baker and query. Include configured joint positions and velocities, root linear/angular velocity, heading, past/future trajectory samples, foot contacts, stance/phase, authored tags and legal entry/exit windows. Record skeleton, clip content IDs, basis, sampling frequency, offsets, weights and preprocessing.
- [ ] Sample eligible times at a configurable frequency, default 30 Hz. Compute derivatives with correct time units. Extend cycles with accumulated root deltas. Exclude invalid non-loop boundaries unless explicit continuation metadata supplies context. Mark unavailable features independently of zeros.
- [ ] Compute per-feature normalization with a floor for negligible variance. Apply weights once. Support curated subsets, required/excluded tags, mirrored candidates with left/right remapping and explicit forbiddance for asymmetric actions. Record the original clip and sample time for every candidate.
- [ ] Store compact versioned feature data and candidate references separately from motion payloads. Validate feature dimensions, units, profiles, source revisions, statistics and offsets on load. Rebuild invalidated data deterministically. Provide a database inspection and validation command.

**Accept**

- [ ] Verify hand-computed feature vectors for straight, accelerating, stationary, left-turn, mirrored and loop-boundary poses. Identical offline and live poses yield matching descriptors. Constant features cause no division by zero. No candidate crosses a disallowed action boundary.
- [ ] Repeat builds produce stable records. Changing a clip, skeleton mapping or feature schema invalidates the corresponding database. Missing source data and bad offsets produce structured errors. Scanning the database does not load every clip.

**Evidence** — schema, CLI fixture, candidate inventory, independent feature comparisons and size report.

<a id="sl-048"></a>

### SL-048 · Implement exact pose search, filtering and acceleration

**Requires** SL-047. **Files** `lib/src/motion_matching/search*`, `benchmarks/search/`, `test/motion_matching/search*`.

Select the best legal pose using measurable trajectory and pose similarity, with an inspectable explanation.

**Work**

- [ ] Implement a reference exhaustive search over eligible normalized features. Define the full cost as weighted squared differences of comparable feature groups plus explicit contact, discontinuity, recent-use and continuation terms. Reject hard constraint violations before scoring. Document handling of missing feature groups and minimum required coverage.
- [ ] Implement a production index with deterministic exact search, e.g. feature blocks with conservative lower bounds and branch pruning. Include all terms when proving pruning safe. A negative continuation reward must not invalidate a bound. Resolve ties by stable clip ID then time. Reuse typed scratch space.
- [ ] Support top-k results with total cost, component costs, eligibility reasons, rejected counts, budget statistics and selected clip offset. Allow per-state tag filters, database subsets, cost overrides and current-pose continuation. Define an explicit no-match result.
- [ ] Keep search independent of decoded animation payloads. Request only selected or bounded prefetched candidates. Never block a simulation tick on disk IO.

**Accept**

- [ ] Compare production versus an independently coded exhaustive oracle on ≥10,000 candidates and ≥1,000 seeded queries including ties, disabled terms, contact filters and empty sets. Top-1 and ordered top-k IDs match exactly and costs agree within the stated numeric precision.
- [ ] Measure build cost, memory, visited candidates and p50/p95/p99 query times against the reference on the same hardware. Show actual pruning on a clustered dataset and correct worst-case fallback on a flat dataset. Report regressions rather than hiding them by changing the corpus.

**Evidence** — deterministic query corpus generator, oracle comparison, pruning and runtime reports.

<a id="sl-049"></a>

### SL-049 · Integrate motion matching as an ordinary graph node

**Requires** SL-024, SL-027, SL-034, SL-042, SL-048. **Files** `lib/src/graph/nodes/motion_matching*`, `integration_test/motion_matching*`.

Make motion matching selectable inside any state or blend. Retain the authored flow for constrained actions and for games that never use database search.

**Work**

- [ ] Configure query interval, prediction horizon, search filters, pose features, minimum hold, improvement threshold, continuation bias and cooldown. Compare the continuing clip **at the current predicted time** with alternatives. Force a new query on invalid continuation, meaningful intent changes or an expiring source.
- [ ] Start the winning player at the selected offset. Use inertial blending, carry plant state, align the root frame and prevent marker replay for skipped history. Do not restart a continuing pose. Keep advancing a valid source while loads are pending. Ignore obsolete results.
- [ ] Support switching between searched locomotion, authored jumps, action slots, constrained interactions, recovery and an explicitly configured fallback graph. Resume search from actual current pose and trajectory. Persist cooldowns, chosen candidate and feature history for replay.
- [ ] Provide a side-by-side scripted comparison against the authored blend-space recipe on starts, stops, S-curves, strafing and 90°/180° reversals. Expose candidate selection and reason for each switch.

**Accept**

- [ ] Demonstrate different next poses at identical current speed for different future trajectories and different current foot phases. A constant-intent 10 s run does not restart the same clip every query or oscillate between equivalent candidates.
- [ ] Empty filters, unavailable database, late candidate, teleport and noninterruptible action follow the documented fallback and never trigger a bind frame. Measured selected IDs match replay, the SL-041 foot gate holds on eligible contacts and displacement is applied once.
- [ ] A new motion becomes searchable by rebaking the data alone. A consumer using a plain state machine does not load a database or pay query cost.

**Evidence** — candidate-cost timeline, repeatable comparison video, switch counts, trajectory error and slip report.

## Epic G · Diagnostics, performance and release · P2

<a id="sl-050"></a>

### SL-050 · Deliver a runtime debugger and replay inspector

**Requires** SL-020, SL-045, SL-049. **Files** `lib/src/graph/debug*`, `example/lib/debug/`, `tool/replay*`.

Make failures explainable through tracing and read-only inspection. No graph authoring canvas is required.

**Work**

- [ ] Add opt-in immutable inspection snapshots and a bounded trace ring. Include input changes, state path, evaluated guard outcomes, winning and rejected transitions, clip times/weights, blend sample indices, sync leaders, marker intervals, contact anchors, masks, slots, pending resources, events, root owners, IK residuals, search costs and per-stage counters.
- [ ] Supply a Flutter example panel for live parameter overrides, pause, single step, speed scaling, state/clip inspection, timeline scrub and skeleton, axes, contact and trajectory overlays. Include an active-joint heatmap and source-versus-final pose toggle. Use documented runtime APIs only.
- [ ] Export versioned command/input traces with seeds, graph and asset fingerprints. Provide replay, break on transition/event, step selection and divergence reporting. Include fixed scheduling and recorded host collision/physics outcomes where external simulation cannot be reproduced.
- [ ] Switching diagnostics off must avoid per-frame strings, snapshot allocation and trace writes. Never record private file paths or raw asset data in export by default.

**Accept**

- [ ] Reproduce a transition interruption, missed asset, overreach, rejected action and unexpected search result by loading traces. Identify the first changed parameter and divergent step in a deliberately altered replay.
- [ ] Scrubbing is nondestructive or restores from a checkpoint with event dispatch muted. Resume cannot replay old gameplay effects. Debugging on and off yields identical simulation results.

**Evidence** — trace schema, diagnostic capture, exact replay comparison and instrumentation-overhead measurement.

<a id="sl-051"></a>

### SL-051 · Implement per-character quality and distance LOD

**Requires** SL-019, SL-041, SL-049, SL-050. **Files** `lib/src/controllers/quality*`, `test/quality/`, `benchmarks/quality/`.

Allow a caller to reduce optional visual work on an individual character. This does not include crowd rendering or population management.

**Work**

- [ ] Define explicit full, reduced and offscreen policies. Default to full fidelity. Permit a caller-provided distance or projected size, thresholds, hysteresis, minimum dwell, evaluation stride, interpolation and optional visual IK, secondary motion and diagnostic settings. Do not require a global camera.
- [ ] Separate simulation-critical root, state, actions, event, support, gameplay constraints and requested bones from skippable presentation work. Maintain dependencies and ancestors for required effectors. Never use a stale solved foot for a gameplay event.
- [ ] Restore pose history and interpolate visual corrections on tier change. Handle sudden camera cuts, reappearance and teleport. Expose actual sampled joint and commit counts and the policy that selected them.

**Accept**

- [ ] Replay one avatar moving repeatedly across thresholds. No tier chatter, duplicate impacts, stale action completion or burst of root travel. Full versus reduced runs have identical gameplay event order, root results and required contact positions within SL-041.
- [ ] Offscreen mode eliminates presentation commits when permitted. On return the first visible frame uses the current pose. Demonstrate and quantify reduced work and any visual error. Disabling LOD restores the unmodified full-quality path.

**Evidence** — single-actor tier trace, overlay capture, per-tier counters and comparison measurements.

<a id="sl-052"></a>

### SL-052 · Establish performance budgets and enforce active-only evaluation

**Requires** SL-007, SL-018, SL-048–051. **Files** `benchmarks/`, `tool/benchmark*`, `docs/performance.md`.

Prove scaling with actual measurements. Report time separately from storage, build cost, IO and rendering.

**Work**

- [ ] Provide a seeded benchmark app and CLI results exporter. Fix reference rigs with 65 and 120 joints, 5/50/500/5,000 registered clips and 1/3/8 active clips. Include a shared subgraph, layered montage, contact IK, large database query and interrupted transitions. Generate assets with distinct IDs and data so a content cache cannot fake scale.
- [ ] Instrument manifest parse, compile, cold load, first sample, warm sampling, blend, FK, retarget, IK, search, events, skin commit, allocations, resident CPU bytes, GPU frame time where supported and peak temporary storage. Separate load and warm steady state.
- [ ] Preallocate typed workspaces, playback cursors, event capacity and command buffers. Recycle slots using liveness. Keep strings, dynamic map building, binding traversal, disk access, track decode of unrelated assets and per-joint temporary allocations out of the steady-state evaluator. Cache samples only for identical source, time, interpolation and remap keys.
- [ ] Use a named desktop target and a web target, optimized/profile builds, 5 s warmup, ≥60 s measured playback and ≥3 runs per representative timing case. Record OS, CPU/GPU, Flutter/engine versions, resolution, settings, power mode and actual sample counts. Log p50, p95, p99, max and run variability. Keep hardware fan settings unchanged.
- [ ] Add bounded CI checks for exact work counters and a repeatable longer profiling procedure. Always compare equivalent motion and final poses. An optimization that changes event order, exceeds error limits or trades quality away without the user's explicit policy fails.

**Accept**

- [ ] At identical three active clips, increasing registered clips from 5 to 500 to 5,000 leaves active sampled-track counts, joint writes and pose-buffer count unchanged after warmup. No per-step scan of the full library. Median of run p95 CPU evaluation times grows ≤15% from 5 to 500 on the same target. If noise obscures the result, isolate the workload and repeat before closing.
- [ ] Demonstrate steady-state zero allocation of new pose arrays, per-joint temporary objects and animation-player registrations in the core. Report engine-side allocations separately. With a fixed cache budget and repeated swaps, released assets are evicted and live handles return to baseline after disposal.
- [ ] Record frame-budget share for the full single-character gameplay scenario at 60 Hz. Target ≤2 ms p95 animation CPU on the recorded desktop reference for 65 joints, three active base samples and two-leg IK, excluding draw and IO. Report web separately. Report worst-case search and eight-input costs separately. This is a proposed acceptance budget, not an existing performance claim.
- [ ] Include before/after output comparisons, cost breakdown and remaining bottlenecks. A code inspection, debug-mode timing or one favorable run cannot substitute for measurements.

**Evidence** — machine-readable raw trials, replay hashes, profiler allocation output, script and summary table.

<a id="sl-053"></a>

### SL-053 · Ship the standalone showcase, documentation and migration recipes

**Requires** SL-045, SL-049–052. **Files** `example/`, `README.md`, `doc/`, `integration_test/showcase*`.

Make all features accessible to a new consumer using the standalone repository. The demo must use normal public APIs and work with bundled redistributable content.

**Work**

- [ ] Provide a runnable Flutter Scene example with a lit skinned character, contact reference floor, ramp, steps, moving support, collision obstacle, interaction prop and a second rig choice. Include free orbit, front/side/rear presets, stable follow, slow motion and reproducible scenario selection. Display actionable asset and binding errors.
- [ ] Expose controls for movement, facing, aim, crouch, jump, turns, clip/library selection, threshold inputs, action slots and cancellation, retarget profile, root authority, IK and stride correction, warp target, physical impulse/recovery, motion matching versus blend spaces, quality and debugger. Provide keyboard and on-screen controls. Make reset restore the documented state.
- [ ] Support a local optional Y Bot configuration through the same importer and graph. Keep it outside tracked assets. Document the supplied skinned walk workflow plus additional user-provided animation-only takes. Do not require a proprietary asset for CI or normal launch.
- [ ] Document installation from Git, Dart graph authoring, JSON equivalents, clip import, error handling, common coordinate mistakes, extension points, lifecycle, custom controllers, profile calibration, memory policy, benchmark commands, limitations and migration from the four-clip API. Provide a minimal playback sample and a full gameplay consumer.
- [ ] Supply a feature-to-command index with expected controls and observable output. Include standalone examples of a prop state machine, a non-humanoid chain, a custom predicate/node, action overlays and motion matching. Document how a host could consume foot contacts without requiring any external environment package.

**Accept**

- [ ] From a clean checkout, documented commands resolve dependencies, launch the example and run tests. New users can select a different clip, change transition criteria, add a state and swap a compatible rig without modifying library files.
- [ ] Record a continuous native and web demonstration including layering, search, IK, collision and recovery. No missing assets, broken imports, hidden sibling paths or example-only simulation substitutes. Optional private content absence has a clear actionable message and does not prevent the bundled demo.
- [ ] All Dart snippets compile as examples, JSON snippets validate and commands use actual entry points. Old consumer continues working without being migrated.

**Evidence** — onboarding transcript, runnable scenario index, example recordings and docs test results.

<a id="sl-054"></a>

### SL-054 · Final release gate and evidence audit

**Requires** SL-001–053. **Files** `docs/verification/release.md`, `.github/workflows/verify.yml`, `CHANGELOG.md`.

Close the full scope only after reconciling individual stories with an independently reproducible end-to-end run.

**Work**

- [ ] Rebuild and test in a clean checkout, with a second fresh consumer outside the workspace. Verify supported minimum and resolved package versions. Run formatting, analysis, unit/property/fixture/import tests, graph and host replays, native Flutter Scene rendering, Flutter web build and browser playback. Include mobile compatibility checks on a supported physical Flutter Scene target and record backend-specific limitations.
- [ ] Recreate assets from source. Check artifact fingerprints, schema migrations, checkpoint compatibility, asset provenance, distribution boundaries, CLI packaging and public API docs. Verify no reference path into private repositories or author machines is required.
- [ ] Audit every story against its acceptance checklist and report paths. State fixture/frame ranges, metrics and deviations. Reopen any story relying on a skipped path, screenshots without the required measurements, a different code path, inaccessible evidence or a self-reported pass contradicted by output.
- [ ] Publish a release readiness report in this repository only. Include supported combinations, known limitations, performance budgets and adoption instructions. Keep the existing consumer subtree unchanged. Do not publish a package, change visibility, tag a release or deploy another project as part of this backlog.

**Accept**

- [ ] All 53 predecessor issues and their evidence are independently accounted for. P0 and P1 gate checks still pass on the final revision. No unresolved required failures, skipped platform checks, placeholder clips in a claimed scenario or unbounded optional work on the hot path.
- [ ] A fresh consumer imports a previously unseen compatible motion collection, loads a user-authored graph, plays action layers and motion matching, emits world contacts, changes rigs and restores a saved session. Only data and consumer code change. The old four-clip app also runs.
- [ ] Desktop, web and mobile reports distinguish actual measurements from unverified assumptions. Every measurable statement links to a reproducible command and run artifact. The final report names the tested source revision and verifies that the Lightveil pin was not changed by this work.

**Evidence** — release matrix, final measurements, CI links, manual playback checklist and reviewer disposition for each issue.

