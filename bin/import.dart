import 'dart:async';
import 'dart:io';

import 'package:args/args.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/import/import_config.dart';
import 'package:flutter_scene_locomotion/src/import/import_paths.dart';
import 'package:flutter_scene_locomotion/src/import/import_pipeline.dart';
import 'package:flutter_scene_locomotion/src/import/import_report.dart';

const String _usage = '''
Usage: dart run flutter_scene_locomotion:import [options]

Imports one character skeleton plus animation sources and publishes an
animation-only motion library (character.glb, skeleton.json, library.json,
clips/<id>.motion and import-report.json).

Options:
  --config <path>       Versioned JSON configuration file (schemaVersion 1)
  --skeleton <path>     Character skeleton source (.fbx, .glb or .gltf)
  --animations <path>   Animation source file or directory (repeatable)
  --output <path>       Output directory (required)
  --profile <name>      Rig profile (default: mixamo)
  --blender <path>      Blender executable for FBX sources
  --progress          Announce when the configured import starts
  --dry-run             List selected takes and write no assets
  --strict              Promote unresolved warnings to errors
  --force               Bypass the import cache and reconvert every output
  --report <path>       Report path inside the output directory
                        (default: <output>/import-report.json)
  -h, --help            Show this help

Precedence: explicit CLI flags > configuration file > documented defaults.
Relative CLI paths resolve from the current directory; relative config paths
resolve from the configuration file directory.

Exit codes: 0 success, 1 import failure, 2 usage or configuration error.
''';

Future<void> main(List<String> args) async {
  final cancel = ImportCancelToken();
  StreamSubscription<ProcessSignal>? subscription;
  try {
    subscription = ProcessSignal.sigint.watch().listen((_) {
      cancel.cancel();
    });
  } catch (_) {
    // Platforms without SIGINT streams still support API cancellation.
  }
  try {
    exitCode = await runImportCli(
      args,
      out: stdout,
      err: stderr,
      cancel: cancel,
    );
  } finally {
    await subscription?.cancel();
  }
}

/// Testable CLI body. Returns the process exit code.
///
/// [workingDirectory] overrides the directory used to resolve relative CLI
/// paths (defaults to [Directory.current]). [cancel] requests cooperative
/// cancellation (SIGINT is wired to an internal token in [main]); a cancelled
/// run exits `1` with `import.cancelled` and leaves previous outputs intact.
Future<int> runImportCli(
  List<String> args, {
  StringSink? out,
  StringSink? err,
  String? workingDirectory,
  ImportCancelToken? cancel,
}) async {
  final stdoutSink = out ?? stdout;
  final stderrSink = err ?? stderr;
  final parser = ArgParser()
    ..addOption('config', valueHelp: 'path')
    ..addOption('skeleton', valueHelp: 'path')
    ..addMultiOption('animations', valueHelp: 'path')
    ..addOption('output', valueHelp: 'path')
    ..addOption('profile', valueHelp: 'name')
    ..addOption('blender', valueHelp: 'path')
    ..addFlag('progress', negatable: false)
    ..addFlag('dry-run', negatable: false)
    ..addFlag('strict', negatable: false)
    ..addFlag('force', negatable: false)
    ..addOption('report', valueHelp: 'path')
    ..addFlag('help', abbr: 'h', negatable: false);

  final ArgResults results;
  try {
    results = parser.parse(args);
  } on FormatException catch (error) {
    stderrSink.writeln('error: ${error.message}');
    stderrSink.write(_usage);
    return 2;
  }
  if (results['help'] as bool) {
    stdoutSink.write(_usage);
    return 0;
  }
  if (results.rest.isNotEmpty) {
    stderrSink.writeln('error: unexpected argument "${results.rest.first}"');
    stderrSink.write(_usage);
    return 2;
  }

  final animations = results.wasParsed('animations')
      ? List<String>.unmodifiable(
          (results['animations'] as List<String>).cast<String>(),
        )
      : null;
  final overrides = ImportCliOverrides(
    configPath: results['config'] as String?,
    skeleton: results['skeleton'] as String?,
    animations: animations,
    output: results['output'] as String?,
    profile: results['profile'] as String?,
    blender: results['blender'] as String?,
    report: results['report'] as String?,
    strict: results.wasParsed('strict') ? true : null,
    force: results.wasParsed('force') ? true : null,
    dryRun: results.wasParsed('dry-run') ? true : null,
  );

  final ImportConfig config;
  try {
    config = await resolveImportConfig(
      cli: overrides,
      workingDirectory: workingDirectory,
    );
  } on SceneLocomotionException catch (error) {
    _printDiagnostics(error.diagnostics, stderrSink, prefix: 'error');
    if (error.message.isNotEmpty) {
      stderrSink.writeln('error: ${error.message}');
    }
    return 2;
  }

  if (results['progress'] as bool) {
    stdoutSink.writeln('import.started');
    if (stdoutSink is IOSink) await stdoutSink.flush();
  }
  final ImportRunResult result;
  try {
    result = await ImportRunner.run(config, cancel: cancel);
  } on SceneLocomotionException catch (error) {
    _printDiagnostics(error.diagnostics, stderrSink, prefix: 'error');
    return 1;
  }
  final report = result.report;

  if (config.dryRun) {
    for (final take in report.takes) {
      stdoutSink.writeln(
        'dry-run: clip=${take.clipId} source=${take.source} '
        'take=${take.takeName} result=${take.result}',
      );
    }
    _printWarnings(report, stderrSink);
    if (result.exitCode != 0) {
      _printErrorDiagnostics(report, stderrSink);
      return result.exitCode;
    }
    stdoutSink.writeln(
      'dry-run: ${report.takes.length} take(s) selected; no assets written',
    );
    return 0;
  }

  if (result.exitCode != 0) {
    _printErrorDiagnostics(report, stderrSink);
    return result.exitCode;
  }

  _printWarnings(report, stderrSink);
  stdoutSink.writeln(
    'imported ${report.takes.length} clip(s) to '
    '${importNormalizePath(report.outputDirectory)}',
  );
  for (final take in report.takes) {
    stdoutSink.writeln('clip ${take.clipId}: clips/${take.clipId}.motion');
  }
  stdoutSink.writeln('report: ${importNormalizePath(config.reportPath)}');
  return 0;
}

