import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Diagnostic', () {
    test('serializes all identity, location and remediation fields', () {
      const diagnostic = Diagnostic(
        stage: 'lifecycle',
        code: 'disposed_instance',
        severity: DiagnosticSeverity.error,
        message: 'Cannot step a disposed instance.',
        resourceId: 'locomotion',
        nodeId: 'node-7',
        fieldPath: 'dt',
        remediation: 'Create a new instance.',
      );

      expect(diagnostic.toJson(), <String, Object?>{
        'stage': 'lifecycle',
        'code': 'disposed_instance',
        'severity': 'error',
        'message': 'Cannot step a disposed instance.',
        'resourceId': 'locomotion',
        'nodeId': 'node-7',
        'fieldPath': 'dt',
        'remediation': 'Create a new instance.',
      });
    });

    test('omits absent optional locations from JSON', () {
      const diagnostic = Diagnostic(
        stage: 'graph',
        code: 'invalid_graph_id',
        severity: DiagnosticSeverity.warning,
        message: 'Graph id is empty.',
      );

      final json = diagnostic.toJson();
      expect(json.keys, <String>['stage', 'code', 'severity', 'message']);
      expect(json['severity'], 'warning');
      expect(json.containsKey('resourceId'), isFalse);
      expect(json.containsKey('nodeId'), isFalse);
      expect(json.containsKey('fieldPath'), isFalse);
      expect(json.containsKey('remediation'), isFalse);
    });

    test('severity names are stable', () {
      expect(DiagnosticSeverity.values.map((value) => value.name), <String>[
        'info',
        'warning',
        'error',
      ]);
    });
  });

  group('SceneLocomotionException', () {
    test('carries an unmodifiable diagnostics list and readable message', () {
      final source = <Diagnostic>[
        const Diagnostic(
          stage: 'lifecycle',
          code: 'disposed_instance',
          severity: DiagnosticSeverity.error,
          message: 'Cannot step a disposed instance.',
        ),
      ];
      final exception = SceneLocomotionException(source, message: 'stopped');
      source.clear();

      expect(exception.diagnostics, hasLength(1));
      expect(exception.message, 'stopped');
      expect(
        () => exception.diagnostics.add(
          source.firstOrNull ??
              const Diagnostic(
                stage: 'x',
                code: 'y',
                severity: DiagnosticSeverity.info,
                message: 'z',
              ),
        ),
        throwsUnsupportedError,
      );
      expect(exception.toString(), contains('lifecycle/disposed_instance'));
      expect(exception.toString(), contains('Cannot step'));
    });

    test('is an Exception and supports an empty message', () {
      final exception = SceneLocomotionException(const <Diagnostic>[
        Diagnostic(
          stage: 'graph',
          code: 'unknown_parameter',
          severity: DiagnosticSeverity.error,
          message: 'Missing parameter.',
        ),
      ]);
      expect(exception, isA<Exception>());
      expect(exception.toString(), startsWith('SceneLocomotionException ('));
    });
  });
}
