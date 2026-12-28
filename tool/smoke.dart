import 'dart:convert';

import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/core/lifecycle.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

/// Minimal binding used by the CLI smoke command.
final class _SmokeBinding implements PoseBinding {
  _SmokeBinding(this.skeleton);

  @override
  final SkeletonDefinition skeleton;

  @override
  bool isAttached = true;

  int commitCount = 0;
  int detachCount = 0;

  @override
  void commitPose(PoseBuffer pose) {
    commitCount += 1;
  }

  @override
  void detach() {
    detachCount += 1;
    isAttached = false;
  }
}

void main() {
  final skeleton = SkeletonDefinition.build(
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
        id: 'tip',
        name: 'Tip',
        path: 'Root/Tip',
        parentId: 'root',
        restTranslation: <double>[0, 1, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
    ],
  );
  final compiled =
      AnimationGraph(
        id: 'cli-smoke',
        parameterSchema: const <String>['speed'],
        skeletonFingerprint: skeleton.fingerprint,
      ).compile(
        skeleton: skeleton,
        parameters: AnimationParameters(<String, Object?>{'speed': 1.5}),
      );
  final binding = _SmokeBinding(skeleton);
  final instance = compiled.createInstance(binding: binding);

  instance.step(1 / 120);
  instance.step(1 / 120);
  final committed = instance.commit();
  instance.pause();
  instance.step(1 / 120);
  instance.resume();
  instance.seek(1.0);
  instance.reset();
  final beforeDispose = instance.snapshot();

  String? disposedCode;
  instance.dispose();
  instance.dispose();
  try {
    instance.step(1 / 120);
  } on SceneLocomotionException catch (error) {
    disposedCode = error.diagnostics.first.code;
  }
  final afterDispose = instance.snapshot();

  final diagnostic = Diagnostic(
    stage: 'lifecycle',
    code: disposedCode ?? 'missing',
    severity: DiagnosticSeverity.error,
    message: 'Stepping a disposed instance failed as required.',
    resourceId: compiled.graphId,
    fieldPath: 'dt',
    remediation: 'Create a new AnimationInstance.',
  );
  final result = <String, Object?>{
    'ok':
        committed &&
        beforeDispose.stepCount == 0 &&
        beforeDispose.state == LifecycleState.bound &&
        afterDispose.state == LifecycleState.disposed &&
        binding.commitCount == 1 &&
        binding.detachCount == 1 &&
        disposedCode == 'disposed_instance',
    'graphId': beforeDispose.graphId,
    'skeletonFingerprint': beforeDispose.skeletonFingerprint,
    'jointCount': skeleton.jointCount,
    'commitCount': binding.commitCount,
    'detachCount': binding.detachCount,
    'snapshot': beforeDispose.toJson(),
    'afterDispose': afterDispose.toJson(),
    'disposedDiagnostic': diagnostic.toJson(),
  };
  // ignore: avoid_print
  print(jsonEncode(result));
  if (result['ok'] != true) {
    throw StateError('CLI smoke check failed: $result');
  }
}
