/// Contact, stride and semantic marker detection for runtime motion clips.
///
/// The detector reconstructs world-space sole/heel/toe positions by forward
/// kinematics from the existing [MotionClip] pose tracks and
/// [SkeletonDefinition] rest pose (through [ClipSampler] and
/// [PoseBuffer.toComponentSpace]), then applies physical thresholds in metres
/// and metres per second. It is authoring code: it uses relative internal
/// imports only and never imports an external package.
library;

import 'dart:math' as math;

import '../animation/markers.dart';
import '../animation/motion_clip.dart';
import '../animation/pose_buffer.dart';
import '../core/diagnostics.dart';
import '../skeleton/skeleton_definition.dart';
import 'root_motion_support.dart';

const String _stage = 'contacts';
const double _timeEpsilon = 1e-9;

/// Tunable thresholds and landmark selection for [ContactDetector].
///
/// Every threshold is in physical units (metres, metres per second, seconds)
/// unless [suppliedScaleMetresPerUnit] is set, in which case reconstructed
/// world positions are multiplied by that factor before thresholds are
/// applied. Defaults target a human-scale rig in canonical runtime units
/// (metres, +Y up, -Z forward).
///
/// Contact state combines:
/// * the lowest sole landmark height above the estimated (or supplied) ground
///   plane, with [footHeightThresholdMetres] to enter contact and
///   `footHeightThresholdMetres + hysteresis` to leave it;
/// * horizontal and vertical landmark speed limits while loaded;
/// * [minContactDurationSeconds] and [mergeGapSeconds] post-filters.
final class ContactDetectionSettings {
  const ContactDetectionSettings({
    this.footHeightThresholdMetres = 0.05,
    this.horizontalSpeedThreshold = 0.5,
    this.verticalSpeedThreshold = 0.5,
    this.hysteresis = 0.02,
    this.minContactDurationSeconds = 0.05,
    this.mergeGapSeconds = 0.03,
    this.leftFootJointId,
    this.rightFootJointId,
    this.leftHeelJointId,
    this.leftToeJointId,
    this.rightHeelJointId,
    this.rightToeJointId,
    this.suppliedStrideMetres,
    this.suppliedScaleMetresPerUnit,
    this.minConfidence = 0.5,
    this.strideToleranceFraction = 0.02,
    this.sampleRateHz = 120,
    this.groundHeightMetres,
    this.rootJointId,
    this.hipsJointId,
    this.inPlaceTravelThresholdMetres = 0.05,
    this.allowNonDistancePlayback = false,
    this.simultaneousOnsetToleranceSeconds = 0.08,
  });

  /// Maximum lowest-sole height above ground (metres) to enter contact.
  final double footHeightThresholdMetres;

  /// Maximum landmark horizontal speed (metres/second) while loaded.
  final double horizontalSpeedThreshold;

  /// Maximum landmark absolute vertical speed (metres/second) while loaded.
  final double verticalSpeedThreshold;

  /// Additional height allowance (metres) once contact is established before
  /// it releases.
  final double hysteresis;

  /// Candidate contacts shorter than this (seconds) are discarded.
  final double minContactDurationSeconds;

  /// Candidate contacts separated by at most this gap (seconds) are merged.
  final double mergeGapSeconds;

  /// Explicit runtime joint ids for foot/heel/toe landmarks. When omitted, the
  /// detector discovers side/role landmarks from joint ids, names and tags.
  final String? leftFootJointId;
  final String? rightFootJointId;
  final String? leftHeelJointId;
  final String? leftToeJointId;
  final String? rightHeelJointId;
  final String? rightToeJointId;

  /// Author-supplied stride in metres. Required for in-place locomotion clips
  /// unless [allowNonDistancePlayback] is true. When present on a moving clip
  /// the reported stride uses this value and the measured value is compared
  /// against [strideToleranceFraction].
  final double? suppliedStrideMetres;

  /// Optional multiplier from clip world units to metres. Thresholds remain in
  /// physical metres after scaling.
  final double? suppliedScaleMetresPerUnit;

  /// Minimum acceptable marker/window confidence; lower values flag
  /// `low_confidence`.
  final double minConfidence;

  /// Relative tolerance between supplied and measured stride before flagging
  /// `stride_mismatch`.
  final double strideToleranceFraction;

  /// Uniform detection sampling rate in Hz. Contact edges are resolved to one
  /// sample period.
  final double sampleRateHz;

  /// Explicit ground-plane height in metres. `null` estimates ground from the
  /// lowest sole landmark found across the clip.
  final double? groundHeightMetres;

  /// Optional explicit actor/root joint used for travel and stride. When both
  /// are omitted the largest horizontal travel among skeleton roots and
  /// hips/pelvis/root-like joints is used.
  final String? rootJointId;
  final String? hipsJointId;

  /// Horizontal path length below this (metres) classifies locomotion as
  /// in-place.
  final double inPlaceTravelThresholdMetres;

  /// Explicit opt-in for in-place clips that intentionally report no
  /// distance-based stride (`strideMetres == null`, flag
  /// `non_distance_playback`).
  final bool allowNonDistancePlayback;

  /// Left/right contact onsets within this tolerance (seconds) of every
  /// matching opposite-side onset are treated as synchronized (jump-like)
  /// rather than alternating locomotion.
  final double simultaneousOnsetToleranceSeconds;

  Map<String, Object?> toJson() => <String, Object?>{
    'footHeightThresholdMetres': footHeightThresholdMetres,
    'horizontalSpeedThreshold': horizontalSpeedThreshold,
    'verticalSpeedThreshold': verticalSpeedThreshold,
    'hysteresis': hysteresis,
    'minContactDurationSeconds': minContactDurationSeconds,
    'mergeGapSeconds': mergeGapSeconds,
    'leftFootJointId': leftFootJointId,
    'rightFootJointId': rightFootJointId,
    'leftHeelJointId': leftHeelJointId,
    'leftToeJointId': leftToeJointId,
    'rightHeelJointId': rightHeelJointId,
    'rightToeJointId': rightToeJointId,
    'suppliedStrideMetres': suppliedStrideMetres,
    'suppliedScaleMetresPerUnit': suppliedScaleMetresPerUnit,
    'minConfidence': minConfidence,
    'strideToleranceFraction': strideToleranceFraction,
    'sampleRateHz': sampleRateHz,
    'groundHeightMetres': groundHeightMetres,
    'rootJointId': rootJointId,
    'hipsJointId': hipsJointId,
    'inPlaceTravelThresholdMetres': inPlaceTravelThresholdMetres,
    'allowNonDistancePlayback': allowNonDistancePlayback,
    'simultaneousOnsetToleranceSeconds': simultaneousOnsetToleranceSeconds,
  };
}

/// Authored marker/contact-window/stride override supplied from settings or a
/// sidecar file. Non-null fields win over detected values and survive rebuilds
/// through the clip's `metadata['contacts']['override']` record.
final class ContactOverrides {
  const ContactOverrides({
    this.contactWindows,
    this.markers,
    this.strideMetres,
    this.metadata = const <String, Object?>{},
  });

  final List<ContactWindow>? contactWindows;
  final List<MotionMarker>? markers;
  final double? strideMetres;
  final Map<String, Object?> metadata;
}

/// Contact detection report with final markers/windows and diagnostic flags.
final class ContactDetectionReport {
  const ContactDetectionReport({
    required this.clipId,
    required this.markers,
    required this.contactWindows,
    required this.strideMetres,
    required this.confidence,
    required this.flags,
    this.diagnostics = const <Diagnostic>[],
    this.metadata = const <String, Object?>{},
  });

  final String clipId;
  final List<MotionMarker> markers;
  final List<ContactWindow> contactWindows;
  final double? strideMetres;
  final double confidence;

  /// Machine-readable flags such as `low_confidence`, `sliding`, `stationary`,
  /// `missing_markers`, `in_place`, `non_distance_playback`, `missing_cycle`,
  /// `stride_mismatch`, `non_locomotion`, `override`.
  final List<String> flags;
  final List<Diagnostic> diagnostics;
  final Map<String, Object?> metadata;
}

/// Result of [ContactDetector.detect].
final class ContactDetectionResult {
  const ContactDetectionResult({required this.clip, required this.report});

  final MotionClip clip;
  final ContactDetectionReport report;
}

/// Detects foot contacts, stride and semantic markers on a runtime clip.
final class ContactDetector {
  /// Evaluates [clip] on [skeleton], returning a new clip whose tracks, curves,
  /// rootTrack and unrelated metadata are preserved while `markers`,
  /// `contactWindows` and `metadata['contacts']` are updated.
  ///
  /// Throws [SceneLocomotionException] for invalid settings/overrides, unknown
  /// explicit joint ids, invalid clip/skeleton pairing, or in-place locomotion
  /// lacking both a supplied stride and explicit non-distance playback opt-in.
  static ContactDetectionResult detect({
    required MotionClip clip,
    required SkeletonDefinition skeleton,
    ContactDetectionSettings settings = const ContactDetectionSettings(),
    ContactOverrides? overrides,
  }) {
    _validateSettings(settings);
    final sampler = ClipSampler(clip, skeleton: skeleton);
    _validateExplicitOverrides(clip, overrides);

    final prior = _PriorOverride.read(clip);
    final explicitMarkers = overrides?.markers;
    final explicitWindows = overrides?.contactWindows;
    final explicitStride = overrides?.strideMetres;
    final explicitHasFields =
        explicitMarkers != null ||
        explicitWindows != null ||
        explicitStride != null;
    final overrideMarkers = explicitMarkers ?? prior.markers;
    final overrideWindows = explicitWindows ?? prior.contactWindows;
    final overrideStride = explicitStride ?? prior.strideMetres;
    final overrideMetadata = explicitHasFields
        ? (overrides?.metadata ?? const <String, Object?>{})
        : (prior.applied ? prior.metadata : const <String, Object?>{});
    final markersReplaced = overrideMarkers != null;
    final windowsReplaced = overrideWindows != null;
    final strideReplaced = overrideStride != null;
    final overrideApplied = explicitHasFields || prior.applied;

    final diagnostics = <Diagnostic>[];
    final flags = <String>[];
    void addFlag(String flag) {
      if (!flags.contains(flag)) flags.add(flag);
    }

    final leftSpec = _resolveSide(
      side: 'left',
      skeleton: skeleton,
      settings: settings,
      footId: settings.leftFootJointId,
      heelId: settings.leftHeelJointId,
      toeId: settings.leftToeJointId,
    );
    final rightSpec = _resolveSide(
      side: 'right',
      skeleton: skeleton,
      settings: settings,
      footId: settings.rightFootJointId,
      heelId: settings.rightHeelJointId,
      toeId: settings.rightToeJointId,
    );

    final duration = clip.duration;
    final times = _sampleTimes(duration, settings.sampleRateHz);
    final sampleCount = times.length;
    final scale = settings.suppliedScaleMetresPerUnit ?? 1.0;

    final leftHasLandmarks = leftSpec.soleIndices.isNotEmpty;
    final rightHasLandmarks = rightSpec.soleIndices.isNotEmpty;
    if (!leftHasLandmarks || !rightHasLandmarks) {
      addFlag('missing_markers');
      diagnostics.add(
        Diagnostic(
          stage: _stage,
          code: 'contacts.missing_markers',
          severity: DiagnosticSeverity.warning,
          message:
              'Cannot resolve ${!leftHasLandmarks && !rightHasLandmarks
                  ? "left or right"
                  : !leftHasLandmarks
                  ? "left"
                  : "right"} '
              'foot landmarks on skeleton "${skeleton.fingerprint}".',
          resourceId: clip.id,
          remediation:
              'Name foot/heel/toe joints with left/right tokens, tag them, '
              'or pass explicit joint ids in ContactDetectionSettings.',
        ),
      );
    }

