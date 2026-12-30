# Character movement and world interaction

Import `package:flutter_scene_locomotion/flutter_scene_locomotion.dart`. The [playground](../example/lib/scenarios/gameplay.dart) is a complete consumer. It uses a 120 Hz clock. Only presentation calls `apply`. A fixed step advances one action, movement, collision and contact timeline even if no frame is drawn.

## Map and calibrate

Use `dart run bin/profile.dart path/to/skeleton.json mixamo` on a normalized skeleton. The optional third argument is a JSON object mapping semantic roles to exact joint paths. The report lists confidence, capability, basis, rest landmarks and missing helper diagnostics. The runtime accepts the same profile families through `HumanoidSkeleton.resolve`. These mappings operate on runtime skeletons. The separate file importer still uses its own normalization profiles.

| Family | Input and limitations |
|---|---|
| mixamo | Named FBX limbs and normalized IDs, including namespace prefixes |
| ue4 | Three spine segments, clavicles, limb twists and IK helpers |
| ue5 | Five spine segments, two necks, additional twists and Quinn exports retaining UE helpers with Mixamo primary names |
| rigify | DEF bones, split limbs and independent shoulder or leg roots after control bones are filtered out |
| vrm | Pass `vrmBones(extension, pathsByNodeIndex)` as overrides. Supply VRM 0.x or VRMC_vrm 1.0 humanoid metadata and original glTF node indices |
| custom | Explicit roles including hips. Optional virtual end points use an existing role and a local vector |
| generic | Supply named, ordered chains without humanoid validation |

A profile describes the actual rig. Pass a model-to-runtime rotation as `basis` and local calibration quaternions in `calibration` when the authored A and T poses differ. Placement uses positive uniform scale. Shear and per-axis scaling on driven chains are unsupported. Omitted fingers are harmless. A missing lower leg disables the matching leg solver. Ambiguous aliases, duplicate assignments, disconnected chains and swapped wrists require corrected paths.

`SkeletonRetargeter(source, target, cache: cache)` compiles the joint pairs and chain ratios. The cache belongs to the host. Include both rigs and all options in a request. Call `apply` for direct evaluation or `bake` for a new target clip to register before graph compilation. Weights on the target spine control sampling of the source spine. Twist roles use the axial component of the parent rotation. Unmapped accessories retain target rest offsets. Body height is proportional to mean leg length. Root travel defaults to preserving metres. Choose `TravelPolicy.proportional` for proportional travel. Explicit contact anchors are expressed in the target component frame. Inspect per-effector residuals before treating a reach as successful.

## Select one movement authority

```dart
final ticket = graph.propose(dt, distance: predictedDistance);
if (ticket != null) {
  final frame = motor.step(
    dt,
    controls,
    motion: ticket.motion,
    authority: const RootAuthority(
      horizontal: MotionOwner.controller,
      yaw: MotionOwner.controller,
    ),
  );
  graph.placeActor(frame.actor);
  graph.resolve(ticket, actual: frame.actual, correct: (pose) {
    final contacts = feet.solve(
      pose, frame.actor, dt, graph.contacts,
      grounded: frame.collision.grounded,
    );
    graph.publishContacts(contacts);
  });
}
```

All distances are metres, angles radians and times seconds. Up is +Y and forward is −Z. Positive heading turns toward +X. `RootMotionDelta` is relative to the starting heading. Use `followedBy` for successive displacements and weighted sums for simultaneous contributions. `MotionClip.movement` accepts unwrapped seconds. Set `axes` on a root-enabled animation slot to any subset of horizontal, vertical and yaw. An omitted list claims all three. Physics usually owns jump height.

* For host movement, submit an accepted `MotorFrame` through `publish`. Feed the actual distance to the graph. The playground accepts a recorded frame directly, bypassing its motor.
* For externally consumed root movement, use `MotionOwner.extracted` and pass `authority.extracted(ticket.motion)` to the host sweep. Report the accepted local delta once. The built-in motor never adds extracted channels.
* For built-in movement, `MotionOwner.controller` selects the authored channels in `CharacterController.step`. The controller converts local motion to the actor frame once. Use `MotionOwner.host` for channels driven by input and gravity.
* Report zero accepted movement against a wall. Do not retry residual travel. Use `reject` to roll the graph back on cancellation. A late or duplicate result is rejected. Before teleport or seek, resolve or reject outstanding work. Reset actor, input, anchors, constraints, warps and physics together. Host state is separate from the graph checkpoint.

