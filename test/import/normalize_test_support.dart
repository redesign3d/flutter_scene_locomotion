/// Shared assertion and sampling helpers for SL-012 normalization tests.
library;

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

void expectClose(
  double actual,
  double expected, {
  double tolerance = 1e-6,
  String? reason,
}) {
  expect(actual.isFinite, isTrue, reason: 'non-finite value: $actual');
  expect(
    (actual - expected).abs(),
    lessThanOrEqualTo(tolerance),
    reason: reason ?? 'expected $expected ± $tolerance, got $actual',
  );
}

void expectVecClose(
  List<double> actual,
  List<double> expected, {
  double tolerance = 1e-6,
  String? reason,
}) {
  expect(actual.length, expected.length, reason: reason);
  for (var i = 0; i < expected.length; i++) {
    expectClose(
      actual[i],
      expected[i],
      tolerance: tolerance,
      reason: '${reason ?? 'vector'}[$i]',
    );
  }
}

SceneLocomotionException captureLocomotionError(
  void Function() action, {
  String? reason,
}) {
  try {
    action();
  } on SceneLocomotionException catch (error) {
    return error;
  }
  fail(reason ?? 'Expected SceneLocomotionException');
}

bool hasDiagnosticCode(SceneLocomotionException error, String code) =>
    error.diagnostics.any((diagnostic) => diagnostic.code == code);

Diagnostic? findDiagnostic(SceneLocomotionException error, String code) {
  for (final diagnostic in error.diagnostics) {
    if (diagnostic.code == code) return diagnostic;
  }
  return null;
}

void expectDiagnosticContains(
  SceneLocomotionException error,
  String code, {
  List<String> messageContains = const <String>[],
  List<String> remediationContains = const <String>[],
}) {
  final diagnostic = findDiagnostic(error, code);
  expect(
    diagnostic,
    isNotNull,
    reason:
        'Expected diagnostic "$code"; found '
        '${error.diagnostics.map((d) => d.code).toList()}',
  );
  for (final token in messageContains) {
    expect(
      diagnostic!.message,
      contains(token),
      reason: 'diagnostic message: ${diagnostic.message}',
    );
  }
  for (final token in remediationContains) {
    expect(
      diagnostic!.remediation ?? '',
      contains(token),
      reason: 'diagnostic remediation: ${diagnostic.remediation}',
    );
  }
}

final class SampledPose {
  SampledPose({
    required this.skeleton,
    required this.local,
    required this.world,
  });

  final SkeletonDefinition skeleton;
  final PoseBuffer local;
  final PoseBuffer world;

  int indexOf(String id) => skeleton.indexOfId(id)!;

  List<double> localTranslation(String id) =>
      _vec(local.translations, indexOf(id) * 3, 3);

  List<double> localRotation(String id) =>
      _vec(local.rotations, indexOf(id) * 4, 4);

  List<double> localScale(String id) => _vec(local.scales, indexOf(id) * 3, 3);

  List<double> worldTranslation(String id) =>
      _vec(world.translations, indexOf(id) * 3, 3);

  List<double> worldRotation(String id) =>
      _vec(world.rotations, indexOf(id) * 4, 4);
}

List<double> _vec(List<double> array, int offset, int count) => <double>[
  for (var i = 0; i < count; i++) array[offset + i],
];

SampledPose sampleClip(
  MotionClip clip,
  SkeletonDefinition skeleton,
  double time,
) {
  validateMotionClip(clip, skeleton: skeleton);
  final sampler = ClipSampler(clip, skeleton: skeleton);
  final local = PoseBuffer(skeleton);
  sampler.sampleAt(local, time);
  final world = PoseBuffer(skeleton);
  local.toComponentSpace(world);
  return SampledPose(skeleton: skeleton, local: local, world: world);
}

SampledPose referencePose(SkeletonDefinition skeleton) {
  final local = PoseBuffer(skeleton);
  final world = PoseBuffer(skeleton);
  local.toComponentSpace(world);
  return SampledPose(skeleton: skeleton, local: local, world: world);
}

/// Maximum local pose difference between [pose] and the skeleton reference.
double maxReferenceDelta(SampledPose pose) {
  final reference = referencePose(pose.skeleton);
  var maxDelta = 0.0;
  for (var i = 0; i < pose.local.translations.length; i++) {
    maxDelta = math.max(
      maxDelta,
      (pose.local.translations[i] - reference.local.translations[i]).abs(),
    );
  }
  for (var i = 0; i < pose.local.scales.length; i++) {
    maxDelta = math.max(
      maxDelta,
      (pose.local.scales[i] - reference.local.scales[i]).abs(),
    );
  }
  final length = pose.local.rotations.length ~/ 4;
  for (var joint = 0; joint < length; joint++) {
    final a = _vec(pose.local.rotations, joint * 4, 4);
    final b = _vec(reference.local.rotations, joint * 4, 4);
    final dot = (a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3]).abs();
    final angle = 2 * math.acos(dot > 1 ? 1.0 : dot);
    maxDelta = math.max(maxDelta, angle);
  }
  return maxDelta;
}

List<double> headingForwardVector(double headingDegrees) {
  final radians = headingDegrees * math.pi / 180.0;
  return <double>[math.sin(radians), 0, -math.cos(radians)];
}

List<double> headingLeftVector(double headingDegrees) {
  final radians = headingDegrees * math.pi / 180.0;
  return <double>[-math.cos(radians), 0, -math.sin(radians)];
}

List<double> headingRightVector(double headingDegrees) {
  final left = headingLeftVector(headingDegrees);
  return <double>[-left[0], 0, -left[2]];
}

List<double> subtract3(List<double> a, List<double> b) => <double>[
  a[0] - b[0],
  a[1] - b[1],
  a[2] - b[2],
];

double dot3(List<double> a, List<double> b) =>
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2];

double length3(List<double> v) => math.sqrt(dot3(v, v));
