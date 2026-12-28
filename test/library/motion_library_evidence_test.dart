import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_library.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_hash.dart';

import 'library_test_support.dart';

/// Expected SHA-256 values independently checked with `shasum -a 256` over
/// bytes emitted from the deterministic fixture builders in
/// `library_test_support.dart`.
const String expectedSkeletonFingerprint = 'skel-v1-5353e3d06db7d714';
const String expectedStandardManifestSha =
    '3673019cb051f8295f47a2ee03fc1aca5dc4eca86a8d38fdb92e64e9e329b95d';
const Map<String, String> expectedStandardClipSha = <String, String>{
  'Idle': '3f8089ccf5ff423a7ae52881e6a3af473080a7cbc3b25dcebfb08557be248756',
  'Walk': 'e3964afbd2d3725883e70aebe0097da1b7f0919947ec92fbb7d849669babf0d3',
  'Run': '94a2d2dd660851a1011580e92ac7ca2d0a668bd4be4193292d5e376a4194b4f6',
  'Jump': '87dcea3d56ae74ec3c1dad8b28c4f0abb47a419c4f58b6e6001d1ccb1a4c1023',
};
const Map<String, String> expectedStandardContentIds = <String, String>{
  'Idle': 'f72ea1ff903277fa2cf404b4654a8a6096c477244f2ceff4ae0ea6dda7084da2',
  'Walk': '8af4a23db3fd35b1e2bf366bba7be7b2de8a3c01e570ee9c85c1657f30f868fa',
  'Run': '153abe7dfa32e68aa10298b0f4d1e897a6c843ce2db04d2479018b3e8a8f74cb',
  'Jump': 'ed90de23b5a2cb22ea976a11cc46400ef582df19e62cd29cf3d0249f33635133',
};
const String expectedScaleManifestSha =
    'd45bcf9468b25b5ea492d4eddd26e18d482bb32950a98476df6facfb22097d1f';
const String expectedScaleFirstContentId =
    'f90a437a7b413871d2f30f7403a08ebe88dccba0b390181bcc4f273d92781fbb';
const String expectedTraceSha =
    '2bacb32ee5172449c47f2077eee5097bc2711dc49a6824d7725dc0bd82873b3e';

Map<String, Object?> snapshot(MotionLibrary library) {
  final stats = library.stats;
  return <String, Object?>{
    'reads': stats.reads,
    'evictions': stats.evictions,
    'pressure': stats.pressureEvents,
    'failedReads': stats.failedReads,
    'cancelled': stats.cancelledRequests,
    'stale': stats.staleCompletions,
    'coalesced': stats.coalescedRequests,
    'cacheHits': stats.cacheHits,
    'pending': stats.pendingRequestCount,
    'activeLoads': stats.activeLoadCount,
    'inFlight': stats.inFlightBytes,
    'scratch': stats.decoderScratchBytes,
    'peakScratch': stats.peakDecoderScratchBytes,
    'resident': stats.residentBytes,
    'pinned': stats.pinnedBytes,
    'residentCount': stats.residentClipCount,
    'pinnedCount': stats.pinnedClipCount,
    'peakResident': stats.peakResidentBytes,
    'peakInFlight': stats.peakInFlightBytes,
  };
}

Future<void> flush() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

Map<String, Object?> fixtureHashes() {
  final standard = LibraryFixture.standard();
  final scaleIds = <String>[
    for (var i = 0; i < 500; i++) 'clip_${i.toString().padLeft(3, '0')}',
  ];
  final scale = LibraryFixture.build(ids: scaleIds);
  return <String, Object?>{
    'standard': <String, Object?>{
      'skeletonFingerprint': standard.skeleton.fingerprint,
      'manifestSha': motionSha256Hex(standard.manifestBytes),
      'clipSha': <String, String>{
        for (final clip in standard.clips) clip.id: motionSha256Hex(clip.bytes),
      },
      'contentIds': <String, String>{
        for (final clip in standard.clips) clip.id: clip.contentId,
      },
    },
    'scale': <String, Object?>{
      'entries': scale.clips.length,
      'payloadBytes': scale.clips.first.bytes.length,
      'manifestBytes': scale.manifestBytes.length,
      'manifestSha': motionSha256Hex(scale.manifestBytes),
      'firstContentId': scale.clips.first.contentId,
    },
  };
}

