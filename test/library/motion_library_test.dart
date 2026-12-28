import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_library.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'library_test_support.dart';

Matcher diagnostic(String code) => throwsA(
  isA<SceneLocomotionException>().having(
    (error) => error.diagnostics.first.code,
    'diagnostic code',
    code,
  ),
);

Future<void> flush() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

Future<String> openErrorCode(
  SkeletonDefinition skeleton,
  Map<String, Uint8List> files, {
  String manifestPath = 'motions/manifest.json',
  MotionLibraryOptions options = const MotionLibraryOptions(),
}) async {
  final source = ControlledByteSource(files);
  try {
    final library = await MotionLibrary.open(
      skeleton: skeleton,
      source: source,
      manifestPath: manifestPath,
      options: options,
    );
    library.dispose();
    fail('Expected MotionLibrary.open to fail');
  } on SceneLocomotionException catch (error) {
    return error.diagnostics.first.code;
  }
}

SkeletonDefinition otherSkeleton() {
  return SkeletonDefinition.build(
    joints: const <SkeletonJointInput>[
      SkeletonJointInput(
        id: 'root',
        name: 'root',
        path: 'root',
        restTranslation: <double>[0, 0.25, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
    ],
  );
}

void main() {
  group('catalog and lookup', () {
    test(
      'open reads only the manifest and resolves ids, tags and aliases without decoding',
      () async {
        final fixture = LibraryFixture.standard();
        final source = ControlledByteSource(fixture.files);
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
        );

        expect(source.calls, <String>[fixture.manifestPath]);
        expect(library.stats.reads, 0);
        expect(library.stats.residentClipCount, 0);
        expect(library.clipIds, <String>['Idle', 'Walk', 'Run', 'Jump']);
        expect(library.aliases, <String>[
          'idle_loop',
          'walk_cycle',
          'run_cycle',
          'jump_once',
        ]);
        expect(library.tags, <String>['idle', 'base', 'locomotion', 'action']);

        expect(library.contains('Walk'), isTrue);
        expect(library.contains('walk_cycle'), isTrue);
        expect(library.contains('missing'), isFalse);
        expect(library.resolveId('Walk'), 'Walk');
        expect(library.resolveId('walk_cycle'), 'Walk');
        expect(library.resolveId('missing'), isNull);
        expect(library.idsWithTag('locomotion'), <String>['Walk', 'Run']);
        expect(library.idsWithTag('base'), <String>['Idle', 'Walk', 'Run']);
        expect(library.idsWithTag('missing'), isEmpty);
        expect(library.aliasesOf('walk_cycle'), <String>['walk_cycle']);
        expect(library.tagsOf('walk_cycle'), <String>['locomotion', 'base']);

        final entry = library.entryFor('walk_cycle');
        expect(entry, isNotNull);
        expect(entry!.id, 'Walk');
        expect(entry.path, 'clips/Walk.mcl');
        expect(entry.byteLength, fixture.bytesFor('Walk').length);
        expect(entry.duration, 1);
        expect(library.entryFor('missing'), isNull);

        expect(source.calls, <String>[fixture.manifestPath]);
        expect(library.stats.reads, 0);
        expect(library.stats.residentClipCount, 0);

        final lease = await library.acquire('walk_cycle');
        expect(lease.id, 'Walk');
        expect(lease.clip.id, 'Walk');
        expect(source.calls, <String>[
          fixture.manifestPath,
          fixture.assetPathFor('Walk'),
        ]);
        expect(library.stats.reads, 1);
        lease.release();
        library.dispose();
      },
    );

    test(
      'collision checks reject conflicting ids, aliases, tags and metadata',
      () async {
        final rig = buildLibrarySkeleton();
        final data = scriptedClip(rig, 'Walk');
        final duplicateIdFiles = rawManifestFiles(
          'motions/manifest.json',
          rig,
          <Map<String, Object?>>[rawClipEntry(data), rawClipEntry(data)],
        );
        expect(
          await openErrorCode(rig, duplicateIdFiles),
          'motion.duplicate_clip_id',
        );

        final aliasIdFixture = LibraryFixture.build(
          metadataById: const <String, Map<String, Object?>>{
            'Idle': <String, Object?>{
              'aliases': <String>['Walk'],
            },
          },
        );
        expect(
          await openErrorCode(aliasIdFixture.skeleton, aliasIdFixture.files),
          'alias_collision',
        );

        final duplicateAliasFixture = LibraryFixture.build(
          metadataById: const <String, Map<String, Object?>>{
            'Idle': <String, Object?>{
              'aliases': <String>['go'],
            },
            'Walk': <String, Object?>{
              'aliases': <String>['go'],
            },
          },
        );
        expect(
          await openErrorCode(
            duplicateAliasFixture.skeleton,
            duplicateAliasFixture.files,
          ),
          'duplicate_alias',
        );

        final repeatedAliasFixture = LibraryFixture.build(
          metadataById: const <String, Map<String, Object?>>{
            'Idle': <String, Object?>{
              'aliases': <String>['go', 'go'],
            },
          },
        );
        expect(
          await openErrorCode(
            repeatedAliasFixture.skeleton,
            repeatedAliasFixture.files,
          ),
          'duplicate_alias',
        );

        final tagIdFixture = LibraryFixture.build(
          metadataById: const <String, Map<String, Object?>>{
            'Idle': <String, Object?>{
              'tags': <String>['Walk'],
            },
          },
        );
        expect(
          await openErrorCode(tagIdFixture.skeleton, tagIdFixture.files),
          'tag_collision',
        );

        final tagAliasFixture = LibraryFixture.build(
          metadataById: const <String, Map<String, Object?>>{
            'Walk': <String, Object?>{
              'aliases': <String>['loop'],
            },
            'Idle': <String, Object?>{
              'tags': <String>['loop'],
            },
          },
        );
        expect(
          await openErrorCode(tagAliasFixture.skeleton, tagAliasFixture.files),
          'tag_collision',
        );

        final repeatedTagFixture = LibraryFixture.build(
          metadataById: const <String, Map<String, Object?>>{
            'Idle': <String, Object?>{
              'tags': <String>['base', 'base'],
            },
          },
        );
        expect(
          await openErrorCode(
            repeatedTagFixture.skeleton,
            repeatedTagFixture.files,
          ),
          'duplicate_tag',
        );

        final malformedFixture = LibraryFixture.build(
          metadataById: const <String, Map<String, Object?>>{
            'Idle': <String, Object?>{'tags': 'base'},
          },
        );
        expect(
          await openErrorCode(
            malformedFixture.skeleton,
            malformedFixture.files,
          ),
          'invalid_metadata',
        );
      },
    );

    test(
      'open validates options, paths, encoding and skeleton fingerprint',
      () async {
        final fixture = LibraryFixture.standard();

        expect(
          await openErrorCode(
            fixture.skeleton,
            fixture.files,
            options: const MotionLibraryOptions(maxResidentBytes: 0),
          ),
          'invalid_options',
        );
        expect(
          await openErrorCode(
            fixture.skeleton,
            fixture.files,
            options: const MotionLibraryOptions(decoderScratchBytesPerClip: -1),
          ),
          'invalid_options',
        );
        expect(
          await openErrorCode(
            fixture.skeleton,
            fixture.files,
            options: const MotionLibraryOptions(readRetries: -1),
          ),
          'invalid_options',
        );
        expect(
          await openErrorCode(
            fixture.skeleton,
            fixture.files,
            manifestPath: '',
          ),
          'invalid_manifest_path',
        );
        expect(
          await openErrorCode(fixture.skeleton, <String, Uint8List>{}),
          'manifest_read_failed',
        );
        expect(
          await openErrorCode(fixture.skeleton, <String, Uint8List>{
            fixture.manifestPath: Uint8List.fromList(<int>[0xff, 0xfe, 0xfd]),
          }),
          'manifest_invalid_utf8',
        );
        expect(
          await openErrorCode(otherSkeleton(), fixture.files),
          'skeleton_mismatch',
        );

        final source = ControlledByteSource(fixture.files);
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
        );
        expect(library.clipIds.length, 4);
        library.dispose();
      },
    );
  });

  group('manifest binding and publication', () {
    test(
      'cancel and dispose drop decoded clips awaiting the next tick',
      () async {
        final fixture = LibraryFixture.standard();
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: ControlledByteSource(fixture.files),
          manifestPath: fixture.manifestPath,
          options: const MotionLibraryOptions(deferPublication: true),
        );
        final cancel = MotionLoadCancellation();
        final cancelled = expectLater(
          library.acquire('Walk', cancel: cancel),
          diagnostic('cancelled'),
        );
        final disposed = expectLater(
          library.acquire('Run'),
          diagnostic('disposed'),
        );
        await flush();
        expect(library.stats.pendingRequestCount, 2);
        cancel.cancel();
        await cancelled;
        expect(library.stats.pendingRequestCount, 1);
        library.dispose();
        await disposed;
        library.publishPending();
        expect(library.stats.inFlightBytes, 0);
        expect(library.stats.residentClipCount, 0);
      },
    );

    test('failed admission preserves unpinned residents', () async {
      const large = 'A_clip_with_a_deliberately_long_name';
      final fixture = LibraryFixture.build(ids: ['A', large]);
      final bytes = fixture.bytesFor('A').length;
      expect(fixture.bytesFor(large).length, greaterThan(bytes));
      final library = await MotionLibrary.open(
        skeleton: fixture.skeleton,
        source: ControlledByteSource(fixture.files),
        manifestPath: fixture.manifestPath,
        options: MotionLibraryOptions(maxResidentBytes: bytes),
      );
      addTearDown(library.dispose);
      (await library.acquire('A')).release();
      await expectLater(library.acquire(large), diagnostic('pressure'));
      expect(library.stats.evictions, 0);
      (await library.acquire('A')).release();
      expect(library.stats.cacheHits, 1);
    });

    test(
      'a valid same-rig clip at the wrong path cannot poison the cache',
      () async {
        final fixture = LibraryFixture.standard();
        final source = ControlledByteSource(fixture.files);
        final path = fixture.assetPathFor('Walk');
        source.setBytes(path, fixture.bytesFor('Idle'));
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
        );
        addTearDown(library.dispose);
        await expectLater(
          library.acquire('walk_cycle'),
          diagnostic('motion.manifest_mismatch'),
        );
        expect(library.stats.residentClipCount, 0);
        expect(library.stats.inFlightBytes, 0);
        source.setBytes(path, fixture.bytesFor('Walk'));
        final lease = await library.acquire('Walk');
        expect(lease.clip.id, 'Walk');
        lease.release();
      },
    );

    for (final field in ['id', 'byteLength', 'contentId', 'duration']) {
      test(
        'valid payload with stale manifest $field fails before publication',
        () async {
          final fixture = LibraryFixture.build(ids: ['Walk']);
          final manifest =
              jsonDecode(utf8.decode(fixture.manifestBytes)) as Map;
          final row = (manifest['clips'] as List).single as Map;
          row[field] = switch (field) {
            'id' => 'Stale',
            'contentId' => 'stale',
            'byteLength' => (row[field] as int) + 1,
            _ => (row[field] as num) + 1,
          };
          final files = fixture.files;
          files[fixture.manifestPath] = Uint8List.fromList(
            utf8.encode(jsonEncode(manifest)),
          );
          final library = await MotionLibrary.open(
            skeleton: fixture.skeleton,
            source: ControlledByteSource(files),
            manifestPath: fixture.manifestPath,
          );
          addTearDown(library.dispose);
          await expectLater(
            library.acquire(row['id'] as String),
            diagnostic('motion.manifest_mismatch'),
          );
          expect(library.stats.residentBytes, 0);
        },
      );
    }

    test(
      'tick publishes coalesced leases and discards invalidated ready data',
      () async {
        final fixture = LibraryFixture.standard();
        final source = ControlledByteSource(fixture.files);
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
          options: const MotionLibraryOptions(deferPublication: true),
        );
        addTearDown(library.dispose);
        final first = library.acquire('Walk');
        await flush();
        final second = library.acquire('walk_cycle');
        expect(library.stats.residentClipCount, 0);
        expect(library.stats.inFlightBytes, greaterThan(0));
        expect(library.stats.pendingRequestCount, 2);
        library.publishPending();
        final a = await first;
        final b = await second;
        expect(identical(a.clip, b.clip), isTrue);
        expect(
          () => a.clip.tracks.single.values[0] = 9,
          throwsUnsupportedError,
        );
        expect(() => a.clip.tracks.single.times[0] = 1, throwsUnsupportedError);
        expect(() => a.clip.metadata.clear(), throwsUnsupportedError);
        final tags = library.entryFor('Walk')!.metadata['tags'] as List;
        expect(() => tags.clear(), throwsUnsupportedError);
        expect(b.clip.tracks.single.values.first, 0);
        expect(source.callsFor(fixture.assetPathFor('Walk')), 1);
        expect(library.stats.inFlightBytes, 0);
        final stale = expectLater(
          library.acquire('Run'),
          diagnostic('stale_generation'),
        );
        await flush();
        expect(library.stats.residentClipCount, 1);
        library.reset();
        library.publishPending();
        await stale;
        expect(library.stats.residentClipCount, 0);
        expect(library.stats.inFlightBytes, 0);
        a.release();
        b.release();
      },
    );
  });

  group('coalescing, leases and accounting', () {
    test(
      'ten simultaneous requests coalesce into one read with independent leases',
      () async {
        final fixture = LibraryFixture.standard();
        final source = ControlledByteSource(fixture.files);
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
        );
        source.hold = true;
        var completed = 0;
        final futures = <Future<MotionClipLease>>[
          for (var i = 0; i < 10; i++)
            library.acquire('Walk').then((lease) {
              completed++;
              return lease;
            }),
        ];
        final pending = source.takePending(fixture.assetPathFor('Walk'));
        final declared = fixture.bytesFor('Walk').length;

        expect(completed, 0);
        expect(source.callsFor(fixture.assetPathFor('Walk')), 1);
        expect(library.stats.reads, 1);
        expect(library.stats.coalescedRequests, 9);
        expect(library.stats.pendingRequestCount, 10);
        expect(library.stats.activeLoadCount, 1);
        expect(library.stats.inFlightBytes, declared);
        expect(library.stats.peakInFlightBytes, declared);
        expect(library.stats.decoderScratchBytes, 0);
        expect(library.stats.residentBytes, 0);
        expect(library.stats.residentClipCount, 0);

        source.completePending(pending);
        final leases = await Future.wait(futures);
        expect(completed, 10);
        expect(leases.every((lease) => lease.id == 'Walk'), isTrue);
        expect(leases.every((lease) => !lease.isReleased), isTrue);
        expect(
          leases.every((lease) => identical(lease.clip, leases.first.clip)),
          isTrue,
        );
        expect(library.stats.reads, 1);
        expect(library.stats.coalescedRequests, 9);
        expect(library.stats.pendingRequestCount, 0);
        expect(library.stats.activeLoadCount, 0);
        expect(library.stats.inFlightBytes, 0);
        expect(library.stats.decoderScratchBytes, 0);
        expect(
          library.stats.peakDecoderScratchBytes,
          const MotionLibraryOptions().decoderScratchBytesPerClip,
        );
        expect(library.stats.residentBytes, declared);
        expect(library.stats.pinnedBytes, declared);
        expect(library.stats.residentClipCount, 1);
        expect(library.stats.pinnedClipCount, 1);
        expect(library.stats.peakResidentBytes, declared);

        leases.first.release();
        leases.first.release();
        expect(leases.first.isReleased, isTrue);
        expect(library.stats.pinnedBytes, declared);
        expect(library.stats.pinnedClipCount, 1);
        for (final lease in leases.skip(1)) {
          lease.release();
        }
        expect(library.stats.pinnedBytes, 0);
        expect(library.stats.pinnedClipCount, 0);
        expect(library.stats.residentBytes, declared);
        expect(library.stats.residentClipCount, 1);

        final again = await library.acquire('Walk');
        expect(library.stats.reads, 1);
        expect(library.stats.cacheHits, 1);
        expect(identical(again.clip, leases.first.clip), isTrue);
        again.release();
        expect(source.callsFor(fixture.assetPathFor('Walk')), 1);
        library.dispose();
      },
    );

    test(
      'in-flight, decoder scratch and resident bytes are accounted separately',
      () async {
        final fixture = LibraryFixture.standard();
        final source = ControlledByteSource(fixture.files);
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
          options: const MotionLibraryOptions(decoderScratchBytesPerClip: 1024),
        );
        source.hold = true;
        final walkFuture = library.acquire('Walk');
        final runFuture = library.acquire('Run');
        final walkSize = fixture.bytesFor('Walk').length;
        final runSize = fixture.bytesFor('Run').length;

        expect(library.stats.reads, 2);
        expect(library.stats.activeLoadCount, 2);
        expect(library.stats.pendingRequestCount, 2);
        expect(library.stats.inFlightBytes, walkSize + runSize);
        expect(library.stats.peakInFlightBytes, walkSize + runSize);
        expect(library.stats.decoderScratchBytes, 0);
        expect(library.stats.residentBytes, 0);
        expect(library.stats.residentClipCount, 0);

        final pendingWalk = source.takePending(fixture.assetPathFor('Walk'));
        final pendingRun = source.takePending(fixture.assetPathFor('Run'));
        source.completePending(pendingWalk);
        final walkLease = await walkFuture;
        expect(library.stats.inFlightBytes, runSize);
        expect(library.stats.residentBytes, walkSize);
        expect(library.stats.pinnedBytes, walkSize);
        expect(library.stats.decoderScratchBytes, 0);
        expect(library.stats.peakDecoderScratchBytes, 1024);
        expect(library.stats.residentClipCount, 1);
        expect(library.stats.activeLoadCount, 1);

        source.completePending(pendingRun);
        final runLease = await runFuture;
        expect(library.stats.inFlightBytes, 0);
        expect(library.stats.residentBytes, walkSize + runSize);
        expect(library.stats.pinnedBytes, walkSize + runSize);
        expect(library.stats.residentClipCount, 2);
        expect(library.stats.pendingRequestCount, 0);

        walkLease.release();
        runLease.release();
        library.dispose();
      },
    );

    test(
      'two players share one decoded clip while keeping independent state',
      () async {
        final fixture = LibraryFixture.standard();
        final source = ControlledByteSource(fixture.files);
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
        );
        final leaseA = await library.acquire('Walk');
        final leaseB = await library.acquire('Walk');
        expect(identical(leaseA.clip, leaseB.clip), isTrue);
        expect(library.stats.reads, 1);
        expect(library.stats.cacheHits, 1);

        final samplerA = ClipSampler(leaseA.clip, skeleton: fixture.skeleton);
        final samplerB = ClipSampler(leaseB.clip, skeleton: fixture.skeleton);
        samplerA.seek(0.25);
        samplerB.seek(0.75);
        final outA = PoseBuffer(fixture.skeleton);
        final outB = PoseBuffer(fixture.skeleton);
        samplerA.sampleAt(outA, samplerA.localTime);
        samplerB.sampleAt(outB, samplerB.localTime);
        final tA = <double>[0, 0, 0];
        final tB = <double>[0, 0, 0];
        outA.getTranslation(0, tA);
        outB.getTranslation(0, tB);
        expect(tA[1], closeTo(0.25, 1e-9));
        expect(tB[1], closeTo(0.75, 1e-9));
        expect(samplerA.localTime, 0.25);
        expect(samplerB.localTime, 0.75);

        final source2 = ControlledByteSource(fixture.files);
        final library2 = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source2,
          manifestPath: fixture.manifestPath,
        );
        final lease2 = await library2.acquire('Walk');
        expect(library2.stats.reads, 1);
        expect(library.stats.reads, 1);
        expect(identical(leaseA.clip, lease2.clip), isFalse);
        expect(lease2.clip.id, 'Walk');

        leaseA.release();
        expect(library.stats.pinnedClipCount, 1);
        expect(library2.stats.pinnedClipCount, 1);
        leaseB.release();
        expect(library.stats.pinnedClipCount, 0);
        expect(library2.stats.pinnedClipCount, 1);
        lease2.release();
        expect(library2.stats.pinnedClipCount, 0);
        library.dispose();
        library2.dispose();
      },
    );
  });

  group('cancellation, retry and lifecycle', () {
    test('cancelling one waiter does not cancel other leases', () async {
      final fixture = LibraryFixture.standard();
      final source = ControlledByteSource(fixture.files);
      final library = await MotionLibrary.open(
        skeleton: fixture.skeleton,
        source: source,
        manifestPath: fixture.manifestPath,
      );
      source.hold = true;
      final cancelA = MotionLoadCancellation();
      final cancelB = MotionLoadCancellation();
      final cancelC = MotionLoadCancellation();
      final futureA = library.acquire('Walk', cancel: cancelA);
      final futureB = library.acquire('Walk', cancel: cancelB);
      final futureC = library.acquire('Walk', cancel: cancelC);
      final pending = source.takePending(fixture.assetPathFor('Walk'));
      final expectationB = expectLater(futureB, diagnostic('cancelled'));
      cancelB.cancel();
      await expectationB;
      expect(library.stats.cancelledRequests, 1);
      expect(library.stats.inFlightBytes, fixture.bytesFor('Walk').length);
      expect(library.stats.pendingRequestCount, 2);

      source.completePending(pending);
      final leases = await Future.wait(<Future<MotionClipLease>>[
        futureA,
        futureC,
      ]);
      expect(leases[0].id, 'Walk');
      expect(leases[1].id, 'Walk');
      expect(identical(leases[0].clip, leases[1].clip), isTrue);
      expect(library.stats.reads, 1);
      expect(library.stats.residentClipCount, 1);
      expect(library.stats.pinnedBytes, fixture.bytesFor('Walk').length);
      expect(library.stats.pinnedClipCount, 1);

      leases[0].release();
      leases[1].release();
      expect(library.stats.pinnedBytes, 0);
      library.dispose();
    });

    test(
      'cancelling all waiters discards the late completion and allows retry',
      () async {
        final fixture = LibraryFixture.standard();
        final source = ControlledByteSource(fixture.files);
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
        );
        source.hold = true;
        final cancel1 = MotionLoadCancellation();
        final cancel2 = MotionLoadCancellation();
        final future1 = library.acquire('Walk', cancel: cancel1);
        final future2 = library.acquire('Walk', cancel: cancel2);
        final pending = source.takePending(fixture.assetPathFor('Walk'));
        final expect1 = expectLater(future1, diagnostic('cancelled'));
        final expect2 = expectLater(future2, diagnostic('cancelled'));
        cancel1.cancel();
        cancel2.cancel();
        await Future.wait(<Future<void>>[expect1, expect2]);
        expect(library.stats.cancelledRequests, 2);
        expect(library.stats.inFlightBytes, 0);
        expect(library.stats.activeLoadCount, 0);
        expect(library.stats.pendingRequestCount, 0);
        expect(library.stats.reads, 1);

        source.completePending(pending);
        await flush();
        expect(library.stats.staleCompletions, 1);
        expect(library.stats.residentClipCount, 0);
        expect(library.stats.residentBytes, 0);
        expect(library.stats.peakDecoderScratchBytes, 0);

        source.hold = false;
        final lease = await library.acquire('Walk');
        expect(lease.clip.id, 'Walk');
        expect(library.stats.reads, 2);
        expect(library.stats.residentClipCount, 1);
        lease.release();
        library.dispose();
      },
    );

    test(
      'failed read is recoverable and readRetries retries automatically',
      () async {
        final fixture = LibraryFixture.standard();
        final source = ControlledByteSource(fixture.files);
        source.failAttempts[fixture.assetPathFor('Walk')] = 1;
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
        );
        await expectLater(library.acquire('Walk'), diagnostic('read_failed'));
        expect(library.stats.reads, 1);
        expect(library.stats.failedReads, 1);
        expect(library.stats.inFlightBytes, 0);
        expect(library.stats.residentClipCount, 0);

        final lease = await library.acquire('Walk');
        expect(lease.clip.id, 'Walk');
        expect(library.stats.reads, 2);
        expect(library.stats.failedReads, 1);
        expect(library.stats.residentClipCount, 1);
        lease.release();
        library.dispose();

        final retryFixture = LibraryFixture.standard();
        final retrySource = ControlledByteSource(retryFixture.files);
        retrySource.failAttempts[retryFixture.assetPathFor('Walk')] = 1;
        final retryLibrary = await MotionLibrary.open(
          skeleton: retryFixture.skeleton,
          source: retrySource,
          manifestPath: retryFixture.manifestPath,
          options: const MotionLibraryOptions(readRetries: 1),
        );
        final retriedLease = await retryLibrary.acquire('Walk');
        expect(retriedLease.clip.id, 'Walk');
        expect(retryLibrary.stats.reads, 2);
        expect(retryLibrary.stats.failedReads, 1);
        expect(retryLibrary.stats.residentClipCount, 1);
        retriedLease.release();
        retryLibrary.dispose();
      },
    );

    test(
      'failed decode is recoverable after source bytes are repaired',
      () async {
        final fixture = LibraryFixture.standard();
        final source = ControlledByteSource(fixture.files);
        final path = fixture.assetPathFor('Walk');
        source.setBytes(path, Uint8List.fromList(<int>[1, 2, 3, 4]));
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
        );
        await expectLater(
          library.acquire('Walk'),
          throwsA(isA<SceneLocomotionException>()),
        );
        expect(library.stats.failedDecodes, 1);
        expect(library.stats.decoderScratchBytes, 0);
        expect(library.stats.inFlightBytes, 0);
        expect(library.stats.residentClipCount, 0);

        source.setBytes(path, fixture.bytesFor('Walk'));
        final lease = await library.acquire('Walk');
        expect(lease.clip.id, 'Walk');
        expect(library.stats.reads, 2);
        expect(library.stats.failedDecodes, 1);
        expect(library.stats.residentClipCount, 1);
        lease.release();
        library.dispose();
      },
    );

    test(
      'dispose during a read fails pending waiters and ignores late completion',
      () async {
        final fixture = LibraryFixture.standard();
        final source = ControlledByteSource(fixture.files);
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
        );
        source.hold = true;
        final future = library.acquire('Walk');
        final pending = source.takePending(fixture.assetPathFor('Walk'));
        expect(library.stats.inFlightBytes, fixture.bytesFor('Walk').length);
        final expectation = expectLater(future, diagnostic('disposed'));
        library.dispose();
        await expectation;
        library.dispose();
        expect(library.stats.inFlightBytes, 0);
        expect(library.stats.residentClipCount, 0);
        expect(library.stats.pendingRequestCount, 0);
        await expectLater(library.acquire('Walk'), diagnostic('disposed'));

        source.completePending(pending);
        await flush();
        expect(library.stats.residentClipCount, 0);
        expect(library.stats.residentBytes, 0);
        expect(library.stats.decoderScratchBytes, 0);
        expect(library.stats.peakDecoderScratchBytes, 0);
        expect(library.stats.staleCompletions, 1);
        expect(source.callsFor(fixture.assetPathFor('Walk')), 1);

        final source2 = ControlledByteSource(fixture.files);
        final library2 = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source2,
          manifestPath: fixture.manifestPath,
        );
        source2.hold = true;
        final future2 = library2.acquire('Walk');
        final pending2 = source2.takePending(fixture.assetPathFor('Walk'));
        final expectation2 = expectLater(future2, diagnostic('disposed'));
        library2.dispose();
        await expectation2;
        source2.completePending(
          pending2,
          error: StateError('late read failure after dispose'),
        );
        await flush();
        expect(library2.stats.staleCompletions, 1);
        expect(library2.stats.failedReads, 0);
        expect(library2.stats.residentClipCount, 0);
      },
    );

    test(
      'reset invalidates pending loads and isolates old leases from reloads',
      () async {
        final fixture = LibraryFixture.standard();
        final source = ControlledByteSource(fixture.files);
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
        );
        final oldLease = await library.acquire('Walk');
        expect(library.stats.pinnedBytes, fixture.bytesFor('Walk').length);

        source.hold = true;
        final pendingFuture = library.acquire('Run');
        final pendingRun = source.takePending(fixture.assetPathFor('Run'));
        final pendingExpectation = expectLater(
          pendingFuture,
          diagnostic('stale_generation'),
        );
        library.reset();
        await pendingExpectation;
        expect(library.stats.residentClipCount, 0);
        expect(library.stats.residentBytes, 0);
        expect(library.stats.pinnedBytes, 0);
        expect(library.stats.inFlightBytes, 0);
        expect(library.stats.pendingRequestCount, 0);
        expect(oldLease.clip.id, 'Walk');

        source.completePending(pendingRun);
        await flush();
        expect(library.stats.staleCompletions, 1);
        expect(library.stats.residentClipCount, 0);

        source.hold = false;
        final newLease = await library.acquire('Walk');
        expect(library.stats.residentClipCount, 1);
        expect(library.stats.pinnedBytes, fixture.bytesFor('Walk').length);
        oldLease.release();
        expect(library.stats.pinnedClipCount, 1);
        expect(library.stats.pinnedBytes, fixture.bytesFor('Walk').length);
        newLease.release();
        expect(library.stats.pinnedBytes, 0);

        final runLease = await library.acquire('Run');
        expect(runLease.clip.id, 'Run');
        expect(source.callsFor(fixture.assetPathFor('Run')), 2);
        runLease.release();
        library.dispose();
      },
    );
  });

  group('budget, eviction and preload', () {
    test(
      'pinned clips survive eviction; pressure is explicit and recovers after release',
      () async {
        final fixture = LibraryFixture.standard();
        final sizes = <String, int>{
          for (final id in fixture.clipIds) id: fixture.bytesFor(id).length,
        };
        final sorted = sizes.values.toList()..sort((a, b) => b.compareTo(a));
        final budget = sorted[0] + sorted[1] + sorted[2];
        final source = ControlledByteSource(fixture.files);
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
          options: MotionLibraryOptions(
            maxResidentBytes: budget,
            decoderScratchBytesPerClip: 2048,
          ),
        );

        await library.preload(<String>['Idle']);
        expect(library.stats.residentClipCount, 1);
        expect(library.stats.pinnedClipCount, 0);

        final walkLease = await library.acquire('Walk');
        final runLease = await library.acquire('Run');
        final jumpLease = await library.acquire('Jump');
        expect(library.stats.residentClipCount, 3);
        expect(library.stats.pinnedClipCount, 3);
        expect(library.stats.residentBytes, lessThanOrEqualTo(budget));
        expect(library.stats.pinnedBytes, lessThanOrEqualTo(budget));
        expect(library.stats.evictions, 1);
        expect(library.entryFor('Idle'), isNotNull);
        final idlePath = fixture.assetPathFor('Idle');

        final readsBeforePressure = library.stats.reads;
        await expectLater(library.acquire('Idle'), diagnostic('pressure'));
        expect(library.stats.pressureEvents, 1);
        expect(library.stats.reads, readsBeforePressure + 1);
        expect(library.stats.inFlightBytes, 0);
        expect(library.stats.residentClipCount, 3);
        expect(library.stats.pinnedClipCount, 3);
        expect(library.stats.evictions, 1);
        expect(library.stats.peakResidentBytes, lessThanOrEqualTo(budget));
        expect(source.callsFor(idlePath), 2);

        final runClip = runLease.clip;
        final jumpClip = jumpLease.clip;
        walkLease.release();
        expect(library.stats.pinnedClipCount, 2);
        expect(library.stats.pinnedBytes, sizes['Run']! + sizes['Jump']!);

        final idleLease = await library.acquire('Idle');
        expect(idleLease.clip.id, 'Idle');
        expect(library.stats.evictions, 2);
        expect(library.stats.residentClipCount, 3);
        expect(library.stats.pinnedClipCount, 3);
        expect(library.stats.residentBytes, lessThanOrEqualTo(budget));
        expect(identical(runLease.clip, runClip), isTrue);
        expect(identical(jumpLease.clip, jumpClip), isTrue);

        runLease.release();
        jumpLease.release();
        idleLease.release();
        expect(library.stats.pinnedClipCount, 0);
        expect(library.stats.residentClipCount, 3);

        final walkAgain = await library.acquire('Walk');
        expect(walkAgain.clip.id, 'Walk');
        expect(library.stats.evictions, 3);
        expect(library.stats.residentClipCount, 3);
        expect(library.stats.residentBytes, lessThanOrEqualTo(budget));
        expect(library.stats.pinnedClipCount, 1);
        expect(library.stats.peakResidentBytes, lessThanOrEqualTo(budget));
        walkAgain.release();
        library.dispose();
      },
    );

    test(
      'preload groups by tag and resolves manifest-relative paths through aliases',
      () async {
        final fixture = LibraryFixture.standard();
        final source = ControlledByteSource(fixture.files);
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
        );

        await library.preloadTag('locomotion');
        expect(source.callsFor(fixture.assetPathFor('Walk')), 1);
        expect(source.callsFor(fixture.assetPathFor('Run')), 1);
        expect(source.callsFor(fixture.assetPathFor('Idle')), 0);
        expect(library.stats.reads, 2);
        expect(library.stats.residentClipCount, 2);
        expect(library.stats.pinnedClipCount, 0);

        final lease = await library.acquire('walk_cycle');
        expect(lease.clip.id, 'Walk');
        expect(library.stats.reads, 2);
        expect(library.stats.cacheHits, 1);
        lease.release();

        await expectLater(
          library.preloadTag('unknown'),
          diagnostic('unknown_tag'),
        );
        await expectLater(
          library.preload(<String>['Walk', 'Missing']),
          diagnostic('unknown_clip'),
        );
        expect(library.stats.pinnedClipCount, 0);

        final cancelledBeforeStart = MotionLoadCancellation()..cancel();
        final callsBefore = source.calls.length;
        await expectLater(
          library.preload(<String>['Idle'], cancel: cancelledBeforeStart),
          diagnostic('cancelled'),
        );
        expect(source.calls.length, callsBefore);

        source.hold = true;
        final cancelMidLoad = MotionLoadCancellation();
        final preloadFuture = library.preload(<String>[
          'Jump',
        ], cancel: cancelMidLoad);
        final pendingJump = source.takePending(fixture.assetPathFor('Jump'));
        final preloadExpectation = expectLater(
          preloadFuture,
          diagnostic('cancelled'),
        );
        cancelMidLoad.cancel();
        await preloadExpectation;
        expect(library.stats.pinnedClipCount, 0);
        expect(library.stats.inFlightBytes, 0);
        source.completePending(pendingJump);
        await flush();
        expect(library.stats.residentClipCount, 2);
        library.dispose();
      },
    );

    test(
      'a pending acquire keeps the last valid lease usable and publishes only on completion',
      () async {
        final fixture = LibraryFixture.standard();
        final source = ControlledByteSource(fixture.files);
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
        );
        final lastValid = await library.acquire('Walk');
        expect(lastValid.clip.id, 'Walk');

        source.hold = true;
        var published = false;
        final pendingRun = library.acquire('Run').then((lease) {
          published = true;
          return lease;
        });
        final pendingSource = source.takePending(fixture.assetPathFor('Run'));
        await flush();
        expect(published, isFalse);
        expect(library.stats.residentClipCount, 1);
        expect(library.stats.pinnedClipCount, 1);
        expect(lastValid.isReleased, isFalse);
        expect(lastValid.clip.id, 'Walk');
        expect(
          library.stats.maxResidentBytes,
          library.options.maxResidentBytes,
        );

        final sampler = ClipSampler(lastValid.clip, skeleton: fixture.skeleton);
        sampler.seek(0.5);
        final buffer = PoseBuffer(fixture.skeleton);
        sampler.sampleAt(buffer, 0.5);
        final translation = <double>[0, 0, 0];
        buffer.getTranslation(0, translation);
        expect(translation[1], closeTo(0.5, 1e-9));

        source.completePending(pendingSource);
        final runLease = await pendingRun;
        expect(published, isTrue);
        expect(runLease.clip.id, 'Run');
        expect(library.stats.residentClipCount, 2);
        expect(library.stats.pinnedClipCount, 2);
        source.hold = false;
        runLease.release();
        lastValid.release();
        library.dispose();
      },
    );

    test(
      'unknown clips need an explicit substitute; pending never resolves as a placeholder',
      () async {
        final fixture = LibraryFixture.standard();
        final source = ControlledByteSource(fixture.files);
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
          options: const MotionLibraryOptions(substituteClipId: 'Idle'),
        );
        final substituteLease = await library.acquire('Missing');
        expect(substituteLease.id, 'Idle');
        expect(substituteLease.clip.id, 'Idle');
        expect(library.stats.substitutions, 1);
        substituteLease.release();

        source.failAttempts[fixture.assetPathFor('Walk')] = 1;
        await expectLater(library.acquire('Walk'), diagnostic('read_failed'));
        expect(library.stats.substitutions, 1);

        final missingSubstituteLibrary = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: ControlledByteSource(fixture.files),
          manifestPath: fixture.manifestPath,
          options: const MotionLibraryOptions(substituteClipId: 'NoSuch'),
        );
        await expectLater(
          missingSubstituteLibrary.acquire('Missing'),
          diagnostic('substitute_missing'),
        );
        missingSubstituteLibrary.dispose();

        final plainLibrary = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: ControlledByteSource(fixture.files),
          manifestPath: fixture.manifestPath,
        );
        await expectLater(
          plainLibrary.acquire('Missing'),
          diagnostic('unknown_clip'),
        );
        plainLibrary.dispose();

        source.hold = true;
        var completed = false;
        final pendingFuture = library.acquire('Run').then((lease) {
          completed = true;
          return lease;
        });
        final pendingRun = source.takePending(fixture.assetPathFor('Run'));
        await flush();
        expect(completed, isFalse);
        expect(library.stats.pendingRequestCount, 1);
        expect(library.stats.residentClipCount, 1);
        expect(library.stats.reads, 3);
        source.completePending(pendingRun);
        final runLease = await pendingFuture;
        expect(completed, isTrue);
        expect(runLease.clip.id, 'Run');
        for (final id in fixture.clipIds) {
          library.contains(id);
          library.entryFor(id);
        }
        expect(library.stats.reads, 3);
        runLease.release();
        library.dispose();
      },
    );
  });
}
