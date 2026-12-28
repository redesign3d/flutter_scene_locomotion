import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_clip_codec.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_manifest.dart';

import '../../bin/inspect_motion.dart' as cli;
import 'motion_fixtures.dart';

/// Locates the real Dart executable without assuming FVM is installed.
///
/// Hosted CI (subosito/flutter-action) exposes the Flutter SDK rather than
/// `fvm`. Prefer FLUTTER_ROOT, then walk up from the resolved Flutter tool
/// executable to the SDK root, and finally fall back to `dart` from PATH.
String _dartExecutable() {
  final executableName = Platform.isWindows ? 'dart.exe' : 'dart';
  String candidate(String sdkRoot) => <String>[
    sdkRoot,
    'bin',
    'cache',
    'dart-sdk',
    'bin',
    executableName,
  ].join(Platform.pathSeparator);

  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null && flutterRoot.isNotEmpty) {
    final path = candidate(flutterRoot);
    if (File(path).existsSync()) return path;
  }

  var directory = File(Platform.resolvedExecutable).parent;
  while (true) {
    final path = candidate(directory.path);
    if (File(path).existsSync()) return path;
    final parent = directory.parent;
    if (parent.path == directory.path) break;
    directory = parent;
  }

  return 'dart';
}

void main() {
  const walkFixture = 'test/serialization/fixtures/clips/walk_rich.motion';
  const manifestFixture = 'test/serialization/fixtures/motion_manifest.json';

  group('inspect_motion CLI', () {
    test('prints human-readable clip inspection', () async {
      final out = StringBuffer();
      final err = StringBuffer();
      final code = await cli.runInspectMotion(
        <String>[walkFixture],
        out: out,
        err: err,
      );
      expect(code, 0);
      expect(err.toString(), isEmpty);
      final text = out.toString();
      expect(text, contains('Motion clip'));
      expect(text, contains('file: $walkFixture'));
      expect(text, contains('format: SLMOTION 1.0'));
      expect(text, contains('id: walk_rich'));
      expect(text, contains('duration: 2.0 s'));
      expect(text, contains('rootPolicy: rootTrack'));
      expect(
        text,
        contains(
          'sourceTimebase: {"fps":30,"kind":"frames","nativeStartFrame":5}',
        ),
      );
      expect(
        text,
        contains(
          'counts: tracks=5 curves=2 markers=3 contactWindows=2 rootTrack=true',
        ),
      );
      expect(text, contains('META'));
      expect(text, contains('DATA'));
      expect(text, contains('channel=translation interpolation=linear keys=4'));
      expect(
        text,
        contains('channel=rotation interpolation=cubicSpline keys=4'),
      );
      expect(text, contains('rootTrack: joint=0 keys=3'));
    });

    test('--json returns canonical inspect data', () async {
      final out = StringBuffer();
      final err = StringBuffer();
      final code = await cli.runInspectMotion(
        <String>[walkFixture, '--json'],
        out: out,
        err: err,
      );
      expect(code, 0);
      expect(err.toString(), isEmpty);
      final decoded = (jsonDecode(out.toString()) as Map<Object?, Object?>)
          .cast<String, Object?>();
      final bytes = File(walkFixture).readAsBytesSync();
      final info = MotionClipCodec.inspect(bytes);
      expect(decoded['kind'], 'clip');
      expect(decoded['path'], walkFixture);
      expect(decoded['id'], info['id']);
      expect(decoded['contentId'], info['contentId']);
      expect(decoded['byteLength'], bytes.length);
      expect(decoded['counts'], info['counts']);
    });

    test('manifest inspection loads zero payloads', () async {
      final out = StringBuffer();
      final err = StringBuffer();
      final code = await cli.runInspectMotion(
        <String>[manifestFixture],
        out: out,
        err: err,
      );
      expect(code, 0);
      expect(err.toString(), isEmpty);
      final text = out.toString();
      expect(text, contains('Motion manifest'));
      expect(text, contains('schemaVersion: 1'));
      expect(text, contains('clips: 3'));
      expect(text, contains('walk_rich path=clips/walk_rich.motion'));
      expect(text, contains('manifest only; no payload decoded'));

      // A manifest whose payload paths do not exist is still inspectable:
      // manifest inspection never opens/decodes payload files.
      final tempDir = Directory.systemTemp.createTempSync('sl006_cli_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final manifest = MotionManifest(
        skeletonFingerprint: buildSerializationSkeleton().fingerprint,
        clips: const <MotionClipEntry>[
          MotionClipEntry(
            id: 'absent_clip',
            path: 'clips/does_not_exist.motion',
            contentId: 'absent-content-id',
            byteLength: 1024,
            duration: 2.5,
          ),
        ],
      );
      final manifestPath = '${tempDir.path}/motion_manifest.json';
      File(manifestPath).writeAsStringSync(manifest.toJsonString());
      final manifestOut = StringBuffer();
      final manifestErr = StringBuffer();
      final manifestCode = await cli.runInspectMotion(
        <String>[manifestPath],
        out: manifestOut,
        err: manifestErr,
      );
      expect(manifestCode, 0);
      expect(manifestErr.toString(), isEmpty);
      expect(manifestOut.toString(), contains('absent_clip'));
      expect(manifestOut.toString(), contains('clips/does_not_exist.motion'));
      expect(manifestOut.toString(), contains('clips: 1'));

      final jsonOut = StringBuffer();
      final jsonCode = await cli.runInspectMotion(
        <String>[manifestPath, '--json'],
        out: jsonOut,
        err: StringBuffer(),
      );
      expect(jsonCode, 0);
      expect(jsonOut.toString().trim(), manifest.toJsonString());
    });

    test('invalid inputs exit non-zero with diagnostic output', () async {
      final tempDir = Directory.systemTemp.createTempSync('sl006_cli_bad_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final truncatedPath = '${tempDir.path}/truncated.motion';
      final validBytes = File(walkFixture).readAsBytesSync();
      File(
        truncatedPath,
      ).writeAsBytesSync(Uint8List.sublistView(validBytes, 0, 40));

      final out = StringBuffer();
      final err = StringBuffer();
      final code = await cli.runInspectMotion(
        <String>[truncatedPath],
        out: out,
        err: err,
      );
      expect(code, 1);
      expect(out.toString(), isEmpty);
      expect(err.toString(), contains('motion.truncated'));

      final badManifestPath = '${tempDir.path}/bad_manifest.json';
      File(badManifestPath).writeAsStringSync('{"schemaVersion": 9}');
      final manifestOut = StringBuffer();
      final manifestErr = StringBuffer();
      final manifestCode = await cli.runInspectMotion(
        <String>[badManifestPath],
        out: manifestOut,
        err: manifestErr,
      );
      expect(manifestCode, 1);
      expect(manifestOut.toString(), isEmpty);
      expect(manifestErr.toString(), contains('motion.unsupported_version'));

      final garbagePath = '${tempDir.path}/garbage.bin';
      File(garbagePath).writeAsBytesSync(<int>[0xff, 0xfe, 0xfd, 0x00]);
      final garbageOut = StringBuffer();
      final garbageErr = StringBuffer();
      final garbageCode = await cli.runInspectMotion(
        <String>[garbagePath],
        out: garbageOut,
        err: garbageErr,
      );
      expect(garbageCode, 1);
      expect(
        garbageErr.toString(),
        contains('neither a SLMOTION clip nor UTF-8 JSON'),
      );

      final missingCode = await cli.runInspectMotion(
        <String>['${tempDir.path}/missing.motion'],
        out: StringBuffer(),
        err: StringBuffer(),
      );
      expect(missingCode, 1);
    });

    test('usage and option handling', () async {
      final helpOut = StringBuffer();
      final helpCode = await cli.runInspectMotion(
        <String>['--help'],
        out: helpOut,
        err: StringBuffer(),
      );
      expect(helpCode, 0);
      expect(helpOut.toString(), contains('Usage:'));

      final noArgsErr = StringBuffer();
      final noArgsCode = await cli.runInspectMotion(
        const <String>[],
        out: StringBuffer(),
        err: noArgsErr,
      );
      expect(noArgsCode, 2);
      expect(noArgsErr.toString(), contains('Usage:'));

      final unknownErr = StringBuffer();
      final unknownCode = await cli.runInspectMotion(
        const <String>['--bogus', walkFixture],
        out: StringBuffer(),
        err: unknownErr,
      );
      expect(unknownCode, 2);
      expect(unknownErr.toString(), contains('unknown option'));

      final multiErr = StringBuffer();
      final multiCode = await cli.runInspectMotion(
        <String>[walkFixture, manifestFixture],
        out: StringBuffer(),
        err: multiErr,
      );
      expect(multiCode, 2);
      expect(multiErr.toString(), contains('exactly one input path'));
    });

    test('runs as an actual Dart command', () async {
      final result = await Process.run(_dartExecutable(), <String>[
        'run',
        'bin/inspect_motion.dart',
        walkFixture,
      ], workingDirectory: Directory.current.path);
      expect(result.exitCode, 0, reason: 'stderr: ${result.stderr}');
      expect(result.stdout.toString(), contains('Motion clip'));
      expect(result.stdout.toString(), contains('id: walk_rich'));
      expect(result.stdout.toString(), contains('META'));
    });
  });
}
