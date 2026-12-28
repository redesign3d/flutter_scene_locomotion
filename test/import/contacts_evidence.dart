/// Reproducible evidence generator for SL-014.
///
/// Runs the production [ContactDetector] over every authored fixture in
/// `contacts_fixtures.dart`, compares detected contacts/markers/stride with
/// the independent analytic ground truth, and writes the raw JSON trace to
/// `docs/verification/artifacts/SL-014/contacts_trace.json`.
///
/// Usage: `fvm dart run test/import/contacts_evidence.dart`
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_scene_locomotion/src/animation/markers.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/import/contact_detector.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_hash.dart';

import 'contacts_fixtures.dart';

const String _artifactPath =
    'docs/verification/artifacts/SL-014/contacts_trace.json';

String _fixtureHash(MotionClip clip) {
  final payload = <String, Object?>{
    'id': clip.id,
    'skeletonFingerprint': clip.skeletonFingerprint,
    'duration': clip.duration,
    'tracks': <Object?>[
      for (final track in clip.tracks)
        <String, Object?>{
          'jointIndex': track.jointIndex,
          'channel': track.channel.name,
          'interpolation': track.interpolation.name,
          'times': track.times.toList(),
          'values': track.values.toList(),
        },
    ],
    'metadata': clip.metadata,
  };
  return motionSha256Hex(utf8.encode(jsonEncode(payload)));
}

List<ContactWindow> _windowsFor(ContactDetectionReport report, String side) {
  return report.contactWindows
      .where((window) => window.loaded && window.side == side)
      .toList()
    ..sort(compareContactWindows);
}

