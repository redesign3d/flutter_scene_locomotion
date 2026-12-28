import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/import/fbx_bridge.dart';

import '../e2e/support/e2e_support.dart' show dartExecutable;
import 'fbx_test_support.dart';

Future<Map<String, Object?>> runProbeChild({
  required Map<String, String> environment,
}) async {
  final temp = await Directory.systemTemp.createTemp('sl_probe_child_');
  try {
    final script = File('${temp.path}/probe_child.dart');
    script.writeAsStringSync('''
import 'dart:convert';
import 'package:flutter_scene_locomotion/src/import/fbx_bridge.dart';

Future<void> main() async {
  try {
    final info = await BlenderFbxImporter.probe(
      timeout: const Duration(seconds: 30),
    );
    print('CHILD_JSON:' + jsonEncode(<String, Object?>{
      'ok': true,
      'executable': info.executable,
      'version': info.version,
      'supported': info.supported,
    }));
  } catch (error) {
    print('CHILD_JSON:' + jsonEncode(<String, Object?>{
      'ok': false,
      'error': error.toString(),
    }));
  }
}
''');
    final result = await Process.run(
      dartExecutable(),
      <String>['--packages=.dart_tool/package_config.json', script.path],
      workingDirectory: repositoryRoot,
      environment: <String, String>{...Platform.environment, ...environment},
    );
    final stdout = result.stdout as String;
    final line = stdout
        .split('\n')
        .where((entry) => entry.startsWith('CHILD_JSON:'))
        .toList();
    if (line.isEmpty) {
      fail(
        'Probe child exited ${result.exitCode} without JSON.\n'
        'stdout: $stdout\nstderr: ${result.stderr}',
      );
    }
    final decoded = jsonDecode(line.last.substring('CHILD_JSON:'.length));
    return (decoded as Map).cast<String, Object?>();
  } finally {
    await temp.delete(recursive: true);
  }
}

