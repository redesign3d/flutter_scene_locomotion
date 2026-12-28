import 'dart:convert';

import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/core/lifecycle.dart';

import 'support.dart';

/// Portable web compilation entry point.
///
/// Compiled with `fvm dart compile js test/api/web_compile_check.dart`: a
/// `dart:io`, `dart:ui` or desktop process dependency anywhere in the
/// portable runtime graph fails compilation.
void main() {
  final skeleton = testSkeleton();
  final compiled =
      AnimationGraph(
        id: 'web-smoke',
        parameterSchema: const <String>['speed'],
        skeletonFingerprint: skeleton.fingerprint,
      ).compile(
        skeleton: skeleton,
        parameters: AnimationParameters(<String, Object?>{'speed': 2.0}),
      );
  final binding = RecordingBinding(skeleton);
  final instance = compiled.createInstance(binding: binding);
  instance.step(1 / 60);
  instance.commit();
  final snapshot = instance.snapshot();
  instance.dispose();
  instance.dispose();

  final diagnostic = const Diagnostic(
    stage: 'lifecycle',
    code: 'example',
    severity: DiagnosticSeverity.info,
    message: 'portable web compile check',
  );
  // ignore: avoid_print
  print(
    jsonEncode(<String, Object?>{
      'ok': true,
      'graphId': snapshot.graphId,
      'skeletonFingerprint': snapshot.skeletonFingerprint,
      'stepCount': snapshot.stepCount,
      'state': snapshot.state.name,
      'commitCount': binding.commitCount,
      'diagnosticCode': diagnostic.toJson()['code'],
    }),
  );
}
