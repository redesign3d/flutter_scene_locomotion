/// Shared fixtures and comparison helpers for SL-005 sampler tests.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

/// Three-joint synthetic skeleton with distinct rest transforms.
///
/// Canonical runtime order: root (0), spine (1), tip (2).
SkeletonDefinition buildSamplerSkeleton() {
  return SkeletonDefinition.build(
    joints: const <SkeletonJointInput>[
      SkeletonJointInput(
        id: 'root',
        name: 'Root',
        path: 'Root',
        restTranslation: <double>[0, 0, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'spine',
        name: 'Spine',
        path: 'Root/Spine',
        parentId: 'root',
        restTranslation: <double>[0, 1, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'tip',
        name: 'Tip',
        path: 'Root/Spine/Tip',
        parentId: 'spine',
        restTranslation: <double>[0, 0.5, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
    ],
  );
}

/// A skeleton with the same topology but different rest data.
SkeletonDefinition buildOtherSamplerSkeleton() {
  return SkeletonDefinition.build(
    joints: const <SkeletonJointInput>[
      SkeletonJointInput(
        id: 'root',
        name: 'Root',
        path: 'Root',
        restTranslation: <double>[0, 0, 0.25],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'spine',
        name: 'Spine',
        path: 'Root/Spine',
        parentId: 'root',
        restTranslation: <double>[0, 1, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'tip',
        name: 'Tip',
        path: 'Root/Spine/Tip',
        parentId: 'spine',
        restTranslation: <double>[0, 0.5, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
    ],
  );
}

Float64List f64(List<double> values) => Float64List.fromList(values);

void expectFinite3(double a, double b, double c, String label) {
  expect(a.isFinite, isTrue, reason: '$label[0] is not finite: $a');
  expect(b.isFinite, isTrue, reason: '$label[1] is not finite: $b');
  expect(c.isFinite, isTrue, reason: '$label[2] is not finite: $c');
}

void expectFinite4(double a, double b, double c, double d, String label) {
  expect(a.isFinite, isTrue, reason: '$label[0] is not finite: $a');
  expect(b.isFinite, isTrue, reason: '$label[1] is not finite: $b');
  expect(c.isFinite, isTrue, reason: '$label[2] is not finite: $c');
  expect(d.isFinite, isTrue, reason: '$label[3] is not finite: $d');
}

void expectVec3Close(
  List<double> actual,
  List<double> expected, {
  double tolerance = 1e-12,
  String label = 'vec3',
}) {
  expectFinite3(actual[0], actual[1], actual[2], label);
  for (var i = 0; i < 3; i++) {
    expect(
      (actual[i] - expected[i]).abs(),
      lessThanOrEqualTo(tolerance),
      reason:
          '$label[$i] expected ${expected[i]}, got ${actual[i]} '
          '(tolerance $tolerance)',
    );
  }
}

/// Compares rotations as unit quaternions within [angleTolerance] radians,
/// accepting `q` and `-q` as equivalent, and checks unit norm.
void expectQuatClose(
  List<double> actual,
  List<double> expected, {
  double angleTolerance = 1e-6,
  double normTolerance = 1e-9,
  String label = 'quat',
}) {
  expectFinite4(actual[0], actual[1], actual[2], actual[3], label);
  final norm = math.sqrt(
    actual[0] * actual[0] +
        actual[1] * actual[1] +
        actual[2] * actual[2] +
        actual[3] * actual[3],
  );
  expect(
    (norm - 1).abs(),
    lessThanOrEqualTo(normTolerance),
    reason: '$label norm expected 1, got $norm',
  );
  final expectedNorm = math.sqrt(
    expected[0] * expected[0] +
        expected[1] * expected[1] +
        expected[2] * expected[2] +
        expected[3] * expected[3],
  );
  final dot =
      (actual[0] * expected[0] +
          actual[1] * expected[1] +
          actual[2] * expected[2] +
          actual[3] * expected[3]) /
      expectedNorm;
  final angle = 2 * math.acos(dot.abs().clamp(0.0, 1.0));
  expect(
    angle,
    lessThanOrEqualTo(angleTolerance),
    reason:
        '$label angular error $angle rad > $angleTolerance rad '
        '(actual=$actual expected=$expected)',
  );
}

List<double> readVec3(Float64List data, int joint) => <double>[
  data[joint * 3],
  data[joint * 3 + 1],
  data[joint * 3 + 2],
];

List<double> readQuat(Float64List data, int joint) => <double>[
  data[joint * 4],
  data[joint * 4 + 1],
  data[joint * 4 + 2],
  data[joint * 4 + 3],
];

List<double> restTranslation(SkeletonDefinition skeleton, int joint) =>
    List<double>.of(skeleton[joint].restTranslation);

List<double> restRotation(SkeletonDefinition skeleton, int joint) =>
    List<double>.of(skeleton[joint].restRotation);

List<double> restScale(SkeletonDefinition skeleton, int joint) =>
    List<double>.of(skeleton[joint].restScale);

void expectJointRest(PoseBuffer pose, int joint, {String label = 'joint'}) {
  final skeleton = pose.skeleton;
  expectVec3Close(
    readVec3(pose.translations, joint),
    restTranslation(skeleton, joint),
    label: '$label translation',
  );
  expectQuatClose(
    readQuat(pose.rotations, joint),
    restRotation(skeleton, joint),
    label: '$label rotation',
  );
  expectVec3Close(
    readVec3(pose.scales, joint),
    restScale(skeleton, joint),
    label: '$label scale',
  );
}