Map<String, Object?> _compareFixture(
  GaitFixture fixture,
  ContactDetectionResult result,
  Map<String, Object?> settingsNote,
) {
  final report = result.report;
  final markers = report.markers;
  final markerTrace = <Map<String, Object?>>[
    for (final marker in markers)
      <String, Object?>{
        'id': marker.id,
        'time': marker.time,
        'normalizedTime': marker.metadata['normalizedTime'],
        'bone': marker.bone,
        'side': marker.side,
        'confidence': marker.confidence,
        'provenance': marker.metadata['provenance'],
        'event': marker.metadata['event'],
        'crossZero': marker.metadata['crossZero'] ?? false,
      },
  ];
  final edgeErrors = <Map<String, Object?>>[];
  double maxEdgeError = 0;
  for (final entry in <String, List<GroundTruthContact>>{
    'left': fixture.leftContacts,
    'right': fixture.rightContacts,
  }.entries) {
    final detected = _windowsFor(report, entry.key);
    final truth = entry.value;
    for (var i = 0; i < math.min(detected.length, truth.length); i++) {
      final startError = detected[i].startTime - truth[i].clippedStart;
      final endError = detected[i].endTime - truth[i].clippedEnd;
      maxEdgeError = math.max(
        maxEdgeError,
        math.max(startError.abs(), endError.abs()),
      );
      edgeErrors.add(<String, Object?>{
        'side': entry.key,
        'contactIndex': i,
        'truthStart': truth[i].clippedStart,
        'detectedStart': detected[i].startTime,
        'startErrorSeconds': startError,
        'startErrorFrames': startError * fixture.fps,
        'truthEnd': truth[i].clippedEnd,
        'detectedEnd': detected[i].endTime,
        'endErrorSeconds': endError,
        'endErrorFrames': endError * fixture.fps,
      });
    }
  }
  final touchdowns = markers
      .where((marker) => marker.metadata['event'] == 'touchdown')
      .toList();
  final detectedSideOrder = <String>[
    for (final marker in touchdowns) marker.side!,
  ];
  final markersByEvent = <String, int>{};
  for (final marker in markers) {
    final event = marker.metadata['event'] as String? ?? 'unknown';
    markersByEvent[event] = (markersByEvent[event] ?? 0) + 1;
  }
  final cycles = report.metadata['cycles']! as Map<String, Object?>;
  final strideInfo = report.metadata['stride']! as Map<String, Object?>;
  final expectedStride = fixture.expectedStrideMetres;
  final measured = report.strideMetres;
  final double? strideErrorPercent =
      expectedStride != null && measured != null && expectedStride != 0
      ? (measured - expectedStride).abs() / expectedStride * 100
      : null;
  final doubleSupport = <Map<String, Object?>>[
    for (final center in fixture.doubleSupportCenters)
      <String, Object?>{
        'time': center,
        'loadedFeet': contactWindowsAt(
          report.contactWindows,
          center,
          loaded: true,
        ).length,
        'sides': <String>[
          for (final window in contactWindowsAt(
            report.contactWindows,
            center,
            loaded: true,
          ))
            window.side,
        ],
      },
  ];
  final flight = <Map<String, Object?>>[
    for (final center in fixture.flightCenters)
      <String, Object?>{
        'time': center,
        'loadedFeet': contactWindowsAt(
          report.contactWindows,
          center,
          loaded: true,
        ).length,
      },
  ];
  final flatMarkers = markers
      .where((marker) => marker.metadata['event'] == 'flat_support')
      .toList();
  return <String, Object?>{
    'fixtureId': fixture.id,
    'description': fixture.description,
    'fixtureHashSha256': _fixtureHash(fixture.clip),
    'skeletonFingerprint': fixture.skeleton.fingerprint,
    'fps': fixture.fps,
    'durationSeconds': fixture.duration,
    'positionScale': fixture.positionScale,
    'flatSupportOffsetSeconds': fixture.flatSupportOffsetSeconds,
    'flatSupport': <String, Object?>{
      'expected': <Map<String, Object?>>[
        for (final time in fixture.leftTouchdowns)
          <String, Object?>{
            'side': 'left',
            'touchdownTime': time,
            'flatTime': time + fixture.flatSupportOffsetSeconds,
          },
        for (final time in fixture.rightTouchdowns)
          <String, Object?>{
            'side': 'right',
            'touchdownTime': time,
            'flatTime': time + fixture.flatSupportOffsetSeconds,
          },
      ],
      'detected': <Map<String, Object?>>[
        for (final marker in flatMarkers)
          <String, Object?>{
            'id': marker.id,
            'time': marker.time,
            'side': marker.side,
            'confidence': marker.confidence,
          },
      ],
    },
    'settingsNote': settingsNote,
    'locomotion': report.metadata['locomotion'],
    'action': report.metadata['action'],
    'flags': report.flags,
    'confidence': report.confidence,
    'stride': <String, Object?>{
      'expectedMetres': expectedStride,
      'reportedMetres': measured,
      'errorPercent': strideErrorPercent,
      'source': strideInfo['source'],
      'measuredMetres': strideInfo['measuredMetres'],
      'toleranceFraction': strideInfo['toleranceFraction'],
      'inPlace': strideInfo['inPlace'],
    },
    'cycles': <String, Object?>{
      'expectedLeft': fixture.expectedCycleLengthsLeft,
      'measuredLeft': cycles['left'],
      'expectedRight': fixture.expectedCycleLengthsRight,
      'measuredRight': cycles['right'],
      'expectedEquivalent': _mean(<double>[
        ...fixture.expectedCycleLengthsLeft,
        ...fixture.expectedCycleLengthsRight,
      ]),
      'measuredEquivalent': cycles['equivalentFootCycleLengthSeconds'],
    },
    'sideOrder': <String, Object?>{
      'expected': fixture.expectedSideOrder,
      'detected': detectedSideOrder,
    },
    'markersByEvent': markersByEvent,
    'contactEdges': edgeErrors,
    'maxEdgeErrorFrames': maxEdgeError * fixture.fps,
    'doubleSupportCenters': doubleSupport,
    'flightCenters': flight,
    'crossZeroContacts': report.metadata['crossZeroContacts'],
    'contactWindows': <Map<String, Object?>>[
      for (final window in report.contactWindows)
        <String, Object?>{
          'id': window.id,
          'side': window.side,
          'startTime': window.startTime,
          'endTime': window.endTime,
          'loaded': window.loaded,
        },
    ],
    'markers': markerTrace,
  };
}

double? _mean(List<double> values) {
  if (values.isEmpty) return null;
  return values.reduce((a, b) => a + b) / values.length;
}

