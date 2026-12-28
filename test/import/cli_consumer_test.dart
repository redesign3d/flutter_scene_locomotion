import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

/// Locates the Dart executable of the active Flutter SDK (the same SDK that
/// runs `fvm flutter test`) so the consumer test does not depend on a global
/// Dart installation.
String _dartExecutable() {
  final name = Platform.isWindows ? 'dart.exe' : 'dart';
  String candidate(String root) => [
    root,
    'bin',
    'cache',
    'dart-sdk',
    'bin',
    name,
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
  test(
    'runs from a standalone consumer package with spaces and non-ASCII paths',
    () async {
      final repo = Directory.current.path;
      final consumer = Directory.systemTemp.createTempSync(
        'sl009 consumer café 空間 ',
      );
      addTearDown(() {
        if (consumer.existsSync()) consumer.deleteSync(recursive: true);
      });
      final consumerPath = consumer.path;
      Directory('$consumerPath/.dart_tool').createSync(recursive: true);
      final repoPackageConfig = File('$repo/.dart_tool/package_config.json');
      final decoded =
          jsonDecode(repoPackageConfig.readAsStringSync())
              as Map<String, Object?>;
      final packages = (decoded['packages']! as List)
          .cast<Map<String, Object?>>();
      final configDir = repoPackageConfig.parent;
      final repoUri = Uri.directory('$repo/').toString();
      for (final package in packages) {
        final rootUri = package['rootUri'];
        if (package['name'] == 'flutter_scene_locomotion' ||
            rootUri is! String) {
          package['rootUri'] = repoUri;
          continue;
        }
        final parsed = Uri.parse(rootUri);
        if (!parsed.isAbsolute) {
          package['rootUri'] = configDir.uri.resolveUri(parsed).toString();
        }
      }
      File('$consumerPath/.dart_tool/package_config.json').writeAsStringSync(
        '${jsonEncode(<String, Object?>{'configVersion': decoded['configVersion'], 'packages': packages, 'generator': 'sl009-standalone-consumer'})}\n',
      );
      File('$consumerPath/pubspec.yaml').writeAsStringSync('''
name: sl009_consumer
description: Standalone consumer package for SL-009 A1a verification.
publish_to: none
environment:
  sdk: '>=3.10.0 <4.0.0'
dependencies:
  flutter_scene_locomotion:
    path: $repo
''');
      final fixture = File('$repo/test/fixtures/assets/tiny_character.glb');
      final skeleton = File(
        '$consumerPath/assets/char acters/tiny character ü.glb',
      )..parent.createSync(recursive: true);
      fixture.copySync(skeleton.path);
      final animation = File(
        '$consumerPath/assets/animations dir/nested/tiny animationë.glb',
      )..parent.createSync(recursive: true);
      fixture.copySync(animation.path);
      final config = File('$consumerPath/config/import setting.json')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': 1,
            'skeleton': '../assets/char acters/tiny character ü.glb',
            'animations': ['../assets/animations dir'],
            'output': '../out put 輸出',
            'profile': 'generic',
            'takes': ['Idle', 'Walk'],
          }),
        );
      expect(config.existsSync(), isTrue);

      final result = await Process.run(
        _dartExecutable(),
        <String>[
          'run',
          'flutter_scene_locomotion:import',
          '--config',
          'config/import setting.json',
        ],
        workingDirectory: consumerPath,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      expect(
        result.exitCode,
        0,
        reason: 'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
      );
      expect(result.stdout as String, contains('imported 2 clip(s)'));
      final outputDir = Directory('$consumerPath/out put 輸出');
      expect(outputDir.existsSync(), isTrue);
      for (final relative in <String>[
        'character.glb',
        'skeleton.json',
        'library.json',
        'import-report.json',
        'clips/Idle.motion',
        'clips/Walk.motion',
      ]) {
        expect(
          File('$consumerPath/out put 輸出/$relative').existsSync(),
          isTrue,
          reason: relative,
        );
      }
      final skeletonJson =
          jsonDecode(
                File(
                  '$consumerPath/out put 輸出/skeleton.json',
                ).readAsStringSync(),
              )
              as Map<String, Object?>;
      final definition = SkeletonDefinition.fromJson(skeletonJson);
      final manifest = MotionManifest.fromJsonString(
        File('$consumerPath/out put 輸出/library.json').readAsStringSync(),
      );
      expect(manifest.skeletonFingerprint, definition.fingerprint);
      expect(manifest.clips.map((entry) => entry.id).toList(), <String>[
        'Idle',
        'Walk',
      ]);
      for (final entry in manifest.clips) {
        final bytes = File(
          '$consumerPath/out put 輸出/${entry.path}',
        ).readAsBytesSync();
        expect(bytes, isA<Uint8List>());
        final clip = MotionClipCodec.decode(bytes, skeleton: definition);
        expect(clip.id, entry.id);
      }
    },
  );
}
