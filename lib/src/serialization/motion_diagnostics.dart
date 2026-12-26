import '../core/diagnostics.dart';

/// Builds and throws the structured exception used for every format failure.
Never throwMotionFormatError(
  String code,
  String message, {
  String? fieldPath,
  String? resourceId,
  String? remediation,
}) {
  throw SceneLocomotionException(<Diagnostic>[
    Diagnostic(
      stage: 'serialization',
      code: code,
      severity: DiagnosticSeverity.error,
      message: message,
      fieldPath: fieldPath,
      resourceId: resourceId,
      remediation: remediation,
    ),
  ], message: message);
}