Map<String, Object?> _overrideDiff(GaitFixture fixture) {
  const settings = ContactDetectionSettings();
  final baseline = ContactDetector.detect(
    clip: fixture.clip,
    skeleton: fixture.skeleton,
    settings: settings,
  );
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
  final persisted = ContactDetector.detect(
    clip: overridden.clip,
    skeleton: fixture.skeleton,
    settings: settings,
  );
  return <String, Object?>{
    'fixtureId': fixture.id,
    'before': <String, Object?>{
      'markers': <Map<String, Object?>>[
        for (final marker in baseline.clip.markers)
          <String, Object?>{
            'id': marker.id,
            'time': marker.time,
            'side': marker.side,
            'confidence': marker.confidence,
            'event': marker.metadata['event'],
          },
      ],
      'contactWindows': <Map<String, Object?>>[
        for (final window in baseline.clip.contactWindows)
          <String, Object?>{
            'id': window.id,
            'side': window.side,
            'startTime': window.startTime,
            'endTime': window.endTime,
            'loaded': window.loaded,
          },
      ],
      'strideMetres': baseline.report.strideMetres,
    },
    'afterSidecar': <String, Object?>{
      'markers': <Map<String, Object?>>[
        for (final marker in overridden.clip.markers)
          <String, Object?>{
            'id': marker.id,
            'time': marker.time,
            'side': marker.side,
            'confidence': marker.confidence,
            'provenance': marker.metadata['provenance'],
            'normalizedTime': marker.metadata['normalizedTime'],
            'event': marker.metadata['event'],
          },
      ],
      'contactWindows': <Map<String, Object?>>[
        for (final window in overridden.clip.contactWindows)
          <String, Object?>{
            'id': window.id,
            'side': window.side,
            'startTime': window.startTime,
            'endTime': window.endTime,
            'loaded': window.loaded,
          },
      ],
      'strideMetres': overridden.report.strideMetres,
      'flags': overridden.report.flags,
    },
    'afterPersistedRebuildWithoutSidecar': <String, Object?>{
      'markerIds': <String>[
        for (final marker in persisted.clip.markers) marker.id,
      ],
      'markerProvenance': <String?>[
        for (final marker in persisted.clip.markers)
          marker.metadata['provenance'] as String?,
      ],
      'contactWindowIds': <String>[
        for (final window in persisted.clip.contactWindows) window.id,
      ],
      'strideMetres': persisted.report.strideMetres,
      'flags': persisted.report.flags,
    },
    'overrideRecord': overridden.report.metadata['override'],
    'contactsMetadataKeys': <String>[
      for (final key in (overridden.clip.metadata['contacts']! as Map).keys)
        key.toString(),
    ],
  };
}

Map<String, Object?> _inPlaceEvidence() {
  final fixture = buildInPlaceFixture();
  String? missingCode;
  String? missingMessage;
  try {
    ContactDetector.detect(clip: fixture.clip, skeleton: fixture.skeleton);
  } on SceneLocomotionException catch (error) {
    missingCode = error.diagnostics.first.code;
    missingMessage = error.diagnostics.first.message;
  }
  final supplied = ContactDetector.detect(
    clip: fixture.clip,
    skeleton: fixture.skeleton,
    settings: const ContactDetectionSettings(suppliedStrideMetres: 0.75),
  ).report;
  final nonDistance = ContactDetector.detect(
    clip: fixture.clip,
    skeleton: fixture.skeleton,
    settings: const ContactDetectionSettings(allowNonDistancePlayback: true),
  ).report;
  final overridden = ContactDetector.detect(
    clip: fixture.clip,
    skeleton: fixture.skeleton,
    overrides: const ContactOverrides(strideMetres: 0.8),
  ).report;
  return <String, Object?>{
    'fixtureId': fixture.id,
    'fixtureHashSha256': _fixtureHash(fixture.clip),
    'withoutSuppliedStride': <String, Object?>{
      'threw': missingCode != null,
      'diagnosticCode': missingCode,
      'message': missingMessage,
    },
    'withSuppliedStride': <String, Object?>{
      'strideMetres': supplied.strideMetres,
      'flags': supplied.flags,
      'strideSource': (supplied.metadata['stride']! as Map)['source'],
      'horizontalPathLengthMetres':
          (supplied.metadata['motionJoint']!
              as Map)['horizontalPathLengthMetres'],
    },
    'withNonDistancePlayback': <String, Object?>{
      'strideMetres': nonDistance.strideMetres,
      'flags': nonDistance.flags,
    },
    'withStrideOverride': <String, Object?>{
      'strideMetres': overridden.strideMetres,
      'flags': overridden.flags,
      'strideSource': (overridden.metadata['stride']! as Map)['source'],
    },
  };
}