void _printWarnings(ImportReport report, StringSink err) {
  final printed = <String>{};
  for (final diagnostic in _allDiagnostics(report)) {
    if (diagnostic.severity != DiagnosticSeverity.warning) continue;
    final line = _formatDiagnostic(diagnostic);
    if (printed.add(line)) err.writeln('warning: $line');
  }
}

void _printErrorDiagnostics(ImportReport report, StringSink err) {
  final printed = <String>{};
  for (final diagnostic in _allDiagnostics(report)) {
    if (diagnostic.severity != DiagnosticSeverity.error) continue;
    final line = _formatDiagnostic(diagnostic);
    if (printed.add(line)) err.writeln('error: $line');
  }
  if (printed.isEmpty) {
    err.writeln('error: import failed');
  }
  final sourceIds = <String>{};
  for (final diagnostic in _allDiagnostics(report)) {
    if (diagnostic.severity == DiagnosticSeverity.error) {
      sourceIds.add(diagnostic.code);
    }
  }
  if (sourceIds.isNotEmpty) {
    err.writeln('error codes: ${sourceIds.join(', ')}');
  }
}

Iterable<Diagnostic> _allDiagnostics(ImportReport report) sync* {
  yield* report.diagnostics;
  for (final source in report.sources) {
    yield* source.diagnostics;
  }
  for (final take in report.takes) {
    yield* take.diagnostics;
  }
}

String _formatDiagnostic(Diagnostic diagnostic) {
  final location = diagnostic.fieldPath == null
      ? ''
      : ' (${diagnostic.fieldPath})';
  final resource = diagnostic.resourceId == null
      ? ''
      : ' [${diagnostic.resourceId}]';
  return '[${diagnostic.stage}/${diagnostic.code}]$resource '
      '${diagnostic.message}$location';
}

void _printDiagnostics(
  Iterable<Diagnostic> diagnostics,
  StringSink err, {
  String prefix = 'error',
}) {
  for (final diagnostic in diagnostics) {
    err.writeln('$prefix: ${_formatDiagnostic(diagnostic)}');
    if (diagnostic.remediation != null) {
      err.writeln('  fix: ${diagnostic.remediation}');
    }
  }
}
