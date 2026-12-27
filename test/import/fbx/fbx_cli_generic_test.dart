import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../../bin/import.dart' as cli;
import 'fbx_test_support.dart';

void main() {
  group('SL-010 generic profile through the import CLI', () {
    test(
      '--profile generic imports the 14-bone skinned fixture through the pipeline',
      () async {
        requireBlenderBinary(blender42Path);
        final workspace = await Directory.systemTemp.createTemp(
          'sl010 cli generic ',
        );
        addTearDown(() {
          if (workspace.existsSync()) {
            workspace.deleteSync(recursive: true);
          }
        });
        final source = File(fixturePath('skinned_character.fbx'));
        final beforeHash = sha256OfFile(source.path);
        final copiedSource = File('${workspace.path}/skinned_character.fbx')
          ..writeAsBytesSync(source.readAsBytesSync());
        final config = <String, Object?>{
          'schemaVersion': 1,
          'skeleton': 'skinned_character.fbx',
          'animations': <String>['skinned_character.fbx'],
          'output': 'out',
          'blender': blender42Path,
          'force': true,
          'clips': <Map<String, Object?>>[
            <String, Object?>{
              'take': 'SkinnedWave',
              'contactPolicy': <String, Object?>{'enabled': false},
            },
          ],
        };
        final configFile = File('${workspace.path}/config.json');
        configFile.writeAsStringSync(jsonEncode(config));

        final stdoutBuffer = StringBuffer();
        final stderrBuffer = StringBuffer();
        final exitCode = await cli.runImportCli(
          <String>[
            '--config',
            configFile.path,
            '--profile',
            'generic',
            '--blender',
            blender42Path,
          ],
          out: stdoutBuffer,
          err: stderrBuffer,
          workingDirectory: workspace.path,
        );
        final output = stdoutBuffer.toString();
        final errors = stderrBuffer.toString();
        expect(exitCode, 0, reason: 'stdout: $output\nstderr: $errors');
        expect(output, contains('imported 1 clip(s)'));
        expect(output, contains('clip SkinnedWave: clips/SkinnedWave.motion'));
        expect(copiedSource.existsSync(), isTrue);
        expect(sha256OfFile(copiedSource.path), beforeHash);

        final outDir = '${workspace.path}/out';
        for (final relative in <String>[
          'character.glb',
          'skeleton.json',
          'library.json',
          'clips/SkinnedWave.motion',
          'import-report.json',
        ]) {
          final file = File('$outDir/$relative');
          expect(file.existsSync(), isTrue, reason: relative);
          expect(file.lengthSync(), greaterThan(0), reason: relative);
        }
        final report =
            (jsonDecode(File('$outDir/import-report.json').readAsStringSync())
                    as Map)
                .cast<String, Object?>();
        expect(report['result'], 'succeeded');
        expect(report['profile'], 'generic');
        expect(report['errorCodes'], isEmpty);
        final takes = (report['takes']! as List).cast<Map<String, Object?>>();
        expect(takes, hasLength(1));
        expect(takes.single['clipId'], 'SkinnedWave');
        expect(takes.single['result'], 'succeeded');
        expect(takes.single['profile'], 'generic');
        final toolVersions = (report['toolVersions']! as Map)
            .cast<String, Object?>();
        final blenderInfo = (toolVersions['blender']! as Map)
            .cast<String, Object?>();
        expect(blenderInfo['status'], 'available');
        expect(blenderInfo['supported'], isTrue);
        expect(blenderInfo['version'], '4.2.2');

        final library =
            (jsonDecode(File('$outDir/library.json').readAsStringSync()) as Map)
                .cast<String, Object?>();
        final clips = (library['clips']! as List).cast<Map<String, Object?>>();
        expect(clips.map((clip) => clip['id']).toList(), <String>[
          'SkinnedWave',
        ]);
        final skeleton =
            (jsonDecode(File('$outDir/skeleton.json').readAsStringSync())
                    as Map)
                .cast<String, Object?>();
        expect(library['skeletonFingerprint'], skeleton['fingerprint']);
        final joints = (skeleton['joints']! as List)
            .cast<Map<String, Object?>>();
        expect(joints, hasLength(14));
        final paths = joints.map((joint) => joint['path']).cast<String>();
        expect(paths, contains('MixamoRig/mixamorig:Hips'));
        final motionBytes = File(
          '$outDir/clips/SkinnedWave.motion',
        ).readAsBytesSync();
        expect(String.fromCharCodes(motionBytes.sublist(0, 8)), 'SLMOTION');
        final characterGlb = parseGlb(
          File('$outDir/character.glb').readAsBytesSync(),
        );
        expect(characterGlb.meshes, isNotEmpty);
        expect(characterGlb.skins, isNotEmpty);
      },
    );
  });
}