List<Map<String, Object?>> _loadedWindows(
  ContactDetectionReport report, {
  String? side,
}) {
  final windows =
      report.contactWindows
          .where(
            (window) => window.loaded && (side == null || window.side == side),
          )
          .toList()
        ..sort(compareContactWindows);
  return <Map<String, Object?>>[
    for (final window in windows)
      <String, Object?>{
        'id': window.id,
        'side': window.side,
        'startTime': window.startTime,
        'endTime': window.endTime,
        'durationSeconds': window.endTime - window.startTime,
      },
  ];
}

Map<String, Object?> _thresholdEvidence() {
  final skeleton = contactsSkeleton();

  final hysteresisClip = buildHeightHysteresisProbeClip();
  final hystDefault = ContactDetector.detect(
    clip: hysteresisClip,
    skeleton: skeleton,
  ).report;
  final hystZero = ContactDetector.detect(
    clip: hysteresisClip,
    skeleton: skeleton,
    settings: const ContactDetectionSettings(hysteresis: 0.0),
  ).report;

  final horizontalClip = buildHorizontalSpeedProbeClip(speed: 0.4);
  final horizontalPass = ContactDetector.detect(
    clip: horizontalClip,
    skeleton: skeleton,
    settings: const ContactDetectionSettings(horizontalSpeedThreshold: 0.41),
  ).report;
  final horizontalReject = ContactDetector.detect(
    clip: horizontalClip,
    skeleton: skeleton,
    settings: const ContactDetectionSettings(horizontalSpeedThreshold: 0.39),
  ).report;

  final verticalClip = buildVerticalSpeedProbeClip();
  final verticalDefault = ContactDetector.detect(
    clip: verticalClip,
    skeleton: skeleton,
    settings: const ContactDetectionSettings(minContactDurationSeconds: 0.0),
  ).report;
  final verticalHigh = ContactDetector.detect(
    clip: verticalClip,
    skeleton: skeleton,
    settings: const ContactDetectionSettings(
      minContactDurationSeconds: 0.0,
      verticalSpeedThreshold: 2.0,
    ),
  ).report;

  final minDurationClip = buildMinDurationProbeClip();
  final minDurationFiltered = ContactDetector.detect(
    clip: minDurationClip,
    skeleton: skeleton,
    settings: const ContactDetectionSettings(
      footHeightThresholdMetres: 0.1,
      horizontalSpeedThreshold: 100,
      verticalSpeedThreshold: 100,
      minContactDurationSeconds: 0.08,
    ),
  ).report;
  final minDurationKept = ContactDetector.detect(
    clip: minDurationClip,
    skeleton: skeleton,
    settings: const ContactDetectionSettings(
      footHeightThresholdMetres: 0.1,
      horizontalSpeedThreshold: 100,
      verticalSpeedThreshold: 100,
      minContactDurationSeconds: 0.02,
    ),
  ).report;

  final mergeClip = buildMergeGapProbeClip();
  final merged = ContactDetector.detect(
    clip: mergeClip,
    skeleton: skeleton,
    settings: const ContactDetectionSettings(
      footHeightThresholdMetres: 0.1,
      verticalSpeedThreshold: 100,
      mergeGapSeconds: 0.06,
    ),
  ).report;
  final separate = ContactDetector.detect(
    clip: mergeClip,
    skeleton: skeleton,
    settings: const ContactDetectionSettings(
      footHeightThresholdMetres: 0.1,
      verticalSpeedThreshold: 100,
      mergeGapSeconds: 0.04,
    ),
  ).report;

  final lowConfidence = buildLowConfidenceFixture();
  final minConfidenceStrict = ContactDetector.detect(
    clip: lowConfidence.clip,
    skeleton: lowConfidence.skeleton,
    settings: const ContactDetectionSettings(groundHeightMetres: 0.0),
  ).report;
  final minConfidenceRelaxed = ContactDetector.detect(
    clip: lowConfidence.clip,
    skeleton: lowConfidence.skeleton,
    settings: const ContactDetectionSettings(
      groundHeightMetres: 0.0,
      minConfidence: 0.1,
    ),
  ).report;

  final walk = buildWalkFixture();
  final strideWithin = ContactDetector.detect(
    clip: walk.clip,
    skeleton: walk.skeleton,
    settings: const ContactDetectionSettings(suppliedStrideMetres: 1.414),
  ).report;
  final strideOutside = ContactDetector.detect(
    clip: walk.clip,
    skeleton: walk.skeleton,
    settings: const ContactDetectionSettings(
      suppliedStrideMetres: 1.414,
      strideToleranceFraction: 0.005,
    ),
  ).report;

  final simultaneousClip = buildSimultaneousOnsetProbeClip();
  final synchronized = ContactDetector.detect(
    clip: simultaneousClip,
    skeleton: skeleton,
    settings: const ContactDetectionSettings(
      footHeightThresholdMetres: 0.1,
      horizontalSpeedThreshold: 100,
      verticalSpeedThreshold: 100,
      suppliedStrideMetres: 0.9,
    ),
  ).report;
  final strictTolerance = ContactDetector.detect(
    clip: simultaneousClip,
    skeleton: skeleton,
    settings: const ContactDetectionSettings(
      footHeightThresholdMetres: 0.1,
      horizontalSpeedThreshold: 100,
      verticalSpeedThreshold: 100,
      suppliedStrideMetres: 0.9,
      simultaneousOnsetToleranceSeconds: 0.01,
    ),
  ).report;

  final inPlaceFixture = buildInPlaceFixture();
  final zeroThreshold = ContactDetector.detect(
    clip: inPlaceFixture.clip,
    skeleton: inPlaceFixture.skeleton,
    settings: const ContactDetectionSettings(inPlaceTravelThresholdMetres: 0.0),
  ).report;
  final walkBaseline = ContactDetector.detect(
    clip: walk.clip,
    skeleton: walk.skeleton,
  ).report;
  final pathLength =
      ((walkBaseline.metadata['motionJoint']!
                  as Map)['horizontalPathLengthMetres']!
              as num)
          .toDouble();
  final walkBelow = ContactDetector.detect(
    clip: walk.clip,
    skeleton: walk.skeleton,
    settings: ContactDetectionSettings(
      inPlaceTravelThresholdMetres: pathLength - 0.1,
    ),
  ).report;
  final walkAbove = ContactDetector.detect(
    clip: walk.clip,
    skeleton: walk.skeleton,
    settings: ContactDetectionSettings(
      inPlaceTravelThresholdMetres: pathLength + 0.1,
      allowNonDistancePlayback: true,
    ),
  ).report;

  final zeroDurationClip = buildZeroDurationProbeClip();
  final zeroDuration = ContactDetector.detect(
    clip: zeroDurationClip,
    skeleton: skeleton,
  ).report;
  final zeroDurationMinZero = ContactDetector.detect(
    clip: zeroDurationClip,
    skeleton: skeleton,
    settings: const ContactDetectionSettings(minContactDurationSeconds: 0.0),
  ).report;

  final singleContactClip = buildSingleContactPerSideProbeClip();
  final insufficient = ContactDetector.detect(
    clip: singleContactClip,
    skeleton: skeleton,
    settings: const ContactDetectionSettings(
      footHeightThresholdMetres: 0.1,
      horizontalSpeedThreshold: 100,
      verticalSpeedThreshold: 100,
    ),
  ).report;

  final walkMarkers = ContactDetector.detect(
    clip: walk.clip,
    skeleton: walk.skeleton,
  ).report;

  return <String, Object?>{
    'heightHysteresis': <String, Object?>{
      'clipHashSha256': _fixtureHash(hysteresisClip),
      'defaultWindows': _loadedWindows(hystDefault, side: 'left'),
      'zeroHysteresisWindows': _loadedWindows(hystZero, side: 'left'),
    },
    'horizontalSpeed': <String, Object?>{
      'clipHashSha256': _fixtureHash(horizontalClip),
      'threshold0_41': <String, Object?>{
        'windows': _loadedWindows(horizontalPass, side: 'left'),
        'flags': horizontalPass.flags,
      },
      'threshold0_39': <String, Object?>{
        'windows': _loadedWindows(horizontalReject, side: 'left'),
        'flags': horizontalReject.flags,
        'maxHorizontalSpeed':
            (horizontalReject.metadata['sliding']!
                as Map)['maxHorizontalSpeed'],
      },
    },
    'verticalSpeed': <String, Object?>{
      'clipHashSha256': _fixtureHash(verticalClip),
      'defaultThreshold0_5': _loadedWindows(verticalDefault, side: 'left'),
      'threshold2_0': _loadedWindows(verticalHigh, side: 'left'),
    },
    'minContactDuration': <String, Object?>{
      'clipHashSha256': _fixtureHash(minDurationClip),
      'filteredAt0_08': _loadedWindows(minDurationFiltered, side: 'left'),
      'keptAt0_02': _loadedWindows(minDurationKept, side: 'left'),
    },
    'mergeGap': <String, Object?>{
      'clipHashSha256': _fixtureHash(mergeClip),
      'mergedAt0_06': _loadedWindows(merged, side: 'left'),
      'separateAt0_04': _loadedWindows(separate, side: 'left'),
    },
    'minConfidence': <String, Object?>{
      'clipHashSha256': _fixtureHash(lowConfidence.clip),
      'strict0_5': <String, Object?>{
        'flags': minConfidenceStrict.flags,
        'confidence': minConfidenceStrict.confidence,
      },
      'relaxed0_1': <String, Object?>{
        'flags': minConfidenceRelaxed.flags,
        'confidence': minConfidenceRelaxed.confidence,
      },
    },
    'strideToleranceFraction': <String, Object?>{
      'withinAt0_02': <String, Object?>{
        'flags': strideWithin.flags,
        'strideMetres': strideWithin.strideMetres,
        'source': (strideWithin.metadata['stride']! as Map)['source'],
        'relativeError':
            (strideWithin.metadata['stride']! as Map)['relativeError'],
      },
      'outsideAt0_005': <String, Object?>{
        'flags': strideOutside.flags,
        'strideMetres': strideOutside.strideMetres,
        'source': (strideOutside.metadata['stride']! as Map)['source'],
        'relativeError':
            (strideOutside.metadata['stride']! as Map)['relativeError'],
        'diagnosticCodes': <String>[
          for (final diagnostic in strideOutside.diagnostics) diagnostic.code,
        ],
      },
    },
    'simultaneousOnsetTolerance': <String, Object?>{
      'clipHashSha256': _fixtureHash(simultaneousClip),
      'default0_08': <String, Object?>{
        'locomotion': synchronized.metadata['locomotion'],
        'action': synchronized.metadata['action'],
        'markerCount': synchronized.markers.length,
        'flags': synchronized.flags,
      },
      'strict0_01': <String, Object?>{
        'locomotion': strictTolerance.metadata['locomotion'],
        'markerCount': strictTolerance.markers.length,
        'strideMetres': strictTolerance.strideMetres,
        'strideSource': (strictTolerance.metadata['stride']! as Map)['source'],
        'flags': strictTolerance.flags,
      },
    },
    'inPlaceTravelThreshold': <String, Object?>{
      'inPlaceClipThreshold0': <String, Object?>{
        'flags': zeroThreshold.flags,
        'strideMetres': zeroThreshold.strideMetres,
        'source': (zeroThreshold.metadata['stride']! as Map)['source'],
      },
      'walkPathLengthMetres': pathLength,
      'walkBelowThreshold': <String, Object?>{
        'flags': walkBelow.flags,
        'strideMetres': walkBelow.strideMetres,
      },
      'walkAboveThreshold': <String, Object?>{
        'flags': walkAbove.flags,
        'strideMetres': walkAbove.strideMetres,
      },
    },
    'zeroDuration': <String, Object?>{
      'clipHashSha256': _fixtureHash(zeroDurationClip),
      'default': <String, Object?>{
        'markerCount': zeroDuration.markers.length,
        'contactWindowCount': zeroDuration.contactWindows.length,
        'strideMetres': zeroDuration.strideMetres,
        'confidence': zeroDuration.confidence,
        'samples': (zeroDuration.metadata['counts']! as Map)['samples'],
      },
      'minContactDuration0': <String, Object?>{
        'windows': _loadedWindows(zeroDurationMinZero),
        'markerCount': zeroDurationMinZero.markers.length,
      },
    },
    'insufficientCycle': <String, Object?>{
      'clipHashSha256': _fixtureHash(singleContactClip),
      'flags': insufficient.flags,
      'strideMetres': insufficient.strideMetres,
      'strideSource': (insufficient.metadata['stride']! as Map)['source'],
      'diagnosticCodes': <String>[
        for (final diagnostic in insufficient.diagnostics) diagnostic.code,
      ],
      'loadedWindows': _loadedWindows(insufficient),
    },
    'markerConfidenceFields': <String, Object?>{
      'walkMarkersWithBone': walkMarkers.markers
          .where((marker) => marker.bone != null)
          .length,
      'walkMarkersWithNullBone': walkMarkers.markers
          .where((marker) => marker.bone == null)
          .length,
      'walkMarkersSideBoth': walkMarkers.markers
          .where((marker) => marker.side == 'both')
          .length,
      'walkMarkersSideLeftOrRight': walkMarkers.markers
          .where((marker) => marker.side == 'left' || marker.side == 'right')
          .length,
    },
  };
}