    final motionCandidates = _motionCandidates(skeleton, settings);
    final requiredJoints = <int>{
      ...leftSpec.soleIndices,
      ...rightSpec.soleIndices,
      ...motionCandidates,
    };
    final positions = _sampleWorldPositions(
      sampler,
      skeleton,
      times,
      requiredJoints,
      scale,
    );

    // Pick the motion joint with the largest horizontal path unless explicit.
    var motionJointIndex = motionCandidates.first;
    var motionPathLength = 0.0;
    for (final candidate in motionCandidates) {
      final path = _horizontalPath(
        positions[candidate]!,
        times,
        0,
        sampleCount - 1,
      );
      if (path > motionPathLength + 1e-12) {
        motionPathLength = path;
        motionJointIndex = candidate;
      }
    }
    if (settings.rootJointId != null) {
      motionJointIndex = skeleton.indexOfId(settings.rootJointId!)!;
      motionPathLength = _horizontalPath(
        positions[motionJointIndex]!,
        times,
        0,
        sampleCount - 1,
      );
    } else if (settings.hipsJointId != null) {
      motionJointIndex = skeleton.indexOfId(settings.hipsJointId!)!;
      motionPathLength = _horizontalPath(
        positions[motionJointIndex]!,
        times,
        0,
        sampleCount - 1,
      );
    }

    double? groundHeight = settings.groundHeightMetres;
    if (groundHeight == null) {
      var minY = double.infinity;
      for (final side in <_SideSpec>[leftSpec, rightSpec]) {
        for (final joint in side.soleIndices) {
          final p = positions[joint]!;
          for (var i = 0; i < sampleCount; i++) {
            final y = p[i * 3 + 1];
            if (y < minY) minY = y;
          }
        }
      }
      groundHeight = minY.isFinite ? minY : 0.0;
    }

    final leftAnalysis = leftHasLandmarks
        ? _analyzeSide(
            spec: leftSpec,
            positions: positions,
            times: times,
            groundHeight: groundHeight,
            settings: settings,
          )
        : _SideAnalysis.empty(leftSpec, sampleCount);
    final rightAnalysis = rightHasLandmarks
        ? _analyzeSide(
            spec: rightSpec,
            positions: positions,
            times: times,
            groundHeight: groundHeight,
            settings: settings,
          )
        : _SideAnalysis.empty(rightSpec, sampleCount);

    final loadedPieces = <_ContactPiece>[
      ...leftAnalysis.pieces,
      ...rightAnalysis.pieces,
    ]..sort((a, b) => compareContactWindows(a.window, b.window));
    final contactWindows = <ContactWindow>[
      for (final piece in loadedPieces) piece.window,
    ];

    // Sliding evidence: a sole near the ground moving horizontally too fast.
    var slidingDuration = 0.0;
    var slidingMaxSpeed = 0.0;
    final slidingBySide = <String, double>{
      'left': leftAnalysis.slidingDurationSeconds,
      'right': rightAnalysis.slidingDurationSeconds,
    };
    slidingDuration =
        leftAnalysis.slidingDurationSeconds +
        rightAnalysis.slidingDurationSeconds;
    slidingMaxSpeed = math.max(
      leftAnalysis.slidingMaxHorizontalSpeed,
      rightAnalysis.slidingMaxHorizontalSpeed,
    );

    // Alternating vs synchronized (jump-like) classification.
    final onBothSides = leftHasLandmarks && rightHasLandmarks;
    final hasLeftContacts = leftAnalysis.pieces.isNotEmpty;
    final hasRightContacts = rightAnalysis.pieces.isNotEmpty;
    final synchronized = onBothSides && hasLeftContacts && hasRightContacts
        ? _areSynchronized(
            leftAnalysis.pieces,
            rightAnalysis.pieces,
            settings.simultaneousOnsetToleranceSeconds,
          )
        : false;
    final locomotion =
        onBothSides &&
        hasLeftContacts &&
        hasRightContacts &&
        !synchronized &&
        duration > 0;

    // Aerial intervals: both sides' lowest sole above threshold.
    final aerialRuns = onBothSides
        ? _aerialRuns(leftAnalysis, rightAnalysis, times, duration, settings)
        : const <_AerialRun>[];
    final flightWindows = <ContactWindow>[];
    final flightEntries = <Map<String, Object?>>[];
    for (var i = 0; i < aerialRuns.length; i++) {
      final run = aerialRuns[i];
      final id = 'contact.flight.$i';
      flightWindows.add(
        ContactWindow(
          id: id,
          side: 'both',
          startTime: run.startTime,
          endTime: run.endTime,
          loaded: false,
        ),
      );
      flightEntries.add(<String, Object?>{
        'id': id,
        'startTime': run.startTime,
        'endTime': run.endTime,
        'durationSeconds': run.endTime - run.startTime,
        'confidence': run.confidence,
        'loadedFeet': 0,
      });
    }

    final double? effectiveSuppliedStride =
        overrideStride ?? settings.suppliedStrideMetres;
    final inPlace = motionPathLength < settings.inPlaceTravelThresholdMetres;
    if (locomotion && inPlace) {
      addFlag('in_place');
      if (effectiveSuppliedStride == null &&
          !settings.allowNonDistancePlayback) {
        throw SceneLocomotionException(<Diagnostic>[
          Diagnostic(
            stage: _stage,
            code: 'contacts.in_place_missing_stride',
            severity: DiagnosticSeverity.error,
            message:
                'Clip "${clip.id}" is in-place (horizontal path '
                '${motionPathLength.toStringAsFixed(4)} m < '
                '${settings.inPlaceTravelThresholdMetres} m) and has no '
                'supplied stride.',
            resourceId: clip.id,
            remediation:
                'Supply ContactDetectionSettings.suppliedStrideMetres or '
                'ContactOverrides.strideMetres, or set '
                'allowNonDistancePlayback: true to explicitly opt into '
                'non-distance playback.',
          ),
        ], message: 'In-place clip "${clip.id}" requires a supplied stride.');
      }
    }

    // Build events (with cross-zero wrapping) for locomotion markers/cycles.
    _SideEvents leftEvents;
    _SideEvents rightEvents;
    if (locomotion) {
      leftEvents = _buildEvents(
        leftAnalysis.pieces,
        side: 'left',
        duration: duration,
      );
      rightEvents = _buildEvents(
        rightAnalysis.pieces,
        side: 'right',
        duration: duration,
      );
      final crossZero = <Map<String, Object?>>[
        ...leftEvents.crossZeroEntries,
        ...rightEvents.crossZeroEntries,
      ];
      for (final entry in crossZero) {
        addFlag('cross_zero');
        // Keep as metadata; map is reused below.
        entry.putIfAbsent('durationSeconds', () => 0.0);
      }
    } else {
      leftEvents = _SideEvents.empty('left');
      rightEvents = _SideEvents.empty('right');
    }

    final detectedMarkers = <MotionMarker>[];
    final doubleSupportEntries = <Map<String, Object?>>[];
    if (locomotion) {
      for (final events in <_SideEvents>[leftEvents, rightEvents]) {
        for (final event in events.events) {
          final spec = events.side == 'left' ? leftSpec : rightSpec;
          final boundaryStart =
              !event.crossZero && event.onsetTime <= _timeEpsilon;
          final common = <String, Object?>{
            'provenance': markerProvenanceDetected,
            'side': events.side,
            'bone': spec.boneId,
            'locomotion': true,
            'cycleIndex': event.eventIndex,
            'windowIds': List<String>.of(event.windowIds),
            'windowStartTime': event.onsetTime,
            'windowEndTime': event.endTimeInClip,
            if (event.crossZero) 'crossZero': true,
            if (boundaryStart) 'boundaryStart': true,
            if (event.wrappedEndTime != null)
              'wrappedEndTime': event.wrappedEndTime,
          };
          if (!boundaryStart) {
            detectedMarkers.add(
              withNormalizedMarkerTime(
                MotionMarker(
                  id: 'contact.${events.side}.touchdown.${event.eventIndex}',
                  time: event.onsetTime,
                  bone: spec.boneId,
                  side: events.side,
                  confidence: event.confidence,
                  metadata: <String, Object?>{...common, 'event': 'touchdown'},
                ),
                duration,
              ),
            );
          }
          if (event.flatTime != null) {
            detectedMarkers.add(
              withNormalizedMarkerTime(
                MotionMarker(
                  id: 'contact.${events.side}.flat.${event.eventIndex}',
                  time: event.flatTime!,
                  bone: spec.boneId,
                  side: events.side,
                  confidence: event.confidence,
                  metadata: <String, Object?>{
                    ...common,
                    'event': 'flat_support',
                  },
                ),
                duration,
              ),
            );
          }
          detectedMarkers.add(
            withNormalizedMarkerTime(
              MotionMarker(
                id: 'contact.${events.side}.toe_off.${event.eventIndex}',
                time: event.endTimeInClip,
                bone: spec.boneId,
                side: events.side,
                confidence: event.confidence,
                metadata: <String, Object?>{...common, 'event': 'toe_off'},
              ),
              duration,
            ),
          );
        }
      }

      // Double support overlaps between loaded left/right windows.
      final overlaps = _overlapIntervals(
        leftAnalysis.pieces,
        rightAnalysis.pieces,
      );
      for (var i = 0; i < overlaps.length; i++) {
        final overlap = overlaps[i];
        final windowDuration = overlap.endTime - overlap.startTime;
        final id = 'contact.double_support.$i';
        doubleSupportEntries.add(<String, Object?>{
          'id': id,
          'startTime': overlap.startTime,
          'endTime': overlap.endTime,
          'durationSeconds': windowDuration,
          'confidence': overlap.confidence,
          'loadedFeet': 2,
        });
        detectedMarkers.add(
          withNormalizedMarkerTime(
            MotionMarker(
              id: id,
              time: overlap.startTime,
              side: 'both',
              confidence: overlap.confidence,
              metadata: <String, Object?>{
                'provenance': markerProvenanceDetected,
                'event': 'double_support',
                'side': 'both',
                'locomotion': true,
                'startTime': overlap.startTime,
                'endTime': overlap.endTime,
                'durationSeconds': windowDuration,
                'loadedFeet': 2,
              },
            ),
            duration,
          ),
        );
      }

      for (var i = 0; i < flightEntries.length; i++) {
        final entry = flightEntries[i];
        final start = entry['startTime']! as double;
        final end = entry['endTime']! as double;
        final windowsDuration = end - start;
        detectedMarkers.add(
          withNormalizedMarkerTime(
            MotionMarker(
              id: 'contact.flight.$i',
              time: start,
              side: 'both',
              confidence: entry['confidence']! as double,
              metadata: <String, Object?>{
                'provenance': markerProvenanceDetected,
                'event': 'flight',
                'side': 'both',
                'locomotion': true,
                'startTime': start,
                'endTime': end,
                'durationSeconds': windowsDuration,
                'loadedFeet': 0,
              },
            ),
            duration,
          ),
        );
      }
      detectedMarkers.sort(compareMarkers);
    }

