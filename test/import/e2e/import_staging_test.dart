import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/import/import_cache.dart';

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

String _read(String root, String relative) =>
    File('$root/$relative').readAsStringSync();

bool _exists(String root, String relative) =>
    File('$root/$relative').existsSync();

Future<ImportPublishResult> _publish(
  Directory dir, {
  required Map<String, String> files,
  String manifestPath = 'library.json',
  List<String> afterManifest = const <String>[],
  Set<String> ownedPaths = const <String>{},
}) async {
  final staging = await ImportStaging.open(dir.path);
  for (final entry in files.entries) {
    await staging.writeString(entry.key, entry.value);
  }
  return staging.publish(
    manifestPath: manifestPath,
    afterManifest: afterManifest,
    ownedPaths: ownedPaths,
  );
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('sl016_staging_test_');
  });

  tearDown(() {
    // Restore permissions so read-only failure-injection dirs can be removed.
    for (final entity in tempDir.listSync(recursive: true)) {
      if (entity is Directory) {
        entity.parent.createSync(recursive: true);
        Process.runSync('chmod', <String>['u+rwx', entity.path]);
      }
    }
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('ImportStaging publish', () {
    test(
      'publishes payloads, manifest, metadata in order and prunes only owned paths',
      () async {
        await _publish(
          tempDir,
          files: <String, String>{
            'character.glb': 'character-bytes',
            'skeleton.json': '{"skeleton":1}',
            'clips/walk.motion': 'walk-v1',
            'clips/old.motion': 'old-v1',
            'library.json': '{"clips":["walk","old"]}',
            'import-report.json': '{"run":1}',
            'import-cache.json': '{"schemaVersion":1,"artifacts":[]}',
          },
          afterManifest: const <String>[
            'import-report.json',
            'import-cache.json',
          ],
        );
        // Unrelated user files in managed and unmanaged locations.
        File('${tempDir.path}/notes.txt').writeAsStringSync('keep me');
        File(
          '${tempDir.path}/clips/custom_keep.motion',
        ).writeAsStringSync('user clip');

        final events = <String>[];
        final staging = await ImportStaging.open(tempDir.path);
        expect(staging.recoveryAction, ImportRecoveryAction.none);
        await staging.writeString('clips/walk.motion', 'walk-v2');
        await staging.writeString('clips/run.motion', 'run-v2');
        await staging.writeString('library.json', '{"clips":["walk","run"]}');
        await staging.writeString('import-report.json', '{"run":2}');
        await staging.writeString('import-cache.json', '{"schemaVersion":2}');
        final result = await staging.publish(
          manifestPath: 'library.json',
          afterManifest: const <String>[
            'import-report.json',
            'import-cache.json',
          ],
          ownedPaths: <String>{
            'clips/walk.motion',
            'clips/old.motion',
            'character.glb',
            'skeleton.json',
            'library.json',
          },
          retainedPaths: const <String>{'character.glb', 'skeleton.json'},
          onEvent: (event) =>
              events.add('${event.phase.name}:${event.path ?? ''}'),
        );

        expect(result.manifestPath, 'library.json');
        expect(result.publishedPaths, <String>[
          'clips/run.motion',
          'clips/walk.motion',
          'library.json',
          'import-cache.json',
          'import-report.json',
        ]);
        expect(result.removedStalePaths, <String>['clips/old.motion']);
        expect(events, <String>[
          'backup:clips/walk.motion',
          'backup:library.json',
          'backup:import-cache.json',
          'backup:import-report.json',
          'backup:clips/old.motion',
          'payload:clips/run.motion',
          'payload:clips/walk.motion',
          'manifest:library.json',
          'metadata:import-cache.json',
          'metadata:import-report.json',
          'prune:clips/old.motion',
        ]);
        expect(_read(tempDir.path, 'clips/walk.motion'), 'walk-v2\n');
        expect(_read(tempDir.path, 'clips/run.motion'), 'run-v2\n');
        expect(
          _read(tempDir.path, 'library.json'),
          '{"clips":["walk","run"]}\n',
        );
        expect(_read(tempDir.path, 'import-report.json'), '{"run":2}\n');
        expect(
          _read(tempDir.path, 'import-cache.json'),
          '{"schemaVersion":2}\n',
        );
        // Unchanged outputs retained; stale owned clip removed.
        expect(_read(tempDir.path, 'character.glb'), 'character-bytes\n');
        expect(_read(tempDir.path, 'skeleton.json'), '{"skeleton":1}\n');
        expect(_exists(tempDir.path, 'clips/old.motion'), isFalse);
        // Unrelated files are never deleted.
        expect(_read(tempDir.path, 'notes.txt'), 'keep me');
        expect(_read(tempDir.path, 'clips/custom_keep.motion'), 'user clip');
        expect(
          Directory('${tempDir.path}/$importStagingDirectoryName').existsSync(),
          isFalse,
        );
      },
    );

    test('rejects traversal, missing manifest and unstaged metadata', () async {
      final staging = await ImportStaging.open(tempDir.path);
      await expectLater(
        staging.writeString('../escape.txt', 'x'),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        staging.writeString('/abs.txt', 'x'),
        throwsA(isA<Exception>()),
      );
      await staging.writeString('clips/a.motion', 'a');
      await staging.writeString('library.json', '{}');
      await expectLater(
        staging.publish(
          manifestPath: 'library.json',
          afterManifest: const <String>['import-report.json'],
        ),
        throwsA(isA<Exception>()),
      );
      await staging.abort();
      expect(_exists(tempDir.path, 'clips/a.motion'), isFalse);
      expect(_exists(tempDir.path, 'library.json'), isFalse);
      expect(
        Directory('${tempDir.path}/$importStagingDirectoryName').existsSync(),
        isFalse,
      );
    });

    test('abort discards staging without touching published outputs', () async {
      final first = await _publish(
        tempDir,
        files: <String, String>{
          'clips/walk.motion': 'walk-v1',
          'library.json': '{"clips":["walk"]}',
        },
      );
      expect(first.publishedPaths, <String>[
        'clips/walk.motion',
        'library.json',
      ]);

      final staging = await ImportStaging.open(tempDir.path);
      await staging.writeString('clips/walk.motion', 'walk-partial');
      await staging.writeString('library.json', '{"clips":[]}');
      await staging.abort();
      expect(_read(tempDir.path, 'clips/walk.motion'), 'walk-v1\n');
      expect(_read(tempDir.path, 'library.json'), '{"clips":["walk"]}\n');
      expect(
        Directory('${tempDir.path}/$importStagingDirectoryName').existsSync(),
        isFalse,
      );
    });

    test(
      'failed publish restores replaced payloads and creates nothing',
      () async {
        await _publish(
          tempDir,
          files: <String, String>{
            'clips/a.motion': 'a-v1',
            'clips/b.motion': 'b-v1',
            'library.json': '{"clips":["a","b"]}',
          },
        );

        // A read-only target directory makes the final payload rename fail
        // after earlier renames already succeeded.
        final blocked = Directory('${tempDir.path}/zblocked')..createSync();
        Process.runSync('chmod', <String>['555', blocked.path]);

        final staging = await ImportStaging.open(tempDir.path);
        await staging.writeString('clips/a.motion', 'a-v2');
        await staging.writeString('clips/c.motion', 'c-v2');
        await staging.writeString('zblocked/z.motion', 'z-v2');
        await staging.writeString('library.json', '{"clips":["a","c","z"]}');
        await expectLater(
          staging.publish(manifestPath: 'library.json'),
          throwsA(anything),
        );

        // Every prior file is restored byte-for-byte, the new clip is gone and
        // the old manifest still describes the library.
        expect(_read(tempDir.path, 'clips/a.motion'), 'a-v1\n');
        expect(_read(tempDir.path, 'clips/b.motion'), 'b-v1\n');
        expect(_read(tempDir.path, 'library.json'), '{"clips":["a","b"]}\n');
        expect(_exists(tempDir.path, 'clips/c.motion'), isFalse);
        expect(
          Directory('${tempDir.path}/$importStagingDirectoryName').existsSync(),
          isFalse,
        );
        Process.runSync('chmod', <String>['755', blocked.path]);
      },
    );
  });

  group('ImportStaging recovery', () {
    Future<ProcessResult> runCrash(
      String mode, {
      required Map<String, String> files,
      String arg = '',
      List<String> afterManifest = const <String>[],
      Set<String> ownedPaths = const <String>{},
    }) async {
      final specFile = File('${tempDir.path}/.crash-spec.json');
      specFile.parent.createSync(recursive: true);
      specFile.writeAsStringSync(
        jsonEncode(<String, Object?>{
          'files': <Object?>[
            for (final entry in files.entries)
              <String, Object?>{'path': entry.key, 'content': entry.value},
          ],
          'manifestPath': 'library.json',
          'afterManifest': afterManifest,
          'ownedPaths': ownedPaths.toList(),
        }),
      );
      final helper = File(
        '${Directory.current.path}/test/import/e2e/support/crash_publish.dart',
      );
      // Place the spec outside the output directory so it is never an output.
      final externalSpec = File(
        '${Directory.systemTemp.path}/sl016_spec_${DateTime.now().microsecondsSinceEpoch}.json',
      );
      externalSpec.writeAsStringSync(specFile.readAsStringSync());
      specFile.deleteSync();
      final result = await Process.run(_dartExecutable(), <String>[
        'run',
        helper.path,
        tempDir.path,
        mode,
        externalSpec.path,
        if (arg.isNotEmpty) arg,
      ], workingDirectory: Directory.current.path);
      externalSpec.deleteSync();
      return result;
    }

    Future<void> publishPriorGeneration() async {
      await _publish(
        tempDir,
        files: <String, String>{
          'clips/a.motion': 'a-v1',
          'clips/b.motion': 'b-v1',
          'clips/old.motion': 'old-v1',
          'library.json': '{"clips":["a","b","old"],"v":1}',
          'import-report.json': '{"v":1}',
          'import-cache.json': '{"v":1}',
        },
        afterManifest: const <String>[
          'import-report.json',
          'import-cache.json',
        ],
      );
      File('${tempDir.path}/keep-me.txt').writeAsStringSync('unrelated');
    }

    test(
      'interrupted staging leaves prior library untouched and is discarded',
      () async {
        await publishPriorGeneration();
        final crash = await runCrash(
          'staging',
          files: <String, String>{
            'clips/a.motion': 'a-v2',
            'clips/new.motion': 'new-v2',
            'library.json': '{"clips":["a","new"],"v":2}',
          },
        );
        expect(crash.exitCode, 137);
        expect(
          Directory('${tempDir.path}/$importStagingDirectoryName').existsSync(),
          isTrue,
        );
        expect(
          _read(tempDir.path, 'library.json'),
          '{"clips":["a","b","old"],"v":1}\n',
        );
        final staging = await ImportStaging.open(tempDir.path);
        expect(staging.recoveryAction, ImportRecoveryAction.discardedStaging);
        expect(_read(tempDir.path, 'clips/a.motion'), 'a-v1\n');
        expect(
          _read(tempDir.path, 'library.json'),
          '{"clips":["a","b","old"],"v":1}\n',
        );
        expect(_read(tempDir.path, 'keep-me.txt'), 'unrelated');
        await staging.abort();
      },
    );

    test(
      'crash mid-publish rolls back to the prior library on recovery',
      () async {
        await publishPriorGeneration();
        final crash = await runCrash(
          'payload',
          arg: 'clips/b.motion',
          files: <String, String>{
            'clips/a.motion': 'a-v2',
            'clips/b.motion': 'b-v2',
            'clips/new.motion': 'new-v2',
            'library.json': '{"clips":["a","b","new"],"v":2}',
            'import-report.json': '{"v":2}',
            'import-cache.json': '{"v":2}',
          },
          afterManifest: const <String>[
            'import-report.json',
            'import-cache.json',
          ],
          ownedPaths: <String>{
            'clips/a.motion',
            'clips/b.motion',
            'clips/old.motion',
            'library.json',
          },
        );
        expect(crash.exitCode, 137);
        // The crash happened after a.motion was replaced and before the
        // manifest: the on-disk state is mid-publish until recovery runs.
        expect(_read(tempDir.path, 'clips/a.motion'), 'a-v2\n');
        expect(
          _read(tempDir.path, 'library.json'),
          '{"clips":["a","b","old"],"v":1}\n',
        );

        expect(
          ImportStaging.recover(tempDir.path),
          ImportRecoveryAction.rolledBack,
        );
        expect(_read(tempDir.path, 'clips/a.motion'), 'a-v1\n');
        expect(_read(tempDir.path, 'clips/b.motion'), 'b-v1\n');
        expect(_read(tempDir.path, 'clips/old.motion'), 'old-v1\n');
        expect(
          _read(tempDir.path, 'library.json'),
          '{"clips":["a","b","old"],"v":1}\n',
        );
        expect(_read(tempDir.path, 'import-report.json'), '{"v":1}\n');
        expect(_read(tempDir.path, 'import-cache.json'), '{"v":1}\n');
        expect(_exists(tempDir.path, 'clips/new.motion'), isFalse);
        expect(_read(tempDir.path, 'keep-me.txt'), 'unrelated');
        expect(
          Directory('${tempDir.path}/$importStagingDirectoryName').existsSync(),
          isFalse,
        );
        final staging = await ImportStaging.open(tempDir.path);
        expect(staging.recoveryAction, ImportRecoveryAction.none);
        await staging.abort();

        // A subsequent publish succeeds normally after recovery.
        final third = await _publish(
          tempDir,
          files: <String, String>{
            'clips/a.motion': 'a-v3',
            'clips/b.motion': 'b-v3',
            'library.json': '{"clips":["a","b"],"v":3}',
          },
          ownedPaths: <String>{'clips/old.motion', 'library.json'},
        );
        expect(third.removedStalePaths, <String>['clips/old.motion']);
        expect(_read(tempDir.path, 'clips/a.motion'), 'a-v3\n');
        expect(_read(tempDir.path, 'clips/b.motion'), 'b-v3\n');
        expect(_exists(tempDir.path, 'clips/old.motion'), isFalse);
      },
    );

    test(
      'crash after manifest publish rolls forward and keeps new library',
      () async {
        await publishPriorGeneration();
        final crash = await runCrash(
          'metadata',
          files: <String, String>{
            'clips/a.motion': 'a-v2',
            'clips/new.motion': 'new-v2',
            'library.json': '{"clips":["a","new"],"v":2}',
            'import-report.json': '{"v":2}',
            'import-cache.json': '{"v":2}',
          },
          afterManifest: const <String>[
            'import-report.json',
            'import-cache.json',
          ],
          ownedPaths: <String>{
            'clips/a.motion',
            'clips/b.motion',
            'clips/old.motion',
            'library.json',
          },
        );
        expect(crash.exitCode, 137);
        expect(
          _read(tempDir.path, 'library.json'),
          '{"clips":["a","new"],"v":2}\n',
        );
        expect(_read(tempDir.path, 'clips/a.motion'), 'a-v2\n');
        expect(_read(tempDir.path, 'clips/new.motion'), 'new-v2\n');

        expect(
          ImportStaging.recover(tempDir.path),
          ImportRecoveryAction.rolledForward,
        );
        expect(
          _read(tempDir.path, 'library.json'),
          '{"clips":["a","new"],"v":2}\n',
        );
        expect(_read(tempDir.path, 'clips/a.motion'), 'a-v2\n');
        expect(_read(tempDir.path, 'clips/new.motion'), 'new-v2\n');
        expect(_read(tempDir.path, 'keep-me.txt'), 'unrelated');
        expect(
          Directory('${tempDir.path}/$importStagingDirectoryName').existsSync(),
          isFalse,
        );
        final staging = await ImportStaging.open(tempDir.path);
        expect(staging.recoveryAction, ImportRecoveryAction.none);
        await staging.abort();
      },
    );

    test(
      'a failure on the second prune restores the first stale clip',
      () async {
        await _publish(
          tempDir,
          files: {
            'clips/a.motion': 'old-a',
            'clips/b.motion': 'old-b',
            'library.json': '{"clips":["a","b"]}',
          },
        );
        final staging = await ImportStaging.open(tempDir.path);
        await staging.writeString('library.json', '{"clips":[]}');
        await expectLater(
          staging.publish(
            manifestPath: 'library.json',
            ownedPaths: {'clips/a.motion', 'clips/b.motion'},
            onEvent: (event) {
              if (event.phase == ImportPublishPhase.prune &&
                  event.path == 'clips/b.motion') {
                expect(_exists(tempDir.path, 'clips/a.motion'), isFalse);
                throw StateError('injected prune failure');
              }
            },
          ),
          throwsStateError,
        );
        expect(_read(tempDir.path, 'clips/a.motion'), 'old-a\n');
        expect(_read(tempDir.path, 'clips/b.motion'), 'old-b\n');
        expect(_read(tempDir.path, 'library.json'), '{"clips":["a","b"]}\n');
      },
    );

    test(
      'repoints old manifest to immutable payload copies before touching canonical paths',
      () async {
        final manifestV1 = jsonEncode(<String, Object?>{
          'clips': <Object?>[
            <String, Object?>{'id': 'walk', 'path': 'clips/walk.motion'},
            <String, Object?>{'id': 'old', 'path': 'clips/old.motion'},
          ],
        });
        await _publish(
          tempDir,
          files: <String, String>{
            'clips/walk.motion': 'walk-v1',
            'clips/old.motion': 'old-v1',
            'library.json': manifestV1,
          },
        );
        final manifestV2 = jsonEncode(<String, Object?>{
          'clips': <Object?>[
            <String, Object?>{'id': 'walk', 'path': 'clips/walk.motion'},
          ],
        });
        final events = <String>[];
        var compatPath = '';
        final staging = await ImportStaging.open(tempDir.path);
        await staging.writeString('clips/walk.motion', 'walk-v2');
        await staging.writeString('library.json', manifestV2);
        final result = await staging.publish(
          manifestPath: 'library.json',
          ownedPaths: const <String>{'clips/old.motion'},
          onEvent: (event) {
            events.add('${event.phase.name}:${event.path ?? ''}');
            if (event.phase == ImportPublishPhase.compatManifest) {
              final oldCompat =
                  jsonDecode(
                        File('${tempDir.path}/library.json').readAsStringSync(),
                      )
                      as Map<String, Object?>;
              final clip = (oldCompat['clips']! as List)
                  .cast<Map<String, Object?>>()
                  .first;
              compatPath = clip['path']! as String;
              expect(compatPath, startsWith('.import-objects/old-'));
              expect(compatPath, endsWith('/clips/walk.motion'));
              expect(
                File('${tempDir.path}/$compatPath').readAsStringSync(),
                'walk-v1\n',
              );
              expect(
                File('${tempDir.path}/clips/walk.motion').readAsStringSync(),
                'walk-v1\n',
              );
            }
          },
        );
        expect(result.removedStalePaths, <String>['clips/old.motion']);
        expect(
          events.indexOf('compatManifest:library.json'),
          lessThan(events.indexOf('payload:clips/walk.motion')),
        );
        expect(
          events.indexOf('payload:clips/walk.motion'),
          lessThan(events.indexOf('manifest:library.json')),
        );
        expect(compatPath, isNotEmpty);
        expect(_read(tempDir.path, 'clips/walk.motion'), 'walk-v2\n');
        expect(
          File('${tempDir.path}/library.json').readAsStringSync(),
          '$manifestV2\n',
        );
        expect(
          Directory('${tempDir.path}/$importObjectsDirectoryName').existsSync(),
          isFalse,
        );
      },
    );

    test(
      'crash after payload rename before manifest leaves old manifest on immutable old bytes',
      () async {
        final manifestV1 = jsonEncode(<String, Object?>{
          'clips': <Object?>[
            <String, Object?>{'id': 'a', 'path': 'clips/a.motion'},
          ],
        });
        await _publish(
          tempDir,
          files: <String, String>{
            'clips/a.motion': 'a-v1',
            'library.json': manifestV1,
          },
        );
        File('${tempDir.path}/keep-me.txt').writeAsStringSync('unrelated');
        final specFile = File('${tempDir.path}/.spec.json');
        specFile.writeAsStringSync(
          jsonEncode(<String, Object?>{
            'files': <Object?>[
              <String, Object?>{'path': 'clips/a.motion', 'content': 'a-v2'},
              <String, Object?>{'path': 'clips/b.motion', 'content': 'b-v2'},
              <String, Object?>{
                'path': 'library.json',
                'content': jsonEncode(<String, Object?>{
                  'clips': <Object?>[
                    <String, Object?>{'id': 'a', 'path': 'clips/a.motion'},
                    <String, Object?>{'id': 'b', 'path': 'clips/b.motion'},
                  ],
                }),
              },
            ],
            'manifestPath': 'library.json',
            'afterManifest': <String>[],
            'ownedPaths': <String>[],
          }),
        );
        final helper = File(
          '${Directory.current.path}/test/import/e2e/support/crash_publish.dart',
        );
        final crash = await Process.run(_dartExecutable(), <String>[
          'run',
          helper.path,
          tempDir.path,
          'payload',
          specFile.path,
          'clips/b.motion',
        ], workingDirectory: Directory.current.path);
        expect(crash.exitCode, 137, reason: crash.stderr.toString());
        // The first canonical payload was already replaced by new bytes...
        expect(_read(tempDir.path, 'clips/a.motion'), 'a-v2\n');
        // ...while the old manifest points at the immutable old copy.
        final oldManifest =
            jsonDecode(File('${tempDir.path}/library.json').readAsStringSync())
                as Map<String, Object?>;
        final oldClip = (oldManifest['clips']! as List)
            .cast<Map<String, Object?>>()
            .first;
        final oldPath = oldClip['path']! as String;
        expect(oldPath, startsWith('.import-objects/old-'));
        expect(File('${tempDir.path}/$oldPath').readAsStringSync(), 'a-v1\n');
        expect(_read(tempDir.path, 'keep-me.txt'), 'unrelated');

        // Explicit recovery restores the prior library byte-for-byte and
        // removes the temporary objects/staging.
        expect(
          ImportStaging.recover(tempDir.path),
          ImportRecoveryAction.rolledBack,
        );
        expect(_read(tempDir.path, 'clips/a.motion'), 'a-v1\n');
        expect(
          File('${tempDir.path}/library.json').readAsStringSync(),
          '$manifestV1\n',
        );
        expect(_exists(tempDir.path, 'clips/b.motion'), isFalse);
        expect(_read(tempDir.path, 'keep-me.txt'), 'unrelated');
        expect(
          Directory('${tempDir.path}/$importObjectsDirectoryName').existsSync(),
          isFalse,
        );
        expect(
          Directory('${tempDir.path}/$importStagingDirectoryName').existsSync(),
          isFalse,
        );
      },
    );

    test(
      'rejects symlinked output paths and preserves outside files',
      () async {
        final outside = Directory.systemTemp.createTempSync('sl016_outside_');
        addTearDown(() {
          if (outside.existsSync()) outside.deleteSync(recursive: true);
        });
        final outsideFile = File('${outside.path}/walk.motion')
          ..writeAsStringSync('outside');
        await _publish(
          tempDir,
          files: <String, String>{
            'clips/walk.motion': 'walk-v1',
            'library.json': '{"clips":[]}',
          },
        );
        // Replace the clips directory with a symlink to the outside directory.
        Directory('${tempDir.path}/clips').deleteSync(recursive: true);
        Link('${tempDir.path}/clips').createSync(outside.path);
        final staging = await ImportStaging.open(tempDir.path);
        await staging.writeString('clips/walk.motion', 'walk-v2');
        await staging.writeString('library.json', '{"clips":[]}');
        await expectLater(
          staging.publish(manifestPath: 'library.json'),
          throwsA(isA<Exception>()),
        );
        expect(outsideFile.readAsStringSync(), 'outside');
        expect(
          outside.listSync().whereType<File>().map((f) => f.path).toList(),
          <String>[outsideFile.path],
        );
        expect(_read(tempDir.path, 'library.json'), '{"clips":[]}\n');
        await staging.abort();
      },
    );
  });
}