Map<String, Object?> _overrideEvidence() {
  final fixture = buildWalkFixture();
  final baseline = ContactDetector.detect(
    clip: fixture.clip,
    skeleton: fixture.skeleton,
  ).report;
  Map<String, Object?> summarize(ContactOverrides? overrides) {
    final report = ContactDetector.detect(
      clip: fixture.clip,
      skeleton: fixture.skeleton,
      overrides: overrides,
    ).report;
    final override = report.metadata['override']! as Map;
    return <String, Object?>{
      'flags': report.flags,
      'provenance': report.metadata['provenance'],
      'markerCount': report.markers.length,
      'markerIds': <String>[for (final marker in report.markers) marker.id],
      'markerProvenance': <String?>[
        for (final marker in report.markers)
          marker.metadata['provenance'] as String?,
      ],
      'windowIds': <String>[
        for (final window in report.contactWindows) window.id,
      ],
      'strideMetres': report.strideMetres,
      'strideSource': (report.metadata['stride']! as Map)['source'],
      'applied': override['applied'],
      'markersReplaced': override['markersReplaced'],
      'contactWindowsReplaced': override['contactWindowsReplaced'],
      'strideReplaced': override['strideReplaced'],
      'overrideMetadata': override['metadata'],
      'markerIdsAfter': override['markerIdsAfter'],
    };
  }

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
  return <String, Object?>{
    'baseline': <String, Object?>{
      'markerCount': baseline.markers.length,
      'windowCount': baseline.contactWindows.length,
      'strideMetres': baseline.strideMetres,
    },
    'emptyContactOverrides': summarize(const ContactOverrides()),
    'metadataOnlyContactOverrides': summarize(
      const ContactOverrides(
        metadata: <String, Object?>{'note': 'metadata_only'},
      ),
    ),
    'windowsOnly': summarize(
      const ContactOverrides(contactWindows: <ContactWindow>[customWindow]),
    ),
    'strideOnly': summarize(const ContactOverrides(strideMetres: 9.5)),
    'markersOnly': summarize(
      const ContactOverrides(markers: <MotionMarker>[customMarker]),
    ),
  };
}

