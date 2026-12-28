import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/core/lifecycle.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

/// Small deterministic rig used by API lifecycle tests.
SkeletonDefinition testSkeleton({
  String idPrefix = 'joint',
  double offset = 0,
}) {
  return SkeletonDefinition.build(
    joints: <SkeletonJointInput>[
      SkeletonJointInput(
        id: '$idPrefix-root',
        name: 'Root',
        path: 'Root',
        restTranslation: <double>[offset, 0, 0],
        restRotation: const <double>[0, 0, 0, 1],
        restScale: const <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: '$idPrefix-spine',
        name: 'Spine',
        path: 'Root/Spine',
        parentId: '$idPrefix-root',
        restTranslation: const <double>[0, 1, 0],
        restRotation: const <double>[0, 0, 0, 1],
        restScale: const <double>[1, 1, 1],
      ),
    ],
  );
}

/// Recording binding that copies each committed pose synchronously.
final class RecordingBinding implements PoseBinding {
  RecordingBinding(this.skeleton, {this.isAttached = true});

  @override
  final SkeletonDefinition skeleton;

  @override
  bool isAttached;

  int commitCount = 0;
  int detachCount = 0;
  PoseBuffer? lastPose;
  final List<List<double>> committedTranslations = <List<double>>[];
  final List<List<double>> committedRotations = <List<double>>[];
  final List<List<double>> committedScales = <List<double>>[];

  @override
  void commitPose(PoseBuffer pose) {
    if (!isAttached) {
      throw StateError('commitPose called on a detached binding');
    }
    commitCount += 1;
    lastPose = pose;
    committedTranslations.add(List<double>.unmodifiable(pose.translations));
    committedRotations.add(List<double>.unmodifiable(pose.rotations));
    committedScales.add(List<double>.unmodifiable(pose.scales));
  }

  @override
  void detach() {
    if (!isAttached) {
      throw StateError('detach called on a detached binding');
    }
    detachCount += 1;
    isAttached = false;
  }

  /// Simulates the engine/model dropping the attachment without the instance
  /// observing a call.
  void loseAttachment() {
    isAttached = false;
  }

  /// Reattaches after [loseAttachment] or [detach] for rebind tests.
  void reattach() {
    isAttached = true;
  }
}
