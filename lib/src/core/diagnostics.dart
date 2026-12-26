/// Severity of a structured runtime diagnostic.
enum DiagnosticSeverity { info, warning, error }

/// One stable, machine-readable diagnosis produced by the runtime.
///
/// [stage] names the pipeline phase (`lifecycle`, `graph`, `binding`,
/// `parameters`, ...), [code] is a stable identifier within that stage, and the
/// optional locations point at the offending resource, node, or field.
final class Diagnostic {
  const Diagnostic({
    required this.stage,
    required this.code,
    required this.severity,
    required this.message,
    this.resourceId,
    this.nodeId,
    this.fieldPath,
    this.remediation,
  });

  final String stage;
  final String code;
  final DiagnosticSeverity severity;
  final String message;
  final String? resourceId;
  final String? nodeId;
  final String? fieldPath;
  final String? remediation;

  Map<String, Object?> toJson() => <String, Object?>{
    'stage': stage,
    'code': code,
    'severity': severity.name,
    'message': message,
    if (resourceId != null) 'resourceId': resourceId,
    if (nodeId != null) 'nodeId': nodeId,
    if (fieldPath != null) 'fieldPath': fieldPath,
    if (remediation != null) 'remediation': remediation,
  };
}

/// Exception carrying one or more structured [Diagnostic] entries.
final class SceneLocomotionException implements Exception {
  SceneLocomotionException(List<Diagnostic> diagnostics, {this.message = ''})
    : diagnostics = List<Diagnostic>.unmodifiable(diagnostics);

  final List<Diagnostic> diagnostics;
  final String message;

  @override
  String toString() {
    final prefix = message.isEmpty
        ? 'SceneLocomotionException'
        : 'SceneLocomotionException: $message';
    final details = diagnostics
        .map(
          (diagnostic) =>
              '[${diagnostic.severity.name}] ${diagnostic.stage}/${diagnostic.code}: '
              '${diagnostic.message}',
        )
        .join('; ');
    return details.isEmpty ? prefix : '$prefix ($details)';
  }
}
