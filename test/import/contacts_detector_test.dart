import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/markers.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/import/contact_detector.dart';
import 'package:flutter_scene_locomotion/src/import/root_motion.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_clip_codec.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'contacts_fixtures.dart';

List<MotionMarker> _eventMarkers(ContactDetectionReport report, String event) {
  return report.markers
      .where((marker) => marker.metadata[markerEventKey] == event)
      .toList();
}

List<ContactWindow> _loadedWindowsFor(
  ContactDetectionReport report,
  String side,
) {
  return report.contactWindows
      .where((window) => window.loaded && window.side == side)
      .toList()
    ..sort(compareContactWindows);
}

void _checkEdges(GaitFixture fixture, ContactDetectionReport report) {
  final tolerance = 2 / fixture.fps + 1e-6;
  for (final entry in <String, List<GroundTruthContact>>{
    'left': fixture.leftContacts,
    'right': fixture.rightContacts,
  }.entries) {
    final detected = _loadedWindowsFor(report, entry.key);
    final truth = entry.value;
    expect(
      detected.length,
      truth.length,
      reason: '${fixture.id} ${entry.key} contact count',
    );
    for (var i = 0; i < truth.length; i++) {
      expect(
        detected[i].startTime,
        closeTo(truth[i].clippedStart, tolerance),
        reason: '${fixture.id} ${entry.key} contact $i start',
      );
      expect(
        detected[i].endTime,
        closeTo(truth[i].clippedEnd, tolerance),
        reason: '${fixture.id} ${entry.key} contact $i end',
      );
      expect(detected[i].loaded, isTrue);
    }
  }
}

void _checkTouchdownMarkers(
  GaitFixture fixture,
  ContactDetectionReport report,
) {
  final tolerance = 2 / fixture.fps + 1e-6;
  final touchdowns = _eventMarkers(report, 'touchdown');
  final sides = touchdowns.map((marker) => marker.side).toList();
  expect(sides, fixture.expectedSideOrder, reason: '${fixture.id} side order');
  for (final entry in <String, List<double>>{
    'left': fixture.leftTouchdowns,
    'right': fixture.rightTouchdowns,
  }.entries) {
    final detectedTimes = <double>[
      for (final marker in touchdowns)
        if (marker.side == entry.key) marker.time,
    ];
    expect(
      detectedTimes.length,
      entry.value.length,
      reason: '${fixture.id} ${entry.key} touchdown count',
    );
    for (var i = 0; i < entry.value.length; i++) {
      expect(
        detectedTimes[i],
        closeTo(entry.value[i], tolerance),
        reason: '${fixture.id} ${entry.key} touchdown $i',
      );
    }
  }
  for (final entry in <String, List<double>>{
    'left': fixture.leftToeOffs,
    'right': fixture.rightToeOffs,
  }.entries) {
    final detected = _eventMarkers(
      report,
      'toe_off',
    ).where((marker) => marker.side == entry.key).toList();
    expect(
      detected.length,
      entry.value.length,
      reason: '${fixture.id} ${entry.key} toe_off count',
    );
    for (var i = 0; i < entry.value.length; i++) {
      expect(
        detected[i].time,
        closeTo(entry.value[i], tolerance),
        reason: '${fixture.id} ${entry.key} toe_off $i',
      );
    }
  }
}

void _checkMarkerMetadata(GaitFixture fixture, ContactDetectionReport report) {
  final ids = <String>{};
  for (final marker in report.markers) {
    expect(marker.id, isNotEmpty);
    expect(ids.add(marker.id), isTrue, reason: 'duplicate ${marker.id}');
    expect(marker.time.isFinite, isTrue);
    expect(marker.time, inInclusiveRange(0, fixture.duration));
    expect(marker.confidence.isFinite, isTrue);
    expect(marker.confidence, inInclusiveRange(0, 1));
    final normalized = marker.metadata[markerNormalizedTimeKey];
    expect(normalized, isA<num>());
    expect(
      (normalized! as num).toDouble(),
      closeTo(marker.time / fixture.duration, 1e-6),
    );
    expect(marker.metadata[markerProvenanceKey], markerProvenanceDetected);
    expect(marker.metadata['locomotion'], isTrue);
    final event = marker.metadata[markerEventKey];
    expect(event, isA<String>());
    if (event == 'touchdown' || event == 'toe_off' || event == 'flat_support') {
      expect(marker.side, anyOf('left', 'right'));
      expect(marker.bone, marker.side == 'left' ? 'leftFoot' : 'rightFoot');
    } else if (event == 'double_support' || event == 'flight') {
      expect(marker.side, 'both');
    }
  }
}

void _checkStrideAndCycles(GaitFixture fixture, ContactDetectionReport report) {
  final expectedStride = fixture.expectedStrideMetres;
  if (expectedStride != null) {
    expect(report.strideMetres, isNotNull);
    expect(report.strideMetres!.isFinite, isTrue);
    expect(
      report.strideMetres!,
      closeTo(expectedStride, expectedStride * 0.02 + 1e-9),
      reason: '${fixture.id} stride',
    );
  }
  final cycles = report.metadata['cycles'] as Map<String, Object?>;
  final left = (cycles['left'] as List).cast<double>();
  final right = (cycles['right'] as List).cast<double>();
  expect(left.length, fixture.expectedCycleLengthsLeft.length);
  expect(right.length, fixture.expectedCycleLengthsRight.length);
  final tolerance = 2 / fixture.fps + 1e-6;
  for (var i = 0; i < left.length; i++) {
    expect(left[i], closeTo(fixture.expectedCycleLengthsLeft[i], tolerance));
  }
  for (var i = 0; i < right.length; i++) {
    expect(right[i], closeTo(fixture.expectedCycleLengthsRight[i], tolerance));
  }
  final expectedAll = <double>[
    ...fixture.expectedCycleLengthsLeft,
    ...fixture.expectedCycleLengthsRight,
  ];
  final expectedMean = expectedAll.isEmpty
      ? null
      : expectedAll.reduce((a, b) => a + b) / expectedAll.length;
  if (expectedMean == null) {
    expect(cycles['equivalentFootCycleLengthSeconds'], isNull);
  } else {
    expect(
      (cycles['equivalentFootCycleLengthSeconds']! as num).toDouble(),
      closeTo(expectedMean, tolerance),
    );
  }
}

void _checkDoubleSupport(GaitFixture fixture, ContactDetectionReport report) {
  for (final center in fixture.doubleSupportCenters) {
    final loaded = contactWindowsAt(
      report.contactWindows,
      center,
      loaded: true,
    );
    expect(loaded.length, 2, reason: '${fixture.id} double support at $center');
    expect(loaded.map((w) => w.side).toSet(), <String>{'left', 'right'});
  }
  if (fixture.expectedSideOrder.isNotEmpty &&
      fixture.doubleSupportCenters.isNotEmpty) {
    final entries = report.metadata['doubleSupportWindows'] as List;
    expect(entries, isNotEmpty);
    final markers = _eventMarkers(report, 'double_support');
    expect(markers, isNotEmpty);
    for (final marker in markers) {
      expect(marker.metadata['loadedFeet'], 2);
    }
  }
}