Map<String, Object?> _hipsFallbackEvidence() {
  final fixture = buildHipsDrivenWalkFixture();
  final auto = ContactDetector.detect(
    clip: fixture.clip,
    skeleton: fixture.skeleton,
  ).report;
  final explicitHips = ContactDetector.detect(
    clip: fixture.clip,
    skeleton: fixture.skeleton,
    settings: const ContactDetectionSettings(hipsJointId: 'hips'),
  ).report;
  final explicitRoot = ContactDetector.detect(
    clip: fixture.clip,
    skeleton: fixture.skeleton,
    settings: const ContactDetectionSettings(
      rootJointId: 'root',
      allowNonDistancePlayback: true,
    ),
  ).report;
  String? rootThrowCode;
  try {
    ContactDetector.detect(
      clip: fixture.clip,
      skeleton: fixture.skeleton,
      settings: const ContactDetectionSettings(rootJointId: 'root'),
    );
  } on SceneLocomotionException catch (error) {
    rootThrowCode = error.diagnostics.first.code;
  }
  return <String, Object?>{
    'fixtureId': fixture.id,
    'fixtureHashSha256': _fixtureHash(fixture.clip),
    'auto': <String, Object?>{
      'motionJointId': (auto.metadata['motionJoint']! as Map)['id'],
      'strideMetres': auto.strideMetres,
      'flags': auto.flags,
    },
    'explicitHips': <String, Object?>{
      'motionJointId': (explicitHips.metadata['motionJoint']! as Map)['id'],
      'strideMetres': explicitHips.strideMetres,
    },
    'explicitRoot': <String, Object?>{
      'motionJointId': (explicitRoot.metadata['motionJoint']! as Map)['id'],
      'strideMetres': explicitRoot.strideMetres,
      'flags': explicitRoot.flags,
      'defaultThrowDiagnosticCode': rootThrowCode,
    },
  };
}

