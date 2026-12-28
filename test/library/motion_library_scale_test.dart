import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_library.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';

import 'library_test_support.dart';

Matcher diagnostic(String code) => throwsA(
  isA<SceneLocomotionException>().having(
    (error) => error.diagnostics.first.code,
    'diagnostic code',
    code,
  ),
);

void main() {
  test(
    '500 entries with three active players and a tiny budget keeps inactive tracks untouched and recovers after release',
    () async {
      final ids = <String>[
        for (var i = 0; i < 500; i++) 'clip_${i.toString().padLeft(3, '0')}',
      ];
      final fixture = LibraryFixture.build(ids: ids);
      expect(fixture.clipIds.length, 500);
      final sizes = <int>{for (final clip in fixture.clips) clip.bytes.length};
      expect(sizes.length, 1);
      final payloadSize = sizes.single;
      final budget = payloadSize * 3;
      final activeIds = <String>[ids[0], ids[250], ids[499]];
      final preloadIds = <String>[ids[100], ids[101], ids[102]];
      final source = ControlledByteSource(fixture.files);
      final library = await MotionLibrary.open(
        skeleton: fixture.skeleton,
        source: source,
        manifestPath: fixture.manifestPath,
        options: MotionLibraryOptions(
          maxResidentBytes: budget,
          decoderScratchBytesPerClip: payloadSize,
        ),
      );

      expect(library.clipIds.length, 500);
      expect(source.calls, <String>[fixture.manifestPath]);
      for (final id in ids) {
        expect(library.contains(id), isTrue);
        expect(library.entryFor(id)!.byteLength, payloadSize);
      }
      expect(source.calls, <String>[fixture.manifestPath]);
      expect(library.stats.reads, 0);
      expect(library.stats.residentClipCount, 0);

      await library.preload(preloadIds);
      expect(library.stats.reads, 3);
      expect(library.stats.residentClipCount, 3);
      expect(library.stats.residentBytes, budget);
      expect(library.stats.pinnedClipCount, 0);

      final leases = <MotionClipLease>[];
      for (final id in activeIds) {
        leases.add(await library.acquire(id));
      }
      expect(library.stats.reads, 6);
      expect(library.stats.evictions, 3);
      expect(library.stats.residentClipCount, 3);
      expect(library.stats.pinnedClipCount, 3);
      expect(library.stats.residentBytes, budget);
      expect(library.stats.pinnedBytes, budget);
      expect(library.stats.decoderScratchBytes, 0);
      expect(library.stats.peakDecoderScratchBytes, payloadSize);

      final samplers = <ClipSampler>[
        for (final lease in leases)
          ClipSampler(lease.clip, skeleton: fixture.skeleton),
      ];
      final times = <double>[0.2, 0.5, 0.8];
      for (var i = 0; i < samplers.length; i++) {
        samplers[i].seek(times[i]);
      }
      final sampledY = <double>[];
      for (var i = 0; i < samplers.length; i++) {
        final buffer = PoseBuffer(fixture.skeleton);
        samplers[i].sampleAt(buffer, samplers[i].localTime);
        final translation = <double>[0, 0, 0];
        buffer.getTranslation(0, translation);
        sampledY.add(translation[1]);
        expect(samplers[i].localTime, times[i]);
      }
      for (var i = 0; i < sampledY.length; i++) {
        expect(sampledY[i], closeTo(times[i], 1e-9));
      }

      final allowed = <String>{
        fixture.manifestPath,
        for (final id in preloadIds) fixture.assetPathFor(id),
        for (final id in activeIds) fixture.assetPathFor(id),
      };
      expect(source.calls.toSet().difference(allowed), isEmpty);
      expect(source.calls.length, 7);
      expect(library.stats.reads, 6);

      final extraId = ids[1];
      await expectLater(library.acquire(extraId), diagnostic('pressure'));
      expect(library.stats.pressureEvents, 1);
      expect(library.stats.reads, 7);
      expect(library.stats.inFlightBytes, 0);
      expect(library.stats.residentClipCount, 3);
      expect(library.stats.pinnedClipCount, 3);
      expect(library.stats.residentBytes, budget);
      expect(library.stats.evictions, 3);
      expect(source.callsFor(fixture.assetPathFor(extraId)), 1);

      final active0Clip = leases[0].clip;
      leases[0].release();
      expect(library.stats.pinnedClipCount, 2);
      expect(library.stats.pinnedBytes, payloadSize * 2);

      final fourthLease = await library.acquire(extraId);
      expect(fourthLease.clip.id, extraId);
      expect(identical(fourthLease.clip, active0Clip), isFalse);
      expect(library.stats.evictions, 4);
      expect(library.stats.residentClipCount, 3);
      expect(library.stats.pinnedClipCount, 3);
      expect(library.stats.residentBytes, budget);
      expect(library.stats.pinnedBytes, budget);
      expect(leases[1].clip.id, activeIds[1]);
      expect(leases[2].clip.id, activeIds[2]);
      expect(identical(leases[1].clip, leases[2].clip), isFalse);

      leases[1].release();
      leases[2].release();
      fourthLease.release();
      expect(library.stats.pinnedBytes, 0);
      expect(library.stats.pinnedClipCount, 0);
      expect(library.stats.residentBytes, budget);

      final nextId = ids[2];
      final nextLease = await library.acquire(nextId);
      expect(nextLease.clip.id, nextId);
      expect(library.stats.evictions, 5);
      expect(library.stats.residentClipCount, 3);
      expect(library.stats.residentBytes, budget);
      expect(library.stats.pinnedClipCount, 1);
      expect(library.stats.peakResidentBytes, lessThanOrEqualTo(budget));
      expect(
        library.stats.residentBytes,
        lessThanOrEqualTo(library.stats.maxResidentBytes),
      );

      final allowedAfter = <String>{
        ...allowed,
        fixture.assetPathFor(extraId),
        fixture.assetPathFor(nextId),
      };
      expect(source.calls.toSet().difference(allowedAfter), isEmpty);
      expect(library.stats.reads, 9);
      expect(source.calls.length, 10);
      final clipReadCalls = source.calls
          .where((path) => path != fixture.manifestPath)
          .toList();
      expect(clipReadCalls, hasLength(9));
      expect(clipReadCalls.toSet(), hasLength(8));
      final readPaths = clipReadCalls.toSet();
      final neverReadIds = fixture.clipIds
          .where((id) => !readPaths.contains(fixture.assetPathFor(id)))
          .toList();
      expect(neverReadIds, hasLength(492));
      nextLease.release();
      library.dispose();
    },
  );
}