    // Stride and equivalent-foot cycle lengths.
    final cycleLengthsLeft = <double>[];
    final cycleLengthsRight = <double>[];
    final cycleEntries = <Map<String, Object?>>[];
    if (locomotion) {
      _collectCycles(leftEvents, cycleLengthsLeft, cycleEntries);
      _collectCycles(rightEvents, cycleLengthsRight, cycleEntries);
    }
    final allCycles = <double>[...cycleLengthsLeft, ...cycleLengthsRight];
    final double? equivalentCycle = allCycles.isEmpty
        ? null
        : allCycles.reduce((a, b) => a + b) / allCycles.length;
    final double? leftCycle = cycleLengthsLeft.isEmpty
        ? null
        : cycleLengthsLeft.reduce((a, b) => a + b) / cycleLengthsLeft.length;
    final double? rightCycle = cycleLengthsRight.isEmpty
        ? null
        : cycleLengthsRight.reduce((a, b) => a + b) / cycleLengthsRight.length;

    final motionPositions = positions[motionJointIndex]!;
    final measuredStride = locomotion && !inPlace
        ? _measureStride(leftEvents, rightEvents, times, motionPositions)
        : null;
    if (locomotion && !inPlace && measuredStride == null) {
      addFlag('missing_cycle');
      diagnostics.add(
        Diagnostic(
          stage: _stage,
          code: 'contacts.insufficient_cycles',
          severity: DiagnosticSeverity.warning,
          message:
              'Clip "${clip.id}" has no pair of matching same-side contacts '
              'to measure stride.',
          resourceId: clip.id,
          remediation:
              'Provide at least two contacts for one side or supply an '
              'explicit stride override.',
        ),
      );
    }

    double? finalStride;
    String strideSource = 'none';
    double? strideRelativeError;
    if (locomotion) {
      if (inPlace) {
        if (overrideStride != null) {
          finalStride = overrideStride;
          strideSource = 'override';
        } else if (settings.suppliedStrideMetres != null) {
          finalStride = settings.suppliedStrideMetres;
          strideSource = 'supplied';
        } else {
          finalStride = null;
          strideSource = 'non_distance';
          addFlag('non_distance_playback');
          diagnostics.add(
            Diagnostic(
              stage: _stage,
              code: 'contacts.non_distance_playback',
              severity: DiagnosticSeverity.info,
              message:
                  'Clip "${clip.id}" is in-place and explicitly marked as '
                  'non-distance playback; stride is not reported.',
              resourceId: clip.id,
            ),
          );
        }
      } else if (overrideStride != null) {
        finalStride = overrideStride;
        strideSource = 'override';
        if (measuredStride != null && measuredStride > 0) {
          strideRelativeError =
              (overrideStride - measuredStride).abs() / measuredStride;
        }
      } else if (settings.suppliedStrideMetres != null) {
        finalStride = settings.suppliedStrideMetres;
        strideSource = 'supplied';
        if (measuredStride != null && measuredStride > 0) {
          strideRelativeError =
              (settings.suppliedStrideMetres! - measuredStride).abs() /
              measuredStride;
          if (strideRelativeError > settings.strideToleranceFraction) {
            addFlag('stride_mismatch');
            diagnostics.add(
              Diagnostic(
                stage: _stage,
                code: 'contacts.stride_mismatch',
                severity: DiagnosticSeverity.warning,
                message:
                    'Supplied stride ${settings.suppliedStrideMetres} m '
                    'differs from measured ${measuredStride.toStringAsFixed(4)} '
                    'm by '
                    '${(strideRelativeError * 100).toStringAsFixed(2)}%.',
                resourceId: clip.id,
                remediation:
                    'Adjust suppliedStrideMetres or the measurement if the '
                    'difference is unintended; supplied value is reported.',
              ),
            );
          }
        }
      } else if (measuredStride != null) {
        finalStride = measuredStride;
        strideSource = 'measured';
      } else {
        finalStride = null;
        strideSource = 'none';
      }
    } else if (overrideStride != null) {
      finalStride = overrideStride;
      strideSource = 'override';
    }

    // Stationary: no gait, no aerial evidence, feet loaded almost the whole
    // clip and negligible actor travel.
    final loadedUnionDuration = _unionDuration(contactWindows);
    final isStationary =
        !locomotion &&
        motionPathLength < settings.inPlaceTravelThresholdMetres &&
        flightWindows.isEmpty &&
        duration > 0 &&
        loadedUnionDuration >= 0.8 * duration;
    if (isStationary) {
      addFlag('stationary');
      diagnostics.add(
        Diagnostic(
          stage: _stage,
          code: 'contacts.stationary',
          severity: DiagnosticSeverity.info,
          message:
              'Clip "${clip.id}" has planted feet with no alternating gait '
              'and no meaningful horizontal travel; no locomotion markers '
              'were generated.',
          resourceId: clip.id,
        ),
      );
    } else if (slidingDuration > 0 &&
        slidingDuration >= settings.minContactDurationSeconds) {
      addFlag('sliding');
      diagnostics.add(
        Diagnostic(
          stage: _stage,
          code: 'contacts.sliding',
          severity: DiagnosticSeverity.warning,
          message:
              'Near-ground foot landmarks moved faster than '
              '${settings.horizontalSpeedThreshold} m/s for '
              '${slidingDuration.toStringAsFixed(3)} s '
              '(max ${slidingMaxSpeed.toStringAsFixed(3)} m/s).',
          resourceId: clip.id,
          remediation:
              'Check foot planting or loosen horizontalSpeedThreshold if the '
              'sliding is intentional.',
        ),
      );
    } else if (slidingDuration > 0) {
      addFlag('sliding');
    }
    if (!locomotion && !isStationary && hasLeftContacts && hasRightContacts) {
      addFlag('non_locomotion');
    }

    // Final markers: explicit override replaces; otherwise merge detected with
    // authored/override/foreign markers (existing wins on id collision).
    List<MotionMarker> finalMarkers;
    if (overrideMarkers != null) {
      final replacing = explicitMarkers != null || prior.markersReplaced;
      final normalized = _normalizeOverrideMarkers(
        overrideMarkers,
        duration: duration,
        explicit: explicitMarkers != null,
      );
      if (replacing) {
        finalMarkers = normalized;
      } else {
        final map = <String, MotionMarker>{
          for (final marker in detectedMarkers) marker.id: marker,
          for (final marker in normalized) marker.id: marker,
        };
        finalMarkers = sortMarkers(map.values);
      }
    } else {
      final map = <String, MotionMarker>{
        for (final marker in detectedMarkers) marker.id: marker,
      };
      for (final marker in clip.markers) {
        final provenance = marker.metadata[markerProvenanceKey];
        if (provenance == markerProvenanceDetected) continue;
        map[marker.id] = _ensureMarkerMetadata(marker, duration);
      }
      finalMarkers = sortMarkers(map.values);
    }

    final List<ContactWindow> finalWindows;
    if (overrideWindows != null) {
      finalWindows = sortContactWindows(overrideWindows);
    } else {
      finalWindows = sortContactWindows(<ContactWindow>[
        ...contactWindows,
        ...flightWindows,
      ]);
    }

    // Overall confidence from final markers, otherwise loaded windows.
    final loadedFinal = finalWindows.where((w) => w.loaded).toList();
    double confidence;
    if (finalMarkers.isNotEmpty) {
      var sum = 0.0;
      for (final marker in finalMarkers) {
        sum += marker.confidence;
      }
      confidence = sum / finalMarkers.length;
    } else if (loadedFinal.isNotEmpty) {
      var sum = 0.0;
      for (final window in loadedFinal) {
        sum += _windowConfidence(window, loadedPieces, overrideWindows != null);
      }
      confidence = sum / loadedFinal.length;
    } else {
      confidence = 0.0;
    }
    confidence = confidence.clamp(0.0, 1.0).toDouble();

    var weakest = finalMarkers.isEmpty && loadedFinal.isEmpty
        ? 1.0
        : confidence;
    for (final marker in finalMarkers) {
      weakest = math.min(weakest, marker.confidence);
    }
    if (overrideWindows == null) {
      for (final piece in loadedPieces) {
        weakest = math.min(weakest, piece.confidence);
      }
    }
    if (weakest < settings.minConfidence) {
      addFlag('low_confidence');
      diagnostics.add(
        Diagnostic(
          stage: _stage,
          code: 'contacts.low_confidence',
          severity: DiagnosticSeverity.warning,
          message:
              'Minimum contact confidence $weakest is below '
              '${settings.minConfidence} (mean ${confidence.toStringAsFixed(3)}). '
              'Verify thresholds or landmark placement.',
          resourceId: clip.id,
        ),
      );
    }