void main() {
  const defaultSettings = ContactDetectionSettings();
  final fixtures = <GaitFixture>[
    buildWalkFixture(),
    buildRunFixture(),
    buildBackwardFixture(),
    buildShuffleFixture(),
    buildIrregularAsymmetricFixture(),
    buildRotatedWalkFixture(),
    buildHeelToeFlatSupportFixture(),
    buildHipsDrivenWalkFixture(),
  ];
  final fixtureResults = <Map<String, Object?>>[];
  for (final fixture in fixtures) {
    final result = ContactDetector.detect(
      clip: fixture.clip,
      skeleton: fixture.skeleton,
      settings: defaultSettings,
    );
    fixtureResults.add(
      _compareFixture(fixture, result, const <String, Object?>{
        'profile': 'defaults',
      }),
    );
  }

  final scaledFixture = buildScaledWalkFixture();
  fixtureResults.add(
    _compareFixture(
      scaledFixture,
      ContactDetector.detect(
        clip: scaledFixture.clip,
        skeleton: scaledFixture.skeleton,
        settings: const ContactDetectionSettings(
          suppliedScaleMetresPerUnit: 0.01,
        ),
      ),
      const <String, Object?>{'suppliedScaleMetresPerUnit': 0.01},
    ),
  );

  final lowConfidence = buildLowConfidenceFixture();
  final lowConfidenceResult = ContactDetector.detect(
    clip: lowConfidence.clip,
    skeleton: lowConfidence.skeleton,
    settings: const ContactDetectionSettings(groundHeightMetres: 0.0),
  );
  fixtureResults.add(
    _compareFixture(lowConfidence, lowConfidenceResult, const <String, Object?>{
      'groundHeightMetres': 0.0,
    }),
  );

  final jump = buildJumpFixture();
  fixtureResults.add(
    _compareFixture(
      jump,
      ContactDetector.detect(
        clip: jump.clip,
        skeleton: jump.skeleton,
        settings: defaultSettings,
      ),
      const <String, Object?>{'profile': 'defaults'},
    ),
  );

  final sliding = buildSlidingFixture();
  fixtureResults.add(
    _compareFixture(
      sliding,
      ContactDetector.detect(
        clip: sliding.clip,
        skeleton: sliding.skeleton,
        settings: defaultSettings,
      ),
      const <String, Object?>{'profile': 'defaults'},
    ),
  );

  final stationary = buildStationaryFixture();
  fixtureResults.add(
    _compareFixture(
      stationary,
      ContactDetector.detect(
        clip: stationary.clip,
        skeleton: stationary.skeleton,
        settings: defaultSettings,
      ),
      const <String, Object?>{'profile': 'defaults'},
    ),
  );

  final walk = buildWalkFixture();
  final inPlace = _inPlaceEvidence();
  final override = _overrideDiff(walk);
  final thresholds = _thresholdEvidence();
  final overrideVariants = _overrideEvidence();
  final hipsFallback = _hipsFallbackEvidence();

  final artifact = <String, Object?>{
    'story': 'SL-014',
    'generatedBy': 'test/import/contacts_evidence.dart',
    'dartVersion': Platform.version,
    'platform': Platform.operatingSystem,
    'defaultSettings': defaultSettings.toJson(),
    'fixtures': fixtureResults,
    'inPlace': inPlace,
    'overrideDiff': override,
    'thresholdSettings': thresholds,
    'overrideVariants': overrideVariants,
    'hipsFallback': hipsFallback,
  };
  final file = File(_artifactPath);
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(artifact)}\n',
  );
  stdout.writeln(
    'Wrote $_artifactPath (${file.lengthSync()} bytes, '
    '${fixtureResults.length} fixtures)',
  );
}
