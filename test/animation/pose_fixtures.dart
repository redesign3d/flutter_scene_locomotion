import 'dart:math' as math;

import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

/// Independent test-fixture quaternion from axis/angle (not production code).
List<double> fixtureAxisAngle(double ax, double ay, double az, double radians) {
  final len = math.sqrt(ax * ax + ay * ay + az * az);
  final s = math.sin(radians * 0.5) / len;
  return <double>[ax * s, ay * s, az * s, math.cos(radians * 0.5)];
}

const List<double> identityQuat = <double>[0, 0, 0, 1];

SkeletonJointInput _joint(
  String id,
  String? parentId,
  List<double> translation,
  List<double> rotation,
  List<double> scale, {
  String? path,
}) {
  final resolvedPath = path ?? (parentId == null ? id : '$parentId/$id');
  return SkeletonJointInput(
    id: id,
    name: id,
    path: resolvedPath,
    parentId: parentId,
    restTranslation: translation,
    restRotation: rotation,
    restScale: scale,
  );
}

/// Ten-joint chain with varied rest rotations, translations (joint 5 has a
/// zero-length rest offset) and per-joint uniform scales.
SkeletonDefinition tenLevelChainSkeleton() {
  final joints = <SkeletonJointInput>[];
  for (var i = 0; i < 10; i++) {
    final parentId = i == 0 ? null : 'j${i - 1}';
    final translation = i == 5
        ? const <double>[0, 0, 0]
        : <double>[
            0.25 + 0.02 * i,
            0.1 * math.sin(0.7 * i),
            0.05 * math.cos(0.4 * i),
          ];
    final rotation = i == 0
        ? identityQuat
        : fixtureAxisAngle(
            math.sin(0.6 * i) + 0.2,
            math.cos(0.4 * i) - 0.1,
            0.3 + 0.05 * i,
            0.12 + 0.07 * i,
          );
    final scale = <double>[1.0 + 0.02 * i, 1.0 + 0.02 * i, 1.0 + 0.02 * i];
    joints.add(_joint('j$i', parentId, translation, rotation, scale));
  }
  return SkeletonDefinition.build(joints: joints);
}

/// Rig whose root has nonuniform scale and rotation while descendants keep
/// aligned (identity) local rotations so every component transform stays
/// representable as TRS.
SkeletonDefinition nonUniformRigSkeleton() {
  return SkeletonDefinition.build(
    joints: <SkeletonJointInput>[
      _joint(
        'root',
        null,
        const <double>[0.5, -0.25, 0.125],
        fixtureAxisAngle(0.3, 0.7, -0.2, 0.6),
        const <double>[2.0, 0.5, 1.5],
      ),
      _joint(
        'a',
        'root',
        const <double>[0.75, 0.25, -0.5],
        identityQuat,
        const <double>[1.25, 1.25, 1.25],
      ),
      _joint(
        'b',
        'root',
        const <double>[-0.5, 1.0, 0.25],
        identityQuat,
        const <double>[0.8, 0.8, 0.8],
      ),
      _joint(
        'c',
        'a',
        const <double>[0.1, 0.0, -0.2],
        identityQuat,
        const <double>[1.0, 1.0, 1.0],
      ),
      _joint(
        'd',
        'b',
        const <double>[0.05, -0.3, 0.4],
        identityQuat,
        const <double>[1.5, 0.75, 1.2],
      ),
    ],
  );
}

/// Root with nonuniform local scale and a child whose relative rotation makes
/// the component transform sheared (not representable as TRS).
SkeletonDefinition shearRigSkeleton() {
  return SkeletonDefinition.build(
    joints: <SkeletonJointInput>[
      _joint(
        'root',
        null,
        const <double>[0, 0, 0],
        identityQuat,
        const <double>[2, 1, 1],
      ),
      _joint(
        'child',
        'root',
        const <double>[0.3, 0.2, 0.1],
        fixtureAxisAngle(0, 0, 1, math.pi / 6),
        const <double>[1, 1, 1],
      ),
    ],
  );
}