The reference collision world uses an upright box swept against oriented slabs with horizontal sliding, clearance and vertical floor or ceiling checks. Ramps follow their local Z axis. Platform frames support yaw and translation with unit scale. Supply another `CollisionWorld` for arbitrary scene geometry or a capsule implementation.

## Finalize the pose

1. Compute stride from actual velocity. The ratio of cadence to authored rate times spatial reach equals the speed ratio in range. A stop clears both. On `switchGait` choose a neighboring authored speed. Supply the intended heading for strafing and backward clips.
2. Predict remaining authored displacement in the current local frame. Split steps at warp boundaries and pass section-local seconds to `MotionWarp.propose`. Higher priority wins. Ties use lexical name order. A target can arrive late. Losing it after acquisition cancels the window unless snapshotted. Submit the proposed delta through collision and call `resolve` with the accepted placement and final pose. Read the terminal result once. An obstructed reach cannot succeed. Reset on a new action.
3. Register custom `PoseConstraint` passes with `ProceduralPose`. Declare every read and write and use `after` to order dependent passes. Callbacks see typed handles and local, component or world transforms. Missing targets release, clear or hold as specified. Reset fixed-step history on discontinuity. See `ShoulderLean` in the playground. Use `TwoBoneIK.geometry` when a host already owns the model transforms.
4. Configure `Sole` offsets per rig. Feed stance weights, actual support and optional heel-to-toe roll to `FootPlacement.solve`. Inspect the final support-relative position and residual. Only publish impacts after the solve. The `contact` event contains side, point, normal, material, support ID, weight and impact speed. Its matrix translation is the solved surface point. Raw clip markers remain separate.
5. Seed `PhysicalAnimation` from two finalized poses and their placements. Supply a `PhysicsAdapter`, mapped joints, masses, limits and two rig-specific get-up clips. `PlanePhysics` is a fixed-step reference for a horizontal plane. Use a scene physics adapter for obstacles and arbitrary terrain. Partial drives allow localized reactions. A full takeover owns the pelvis, suppresses steps and uses clearance before recovery. Use `suppressAuthoredEvents` while physics owns the pose. Release the backend on detach with `dispose`.

## Migration

Existing four-clip users can keep their mixer. New APIs are opt-in. The BVH parser now interprets rotation channels as degrees and invalidates earlier parser cache entries. Existing normalized quaternion tracks remain unchanged. Supply the source axes and units as `basis` and a stable `sourceId`. Both are required parts of the import contract. Legacy radian fixtures explicitly set `radianChannels: true`.

```dart
import 'package:flutter_scene_locomotion/bvh.dart';

final legacyBvh = BvhImporter.parse(
  legacyBvhText,
  options: const BvhImportOptions(
    sourceId: 'legacy-walk',
    basis: SourceBasis(
      rightAxis: '+X',
      upAxis: '+Y',
      forwardAxis: '-Z',
      rightHanded: true,
      unitScaleMetres: 1.0,
    ),
    radianChannels: true,
  ),
);
```

Use `radianChannels: false` (the default) for standard degree channels, and
replace the example `basis` with the file's actual axes and unit scale. A BVH
import without `basis` fails with `bvh.missing_basis`.

### Workshop reach and rewind

The workshop takes its warp end time from the normalized hand event in
`interact` → `reach` in the active graph. Changing the imported clip length
rescales both the event and the warp. The displayed door uses the accepted
activation count, including when inspecting an earlier frame. It has no
collision shape. The example integration fixture uses a real blocking solid.

Take a gameplay checkpoint between actions. Restore the host clock, movement
inputs, world transforms, animation instance, contact state and accepted
interaction counts together. A host supplying a custom `PhysicsAdapter`
must also snapshot and restore its solver, body poses and velocities, sleep
state, ownership and pending impulses before resuming the same step. Rebind
host sockets and discard events delivered after the checkpoint before replay.