void main() {
  group('SL-010 Blender probe and version policy', () {
    test('version policy records the tested Blender versions', () {
      expect(BlenderFbxImporter.testedBlenderVersions, <String>[
        '4.2.2',
        '5.3.0',
      ]);
      expect(BlenderFbxImporter.isSupportedBlenderVersion('4.2.2'), isTrue);
      expect(BlenderFbxImporter.isSupportedBlenderVersion('5.3.0'), isTrue);
      expect(BlenderFbxImporter.isSupportedBlenderVersion('4.2.2 LTS'), isTrue);
      expect(BlenderFbxImporter.isSupportedBlenderVersion('4.1.0'), isFalse);
      expect(BlenderFbxImporter.isSupportedBlenderVersion('3.6.1'), isFalse);
      expect(BlenderFbxImporter.isSupportedBlenderVersion('6.0.0'), isFalse);
      expect(BlenderFbxImporter.isSupportedBlenderVersion(''), isFalse);
      expect(BlenderFbxImporter.isSupportedBlenderVersion('unknown'), isFalse);
    });

    test('probe reports both real local Blender binaries', () async {
      requireBlenderBinary(blender42Path);
      requireBlenderBinary(blender53Path);
      final info42 = await BlenderFbxImporter.probe(executable: blender42Path);
      expect(File(info42.executable).existsSync(), isTrue);
      expect(info42.executable, blender42Path);
      expect(info42.version, '4.2.2');
      expect(info42.supported, isTrue);
      expect(info42.supportedVersions, <String>['4.2.2', '5.3.0']);

      final info53 = await BlenderFbxImporter.probe(executable: blender53Path);
      expect(info53.executable, blender53Path);
      expect(info53.version, '5.3.0');
      expect(info53.supported, isTrue);
      expect(info53.supportedVersions, <String>['4.2.2', '5.3.0']);
    });

    test(
      'default probe resolves an installed Blender without config',
      () async {
        final info = await BlenderFbxImporter.probe();
        expect(File(info.executable).existsSync(), isTrue);
        expect(info.supported, isTrue);
        expect(
          BlenderFbxImporter.testedBlenderVersions,
          contains(info.version),
        );
        if ((Platform.environment['BLENDER_BIN'] ?? '').isEmpty) {
          // No PATH blender is installed on the reference machine, so the
          // first common macOS application path (Blender 4.2.2 LTS) is used.
          if (info.executable == blender42Path) {
            expect(info.version, '4.2.2');
          }
        }
      },
    );

    test('missing executable reports a structured diagnostic', () async {
      const missing = '/nonexistent/Blender/bin/Blender';
      await captureDiagnostic(
        () => BlenderFbxImporter.probe(executable: missing),
        'fbx.blender_missing',
        containsText: missing,
      );
      final source = fixturePath('skinned_character.fbx');
      final diagnostic = await captureDiagnostic(
        () => BlenderFbxImporter.importFile(
          path: source,
          id: 'missing_blender',
          executable: missing,
          includeCharacter: true,
        ),
        'fbx.blender_missing',
        containsText: source,
      );
      expect(diagnostic.resourceId, source);
      expect(diagnostic.fieldPath, 'executable');
    });

    test(
      'probe timeout and import timeout name the executable or source',
      () async {
        requireBlenderBinary(blender42Path);
        final probeDiagnostic = await captureDiagnostic(
          () => BlenderFbxImporter.probe(
            executable: blender42Path,
            timeout: const Duration(milliseconds: 1),
          ),
          'fbx.blender_timeout',
          containsText: 'timed out',
        );
        expect(probeDiagnostic.resourceId, blender42Path);

        final source = fixturePath('take_plain_30fps.fbx');
        final importDiagnostic = await captureDiagnostic(
          () => BlenderFbxImporter.importFile(
            path: source,
            id: 'timeout',
            executable: blender42Path,
            timeout: const Duration(milliseconds: 1),
          ),
          'fbx.blender_timeout',
          containsText: source,
        );
        expect(importDiagnostic.resourceId, source);
      },
    );

    test('import cancellation kills Blender and names the source', () async {
      requireBlenderBinary(blender42Path);
      final source = fixturePath('take_plain_30fps.fbx');
      final diagnostic = await captureDiagnostic(
        () => BlenderFbxImporter.importFile(
          path: source,
          id: 'cancelled',
          executable: blender42Path,
          cancellation: Future<void>.delayed(const Duration(milliseconds: 20)),
          timeout: const Duration(seconds: 30),
        ),
        'fbx.cancelled',
        containsText: source,
      );
      expect(diagnostic.resourceId, source);
    });

    test('bridge resolves and imports outside the repository cwd', () async {
      requireBlenderBinary(blender42Path);
      final previous = Directory.current;
      final temp = await Directory.systemTemp.createTemp('sl cwd test ü ');
      try {
        Directory.current = temp;
        final info = await BlenderFbxImporter.probe(executable: blender42Path);
        expect(info.supported, isTrue);
        final asset = await BlenderFbxImporter.importFile(
          path: fixturePath('skinned_character.fbx'),
          id: 'outside_cwd',
          executable: blender42Path,
          includeCharacter: true,
        );
        expect(asset.takes, hasLength(1));
        expect(asset.takes.first.id, 'SkinnedWave');
        expect(asset.characterGlbBytes, isNotNull);
      } finally {
        Directory.current = previous;
        await temp.delete(recursive: true);
      }
    });

    test(
      'unsupported Blender version is rejected with structured diagnostic',
      () async {
        final temp = await Directory.systemTemp.createTemp('sl_fake_probe_');
        try {
          final fake = await writeExecutableScript(
            temp,
            'blender',
            fakeProbeScript('3.6.1'),
          );
          final info = await BlenderFbxImporter.probe(executable: fake);
          expect(info.executable, fake);
          expect(info.version, '3.6.1');
          expect(info.supported, isFalse);
          expect(info.supportedVersions, <String>['4.2.2', '5.3.0']);

          final source = fixturePath('take_plain_30fps.fbx');
          final beforeHash = sha256OfFile(source);
          final diagnostic = await captureDiagnostic(
            () => BlenderFbxImporter.importFile(
              path: source,
              id: 'unsupported',
              executable: fake,
            ),
            'fbx.blender_unsupported',
            containsText: source,
          );
          expect(diagnostic.resourceId, source);
          expect(diagnostic.fieldPath, 'executable');
          expect(diagnostic.message, contains('3.6.1'));
          expect(diagnostic.message, contains(fake));
          expect(diagnostic.remediation, contains('4.2.2'));
          expect(diagnostic.remediation, contains('5.3.0'));
          expect(sha256OfFile(source), beforeHash);
        } finally {
          await temp.delete(recursive: true);
        }
      },
    );

    test(
      'successful wrapped import cleans isolated temp dir and preserves source',
      () async {
        requireBlenderBinary(blender42Path);
        final stateDir = await Directory.systemTemp.createTemp('sl_wrap_ok_');
        try {
          final wrapper = await writeExecutableScript(
            stateDir,
            'blender',
            blenderWrapperScript(
              realBlender: blender42Path,
              stateDirectory: stateDir.path,
              importMode: 'exec',
            ),
          );
          final source = fixturePath('take_plain_30fps.fbx');
          final beforeHash = sha256OfFile(source);
          final asset = await BlenderFbxImporter.importFile(
            path: source,
            id: 'wrapped_ok',
            executable: wrapper,
          );
          expect(asset.takes.single.id, 'PlainMarch');
          expect(asset.takes.single.frameCount, 46);
          final cwdFile = File('${stateDir.path}/cwd.txt');
          expect(cwdFile.existsSync(), isTrue);
          final importTemp = cwdFile.readAsStringSync().trim();
          expect(importTemp, contains('sl_fbx_'));
          expect(Directory(importTemp).existsSync(), isFalse);
          expect(sha256OfFile(source), beforeHash);
        } finally {
          await stateDir.delete(recursive: true);
        }
      },
    );

    test(
      'post-probe import timeout kills stalled process, names source and cleans temp',
      () async {
        requireBlenderBinary(blender42Path);
        final stateDir = await Directory.systemTemp.createTemp('sl_wrap_to_');
        try {
          final wrapper = await writeExecutableScript(
            stateDir,
            'blender',
            blenderWrapperScript(
              realBlender: blender42Path,
              stateDirectory: stateDir.path,
              importMode: 'sleep',
            ),
          );
          final source = fixturePath('take_plain_30fps.fbx');
          final beforeHash = sha256OfFile(source);
          final diagnostic = await captureDiagnostic(
            () => BlenderFbxImporter.importFile(
              path: source,
              id: 'import_timeout',
              executable: wrapper,
              timeout: const Duration(seconds: 8),
            ),
            'fbx.blender_timeout',
            containsText: source,
          );
          expect(diagnostic.resourceId, source);
          expect(File('${stateDir.path}/started.txt').existsSync(), isTrue);
          final importTemp = File(
            '${stateDir.path}/cwd.txt',
          ).readAsStringSync().trim();
          expect(importTemp, contains('sl_fbx_'));
          expect(Directory(importTemp).existsSync(), isFalse);
          expect(sha256OfFile(source), beforeHash);
        } finally {
          await stateDir.delete(recursive: true);
        }
      },
    );

    test(
      'post-probe import cancellation kills stalled process and cleans temp',
      () async {
        requireBlenderBinary(blender42Path);
        final stateDir = await Directory.systemTemp.createTemp('sl_wrap_cc_');
        try {
          final wrapper = await writeExecutableScript(
            stateDir,
            'blender',
            blenderWrapperScript(
              realBlender: blender42Path,
              stateDirectory: stateDir.path,
              importMode: 'sleep',
            ),
          );
          final source = fixturePath('take_plain_30fps.fbx');
          final beforeHash = sha256OfFile(source);
          final cancellation = Completer<void>();
          final future = BlenderFbxImporter.importFile(
            path: source,
            id: 'import_cancel',
            executable: wrapper,
            timeout: const Duration(seconds: 30),
            cancellation: cancellation.future,
          );
          await waitForFile('${stateDir.path}/started.txt');
          final importTemp = File(
            '${stateDir.path}/cwd.txt',
          ).readAsStringSync().trim();
          expect(importTemp, contains('sl_fbx_'));
          expect(Directory(importTemp).existsSync(), isTrue);
          cancellation.complete();
          final diagnostic = await captureDiagnostic(
            () => future,
            'fbx.cancelled',
            containsText: source,
          );
          expect(diagnostic.resourceId, source);
          expect(Directory(importTemp).existsSync(), isFalse);
          expect(sha256OfFile(source), beforeHash);
        } finally {
          await stateDir.delete(recursive: true);
        }
      },
    );

    test('BLENDER_BIN and PATH resolution use real local Blender', () async {
      requireBlenderBinary(blender53Path);
      requireBlenderBinary(blender42Path);
      final fromEnv = await runProbeChild(
        environment: <String, String>{'BLENDER_BIN': blender53Path},
      );
      expect(fromEnv['ok'], isTrue, reason: '${fromEnv['error']}');
      expect(fromEnv['executable'], blender53Path);
      expect(fromEnv['version'], '5.3.0');
      expect(fromEnv['supported'], isTrue);

      final wrapperDir = await Directory.systemTemp.createTemp('sl_path_bin_');
      try {
        // A direct symlink breaks Blender's resource lookup on macOS; a tiny
        // launcher script executes the real local Blender 4.2.2 binary.
        final wrapper = File('${wrapperDir.path}/blender');
        wrapper.writeAsStringSync('#!/bin/sh\nexec "$blender42Path" "\$@"\n');
        final chmod = await Process.run('chmod', <String>['+x', wrapper.path]);
        expect(chmod.exitCode, 0);
        final fromPath = await runProbeChild(
          environment: <String, String>{
            'BLENDER_BIN': '',
            'PATH':
                '${wrapperDir.path}${Platform.isWindows ? ';' : ':'}'
                '${Platform.environment['PATH'] ?? ''}',
          },
        );
        expect(fromPath['ok'], isTrue, reason: '${fromPath['error']}');
        expect(fromPath['executable'], wrapper.path);
        expect(fromPath['version'], '4.2.2');
        expect(fromPath['supported'], isTrue);
      } finally {
        await wrapperDir.delete(recursive: true);
      }
    });
  });
}
