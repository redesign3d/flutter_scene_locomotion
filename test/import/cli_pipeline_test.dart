import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'package:flutter_scene_locomotion/src/import/import_paths.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_hash.dart';

import '../../bin/import.dart' as cli;

const String _tinyFixturePath = 'test/fixtures/assets/tiny_character.glb';

String _repoPath(String relative) =>
    importNormalizePath(importJoinPath(Directory.current.path, relative));

String _sha256File(String path) =>
    motionSha256Hex(File(path).readAsBytesSync());

Map<String, String> _snapshot(Directory directory) {
  if (!directory.existsSync()) return const <String, String>{};
  final out = <String, String>{};
  final files = directory.listSync(recursive: true).whereType<File>().toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final file in files) {
    final relative = importRelativePath(directory.path, file.path);
    out[relative] = _sha256File(file.path);
  }
  return out;
}

List<String> _leftoverStagingNames(Directory directory) {
  return directory
      .listSync()
      .map((entity) => importPathBasename(entity.path))
      .where((name) => name.contains('.staging-') || name.contains('.backup-'))
      .toList()
    ..sort();
}

void _copyFixture(String destination) {
  final file = File(destination);
  file.parent.createSync(recursive: true);
  File(_repoPath(_tinyFixturePath)).copySync(file.path);
}

final class _CliRun {
  const _CliRun(this.exitCode, this.out, this.err);
  final int exitCode;
  final String out;
  final String err;
}

Future<_CliRun> _run(
  List<String> args, {
  required String workingDirectory,
}) async {
  final out = StringBuffer();
  final err = StringBuffer();
  final code = await cli.runImportCli(
    args,
    out: out,
    err: err,
    workingDirectory: workingDirectory,
  );
  return _CliRun(code, out.toString(), err.toString());
}