Future<Map<String, Object?>> buildTrace() async {
  final trace = <String, Object?>{};
  final fixture = LibraryFixture.standard();

  // Coalesce + release.
  {
    final source = ControlledByteSource(fixture.files);
    final library = await MotionLibrary.open(
      skeleton: fixture.skeleton,
      source: source,
      manifestPath: fixture.manifestPath,
    );
    source.hold = true;
    final futures = <Future<MotionClipLease>>[
      for (var i = 0; i < 10; i++) library.acquire('Walk'),
    ];
    final pending = source.takePending(fixture.assetPathFor('Walk'));
    final steps = <Map<String, Object?>>[
      <String, Object?>{'step': '10_acquire_pending', ...snapshot(library)},
    ];
    source.completePending(pending);
    final leases = await Future.wait(futures);
    steps.add(<String, Object?>{
      'step': 'source_completed',
      ...snapshot(library),
    });
    for (final lease in leases) {
      lease.release();
    }
    steps.add(<String, Object?>{'step': 'all_released', ...snapshot(library)});
    trace['coalesce'] = steps;
    trace['coalesce_source_calls'] = source.calls;
    library.dispose();
  }

  // Cancel one of three waiters.
  {
    final source = ControlledByteSource(fixture.files);
    final library = await MotionLibrary.open(
      skeleton: fixture.skeleton,
      source: source,
      manifestPath: fixture.manifestPath,
    );
    source.hold = true;
    final cancel1 = MotionLoadCancellation();
    final cancel2 = MotionLoadCancellation();
    final cancel3 = MotionLoadCancellation();
    final future1 = library.acquire('Walk', cancel: cancel1);
    final future2 = library.acquire('Walk', cancel: cancel2);
    final future3 = library.acquire('Walk', cancel: cancel3);
    final pending = source.takePending(fixture.assetPathFor('Walk'));
    final steps = <Map<String, Object?>>[
      <String, Object?>{'step': '3_acquire_pending', ...snapshot(library)},
    ];
    final cancelled = expectLater(future2, throwsA(anything));
    cancel2.cancel();
    await cancelled;
    steps.add(<String, Object?>{'step': 'cancel_middle', ...snapshot(library)});
    source.completePending(pending);
    final leases = await Future.wait(<Future<MotionClipLease>>[
      future1,
      future3,
    ]);
    steps.add(<String, Object?>{
      'step': 'others_published',
      ...snapshot(library),
    });
    leases[0].release();
    steps.add(<String, Object?>{
      'step': 'release_one_of_two',
      ...snapshot(library),
    });
    leases[1].release();
    steps.add(<String, Object?>{'step': 'release_last', ...snapshot(library)});
    trace['cancel_one'] = steps;
    library.dispose();
  }

  // Cancel all waiters, discard late completion and retry.
  {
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
    final expect1 = expectLater(future1, throwsA(anything));
    final expect2 = expectLater(future2, throwsA(anything));
    cancel1.cancel();
    cancel2.cancel();
    await Future.wait(<Future<void>>[expect1, expect2]);
    final steps = <Map<String, Object?>>[
      <String, Object?>{'step': 'cancel_all', ...snapshot(library)},
    ];
    source.completePending(pending);
    await flush();
    steps.add(<String, Object?>{
      'step': 'late_completion_discarded',
      ...snapshot(library),
    });
    source.hold = false;
    final lease = await library.acquire('Walk');
    steps.add(<String, Object?>{
      'step': 'retry_published',
      ...snapshot(library),
    });
    lease.release();
    trace['cancel_all_retry'] = steps;
    library.dispose();
  }

  // Failed read then retry.
  {
    final source = ControlledByteSource(fixture.files);
    source.failAttempts[fixture.assetPathFor('Walk')] = 1;
    final library = await MotionLibrary.open(
      skeleton: fixture.skeleton,
      source: source,
      manifestPath: fixture.manifestPath,
    );
    final steps = <Map<String, Object?>>[];
    try {
      await library.acquire('Walk');
    } on Object {
      steps.add(<String, Object?>{'step': 'read_failed', ...snapshot(library)});
    }
    final lease = await library.acquire('Walk');
    steps.add(<String, Object?>{
      'step': 'retry_succeeded',
      ...snapshot(library),
    });
    lease.release();
    trace['read_retry'] = steps;
    trace['read_retry_source_calls'] = source.calls;
    library.dispose();
  }

  // Disposal during read.
  {
    final source = ControlledByteSource(fixture.files);
    final library = await MotionLibrary.open(
      skeleton: fixture.skeleton,
      source: source,
      manifestPath: fixture.manifestPath,
    );
    source.hold = true;
    final future = library.acquire('Walk');
    final pending = source.takePending(fixture.assetPathFor('Walk'));
    final expectation = expectLater(future, throwsA(anything));
    library.dispose();
    await expectation;
    final steps = <Map<String, Object?>>[
      <String, Object?>{'step': 'disposed_pending', ...snapshot(library)},
    ];
    source.completePending(pending);
    await flush();
    steps.add(<String, Object?>{
      'step': 'late_source_completion',
      ...snapshot(library),
    });
    trace['dispose_during_read'] = steps;
    trace['dispose_source_calls'] = source.calls;
  }

  // Explicit pressure and recovery with the standard 4 clips.
  {
    final sizes = <int>[for (final clip in fixture.clips) clip.bytes.length]
      ..sort((a, b) => b.compareTo(a));
    final budget = sizes[0] + sizes[1] + sizes[2];
    final source = ControlledByteSource(fixture.files);
    final library = await MotionLibrary.open(
      skeleton: fixture.skeleton,
      source: source,
      manifestPath: fixture.manifestPath,
      options: MotionLibraryOptions(maxResidentBytes: budget),
    );
    final steps = <Map<String, Object?>>[];
    await library.preload(<String>['Idle']);
    steps.add(<String, Object?>{'step': 'preload_idle', ...snapshot(library)});
    final walk = await library.acquire('Walk');
    final run = await library.acquire('Run');
    final jump = await library.acquire('Jump');
    steps.add(<String, Object?>{'step': '3_active', ...snapshot(library)});
    try {
      await library.acquire('Idle');
    } on Object {
      steps.add(<String, Object?>{'step': 'pressure', ...snapshot(library)});
    }
    walk.release();
    steps.add(<String, Object?>{'step': 'release_walk', ...snapshot(library)});
    final idle = await library.acquire('Idle');
    steps.add(<String, Object?>{
      'step': 'idle_after_release',
      ...snapshot(library),
    });
    run.release();
    jump.release();
    idle.release();
    trace['budget'] = <String, Object?>{'budget': budget, 'steps': steps};
    trace['budget_source_calls'] = source.calls;
    library.dispose();
  }

  // 500 entries, tiny budget, three active players.
  {
    final ids = <String>[
      for (var i = 0; i < 500; i++) 'clip_${i.toString().padLeft(3, '0')}',
    ];
    final scale = LibraryFixture.build(ids: ids);
    final payload = scale.clips.first.bytes.length;
    final budget = payload * 3;
    final source = ControlledByteSource(scale.files);
    final library = await MotionLibrary.open(
      skeleton: scale.skeleton,
      source: source,
      manifestPath: scale.manifestPath,
      options: MotionLibraryOptions(
        maxResidentBytes: budget,
        decoderScratchBytesPerClip: payload,
      ),
    );
    final steps = <Map<String, Object?>>[
      <String, Object?>{'step': 'open', ...snapshot(library)},
    ];
    await library.preload(<String>[ids[100], ids[101], ids[102]]);
    steps.add(<String, Object?>{'step': 'preload_3', ...snapshot(library)});
    final leases = <MotionClipLease>[];
    for (final id in <String>[ids[0], ids[250], ids[499]]) {
      leases.add(await library.acquire(id));
    }
    steps.add(<String, Object?>{'step': '3_active', ...snapshot(library)});
    try {
      await library.acquire(ids[1]);
    } on Object {
      steps.add(<String, Object?>{
        'step': 'pressure_fourth',
        ...snapshot(library),
      });
    }
    leases[0].release();
    final fourth = await library.acquire(ids[1]);
    steps.add(<String, Object?>{
      'step': 'fourth_after_release',
      ...snapshot(library),
    });
    leases[1].release();
    leases[2].release();
    fourth.release();
    final next = await library.acquire(ids[2]);
    steps.add(<String, Object?>{
      'step': 'next_after_release_all',
      ...snapshot(library),
    });
    next.release();
    final clipCalls = source.calls
        .where((path) => path != scale.manifestPath)
        .toList();
    final uniqueClipPaths = clipCalls.toSet();
    trace['scale500'] = <String, Object?>{
      'entries': scale.clips.length,
      'payloadBytes': payload,
      'budget': budget,
      'steps': steps,
      'sourceCallCount': source.calls.length,
      'clipReadCallCount': clipCalls.length,
      'reads': library.stats.reads,
      'uniqueClipPathCount': uniqueClipPaths.length,
      'neverReadEntryCount': scale.clips.length - uniqueClipPaths.length,
      'sourceCalls': source.calls,
    };
    library.dispose();
  }

  return trace;
}