    if (overrideApplied) addFlag('override');

    // Baseline for override diff.
    final baselineMarkers = detectedMarkers;
    final baselineWindows = sortContactWindows(<ContactWindow>[
      ...contactWindows,
      ...flightWindows,
    ]);
    final overrideInfo = _buildOverrideInfo(
      applied: overrideApplied,
      markersReplaced: markersReplaced,
      windowsReplaced: windowsReplaced,
      strideReplaced: strideReplaced,
      baselineMarkers: baselineMarkers,
      finalMarkers: finalMarkers,
      baselineWindows: baselineWindows,
      finalWindows: finalWindows,
      baselineStride: measuredStride,
      finalStride: finalStride,
      overrideMetadata: overrideMetadata,
      priorApplied: prior.applied,
    );

    final flagsUnmodifiable = List<String>.unmodifiable(flags);
    final diagnosticsUnmodifiable = List<Diagnostic>.unmodifiable(diagnostics);

    final markersMetadata = <String, Object?>{
      'id': clip.id,
      'skeletonFingerprint': skeleton.fingerprint,
      'provenance': overrideApplied ? 'override' : 'detected',
      'locomotion': locomotion,
      'action': locomotion
          ? (inPlace ? 'in_place_locomotion' : 'locomotion')
          : synchronized
          ? 'synchronized_non_locomotion'
          : isStationary
          ? 'stationary'
          : slidingDuration > 0
          ? 'sliding_non_locomotion'
          : 'unclassified',
      'flags': flagsUnmodifiable,
      'confidence': confidence,
      'strideMetres': finalStride,
      'equivalentFootCycleLengthSeconds': equivalentCycle,
      'leftCycleLengthSeconds': leftCycle,
      'rightCycleLengthSeconds': rightCycle,
      'counts': <String, Object?>{
        'markers': finalMarkers.length,
        'contactWindows': finalWindows.length,
        'loadedContactWindows': loadedFinal.length,
        'flightContactWindows': finalWindows.where((w) => !w.loaded).length,
        'samples': sampleCount,
      },
      'settings': settings.toJson(),
      'landmarks': <String, Object?>{
        'left': leftSpec.toJson(skeleton),
        'right': rightSpec.toJson(skeleton),
      },
      'motionJoint': <String, Object?>{
        'index': motionJointIndex,
        'id': skeleton[motionJointIndex].id,
        'horizontalPathLengthMetres': motionPathLength,
      },
      'groundHeightMetres': groundHeight,
      'scaleMetresPerUnit': scale,
      'durationSeconds': duration,
      'sampleRateHz': settings.sampleRateHz,
      'stride': <String, Object?>{
        'source': strideSource,
        'reportedMetres': finalStride,
        'measuredMetres': measuredStride,
        'suppliedMetres': settings.suppliedStrideMetres,
        'overrideMetres': overrideStride,
        'toleranceFraction': settings.strideToleranceFraction,
        'relativeError': strideRelativeError,
        'inPlace': inPlace,
        'cycleStrides': _cycleStrideEntries(
          leftEvents,
          rightEvents,
          times,
          motionPositions,
          inPlace ? null : measuredStride,
        ),
      },
      'cycles': <String, Object?>{
        'left': List<double>.unmodifiable(cycleLengthsLeft),
        'right': List<double>.unmodifiable(cycleLengthsRight),
        'entries': List<Map<String, Object?>>.unmodifiable(cycleEntries),
        'equivalentFootCycleLengthSeconds': equivalentCycle,
        'leftCycleLengthSeconds': leftCycle,
        'rightCycleLengthSeconds': rightCycle,
      },
      'doubleSupportWindows': List<Map<String, Object?>>.unmodifiable(
        doubleSupportEntries,
      ),
      'flightWindows': List<Map<String, Object?>>.unmodifiable(flightEntries),
      'crossZeroContacts': <Map<String, Object?>>[
        ...leftEvents.crossZeroEntries,
        ...rightEvents.crossZeroEntries,
      ],
      'sliding': <String, Object?>{
        'detected': slidingDuration > 0,
        'durationSeconds': slidingDuration,
        'maxHorizontalSpeed': slidingMaxSpeed,
        'bySideSeconds': slidingBySide,
      },
      'stationary': isStationary,
      'override': overrideInfo,
      'windowConfidences': <String, Object?>{
        for (final piece in loadedPieces) piece.window.id: piece.confidence,
        for (final entry in flightEntries)
          entry['id']! as String: entry['confidence'],
      },
    };

    final finalMarkersUnmodifiable = List<MotionMarker>.unmodifiable(
      finalMarkers,
    );
    final finalWindowsUnmodifiable = List<ContactWindow>.unmodifiable(
      finalWindows,
    );
    final report = ContactDetectionReport(
      clipId: clip.id,
      markers: finalMarkersUnmodifiable,
      contactWindows: finalWindowsUnmodifiable,
      strideMetres: finalStride,
      confidence: confidence,
      flags: flagsUnmodifiable,
      diagnostics: diagnosticsUnmodifiable,
      metadata: Map<String, Object?>.unmodifiable(markersMetadata),
    );

    final metadata = Map<String, Object?>.of(clip.metadata);
    metadata['contacts'] = markersMetadata;
    final resultClip = MotionClip(
      id: clip.id,
      skeletonFingerprint: clip.skeletonFingerprint,
      duration: clip.duration,
      tracks: clip.tracks,
      curves: clip.curves,
      markers: finalMarkersUnmodifiable,
      contactWindows: finalWindowsUnmodifiable,
      rootTrack: clip.rootTrack,
      metadata: Map<String, Object?>.unmodifiable(metadata),
    );
    // Validate the assembled clip (including metadata JSON compatibility is
    // checked by the codec; validateMotionClip checks markers/windows here).
    validateMotionClip(resultClip, skeleton: skeleton);
    return ContactDetectionResult(clip: resultClip, report: report);
  }
}

// ---------------------------------------------------------------------------
// Validation
// ---------------------------------------------------------------------------

void _validateSettings(ContactDetectionSettings s) {
  final diagnostics = <Diagnostic>[];
  void checkFiniteNonNegative(String name, double value) {
    if (!value.isFinite || value < 0) {
      diagnostics.add(
        Diagnostic(
          stage: _stage,
          code: 'contacts.invalid_settings',
          severity: DiagnosticSeverity.error,
          message: '$name must be finite and non-negative, got $value.',
          fieldPath: 'settings.$name',
        ),
      );
    }
  }

  void checkFinitePositive(String name, double value) {
    if (!value.isFinite || value <= 0) {
      diagnostics.add(
        Diagnostic(
          stage: _stage,
          code: 'contacts.invalid_settings',
          severity: DiagnosticSeverity.error,
          message: '$name must be finite and positive, got $value.',
          fieldPath: 'settings.$name',
        ),
      );
    }
  }

  checkFiniteNonNegative(
    'footHeightThresholdMetres',
    s.footHeightThresholdMetres,
  );
  checkFinitePositive('horizontalSpeedThreshold', s.horizontalSpeedThreshold);
  checkFinitePositive('verticalSpeedThreshold', s.verticalSpeedThreshold);
  checkFiniteNonNegative('hysteresis', s.hysteresis);
  checkFiniteNonNegative(
    'minContactDurationSeconds',
    s.minContactDurationSeconds,
  );
  checkFiniteNonNegative('mergeGapSeconds', s.mergeGapSeconds);
  checkFinitePositive('sampleRateHz', s.sampleRateHz);
  checkFiniteNonNegative(
    'inPlaceTravelThresholdMetres',
    s.inPlaceTravelThresholdMetres,
  );
  checkFiniteNonNegative(
    'simultaneousOnsetToleranceSeconds',
    s.simultaneousOnsetToleranceSeconds,
  );
  if (!s.minConfidence.isFinite || s.minConfidence < 0 || s.minConfidence > 1) {
    diagnostics.add(
      Diagnostic(
        stage: _stage,
        code: 'contacts.invalid_settings',
        severity: DiagnosticSeverity.error,
        message:
            'minConfidence must be finite in [0, 1], got ${s.minConfidence}.',
        fieldPath: 'settings.minConfidence',
      ),
    );
  }
  checkFiniteNonNegative('strideToleranceFraction', s.strideToleranceFraction);
  if (s.suppliedStrideMetres != null) {
    checkFinitePositive('suppliedStrideMetres', s.suppliedStrideMetres!);
  }
  if (s.suppliedScaleMetresPerUnit != null) {
    checkFinitePositive(
      'suppliedScaleMetresPerUnit',
      s.suppliedScaleMetresPerUnit!,
    );
  }
  if (s.groundHeightMetres != null && !s.groundHeightMetres!.isFinite) {
    diagnostics.add(
      const Diagnostic(
        stage: _stage,
        code: 'contacts.invalid_settings',
        severity: DiagnosticSeverity.error,
        message: 'groundHeightMetres must be finite when provided.',
        fieldPath: 'settings.groundHeightMetres',
      ),
    );
  }
  for (final entry in <String, String?>{
    'leftFootJointId': s.leftFootJointId,
    'rightFootJointId': s.rightFootJointId,
    'leftHeelJointId': s.leftHeelJointId,
    'leftToeJointId': s.leftToeJointId,
    'rightHeelJointId': s.rightHeelJointId,
    'rightToeJointId': s.rightToeJointId,
    'rootJointId': s.rootJointId,
    'hipsJointId': s.hipsJointId,
  }.entries) {
    if (entry.value != null && entry.value!.isEmpty) {
      diagnostics.add(
        Diagnostic(
          stage: _stage,
          code: 'contacts.invalid_settings',
          severity: DiagnosticSeverity.error,
          message: '${entry.key} must not be empty when provided.',
          fieldPath: 'settings.${entry.key}',
        ),
      );
    }
  }
  if (diagnostics.isNotEmpty) {
    throw SceneLocomotionException(
      diagnostics,
      message: 'Invalid contact detection settings.',
    );
  }
}

