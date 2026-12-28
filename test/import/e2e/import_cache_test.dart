import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/import/import_cache.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';

ImportCacheArtifact _artifact({
  required String kind,
  required String id,
  required String path,
  required List<int> bytes,
  required ImportDependencyKey dependencies,
  double? duration,
  Map<String, Object?> metadata = const <String, Object?>{},
}) {
  final onDiskPath = path;
  return ImportCacheArtifact(
    kind: kind,
    id: id,
    path: onDiskPath,
    contentHash: importBytesSha256Hex(bytes),
    byteLength: bytes.length,
    duration: duration,
    metadata: metadata,
    dependencies: dependencies,
  );
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('sl016_cache_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  void writeOutput(String relativePath, List<int> bytes) {
    final file = File('${tempDir.path}/$relativePath');
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(bytes, flush: true);
  }

  group('ImportDependencyKey', () {
    test('digest is order independent and covers every category', () {
      final a = ImportDependencyKey(
        source: <String, String>{'walk.glb': 'a' * 64, 'idle.glb': 'b' * 64},
        referencedFiles: <String, String>{'walk.bin': 'c' * 64},
        rig: <String, Object?>{'profile': 'mixamo', 'skeleton': 'd' * 64},
        converterVersions: <String, String>{'normalizer': '1', 'codec': '2'},
        settings: <String, Object?>{'clipId': 'walk', 'loop': true},
        sidecars: <String, String>{'walk.contacts.json': 'e' * 64},
      );
      final b = ImportDependencyKey(
        source: <String, String>{'idle.glb': 'b' * 64, 'walk.glb': 'a' * 64},
        referencedFiles: <String, String>{'walk.bin': 'c' * 64},
        rig: <String, Object?>{'skeleton': 'd' * 64, 'profile': 'mixamo'},
        converterVersions: <String, String>{'codec': '2', 'normalizer': '1'},
        settings: <String, Object?>{'loop': true, 'clipId': 'walk'},
        sidecars: <String, String>{'walk.contacts.json': 'e' * 64},
      );
      expect(a.digest, b.digest);
      expect(a.canonicalJson, b.canonicalJson);
      expect(a.changedFrom(b), isEmpty);

      final variants = <String, ImportDependencyKey>{
        'source': ImportDependencyKey(
          source: <String, String>{'walk.glb': 'f' * 64, 'idle.glb': 'b' * 64},
          referencedFiles: a.referencedFiles,
          rig: a.rig,
          converterVersions: a.converterVersions,
          settings: a.settings,
          sidecars: a.sidecars,
        ),
        'referencedFiles': ImportDependencyKey(
          source: a.source,
          referencedFiles: <String, String>{'walk.bin': '1' * 64},
          rig: a.rig,
          converterVersions: a.converterVersions,
          settings: a.settings,
          sidecars: a.sidecars,
        ),
        'rig': ImportDependencyKey(
          source: a.source,
          referencedFiles: a.referencedFiles,
          rig: <String, Object?>{'profile': 'mixamo', 'skeleton': '2' * 64},
          converterVersions: a.converterVersions,
          settings: a.settings,
          sidecars: a.sidecars,
        ),
        'converterVersions': ImportDependencyKey(
          source: a.source,
          referencedFiles: a.referencedFiles,
          rig: a.rig,
          converterVersions: <String, String>{'normalizer': '9', 'codec': '2'},
          settings: a.settings,
          sidecars: a.sidecars,
        ),
        'settings': ImportDependencyKey(
          source: a.source,
          referencedFiles: a.referencedFiles,
          rig: a.rig,
          converterVersions: a.converterVersions,
          settings: <String, Object?>{'clipId': 'walk', 'loop': false},
          sidecars: a.sidecars,
        ),
        'sidecars': ImportDependencyKey(
          source: a.source,
          referencedFiles: a.referencedFiles,
          rig: a.rig,
          converterVersions: a.converterVersions,
          settings: a.settings,
          sidecars: <String, String>{'walk.contacts.json': '3' * 64},
        ),
      };
      for (final entry in variants.entries) {
        expect(
          entry.value.digest,
          isNot(a.digest),
          reason: 'changing ${entry.key} must change the digest',
        );
        expect(entry.value.changedFrom(a), <String>[
          entry.key,
        ], reason: 'exactly ${entry.key} changed');
      }
    });

    test('round-trips through JSON and rejects malformed dependency maps', () {
      final key = ImportDependencyKey(
        source: <String, String>{'walk.glb': 'a' * 64},
        rig: <String, Object?>{
          'profile': 'mixamo',
          'rest': <String, Object?>{
            'hips': <double>[0.0, 1.0],
          },
        },
        converterVersions: <String, String>{'bridge': '4.2.2'},
        settings: <String, Object?>{
          'loop': true,
          'tags': <String>['walk'],
        },
      );
      final decoded = ImportDependencyKey.fromJson(
        jsonDecode(key.canonicalJson) as Map<String, Object?>,
      );
      expect(decoded.digest, key.digest);
      expect(decoded.changedFrom(key), isEmpty);
      expect(
        () => ImportDependencyKey.fromJson(<String, Object?>{
          'source': <String, Object?>{'walk.glb': 7},
          'referencedFiles': <String, Object?>{},
          'rig': <String, Object?>{},
          'converterVersions': <String, Object?>{},
          'settings': <String, Object?>{},
          'sidecars': <String, Object?>{},
        }),
        throwsA(anything),
      );
    });
  });

  group('ImportCache persistence and lookup', () {
    test(
      'save/load round-trip preserves artifacts and canonical ordering',
      () async {
        final bytes = utf8.encode('clip-walk');
        writeOutput('clips/walk.motion', bytes);
        final cache = ImportCache(
          metadata: <String, Object?>{
            'sourceIndex': <String, Object?>{
              '/source/walk.glb': <String, Object?>{'takes': <Object?>[]},
            },
          },
        );
        cache.put(
          _artifact(
            kind: ImportArtifactKind.clip,
            id: 'walk',
            path: 'clips/walk.motion',
            bytes: bytes,
            duration: 1.25,
            metadata: <String, Object?>{
              'source': <String, Object?>{'format': 'glb'},
              'tags': <String>['locomotion', 'base'],
            },
            dependencies: ImportDependencyKey(
              source: <String, String>{'walk.glb': 'a' * 64},
              rig: <String, Object?>{'profile': 'mixamo'},
              converterVersions: <String, String>{'normalizer': '1'},
              settings: <String, Object?>{'clipId': 'walk'},
            ),
          ),
        );
        cache.put(
          _artifact(
            kind: ImportArtifactKind.character,
            id: 'character',
            path: 'character.glb',
            bytes: utf8.encode('glb'),
            dependencies: ImportDependencyKey(
              source: <String, String>{'base.fbx': 'b' * 64},
              rig: <String, Object?>{'profile': 'mixamo'},
              converterVersions: <String, String>{'bridge': '4.2.2'},
            ),
          ),
        );

        await cache.save(tempDir.path);
        final cacheFile = File(importCacheFilePath(tempDir.path));
        expect(cacheFile.path, '${tempDir.path}.import-cache.json');
        expect(cacheFile.existsSync(), isTrue);
        expect(cacheFile.readAsStringSync(), cache.toCanonicalJson());
        expect(File('${tempDir.path}/import-cache.json').existsSync(), isFalse);

        final loaded = await ImportCache.load(tempDir.path);
        expect(
          loaded.artifacts.map((a) => '${a.kind}/${a.id}').toList(),
          <String>['character/character', 'clip/walk'],
        );
        final walk = loaded.find(ImportArtifactKind.clip, 'walk')!;
        expect(walk.duration, 1.25);
        expect(walk.metadata, <String, Object?>{
          'source': <String, Object?>{'format': 'glb'},
          'tags': <String>['locomotion', 'base'],
        });
        expect(walk.key, cache.find(ImportArtifactKind.clip, 'walk')!.key);
        expect(loaded.ownedPaths, <String>{
          'character.glb',
          'clips/walk.motion',
        });
        expect(loaded.metadata, cache.metadata);
      },
    );

    test('corrupt or unsupported cache files load as empty', () async {
      final cacheFile = File(importCacheFilePath(tempDir.path));
      cacheFile.writeAsStringSync('{not json');
      expect((await ImportCache.load(tempDir.path)).artifacts, isEmpty);

      cacheFile.writeAsStringSync('{"schemaVersion":999,"artifacts":[]}');
      expect((await ImportCache.load(tempDir.path)).artifacts, isEmpty);

      // Old schema version 1 caches are ignored and rebuilt from scratch.
      cacheFile.writeAsStringSync(
        '{"schemaVersion":1,"artifacts":[{"kind":"clip","id":"x","key":"bad",'
        '"path":"clips/x.motion","contentHash":"${'a' * 64}",'
        '"byteLength":4,"dependencies":{"source":{},"referencedFiles":{},'
        '"rig":{},"converterVersions":{},"settings":{},"sidecars":{}}}]}',
      );
      expect((await ImportCache.load(tempDir.path)).artifacts, isEmpty);

      expect(
        await ImportCache.load(
          '${tempDir.path}/missing',
        ).then((c) => c.artifacts),
        isEmpty,
      );
    });

    test('lookup validates dependency material and on-disk content', () async {
      final bytes = utf8.encode('payload-v1');
      writeOutput('clips/walk.motion', bytes);
      final deps = ImportDependencyKey(
        source: <String, String>{'walk.glb': 'a' * 64},
        settings: <String, Object?>{'clipId': 'walk'},
      );
      final cache = ImportCache();
      cache.put(
        _artifact(
          kind: ImportArtifactKind.clip,
          id: 'walk',
          path: 'clips/walk.motion',
          bytes: bytes,
          dependencies: deps,
        ),
      );

      final hit = cache.lookup(
        outputDirectory: tempDir.path,
        kind: ImportArtifactKind.clip,
        id: 'walk',
        dependencies: deps,
      );
      expect(hit.status, ImportCacheLookupStatus.hit);
      expect(hit.isHit, isTrue);
      expect(hit.changedDependencies, isEmpty);

      final forced = cache.lookup(
        outputDirectory: tempDir.path,
        kind: ImportArtifactKind.clip,
        id: 'walk',
        dependencies: deps,
        force: true,
      );
      expect(forced.status, ImportCacheLookupStatus.forced);
      expect(forced.isHit, isFalse);

      final absent = cache.lookup(
        outputDirectory: tempDir.path,
        kind: ImportArtifactKind.clip,
        id: 'run',
        dependencies: deps,
      );
      expect(absent.status, ImportCacheLookupStatus.absent);

      final changed = cache.lookup(
        outputDirectory: tempDir.path,
        kind: ImportArtifactKind.clip,
        id: 'walk',
        dependencies: ImportDependencyKey(
          source: <String, String>{'walk.glb': 'b' * 64},
          settings: deps.settings,
        ),
      );
      expect(changed.status, ImportCacheLookupStatus.dependencyMismatch);
      expect(changed.changedDependencies, <String>['source']);

      writeOutput('clips/walk.motion', utf8.encode('payload-v2-longer'));
      expect(
        cache
            .lookup(
              outputDirectory: tempDir.path,
              kind: ImportArtifactKind.clip,
              id: 'walk',
              dependencies: deps,
            )
            .status,
        ImportCacheLookupStatus.fileCorrupt,
      );
      // Same length but different bytes must also be rejected by hash.
      writeOutput('clips/walk.motion', utf8.encode('payload-v2'));
      expect(
        cache
            .lookup(
              outputDirectory: tempDir.path,
              kind: ImportArtifactKind.clip,
              id: 'walk',
              dependencies: deps,
            )
            .status,
        ImportCacheLookupStatus.fileCorrupt,
      );
      File('${tempDir.path}/clips/walk.motion').deleteSync();
      expect(
        cache
            .lookup(
              outputDirectory: tempDir.path,
              kind: ImportArtifactKind.clip,
              id: 'walk',
              dependencies: deps,
            )
            .status,
        ImportCacheLookupStatus.fileMissing,
      );
    });

    test('invalidation is scoped to affected clips only', () async {
      final clipIds = <String>['idle', 'walk', 'run'];
      final payloads = <String, List<int>>{
        'idle': utf8.encode('idle-bytes'),
        'walk': utf8.encode('walk-bytes'),
        'run': utf8.encode('run-bytes'),
      };
      final cache = ImportCache();
      for (final id in clipIds) {
        writeOutput('clips/$id.motion', payloads[id]!);
        cache.put(
          _artifact(
            kind: ImportArtifactKind.clip,
            id: id,
            path: 'clips/$id.motion',
            bytes: payloads[id]!,
            dependencies: ImportDependencyKey(
              source: <String, String>{'$id.glb': 'a' * 64},
              referencedFiles: <String, String>{'$id.bin': 'b' * 64},
              rig: <String, Object?>{'skeleton': 'c' * 64, 'profile': 'mixamo'},
              converterVersions: <String, String>{'normalizer': '1'},
              settings: <String, Object?>{'clipId': id},
              sidecars: <String, String>{
                if (id == 'walk') 'walk.contacts.json': 'd' * 64,
              },
            ),
          ),
        );
      }

      // Changing one clip source misses only that clip.
      final oneClip = cache.lookup(
        outputDirectory: tempDir.path,
        kind: ImportArtifactKind.clip,
        id: 'walk',
        dependencies: ImportDependencyKey(
          source: <String, String>{'walk.glb': 'e' * 64},
          referencedFiles: <String, String>{'walk.bin': 'b' * 64},
          rig: <String, Object?>{'skeleton': 'c' * 64, 'profile': 'mixamo'},
          converterVersions: <String, String>{'normalizer': '1'},
          settings: <String, Object?>{'clipId': 'walk'},
          sidecars: <String, String>{'walk.contacts.json': 'd' * 64},
        ),
      );
      expect(oneClip.status, ImportCacheLookupStatus.dependencyMismatch);
      expect(oneClip.changedDependencies, <String>['source']);
      for (final id in <String>['idle', 'run']) {
        final stored = cache.find(ImportArtifactKind.clip, id)!;
        expect(
          cache
              .lookup(
                outputDirectory: tempDir.path,
                kind: ImportArtifactKind.clip,
                id: id,
                dependencies: stored.dependencies,
              )
              .status,
          ImportCacheLookupStatus.hit,
        );
      }

      // A rest-rig change invalidates every clip that depends on the rig.
      for (final id in clipIds) {
        final stored = cache.find(ImportArtifactKind.clip, id)!;
        final modified = ImportDependencyKey(
          source: stored.dependencies.source,
          referencedFiles: stored.dependencies.referencedFiles,
          rig: <String, Object?>{'skeleton': 'f' * 64, 'profile': 'mixamo'},
          converterVersions: stored.dependencies.converterVersions,
          settings: stored.dependencies.settings,
          sidecars: stored.dependencies.sidecars,
        );
        final lookup = cache.lookup(
          outputDirectory: tempDir.path,
          kind: ImportArtifactKind.clip,
          id: id,
          dependencies: modified,
        );
        expect(lookup.status, ImportCacheLookupStatus.dependencyMismatch);
        expect(lookup.changedDependencies, <String>['rig']);
      }

      // A converter version change invalidates every clip.
      for (final id in clipIds) {
        final stored = cache.find(ImportArtifactKind.clip, id)!;
        final lookup = cache.lookup(
          outputDirectory: tempDir.path,
          kind: ImportArtifactKind.clip,
          id: id,
          dependencies: ImportDependencyKey(
            source: stored.dependencies.source,
            referencedFiles: stored.dependencies.referencedFiles,
            rig: stored.dependencies.rig,
            converterVersions: <String, String>{'normalizer': '2'},
            settings: stored.dependencies.settings,
            sidecars: stored.dependencies.sidecars,
          ),
        );
        expect(lookup.status, ImportCacheLookupStatus.dependencyMismatch);
        expect(lookup.changedDependencies, <String>['converterVersions']);
      }

      // A sidecar edit misses only the clip carrying that sidecar.
      final storedWalk = cache.find(ImportArtifactKind.clip, 'walk')!;
      final walkSidecar = cache.lookup(
        outputDirectory: tempDir.path,
        kind: ImportArtifactKind.clip,
        id: 'walk',
        dependencies: ImportDependencyKey(
          source: storedWalk.dependencies.source,
          referencedFiles: storedWalk.dependencies.referencedFiles,
          rig: storedWalk.dependencies.rig,
          converterVersions: storedWalk.dependencies.converterVersions,
          settings: storedWalk.dependencies.settings,
          sidecars: <String, String>{'walk.contacts.json': '9' * 64},
        ),
      );
      expect(walkSidecar.status, ImportCacheLookupStatus.dependencyMismatch);
      expect(walkSidecar.changedDependencies, <String>['sidecars']);
      final storedIdle = cache.find(ImportArtifactKind.clip, 'idle')!;
      expect(
        cache
            .lookup(
              outputDirectory: tempDir.path,
              kind: ImportArtifactKind.clip,
              id: 'idle',
              dependencies: storedIdle.dependencies,
            )
            .status,
        ImportCacheLookupStatus.hit,
      );
    });
  });

  group('source content digests', () {
    SourceSkeleton skeleton({double hipsY = 1.0}) => SourceSkeleton(
      name: 'rig.glb',
      joints: <SourceJoint>[
        SourceJoint(
          id: 'node_0',
          name: 'Hips',
          path: 'Hips',
          restTranslation: <double>[0, hipsY, 0],
          restRotation: const <double>[0, 0, 0, 1],
          restScale: const <double>[1, 1, 1],
        ),
        const SourceJoint(
          id: 'node_1',
          name: 'Spine',
          path: 'Hips/Spine',
          parentId: 'node_0',
          restTranslation: <double>[0, 0.25, 0],
          restRotation: <double>[0, 0, 0, 1],
          restScale: <double>[1, 1, 1],
        ),
      ],
      skins: const <SourceSkin>[],
      metadata: const <String, Object?>{'sourceId': 'rig.glb'},
    );

    SourceTake take({
      required String id,
      double amplitude = 0.5,
      Map<String, Object?> metadata = const <String, Object?>{
        'animationIndex': 0,
      },
    }) => SourceTake(
      id: id,
      name: id,
      duration: 1.0,
      sourceFps: 30,
      frameCount: 31,
      tracks: <SourceTrack>[
        SourceTrack(
          jointId: 'node_1',
          channel: MotionChannel.rotation,
          interpolation: MotionInterpolation.linear,
          times: <double>[0.0, 1.0],
          values: <double>[0, amplitude, 0, 1, 0, amplitude, 0, 1],
        ),
      ],
      metadata: metadata,
    );

    test('per-take digest isolates takes and tracks shared skeleton', () {
      final rig = skeleton();
      final a = take(id: 'take_a');
      final b = take(id: 'take_b');
      final aDigest = importTakeContentSha256(
        a,
        referenceSkeleton: rig,
        format: 'glb',
      );
      final bDigest = importTakeContentSha256(
        b,
        referenceSkeleton: rig,
        format: 'glb',
      );
      expect(aDigest, hasLength(64));
      expect(aDigest, isNot(bDigest));

      // Changing one take's animation changes only that take's digest.
      final aChanged = take(id: 'take_a', amplitude: 0.75);
      expect(
        importTakeContentSha256(
          aChanged,
          referenceSkeleton: rig,
          format: 'glb',
        ),
        isNot(aDigest),
      );
      expect(
        importTakeContentSha256(b, referenceSkeleton: rig, format: 'glb'),
        bDigest,
      );

      // Shared reference skeleton changes invalidate every take digest.
      final shiftedRig = skeleton(hipsY: 1.125);
      expect(
        importTakeContentSha256(
          a,
          referenceSkeleton: shiftedRig,
          format: 'glb',
        ),
        isNot(aDigest),
      );
      expect(
        importTakeContentSha256(
          b,
          referenceSkeleton: shiftedRig,
          format: 'glb',
        ),
        isNot(bDigest),
      );

      // Volatile indices and absolute provenance paths do not affect digests.
      final sameWithVolatileMetadata = take(
        id: 'take_a',
        metadata: const <String, Object?>{
          'animationIndex': 7,
          'channelIndex': 3,
          'samplerIndex': 2,
          'sourcePath': '/tmp/elsewhere/rig.glb',
          'sourceMetadata': <String, Object?>{
            'sourcePath': '/tmp/elsewhere/rig.glb',
          },
        },
      );
      expect(
        importTakeContentSha256(
          sameWithVolatileMetadata,
          referenceSkeleton: rig,
          format: 'glb',
        ),
        aDigest,
      );
    });
  });
}
