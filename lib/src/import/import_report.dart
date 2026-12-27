/// Machine-readable import report model written to `import-report.json`.
///
/// The report schema (version 1) is documented in `doc/import.md`. Every
/// source, selected take, resolved clip ID, effective settings, tool version,
/// result, diagnostic and published output hash is recorded so a failed or
/// partial conversion is actionable without reading CLI logs.
library;

import '../core/diagnostics.dart';

/// Schema version of `import-report.json`.
const int importReportSchemaVersion = 1;

/// One published output file relative to the output directory.
final class ImportOutputArtifact {
  const ImportOutputArtifact({
    required this.path,
    required this.byteLength,
    required this.sha256,
  });

  /// Output-relative path using `/` separators.
  final String path;
  final int byteLength;

  /// Lowercase SHA-256 hex digest of the published file bytes.
  final String sha256;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'byteLength': byteLength,
    'sha256': sha256,
  };
}

/// Report for one selected take and its resulting clip.
final class ImportTakeReport {
  const ImportTakeReport({
    required this.source,
    required this.takeId,
    required this.takeName,
    required this.clipId,
    required this.profile,
    required this.result,
    required this.settings,
    this.classification,
    this.mappingConfidence,
    this.durationSeconds,
    this.sourceFps,
    this.frameCount,
    this.output,
    this.metadata = const <String, Object?>{},
    this.diagnostics = const <Diagnostic>[],
  });

  /// Absolute source file path.
  final String source;
  final String takeId;
  final String takeName;
  final String clipId;
  final String profile;

  /// `succeeded`, `failed` or `planned` (dry run).
  final String result;
  final Map<String, Object?> settings;
  final String? classification;
  final double? mappingConfidence;
  final double? durationSeconds;
  final double? sourceFps;
  final int? frameCount;

  /// Published output summary (`path`, `byteLength`, `sha256`, `contentId`).
  final Map<String, Object?>? output;

  /// Root/contact/compression/tag metadata carried by the clip.
  final Map<String, Object?> metadata;
  final List<Diagnostic> diagnostics;

  /// Returns a copy with the published [output] summary attached.
  ImportTakeReport withOutput(Map<String, Object?> output) => ImportTakeReport(
    source: source,
    takeId: takeId,
    takeName: takeName,
    clipId: clipId,
    profile: profile,
    result: result,
    settings: settings,
    classification: classification,
    mappingConfidence: mappingConfidence,
    durationSeconds: durationSeconds,
    sourceFps: sourceFps,
    frameCount: frameCount,
    output: output,
    metadata: metadata,
    diagnostics: diagnostics,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'source': source,
    'takeId': takeId,
    'takeName': takeName,
    'clipId': clipId,
    'profile': profile,
    'result': result,
    if (classification != null) 'classification': classification,
    if (mappingConfidence != null) 'mappingConfidence': mappingConfidence,
    if (durationSeconds != null) 'durationSeconds': durationSeconds,
    if (sourceFps != null) 'sourceFps': sourceFps,
    if (frameCount != null) 'frameCount': frameCount,
    'settings': settings,
    if (output != null) 'output': output,
    'metadata': metadata,
    'diagnostics': <Object?>[
      for (final diagnostic in diagnostics) diagnostic.toJson(),
    ],
  };
}

/// Report for one source file.
final class ImportSourceReport {
  const ImportSourceReport({
    required this.path,
    required this.format,
    required this.role,
    required this.result,
    this.takeIds = const <String>[],
    this.diagnostics = const <Diagnostic>[],
  });

  final String path;
  final String format;

  /// `skeleton`, `animations` or `skeleton+animations`.
  final String role;

  /// `succeeded`, `failed` or `planned`.
  final String result;

  /// Clip IDs (or take IDs when no clip ID was assigned) selected from this
  /// source, in processing order.
  final List<String> takeIds;
  final List<Diagnostic> diagnostics;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'format': format,
    'role': role,
    'result': result,
    'takes': List<String>.of(takeIds),
    'diagnostics': <Object?>[
      for (final diagnostic in diagnostics) diagnostic.toJson(),
    ],
  };
}

/// Complete import report.
final class ImportReport {
  const ImportReport({
    required this.result,
    required this.dryRun,
    required this.strict,
    required this.force,
    required this.profile,
    required this.outputDirectory,
    required this.settings,
    required this.toolVersions,
    required this.skeleton,
    required this.sources,
    required this.takes,
    required this.outputs,
    required this.diagnostics,
    this.schemaVersion = importReportSchemaVersion,
  });

  final int schemaVersion;

  /// Top-level `succeeded`, `failed` or `planned` (dry run).
  final String result;
  final bool dryRun;
  final bool strict;
  final bool force;
  final String profile;
  final String outputDirectory;
  final Map<String, Object?> settings;
  final Map<String, Object?> toolVersions;

  /// Skeleton source summary (`source`, `format`, `fingerprint`, ...).
  final Map<String, Object?>? skeleton;
  final List<ImportSourceReport> sources;
  final List<ImportTakeReport> takes;
  final List<ImportOutputArtifact> outputs;
  final List<Diagnostic> diagnostics;

  /// Unique error-severity diagnostic codes in first-seen order.
  List<String> get errorCodes {
    final codes = <String>[];
    void collect(Iterable<Diagnostic> diagnostics) {
      for (final diagnostic in diagnostics) {
        if (diagnostic.severity == DiagnosticSeverity.error &&
            !codes.contains(diagnostic.code)) {
          codes.add(diagnostic.code);
        }
      }
    }

    collect(diagnostics);
    for (final source in sources) {
      collect(source.diagnostics);
    }
    for (final take in takes) {
      collect(take.diagnostics);
    }
    return List<String>.unmodifiable(codes);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': schemaVersion,
    'result': result,
    'dryRun': dryRun,
    'strict': strict,
    'force': force,
    'profile': profile,
    'output': outputDirectory,
    'settings': settings,
    'toolVersions': toolVersions,
    if (skeleton != null) 'skeleton': skeleton,
    'sources': <Object?>[for (final source in sources) source.toJson()],
    'takes': <Object?>[for (final take in takes) take.toJson()],
    'outputs': <Object?>[for (final output in outputs) output.toJson()],
    'diagnostics': <Object?>[
      for (final diagnostic in diagnostics) diagnostic.toJson(),
    ],
    'errorCodes': errorCodes,
  };
}

/// Result of running the import pipeline or CLI.
final class ImportRunResult {
  const ImportRunResult({required this.exitCode, required this.report});

  /// Process exit code: `0` success, `1` import failure, `2` usage/config.
  final int exitCode;
  final ImportReport report;
}
