import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_clip_codec.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_json.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_manifest.dart';

const String _usage = '''
Usage: dart run bin/inspect_motion.dart <clip.motion | manifest.json> [--json]

Validates and prints a motion clip payload or a motion manifest.
Manifest inspection never opens or decodes clip payloads.
''';

Future<void> main(List<String> args) async {
  exitCode = await runInspectMotion(args);
}

/// Testable command body. Returns the process exit code.
Future<int> runInspectMotion(
  List<String> args, {
  StringSink? out,
  StringSink? err,
}) async {
  final stdoutSink = out ?? stdout;
  final stderrSink = err ?? stderr;
  var jsonOutput = false;
  String? path;
  for (final arg in args) {
    if (arg == '--help' || arg == '-h') {
      stdoutSink.write(_usage);
      return 0;
    }
    if (arg == '--json') {
      jsonOutput = true;
      continue;
    }
    if (arg.startsWith('-')) {
      stderrSink.writeln('error: unknown option "$arg"');
      stderrSink.write(_usage);
      return 2;
    }
    if (path != null) {
      stderrSink.writeln('error: expected exactly one input path');
      stderrSink.write(_usage);
      return 2;
    }
    path = arg;
  }
  if (path == null) {
    stderrSink.write(_usage);
    return 2;
  }

  final Uint8List bytes;
  try {
    bytes = await File(path).readAsBytes();
  } on FileSystemException catch (error) {
    stderrSink.writeln('error: cannot read "$path": ${error.message}');
    return 1;
  }

  if (_looksLikeClip(bytes)) {
    try {
      final info = MotionClipCodec.inspect(bytes);
      if (jsonOutput) {
        stdoutSink.writeln(
          canonicalMotionJsonEncode(<String, Object?>{
            'kind': 'clip',
            'path': path,
            ...info,
          }),
        );
      } else {
        _printClip(path, info, stdoutSink);
      }
      return 0;
    } on SceneLocomotionException catch (error) {
      _printFailure(path, error, stderrSink);
      return 1;
    }
  }

  final String text;
  try {
    text = utf8.decode(bytes, allowMalformed: false);
  } on FormatException {
    stderrSink.writeln(
      'error: "$path" is neither a SLMOTION clip nor UTF-8 JSON',
    );
    return 1;
  }
  try {
    final manifest = MotionManifest.fromJsonString(text);
    if (jsonOutput) {
      stdoutSink.writeln(manifest.toJsonString());
    } else {
      _printManifest(path, manifest, stdoutSink);
    }
    return 0;
  } on SceneLocomotionException catch (error) {
    _printFailure(path, error, stderrSink);
    return 1;
  }
}

bool _looksLikeClip(Uint8List bytes) {
  if (bytes.length < 8) return false;
  const magic = 'SLMOTION';
  for (var i = 0; i < magic.length; i++) {
    if (bytes[i] != magic.codeUnitAt(i)) return false;
  }
  return true;
}

void _printFailure(
  String path,
  SceneLocomotionException error,
  StringSink err,
) {
  err.writeln('error: $path: ${error.message.isEmpty ? error : error.message}');
  for (final diagnostic in error.diagnostics) {
    final location = diagnostic.fieldPath == null
        ? ''
        : ' (${diagnostic.fieldPath})';
    err.writeln(
      '  [${diagnostic.stage}/${diagnostic.code}] ${diagnostic.message}'
      '$location',
    );
    if (diagnostic.remediation != null) {
      err.writeln('    fix: ${diagnostic.remediation}');
    }
  }
}

void _printClip(String path, Map<String, Object?> info, StringSink out) {
  final counts = info['counts']! as Map<String, Object?>;
  out.writeln('Motion clip');
  out.writeln('  file: $path');
  out.writeln('  format: ${info['magic']} ${info['major']}.${info['minor']}');
  out.writeln('  contentId: ${info['contentId']}');
  out.writeln('  byteLength: ${info['byteLength']}');
  out.writeln('  id: ${info['id']}');
  out.writeln('  skeletonFingerprint: ${info['skeletonFingerprint']}');
  out.writeln('  duration: ${info['duration']} s');
  final units = info['units']! as Map<String, Object?>;
  out.writeln(
    '  units: time=${units['time']} length=${units['length']} '
    'angle=${units['angle']}',
  );
  out.writeln(
    '  sourceTimebase: '
    '${canonicalMotionJsonEncode(info['sourceTimebase'])}',
  );
  out.writeln('  rootPolicy: ${info['rootPolicy']}');
  out.writeln(
    '  metadataReferences: '
    '${canonicalMotionJsonEncode(info['metadataReferences'])}',
  );
  out.writeln('  metadata: ${canonicalMotionJsonEncode(info['metadata'])}');
  out.writeln(
    '  counts: tracks=${counts['tracks']} curves=${counts['curves']} '
    'markers=${counts['markers']} '
    'contactWindows=${counts['contactWindows']} '
    'rootTrack=${counts['hasRootTrack']}',
  );
  out.writeln('  sections:');
  for (final section
      in (info['sections']! as List<Object?>).cast<Map<String, Object?>>()) {
    out.writeln(
      '    ${(section['name']! as String).padRight(10)} '
      'id=${section['id']} offset=${section['offset']} '
      'length=${section['length']} count=${section['count']} '
      'stride=${section['stride']} codec=${section['codec']}',
    );
  }
  final tracks = (info['tracks']! as List<Object?>)
      .cast<Map<String, Object?>>();
  if (tracks.isEmpty) {
    out.writeln('  tracks: none');
  } else {
    out.writeln('  tracks:');
    for (var i = 0; i < tracks.length; i++) {
      final track = tracks[i];
      out.writeln(
        '    [$i] joint=${track['jointIndex']} channel=${track['channel']} '
        'interpolation=${track['interpolation']} keys=${track['keys']} '
        'components=${track['components']}',
      );
    }
  }
  final rootTrack = info['rootTrack'];
  if (rootTrack is Map<String, Object?>) {
    out.writeln(
      '  rootTrack: joint=${rootTrack['jointIndex']} keys=${rootTrack['keys']}',
    );
  } else {
    out.writeln('  rootTrack: none');
  }
}

void _printManifest(String path, MotionManifest manifest, StringSink out) {
  out.writeln('Motion manifest');
  out.writeln('  file: $path');
  out.writeln('  schemaVersion: ${manifest.schemaVersion}');
  out.writeln('  skeletonFingerprint: ${manifest.skeletonFingerprint}');
  out.writeln('  clips: ${manifest.clips.length}');
  out.writeln('  metadata: ${canonicalMotionJsonEncode(manifest.metadata)}');
  out.writeln('  entries (manifest only; no payload decoded):');
  for (final clip in manifest.clips) {
    out.writeln(
      '    ${clip.id} path=${clip.path} contentId=${clip.contentId} '
      'byteLength=${clip.byteLength} duration=${clip.duration} '
      'metadata=${canonicalMotionJsonEncode(clip.metadata)}',
    );
  }
}