void _validateExplicitOverrides(MotionClip clip, ContactOverrides? overrides) {
  if (overrides == null) return;
  final diagnostics = <Diagnostic>[];
  if (overrides.strideMetres != null &&
      (!overrides.strideMetres!.isFinite || overrides.strideMetres! <= 0)) {
    diagnostics.add(
      Diagnostic(
        stage: _stage,
        code: 'contacts.invalid_override',
        severity: DiagnosticSeverity.error,
        message:
            'Override strideMetres must be finite and positive, got '
            '${overrides.strideMetres}.',
        resourceId: clip.id,
        fieldPath: 'overrides.strideMetres',
      ),
    );
  }
  if (overrides.markers != null) {
    diagnostics.addAll(
      validateMarkers(
        overrides.markers!,
        duration: clip.duration,
        stage: 'contacts.override',
      ),
    );
  }
  if (overrides.contactWindows != null) {
    diagnostics.addAll(
      validateContactWindows(
        overrides.contactWindows!,
        duration: clip.duration,
        stage: 'contacts.override',
      ),
    );
  }
  if (diagnostics.isNotEmpty) {
    throw SceneLocomotionException(
      diagnostics,
      message: 'Invalid contact overrides for clip "${clip.id}".',
    );
  }
}

// ---------------------------------------------------------------------------
// Landmark discovery
// ---------------------------------------------------------------------------

final class _SideSpec {
  const _SideSpec({
    required this.side,
    required this.footIndex,
    required this.heelIndex,
    required this.toeIndex,
    required this.skeleton,
  });

  final String side;
  final int? footIndex;
  final int? heelIndex;
  final int? toeIndex;
  final SkeletonDefinition skeleton;

  List<int> get soleIndices {
    final indices = <int>[];
    if (heelIndex != null) indices.add(heelIndex!);
    if (toeIndex != null) indices.add(toeIndex!);
    if (indices.isEmpty && footIndex != null) indices.add(footIndex!);
    return indices;
  }

  String? get boneId {
    if (footIndex != null) return skeleton[footIndex!].id;
    if (heelIndex != null) return skeleton[heelIndex!].id;
    if (toeIndex != null) return skeleton[toeIndex!].id;
    return null;
  }

  Map<String, Object?> toJson(SkeletonDefinition skeleton) => <String, Object?>{
    'foot': footIndex == null ? null : skeleton[footIndex!].id,
    'heel': heelIndex == null ? null : skeleton[heelIndex!].id,
    'toe': toeIndex == null ? null : skeleton[toeIndex!].id,
    'soleLandmarks': <String>[
      for (final index in soleIndices) skeleton[index].id,
    ],
  };
}

_SideSpec _resolveSide({
  required String side,
  required SkeletonDefinition skeleton,
  required ContactDetectionSettings settings,
  required String? footId,
  required String? heelId,
  required String? toeId,
}) {
  int? explicit(String? id, String field) {
    if (id == null) return null;
    final index = skeleton.indexOfId(id);
    if (index == null) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _stage,
          code: 'contacts.unknown_joint',
          severity: DiagnosticSeverity.error,
          message:
              '$field "$id" does not match a joint id in skeleton '
              '"${skeleton.fingerprint}".',
          fieldPath: 'settings.$field',
          remediation: 'Use a runtime joint id from SkeletonDefinition.joints.',
        ),
      ], message: 'Unknown contact landmark joint "$id".');
    }
    return index;
  }

  final foot =
      explicit(footId, '${side}FootJointId') ??
      _autoLandmark(skeleton, side, _LandmarkRole.foot);
  final heel =
      explicit(heelId, '${side}HeelJointId') ??
      _autoLandmark(skeleton, side, _LandmarkRole.heel);
  final toe =
      explicit(toeId, '${side}ToeJointId') ??
      _autoLandmark(skeleton, side, _LandmarkRole.toe);
  return _SideSpec(
    side: side,
    footIndex: foot,
    heelIndex: heel,
    toeIndex: toe,
    skeleton: skeleton,
  );
}

enum _LandmarkRole { foot, heel, toe }

int? _autoLandmark(
  SkeletonDefinition skeleton,
  String side,
  _LandmarkRole role,
) {
  int? best;
  for (final joint in skeleton.joints) {
    if (!_sideMatches(joint, side)) continue;
    final tokens = _jointTokens(joint);
    final bool matches;
    switch (role) {
      case _LandmarkRole.heel:
        matches = tokens.contains('heel');
      case _LandmarkRole.toe:
        matches = tokens.contains('toe') || tokens.contains('ball');
      case _LandmarkRole.foot:
        matches =
            tokens.contains('foot') ||
            tokens.contains('ankle') ||
            tokens.contains('sole');
    }
    if (!matches) continue;
    if (best == null || joint.index < best) best = joint.index;
  }
  return best;
}

bool _sideMatches(SkeletonJoint joint, String side) {
  final tokens = _jointTokens(joint);
  if (tokens.contains(side)) return true;
  final tags = joint.tags.map((tag) => tag.toLowerCase());
  if (tags.contains(side)) return true;
  if (side == 'left') return tokens.contains('l');
  return tokens.contains('r');
}

Set<String> _jointTokens(SkeletonJoint joint) {
  final tokens = <String>{};
  for (final source in <String>[joint.id, joint.name]) {
    tokens.addAll(_splitTokens(source));
  }
  for (final tag in joint.tags) {
    tokens.addAll(_splitTokens(tag));
  }
  return tokens;
}

Iterable<String> _splitTokens(String text) {
  final spaced = text.replaceAllMapped(
    RegExp(r'([a-z0-9])([A-Z])'),
    (match) => '${match.group(1)} ${match.group(2)}',
  );
  return spaced
      .toLowerCase()
      .split(RegExp(r'[^a-z0-9]+'))
      .where((token) => token.isNotEmpty);
}

List<int> _motionCandidates(
  SkeletonDefinition skeleton,
  ContactDetectionSettings settings,
) {
  int? explicit(String? id, String field) {
    if (id == null) return null;
    final index = skeleton.indexOfId(id);
    if (index == null) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _stage,
          code: 'contacts.unknown_joint',
          severity: DiagnosticSeverity.error,
          message:
              '$field "$id" does not match a joint id in skeleton '
              '"${skeleton.fingerprint}".',
          fieldPath: 'settings.$field',
          remediation: 'Use a runtime joint id from SkeletonDefinition.joints.',
        ),
      ], message: 'Unknown contact motion joint "$id".');
    }
    return index;
  }

  final rootIndex = explicit(settings.rootJointId, 'rootJointId');
  final hipsIndex = explicit(settings.hipsJointId, 'hipsJointId');
  if (rootIndex != null) return <int>[rootIndex];
  if (hipsIndex != null) return <int>[hipsIndex];
  final candidates = <int>{...skeleton.roots};
  for (final joint in skeleton.joints) {
    final tokens = _jointTokens(joint);
    if (tokens.contains('hips') ||
        tokens.contains('hip') ||
        tokens.contains('pelvis') ||
        tokens.contains('root')) {
      candidates.add(joint.index);
    }
  }
  if (candidates.isEmpty) return <int>[0];
  final sorted = candidates.toList()..sort();
  return sorted;
}

// ---------------------------------------------------------------------------
// Sampling and kinematics
// ---------------------------------------------------------------------------

List<double> _sampleTimes(double duration, double rate) {
  if (!duration.isFinite || duration <= 0) return <double>[0];
  final dt = 1.0 / rate;
  final times = <double>[0];
  var i = 1;
  while (true) {
    final t = i * dt;
    if (t >= duration - _timeEpsilon) break;
    times.add(t);
    i++;
  }
  if ((times.last - duration).abs() > _timeEpsilon) times.add(duration);
  return times;
}

Map<int, List<double>> _sampleWorldPositions(
  ClipSampler sampler,
  SkeletonDefinition skeleton,
  List<double> times,
  Set<int> jointIndices,
  double scale,
) {
  final positions = <int, List<double>>{
    for (final joint in jointIndices)
      joint: List<double>.filled(times.length * 3, 0),
  };
  final localPose = PoseBuffer(skeleton);
  final worldPose = PoseBuffer(skeleton);
  // The host drives an in-place clip, but contact authoring still needs
  // the original trajectory. Undo extraction on exactly the affected
  // subtree. Preserved clips may carry an unrelated root track.
  final metadata = sampler.clip.metadata['rootMotion'];
  final track = metadata is Map && metadata['rootTrackSpace'] == 'delta'
      ? sampler.clip.rootTrack
      : null;
  final affected = <int>{};
  if (track != null) {
    for (final joint in jointIndices) {
      for (int j = joint; j >= 0; j = skeleton[j].parent) {
        if (j == track.jointIndex) {
          affected.add(joint);
          break;
        }
      }
    }
  }
  for (var i = 0; i < times.length; i++) {
    sampler.sampleAt(localPose, times[i]);
    localPose.toComponentSpace(worldPose);
    final delta = track == null ? null : sampleRootDelta(track, times[i]);
    final base = i * 3;
    for (final joint in jointIndices) {
      final src = joint * 3;
      final point = delta != null && affected.contains(joint)
          ? applyRigidTranslation(
              delta.translation,
              delta.rotation,
              worldPose.translations.sublist(src, src + 3),
            )
          : null;
      for (var axis = 0; axis < 3; axis++) {
        positions[joint]![base + axis] =
            (point?[axis] ?? worldPose.translations[src + axis]) * scale;
      }
    }
  }
  return positions;
}

void _fillVelocity(
  List<double> positions,
  List<double> times,
  List<double> vx,
  List<double> vy,
  List<double> vz,
) {
  final n = times.length;
  if (n == 0) return;
  if (n == 1) {
    vx[0] = 0;
    vy[0] = 0;
    vz[0] = 0;
    return;
  }
  for (var i = 0; i < n; i++) {
    final int a;
    final int b;
    if (i == 0) {
      a = 0;
      b = 1;
    } else if (i == n - 1) {
      a = n - 2;
      b = n - 1;
    } else {
      a = i - 1;
      b = i + 1;
    }
    final dt = times[b] - times[a];
    if (dt <= 0) {
      vx[i] = 0;
      vy[i] = 0;
      vz[i] = 0;
      continue;
    }
    vx[i] = (positions[b * 3] - positions[a * 3]) / dt;
    vy[i] = (positions[b * 3 + 1] - positions[a * 3 + 1]) / dt;
    vz[i] = (positions[b * 3 + 2] - positions[a * 3 + 2]) / dt;
  }
}

double _horizontalPath(
  List<double> positions,
  List<double> times,
  int startIndex,
  int endIndex,
) {
  if (endIndex <= startIndex) return 0;
  var total = 0.0;
  for (var i = startIndex; i < endIndex; i++) {
    final dx = positions[(i + 1) * 3] - positions[i * 3];
    final dz = positions[(i + 1) * 3 + 2] - positions[i * 3 + 2];
    total += math.sqrt(dx * dx + dz * dz);
  }
  return total;
}

