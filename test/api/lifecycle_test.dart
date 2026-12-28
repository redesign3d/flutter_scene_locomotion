import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/core/lifecycle.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'support.dart';

void main() {
  final skeleton = testSkeleton();
  final otherSkeleton = testSkeleton(idPrefix: 'other');

  CompiledGraph compiledGraph(SkeletonDefinition skeleton) {
    return AnimationGraph(
      id: 'locomotion',
      parameterSchema: const <String>['speed', 'grounded'],
      skeletonFingerprint: skeleton.fingerprint,
    ).compile(
      skeleton: skeleton,
      parameters: AnimationParameters(<String, Object?>{
        'speed': 1.5,
        'grounded': true,
      }),
    );
  }

  SceneLocomotionException expectDiagnostic(
    void Function() action, {
    required String stage,
    required String code,
    String? fieldPath,
    String? resourceId,
  }) {
    try {
      action();
    } on SceneLocomotionException catch (error) {
      expect(error.diagnostics, isNotEmpty);
      final diagnostic = error.diagnostics.first;
      expect(diagnostic.stage, stage);
      expect(diagnostic.code, code);
      expect(diagnostic.severity, DiagnosticSeverity.error);
      if (fieldPath != null) {
        expect(diagnostic.fieldPath, fieldPath);
      }
      if (resourceId != null) {
        expect(diagnostic.resourceId, resourceId);
      }
      expect(diagnostic.message, isNotEmpty);
      expect(diagnostic.remediation, isNotNull);
      expect(diagnostic.remediation, isNotEmpty);
      return error;
    }
    fail('Expected SceneLocomotionException with $stage/$code');
  }

  group('typed graph compile entry points', () {
    test('compiles graph against rig and parameter schema', () {
      final compiled = compiledGraph(skeleton);
      expect(compiled.graphId, 'locomotion');
      expect(compiled.skeletonFingerprint, skeleton.fingerprint);
      expect(compiled.graph.id, 'locomotion');
      expect(compiled.parameters['speed'], 1.5);
      expect(compiled.parameters['grounded'], true);

      final instance = compiled.createInstance();
      expect(instance.graph, same(compiled));
      expect(instance.state, LifecycleState.created);
    });

    test('parameters copy their input and are unmodifiable', () {
      final input = <String, Object?>{'speed': 1.0};
      final parameters = AnimationParameters(input);
      input['speed'] = 99.0;
      expect(parameters['speed'], 1.0);
      expect(parameters.isEmpty, isFalse);
      expect(() => parameters.values['speed'] = 2.0, throwsUnsupportedError);
      expect(AnimationParameters.empty.isEmpty, isTrue);
    });

    test('compile accepts empty parameters when schema is optional', () {
      final compiled = AnimationGraph(id: 'empty').compile(skeleton: skeleton);
      expect(compiled.skeletonFingerprint, skeleton.fingerprint);
      expect(compiled.parameters.isEmpty, isTrue);
    });

    test('parameterSchema copies caller input and is unmodifiable', () {
      final declared = <String>['speed'];
      final graph = AnimationGraph(id: 'g', parameterSchema: declared);
      declared.add('sneaky');

      expect(graph.parameterSchema, <String>['speed']);
      expect(() => graph.parameterSchema.add('later'), throwsUnsupportedError);
      expect(
        graph
            .compile(
              skeleton: skeleton,
              parameters: AnimationParameters(<String, Object?>{'speed': 1}),
            )
            .graphId,
        'g',
      );
      expectDiagnostic(
        () => graph.compile(
          skeleton: skeleton,
          parameters: AnimationParameters(<String, Object?>{'sneaky': 1}),
        ),
        stage: 'graph',
        code: 'unknown_parameter',
        fieldPath: 'parameters.sneaky',
        resourceId: 'g',
      );
    });

    test('rejects empty and duplicate graph ids or schema names', () {
      expectDiagnostic(
        () => AnimationGraph(id: '  ').compile(skeleton: skeleton),
        stage: 'graph',
        code: 'invalid_graph_id',
        fieldPath: 'id',
      );
      expectDiagnostic(
        () => AnimationGraph(
          id: 'g',
          parameterSchema: <String>['speed', 'speed'],
        ).compile(skeleton: skeleton),
        stage: 'graph',
        code: 'invalid_parameter_schema',
        fieldPath: 'parameterSchema[1]',
        resourceId: 'g',
      );
      expectDiagnostic(
        () => AnimationGraph(
          id: 'g',
          parameterSchema: <String>[''],
        ).compile(skeleton: skeleton),
        stage: 'graph',
        code: 'invalid_parameter_schema',
        fieldPath: 'parameterSchema[0]',
        resourceId: 'g',
      );
    });

    test('rejects unknown, non-finite and mismatched-rig compile input', () {
      final graph = AnimationGraph(id: 'g', parameterSchema: <String>['speed']);
      expectDiagnostic(
        () => graph.compile(
          skeleton: skeleton,
          parameters: AnimationParameters(<String, Object?>{'missing': 1}),
        ),
        stage: 'graph',
        code: 'unknown_parameter',
        fieldPath: 'parameters.missing',
        resourceId: 'g',
      );
      for (final value in <double>[
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        expectDiagnostic(
          () => graph.compile(
            skeleton: skeleton,
            parameters: AnimationParameters(<String, Object?>{'speed': value}),
          ),
          stage: 'graph',
          code: 'non_finite_parameter',
          fieldPath: 'parameters.speed',
          resourceId: 'g',
        );
      }
      final targeted = AnimationGraph(
        id: 'g',
        skeletonFingerprint: otherSkeleton.fingerprint,
      );
      expectDiagnostic(
        () => targeted.compile(skeleton: skeleton),
        stage: 'graph',
        code: 'skeleton_mismatch',
        fieldPath: 'skeletonFingerprint',
        resourceId: 'g',
      );
    });
  });

  group('AnimationInstance lifecycle', () {
    test('starts created, binds, steps and commits through the binding', () {
      final instance = compiledGraph(skeleton).createInstance();
      expect(instance.state, LifecycleState.created);
      expect(instance.binding, isNull);
      expect(instance.elapsedSeconds, 0);
      expect(instance.stepCount, 0);
      expect(instance.isPaused, isFalse);
      expect(instance.isDisposed, isFalse);
      expect(instance.commit(), isFalse);

      final binding = RecordingBinding(skeleton);
      instance.bind(binding);
      expect(instance.state, LifecycleState.bound);
      expect(instance.binding, same(binding));

      instance.step(1 / 120);
      instance.step(2 / 120);
      expect(instance.elapsedSeconds, closeTo(3 / 120, 1e-15));
      expect(instance.stepCount, 2);

      expect(instance.commit(), isTrue);
      expect(binding.commitCount, 1);
      expect(instance.apply(), isTrue);
      expect(binding.commitCount, 2);

      expect(binding.committedTranslations.last, <double>[
        0, 0, 0, //
        0, 1, 0,
      ]);
      expect(binding.committedRotations.last, <double>[
        0, 0, 0, 1, //
        0, 0, 0, 1,
      ]);
      expect(binding.committedScales.last, <double>[
        1, 1, 1, //
        1, 1, 1,
      ]);
      expect(binding.lastPose!.skeleton.fingerprint, skeleton.fingerprint);
    });

    test('constructor binding is validated and starts bound', () {
      final binding = RecordingBinding(skeleton);
      final instance = compiledGraph(skeleton).createInstance(binding: binding);
      expect(instance.state, LifecycleState.bound);
      expect(instance.binding, same(binding));

      expectDiagnostic(
        () => compiledGraph(
          skeleton,
        ).createInstance(binding: RecordingBinding(otherSkeleton)),
        stage: 'lifecycle',
        code: 'binding_skeleton_mismatch',
        resourceId: 'locomotion',
      );
    });

    test('seek, pause, resume and reset update clock predictably', () {
      final binding = RecordingBinding(skeleton);
      final instance = compiledGraph(skeleton).createInstance(binding: binding);

      instance.seek(2.5);
      expect(instance.elapsedSeconds, 2.5);
      expect(instance.stepCount, 0);

      instance.pause();
      expect(instance.isPaused, isTrue);
      instance.step(0.5);
      expect(instance.elapsedSeconds, 2.5);
      expect(instance.stepCount, 0);
      expectDiagnostic(
        () => instance.step(-1),
        stage: 'lifecycle',
        code: 'invalid_step_delta',
        fieldPath: 'dt',
        resourceId: 'locomotion',
      );
      instance.seek(3);
      expect(instance.elapsedSeconds, 3);

      instance.pause();
      instance.resume();
      expect(instance.isPaused, isFalse);
      instance.step(0.25);
      expect(instance.elapsedSeconds, closeTo(3.25, 1e-15));
      expect(instance.stepCount, 1);

      instance.reset();
      expect(instance.elapsedSeconds, 0);
      expect(instance.stepCount, 0);
      expect(instance.isPaused, isFalse);
      expect(instance.state, LifecycleState.bound);
      expect(instance.binding, same(binding));
      expect(instance.commit(), isTrue);
      expect(binding.commitCount, 1);
    });

    test('snapshot reports immutable lifecycle and clock state', () {
      final instance = compiledGraph(
        skeleton,
      ).createInstance(binding: RecordingBinding(skeleton));
      instance.step(1 / 60);
      instance.pause();
      final snapshot = instance.snapshot();
      expect(snapshot.graphId, 'locomotion');
      expect(snapshot.skeletonFingerprint, skeleton.fingerprint);
      expect(snapshot.state, LifecycleState.bound);
      expect(snapshot.elapsedSeconds, closeTo(1 / 60, 1e-15));
      expect(snapshot.stepCount, 1);
      expect(snapshot.paused, isTrue);
      expect(snapshot.toJson(), <String, Object?>{
        'graphId': 'locomotion',
        'skeletonFingerprint': skeleton.fingerprint,
        'state': 'bound',
        'elapsedSeconds': closeTo(1 / 60, 1e-15),
        'stepCount': 1,
        'paused': true,
      });

      instance.resume();
      instance.step(1 / 60);
      expect(snapshot.elapsedSeconds, closeTo(1 / 60, 1e-15));
      expect(snapshot.stepCount, 1);
    });

    test('rejects invalid step deltas and seek times', () {
      final instance = compiledGraph(skeleton).createInstance();
      for (final delta in <double>[
        0,
        -1,
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        expectDiagnostic(
          () => instance.step(delta),
          stage: 'lifecycle',
          code: 'invalid_step_delta',
          fieldPath: 'dt',
          resourceId: 'locomotion',
        );
      }
      for (final time in <double>[
        -0.1,
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        expectDiagnostic(
          () => instance.seek(time),
          stage: 'lifecycle',
          code: 'invalid_seek_time',
          fieldPath: 'seconds',
          resourceId: 'locomotion',
        );
      }
      expect(instance.elapsedSeconds, 0);
      expect(instance.stepCount, 0);
    });

    test('rejects unattached and mismatched bindings', () {
      final instance = compiledGraph(skeleton).createInstance();
      final unattached = RecordingBinding(skeleton, isAttached: false);
      expectDiagnostic(
        () => instance.bind(unattached),
        stage: 'lifecycle',
        code: 'binding_not_attached',
        fieldPath: 'binding.isAttached',
        resourceId: 'locomotion',
      );
      expect(instance.state, LifecycleState.created);

      final wrongRig = RecordingBinding(otherSkeleton);
      expectDiagnostic(
        () => instance.bind(wrongRig),
        stage: 'lifecycle',
        code: 'binding_skeleton_mismatch',
        fieldPath: 'binding.skeleton',
        resourceId: 'locomotion',
      );
      expect(instance.state, LifecycleState.created);
      expect(wrongRig.detachCount, 0);
    });
  });

  group('disposal', () {
    test('dispose detaches borrowed binding and double disposal is safe', () {
      final binding = RecordingBinding(skeleton);
      final instance = compiledGraph(skeleton).createInstance(binding: binding);
      expect(instance.state, LifecycleState.bound);

      instance.dispose();
      expect(instance.state, LifecycleState.disposed);
      expect(instance.isDisposed, isTrue);
      expect(instance.binding, isNull);
      expect(binding.isAttached, isFalse);
      expect(binding.detachCount, 1);

      instance.dispose();
      expect(binding.detachCount, 1);
      expect(instance.state, LifecycleState.disposed);
    });

    test('operations after disposal fail with structured diagnostics', () {
      final binding = RecordingBinding(skeleton);
      final instance = compiledGraph(skeleton).createInstance(binding: binding);
      instance.step(1 / 120);
      instance.dispose();
      final other = RecordingBinding(skeleton);

      final actions = <String, void Function()>{
        'step': () => instance.step(1 / 120),
        'seek': () => instance.seek(1),
        'reset': instance.reset,
        'pause': instance.pause,
        'resume': instance.resume,
        'bind': () => instance.bind(other),
        'detach': instance.detach,
        'commit': instance.commit,
        'apply': instance.apply,
      };
      for (final entry in actions.entries) {
        expectDiagnostic(
          entry.value,
          stage: 'lifecycle',
          code: 'disposed_instance',
          resourceId: 'locomotion',
        );
      }
      expect(instance.elapsedSeconds, closeTo(1 / 120, 1e-15));
      expect(instance.stepCount, 1);
      expect(instance.state, LifecycleState.disposed);
      expect(binding.commitCount, 0);
      expect(binding.detachCount, 1);
      expect(other.detachCount, 0);
      expect(other.commitCount, 0);
      expect(other.isAttached, isTrue);

      final snapshot = instance.snapshot();
      expect(snapshot.state, LifecycleState.disposed);
      expect(snapshot.toJson()['state'], 'disposed');
    });

    test('independent instances have independent clocks and disposal', () {
      final compiled = compiledGraph(skeleton);
      final bindingA = RecordingBinding(skeleton);
      final bindingB = RecordingBinding(skeleton);
      final instanceA = compiled.createInstance(binding: bindingA);
      final instanceB = compiled.createInstance(binding: bindingB);

      instanceA.step(1 / 120);
      instanceA.step(1 / 120);
      instanceB.step(1 / 120);
      expect(instanceA.stepCount, 2);
      expect(instanceB.stepCount, 1);

      instanceA.dispose();
      expect(instanceA.state, LifecycleState.disposed);
      expect(bindingA.detachCount, 1);
      expect(bindingA.commitCount, 0);
      expect(instanceB.state, LifecycleState.bound);
      expect(bindingB.isAttached, isTrue);
      expect(bindingB.detachCount, 0);

      instanceB.step(1 / 120);
      expect(instanceB.stepCount, 2);
      expect(instanceB.commit(), isTrue);
      expect(bindingB.commitCount, 1);
      expect(bindingA.commitCount, 0);
      expect(bindingA.detachCount, 1);
      expect(instanceB.elapsedSeconds, closeTo(2 / 120, 1e-15));
      expect(instanceA.elapsedSeconds, closeTo(2 / 120, 1e-15));
    });
  });

  group('binding loss, detach and rebind', () {
    test('lost binding is dropped without writing and can be rebound', () {
      final first = RecordingBinding(skeleton);
      final instance = compiledGraph(skeleton).createInstance(binding: first);
      instance.step(1 / 120);

      first.loseAttachment();
      expect(instance.state, LifecycleState.created);
      expect(instance.commit(), isFalse);
      expect(first.commitCount, 0);
      expect(instance.binding, isNull);
      expect(instance.state, LifecycleState.created);

      final second = RecordingBinding(skeleton);
      instance.bind(second);
      expect(instance.state, LifecycleState.bound);
      expect(instance.commit(), isTrue);
      expect(second.commitCount, 1);
      expect(first.commitCount, 0);
      expect(first.detachCount, 0);
    });

    test('detach restores binding, releases it and allows rebind', () {
      final first = RecordingBinding(skeleton);
      final instance = compiledGraph(skeleton).createInstance(binding: first);

      instance.detach();
      expect(first.isAttached, isFalse);
      expect(first.detachCount, 1);
      expect(instance.binding, isNull);
      expect(instance.state, LifecycleState.created);
      expect(instance.commit(), isFalse);

      instance.detach();
      expect(first.detachCount, 1);

      final second = RecordingBinding(skeleton);
      instance.bind(second);
      expect(instance.state, LifecycleState.bound);
      instance.step(1 / 120);
      expect(instance.commit(), isTrue);
      expect(second.commitCount, 1);
      expect(first.commitCount, 0);
    });

    test('safe rebind validates first and detaches the previous binding', () {
      final first = RecordingBinding(skeleton);
      final second = RecordingBinding(skeleton);
      final instance = compiledGraph(skeleton).createInstance(binding: first);

      instance.bind(second);
      expect(first.isAttached, isFalse);
      expect(first.detachCount, 1);
      expect(instance.state, LifecycleState.bound);
      expect(instance.binding, same(second));

      instance.step(1 / 120);
      expect(instance.commit(), isTrue);
      expect(second.commitCount, 1);
      expect(first.commitCount, 0);

      final wrongRig = RecordingBinding(otherSkeleton);
      final detached = RecordingBinding(skeleton, isAttached: false);
      expectDiagnostic(
        () => instance.bind(wrongRig),
        stage: 'lifecycle',
        code: 'binding_skeleton_mismatch',
        resourceId: 'locomotion',
      );
      expectDiagnostic(
        () => instance.bind(detached),
        stage: 'lifecycle',
        code: 'binding_not_attached',
        resourceId: 'locomotion',
      );
      expect(instance.binding, same(second));
      expect(second.isAttached, isTrue);
      expect(second.detachCount, 0);
      expect(instance.state, LifecycleState.bound);
      expect(instance.commit(), isTrue);
      expect(second.commitCount, 2);

      instance.bind(second);
      expect(second.detachCount, 0);
      expect(instance.binding, same(second));
    });
  });
}