/// Branched rig with symmetric left/right arms and a zero-length bone offset.
SkeletonDefinition branchedRigSkeleton() {
  return SkeletonDefinition.build(
    joints: <SkeletonJointInput>[
      _joint(
        'root',
        null,
        const <double>[0, 0.1, 0],
        fixtureAxisAngle(0, 1, 0, 0.15),
        const <double>[1.0, 1.0, 1.0],
      ),
      _joint(
        'spine',
        'root',
        const <double>[0, 0.3, 0],
        fixtureAxisAngle(1, 0, 0, -0.09),
        const <double>[1.05, 1.05, 1.05],
      ),
      _joint(
        'chest',
        'spine',
        const <double>[0, 0.25, 0],
        fixtureAxisAngle(0, 0, 1, 0.14),
        const <double>[1.0, 1.0, 1.0],
      ),
      _joint(
        'leftShoulder',
        'chest',
        const <double>[0.18, 0.15, 0],
        fixtureAxisAngle(0, 0, 1, 0.35),
        const <double>[1.0, 1.0, 1.0],
      ),
      _joint(
        'leftHand',
        'leftShoulder',
        const <double>[0, 0, 0],
        fixtureAxisAngle(1, 0, 0, 0.26),
        const <double>[0.95, 0.95, 0.95],
      ),
      _joint(
        'rightShoulder',
        'chest',
        const <double>[-0.18, 0.15, 0],
        fixtureAxisAngle(0, 0, 1, -0.35),
        const <double>[1.0, 1.0, 1.0],
      ),
      _joint(
        'rightHand',
        'rightShoulder',
        const <double>[0, -0.4, 0],
        fixtureAxisAngle(0, 1, 0, 0.21),
        const <double>[1.0, 1.0, 1.0],
      ),
    ],
  );
}

/// Deterministic non-rest local pose exercising every joint: varied
/// translations (zero-length at joint 5), varied rotations and uniform scales.
void applyVariedLocals(PoseBuffer pose) {
  for (var j = 0; j < pose.jointCount; j++) {
    final double tx;
    final double ty;
    final double tz;
    if (j == 5) {
      tx = 0;
      ty = 0;
      tz = 0;
    } else {
      tx = 0.07 * j - 0.2;
      ty = 0.05 * math.sin(0.9 * j + 0.3);
      tz = 0.04 * math.cos(0.6 * j) - 0.1;
    }
    final q = fixtureAxisAngle(
      math.sin(0.5 * j + 0.2),
      math.cos(0.7 * j - 0.1),
      0.4 + 0.05 * j,
      0.25 + 0.11 * j,
    );
    final uniformScale = 0.9 + 0.03 * j;
    pose.setJointTRS(
      j,
      tx,
      ty,
      tz,
      q[0],
      q[1],
      q[2],
      q[3],
      uniformScale,
      uniformScale,
      uniformScale,
    );
  }
}

/// Deterministic nonuniform-scale local pose for [nonUniformRigSkeleton].
void applyNonUniformLocals(PoseBuffer pose) {
  final rootQ = fixtureAxisAngle(0.3, 0.7, -0.2, 0.6);
  pose.setJointTRS(
    pose.skeleton.indexOfId('root')!,
    0.5,
    -0.25,
    0.125,
    rootQ[0],
    rootQ[1],
    rootQ[2],
    rootQ[3],
    2.0,
    0.5,
    1.5,
  );
  pose.setJointTRS(
    pose.skeleton.indexOfId('a')!,
    0.75,
    0.25,
    -0.5,
    0,
    0,
    0,
    1,
    1.25,
    1.25,
    1.25,
  );
  pose.setJointTRS(
    pose.skeleton.indexOfId('b')!,
    -0.5,
    1.0,
    0.25,
    0,
    0,
    0,
    1,
    0.8,
    0.8,
    0.8,
  );
  pose.setJointTRS(
    pose.skeleton.indexOfId('c')!,
    0.1,
    0.0,
    -0.2,
    0,
    0,
    0,
    1,
    1.0,
    1.0,
    1.0,
  );
  pose.setJointTRS(
    pose.skeleton.indexOfId('d')!,
    0.05,
    -0.3,
    0.4,
    0,
    0,
    0,
    1,
    1.5,
    0.75,
    1.2,
  );
}

/// Sheared setup for [shearRigSkeleton]: root keeps nonuniform scale, child
/// rotates 30 degrees about Z relative to the root.
void applyShearLocals(PoseBuffer pose) {
  final root = pose.skeleton.indexOfId('root')!;
  final child = pose.skeleton.indexOfId('child')!;
  pose.setJointTRS(root, 0, 0, 0, 0, 0, 0, 1, 2, 1, 1);
  final q = fixtureAxisAngle(0, 0, 1, math.pi / 6);
  pose.setJointTRS(child, 0.3, 0.2, 0.1, q[0], q[1], q[2], q[3], 1, 1, 1);
}

/// Varied local pose for [branchedRigSkeleton] (all rotations varied, uniform
/// scales).
void applyBranchedLocals(PoseBuffer pose, {double phase = 0}) {
  for (var j = 0; j < pose.jointCount; j++) {
    final t = j == 4
        ? const <double>[0, 0, 0]
        : <double>[
            0.05 * math.sin(phase + j),
            0.08 * math.cos(phase + 0.7 * j),
            -0.03 * j,
          ];
    final q = fixtureAxisAngle(
      math.sin(phase + 0.4 * j),
      math.cos(phase + 0.3 * j),
      0.2 + 0.1 * j,
      0.2 + 0.07 * j,
    );
    final s = 0.95 + 0.02 * j;
    pose.setJointTRS(j, t[0], t[1], t[2], q[0], q[1], q[2], q[3], s, s, s);
  }
}