int _indexAtTime(List<double> times, double time) {
  if (times.isEmpty) return 0;
  var best = 0;
  var bestDelta = (times[0] - time).abs();
  for (var i = 1; i < times.length; i++) {
    final delta = (times[i] - time).abs();
    if (delta < bestDelta) {
      bestDelta = delta;
      best = i;
    }
  }
  return best;
}

// ---------------------------------------------------------------------------
// Per-side analysis
// ---------------------------------------------------------------------------

final class _ContactPiece {
  _ContactPiece({
    required this.side,
    required this.window,
    required this.confidence,
    required this.flatTime,
    required this.sampleCount,
  });

  final String side;
  final ContactWindow window;
  final double confidence;
  final double? flatTime;
  final int sampleCount;

  double get startTime => window.startTime;
  double get endTime => window.endTime;
  double get duration => window.endTime - window.startTime;
}

final class _SideAnalysis {
  _SideAnalysis({
    required this.spec,
    required this.pieces,
    required this.active,
    required this.confidence,
    required this.minHeight,
    required this.slidingDurationSeconds,
    required this.slidingMaxHorizontalSpeed,
  });

  factory _SideAnalysis.empty(_SideSpec spec, int sampleCount) => _SideAnalysis(
    spec: spec,
    pieces: const <_ContactPiece>[],
    active: List<bool>.filled(sampleCount, false),
    confidence: List<double>.filled(sampleCount, 0),
    minHeight: List<double>.filled(sampleCount, double.infinity),
    slidingDurationSeconds: 0,
    slidingMaxHorizontalSpeed: 0,
  );

  final _SideSpec spec;
  final List<_ContactPiece> pieces;
  final List<bool> active;
  final List<double> confidence;
  final List<double> minHeight;
  final double slidingDurationSeconds;
  final double slidingMaxHorizontalSpeed;
}

final class _LandmarkTrack {
  _LandmarkTrack({
    required this.height,
    required this.horizontalSpeed,
    required this.verticalSpeed,
  });

  final List<double> height;
  final List<double> horizontalSpeed;
  final List<double> verticalSpeed;
}

_SideAnalysis _analyzeSide({
  required _SideSpec spec,
  required Map<int, List<double>> positions,
  required List<double> times,
  required double groundHeight,
  required ContactDetectionSettings settings,
}) {
  final soleIndices = spec.soleIndices;
  final n = times.length;
  final tracks = <_LandmarkTrack>[];
  for (final joint in soleIndices) {
    final pos = positions[joint]!;
    final vx = List<double>.filled(n, 0);
    final vy = List<double>.filled(n, 0);
    final vz = List<double>.filled(n, 0);
    _fillVelocity(pos, times, vx, vy, vz);
    final height = List<double>.filled(n, 0);
    final horizontalSpeed = List<double>.filled(n, 0);
    final verticalSpeed = List<double>.filled(n, 0);
    for (var i = 0; i < n; i++) {
      height[i] = pos[i * 3 + 1] - groundHeight;
      horizontalSpeed[i] = math.sqrt(vx[i] * vx[i] + vz[i] * vz[i]);
      verticalSpeed[i] = vy[i].abs();
    }
    tracks.add(
      _LandmarkTrack(
        height: height,
        horizontalSpeed: horizontalSpeed,
        verticalSpeed: verticalSpeed,
      ),
    );
  }

  final landmarkActive = List<List<bool>>.generate(
    tracks.length,
    (_) => List<bool>.filled(n, false),
  );
  final landmarkScore = List<List<double>>.generate(
    tracks.length,
    (_) => List<double>.filled(n, 0),
  );
  final heightThreshold = settings.footHeightThresholdMetres;
  final releaseHeight = heightThreshold + settings.hysteresis;
  final hSpeedThreshold = settings.horizontalSpeedThreshold;
  final vSpeedThreshold = settings.verticalSpeedThreshold;

  for (var l = 0; l < tracks.length; l++) {
    final track = tracks[l];
    var active = false;
    for (var i = 0; i < n; i++) {
      final h = track.height[i];
      final hs = track.horizontalSpeed[i];
      final vs = track.verticalSpeed[i];
      if (!active) {
        active =
            h <= heightThreshold &&
            hs <= hSpeedThreshold &&
            vs <= vSpeedThreshold;
      } else {
        active =
            !(h > releaseHeight ||
                hs > hSpeedThreshold ||
                vs > vSpeedThreshold);
      }
      landmarkActive[l][i] = active;
      if (active) {
        final heightRatio = heightThreshold > 0
            ? (h / heightThreshold).clamp(0.0, 1.0)
            : (h > 0 ? 1.0 : 0.0);
        final speedRatio = math.max(
          (hs / hSpeedThreshold).clamp(0.0, 1.0),
          (vs / vSpeedThreshold).clamp(0.0, 1.0),
        );
        landmarkScore[l][i] = (1.0 - math.max(heightRatio, speedRatio)).clamp(
          0.0,
          1.0,
        );
      }
    }
  }

  final active = List<bool>.filled(n, false);
  final confidence = List<double>.filled(n, 0);
  final flat = List<bool>.filled(n, false);
  final minHeight = List<double>.filled(n, double.infinity);
  final slidingSample = List<bool>.filled(n, false);
  var slidingMaxSpeed = 0.0;

  for (var i = 0; i < n; i++) {
    var sideActive = false;
    var bestScore = 0.0;
    var lowestHeight = double.infinity;
    var lowestIndex = 0;
    var allLow = true;
    for (var l = 0; l < tracks.length; l++) {
      final track = tracks[l];
      if (track.height[i] < lowestHeight) {
        lowestHeight = track.height[i];
        lowestIndex = l;
      }
      if (track.height[i] > heightThreshold) allLow = false;
      if (landmarkActive[l][i]) {
        sideActive = true;
        if (landmarkScore[l][i] > bestScore) bestScore = landmarkScore[l][i];
      }
    }
    active[i] = sideActive;
    confidence[i] = bestScore;
    minHeight[i] = lowestHeight;
    flat[i] = tracks.length == 1 ? sideActive : (sideActive && allLow);

    if (!sideActive && tracks.isNotEmpty) {
      final lowEnough = lowestHeight <= releaseHeight;
      final fastHorizontal =
          tracks[lowestIndex].horizontalSpeed[i] > hSpeedThreshold;
      final slowVertical =
          tracks[lowestIndex].verticalSpeed[i] <= vSpeedThreshold;
      if (lowEnough && fastHorizontal && slowVertical) {
        slidingSample[i] = true;
        if (tracks[lowestIndex].horizontalSpeed[i] > slidingMaxSpeed) {
          slidingMaxSpeed = tracks[lowestIndex].horizontalSpeed[i];
        }
      }
    }
  }
  var slidingDuration = 0.0;
  for (var i = 0; i < n - 1; i++) {
    if (slidingSample[i] || slidingSample[i + 1]) {
      slidingDuration += times[i + 1] - times[i];
    }
  }

  final pieces = _buildPieces(
    side: spec.side,
    active: active,
    confidence: confidence,
    flat: flat,
    times: times,
    settings: settings,
  );
  return _SideAnalysis(
    spec: spec,
    pieces: pieces,
    active: active,
    confidence: confidence,
    minHeight: minHeight,
    slidingDurationSeconds: slidingDuration,
    slidingMaxHorizontalSpeed: slidingMaxSpeed,
  );
}

final class _RawRun {
  _RawRun({
    required this.startTime,
    required this.endTime,
    required this.confidence,
    required this.flatTime,
    required this.sampleCount,
  });

  final double startTime;
  final double endTime;
  final double confidence;
  final double? flatTime;
  final int sampleCount;

  _RawRun merge(_RawRun next) {
    final totalSamples = sampleCount + next.sampleCount;
    final weighted = totalSamples == 0
        ? (confidence + next.confidence) / 2
        : (confidence * sampleCount + next.confidence * next.sampleCount) /
              totalSamples;
    return _RawRun(
      startTime: startTime,
      endTime: next.endTime,
      confidence: weighted,
      flatTime: flatTime ?? next.flatTime,
      sampleCount: totalSamples,
    );
  }
}

List<_ContactPiece> _buildPieces({
  required String side,
  required List<bool> active,
  required List<double> confidence,
  required List<bool> flat,
  required List<double> times,
  required ContactDetectionSettings settings,
}) {
  final runs = <_RawRun>[];
  final n = times.length;
  var i = 0;
  while (i < n) {
    if (!active[i]) {
      i++;
      continue;
    }
    final start = i;
    while (i + 1 < n && active[i + 1]) {
      i++;
    }
    final end = i;
    var sum = 0.0;
    double? flatTime;
    for (var k = start; k <= end; k++) {
      sum += confidence[k];
      if (flatTime == null && flat[k]) flatTime = times[k];
    }
    final count = end - start + 1;
    runs.add(
      _RawRun(
        startTime: times[start],
        endTime: times[end],
        confidence: sum / count,
        flatTime: flatTime,
        sampleCount: count,
      ),
    );
    i++;
  }

  final merged = <_RawRun>[];
  for (final run in runs) {
    if (merged.isNotEmpty &&
        run.startTime - merged.last.endTime <=
            settings.mergeGapSeconds + _timeEpsilon) {
      final previous = merged.removeLast();
      merged.add(previous.merge(run));
    } else {
      merged.add(run);
    }
  }

  final pieces = <_ContactPiece>[];
  for (final run in merged) {
    final duration = run.endTime - run.startTime;
    if (duration < settings.minContactDurationSeconds - _timeEpsilon) {
      continue;
    }
    final index = pieces.length;
    pieces.add(
      _ContactPiece(
        side: side,
        window: ContactWindow(
          id: 'contact.$side.$index',
          side: side,
          startTime: run.startTime,
          endTime: run.endTime,
          loaded: true,
        ),
        confidence: run.confidence.clamp(0.0, 1.0).toDouble(),
        flatTime: run.flatTime,
        sampleCount: run.sampleCount,
      ),
    );
  }
  return pieces;
}

// ---------------------------------------------------------------------------
// Classification, events and cycles
// ---------------------------------------------------------------------------