void main() {
  const settings = ContactDetectionSettings();

  test('extracted walks keep their world contacts, cadence and stride', () {
    for (final fixture in [buildWalkFixture(), buildRotatedWalkFixture()]) {
      for (final policy in RootMotionPolicy.values) {
        final motion = RootMotionExtractor.extract(
          clip: fixture.clip,
          skeleton: fixture.skeleton,
          options: RootExtractionOptions(
            policy: policy,
            rootJointId: 'root',
            keepLateralWeightShift: false,
            extractYaw: true,
            extractVertical: true,
          ),
        );
        final report = ContactDetector.detect(
          clip: motion.clip,
          skeleton: fixture.skeleton,
          settings: settings,
        ).report;
        _checkEdges(fixture, report);
        _checkTouchdownMarkers(fixture, report);
        _checkStrideAndCycles(fixture, report);
        expect(report.metadata['locomotion'], isTrue);
      }
    }
  });

  group('gait fixtures vs independent ground truth', () {
    test('walking: edges, side order, stride, cycles, double support', () {
      final fixture = buildWalkFixture();
      final result = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
      );
      final report = result.report;
      expect(report.clipId, fixture.id);
      expect(report.metadata['locomotion'], isTrue);
      expect(report.flags, isNot(contains('missing_markers')));
      _checkEdges(fixture, report);
      _checkTouchdownMarkers(fixture, report);
      _checkMarkerMetadata(fixture, report);
      _checkStrideAndCycles(fixture, report);
      _checkDoubleSupport(fixture, report);
      expect(report.confidence, closeTo(1.0, 0.15));
      expect(_eventMarkers(report, 'flat_support'), isNotEmpty);
      expect(_eventMarkers(report, 'flight'), isEmpty);
      expect(report.metadata['flightWindows'], isEmpty);
      final strideMetadata = report.metadata['stride'] as Map<String, Object?>;
      expect(strideMetadata['source'], 'measured');
      expect(strideMetadata['inPlace'], isFalse);
      expect(
        (strideMetadata['measuredMetres']! as num).toDouble(),
        closeTo(fixture.expectedStrideMetres!, 0.05),
      );
      expect(result.clip.markers, report.markers);
      expect(result.clip.contactWindows, report.contactWindows);
      expect(
        (result.clip.metadata['contacts'] as Map)['strideMetres'],
        report.strideMetres,
      );
    });

    test('running: flight has zero loaded feet and stride is measured', () {
      final fixture = buildRunFixture();
      final result = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
      );
      final report = result.report;
      expect(report.metadata['locomotion'], isTrue);
      _checkEdges(fixture, report);
      _checkTouchdownMarkers(fixture, report);
      _checkMarkerMetadata(fixture, report);
      _checkStrideAndCycles(fixture, report);
      expect(fixture.flightCenters, isNotEmpty);
      for (final center in fixture.flightCenters) {
        expect(
          contactWindowsAt(report.contactWindows, center, loaded: true),
          isEmpty,
          reason: 'flight at $center must have zero loaded feet',
        );
      }
      final flightWindows = report.metadata['flightWindows'] as List;
      expect(flightWindows, isNotEmpty);
      for (final entry in flightWindows) {
        final map = entry as Map;
        final center =
            ((map['startTime']! as num) + (map['endTime']! as num)) / 2;
        expect(
          contactWindowsAt(
            report.contactWindows,
            center.toDouble(),
            loaded: true,
          ),
          isEmpty,
        );
      }
      final flightMarkers = _eventMarkers(report, 'flight');
      expect(flightMarkers, isNotEmpty);
      for (final marker in flightMarkers) {
        expect(marker.metadata['loadedFeet'], 0);
        expect(marker.side, 'both');
      }
      expect(report.metadata['doubleSupportWindows'], isEmpty);
      expect(_eventMarkers(report, 'double_support'), isEmpty);
    });

    test('backward walking: direction-independent contacts and stride', () {
      final fixture = buildBackwardFixture();
      final report = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
      ).report;
      expect(report.metadata['locomotion'], isTrue);
      _checkEdges(fixture, report);
      _checkTouchdownMarkers(fixture, report);
      _checkStrideAndCycles(fixture, report);
      expect(report.strideMetres, greaterThan(0));
      expect(fixture.expectedSideOrder, <String>[
        'right',
        'left',
        'right',
        'left',
        'right',
        'left',
      ]);
    });

    test('shuffle: short low cycles within edge and stride budgets', () {
      final fixture = buildShuffleFixture();
      final report = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
      ).report;
      expect(report.metadata['locomotion'], isTrue);
      _checkEdges(fixture, report);
      _checkTouchdownMarkers(fixture, report);
      _checkStrideAndCycles(fixture, report);
      expect(report.strideMetres, closeTo(0.3, 0.006));
    });

    test('irregular asymmetric timing: multiple cycles and side order', () {
      final fixture = buildIrregularAsymmetricFixture();
      final report = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
      ).report;
      expect(report.metadata['locomotion'], isTrue);
      _checkEdges(fixture, report);
      _checkTouchdownMarkers(fixture, report);
      _checkStrideAndCycles(fixture, report);
      _checkDoubleSupport(fixture, report);
      expect(fixture.expectedSideOrder, <String>[
        'left',
        'right',
        'left',
        'right',
        'left',
        'right',
        'left',
        'right',
      ]);
      final cyclesLeft = (report.metadata['cycles'] as Map)['left'] as List;
      final cyclesRight = (report.metadata['cycles'] as Map)['right'] as List;
      expect(cyclesLeft, hasLength(3));
      expect(cyclesRight, hasLength(3));
    });

    test('rotated cycle start: cross-zero interval keeps stance foot side', () {
      final fixture = buildRotatedWalkFixture();
      final report = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
      ).report;
      expect(report.metadata['locomotion'], isTrue);
      _checkEdges(fixture, report);
      _checkTouchdownMarkers(fixture, report);
      _checkStrideAndCycles(fixture, report);

      // Left stance straddles time zero and must not be swapped to right.
      final atZero = contactWindowsAt(report.contactWindows, 0.0, loaded: true);
      expect(atZero.map((w) => w.side).toSet(), <String>{'left'});
      final atHalf = contactWindowsAt(report.contactWindows, 0.5, loaded: true);
      expect(atHalf.map((w) => w.side).toSet(), <String>{'right'});
      expect(report.flags, contains('cross_zero'));
      final crossZero = report.metadata['crossZeroContacts'] as List;
      expect(crossZero, isNotEmpty);
      final leftCross = crossZero.cast<Map>().singleWhere(
        (entry) => entry['side'] == 'left',
      );
      expect((leftCross['startTime']! as num).toDouble(), closeTo(2.6, 0.02));
      expect((leftCross['endTime']! as num).toDouble(), closeTo(0.2, 0.02));
      expect(
        (leftCross['wrappedEndTime']! as num).toDouble(),
        closeTo(fixture.duration + 0.2, 0.02),
      );
      final wrappedTouchdowns = _eventMarkers(
        report,
        'touchdown',
      ).where((marker) => marker.metadata['crossZero'] == true).toList();
      expect(wrappedTouchdowns, hasLength(1));
      expect(wrappedTouchdowns.single.side, 'left');
      expect(wrappedTouchdowns.single.time, closeTo(2.6, 0.02));
      // No spurious touchdown marker at the boundary partial contact.
      expect(
        report.markers.where(
          (marker) =>
              marker.metadata['event'] == 'touchdown' &&
              marker.side == 'left' &&
              marker.time < 0.1,
        ),
        isEmpty,
      );
    });

    test('scaled clip units: suppliedScaleMetresPerUnit restores metres', () {
      final fixture = buildScaledWalkFixture();
      expect(fixture.positionScale, 100);
      final report = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: const ContactDetectionSettings(
          suppliedScaleMetresPerUnit: 0.01,
        ),
      ).report;
      expect(report.metadata['locomotion'], isTrue);
      _checkEdges(fixture, report);
      _checkTouchdownMarkers(fixture, report);
      _checkStrideAndCycles(fixture, report);
      expect((report.metadata['scaleMetresPerUnit']! as num).toDouble(), 0.01);
    });
  });

  group('non-locomotion, low confidence, sliding, stationary', () {
    test(
      'jump: no locomotion markers, flight zero loaded, double support two',
      () {
        final fixture = buildJumpFixture();
        final result = ContactDetector.detect(
          clip: fixture.clip,
          skeleton: fixture.skeleton,
          settings: settings,
        );
        final report = result.report;
        expect(report.metadata['locomotion'], isFalse);
        expect(report.markers, isEmpty);
        expect(result.clip.markers, isEmpty);
        expect(report.flags, contains('non_locomotion'));
        expect(report.flags, isNot(contains('stationary')));
        expect(report.strideMetres, isNull);
        _checkEdges(fixture, report);
        final flightWindows = report.metadata['flightWindows'] as List;
        expect(flightWindows, isNotEmpty);
        for (final center in fixture.flightCenters) {
          expect(
            contactWindowsAt(report.contactWindows, center, loaded: true),
            isEmpty,
            reason: 'jump flight at $center must have zero loaded feet',
          );
        }
        for (final center in fixture.doubleSupportCenters) {
          final loaded = contactWindowsAt(
            report.contactWindows,
            center,
            loaded: true,
          );
          expect(loaded.length, 2, reason: 'jump ground at $center');
        }
        expect(
          report.contactWindows.where((window) => !window.loaded),
          isNotEmpty,
        );
      },
    );

    test(
      'low confidence hover is flagged and markers carry low confidence',
      () {
        final fixture = buildLowConfidenceFixture();
        final result = ContactDetector.detect(
          clip: fixture.clip,
          skeleton: fixture.skeleton,
          settings: const ContactDetectionSettings(groundHeightMetres: 0.0),
        );
        final report = result.report;
        expect(report.metadata['locomotion'], isTrue);
        expect(report.markers, isNotEmpty);
        expect(report.flags, contains('low_confidence'));
        expect(report.confidence, lessThan(0.5));
        expect(report.confidence.isFinite, isTrue);
        for (final marker in report.markers) {
          expect(marker.confidence, lessThan(0.5));
        }
        expect(
          report.diagnostics.any(
            (diagnostic) => diagnostic.code == 'contacts.low_confidence',
          ),
          isTrue,
        );
      },
    );

    test('sliding near-ground feet are flagged without false contacts', () {
      final fixture = buildSlidingFixture();
      final result = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
      );
      final report = result.report;
      expect(report.flags, contains('sliding'));
      expect(report.markers, isEmpty);
      expect(report.contactWindows.where((window) => window.loaded), isEmpty);
      expect(report.strideMetres, isNull);
      expect(report.metadata['locomotion'], isFalse);
      final sliding = report.metadata['sliding'] as Map<String, Object?>;
      expect(sliding['detected'], isTrue);
      expect((sliding['durationSeconds']! as num).toDouble(), greaterThan(1.0));
      expect(
        (sliding['maxHorizontalSpeed']! as num).toDouble(),
        closeTo(1.2, 0.05),
      );
    });

    test('stationary planted idle is flagged with no locomotion markers', () {
      final fixture = buildStationaryFixture();
      final result = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
      );
      final report = result.report;
      expect(report.flags, contains('stationary'));
      expect(report.flags, isNot(contains('sliding')));
      expect(report.flags, isNot(contains('low_confidence')));
      expect(report.markers, isEmpty);
      expect(report.strideMetres, isNull);
      expect(report.metadata['locomotion'], isFalse);
      expect(report.metadata['stationary'], isTrue);
      _checkEdges(fixture, report);
      expect(
        contactWindowsAt(report.contactWindows, 1.0, loaded: true),
        hasLength(2),
      );
    });
  });

  group('in-place policy', () {
    test(
      'in-place without supplied stride fails with structured diagnostic',
      () {
        final fixture = buildInPlaceFixture();
        expect(
          () => ContactDetector.detect(
            clip: fixture.clip,
            skeleton: fixture.skeleton,
            settings: settings,
          ),
          throwsA(
            isA<SceneLocomotionException>().having(
              (error) => error.diagnostics.first.code,
              'code',
              'contacts.in_place_missing_stride',
            ),
          ),
        );
      },
    );

    test('in-place with supplied stride reports supplied stride', () {
      final fixture = buildInPlaceFixture();
      final result = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: const ContactDetectionSettings(suppliedStrideMetres: 0.75),
      );
      final report = result.report;
      expect(report.metadata['locomotion'], isTrue);
      expect(report.flags, contains('in_place'));
      expect(report.strideMetres, 0.75);
      final strideMetadata = report.metadata['stride'] as Map<String, Object?>;
      expect(strideMetadata['source'], 'supplied');
      expect(strideMetadata['measuredMetres'], isNull);
      _checkEdges(fixture, report);
      _checkTouchdownMarkers(fixture, report);
    });

    test('in-place with explicit non-distance playback reports no stride', () {
      final fixture = buildInPlaceFixture();
      final report = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: const ContactDetectionSettings(
          allowNonDistancePlayback: true,
        ),
      ).report;
      expect(report.metadata['locomotion'], isTrue);
      expect(report.flags, contains('in_place'));
      expect(report.flags, contains('non_distance_playback'));
      expect(report.strideMetres, isNull);
      expect(
        report.diagnostics.any(
          (diagnostic) => diagnostic.code == 'contacts.non_distance_playback',
        ),
        isTrue,
      );
    });

    test('in-place accepts stride override as supplied stride', () {
      final fixture = buildInPlaceFixture();
      final report = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
        overrides: const ContactOverrides(strideMetres: 0.8),
      ).report;
      expect(report.strideMetres, 0.8);
      expect(report.flags, contains('override'));
      final strideMetadata = report.metadata['stride'] as Map<String, Object?>;
      expect(strideMetadata['source'], 'override');
    });
  });

  group('overrides, authored edits and preservation', () {
    test('explicit override wins, is visible and survives rebuild', () {
      final fixture = buildWalkFixture();
      final baseline = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
      ).report;
      final overrides = ContactOverrides(
        markers: const <MotionMarker>[
          MotionMarker(
            id: 'custom_touchdown',
            time: 0.15,
            bone: 'leftFoot',
            side: 'left',
            confidence: 0.9,
            metadata: <String, Object?>{'event': 'authored_touchdown'},
          ),
        ],
        contactWindows: const <ContactWindow>[
          ContactWindow(
            id: 'custom_window',
            side: 'left',
            startTime: 0.1,
            endTime: 0.4,
            loaded: true,
          ),
        ],
        strideMetres: 9.5,
        metadata: const <String, Object?>{'sidecar': 'walk_v2'},
      );
      final overridden = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
        overrides: overrides,
      );
      final report = overridden.report;
      expect(report.flags, contains('override'));
      expect(report.markers, hasLength(1));
      final marker = report.markers.single;
      expect(marker.id, 'custom_touchdown');
      expect(marker.time, 0.15);
      expect(marker.side, 'left');
      expect(marker.bone, 'leftFoot');
      expect(marker.confidence, 0.9);
      expect(marker.metadata['provenance'], 'override');
      expect(marker.metadata['event'], 'authored_touchdown');
      expect(
        (marker.metadata['normalizedTime']! as num).toDouble(),
        closeTo(0.05, 1e-9),
      );
      expect(report.contactWindows, overrides.contactWindows);
      expect(report.strideMetres, 9.5);
      final overrideInfo = report.metadata['override'] as Map<String, Object?>;
      expect(overrideInfo['applied'], isTrue);
      expect(overrideInfo['markersReplaced'], isTrue);
      expect(overrideInfo['contactWindowsReplaced'], isTrue);
      expect(overrideInfo['strideReplaced'], isTrue);
      expect(overrideInfo['markerIdsAfter'], <String>['custom_touchdown']);
      expect((overrideInfo['markerIdsBefore']! as List).isNotEmpty, isTrue);
      expect((overrideInfo['markersRemoved']! as List).isNotEmpty, isTrue);
      expect(overrideInfo['markersAdded'], <String>['custom_touchdown']);
      expect(
        (overrideInfo['strideBeforeMetres']! as num).toDouble(),
        closeTo(baseline.strideMetres!, 0.05),
      );
      expect((overrideInfo['strideAfterMetres']! as num).toDouble(), 9.5);
      expect((overrideInfo['metadata']! as Map)['sidecar'], 'walk_v2');
      expect(
        (overridden.clip.metadata['contacts'] as Map)['override'],
        isNotNull,
      );
      expect(overridden.clip.markers, report.markers);
      expect(overridden.clip.contactWindows, report.contactWindows);

      // Re-running rebuild with the same sidecar reproduces the override.
      final rebuiltWithSidecar = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
        overrides: overrides,
      ).report;
      expect(rebuiltWithSidecar.markers.map((m) => m.id).toList(), <String>[
        'custom_touchdown',
      ]);
      expect(rebuiltWithSidecar.contactWindows, overrides.contactWindows);
      expect(rebuiltWithSidecar.strideMetres, 9.5);

      // Re-running rebuild on the previously overridden clip without a sidecar
      // still preserves the override through metadata['contacts']['override'].
      final rebuiltFromClip = ContactDetector.detect(
        clip: overridden.clip,
        skeleton: fixture.skeleton,
        settings: settings,
      ).report;
      expect(rebuiltFromClip.flags, contains('override'));
      expect(rebuiltFromClip.markers, hasLength(1));
      expect(rebuiltFromClip.markers.single.id, 'custom_touchdown');
      expect(rebuiltFromClip.markers.single.metadata['provenance'], 'override');
      expect(rebuiltFromClip.contactWindows, overrides.contactWindows);
      expect(rebuiltFromClip.strideMetres, 9.5);
      final persistedInfo = rebuiltFromClip.metadata['override'] as Map;
      expect(persistedInfo['applied'], isTrue);
      expect(persistedInfo['persisted'], isTrue);
      expect(((persistedInfo['metadata']! as Map)['sidecar']), 'walk_v2');
    });

    test(
      'authored markers on input clip are preserved and win on id collision',
      () {
        final fixture = buildWalkFixture();
        final baseline = ContactDetector.detect(
          clip: fixture.clip,
          skeleton: fixture.skeleton,
          settings: settings,
        ).report;
        final generatedTouchdown = baseline.markers.firstWhere(
          (marker) =>
              marker.metadata['event'] == 'touchdown' && marker.side == 'left',
        );
        final clipWithAuthored = MotionClip(
          id: fixture.clip.id,
          skeletonFingerprint: fixture.clip.skeletonFingerprint,
          duration: fixture.clip.duration,
          tracks: fixture.clip.tracks,
          markers: <MotionMarker>[
            MotionMarker(
              id: generatedTouchdown.id,
              time: generatedTouchdown.time + 0.05,
              side: 'left',
              bone: 'leftFoot',
              metadata: const <String, Object?>{
                'provenance': 'authored',
                'event': 'touchdown',
              },
            ),
            const MotionMarker(
              id: 'source_event',
              time: 0.5,
              side: 'left',
              metadata: <String, Object?>{'note': 'imported'},
            ),
          ],
          metadata: fixture.clip.metadata,
        );
        final report = ContactDetector.detect(
          clip: clipWithAuthored,
          skeleton: fixture.skeleton,
          settings: settings,
        ).report;
        final preserved = findMarkerById(
          report.markers,
          generatedTouchdown.id,
        )!;
        expect(preserved.time, closeTo(generatedTouchdown.time + 0.05, 1e-9));
        expect(preserved.metadata['provenance'], 'authored');
        expect(
          (preserved.metadata['normalizedTime']! as num).toDouble(),
          closeTo(preserved.time / fixture.duration, 1e-6),
        );
        final source = findMarkerById(report.markers, 'source_event')!;
        expect(source.metadata['note'], 'imported');
        expect(
          (source.metadata['normalizedTime']! as num).toDouble(),
          closeTo(0.5 / fixture.duration, 1e-6),
        );
      },
    );

    test('detected clip round-trips through the canonical motion codec', () {
      final fixture = buildWalkFixture();
      final result = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
      );
      final bytes = MotionClipCodec.encode(result.clip);
      final decoded = MotionClipCodec.decode(bytes, skeleton: fixture.skeleton);
      expect(decoded.markers.length, result.clip.markers.length);
      for (var i = 0; i < decoded.markers.length; i++) {
        final actual = decoded.markers[i];
        final expected = result.clip.markers[i];
        expect(actual.id, expected.id);
        expect(actual.time, expected.time);
        expect(actual.side, expected.side);
        expect(actual.bone, expected.bone);
        expect(actual.confidence, expected.confidence);
        expect(
          (actual.metadata['normalizedTime']! as num).toDouble(),
          (expected.metadata['normalizedTime']! as num).toDouble(),
        );
        expect(actual.metadata['provenance'], 'detected');
      }
      expect(decoded.contactWindows.length, result.clip.contactWindows.length);
      for (var i = 0; i < decoded.contactWindows.length; i++) {
        expect(decoded.contactWindows[i].id, result.clip.contactWindows[i].id);
        expect(
          decoded.contactWindows[i].loaded,
          result.clip.contactWindows[i].loaded,
        );
      }
      final decodedContacts = decoded.metadata['contacts'] as Map;
      expect(decodedContacts['locomotion'], isTrue);
      expect(
        (decodedContacts['strideMetres']! as num).toDouble(),
        closeTo(result.report.strideMetres!, 1e-9),
      );
      expect(
        ((decodedContacts['settings']! as Map)['sampleRateHz']! as num)
            .toDouble(),
        120,
      );
    });

    test('output clip preserves tracks, curves, root track and metadata', () {
      final fixture = buildWalkFixture();
      final base = fixture.clip;
      final rootIndex = fixture.skeleton.indexOfId('root')!;
      final extended = MotionClip(
        id: base.id,
        skeletonFingerprint: base.skeletonFingerprint,
        duration: base.duration,
        tracks: base.tracks,
        curves: <ScalarCurve>[
          ScalarCurve(
            id: 'control',
            interpolation: MotionInterpolation.linear,
            times: Float64List.fromList(<double>[0, base.duration]),
            values: Float64List.fromList(<double>[0, 1]),
          ),
        ],
        markers: const <MotionMarker>[
          MotionMarker(
            id: 'source_event',
            time: 0.5,
            side: 'left',
            metadata: <String, Object?>{'provenance': 'authored'},
          ),
        ],
        rootTrack: RootMotionTrack(
          jointIndex: rootIndex,
          times: Float64List.fromList(<double>[0, base.duration]),
          translations: Float64List.fromList(<double>[0, 0, 0, 0, 0, 0]),
          rotations: Float64List.fromList(<double>[0, 0, 0, 1, 0, 0, 0, 1]),
        ),
        metadata: const <String, Object?>{
          'custom': 'keep',
          'source': <String, Object?>{'format': 'authored'},
        },
      );
      final result = ContactDetector.detect(
        clip: extended,
        skeleton: fixture.skeleton,
        settings: settings,
      );
      final output = result.clip;
      expect(output.id, extended.id);
      expect(output.duration, extended.duration);
      expect(output.tracks, same(extended.tracks));
      expect(output.curves, hasLength(1));
      expect(output.curves.single.id, 'control');
      expect(output.rootTrack, same(extended.rootTrack));
      expect(output.metadata['custom'], 'keep');
      expect((output.metadata['source']! as Map)['format'], 'authored');
      expect(findMarkerById(output.markers, 'source_event'), isNotNull);
      expect(output.markers.length, greaterThan(1));
      final contacts = output.metadata['contacts'] as Map;
      expect(contacts['locomotion'], isTrue);
      expect(contacts['strideMetres'], result.report.strideMetres);
      validateMotionClip(output, skeleton: fixture.skeleton);
    });
  });

  group('diagnostics and invalid input', () {
    test('invalid settings are rejected with structured diagnostics', () {
      final fixture = buildWalkFixture();
      expect(
        () => ContactDetector.detect(
          clip: fixture.clip,
          skeleton: fixture.skeleton,
          settings: const ContactDetectionSettings(sampleRateHz: 0),
        ),
        throwsA(
          isA<SceneLocomotionException>().having(
            (error) => error.diagnostics.any(
              (diagnostic) => diagnostic.code == 'contacts.invalid_settings',
            ),
            'has invalid_settings',
            isTrue,
          ),
        ),
      );
    });

    test('unknown explicit landmark joint id is rejected', () {
      final fixture = buildWalkFixture();
      expect(
        () => ContactDetector.detect(
          clip: fixture.clip,
          skeleton: fixture.skeleton,
          settings: const ContactDetectionSettings(leftFootJointId: 'missing'),
        ),
        throwsA(
          isA<SceneLocomotionException>().having(
            (error) => error.diagnostics.first.code,
            'code',
            'contacts.unknown_joint',
          ),
        ),
      );
    });

    test('invalid override marker is rejected', () {
      final fixture = buildWalkFixture();
      expect(
        () => ContactDetector.detect(
          clip: fixture.clip,
          skeleton: fixture.skeleton,
          settings: settings,
          overrides: const ContactOverrides(
            markers: <MotionMarker>[MotionMarker(id: '', time: 0)],
          ),
        ),
        throwsA(
          isA<SceneLocomotionException>().having(
            (error) => error.diagnostics.any(
              (diagnostic) => diagnostic.code == 'markers.invalid_id',
            ),
            'has invalid marker id',
            isTrue,
          ),
        ),
      );
    });

    test('skeleton without foot landmarks reports missing_markers', () {
      final fixture = buildWalkFixture();
      final simpleSkeleton = SkeletonDefinition.build(
        joints: const <SkeletonJointInput>[
          SkeletonJointInput(
            id: 'root',
            name: 'Root',
            path: 'Root',
            restTranslation: <double>[0, 0, 0],
            restRotation: <double>[0, 0, 0, 1],
            restScale: <double>[1, 1, 1],
          ),
        ],
      );
      final clip = MotionClip(
        id: 'no_feet',
        skeletonFingerprint: simpleSkeleton.fingerprint,
        duration: 1.0,
        tracks: <MotionTrack>[
          MotionTrack(
            jointIndex: 0,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: Float64List.fromList(<double>[0, 1]),
            values: Float64List.fromList(<double>[0, 0, 0, 0, 0, 0]),
          ),
        ],
      );
      final report = ContactDetector.detect(
        clip: clip,
        skeleton: simpleSkeleton,
        settings: settings,
      ).report;
      expect(report.flags, contains('missing_markers'));
      expect(report.markers, isEmpty);
      expect(report.contactWindows, isEmpty);
      expect(report.strideMetres, isNull);
      expect(
        report.diagnostics.any(
          (diagnostic) => diagnostic.code == 'contacts.missing_markers',
        ),
        isTrue,
      );
      // Keep unused fixture import meaningful: validate fixture skeleton too.
      expect(fixture.skeleton.joints.length, 8);
    });

    test(
      'explicit landmark ids produce identical contacts to auto detection',
      () {
        final fixture = buildWalkFixture();
        final auto = ContactDetector.detect(
          clip: fixture.clip,
          skeleton: fixture.skeleton,
          settings: settings,
        ).report;
        final explicit = ContactDetector.detect(
          clip: fixture.clip,
          skeleton: fixture.skeleton,
          settings: const ContactDetectionSettings(
            leftFootJointId: 'leftFoot',
            rightFootJointId: 'rightFoot',
            leftHeelJointId: 'leftHeel',
            leftToeJointId: 'leftToe',
            rightHeelJointId: 'rightHeel',
            rightToeJointId: 'rightToe',
            rootJointId: 'root',
          ),
        ).report;
        _checkEdges(fixture, explicit);
        expect(
          explicit.markers.map((marker) => marker.id).toList(),
          auto.markers.map((marker) => marker.id).toList(),
        );
        expect(explicit.strideMetres, closeTo(auto.strideMetres!, 1e-6));
        expect(
          math.max(auto.contactWindows.length, explicit.contactWindows.length),
          auto.contactWindows.length,
        );
      },
    );
  });

  group('threshold settings boundaries', () {
    test('settings expose all 23 fields in toJson', () {
      expect(const ContactDetectionSettings().toJson().length, 23);
    });

    test('height hysteresis delays release between enter and exit height', () {
      final clip = buildHeightHysteresisProbeClip();
      final skeleton = contactsSkeleton();
      final withHysteresis = ContactDetector.detect(
        clip: clip,
        skeleton: skeleton,
        settings: settings,
      ).report;
      final withoutHysteresis = ContactDetector.detect(
        clip: clip,
        skeleton: skeleton,
        settings: const ContactDetectionSettings(hysteresis: 0.0),
      ).report;
      final defaultWindows = _loadedWindowsFor(withHysteresis, 'left');
      final noHystWindows = _loadedWindowsFor(withoutHysteresis, 'left');
      expect(defaultWindows, hasLength(2));
      expect(noHystWindows, hasLength(2));
      // Default release is when height crosses 0.05 + 0.02 = 0.07 m at 1.625 s.
      expect(defaultWindows.first.startTime, closeTo(0.0, 1e-9));
      expect(defaultWindows.first.endTime, closeTo(1.625, 1 / 60));
      // Hysteresis 0 releases when height crosses 0.05 m at 0.9167 s.
      expect(noHystWindows.first.endTime, closeTo(0.916667, 1 / 60));
      expect(
        defaultWindows.first.endTime - noHystWindows.first.endTime,
        greaterThan(0.5),
      );
      // Both re-enter only after descending through the 0.05 m enter height.
      expect(defaultWindows.last.startTime, closeTo(3.75, 1 / 60));
      expect(noHystWindows.last.startTime, closeTo(3.75, 1 / 60));
      expect(defaultWindows.last.endTime, closeTo(5.5, 1 / 60));
    });

    test('horizontal speed threshold accepts below and rejects above', () {
      final clip = buildHorizontalSpeedProbeClip(speed: 0.4);
      final skeleton = contactsSkeleton();
      final passing = ContactDetector.detect(
        clip: clip,
        skeleton: skeleton,
        settings: const ContactDetectionSettings(
          horizontalSpeedThreshold: 0.41,
        ),
      ).report;
      expect(_loadedWindowsFor(passing, 'left'), hasLength(1));
      expect(_loadedWindowsFor(passing, 'left').single.startTime, 0.0);
      expect(_loadedWindowsFor(passing, 'left').single.endTime, 1.0);

      final rejecting = ContactDetector.detect(
        clip: clip,
        skeleton: skeleton,
        settings: const ContactDetectionSettings(
          horizontalSpeedThreshold: 0.39,
        ),
      ).report;
      expect(_loadedWindowsFor(rejecting, 'left'), isEmpty);
      expect(rejecting.flags, contains('sliding'));
      final sliding = rejecting.metadata['sliding'] as Map<String, Object?>;
      expect(
        (sliding['maxHorizontalSpeed']! as num).toDouble(),
        closeTo(0.4, 1e-6),
      );
    });

    test('vertical speed threshold releases before height release height', () {
      final clip = buildVerticalSpeedProbeClip();
      final skeleton = contactsSkeleton();
      final defaultReport = ContactDetector.detect(
        clip: clip,
        skeleton: skeleton,
        settings: const ContactDetectionSettings(
          minContactDurationSeconds: 0.0,
        ),
      ).report;
      final highSpeedReport = ContactDetector.detect(
        clip: clip,
        skeleton: skeleton,
        settings: const ContactDetectionSettings(
          minContactDurationSeconds: 0.0,
          verticalSpeedThreshold: 2.0,
        ),
      ).report;
      final defaultWindows = _loadedWindowsFor(defaultReport, 'left');
      final highWindows = _loadedWindowsFor(highSpeedReport, 'left');
      expect(defaultWindows, hasLength(1));
      expect(highWindows, hasLength(1));
      // 0.5 m/s limit releases at the first sample after liftoff (0.208 s).
      expect(defaultWindows.single.endTime, closeTo(0.2, 1 / 60));
      // 2.0 m/s limit lets height cross the 0.07 m release height at 0.2875 s.
      expect(highWindows.single.endTime, closeTo(0.28333, 1 / 60));
      expect(
        highWindows.single.endTime - defaultWindows.single.endTime,
        greaterThan(0.05),
      );
    });

    test('minContactDurationSeconds filters short contact pulses', () {
      final clip = buildMinDurationProbeClip();
      final skeleton = contactsSkeleton();
      const base = ContactDetectionSettings(
        footHeightThresholdMetres: 0.1,
        horizontalSpeedThreshold: 100,
        verticalSpeedThreshold: 100,
      );
      final filtered = ContactDetector.detect(
        clip: clip,
        skeleton: skeleton,
        settings: const ContactDetectionSettings(
          footHeightThresholdMetres: 0.1,
          horizontalSpeedThreshold: 100,
          verticalSpeedThreshold: 100,
          minContactDurationSeconds: 0.08,
        ),
      ).report;
      expect(_loadedWindowsFor(filtered, 'left'), isEmpty);

      final kept = ContactDetector.detect(
        clip: clip,
        skeleton: skeleton,
        settings: const ContactDetectionSettings(
          footHeightThresholdMetres: 0.1,
          horizontalSpeedThreshold: 100,
          verticalSpeedThreshold: 100,
          minContactDurationSeconds: 0.02,
        ),
      ).report;
      final windows = _loadedWindowsFor(kept, 'left');
      expect(windows, hasLength(1));
      final duration = windows.single.endTime - windows.single.startTime;
      expect(duration, closeTo(1 / 30, 0.01));
      expect(duration, greaterThanOrEqualTo(0.02));
      expect(duration, lessThan(0.08));
      expect(base.minContactDurationSeconds, 0.05);
    });

    test('mergeGapSeconds merges two pulses only when gap is within limit', () {
      final clip = buildMergeGapProbeClip();
      final skeleton = contactsSkeleton();
      const base = ContactDetectionSettings(
        footHeightThresholdMetres: 0.1,
        verticalSpeedThreshold: 100,
      );
      final merged = ContactDetector.detect(
        clip: clip,
        skeleton: skeleton,
        settings: const ContactDetectionSettings(
          footHeightThresholdMetres: 0.1,
          verticalSpeedThreshold: 100,
          mergeGapSeconds: 0.06,
        ),
      ).report;
      final mergedWindows = _loadedWindowsFor(merged, 'left');
      expect(mergedWindows, hasLength(1));
      expect(mergedWindows.single.startTime, closeTo(0.191667, 1 / 60));
      expect(mergedWindows.single.endTime, closeTo(0.675, 1 / 60));

      final separate = ContactDetector.detect(
        clip: clip,
        skeleton: skeleton,
        settings: const ContactDetectionSettings(
          footHeightThresholdMetres: 0.1,
          verticalSpeedThreshold: 100,
          mergeGapSeconds: 0.04,
        ),
      ).report;
      final separateWindows = _loadedWindowsFor(separate, 'left');
      expect(separateWindows, hasLength(2));
      expect(separateWindows.first.endTime, closeTo(0.408333, 1 / 60));
      expect(separateWindows.last.startTime, closeTo(0.458333, 1 / 60));
      expect(base.footHeightThresholdMetres, 0.1);
    });

    test('minConfidence setting controls low_confidence flagging', () {
      final fixture = buildLowConfidenceFixture();
      final strict = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: const ContactDetectionSettings(groundHeightMetres: 0.0),
      ).report;
      expect(strict.flags, contains('low_confidence'));
      final relaxed = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: const ContactDetectionSettings(
          groundHeightMetres: 0.0,
          minConfidence: 0.1,
        ),
      ).report;
      expect(relaxed.flags, isNot(contains('low_confidence')));
      expect(relaxed.confidence, closeTo(strict.confidence, 1e-9));
      expect(relaxed.confidence, closeTo(0.16, 1e-3));
      expect(relaxed.confidence, greaterThan(0.1));
    });

    test('strideToleranceFraction controls supplied stride mismatch flag', () {
      final fixture = buildWalkFixture();
      final within = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: const ContactDetectionSettings(suppliedStrideMetres: 1.414),
      ).report;
      expect(within.flags, isNot(contains('stride_mismatch')));
      expect(within.strideMetres, 1.414);
      final strideInfo = within.metadata['stride'] as Map<String, Object?>;
      expect(strideInfo['source'], 'supplied');
      expect(
        (strideInfo['relativeError']! as num).toDouble(),
        closeTo(0.01, 1e-4),
      );

      final outside = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: const ContactDetectionSettings(
          suppliedStrideMetres: 1.414,
          strideToleranceFraction: 0.005,
        ),
      ).report;
      expect(outside.flags, contains('stride_mismatch'));
      expect(outside.strideMetres, 1.414);
      expect(
        outside.diagnostics.any(
          (diagnostic) => diagnostic.code == 'contacts.stride_mismatch',
        ),
        isTrue,
      );
    });

    test(
      'simultaneousOnsetToleranceSeconds switches synchronized vs locomotion',
      () {
        final clip = buildSimultaneousOnsetProbeClip();
        final skeleton = contactsSkeleton();
        const base = ContactDetectionSettings(
          footHeightThresholdMetres: 0.1,
          horizontalSpeedThreshold: 100,
          verticalSpeedThreshold: 100,
          suppliedStrideMetres: 0.9,
        );
        final synchronized = ContactDetector.detect(
          clip: clip,
          skeleton: skeleton,
          settings: const ContactDetectionSettings(
            footHeightThresholdMetres: 0.1,
            horizontalSpeedThreshold: 100,
            verticalSpeedThreshold: 100,
            suppliedStrideMetres: 0.9,
          ),
        ).report;
        expect(synchronized.metadata['locomotion'], isFalse);
        expect(synchronized.markers, isEmpty);
        expect(synchronized.flags, isNot(contains('in_place')));
        expect(synchronized.metadata['action'], 'synchronized_non_locomotion');

        final strict = ContactDetector.detect(
          clip: clip,
          skeleton: skeleton,
          settings: const ContactDetectionSettings(
            footHeightThresholdMetres: 0.1,
            horizontalSpeedThreshold: 100,
            verticalSpeedThreshold: 100,
            suppliedStrideMetres: 0.9,
            simultaneousOnsetToleranceSeconds: 0.01,
          ),
        ).report;
        expect(strict.metadata['locomotion'], isTrue);
        expect(strict.markers, isNotEmpty);
        expect(strict.flags, contains('in_place'));
        expect(strict.strideMetres, 0.9);
        expect((strict.metadata['stride']! as Map)['source'], 'supplied');
        expect(base.simultaneousOnsetToleranceSeconds, 0.08);
      },
    );

    test('inPlaceTravelThresholdMetres classifies boundary by path length', () {
      final inPlaceFixture = buildInPlaceFixture();
      final atZeroThreshold = ContactDetector.detect(
        clip: inPlaceFixture.clip,
        skeleton: inPlaceFixture.skeleton,
        settings: const ContactDetectionSettings(
          inPlaceTravelThresholdMetres: 0.0,
        ),
      ).report;
      expect(atZeroThreshold.flags, isNot(contains('in_place')));
      expect(atZeroThreshold.strideMetres, closeTo(0.0, 1e-9));
      expect(atZeroThreshold.metadata['locomotion'], isTrue);
      final zeroStride = atZeroThreshold.metadata['stride'] as Map;
      expect(zeroStride['source'], 'measured');

      final walkFixture = buildWalkFixture();
      final baseline = ContactDetector.detect(
        clip: walkFixture.clip,
        skeleton: walkFixture.skeleton,
        settings: settings,
      ).report;
      final pathLength =
          ((baseline.metadata['motionJoint']!
                      as Map)['horizontalPathLengthMetres']!
                  as num)
              .toDouble();
      expect(pathLength, closeTo(4.2, 0.05));
      final below = ContactDetector.detect(
        clip: walkFixture.clip,
        skeleton: walkFixture.skeleton,
        settings: ContactDetectionSettings(
          inPlaceTravelThresholdMetres: pathLength - 0.1,
        ),
      ).report;
      expect(below.flags, isNot(contains('in_place')));
      expect(below.strideMetres, closeTo(1.4, 0.05));
      final above = ContactDetector.detect(
        clip: walkFixture.clip,
        skeleton: walkFixture.skeleton,
        settings: ContactDetectionSettings(
          inPlaceTravelThresholdMetres: pathLength + 0.1,
          allowNonDistancePlayback: true,
        ),
      ).report;
      expect(above.flags, contains('in_place'));
      expect(above.flags, contains('non_distance_playback'));
      expect(above.strideMetres, isNull);
    });
  });

  group('boundary cases and flat support', () {
    test(
      'non-coincident heel/toe fixture delays flat support after touchdown',
      () {
        final fixture = buildHeelToeFlatSupportFixture();
        final result = ContactDetector.detect(
          clip: fixture.clip,
          skeleton: fixture.skeleton,
          settings: settings,
        );
        final report = result.report;
        expect(report.metadata['locomotion'], isTrue);
        _checkEdges(fixture, report);
        _checkTouchdownMarkers(fixture, report);
        _checkMarkerMetadata(fixture, report);
        _checkStrideAndCycles(fixture, report);
        _checkDoubleSupport(fixture, report);
        expect(fixture.flatSupportOffsetSeconds, 0.06);

        final flatMarkers = _eventMarkers(report, 'flat_support');
        expect(flatMarkers, hasLength(4));
        final expectedFlat = <({double time, String side})>[
          for (final t in fixture.leftTouchdowns)
            (time: t + fixture.flatSupportOffsetSeconds, side: 'left'),
          for (final t in fixture.rightTouchdowns)
            (time: t + fixture.flatSupportOffsetSeconds, side: 'right'),
        ]..sort((a, b) => a.time.compareTo(b.time));
        for (var i = 0; i < expectedFlat.length; i++) {
          expect(flatMarkers[i].side, expectedFlat[i].side);
          expect(
            flatMarkers[i].time,
            closeTo(expectedFlat[i].time, 2 / fixture.fps),
            reason: 'flat support $i timing',
          );
        }
        // Flat support must not be coincident with touchdown: heel strike, then
        // toe settles 0.06 s later (more than two 60 fps source frames).
        final touchdowns = _eventMarkers(report, 'touchdown');
        for (final flat in flatMarkers) {
          final sameSide = touchdowns
              .where((marker) => marker.side == flat.side)
              .map((marker) => marker.time)
              .toList();
          final nearest = sameSide
              .map((time) => flat.time - time)
              .where((delta) => delta >= 0)
              .reduce(math.min);
          expect(nearest, greaterThan(2 / fixture.fps));
          expect(nearest, closeTo(0.06, 2 / fixture.fps));
        }
      },
    );

    test('zero-duration clip is handled gracefully', () {
      final clip = buildZeroDurationProbeClip();
      final skeleton = contactsSkeleton();
      final result = ContactDetector.detect(
        clip: clip,
        skeleton: skeleton,
        settings: settings,
      );
      final report = result.report;
      expect(report.markers, isEmpty);
      expect(report.contactWindows, isEmpty);
      expect(report.strideMetres, isNull);
      expect(report.confidence, 0.0);
      expect(report.confidence.isFinite, isTrue);
      expect(report.metadata['durationSeconds'], 0.0);
      expect((report.metadata['counts']! as Map)['samples'], 1);
      validateMotionClip(result.clip, skeleton: skeleton);

      final zeroMin = ContactDetector.detect(
        clip: clip,
        skeleton: skeleton,
        settings: const ContactDetectionSettings(
          minContactDurationSeconds: 0.0,
        ),
      ).report;
      expect(_loadedWindowsFor(zeroMin, 'left'), hasLength(1));
      expect(_loadedWindowsFor(zeroMin, 'right'), hasLength(1));
      expect(_loadedWindowsFor(zeroMin, 'left').single.startTime, 0.0);
      expect(_loadedWindowsFor(zeroMin, 'left').single.endTime, 0.0);
      expect(zeroMin.markers, isEmpty);
    });

    test('insufficient cycles flag missing_cycle and do not invent stride', () {
      final clip = buildSingleContactPerSideProbeClip();
      final skeleton = contactsSkeleton();
      final report = ContactDetector.detect(
        clip: clip,
        skeleton: skeleton,
        settings: const ContactDetectionSettings(
          footHeightThresholdMetres: 0.1,
          horizontalSpeedThreshold: 100,
          verticalSpeedThreshold: 100,
        ),
      ).report;
      expect(report.metadata['locomotion'], isTrue);
      expect(report.flags, contains('missing_cycle'));
      expect(report.flags, isNot(contains('in_place')));
      expect(report.strideMetres, isNull);
      final strideInfo = report.metadata['stride'] as Map<String, Object?>;
      expect(strideInfo['source'], 'none');
      expect(strideInfo['measuredMetres'], isNull);
      expect(
        report.diagnostics.any(
          (diagnostic) => diagnostic.code == 'contacts.insufficient_cycles',
        ),
        isTrue,
      );
      expect(_loadedWindowsFor(report, 'left'), hasLength(1));
      expect(_loadedWindowsFor(report, 'right'), hasLength(1));
    });

    test('hipsJointId fallback selects hip-carried travel and stride', () {
      final fixture = buildHipsDrivenWalkFixture();
      final auto = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
      ).report;
      expect(auto.metadata['locomotion'], isTrue);
      expect((auto.metadata['motionJoint']! as Map)['id'], 'hips');
      expect(auto.strideMetres, closeTo(1.4, 1.4 * 0.02));
      _checkEdges(fixture, auto);
      _checkTouchdownMarkers(fixture, auto);
      _checkStrideAndCycles(fixture, auto);

      final explicitHips = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: const ContactDetectionSettings(hipsJointId: 'hips'),
      ).report;
      expect((explicitHips.metadata['motionJoint']! as Map)['id'], 'hips');
      expect(explicitHips.strideMetres, closeTo(auto.strideMetres!, 1e-6));

      final explicitRoot = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: const ContactDetectionSettings(
          rootJointId: 'root',
          allowNonDistancePlayback: true,
        ),
      ).report;
      expect((explicitRoot.metadata['motionJoint']! as Map)['id'], 'root');
      expect(explicitRoot.flags, contains('in_place'));
      expect(explicitRoot.flags, contains('non_distance_playback'));
      expect(explicitRoot.strideMetres, isNull);
      expect(
        () => ContactDetector.detect(
          clip: fixture.clip,
          skeleton: fixture.skeleton,
          settings: const ContactDetectionSettings(rootJointId: 'root'),
        ),
        throwsA(
          isA<SceneLocomotionException>().having(
            (error) => error.diagnostics.first.code,
            'code',
            'contacts.in_place_missing_stride',
          ),
        ),
      );
    });
  });

  group('partial and empty overrides', () {
    test('empty ContactOverrides does not mark override or change output', () {
      final fixture = buildWalkFixture();
      final baseline = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
      );
      for (final overrides in const <ContactOverrides>[
        ContactOverrides(),
        ContactOverrides(metadata: <String, Object?>{'note': 'metadata_only'}),
      ]) {
        final result = ContactDetector.detect(
          clip: fixture.clip,
          skeleton: fixture.skeleton,
          settings: settings,
          overrides: overrides,
        );
        final report = result.report;
        expect(report.flags, isNot(contains('override')));
        expect(report.metadata['provenance'], 'detected');
        expect(
          report.markers.map((m) => m.id).toList(),
          baseline.report.markers.map((m) => m.id).toList(),
        );
        expect(
          report.markers.map((m) => m.time).toList(),
          baseline.report.markers.map((m) => m.time).toList(),
        );
        expect(
          report.contactWindows.map((w) => w.id).toList(),
          baseline.report.contactWindows.map((w) => w.id).toList(),
        );
        expect(report.strideMetres, baseline.report.strideMetres);
        final overrideInfo =
            report.metadata['override'] as Map<String, Object?>;
        expect(overrideInfo['applied'], isFalse);
        expect((overrideInfo['metadata']! as Map).isEmpty, isTrue);
        expect(
          result.clip.markers.every(
            (m) => m.metadata['provenance'] == 'detected',
          ),
          isTrue,
        );
      }
    });

    test('partial overrides replace only supplied fields', () {
      final fixture = buildWalkFixture();
      final baseline = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
      ).report;
      const customWindow = ContactWindow(
        id: 'custom_window',
        side: 'left',
        startTime: 0.1,
        endTime: 0.4,
        loaded: true,
      );
      const customMarker = MotionMarker(
        id: 'custom_marker',
        time: 0.2,
        side: 'left',
        bone: 'leftFoot',
        confidence: 0.8,
      );

      final windowsOnly = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
        overrides: const ContactOverrides(
          contactWindows: <ContactWindow>[customWindow],
        ),
      ).report;
      expect(
        windowsOnly.markers.map((m) => m.id).toList(),
        baseline.markers.map((m) => m.id).toList(),
      );
      expect(windowsOnly.contactWindows, <ContactWindow>[customWindow]);
      expect(windowsOnly.strideMetres, baseline.strideMetres);
      expect(windowsOnly.flags, contains('override'));
      final windowsInfo = windowsOnly.metadata['override'] as Map;
      expect(windowsInfo['markersReplaced'], isFalse);
      expect(windowsInfo['contactWindowsReplaced'], isTrue);
      expect(windowsInfo['strideReplaced'], isFalse);
      expect(
        (windowsInfo['markerIdsAfter']! as List).toList(),
        baseline.markers.map((m) => m.id).toList(),
      );
      expect((windowsOnly.metadata['stride']! as Map)['source'], 'measured');

      final strideOnly = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
        overrides: const ContactOverrides(strideMetres: 9.5),
      ).report;
      expect(
        strideOnly.markers.map((m) => m.id).toList(),
        baseline.markers.map((m) => m.id).toList(),
      );
      expect(
        strideOnly.contactWindows.map((w) => w.id).toList(),
        baseline.contactWindows.map((w) => w.id).toList(),
      );
      expect(strideOnly.strideMetres, 9.5);
      expect((strideOnly.metadata['stride']! as Map)['source'], 'override');
      final strideInfo = strideOnly.metadata['override'] as Map;
      expect(strideInfo['markersReplaced'], isFalse);
      expect(strideInfo['contactWindowsReplaced'], isFalse);
      expect(strideInfo['strideReplaced'], isTrue);

      final markersOnly = ContactDetector.detect(
        clip: fixture.clip,
        skeleton: fixture.skeleton,
        settings: settings,
        overrides: const ContactOverrides(
          markers: <MotionMarker>[customMarker],
        ),
      ).report;
      expect(markersOnly.markers, hasLength(1));
      expect(markersOnly.markers.single.id, 'custom_marker');
      expect(
        markersOnly.contactWindows.map((w) => w.id).toList(),
        baseline.contactWindows.map((w) => w.id).toList(),
      );
      expect(markersOnly.strideMetres, baseline.strideMetres);
      final markersInfo = markersOnly.metadata['override'] as Map;
      expect(markersInfo['markersReplaced'], isTrue);
      expect(markersInfo['contactWindowsReplaced'], isFalse);
      expect(markersInfo['strideReplaced'], isFalse);
    });
  });
}