Map<String, Object?> _decodeJsonFile(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;

Map<String, Object?> _map(Object? value, String field) {
  expect(value, isA<Map>(), reason: field);
  return Map<String, Object?>.from(value! as Map);
}

List<Object?> _list(Object? value, String field) {
  expect(value, isA<List>(), reason: field);
  return value! as List<Object?>;
}

void main() {
  group('import CLI end-to-end', () {
    late Directory temp;
    late String root;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('sl009 cli café 空間 ');
      root = importNormalizePath(temp.path);
    });

    tearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test(
      'runs from paths with spaces and non-ASCII and publishes a decodable library',
      () async {
        final skeletonPath = '$root/assets/char acters/tiny character ü.glb';
        final animationPath =
            '$root/assets/animations dir/nested/deep/tiny animationë.glb';
        _copyFixture(skeletonPath);
        _copyFixture(animationPath);
        final sourceHashesBefore = <String, String>{
          skeletonPath: _sha256File(skeletonPath),
          animationPath: _sha256File(animationPath),
        };

        final result = await _run(<String>[
          '--skeleton',
          'assets/char acters/tiny character ü.glb',
          '--animations',
          'assets/animations dir',
          '--output',
          'out put/motion library',
          '--profile',
          'generic',
          '--report',
          'out put/motion library/custom report.json',
          '--force',
        ], workingDirectory: root);

        expect(result.exitCode, 0, reason: result.err);
        expect(result.out, contains('imported 4 clip(s)'));
        for (final id in <String>['Idle', 'Walk', 'Run', 'Jump']) {
          expect(result.out, contains('clip $id: clips/$id.motion'));
        }
        expect(result.err, isNot(contains('error:')));

        final output = Directory('$root/out put/motion library');
        expect(output.existsSync(), isTrue);
        expect(_snapshot(output).keys.toList(), <String>[
          'character.glb',
          'clips/Idle.motion',
          'clips/Jump.motion',
          'clips/Run.motion',
          'clips/Walk.motion',
          'custom report.json',
          'library.json',
          'skeleton.json',
        ]);
        expect(inputPathsHash(sourceHashesBefore), isTrue);
        expect(_leftoverStagingNames(Directory('$root/out put')), isEmpty);
        expect(
          File('$root/out put/motion library/import-report.json').existsSync(),
          isFalse,
        );

        // Character GLB bytes are preserved verbatim from the skeleton source.
        expect(
          _sha256File('$root/out put/motion library/character.glb'),
          sourceHashesBefore[skeletonPath],
        );
        expect(
          File(
            '$root/out put/motion library/character.glb',
          ).readAsBytesSync().sublist(0, 4),
          <int>[0x67, 0x6c, 0x54, 0x46],
        );

        final skeletonJson = _decodeJsonFile(
          '$root/out put/motion library/skeleton.json',
        );
        final skeleton = SkeletonDefinition.fromJson(skeletonJson);
        expect(skeleton.jointCount, greaterThan(0));
        expect(skeleton.fingerprint, startsWith('skel-v1-'));

        final manifest = MotionManifest.fromJsonString(
          File('$root/out put/motion library/library.json').readAsStringSync(),
        );
        expect(manifest.schemaVersion, 1);
        expect(manifest.skeletonFingerprint, skeleton.fingerprint);
        expect(manifest.clips.map((entry) => entry.id).toList(), <String>[
          'Idle',
          'Walk',
          'Run',
          'Jump',
        ]);
        expect(
          manifest.metadata['generator'],
          'flutter_scene_locomotion:import',
        );
        expect(manifest.metadata['profile'], 'generic');
        expect(manifest.metadata['takeCount'], 4);

        for (final entry in manifest.clips) {
          expect(entry.path, 'clips/${entry.id}.motion');
          final bytes = File(
            '$root/out put/motion library/${entry.path}',
          ).readAsBytesSync();
          expect(bytes.length, entry.byteLength);
          expect(bytes.length, greaterThan(0));
          final inspect = MotionClipCodec.inspect(bytes);
          expect(inspect['contentId'], entry.contentId);
          expect(inspect['id'], entry.id);
          final clip = MotionClipCodec.decode(bytes, skeleton: skeleton);
          expect(clip.id, entry.id);
          expect(clip.skeletonFingerprint, skeleton.fingerprint);
          expect(clip.duration, closeTo(entry.duration, 1e-9));
          expect(clip.duration, greaterThan(0));
          expect(clip.tracks, isNotEmpty);
          expect(clip.metadata['source'], isA<Map>());
          expect(clip.metadata['normalization'], isA<Map>());
          expect(clip.metadata['import'], isA<Map>());
        }

        final report = _decodeJsonFile(
          '$root/out put/motion library/custom report.json',
        );
        expect(report['schemaVersion'], 1);
        expect(report['result'], 'succeeded');
        expect(report['dryRun'], false);
        expect(report['strict'], false);
        expect(report['force'], true);
        expect(report['profile'], 'generic');
        expect(report['output'], '$root/out put/motion library');
        expect(report['errorCodes'], isEmpty);
        expect(_list(report['diagnostics'], 'diagnostics'), isEmpty);

        final settings = _map(report['settings'], 'settings');
        expect(settings['schemaVersion'], 1);
        expect(settings['skeleton'], skeletonPath);
        expect(settings['animations'], <String>['$root/assets/animations dir']);
        expect(settings['output'], '$root/out put/motion library');
        expect(
          settings['report'],
          '$root/out put/motion library/custom report.json',
        );
        expect(settings['profile'], 'generic');
        expect(settings['force'], true);
        expect(settings['strict'], false);
        expect(settings['dryRun'], false);

        final tools = _map(report['toolVersions'], 'toolVersions');
        expect(tools['dart'], isA<String>());
        expect(tools['platform'], isA<String>());
        expect(tools['package'], '0.1.0');
        expect(tools['importSchema'], 1);
        final blender = _map(tools['blender'], 'toolVersions.blender');
        expect(blender['status'], 'notRequired');

        final skeletonSummary = _map(report['skeleton'], 'skeleton');
        expect(skeletonSummary['source'], skeletonPath);
        expect(skeletonSummary['format'], 'glb');
        expect(skeletonSummary['fingerprint'], skeleton.fingerprint);
        expect(skeletonSummary['jointCount'], skeleton.jointCount);
        expect(
          skeletonSummary['skinPaletteCount'],
          skeleton.skinPalettes.length,
        );
        expect(_map(skeletonSummary['basis'], 'basis')['upAxis'], '+Y');
        expect(skeletonSummary['metadata'], isA<Map>());

        final sources = _list(report['sources'], 'sources');
        expect(sources, hasLength(2));
        final skeletonSource = _map(sources[0], 'sources[0]');
        expect(skeletonSource['path'], skeletonPath);
        expect(skeletonSource['format'], 'glb');
        expect(skeletonSource['role'], 'skeleton');
        expect(skeletonSource['result'], 'succeeded');
        expect(skeletonSource['takes'], isEmpty);
        expect(skeletonSource['diagnostics'], isA<List<Object?>>());
        final source = _map(sources[1], 'sources[1]');
        expect(source['path'], animationPath);
        expect(source['format'], 'glb');
        expect(source['role'], 'animations');
        expect(source['result'], 'succeeded');
        expect(source['takes'], <String>['Idle', 'Walk', 'Run', 'Jump']);

        final takes = _list(report['takes'], 'takes');
        expect(takes, hasLength(4));
        final outputHashes = <String, String>{
          for (final item in _list(report['outputs'], 'outputs'))
            (_map(item, 'output')['path']! as String):
                _map(item, 'output')['sha256']! as String,
        };
        expect(outputHashes.keys.toList(), <String>[
          'character.glb',
          'skeleton.json',
          'library.json',
          'clips/Idle.motion',
          'clips/Walk.motion',
          'clips/Run.motion',
          'clips/Jump.motion',
        ]);
        for (final entry in outputHashes.entries) {
          expect(
            _sha256File('$root/out put/motion library/${entry.key}'),
            entry.value,
            reason: entry.key,
          );
        }

        for (final rawTake in takes) {
          final take = _map(rawTake, 'take');
          expect(take['source'], animationPath);
          expect(take['takeId'], take['clipId']);
          expect(take['takeName'], take['clipId']);
          expect(take['profile'], 'generic');
          expect(take['result'], 'succeeded');
          expect(take['classification'], 'compatible');
          expect(take['mappingConfidence'], 1.0);
          expect(take['durationSeconds'], isA<num>());
          expect(take['sourceFps'], isA<num>());
          expect(take['frameCount'], isA<int>());
          final takeSettings = _map(take['settings'], 'take.settings');
          expect(takeSettings['clipId'], take['clipId']);
          expect(takeSettings['profile'], 'generic');
          expect(takeSettings['loop'], false);
          expect(takeSettings['trim'], isNull);
          expect(takeSettings['sourceRigOverride'], <String, Object?>{});
          expect(takeSettings['semanticTags'], <Object?>[]);
          expect(
            _map(takeSettings['rootPolicy'], 'rootPolicy')['enabled'],
            true,
          );
          expect(
            _map(takeSettings['rootPolicy'], 'rootPolicy')['policy'],
            'inPlace',
          );
          expect(
            _map(takeSettings['contactPolicy'], 'contactPolicy')['enabled'],
            true,
          );
          final takeOutput = _map(take['output'], 'take.output');
          expect(takeOutput['path'], 'clips/${take['clipId']}.motion');
          expect(takeOutput['sha256'], outputHashes[takeOutput['path']]);
          expect(takeOutput['byteLength'], isA<int>());
          expect(takeOutput['contentId'], isA<String>());
          final metadata = _map(take['metadata'], 'take.metadata');
          expect(metadata['source'], isA<Map>());
          expect(metadata['normalization'], isA<Map>());
          expect(metadata['rootMotion'], isA<Map>());
          expect(metadata['root'], isA<Map>());
          expect(metadata['contacts'], isA<Map>());
          expect(metadata['contactSummary'], isA<Map>());
          expect(metadata['compression'], isA<Map>());
          final compression = _map(metadata['compression'], 'compression');
          expect(compression['codec'], 'slmotion-codec-2');
          expect(compression['originalBytes'], isA<int>());
          expect(compression['outputBytes'], isA<int>());
          expect(compression['originalKeyCount'], isA<int>());
          expect(compression['retainedKeyCount'], isA<int>());
          expect(compression['worstWorldErrorMetres'], isA<num>());
          expect(
            (compression['worstWorldErrorMetres']! as num).toDouble().isFinite,
            isTrue,
          );
          expect(take['diagnostics'], isA<List>());
        }
      },
    );

    test(
      'imports embedded takes from a multi-take skeleton source and de-duplicates repeated inputs',
      () async {
        _copyFixture('$root/assets/char.glb');
        final result = await _run(<String>[
          '--skeleton',
          'assets/char.glb',
          '--animations',
          'assets/char.glb',
          '--animations',
          'assets/char.glb',
          '--output',
          'implicit out',
          '--profile',
          'generic',
        ], workingDirectory: root);
        expect(result.exitCode, 0, reason: result.err);
        final report = _decodeJsonFile('$root/implicit out/import-report.json');
        expect(report['result'], 'succeeded');
        final sources = _list(report['sources'], 'sources');
        expect(sources, hasLength(1));
        final source = _map(sources.single, 'sources[0]');
        expect(source['path'], '$root/assets/char.glb');
        expect(source['role'], 'skeleton+animations');
        expect(source['takes'], <String>['Idle', 'Walk', 'Run', 'Jump']);
        final manifest = MotionManifest.fromJsonString(
          File('$root/implicit out/library.json').readAsStringSync(),
        );
        expect(manifest.clips.map((entry) => entry.id).toList(), <String>[
          'Idle',
          'Walk',
          'Run',
          'Jump',
        ]);
      },
    );

    test(
      'dry-run lists every selected take with clip ID and writes nothing',
      () async {
        final skeletonPath = '$root/assets/char.glb';
        final animationPath = '$root/assets/anims/nested/walk.glb';
        _copyFixture(skeletonPath);
        _copyFixture(animationPath);
        final before = _snapshot(temp);

        final result = await _run(<String>[
          '--skeleton',
          'assets/char.glb',
          '--animations',
          'assets/anims',
          '--output',
          'dry out',
          '--profile',
          'generic',
          '--dry-run',
        ], workingDirectory: root);

        expect(result.exitCode, 0, reason: result.err);
        expect(
          result.out
              .split('\n')
              .where((line) => line.startsWith('dry-run: clip=')),
          hasLength(4),
        );
        for (final id in <String>['Idle', 'Walk', 'Run', 'Jump']) {
          expect(result.out, contains('clip=$id'));
          expect(result.out, contains('take=$id'));
          expect(result.out, contains('result=planned'));
        }
        expect(
          result.out,
          contains('dry-run: 4 take(s) selected; no assets written'),
        );
        expect(Directory('$root/dry out').existsSync(), isFalse);
        expect(_snapshot(temp), before);
        expect(result.err, isNot(contains('error:')));

        // Strict dry-run still writes nothing and promotes warnings to errors.
        final strictResult = await _run(<String>[
          '--skeleton',
          'assets/char.glb',
          '--animations',
          'assets/anims',
          '--output',
          'dry out',
          '--profile',
          'generic',
          '--dry-run',
          '--strict',
        ], workingDirectory: root);
        expect(strictResult.exitCode, 1);
        expect(strictResult.err, contains('import.strict_warning'));
        expect(Directory('$root/dry out').existsSync(), isFalse);
        expect(_snapshot(temp), before);
      },
    );

    test(
      'applies relative config paths, includes/excludes, trims, tags and overrides in stable order',
      () async {
        _copyFixture('$root/project/assets/characters/char.glb');
        _copyFixture('$root/project/assets/anims/a/zeta.glb');
        _copyFixture('$root/project/assets/anims/b/alpha.glb');
        File('$root/project/assets/anims/skip/broken.glb')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('not a glb');
        File(
          '$root/project/assets/anims/notes.txt',
        ).writeAsStringSync('ignored');
        final configFile = File('$root/project/configs/import.json')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(
            jsonEncode(<String, Object?>{
              'schemaVersion': 1,
              'skeleton': '../assets/characters/char.glb',
              'animations': ['../assets/anims'],
              'output': '../out dir',
              'profile': 'generic',
              'includes': ['**/*.glb'],
              'excludes': ['**/skip/**'],
              'takes': ['Walk'],
              'sourceRigOverrides': {'CharacterRoot/RigPivot/Hips': 'Hips'},
              'clips': [
                {
                  'source': '../assets/anims/a/zeta.glb',
                  'take': 'Walk',
                  'clipId': 'walk_zeta',
                  'trim': {'startSeconds': 0.25, 'endSeconds': 0.75},
                  'loop': false,
                  'semanticTags': ['zeta', 'walk'],
                  'sourceRigOverride': {'CharacterRoot/RigPivot/Hips': 'Hips'},
                  'rootPolicy': {'policy': 'preserve'},
                  'contactPolicy': {'enabled': false},
                },
                {
                  'source': '../assets/anims/b/alpha.glb',
                  'take': 'Walk',
                  'clipId': 'walk_alpha',
                  'trim': {'startFrame': 0, 'endFrame': 15, 'sourceFps': 30},
                  'semanticTags': ['alpha'],
                  'contactPolicy': {
                    'enabled': true,
                    'settings': {'allowNonDistancePlayback': true},
                    'overrides': {
                      'strideMetres': 1.5,
                      'markers': [
                        {'id': 'authored', 'time': 0.25, 'side': 'left'},
                      ],
                      'contactWindows': [
                        {
                          'id': 'cw',
                          'side': 'left',
                          'startTime': 0.25,
                          'endTime': 0.5,
                          'loaded': true,
                        },
                      ],
                    },
                  },
                },
              ],
            }),
          );
        expect(configFile.existsSync(), isTrue);

        final result = await _run(<String>[
          '--config',
          'project/configs/import.json',
        ], workingDirectory: root);
        expect(result.exitCode, 0, reason: result.err);

        final outputDir = Directory('$root/project/out dir');
        expect(outputDir.existsSync(), isTrue);
        final manifest = MotionManifest.fromJsonString(
          File('${outputDir.path}/library.json').readAsStringSync(),
        );
        expect(manifest.clips.map((entry) => entry.id).toList(), <String>[
          'walk_zeta',
          'walk_alpha',
        ]);
        for (final entry in manifest.clips) {
          expect(entry.duration, closeTo(0.5, 1e-6));
          final bytes = File(
            '${outputDir.path}/${entry.path}',
          ).readAsBytesSync();
          expect(bytes.length, entry.byteLength);
          final clip = MotionClipCodec.decode(
            bytes,
            skeleton: SkeletonDefinition.fromJson(
              _decodeJsonFile('${outputDir.path}/skeleton.json'),
            ),
          );
          expect(clip.id, entry.id);
          expect(clip.duration, closeTo(0.5, 1e-6));
          if (entry.id == 'walk_zeta') {
            expect(clip.metadata['semanticTags'], <String>['zeta', 'walk']);
            expect(clip.metadata.containsKey('contacts'), isFalse);
          } else {
            expect(clip.metadata['semanticTags'], <String>['alpha']);
            expect(clip.metadata['contacts'], isA<Map>());
          }
        }

        final report = _decodeJsonFile('${outputDir.path}/import-report.json');
        expect(report['result'], 'succeeded');
        expect(report['errorCodes'], isEmpty);
        final sources = _list(report['sources'], 'sources');
        expect(sources, hasLength(3));
        final sourcePaths = sources
            .map((source) => _map(source, 'source')['path'])
            .toList();
        expect(sourcePaths, <Object?>[
          '$root/project/assets/characters/char.glb',
          '$root/project/assets/anims/a/zeta.glb',
          '$root/project/assets/anims/b/alpha.glb',
        ]);
        expect(
          sources.map((source) => _map(source, 'source')['role']).toList(),
          <Object?>['skeleton', 'animations', 'animations'],
        );
        expect(
          sources.map((source) => _map(source, 'source')['takes']).toList(),
          <Object?>[
            <Object?>[],
            <Object?>['walk_zeta'],
            <Object?>['walk_alpha'],
          ],
        );

        final takes = _list(report['takes'], 'takes');
        expect(takes, hasLength(2));
        final zeta = _map(takes[0], 'zeta');
        expect(zeta['clipId'], 'walk_zeta');
        expect(zeta['durationSeconds'], closeTo(0.5, 1e-6));
        final zetaSettings = _map(zeta['settings'], 'zeta.settings');
        expect(zetaSettings['trim'], <String, Object?>{
          'startSeconds': 0.25,
          'endSeconds': 0.75,
        });
        expect(zetaSettings['loop'], false);
        expect(zetaSettings['semanticTags'], <Object?>['zeta', 'walk']);
        expect(zetaSettings['sourceRigOverride'], <String, Object?>{
          'CharacterRoot/RigPivot/Hips': 'Hips',
        });
        expect(
          _map(zetaSettings['rootPolicy'], 'rootPolicy')['policy'],
          'preserve',
        );
        expect(
          _map(zetaSettings['contactPolicy'], 'contactPolicy')['enabled'],
          false,
        );
        final zetaMetadata = _map(zeta['metadata'], 'zeta.metadata');
        expect(zetaMetadata.containsKey('contacts'), isFalse);
        expect(zetaMetadata['semanticTags'], <Object?>['zeta', 'walk']);

        final alpha = _map(takes[1], 'alpha');
        expect(alpha['clipId'], 'walk_alpha');
        expect(alpha['durationSeconds'], closeTo(0.5, 1e-6));
        final alphaSettings = _map(alpha['settings'], 'alpha.settings');
        expect(alphaSettings['trim'], <String, Object?>{
          'startFrame': 0,
          'endFrame': 15,
          'sourceFps': 30,
          'sourceFrameInclusiveEnd': true,
        });
        expect(alphaSettings['semanticTags'], <Object?>['alpha']);
        expect(alphaSettings['sourceRigOverride'], <String, Object?>{
          'CharacterRoot/RigPivot/Hips': 'Hips',
        });
        final contactSummary = _map(
          _map(alpha['metadata'], 'alpha.metadata')['contactSummary'],
          'contactSummary',
        );
        expect(contactSummary['strideMetres'], 1.5);
        expect(contactSummary['markerCount'], 1);
        expect(contactSummary['contactWindowCount'], 1);
        expect(contactSummary['flags'], contains('override'));
      },
    );

    test('precedence: explicit CLI flags override config', () async {
      _copyFixture('$root/assets/char.glb');
      _copyFixture('$root/assets/anims/configured.glb');
      _copyFixture('$root/assets/other.glb');
      File('$root/cfg/import.json')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': 1,
            'skeleton': '../missing_cfg_skeleton.glb',
            'animations': ['../assets/anims'],
            'output': '../cfg_out',
            'profile': 'mixamo',
            'strict': false,
            'force': false,
            'dryRun': false,
          }),
        );

      final result = await _run(<String>[
        '--config',
        'cfg/import.json',
        '--skeleton',
        'assets/char.glb',
        '--animations',
        'assets/other.glb',
        '--output',
        'cli_out',
        '--profile',
        'generic',
        '--force',
      ], workingDirectory: root);
      expect(result.exitCode, 0, reason: result.err);
      expect(Directory('$root/cfg_out').existsSync(), isFalse);
      final outputDir = Directory('$root/cli_out');
      expect(outputDir.existsSync(), isTrue);
      final report = _decodeJsonFile('${outputDir.path}/import-report.json');
      expect(report['profile'], 'generic');
      expect(report['force'], true);
      final settings = _map(report['settings'], 'settings');
      expect(settings['skeleton'], '$root/assets/char.glb');
      expect(settings['animations'], <String>['$root/assets/other.glb']);
      expect(settings['output'], '$root/cli_out');
      expect(settings['profile'], 'generic');
      expect(settings['force'], true);
      final takes = _list(report['takes'], 'takes');
      expect(takes, hasLength(4));
      for (final raw in takes) {
        expect(_map(raw, 'take')['source'], '$root/assets/other.glb');
      }
    });

    test(
      'fails case-insensitive clip ID collisions without publishing',
      () async {
        _copyFixture('$root/assets/char.glb');
        final configPath = '$root/config.json';
        File(configPath).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': 1,
            'skeleton': 'assets/char.glb',
            'output': 'out',
            'profile': 'generic',
            'clips': [
              {'take': 'Walk', 'clipId': 'idle'},
            ],
          }),
        );
        final result = await _run(<String>[
          '--config',
          'config.json',
        ], workingDirectory: root);
        expect(result.exitCode, 1);
        expect(result.err, contains('import.clip_id_collision'));
        expect(Directory('$root/out').existsSync(), isFalse);
        expect(_leftoverStagingNames(temp), isEmpty);
      },
    );

    test(
      'strict promotes unresolved warnings and failed jobs preserve previous outputs',
      () async {
        final skeletonPath = '$root/assets/char.glb';
        _copyFixture(skeletonPath);
        final configPath = '$root/config.json';
        File(configPath).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': 1,
            'skeleton': 'assets/char.glb',
            'output': 'out',
            'profile': 'generic',
            'clips': [
              {'take': 'DoesNotExist', 'clipId': 'ghost'},
            ],
          }),
        );
        final sourceHash = _sha256File(skeletonPath);

        final good = await _run(<String>[
          '--config',
          'config.json',
        ], workingDirectory: root);
        expect(good.exitCode, 0, reason: good.err);
        final outDir = Directory('$root/out');
        final snapshot = _snapshot(outDir);
        expect(snapshot, contains('import-report.json'));
        final report = _decodeJsonFile('${outDir.path}/import-report.json');
        expect(report['result'], 'succeeded');
        expect(report['errorCodes'], isEmpty);
        final diagnostics = _list(report['diagnostics'], 'diagnostics');
        expect(
          diagnostics.map((item) => _map(item, 'diag')['code']).toList(),
          contains('import.override_unmatched'),
        );
        expect(
          diagnostics
              .where(
                (item) =>
                    _map(item, 'diag')['code'] == 'import.override_unmatched',
              )
              .every((item) => _map(item, 'diag')['severity'] == 'warning'),
          isTrue,
        );
        expect(_list(report['takes'], 'takes'), hasLength(4));

        // Strict mode promotes the unresolved override warning to an error and
        // leaves every previously published file byte-identical.
        final strict = await _run(<String>[
          '--config',
          'config.json',
          '--strict',
        ], workingDirectory: root);
        expect(strict.exitCode, 1);
        expect(strict.err, contains('import.strict_warning'));
        expect(strict.err, contains('import.override_unmatched'));
        expect(_snapshot(outDir), snapshot);
        expect(_leftoverStagingNames(Directory(root)), isEmpty);
        expect(_sha256File(skeletonPath), sourceHash);

        // A failed job with a malformed BVH take leaves previous outputs intact.
        File('$root/broken.bvh').writeAsStringSync('HIERARCHY\nROOT Broken\n');
        File('$root/failing.json').writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': 1,
            'skeleton': 'assets/char.glb',
            'animations': ['broken.bvh'],
            'output': 'out',
            'profile': 'generic',
            'basis': SourceBasis.runtime.toJson(),
          }),
        );
        final failing = await _run(<String>[
          '--config',
          'failing.json',
        ], workingDirectory: root);
        expect(failing.exitCode, 1);
        expect(failing.err, contains('error codes:'));
        expect(_snapshot(outDir), snapshot);
        expect(_leftoverStagingNames(Directory(root)), isEmpty);
        expect(_sha256File(skeletonPath), sourceHash);

        // BVH without a declared basis fails with the structured parser code.
        File('$root/no_basis.json').writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': 1,
            'skeleton': 'assets/char.glb',
            'animations': [
              (_repoPath('test/import/formats/fixtures/bvh_known.bvh')),
            ],
            'output': 'out',
            'profile': 'generic',
          }),
        );
        final noBasis = await _run(<String>[
          '--config',
          'no_basis.json',
        ], workingDirectory: root);
        expect(noBasis.exitCode, 1);
        expect(noBasis.err, contains('bvh.missing_basis'));
        expect(_snapshot(outDir), snapshot);
      },
    );

    test(
      'rejects output overlaps, traversal report paths and unsafe destinations',
      () async {
        _copyFixture('$root/assets/char.glb');
        _copyFixture('$root/anims/a.glb');
        final sourceHashes = <String, String>{
          '$root/assets/char.glb': _sha256File('$root/assets/char.glb'),
          '$root/anims/a.glb': _sha256File('$root/anims/a.glb'),
        };

        // Output equals an existing file.
        var result = await _run(<String>[
          '--skeleton',
          'assets/char.glb',
          '--animations',
          'anims/a.glb',
          '--output',
          'assets/char.glb',
          '--profile',
          'generic',
        ], workingDirectory: root);
        expect(result.exitCode, 1);
        expect(result.err, contains('import.output_is_file'));

        // Output directory contains an input source (skeleton file).
        result = await _run(<String>[
          '--skeleton',
          'assets/char.glb',
          '--animations',
          'anims/a.glb',
          '--output',
          'assets',
          '--profile',
          'generic',
        ], workingDirectory: root);
        expect(result.exitCode, 1);
        expect(result.err, contains('import.output_contains_input'));
        expect(_snapshot(Directory('$root/assets')).keys.toList(), <String>[
          'char.glb',
        ]);

        // Output directory nested inside the animation input directory.
        result = await _run(<String>[
          '--skeleton',
          'assets/char.glb',
          '--animations',
          'anims',
          '--output',
          'anims/out',
          '--profile',
          'generic',
        ], workingDirectory: root);
        expect(result.exitCode, 1);
        expect(result.err, contains('import.output_inside_input'));
        expect(Directory('$root/anims/out').existsSync(), isFalse);

        // Output directory equal to the animation input directory.
        result = await _run(<String>[
          '--skeleton',
          'assets/char.glb',
          '--animations',
          'anims',
          '--output',
          'anims',
          '--profile',
          'generic',
        ], workingDirectory: root);
        expect(result.exitCode, 1);
        expect(result.err, contains('import.output_contains_input'));

        // Report path escaping the output directory via `..`.
        final escapedReport = '$root/parent-escape-report.json';
        if (File(escapedReport).existsSync()) File(escapedReport).deleteSync();
        result = await _run(<String>[
          '--skeleton',
          'assets/char.glb',
          '--animations',
          'anims/a.glb',
          '--output',
          'out',
          '--report',
          '../parent-escape-report.json',
          '--profile',
          'generic',
        ], workingDirectory: root);
        expect(result.exitCode, 1);
        expect(result.err, contains('import.report_outside_output'));
        expect(File(escapedReport).existsSync(), isFalse);
        expect(Directory('$root/out').existsSync(), isFalse);

        // Config clip ID traversal is rejected before any writes (exit 2).
        File('$root/traversal.json').writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': 1,
            'skeleton': 'assets/char.glb',
            'output': 'out',
            'profile': 'generic',
            'clips': [
              {'take': 'Idle', 'clipId': '../escape'},
            ],
          }),
        );
        result = await _run(<String>[
          '--config',
          'traversal.json',
        ], workingDirectory: root);
        expect(result.exitCode, 2);
        expect(result.err, contains('import.config_invalid'));
        expect(Directory('$root/out').existsSync(), isFalse);

        // Ambiguous overrides fail the affected take.
        File('$root/ambiguous.json').writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': 1,
            'skeleton': 'assets/char.glb',
            'output': 'out',
            'profile': 'generic',
            'clips': [
              {'take': 'Idle', 'clipId': 'one'},
              {'take': 'Idle', 'clipId': 'two'},
            ],
          }),
        );
        result = await _run(<String>[
          '--config',
          'ambiguous.json',
        ], workingDirectory: root);
        expect(result.exitCode, 1);
        expect(result.err, contains('import.ambiguous_override'));
        expect(Directory('$root/out').existsSync(), isFalse);

        for (final entry in sourceHashes.entries) {
          expect(_sha256File(entry.key), entry.value);
        }
        expect(_leftoverStagingNames(Directory(root)), isEmpty);
      },
    );

    test(
      'rejects report collisions and symlink escapes without touching outputs',
      () async {
        _copyFixture('$root/assets/char.glb');
        Directory('$root/outside').createSync(recursive: true);
        final outsideMarker = File('$root/outside/keep.txt')
          ..writeAsStringSync('outside');

        Future<_CliRun> runImport({String output = 'out', String? report}) {
          return _run(<String>[
            '--skeleton',
            'assets/char.glb',
            '--output',
            output,
            '--profile',
            'generic',
            if (report != null) ...<String>['--report', report],
          ], workingDirectory: root);
        }

        final good = await runImport();
        expect(good.exitCode, 0, reason: good.err);
        final outDir = Directory('$root/out');
        final goodSnapshot = _snapshot(outDir);
        expect(goodSnapshot, isNotEmpty);

        // Report hashes/counts are truthful for a normal published run.
        final report = _decodeJsonFile('$root/out/import-report.json');
        expect(report['errorCodes'], isEmpty);
        for (final raw in _list(report['outputs'], 'outputs')) {
          final item = _map(raw, 'output');
          final path = '$root/out/${item['path']}';
          expect(
            _sha256File(path),
            item['sha256'],
            reason: 'hash ${item['path']}',
          );
          expect(File(path).lengthSync(), item['byteLength']);
        }

        // Any report path that would overwrite a fixed output, clips/** or a
        // reserved generated path is rejected before conversion/staging.
        for (final conflicting in <String>[
          'out/character.glb',
          'out/skeleton.json',
          'out/library.json',
          'out/clips/Idle.motion',
          'out/import-cache.json',
          'out/.import-staging/report.json',
          'out/.import-objects/report.json',
        ]) {
          final result = await runImport(report: conflicting);
          expect(result.exitCode, 1, reason: conflicting);
          expect(
            result.err,
            contains('import.report_collides_output'),
            reason: conflicting,
          );
          expect(_snapshot(outDir), goodSnapshot, reason: conflicting);
          expect(_leftoverStagingNames(Directory(root)), isEmpty);
        }

        // A fresh output directory is not created when validation fails.
        final fresh = await runImport(
          output: 'fresh',
          report: 'fresh/clips/Idle.motion',
        );
        expect(fresh.exitCode, 1);
        expect(fresh.err, contains('import.report_collides_output'));
        expect(Directory('$root/fresh').existsSync(), isFalse);

        // A normal nested report path inside the output is accepted and its
        // outputs[] hashes remain truthful.
        final nested = await runImport(
          output: 'nested',
          report: 'nested/reports/sub/import.json',
        );
        expect(nested.exitCode, 0, reason: nested.err);
        expect(File('$root/nested/import-report.json').existsSync(), isFalse);
        final nestedReport = _decodeJsonFile(
          '$root/nested/reports/sub/import.json',
        );
        expect(nestedReport['result'], 'succeeded');
        expect(
          nestedReport['settings'] is Map<String, Object?> &&
              (nestedReport['settings']! as Map)['report'] ==
                  '$root/nested/reports/sub/import.json',
          isTrue,
        );
        for (final raw in _list(nestedReport['outputs'], 'outputs')) {
          final item = _map(raw, 'output');
          final path = '$root/nested/${item['path']}';
          expect(_sha256File(path), item['sha256']);
          expect(File(path).lengthSync(), item['byteLength']);
        }

        // Report path traversing a symlink under output is rejected even when
        // the symlink target is inside or outside the output tree.
        final out2 = await runImport(output: 'out2');
        expect(out2.exitCode, 0, reason: out2.err);
        Link('$root/out2/escape').createSync('$root/outside');
        final out2WithLinkSnapshot = _snapshot(Directory('$root/out2'));
        final escapedReport = await runImport(
          output: 'out2',
          report: 'out2/escape/report.json',
        );
        expect(escapedReport.exitCode, 1);
        expect(escapedReport.err, contains('import.report_symlink_escape'));
        expect(File('$root/outside/report.json').existsSync(), isFalse);
        expect(_snapshot(Directory('$root/out2')), out2WithLinkSnapshot);

        Link('$root/out2/sub').createSync('$root/outside');
        final out2WithSubSnapshot = _snapshot(Directory('$root/out2'));
        final nestedEscape = await runImport(
          output: 'out2',
          report: 'out2/sub/report.json',
        );
        expect(nestedEscape.exitCode, 1);
        expect(nestedEscape.err, contains('import.report_symlink_escape'));
        expect(File('$root/outside/report.json').existsSync(), isFalse);
        expect(_snapshot(Directory('$root/out2')), out2WithSubSnapshot);

        // A symlinked clips directory or fixed output under the output root is
        // rejected before any write, keeping the outside target untouched.
        Directory('$root/out3').createSync();
        Link('$root/out3/clips').createSync('$root/outside');
        final clipsEscape = await runImport(output: 'out3');
        expect(clipsEscape.exitCode, 1);
        expect(clipsEscape.err, contains('import.output_symlink_escape'));
        expect(File('$root/outside/clips/Idle.motion').existsSync(), isFalse);
        expect(File('$root/outside/keep.txt').readAsStringSync(), 'outside');

        final out4 = await runImport(output: 'out4');
        expect(out4.exitCode, 0, reason: out4.err);
        final victim = File('$root/outside/Idle.motion')
          ..writeAsStringSync('outside-clip');
        File('$root/out4/clips/Idle.motion').deleteSync();
        Link('$root/out4/clips/Idle.motion').createSync(victim.path);
        final out4Snapshot = _snapshot(Directory('$root/out4'));
        final clipEscape = await runImport(output: 'out4');
        expect(clipEscape.exitCode, 1);
        expect(clipEscape.err, contains('import.output_symlink_escape'));
        expect(victim.readAsStringSync(), 'outside-clip');
        expect(_snapshot(Directory('$root/out4')), out4Snapshot);
        expect(outsideMarker.readAsStringSync(), 'outside');
        expect(_leftoverStagingNames(Directory(root)), isEmpty);
      },
    );

    test(
      'missing Blender does not block GLB jobs and fails FBX sources clearly',
      () async {
        _copyFixture('$root/assets/char.glb');
        _copyFixture('$root/assets/anims/a.glb');

        final glbResult = await _run(<String>[
          '--skeleton',
          'assets/char.glb',
          '--animations',
          'assets/anims',
          '--output',
          'out',
          '--profile',
          'generic',
          '--blender',
          '/nonexistent/blender/executable',
        ], workingDirectory: root);
        expect(glbResult.exitCode, 0, reason: glbResult.err);
        final report = _decodeJsonFile('$root/out/import-report.json');
        final blender = _map(
          _map(report['toolVersions'], 'toolVersions')['blender'],
          'blender',
        );
        expect(blender['status'], 'notRequired');
        expect(Directory('$root/out/clips').existsSync(), isTrue);

        File('$root/fake.fbx').writeAsStringSync('not a real fbx');
        final fbxResult = await _run(<String>[
          '--skeleton',
          'assets/char.glb',
          '--animations',
          'fake.fbx',
          '--output',
          'fbx_out',
          '--profile',
          'generic',
          '--blender',
          '/nonexistent/blender/executable',
        ], workingDirectory: root);
        expect(fbxResult.exitCode, 1);
        expect(fbxResult.err, contains('fbx.blender_missing'));
        expect(Directory('$root/fbx_out').existsSync(), isFalse);
      },
    );

    test(
      'imports external glTF and GLB format fixtures without Blender',
      () async {
        final externalGltf = _repoPath(
          'test/import/formats/fixtures/equivalent_external.gltf',
        );
        final result = await _run(<String>[
          '--skeleton',
          externalGltf,
          '--animations',
          externalGltf,
          '--output',
          'ext out',
          '--profile',
          'generic',
        ], workingDirectory: root);
        expect(result.exitCode, 0, reason: result.err);
        final report = _decodeJsonFile('$root/ext out/import-report.json');
        expect(report['result'], 'succeeded');
        expect(_map(report['skeleton'], 'skeleton')['format'], 'gltf');
        final takes = _list(report['takes'], 'takes');
        expect(
          takes.map((take) => _map(take, 'take')['clipId']).toList(),
          <String>['Walk', 'CubicTurn'],
        );
        expect(File('$root/ext out/character.glb').existsSync(), isTrue);
        expect(
          File('$root/ext out/character.glb').readAsBytesSync().sublist(0, 4),
          <int>[0x67, 0x6c, 0x54, 0x46],
        );
        final extOutputs = _list(report['outputs'], 'outputs');
        final extCharacter = extOutputs
            .map((item) => _map(item, 'output'))
            .firstWhere((item) => item['path'] == 'character.glb');
        expect(
          extCharacter['sha256'],
          _sha256File('$root/ext out/character.glb'),
        );
        expect(
          extCharacter['byteLength'],
          File('$root/ext out/character.glb').lengthSync(),
        );
        expect(
          _map(
            _map(report['toolVersions'], 'toolVersions')['blender'],
            'blender',
          )['status'],
          'notRequired',
        );

        final glbFixture = _repoPath(
          'test/import/formats/fixtures/equivalent_glb.glb',
        );
        final glbResult = await _run(<String>[
          '--skeleton',
          glbFixture,
          '--animations',
          glbFixture,
          '--output',
          'glb out',
          '--profile',
          'generic',
        ], workingDirectory: root);
        expect(glbResult.exitCode, 0, reason: glbResult.err);
        final glbReport = _decodeJsonFile('$root/glb out/import-report.json');
        expect(glbReport['result'], 'succeeded');
        final manifest = MotionManifest.fromJsonString(
          File('$root/glb out/library.json').readAsStringSync(),
        );
        expect(manifest.clips.map((entry) => entry.id).toList(), <String>[
          'Walk',
          'CubicTurn',
        ]);
        final skeleton = SkeletonDefinition.fromJson(
          _decodeJsonFile('$root/glb out/skeleton.json'),
        );
        for (final entry in manifest.clips) {
          final bytes = File('$root/glb out/${entry.path}').readAsBytesSync();
          final clip = MotionClipCodec.decode(bytes, skeleton: skeleton);
          expect(clip.id, entry.id);
        }
      },
    );

    test(
      'loop flag wires LoopSeamRepairer and rejects unsuitable cycles',
      () async {
        _copyFixture('$root/assets/char.glb');
        File('$root/loop_ok.json').writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': 1,
            'skeleton': 'assets/char.glb',
            'output': 'loop_out',
            'profile': 'generic',
            'takes': ['Idle'],
            'clips': [
              {
                'take': 'Idle',
                'clipId': 'idle_loop',
                'loop': true,
                'rootPolicy': {'policy': 'preserve'},
              },
            ],
          }),
        );
        final ok = await _run(<String>[
          '--config',
          'loop_ok.json',
        ], workingDirectory: root);
        expect(ok.exitCode, 0, reason: ok.err);
        final report = _decodeJsonFile('$root/loop_out/import-report.json');
        final take = _map(_list(report['takes'], 'takes').single, 'take');
        expect(take['clipId'], 'idle_loop');
        expect(_map(take['settings'], 'settings')['loop'], true);
        final loopRepair = _map(
          _map(take['metadata'], 'metadata')['loopRepair'],
          'loopRepair',
        );
        expect(loopRepair['repaired'], isA<bool>());
        expect(loopRepair['seamPositionError'], isA<num>());
        expect(loopRepair['seamRotationDegrees'], isA<num>());
        expect(
          _map(loopRepair['metadata'], 'loopRepair.metadata')['loop'],
          true,
        );

        File('$root/loop_bad.json').writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': 1,
            'skeleton': 'assets/char.glb',
            'output': 'loop_bad_out',
            'profile': 'generic',
            'takes': ['Walk'],
            'clips': [
              {'take': 'Walk', 'clipId': 'walk_loop', 'loop': true},
            ],
          }),
        );
        final bad = await _run(<String>[
          '--config',
          'loop_bad.json',
        ], workingDirectory: root);
        expect(bad.exitCode, 1);
        expect(bad.err, contains('loop.seam_too_large'));
        expect(Directory('$root/loop_bad_out').existsSync(), isFalse);
      },
    );

    test(
      'publishes byte-identical library and clip payloads from two temp roots',
      () async {
        Future<Directory> makeWorkspace(String name) async {
          final ws = Directory('$root/$name')..createSync(recursive: true);
          _copyFixture('${ws.path}/assets/char.glb');
          _copyFixture('${ws.path}/assets/animations/tiny.glb');
          File('${ws.path}/config/import.json')
            ..parent.createSync(recursive: true)
            ..writeAsStringSync(
              jsonEncode(<String, Object?>{
                'schemaVersion': 1,
                'skeleton': '../assets/char.glb',
                'animations': ['../assets/animations'],
                'output': '../out',
                'profile': 'generic',
              }),
            );
          final run = await _run(<String>[
            '--config',
            'config/import.json',
          ], workingDirectory: ws.path);
          expect(run.exitCode, 0, reason: run.err);
          return ws;
        }

        final first = await makeWorkspace('workspace a');
        final second = await makeWorkspace('workspace b');
        final relativeOutputs = <String>[
          'library.json',
          'skeleton.json',
          'character.glb',
          'clips/Idle.motion',
          'clips/Walk.motion',
          'clips/Run.motion',
          'clips/Jump.motion',
        ];
        for (final relative in relativeOutputs) {
          final a = File('${first.path}/out/$relative');
          final b = File('${second.path}/out/$relative');
          expect(a.existsSync(), isTrue, reason: relative);
          expect(b.existsSync(), isTrue, reason: relative);
          expect(a.lengthSync(), b.lengthSync(), reason: relative);
          expect(_sha256File(a.path), _sha256File(b.path), reason: relative);
          expect(
            utf8.decode(a.readAsBytesSync(), allowMalformed: true),
            isNot(contains(first.path)),
            reason: '$relative first path',
          );
        }
        final libraryText = File(
          '${first.path}/out/library.json',
        ).readAsStringSync();
        expect(libraryText, isNot(contains(root)));
        expect(libraryText, isNot(contains('workspace a')));
        final skeleton = SkeletonDefinition.fromJson(
          _decodeJsonFile('${first.path}/out/skeleton.json'),
        );
        for (final relative in <String>[
          'clips/Idle.motion',
          'clips/Walk.motion',
          'clips/Run.motion',
          'clips/Jump.motion',
        ]) {
          final clip = MotionClipCodec.decode(
            File('${first.path}/out/$relative').readAsBytesSync(),
            skeleton: skeleton,
          );
          expect(jsonEncode(clip.metadata), isNot(contains(root)));
          expect(jsonEncode(clip.metadata), isNot(contains('workspace a')));
        }
        final cacheA = File('${first.path}/out.import-cache.json');
        final cacheB = File('${second.path}/out.import-cache.json');
        expect(cacheA.existsSync(), isTrue);
        expect(cacheB.existsSync(), isTrue);
        expect(cacheA.readAsStringSync(), isNot(contains(first.path)));
        expect(cacheB.readAsStringSync(), isNot(contains(second.path)));
        final cacheJsonA = _decodeJsonFile(cacheA.path);
        final cacheJsonB = _decodeJsonFile(cacheB.path);
        final artifactsA = _list(cacheJsonA['artifacts'], 'artifacts');
        final artifactsB = _list(cacheJsonB['artifacts'], 'artifacts');
        expect(artifactsA, hasLength(artifactsB.length));
        for (var i = 0; i < artifactsA.length; i++) {
          final a = _map(artifactsA[i], 'artifact');
          final b = _map(artifactsB[i], 'artifact');
          expect(a['path'], b['path']);
          expect(a['key'], b['key'], reason: 'cache key ${a['path']}');
          expect(a['contentHash'], b['contentHash']);
        }
        // The report keeps absolute provenance for actionability.
        final report = _decodeJsonFile('${first.path}/out/import-report.json');
        final takes = _list(report['takes'], 'takes');
        expect(takes, isNotEmpty);
        for (final raw in takes) {
          final take = _map(raw, 'take');
          expect(take['source'], contains(first.path));
          expect(
            _map(take['settings'], 'take.settings')['source'],
            contains(first.path),
          );
          expect(
            _map(take['settings'], 'take.settings')['sourceRef'],
            '../assets/animations/tiny.glb',
          );
        }
      },
    );

    test('successful rerun replaces existing outputs atomically', () async {
      _copyFixture('$root/assets/char.glb');
      File('$root/first.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'skeleton': 'assets/char.glb',
          'output': 'out',
          'profile': 'generic',
          'takes': ['Idle'],
        }),
      );
      final first = await _run(<String>[
        '--config',
        'first.json',
      ], workingDirectory: root);
      expect(first.exitCode, 0, reason: first.err);
      final outDir = Directory('$root/out');
      expect(_snapshot(outDir).keys, contains('clips/Idle.motion'));
      expect(_snapshot(outDir).keys, isNot(contains('clips/Walk.motion')));

      File('$root/second.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'skeleton': 'assets/char.glb',
          'output': 'out',
          'profile': 'generic',
          'takes': ['Walk'],
          'clips': [
            {'take': 'Walk', 'clipId': 'walk_only'},
          ],
        }),
      );
      final second = await _run(<String>[
        '--config',
        'second.json',
      ], workingDirectory: root);
      expect(second.exitCode, 0, reason: second.err);
      final snapshot = _snapshot(outDir);
      expect(snapshot.keys, contains('clips/walk_only.motion'));
      expect(snapshot.keys, isNot(contains('clips/Idle.motion')));
      final manifest = MotionManifest.fromJsonString(
        File('${outDir.path}/library.json').readAsStringSync(),
      );
      expect(manifest.clips.map((entry) => entry.id).toList(), <String>[
        'walk_only',
      ]);
      expect(_leftoverStagingNames(Directory(root)), isEmpty);
    });

    test(
      'usage, help and configuration errors use documented exit codes',
      () async {
        final help = await _run(<String>['--help'], workingDirectory: root);
        expect(help.exitCode, 0);
        expect(help.out, contains('--config'));
        expect(help.out, contains('--dry-run'));

        final unknown = await _run(<String>[
          '--definitely-not-a-flag',
        ], workingDirectory: root);
        expect(unknown.exitCode, 2);
        expect(unknown.err, contains('error:'));

        final unexpected = await _run(<String>[
          'positional',
        ], workingDirectory: root);
        expect(unexpected.exitCode, 2);

        final missingConfig = await _run(<String>[
          '--config',
          'missing.json',
        ], workingDirectory: root);
        expect(missingConfig.exitCode, 2);
        expect(missingConfig.err, contains('import.config_not_found'));

        File('$root/v2.json').writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': 2,
            'skeleton': 's.glb',
            'output': 'o',
          }),
        );
        final badVersion = await _run(<String>[
          '--config',
          'v2.json',
        ], workingDirectory: root);
        expect(badVersion.exitCode, 2);
        expect(badVersion.err, contains('import.config_unsupported_version'));
        expect(Directory('$root/o').existsSync(), isFalse);
      },
    );
  });
}

bool inputPathsHash(Map<String, String> before) {
  for (final entry in before.entries) {
    if (!File(entry.key).existsSync() ||
        _sha256File(entry.key) != entry.value) {
      return false;
    }
  }
  return true;
}