bool _areSynchronized(
  List<_ContactPiece> left,
  List<_ContactPiece> right,
  double tolerance,
) {
  bool nearestWithin(Iterable<double> starts, List<double> other) {
    for (final start in starts) {
      var nearest = double.infinity;
      for (final candidate in other) {
        final delta = (start - candidate).abs();
        if (delta < nearest) nearest = delta;
      }
      if (nearest > tolerance + _timeEpsilon) return false;
    }
    return true;
  }

  final leftStarts = left.map((p) => p.startTime).toList();
  final rightStarts = right.map((p) => p.startTime).toList();
  return nearestWithin(leftStarts, rightStarts) &&
      nearestWithin(rightStarts, leftStarts);
}

final class _ContactEvent {
  _ContactEvent({
    required this.side,
    required this.onsetTime,
    required this.endTimeInClip,
    required this.wrappedEndTime,
    required this.confidence,
    required this.flatTime,
    required this.windowIds,
    required this.crossZero,
    required this.eventIndex,
  });

  final String side;
  final double onsetTime;
  final double endTimeInClip;
  final double? wrappedEndTime;
  final double confidence;
  final double? flatTime;
  final List<String> windowIds;
  final bool crossZero;
  final int eventIndex;
}

final class _SideEvents {
  _SideEvents({
    required this.side,
    required this.events,
    required this.crossZeroEntries,
  });

  factory _SideEvents.empty(String side) => _SideEvents(
    side: side,
    events: const <_ContactEvent>[],
    crossZeroEntries: const <Map<String, Object?>>[],
  );

  final String side;
  final List<_ContactEvent> events;
  final List<Map<String, Object?>> crossZeroEntries;
}

_SideEvents _buildEvents(
  List<_ContactPiece> pieces, {
  required double duration,
  required String side,
}) {
  final crossZeroEntries = <Map<String, Object?>>[];
  final rawEvents =
      <
        ({
          double onsetTime,
          double endTimeInClip,
          double? wrappedEndTime,
          double confidence,
          double? flatTime,
          List<String> windowIds,
          bool crossZero,
        })
      >[];

  if (pieces.isEmpty) {
    return _SideEvents(
      side: side,
      events: const <_ContactEvent>[],
      crossZeroEntries: const <Map<String, Object?>>[],
    );
  }

  final wraps =
      duration > 0 &&
      pieces.length >= 2 &&
      pieces.first.startTime <= _timeEpsilon &&
      pieces.last.endTime >= duration - _timeEpsilon;
  final startIndex = wraps ? 1 : 0;
  final endIndex = wraps ? pieces.length - 1 : pieces.length;
  for (var i = startIndex; i < endIndex; i++) {
    final piece = pieces[i];
    rawEvents.add((
      onsetTime: piece.startTime,
      endTimeInClip: piece.endTime,
      wrappedEndTime: null,
      confidence: piece.confidence,
      flatTime: piece.flatTime,
      windowIds: <String>[piece.window.id],
      crossZero: false,
    ));
  }
  if (wraps) {
    final first = pieces.first;
    final last = pieces.last;
    final lastDuration = last.endTime - last.startTime;
    final firstDuration = first.endTime - first.startTime;
    final totalDuration = lastDuration + firstDuration;
    final confidence = totalDuration > 0
        ? (last.confidence * lastDuration + first.confidence * firstDuration) /
              totalDuration
        : (last.confidence + first.confidence) / 2;
    final wrappedEnd = duration + first.endTime;
    rawEvents.add((
      onsetTime: last.startTime,
      endTimeInClip: first.endTime,
      wrappedEndTime: wrappedEnd,
      confidence: confidence.clamp(0.0, 1.0).toDouble(),
      flatTime: last.flatTime ?? first.flatTime,
      windowIds: <String>[last.window.id, first.window.id],
      crossZero: true,
    ));
    crossZeroEntries.add(<String, Object?>{
      'side': side,
      'startTime': last.startTime,
      'endTime': first.endTime,
      'wrappedEndTime': wrappedEnd,
      'durationSeconds': totalDuration,
      'windowIds': <String>[last.window.id, first.window.id],
    });
  }

  rawEvents.sort((a, b) {
    final byOnset = a.onsetTime.compareTo(b.onsetTime);
    if (byOnset != 0) return byOnset;
    return a.endTimeInClip.compareTo(b.endTimeInClip);
  });
  final events = <_ContactEvent>[];
  for (var i = 0; i < rawEvents.length; i++) {
    final raw = rawEvents[i];
    events.add(
      _ContactEvent(
        side: side,
        onsetTime: raw.onsetTime,
        endTimeInClip: raw.endTimeInClip,
        wrappedEndTime: raw.wrappedEndTime,
        confidence: raw.confidence,
        flatTime: raw.flatTime,
        windowIds: raw.windowIds,
        crossZero: raw.crossZero,
        eventIndex: i,
      ),
    );
  }
  return _SideEvents(
    side: side,
    events: events,
    crossZeroEntries: crossZeroEntries,
  );
}

final class _AerialRun {
  _AerialRun({
    required this.startTime,
    required this.endTime,
    required this.confidence,
  });

  final double startTime;
  final double endTime;
  final double confidence;
}

List<_AerialRun> _aerialRuns(
  _SideAnalysis left,
  _SideAnalysis right,
  List<double> times,
  double duration,
  ContactDetectionSettings settings,
) {
  final n = times.length;
  final threshold = settings.footHeightThresholdMetres;
  final aerial = List<bool>.filled(n, false);
  final score = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    final leftHeight = left.minHeight[i];
    final rightHeight = right.minHeight[i];
    final lowest = math.min(leftHeight, rightHeight);
    if (lowest.isFinite && leftHeight > threshold && rightHeight > threshold) {
      aerial[i] = true;
      final clearance = lowest - threshold;
      score[i] = threshold > 0 ? (clearance / threshold).clamp(0.0, 1.0) : 1.0;
    }
  }
  final runs = <_AerialRun>[];
  var i = 0;
  while (i < n) {
    if (!aerial[i]) {
      i++;
      continue;
    }
    final start = i;
    while (i + 1 < n && aerial[i + 1]) {
      i++;
    }
    final end = i;
    var sum = 0.0;
    for (var k = start; k <= end; k++) {
      sum += score[k];
    }
    final startTime = times[start];
    final endTime = times[end];
    if (endTime - startTime >=
            settings.minContactDurationSeconds - _timeEpsilon &&
        endTime > startTime) {
      runs.add(
        _AerialRun(
          startTime: startTime,
          endTime: endTime,
          confidence: (sum / (end - start + 1)).clamp(0.0, 1.0).toDouble(),
        ),
      );
    }
    i++;
  }
  // Clip flight end at duration if the last run reaches the final sample.
  if (runs.isNotEmpty &&
      runs.last.endTime >= duration - _timeEpsilon &&
      runs.last.endTime < duration) {
    final last = runs.removeLast();
    runs.add(
      _AerialRun(
        startTime: last.startTime,
        endTime: duration,
        confidence: last.confidence,
      ),
    );
  }
  // Merge tiny gaps separated by <= mergeGapSeconds.
  final merged = <_AerialRun>[];
  for (final run in runs) {
    if (merged.isNotEmpty &&
        run.startTime - merged.last.endTime <=
            settings.mergeGapSeconds + _timeEpsilon) {
      final previous = merged.removeLast();
      final total =
          (previous.endTime - previous.startTime) +
          (run.endTime - run.startTime);
      final confidence = total > 0
          ? (previous.confidence * (previous.endTime - previous.startTime) +
                    run.confidence * (run.endTime - run.startTime)) /
                total
          : (previous.confidence + run.confidence) / 2;
      merged.add(
        _AerialRun(
          startTime: previous.startTime,
          endTime: run.endTime,
          confidence: confidence.clamp(0.0, 1.0).toDouble(),
        ),
      );
    } else {
      merged.add(run);
    }
  }
  return merged;
}

final class _Overlap {
  _Overlap({
    required this.startTime,
    required this.endTime,
    required this.confidence,
  });

  final double startTime;
  final double endTime;
  final double confidence;
}

List<_Overlap> _overlapIntervals(
  List<_ContactPiece> left,
  List<_ContactPiece> right,
) {
  final overlaps = <_Overlap>[];
  var i = 0;
  var j = 0;
  while (i < left.length && j < right.length) {
    final a = left[i];
    final b = right[j];
    final start = math.max(a.startTime, b.startTime);
    final end = math.min(a.endTime, b.endTime);
    if (end > start + _timeEpsilon) {
      overlaps.add(
        _Overlap(
          startTime: start,
          endTime: end,
          confidence: ((a.confidence + b.confidence) / 2)
              .clamp(0.0, 1.0)
              .toDouble(),
        ),
      );
    }
    if (a.endTime < b.endTime - _timeEpsilon) {
      i++;
    } else if (b.endTime < a.endTime - _timeEpsilon) {
      j++;
    } else {
      i++;
      j++;
    }
  }
  overlaps.sort((a, b) => a.startTime.compareTo(b.startTime));
  return overlaps;
}

/// Events used for cycles and stride: a contact already loaded at frame zero
/// is a partial phase unless it is the only onset evidence on that side, so
/// internal matching contacts are preferred when at least two exist.
List<_ContactEvent> _cycleEvents(_SideEvents sideEvents) {
  final events = sideEvents.events;
  final internal = events
      .where((event) => event.onsetTime > _timeEpsilon)
      .toList();
  return internal.length >= 2 ? internal : events;
}

void _collectCycles(
  _SideEvents sideEvents,
  List<double> cycleLengths,
  List<Map<String, Object?>> entries,
) {
  final events = _cycleEvents(sideEvents);
  for (var i = 1; i < events.length; i++) {
    final delta = events[i].onsetTime - events[i - 1].onsetTime;
    if (delta > _timeEpsilon) {
      cycleLengths.add(delta);
      entries.add(<String, Object?>{
        'side': sideEvents.side,
        'startTime': events[i - 1].onsetTime,
        'endTime': events[i].onsetTime,
        'cycleLengthSeconds': delta,
      });
    }
  }
}

double? _measureStride(
  _SideEvents left,
  _SideEvents right,
  List<double> times,
  List<double> motionPositions,
) {
  final strides = <double>[];
  for (final side in <_SideEvents>[left, right]) {
    final events = _cycleEvents(side);
    for (var i = 1; i < events.length; i++) {
      final t0 = events[i - 1].onsetTime;
      final t1 = events[i].onsetTime;
      if (t1 - t0 <= _timeEpsilon) continue;
      final i0 = _indexAtTime(times, t0);
      final i1 = _indexAtTime(times, t1);
      if (i1 > i0) {
        strides.add(_horizontalPath(motionPositions, times, i0, i1));
      }
    }
  }
  if (strides.isEmpty) return null;
  return strides.reduce((a, b) => a + b) / strides.length;
}