void main() {
  test('SL-007 deterministic fixture hashes and accounting trace', () async {
    final hashes = fixtureHashes();
    final trace = await buildTrace();

    final standard = hashes['standard']! as Map<String, Object?>;
    expect(standard['skeletonFingerprint'], expectedSkeletonFingerprint);
    expect(standard['manifestSha'], expectedStandardManifestSha);
    expect(standard['clipSha'], expectedStandardClipSha);
    expect(standard['contentIds'], expectedStandardContentIds);

    final scale = hashes['scale']! as Map<String, Object?>;
    expect(scale['entries'], 500);
    expect(scale['payloadBytes'], 712);
    expect(scale['manifestBytes'], 85592);
    expect(scale['manifestSha'], expectedScaleManifestSha);
    expect(scale['firstContentId'], expectedScaleFirstContentId);

    final scaleTrace = trace['scale500']! as Map<String, Object?>;
    expect(scaleTrace['sourceCallCount'], 10);
    expect(scaleTrace['clipReadCallCount'], 9);
    expect(scaleTrace['uniqueClipPathCount'], 8);
    expect(scaleTrace['neverReadEntryCount'], 492);
    expect(scaleTrace['reads'], 9);

    final traceJson = jsonEncode(trace);
    final traceSha = motionSha256Hex(utf8.encode(traceJson));
    if (expectedTraceSha.isNotEmpty) {
      expect(traceSha, expectedTraceSha);
    }

    // ignore: avoid_print
    print(
      'SL007_EVIDENCE=${jsonEncode(<String, Object?>{'hashes': hashes, 'traceSha': traceSha, 'trace': trace})}',
    );
  });
}