List<Map<String, Object?>> _cycleStrideEntries(
  _SideEvents left,
  _SideEvents right,
  List<double> times,
  List<double> motionPositions,
  double? measured,
) {
  final entries = <Map<String, Object?>>[];
  for (final side in <_SideEvents>[left, right]) {
    final events = _cycleEvents(side);
    for (var i = 1; i < events.length; i++) {
      final t0 = events[i - 1].onsetTime;
      final t1 = events[i].onsetTime;
      if (t1 - t0 <= _timeEpsilon) continue;
      final i0 = _indexAtTime(times, t0);
      final i1 = _indexAtTime(times, t1);
      final stride = i1 > i0
          ? _horizontalPath(motionPositions, times, i0, i1)
          : 0.0;
      final dx = motionPositions[i1 * 3] - motionPositions[i0 * 3];
      final dz = motionPositions[i1 * 3 + 2] - motionPositions[i0 * 3 + 2];
      final chord = math.sqrt(dx * dx + dz * dz);
      entries.add(<String, Object?>{
        'side': side.side,
        'startTime': t0,
        'endTime': t1,
        'durationSeconds': t1 - t0,
        'strideMetres': measured == null ? null : stride,
        'chordMetres': chord,
      });
    }
  }
  return entries;
}

double _unionDuration(List<ContactWindow> windows) {
  final intervals =
      windows
          .where((w) => w.loaded)
          .map((w) => (start: w.startTime, end: w.endTime))
          .toList()
        ..sort((a, b) => a.start.compareTo(b.start));
  if (intervals.isEmpty) return 0;
  var total = 0.0;
  var currentStart = intervals.first.start;
  var currentEnd = intervals.first.end;
  for (var i = 1; i < intervals.length; i++) {
    final next = intervals[i];
    if (next.start <= currentEnd + _timeEpsilon) {
      if (next.end > currentEnd) currentEnd = next.end;
    } else {
      total += currentEnd - currentStart;
      currentStart = next.start;
      currentEnd = next.end;
    }
  }
  total += currentEnd - currentStart;
  return total;
}

double _windowConfidence(
  ContactWindow window,
  List<_ContactPiece> pieces,
  bool overridden,
) {
  if (overridden) return 1.0;
  for (final piece in pieces) {
    if (piece.window.id == window.id) return piece.confidence;
  }
  return 1.0;
}

// ---------------------------------------------------------------------------
// Override handling
// ---------------------------------------------------------------------------

final class _PriorOverride {
  const _PriorOverride({
    required this.applied,
    required this.markersReplaced,
    required this.contactWindowsReplaced,
    required this.markers,
    required this.contactWindows,
    required this.strideMetres,
    required this.metadata,
  });

  factory _PriorOverride.read(MotionClip clip) {
    final contacts = clip.metadata['contacts'];
    if (contacts is! Map) {
      return const _PriorOverride(
        applied: false,
        markersReplaced: false,
        contactWindowsReplaced: false,
        markers: null,
        contactWindows: null,
        strideMetres: null,
        metadata: <String, Object?>{},
      );
    }
    final override = contacts['override'];
    if (override is! Map) {
      return const _PriorOverride(
        applied: false,
        markersReplaced: false,
        contactWindowsReplaced: false,
        markers: null,
        contactWindows: null,
        strideMetres: null,
        metadata: <String, Object?>{},
      );
    }
    final applied = override['applied'] == true;
    final markersReplaced = override['markersReplaced'] == true;
    final windowsReplaced = override['contactWindowsReplaced'] == true;
    final strideValue = override['strideMetres'];
    final double? stride = strideValue is num && strideValue.isFinite
        ? strideValue.toDouble()
        : null;
    final rawMetadata = override['metadata'];
    final metadata = rawMetadata is Map
        ? rawMetadata.map((key, value) => MapEntry(key.toString(), value))
        : const <String, Object?>{};
    List<MotionMarker>? markers;
    if (markersReplaced) {
      final preserved = clip.markers
          .where(
            (m) =>
                m.metadata[markerProvenanceKey] == markerProvenanceOverride ||
                m.metadata[markerProvenanceKey] == markerProvenanceAuthored ||
                m.metadata[markerProvenanceKey] == null,
          )
          .toList();
      markers = preserved.isEmpty ? clip.markers : preserved;
    }
    return _PriorOverride(
      applied: applied,
      markersReplaced: markersReplaced,
      contactWindowsReplaced: windowsReplaced,
      markers: markers,
      contactWindows: windowsReplaced ? clip.contactWindows : null,
      strideMetres: stride,
      metadata: metadata,
    );
  }

  final bool applied;
  final bool markersReplaced;
  final bool contactWindowsReplaced;
  final List<MotionMarker>? markers;
  final List<ContactWindow>? contactWindows;
  final double? strideMetres;
  final Map<String, Object?> metadata;
}

List<MotionMarker> _normalizeOverrideMarkers(
  List<MotionMarker> markers, {
  required double duration,
  required bool explicit,
}) {
  final normalized = <MotionMarker>[];
  for (final marker in markers) {
    var copy = marker;
    if (explicit || copy.metadata[markerProvenanceKey] == null) {
      copy = withMarkerMetadata(copy, <String, Object?>{
        markerProvenanceKey: explicit
            ? markerProvenanceOverride
            : (copy.metadata[markerProvenanceKey] ?? markerProvenanceOverride),
      });
    }
    if (!copy.metadata.containsKey(markerNormalizedTimeKey)) {
      copy = withNormalizedMarkerTime(copy, duration);
    }
    normalized.add(copy);
  }
  return sortMarkers(normalized);
}

MotionMarker _ensureMarkerMetadata(MotionMarker marker, double duration) {
  var copy = marker;
  if (!copy.metadata.containsKey(markerNormalizedTimeKey)) {
    copy = withNormalizedMarkerTime(copy, duration);
  }
  return copy;
}

Map<String, Object?> _buildOverrideInfo({
  required bool applied,
  required bool markersReplaced,
  required bool windowsReplaced,
  required bool strideReplaced,
  required List<MotionMarker> baselineMarkers,
  required List<MotionMarker> finalMarkers,
  required List<ContactWindow> baselineWindows,
  required List<ContactWindow> finalWindows,
  required double? baselineStride,
  required double? finalStride,
  required Map<String, Object?> overrideMetadata,
  required bool priorApplied,
}) {
  final baselineById = <String, MotionMarker>{
    for (final marker in baselineMarkers) marker.id: marker,
  };
  final finalById = <String, MotionMarker>{
    for (final marker in finalMarkers) marker.id: marker,
  };
  final added = <String>[
    for (final marker in finalMarkers)
      if (!baselineById.containsKey(marker.id)) marker.id,
  ];
  final removed = <String>[
    for (final marker in baselineMarkers)
      if (!finalById.containsKey(marker.id)) marker.id,
  ];
  final changed = <String, Map<String, Object?>>{};
  for (final marker in finalMarkers) {
    final before = baselineById[marker.id];
    if (before == null) continue;
    final timeDelta = marker.time - before.time;
    final sideChanged = marker.side != before.side;
    final boneChanged = marker.bone != before.bone;
    final confidenceChanged = marker.confidence != before.confidence;
    if (timeDelta.abs() > _timeEpsilon ||
        sideChanged ||
        boneChanged ||
        confidenceChanged) {
      changed[marker.id] = <String, Object?>{
        'timeBefore': before.time,
        'timeAfter': marker.time,
        'timeDeltaSeconds': timeDelta,
        'sideBefore': before.side,
        'sideAfter': marker.side,
        'boneBefore': before.bone,
        'boneAfter': marker.bone,
        'confidenceBefore': before.confidence,
        'confidenceAfter': marker.confidence,
      };
    }
  }
  final baselineWindowIds = <String>[
    for (final window in baselineWindows) window.id,
  ];
  final finalWindowIds = <String>[for (final window in finalWindows) window.id];
  final finalWindowById = <String, ContactWindow>{
    for (final window in finalWindows) window.id: window,
  };
  final windowChanges = <Map<String, Object?>>[];
  for (final window in baselineWindows) {
    final after = finalWindowById[window.id];
    if (after == null) {
      windowChanges.add(<String, Object?>{
        'id': window.id,
        'change': 'removed',
        'startBefore': window.startTime,
        'endBefore': window.endTime,
        'loadedBefore': window.loaded,
      });
      continue;
    }
    if ((after.startTime - window.startTime).abs() > _timeEpsilon ||
        (after.endTime - window.endTime).abs() > _timeEpsilon ||
        after.loaded != window.loaded ||
        after.side != window.side) {
      windowChanges.add(<String, Object?>{
        'id': window.id,
        'change': 'changed',
        'startBefore': window.startTime,
        'startAfter': after.startTime,
        'endBefore': window.endTime,
        'endAfter': after.endTime,
        'loadedBefore': window.loaded,
        'loadedAfter': after.loaded,
        'sideBefore': window.side,
        'sideAfter': after.side,
      });
    }
  }
  final baselineWindowIdSet = baselineWindowIds.toSet();
  final addedWindowIds = <String>[
    for (final id in finalWindowIds)
      if (!baselineWindowIdSet.contains(id)) id,
  ];
  for (final id in addedWindowIds) {
    final window = finalWindowById[id]!;
    windowChanges.add(<String, Object?>{
      'id': id,
      'change': 'added',
      'startAfter': window.startTime,
      'endAfter': window.endTime,
      'loadedAfter': window.loaded,
    });
  }
  return <String, Object?>{
    'applied': applied,
    'persisted': priorApplied,
    'markersReplaced': markersReplaced,
    'contactWindowsReplaced': windowsReplaced,
    'strideReplaced': strideReplaced,
    'markerIdsBefore': <String>[
      for (final marker in baselineMarkers) marker.id,
    ],
    'markerIdsAfter': <String>[for (final marker in finalMarkers) marker.id],
    'markersAdded': added,
    'markersRemoved': removed,
    'markersChanged': changed,
    'contactWindowIdsBefore': baselineWindowIds,
    'contactWindowIdsAfter': finalWindowIds,
    'contactWindowChanges': windowChanges,
    'strideBeforeMetres': baselineStride,
    'strideAfterMetres': finalStride,
    'strideMetres': strideReplaced ? finalStride : null,
    'metadata': Map<String, Object?>.unmodifiable(overrideMetadata),
  };
}
