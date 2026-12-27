/// Trimming, contact-marker rephasing and loop seam repair for runtime clips.
///
/// All operations consume and produce immutable [MotionClip] instances and do
/// not mutate the input clip. Time is seconds; runtime basis is right-handed
/// `+Y` up, `-Z` forward, `+X` right.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../animation/motion_clip.dart';
import '../animation/pose_buffer.dart';
import '../animation/pose_math.dart';
import '../core/diagnostics.dart';
import '../skeleton/skeleton_definition.dart';
import 'root_motion.dart';
import 'root_motion_support.dart';

const String _stage = 'import';
const double _timeEpsilon = 1e-12;

/// Time/frame trimming specification applied by [MotionClipTrimmer.trim] and
/// optionally by [LoopSeamRepairer.repair].
final class TrimOptions {
  const TrimOptions({
    this.startSeconds,
    this.endSeconds,
    this.startFrame,
    this.endFrame,
    this.sourceFps,
    this.sourceFrameInclusiveEnd = true,
  });

  final double? startSeconds;
  final double? endSeconds;
  final int? startFrame;
  final int? endFrame;
  final double? sourceFps;

  /// When true (default), [endFrame] is the last included source frame and
  /// maps to `endFrame / fps`. When false, [endFrame] is exclusive and the
  /// last included frame is `endFrame - 1`.
  final bool sourceFrameInclusiveEnd;

  /// Whether any bound was supplied.
  bool get isActive =>
      startSeconds != null ||
      endSeconds != null ||
      startFrame != null ||
      endFrame != null;
}

/// Options for [LoopSeamRepairer.repair].
final class LoopRepairOptions {
  const LoopRepairOptions({
    this.loop = true,
    this.windowSeconds = 0.1,
    this.maxSeamPositionError = 0.001,
    this.maxSeamRotationDegrees = 0.25,
    this.maxVelocitySpikeFactor = 2.0,
    this.rejectUnrepaired = true,
    this.trim = const TrimOptions(),
    this.maxCorrectablePositionError = 0.05,
    this.maxCorrectableRotationDegrees = 5.0,
  });

  final bool loop;
  final double windowSeconds;
  final double maxSeamPositionError;
  final double maxSeamRotationDegrees;
  final double maxVelocitySpikeFactor;
  final bool rejectUnrepaired;
  final TrimOptions trim;

  /// Largest position seam discontinuity treated as a small repairable error.
  /// Larger cycles are rejected as unsuitable instead of being flattened into
  /// loops.
  final double maxCorrectablePositionError;

  /// Largest rotation seam discontinuity treated as a small repairable error.
  final double maxCorrectableRotationDegrees;
}

/// Result of [LoopSeamRepairer.repair].
final class LoopRepairResult {
  const LoopRepairResult({
    required this.clip,
    required this.repaired,
    required this.seamPositionError,
    required this.seamRotationDegrees,
    this.diagnostics = const <Diagnostic>[],
    this.metadata = const <String, Object?>{},
  });

  final MotionClip clip;
  final bool repaired;
  final double seamPositionError;
  final double seamRotationDegrees;
  final List<Diagnostic> diagnostics;
  final Map<String, Object?> metadata;
}

/// Trims and rephases runtime motion clips while preserving events, curves,
/// contact windows and root delta trajectories.
final class MotionClipTrimmer {
  /// Trims [clip] to a time range specified in seconds or source frames.
  ///
  /// Boundary samples are evaluated exactly from the original clip even when
  /// no key exists at the boundary. Events, curves, contact windows and the
  /// root delta trajectory are preserved and shifted relative to the new
  /// start. Throws [SceneLocomotionException] for ambiguous, missing or
  /// out-of-range trim specifications.
  static MotionClip trim({
    required MotionClip clip,
    required TrimOptions options,
    SkeletonDefinition? skeleton,
  }) {
    validateMotionClip(clip, skeleton: skeleton);
    final range = _resolveTrimRange(clip, options);
    final start = range.start;
    final end = range.end;
    final outDuration = end - start;

    final oldRootTrack = clip.rootTrack;
    ({List<double> translation, List<double> rotation})? oldStartDelta;
    if (oldRootTrack != null) {
      final sampled = _sampleRootTrack(oldRootTrack, start);
      oldStartDelta = (
        translation: sampled.translation,
        rotation: sampled.rotation,
      );
    }

    final newTracks = <MotionTrack>[
      for (final track in clip.tracks)
        _trimTrack(track, start, end, outDuration),
    ];
    final newCurves = <ScalarCurve>[
      for (final curve in clip.curves)
        _trimCurve(curve, start, end, outDuration),
    ];
    final newMarkers = <MotionMarker>[
      for (final marker in clip.markers)
        if (marker.time >= start - _timeEpsilon &&
            marker.time <= end + _timeEpsilon)
          MotionMarker(
            id: marker.id,
            time: _clampUnit(marker.time - start, outDuration),
            bone: marker.bone,
            side: marker.side,
            confidence: marker.confidence,
            metadata: marker.metadata,
          ),
    ];
    final newContactWindows = <ContactWindow>[];
    for (final window in clip.contactWindows) {
      if (window.endTime < start - _timeEpsilon ||
          window.startTime > end + _timeEpsilon) {
        continue;
      }
      final clippedStart = math.max(window.startTime, start);
      final clippedEnd = math.min(window.endTime, end);
      if (clippedEnd < clippedStart - _timeEpsilon) continue;
      final shiftedStart = _clampUnit(clippedStart - start, outDuration);
      final shiftedEnd = _clampUnit(clippedEnd - start, outDuration);
      newContactWindows.add(
        ContactWindow(
          id: window.id,
          side: window.side,
          startTime: shiftedStart,
          endTime: shiftedEnd < shiftedStart ? shiftedStart : shiftedEnd,
          loaded: window.loaded,
        ),
      );
    }
    final RootMotionTrack? newRootTrack = oldRootTrack == null
        ? null
        : _trimRootTrack(oldRootTrack, start, end, outDuration);

    final trimInfo = <String, Object?>{
      'startSeconds': start,
      'endSeconds': end,
      'duration': outDuration,
      'startFrame': options.startFrame,
      'endFrame': options.endFrame,
      'sourceFps': options.sourceFps,
      'sourceFrameInclusiveEnd': options.sourceFrameInclusiveEnd,
      'originalDuration': clip.duration,
    };
    final metadata = Map<String, Object?>.from(clip.metadata);
    metadata['trim'] = Map<String, Object?>.unmodifiable(trimInfo);
    if (oldRootTrack != null && newRootTrack != null) {
      final previousRootMotion = clip.metadata['rootMotion'];
      if (previousRootMotion is Map) {
        final updated = Map<String, Object?>.from(previousRootMotion);
        final last = newRootTrack.translations.length - 3;
        updated['cycleDisplacement'] = List<double>.unmodifiable(<double>[
          newRootTrack.translations[last] - newRootTrack.translations[0],
          newRootTrack.translations[last + 1] - newRootTrack.translations[1],
          newRootTrack.translations[last + 2] - newRootTrack.translations[2],
        ]);
        final fullRange =
            start.abs() <= _timeEpsilon &&
            (end - clip.duration).abs() <= _timeEpsilon;
        if (!fullRange) {
          final lastRotation = <double>[
            newRootTrack.rotations[newRootTrack.rotations.length - 4],
            newRootTrack.rotations[newRootTrack.rotations.length - 3],
            newRootTrack.rotations[newRootTrack.rotations.length - 2],
            newRootTrack.rotations[newRootTrack.rotations.length - 1],
          ];
          updated['unwrappedYaw'] = yawFromRotationQuaternion(lastRotation);
        }
        final rootIndex = _resolveMetadataRootIndex(
          updated,
          newRootTrack.jointIndex,
          skeleton,
        );
        if (rootIndex != null) {
          _updateStartTransform(
            updated,
            newClipBuilder: (time) => _jointWorldAt(
              clipId: clip.id,
              skeleton: skeleton!,
              rootIndex: rootIndex,
              tracks: newTracks,
              curves: newCurves,
              markers: newMarkers,
              contactWindows: newContactWindows,
              rootTrack: newRootTrack,
              metadata: metadata,
              time: time,
            ),
            oldStartDelta: oldStartDelta,
          );
        }
        metadata['rootMotion'] = Map<String, Object?>.unmodifiable(updated);
      }
    } else if (skeleton != null) {
      final previousRootMotion = clip.metadata['rootMotion'];
      if (previousRootMotion is Map) {
        final updated = Map<String, Object?>.from(previousRootMotion);
        final rootIndex = _resolveMetadataRootIndex(updated, null, skeleton);
        if (rootIndex != null) {
          _updateStartTransform(
            updated,
            newClipBuilder: (time) => _jointWorldAt(
              clipId: clip.id,
              skeleton: skeleton,
              rootIndex: rootIndex,
              tracks: newTracks,
              curves: newCurves,
              markers: newMarkers,
              contactWindows: newContactWindows,
              rootTrack: newRootTrack,
              metadata: metadata,
              time: time,
            ),
            oldStartDelta: null,
          );
        }
        metadata['rootMotion'] = Map<String, Object?>.unmodifiable(updated);
      }
    }

    final result = MotionClip(
      id: clip.id,
      skeletonFingerprint: clip.skeletonFingerprint,
      duration: outDuration,
      tracks: List<MotionTrack>.unmodifiable(newTracks),
      curves: List<ScalarCurve>.unmodifiable(newCurves),
      markers: List<MotionMarker>.unmodifiable(newMarkers),
      contactWindows: List<ContactWindow>.unmodifiable(newContactWindows),
      rootTrack: newRootTrack,
      metadata: Map<String, Object?>.unmodifiable(metadata),
    );
    validateMotionClip(result, skeleton: skeleton);
    return result;
  }

  /// Rotates a looping clip so [contactTimeSeconds] becomes clip time zero.
  ///
  /// Track, curve, root-delta, marker and contact window times are rotated on
  /// the clip's periodic timeline. Boundary samples at `0` and `duration` are
  /// evaluated from the original clip at [contactTimeSeconds].
  static MotionClip rephase({
    required MotionClip clip,
    required double contactTimeSeconds,
    SkeletonDefinition? skeleton,
  }) {
    validateMotionClip(clip, skeleton: skeleton);
    final duration = clip.duration;
    if (!duration.isFinite || duration <= 0) {
      throw _exception(
        'trim.invalid_duration',
        'Cannot rephase a clip with duration $duration.',
        resourceId: clip.id,
        remediation: 'Rephase requires a positive clip duration.',
      );
    }
    if (!contactTimeSeconds.isFinite ||
        contactTimeSeconds < 0 ||
        contactTimeSeconds > duration) {
      throw _exception(
        'trim.invalid_contact_time',
        'contactTimeSeconds must be finite and within [0, duration], got '
            '$contactTimeSeconds.',
        resourceId: clip.id,
        fieldPath: 'contactTimeSeconds',
      );
    }
    final contact = contactTimeSeconds == duration ? 0.0 : contactTimeSeconds;
    final oldRootTrack = clip.rootTrack;
    ({List<double> translation, List<double> rotation})? oldContactDelta;
    if (oldRootTrack != null) {
      final sampled = _sampleRootTrack(oldRootTrack, contact);
      oldContactDelta = (
        translation: sampled.translation,
        rotation: sampled.rotation,
      );
    }

    final newTracks = <MotionTrack>[
      for (final track in clip.tracks) _rephaseTrack(track, contact, duration),
    ];
    final newCurves = <ScalarCurve>[
      for (final curve in clip.curves) _rephaseCurve(curve, contact, duration),
    ];
    final newMarkers = <MotionMarker>[
      for (final marker in clip.markers)
        MotionMarker(
          id: marker.id,
          time: _rotateTime(marker.time, contact, duration),
          bone: marker.bone,
          side: marker.side,
          confidence: marker.confidence,
          metadata: marker.metadata,
        ),
    ];
    final newContactWindows = <ContactWindow>[];
    for (final window in clip.contactWindows) {
      newContactWindows.addAll(
        _rephaseContactWindow(window, contact, duration),
      );
    }
    RootMotionTrack? newRootTrack;
    if (oldRootTrack != null) {
      newRootTrack = _rephaseRootTrack(
        oldRootTrack,
        contact,
        duration,
        oldContactDelta!,
      );
    }
    final metadata = Map<String, Object?>.from(clip.metadata);
    metadata['rephase'] = Map<String, Object?>.unmodifiable(<String, Object?>{
      'contactTimeSeconds': contactTimeSeconds,
      'normalizedContactTimeSeconds': contact,
      'sourceDuration': duration,
    });
    if (oldRootTrack != null && newRootTrack != null) {
      final previousRootMotion = clip.metadata['rootMotion'];
      if (previousRootMotion is Map) {
        final updated = Map<String, Object?>.from(previousRootMotion);
        final last = newRootTrack.translations.length - 3;
        updated['cycleDisplacement'] = List<double>.unmodifiable(<double>[
          newRootTrack.translations[last] - newRootTrack.translations[0],
          newRootTrack.translations[last + 1] - newRootTrack.translations[1],
          newRootTrack.translations[last + 2] - newRootTrack.translations[2],
        ]);
        final rootIndex = _resolveMetadataRootIndex(
          updated,
          newRootTrack.jointIndex,
          skeleton,
        );
        if (rootIndex != null) {
          _updateStartTransform(
            updated,
            newClipBuilder: (time) => _jointWorldAt(
              clipId: clip.id,
              skeleton: skeleton!,
              rootIndex: rootIndex,
              tracks: newTracks,
              curves: newCurves,
              markers: newMarkers,
              contactWindows: newContactWindows,
              rootTrack: newRootTrack,
              metadata: metadata,
              time: time,
            ),
            oldStartDelta: oldContactDelta,
          );
        }
        metadata['rootMotion'] = Map<String, Object?>.unmodifiable(updated);
      }
    }
    final result = MotionClip(
      id: clip.id,
      skeletonFingerprint: clip.skeletonFingerprint,
      duration: duration,
      tracks: List<MotionTrack>.unmodifiable(newTracks),
      curves: List<ScalarCurve>.unmodifiable(newCurves),
      markers: List<MotionMarker>.unmodifiable(newMarkers),
      contactWindows: List<ContactWindow>.unmodifiable(newContactWindows),
      rootTrack: newRootTrack,
      metadata: Map<String, Object?>.unmodifiable(metadata),
    );
    validateMotionClip(result, skeleton: skeleton);
    return result;
  }

  /// Returns whether the clip's pose tracks and curves end at the same values
  /// as they start within [tolerance] (metres/scalar units and radians for
  /// rotations).
  ///
  /// The optional root delta trajectory is ignored because a locomotion cycle
  /// legitimately ends one cycle ahead of its start.
  static bool hasRepeatedEndFrame({
    required MotionClip clip,
    double tolerance = 1e-6,
  }) {
    if (clip.duration <= 0 || (clip.tracks.isEmpty && clip.curves.isEmpty)) {
      return false;
    }
    for (final track in clip.tracks) {
      final first = _evaluateTrack(track, 0);
      final last = _evaluateTrack(track, clip.duration);
      if (track.channel == MotionChannel.rotation) {
        if (quaternionAngle(first, last) > tolerance) return false;
      } else {
        for (var c = 0; c < first.length; c++) {
          if ((first[c] - last[c]).abs() > tolerance) return false;
        }
      }
    }
    for (final curve in clip.curves) {
      final first = _evaluateCurve(curve, 0);
      final last = _evaluateCurve(curve, clip.duration);
      if ((first - last).abs() > tolerance) return false;
    }
    return true;
  }
}

/// Detects, measures and repairs small loop seam discontinuities.
final class LoopSeamRepairer {
  /// Measures the loop seam of [clip] and, when necessary and repairable,
  /// corrects pose tracks over the final [LoopRepairOptions.windowSeconds]
  /// with a C1 correction that leaves interior motion untouched.
  static LoopRepairResult repair({
    required MotionClip clip,
    required SkeletonDefinition skeleton,
    LoopRepairOptions options = const LoopRepairOptions(),
  }) {
    validateMotionClip(clip, skeleton: skeleton);
    _validateRepairOptions(options);
    final diagnostics = <Diagnostic>[];

    MotionClip working = clip;
    var trimmed = false;
    if (options.trim.isActive) {
      working = MotionClipTrimmer.trim(
        clip: clip,
        options: options.trim,
        skeleton: skeleton,
      );
      trimmed = true;
    }
    final duration = working.duration;
    if (!duration.isFinite || duration <= 0) {
      return _repairResult(
        clip: working,
        repaired: false,
        metrics: _SeamMetrics.zero,
        diagnostics: <Diagnostic>[
          _diag(
            'loop.zero_duration',
            'Loop seam repair skipped for zero-duration clip "${working.id}".',
            severity: DiagnosticSeverity.info,
            resourceId: working.id,
          ),
        ],
        status: 'skippedZeroDuration',
        windowSeconds: 0,
        trimmed: trimmed,
        options: options,
      );
    }

    final extractedPolicy = _isExtractedPolicy(working);
    final rootIndex = _trackedRootIndex(working, skeleton);
    final metrics = _measureSeam(
      clip: working,
      skeleton: skeleton,
      rootIndex: rootIndex,
      extractedPolicy: extractedPolicy,
      spikeFactor: options.maxVelocitySpikeFactor,
    );

    if (!options.loop) {
      return _repairResult(
        clip: working,
        repaired: false,
        metrics: metrics,
        diagnostics: <Diagnostic>[
          _diag(
            'loop.explicit_non_loop',
            'Loop seam repair skipped because loop=false.',
            severity: DiagnosticSeverity.info,
            resourceId: working.id,
          ),
        ],
        status: 'skippedExplicitNonLoop',
        windowSeconds: 0,
        trimmed: trimmed,
        options: options,
      );
    }
    final nonLoopReason = _nonLoopReason(working);
    if (nonLoopReason != null) {
      return _repairResult(
        clip: working,
        repaired: false,
        metrics: metrics,
        diagnostics: <Diagnostic>[
          _diag(
            'loop.non_loop_classification',
            'Loop seam repair skipped for non-loop clip ($nonLoopReason).',
            severity: DiagnosticSeverity.info,
            resourceId: working.id,
          ),
        ],
        status: 'skippedNonLoopClassification',
        windowSeconds: 0,
        trimmed: trimmed,
        options: options,
      );
    }

    final clean =
        metrics.positionError <= options.maxSeamPositionError &&
        metrics.rotationDegrees <= options.maxSeamRotationDegrees &&
        !metrics.velocitySpike;
    if (clean) {
      return _repairResult(
        clip: working,
        repaired: false,
        metrics: metrics,
        diagnostics: diagnostics,
        status: 'clean',
        windowSeconds: 0,
        trimmed: trimmed,
        options: options,
      );
    }

    if (metrics.positionError > options.maxCorrectablePositionError ||
        metrics.rotationDegrees > options.maxCorrectableRotationDegrees) {
      diagnostics.add(
        _diag(
          'loop.seam_too_large',
          'Seam discontinuity (${metrics.positionError.toStringAsFixed(4)} m, '
              '${metrics.rotationDegrees.toStringAsFixed(3)} deg) exceeds the '
              'repairable limit (${options.maxCorrectablePositionError} m, '
              '${options.maxCorrectableRotationDegrees} deg).',
          severity: DiagnosticSeverity.error,
          resourceId: working.id,
          remediation:
              'Fix the source cycle or pass loop=false for non-loop clips.',
        ),
      );
      return _repairResult(
        clip: working,
        repaired: false,
        metrics: metrics,
        diagnostics: diagnostics,
        status: 'rejected',
        windowSeconds: 0,
        trimmed: trimmed,
        options: options,
      );
    }

    final effectiveWindow = math.min(options.windowSeconds, duration * 0.5);
    if (options.windowSeconds > duration + _timeEpsilon) {
      diagnostics.add(
        _diag(
          'loop.window_clamped',
          'Repair window ${options.windowSeconds}s exceeds half the clip '
              'duration; clamped to ${effectiveWindow}s to preserve interior '
              'motion.',
          severity: DiagnosticSeverity.warning,
          resourceId: working.id,
        ),
      );
    }
    final correction = _correctClip(
      clip: working,
      skeleton: skeleton,
      rootIndex: rootIndex,
      extractedPolicy: extractedPolicy,
      windowSeconds: effectiveWindow,
    );
    if (!correction.changed) {
      diagnostics.add(
        _diag(
          'loop.seam_unrepaired',
          'No pose track channel could be corrected within the repair '
              'window.',
          severity: options.rejectUnrepaired
              ? DiagnosticSeverity.error
              : DiagnosticSeverity.warning,
          resourceId: working.id,
          remediation:
              'Fix the source cycle or pass loop=false for non-loop clips.',
        ),
      );
      return _repairResult(
        clip: working,
        repaired: false,
        metrics: metrics,
        diagnostics: diagnostics,
        status: options.rejectUnrepaired ? 'rejected' : 'unrepaired',
        windowSeconds: effectiveWindow,
        trimmed: trimmed,
        options: options,
      );
    }
    final candidateMetrics = _measureSeam(
      clip: correction.clip,
      skeleton: skeleton,
      rootIndex: rootIndex,
      extractedPolicy: extractedPolicy,
      spikeFactor: options.maxVelocitySpikeFactor,
    );
    final candidateClean =
        candidateMetrics.positionError <= options.maxSeamPositionError &&
        candidateMetrics.rotationDegrees <= options.maxSeamRotationDegrees &&
        !candidateMetrics.velocitySpike;
    if (candidateClean) {
      diagnostics.add(
        _diag(
          'loop.seam_repaired',
          'Corrected seam discontinuity over ${effectiveWindow}s window '
              '(position ${metrics.positionError.toStringAsFixed(5)} m -> '
              '${candidateMetrics.positionError.toStringAsFixed(5)} m, rotation '
              '${metrics.rotationDegrees.toStringAsFixed(4)} deg -> '
              '${candidateMetrics.rotationDegrees.toStringAsFixed(4)} deg).',
          severity: DiagnosticSeverity.info,
          resourceId: working.id,
        ),
      );
      return _repairResult(
        clip: correction.clip,
        repaired: true,
        metrics: candidateMetrics,
        diagnostics: diagnostics,
        status: 'repaired',
        windowSeconds: effectiveWindow,
        trimmed: trimmed,
        options: options,
      );
    }
    if (options.rejectUnrepaired) {
      diagnostics.add(
        _diag(
          'loop.seam_rejected',
          'Seam correction could not satisfy budgets: position '
              '${candidateMetrics.positionError.toStringAsFixed(5)} m '
              '(limit ${options.maxSeamPositionError}), rotation '
              '${candidateMetrics.rotationDegrees.toStringAsFixed(4)} deg '
              '(limit ${options.maxSeamRotationDegrees}), velocity spike ratio '
              '${candidateMetrics.velocitySpikeRatio.toStringAsFixed(2)} '
              '(limit ${options.maxVelocitySpikeFactor}).',
          severity: DiagnosticSeverity.error,
          resourceId: working.id,
          remediation:
              'Fix the source cycle or pass loop=false for non-loop clips.',
        ),
      );
      return _repairResult(
        clip: working,
        repaired: false,
        metrics: metrics,
        diagnostics: diagnostics,
        status: 'rejected',
        windowSeconds: effectiveWindow,
        trimmed: trimmed,
        options: options,
      );
    }
    diagnostics.add(
      _diag(
        'loop.seam_over_budget',
        'Returning best-effort corrected clip that still exceeds seam '
            'budgets (position '
            '${candidateMetrics.positionError.toStringAsFixed(5)} m, rotation '
            '${candidateMetrics.rotationDegrees.toStringAsFixed(4)} deg, '
            'velocity spike ratio '
            '${candidateMetrics.velocitySpikeRatio.toStringAsFixed(2)}).',
        severity: DiagnosticSeverity.warning,
        resourceId: working.id,
      ),
    );
    return _repairResult(
      clip: correction.clip,
      repaired: true,
      metrics: candidateMetrics,
      diagnostics: diagnostics,
      status: 'repairedOverBudget',
      windowSeconds: effectiveWindow,
      trimmed: trimmed,
      options: options,
    );
  }

  static LoopRepairResult _repairResult({
    required MotionClip clip,
    required bool repaired,
    required _SeamMetrics metrics,
    required List<Diagnostic> diagnostics,
    required String status,
    required double windowSeconds,
    required bool trimmed,
    required LoopRepairOptions options,
  }) {
    final loopRepair = Map<String, Object?>.unmodifiable(<String, Object?>{
      'status': status,
      'repaired': repaired,
      'seamPositionError': metrics.positionError,
      'seamRotationDegrees': metrics.rotationDegrees,
      'velocitySpikeRatio': metrics.velocitySpikeRatio,
      'velocitySeamJump': metrics.velocitySeamJump,
      'velocityInteriorMaxDiff': metrics.velocityInteriorMaxDiff,
      'velocitySpike': metrics.velocitySpike,
      'windowSeconds': windowSeconds,
      'trimmed': trimmed,
      'loop': options.loop,
      'maxVelocitySpikeFactor': options.maxVelocitySpikeFactor,
    });
    final metadata = Map<String, Object?>.unmodifiable(<String, Object?>{
      ...clip.metadata,
      'loopRepair': loopRepair,
    });
    final resultClip = MotionClip(
      id: clip.id,
      skeletonFingerprint: clip.skeletonFingerprint,
      duration: clip.duration,
      tracks: clip.tracks,
      curves: clip.curves,
      markers: clip.markers,
      contactWindows: clip.contactWindows,
      rootTrack: clip.rootTrack,
      metadata: metadata,
    );
    return LoopRepairResult(
      clip: resultClip,
      repaired: repaired,
      seamPositionError: metrics.positionError,
      seamRotationDegrees: metrics.rotationDegrees,
      diagnostics: List<Diagnostic>.unmodifiable(diagnostics),
      metadata: loopRepair,
    );
  }
}

// ---------------------------------------------------------------------------
// Trim / rephase helpers
// ---------------------------------------------------------------------------

({double start, double end}) _resolveTrimRange(
  MotionClip clip,
  TrimOptions options,
) {
  final duration = clip.duration;
  if (!duration.isFinite || duration <= 0) {
    throw _exception(
      'trim.invalid_duration',
      'Cannot trim a clip with duration $duration.',
      resourceId: clip.id,
    );
  }
  if (options.startSeconds != null && options.startFrame != null) {
    throw _exception(
      'trim.ambiguous_start',
      'Specify either startSeconds or startFrame, not both.',
      resourceId: clip.id,
      fieldPath: 'startSeconds',
    );
  }
  if (options.endSeconds != null && options.endFrame != null) {
    throw _exception(
      'trim.ambiguous_end',
      'Specify either endSeconds or endFrame, not both.',
      resourceId: clip.id,
      fieldPath: 'endSeconds',
    );
  }
  final usesFrames = options.startFrame != null || options.endFrame != null;
  double? fps = options.sourceFps;
  if (usesFrames) {
    fps ??= _metadataSourceFps(clip);
    if (fps == null || !fps.isFinite || fps <= 0) {
      throw _exception(
        'trim.missing_fps',
        'Frame-based trimming requires a positive sourceFps or '
            'metadata source fps.',
        resourceId: clip.id,
        fieldPath: 'sourceFps',
      );
    }
  }
  double startTime;
  if (options.startSeconds != null) {
    startTime = options.startSeconds!;
  } else if (options.startFrame != null) {
    if (options.startFrame! < 0) {
      throw _exception(
        'trim.invalid_range',
        'startFrame must be non-negative, got ${options.startFrame}.',
        resourceId: clip.id,
      );
    }
    startTime = options.startFrame! / fps!;
  } else {
    startTime = 0;
  }
  double endTime;
  if (options.endSeconds != null) {
    endTime = options.endSeconds!;
  } else if (options.endFrame != null) {
    final endFrame = options.endFrame!;
    if (endFrame < 0) {
      throw _exception(
        'trim.invalid_range',
        'endFrame must be non-negative, got $endFrame.',
        resourceId: clip.id,
      );
    }
    final inclusiveEnd = options.sourceFrameInclusiveEnd
        ? endFrame
        : endFrame - 1;
    if (inclusiveEnd < 0) {
      throw _exception(
        'trim.invalid_range',
        'Exclusive endFrame $endFrame leaves no included frame.',
        resourceId: clip.id,
      );
    }
    endTime = inclusiveEnd / fps!;
  } else {
    endTime = duration;
  }
  if (!startTime.isFinite || !endTime.isFinite) {
    throw _exception(
      'trim.invalid_range',
      'Trim bounds must be finite, got [$startTime, $endTime].',
      resourceId: clip.id,
    );
  }
  if (startTime < 0) {
    throw _exception(
      'trim.invalid_range',
      'Trim start must be non-negative, got $startTime.',
      resourceId: clip.id,
    );
  }
  if (endTime > duration) {
    if (endTime - duration <= 1e-9) {
      endTime = duration;
    } else {
      throw _exception(
        'trim.out_of_range',
        'Trim end $endTime exceeds clip duration $duration.',
        resourceId: clip.id,
        fieldPath: 'endSeconds',
      );
    }
  }
  if (startTime >= endTime || startTime > duration) {
    throw _exception(
      'trim.empty_range',
      'Trim range [$startTime, $endTime] is empty or outside duration '
          '$duration.',
      resourceId: clip.id,
    );
  }
  return (start: startTime, end: endTime);
}

double? _metadataSourceFps(MotionClip clip) {
  final source = clip.metadata['source'];
  if (source is Map) {
    final fps = source['fps'];
    if (fps is num) return fps.toDouble();
  }
  final direct = clip.metadata['sourceFps'];
  if (direct is num) return direct.toDouble();
  return null;
}

double _clampUnit(double value, double duration) {
  if (value < 0) return 0;
  if (value > duration) return duration;
  return value == 0 ? 0 : value;
}

MotionTrack _trimTrack(
  MotionTrack track,
  double start,
  double end,
  double outDuration,
) {
  final n = track.times.length;
  if (track.interpolation == MotionInterpolation.constant || n <= 1) {
    final keyTime = track.times.isEmpty ? 0.0 : track.times[0];
    final mapped = _clampUnit(keyTime - start, outDuration);
    return MotionTrack(
      jointIndex: track.jointIndex,
      channel: track.channel,
      interpolation: track.interpolation,
      times: Float64List.fromList(<double>[mapped]),
      values: Float64List.fromList(track.values),
    );
  }
  final firstValue = _evaluateTrack(track, start);
  final lastValue = _evaluateTrack(track, end);
  final times = <double>[0.0];
  final values = <double>[];
  if (track.interpolation == MotionInterpolation.cubicSpline) {
    final inStart = _leftDerivativeAt(track, start);
    final outStart = _rightDerivativeAt(track, start);
    _appendCubicKey(values, inStart, firstValue, outStart);
  } else {
    values.addAll(firstValue);
  }
  for (var k = 0; k < n; k++) {
    final keyTime = track.times[k];
    if (keyTime > start + _timeEpsilon && keyTime < end - _timeEpsilon) {
      times.add(keyTime - start);
      _appendRawKey(values, track, k);
    }
  }
  times.add(outDuration);
  if (track.interpolation == MotionInterpolation.cubicSpline) {
    final inEnd = _leftDerivativeAt(track, end);
    final outEnd = _rightDerivativeAt(track, end);
    _appendCubicKey(values, inEnd, lastValue, outEnd);
  } else {
    values.addAll(lastValue);
  }
  return MotionTrack(
    jointIndex: track.jointIndex,
    channel: track.channel,
    interpolation: track.interpolation,
    times: Float64List.fromList(times),
    values: Float64List.fromList(values),
  );
}

ScalarCurve _trimCurve(
  ScalarCurve curve,
  double start,
  double end,
  double outDuration,
) {
  final n = curve.times.length;
  if (curve.interpolation == MotionInterpolation.constant || n <= 1) {
    final keyTime = curve.times.isEmpty ? 0.0 : curve.times[0];
    final mapped = _clampUnit(keyTime - start, outDuration);
    return ScalarCurve(
      id: curve.id,
      interpolation: curve.interpolation,
      times: Float64List.fromList(<double>[mapped]),
      values: Float64List.fromList(curve.values),
    );
  }
  final firstValue = _evaluateCurve(curve, start);
  final lastValue = _evaluateCurve(curve, end);
  final times = <double>[0.0];
  final values = <double>[];
  if (curve.interpolation == MotionInterpolation.cubicSpline) {
    final inStart = _leftCurveDerivativeAt(curve, start);
    final outStart = _rightCurveDerivativeAt(curve, start);
    values.addAll(<double>[inStart, firstValue, outStart]);
  } else {
    values.add(firstValue);
  }
  for (var k = 0; k < n; k++) {
    final keyTime = curve.times[k];
    if (keyTime > start + _timeEpsilon && keyTime < end - _timeEpsilon) {
      times.add(keyTime - start);
      if (curve.interpolation == MotionInterpolation.cubicSpline) {
        values.addAll(<double>[
          curve.values[k * 3],
          curve.values[k * 3 + 1],
          curve.values[k * 3 + 2],
        ]);
      } else {
        values.add(curve.values[k]);
      }
    }
  }
  times.add(outDuration);
  if (curve.interpolation == MotionInterpolation.cubicSpline) {
    final inEnd = _leftCurveDerivativeAt(curve, end);
    final outEnd = _rightCurveDerivativeAt(curve, end);
    values.addAll(<double>[inEnd, lastValue, outEnd]);
  } else {
    values.add(lastValue);
  }
  return ScalarCurve(
    id: curve.id,
    interpolation: curve.interpolation,
    times: Float64List.fromList(times),
    values: Float64List.fromList(values),
  );
}

RootMotionTrack _trimRootTrack(
  RootMotionTrack rt,
  double start,
  double end,
  double outDuration,
) {
  final startSample = _sampleRootTrack(rt, start);
  final inverseStart = invertRigid(
    startSample.translation,
    startSample.rotation,
  );
  final breakpoints = <double>{0.0, outDuration};
  for (final time in rt.times) {
    if (time > start + _timeEpsilon && time < end - _timeEpsilon) {
      breakpoints.add(time - start);
    }
  }
  final times = breakpoints.toList()..sort();
  final translations = <double>[];
  final rotations = <double>[];
  for (final time in times) {
    if (time <= _timeEpsilon) {
      translations.addAll(const <double>[0, 0, 0]);
      rotations.addAll(const <double>[0, 0, 0, 1]);
      continue;
    }
    final sample = _sampleRootTrack(rt, start + time);
    final rebased = composeRigid(
      inverseStart.translation,
      inverseStart.rotation,
      sample.translation,
      sample.rotation,
    );
    translations.addAll(rebased.translation);
    rotations.addAll(rebased.rotation);
  }
  return RootMotionTrack(
    jointIndex: rt.jointIndex,
    times: Float64List.fromList(times),
    translations: Float64List.fromList(translations),
    rotations: Float64List.fromList(rotations),
  );
}

MotionTrack _rephaseTrack(MotionTrack track, double contact, double duration) {
  final n = track.times.length;
  if (track.interpolation == MotionInterpolation.constant || n <= 1) {
    final keyTime = track.times.isEmpty ? 0.0 : track.times[0];
    return MotionTrack(
      jointIndex: track.jointIndex,
      channel: track.channel,
      interpolation: track.interpolation,
      times: Float64List.fromList(<double>[
        _rotateTime(keyTime, contact, duration),
      ]),
      values: Float64List.fromList(track.values),
    );
  }
  final boundaryValue = _evaluateTrack(track, contact);
  final entries = <({double time, List<double> values})>[];
  final leftDerivative = track.interpolation == MotionInterpolation.cubicSpline
      ? _leftDerivativeAtTrackPeriodic(track, contact, duration)
      : const <double>[];
  final rightDerivative = track.interpolation == MotionInterpolation.cubicSpline
      ? _rightDerivativeAt(track, contact)
      : const <double>[];
  if (track.interpolation == MotionInterpolation.cubicSpline) {
    entries.add((
      time: 0,
      values: _cubicKeyValues(leftDerivative, boundaryValue, rightDerivative),
    ));
  } else {
    entries.add((time: 0, values: bodyValuesOf(boundaryValue)));
  }
  for (var k = 0; k < n; k++) {
    final keyTime = track.times[k];
    if (keyTime < 0 || keyTime >= duration - _timeEpsilon) continue;
    var rotated = keyTime - contact;
    if (rotated < 0) rotated += duration;
    if (rotated <= _timeEpsilon || rotated >= duration - _timeEpsilon) {
      continue;
    }
    entries.add((time: rotated, values: _rawKeyValueList(track, k)));
  }
  if (track.interpolation == MotionInterpolation.cubicSpline) {
    entries.add((
      time: duration,
      values: _cubicKeyValues(leftDerivative, boundaryValue, rightDerivative),
    ));
  } else {
    entries.add((time: duration, values: bodyValuesOf(boundaryValue)));
  }
  entries.sort((a, b) => a.time.compareTo(b.time));
  final dedupedTimes = <double>[];
  final values = <double>[];
  for (final entry in entries) {
    if (dedupedTimes.isNotEmpty &&
        (entry.time - dedupedTimes.last).abs() <= _timeEpsilon) {
      continue;
    }
    dedupedTimes.add(entry.time);
    values.addAll(entry.values);
  }
  return MotionTrack(
    jointIndex: track.jointIndex,
    channel: track.channel,
    interpolation: track.interpolation,
    times: Float64List.fromList(dedupedTimes),
    values: Float64List.fromList(values),
  );
}

ScalarCurve _rephaseCurve(ScalarCurve curve, double contact, double duration) {
  final n = curve.times.length;
  if (curve.interpolation == MotionInterpolation.constant || n <= 1) {
    final keyTime = curve.times.isEmpty ? 0.0 : curve.times[0];
    return ScalarCurve(
      id: curve.id,
      interpolation: curve.interpolation,
      times: Float64List.fromList(<double>[
        _rotateTime(keyTime, contact, duration),
      ]),
      values: Float64List.fromList(curve.values),
    );
  }
  final boundaryValue = _evaluateCurve(curve, contact);
  final entries = <({double time, List<double> values})>[];
  final leftDerivative = curve.interpolation == MotionInterpolation.cubicSpline
      ? _leftCurveDerivativeAtPeriodic(curve, contact, duration)
      : 0.0;
  final rightDerivative = curve.interpolation == MotionInterpolation.cubicSpline
      ? _rightCurveDerivativeAt(curve, contact)
      : 0.0;
  if (curve.interpolation == MotionInterpolation.cubicSpline) {
    entries.add((
      time: 0,
      values: <double>[leftDerivative, boundaryValue, rightDerivative],
    ));
  } else {
    entries.add((time: 0, values: <double>[boundaryValue]));
  }
  for (var k = 0; k < n; k++) {
    final keyTime = curve.times[k];
    if (keyTime < 0 || keyTime >= duration - _timeEpsilon) continue;
    var rotated = keyTime - contact;
    if (rotated < 0) rotated += duration;
    if (rotated <= _timeEpsilon || rotated >= duration - _timeEpsilon) {
      continue;
    }
    if (curve.interpolation == MotionInterpolation.cubicSpline) {
      entries.add((
        time: rotated,
        values: <double>[
          curve.values[k * 3],
          curve.values[k * 3 + 1],
          curve.values[k * 3 + 2],
        ],
      ));
    } else {
      entries.add((time: rotated, values: <double>[curve.values[k]]));
    }
  }
  if (curve.interpolation == MotionInterpolation.cubicSpline) {
    entries.add((
      time: duration,
      values: <double>[leftDerivative, boundaryValue, rightDerivative],
    ));
  } else {
    entries.add((time: duration, values: <double>[boundaryValue]));
  }
  entries.sort((a, b) => a.time.compareTo(b.time));
  final times = <double>[];
  final values = <double>[];
  for (final entry in entries) {
    if (times.isNotEmpty && (entry.time - times.last).abs() <= _timeEpsilon) {
      continue;
    }
    times.add(entry.time);
    values.addAll(entry.values);
  }
  return ScalarCurve(
    id: curve.id,
    interpolation: curve.interpolation,
    times: Float64List.fromList(times),
    values: Float64List.fromList(values),
  );
}

double _rotateTime(double time, double contact, double duration) {
  if ((time - contact).abs() <= _timeEpsilon) return 0;
  var rel = time - contact;
  if (rel < 0) rel += duration;
  if (rel >= duration - _timeEpsilon) {
    if ((time - duration).abs() <= _timeEpsilon && contact <= _timeEpsilon) {
      return 0;
    }
    if (rel > duration + _timeEpsilon) {
      rel = rel % duration;
    }
  }
  if ((rel - duration).abs() <= _timeEpsilon) return 0;
  return rel < 0 ? 0 : rel;
}

List<ContactWindow> _rephaseContactWindow(
  ContactWindow window,
  double contact,
  double duration,
) {
  final a = window.startTime;
  final b = window.endTime;
  if (b - a >= duration - _timeEpsilon) {
    return <ContactWindow>[
      ContactWindow(
        id: window.id,
        side: window.side,
        startTime: 0,
        endTime: duration,
        loaded: window.loaded,
      ),
    ];
  }
  if (b <= a + _timeEpsilon) {
    final t = _rotateTime(a, contact, duration);
    return <ContactWindow>[
      ContactWindow(
        id: window.id,
        side: window.side,
        startTime: t,
        endTime: t,
        loaded: window.loaded,
      ),
    ];
  }
  if (contact > a + _timeEpsilon && contact < b - _timeEpsilon) {
    final firstEnd = b - contact;
    final secondStart = a - contact + duration;
    return <ContactWindow>[
      ContactWindow(
        id: window.id,
        side: window.side,
        startTime: 0,
        endTime: firstEnd,
        loaded: window.loaded,
      ),
      ContactWindow(
        id: '${window.id}_wrapped',
        side: window.side,
        startTime: secondStart,
        endTime: duration,
        loaded: window.loaded,
      ),
    ];
  }
  double newStart;
  double newEnd;
  if ((a - contact).abs() <= _timeEpsilon) {
    newStart = 0;
    newEnd = b - contact;
  } else if ((b - contact).abs() <= _timeEpsilon) {
    newStart = a - contact + duration;
    newEnd = duration;
  } else {
    newStart = a - contact;
    newEnd = b - contact;
    if (newStart < 0) newStart += duration;
    if (newEnd < 0) newEnd += duration;
  }
  if (newEnd < newStart) newEnd = newStart;
  return <ContactWindow>[
    ContactWindow(
      id: window.id,
      side: window.side,
      startTime: newStart,
      endTime: newEnd,
      loaded: window.loaded,
    ),
  ];
}

RootMotionTrack _rephaseRootTrack(
  RootMotionTrack rt,
  double contact,
  double duration,
  ({List<double> translation, List<double> rotation}) contactDelta,
) {
  final inverseContact = invertRigid(
    contactDelta.translation,
    contactDelta.rotation,
  );
  final breakpoints = <double>{0.0, duration};
  for (final keyTime in rt.times) {
    if (keyTime < 0 || keyTime >= duration - _timeEpsilon) continue;
    var rotated = keyTime - contact;
    if (rotated < 0) rotated += duration;
    if (rotated > _timeEpsilon && rotated < duration - _timeEpsilon) {
      breakpoints.add(rotated);
    }
  }
  final times = breakpoints.toList()..sort();
  final translations = <double>[];
  final rotations = <double>[];
  for (final t in times) {
    if (t <= _timeEpsilon) {
      translations.addAll(const <double>[0, 0, 0]);
      rotations.addAll(const <double>[0, 0, 0, 1]);
      continue;
    }
    final oldTime = contact + t;
    final extended = _sampleRootTrackExtended(rt, oldTime, duration);
    final rebased = composeRigid(
      inverseContact.translation,
      inverseContact.rotation,
      extended.translation,
      extended.rotation,
    );
    translations.addAll(rebased.translation);
    rotations.addAll(rebased.rotation);
  }
  return RootMotionTrack(
    jointIndex: rt.jointIndex,
    times: Float64List.fromList(times),
    translations: Float64List.fromList(translations),
    rotations: Float64List.fromList(rotations),
  );
}

({List<double> translation, List<double> rotation}) _sampleRootTrackExtended(
  RootMotionTrack rt,
  double oldTime,
  double duration,
) {
  if (oldTime <= duration + _timeEpsilon) {
    return _sampleRootTrack(rt, math.min(oldTime, duration));
  }
  final endpoint = _sampleRootTrack(rt, duration);
  final wrapped = _sampleRootTrack(rt, oldTime - duration);
  return composeRigid(
    endpoint.translation,
    endpoint.rotation,
    wrapped.translation,
    wrapped.rotation,
  );
}

// ---------------------------------------------------------------------------
// Seam repair helpers
// ---------------------------------------------------------------------------

bool _isExtractedPolicy(MotionClip clip) {
  final rootMotion = clip.metadata['rootMotion'];
  if (rootMotion is Map) {
    final policy = rootMotion['policy'];
    if (policy == RootMotionPolicy.preserve.name) return false;
    if (policy == RootMotionPolicy.inPlace.name ||
        policy == RootMotionPolicy.exportedDelta.name) {
      return true;
    }
  }
  return clip.rootTrack != null;
}

int _trackedRootIndex(MotionClip clip, SkeletonDefinition skeleton) {
  final rootMotion = clip.metadata['rootMotion'];
  if (rootMotion is Map) {
    final rootJointId = rootMotion['rootJointId'];
    if (rootJointId is String) {
      final resolved = lookupJointReference(skeleton, rootJointId);
      if (resolved != null) return resolved;
    }
  }
  if (clip.rootTrack != null) {
    final index = clip.rootTrack!.jointIndex;
    if (index >= 0 && index < skeleton.jointCount) return index;
  }
  if (skeleton.roots.isNotEmpty) return skeleton.roots.first;
  return 0;
}

String? _nonLoopReason(MotionClip clip) {
  if (clip.metadata['loop'] == false) return 'metadata.loop=false';
  if (clip.metadata['loopable'] == false) return 'metadata.loopable=false';
  final tags = clip.metadata['semanticTags'] ?? clip.metadata['tags'];
  final tokens = <String>[];
  if (tags is List) {
    for (final tag in tags) {
      if (tag is String) tokens.addAll(tag.toLowerCase().split(RegExp(r'\s+')));
    }
  } else if (tags is String) {
    tokens.addAll(tags.toLowerCase().split(RegExp(r'[\s,]+')));
  }
  final classification = clip.metadata['classification'];
  if (classification is String) {
    tokens.add(classification.toLowerCase());
  }
  const nonLoopTokens = <String>{
    'oneshot',
    'one_shot',
    'one-shot',
    'jump',
    'turn',
    'turninplace',
    'turn_in_place',
    'nonloop',
    'non_loop',
    'non-loop',
  };
  for (final token in tokens) {
    if (nonLoopTokens.contains(token)) return 'tag:$token';
  }
  return null;
}

void _validateRepairOptions(LoopRepairOptions options) {
  bool positive(double value) => value.isFinite && value > 0;
  if (!positive(options.windowSeconds) ||
      !positive(options.maxSeamPositionError) ||
      !positive(options.maxSeamRotationDegrees) ||
      !positive(options.maxVelocitySpikeFactor) ||
      !positive(options.maxCorrectablePositionError) ||
      !positive(options.maxCorrectableRotationDegrees)) {
    throw _exception(
      'loop.invalid_options',
      'Loop repair window, budgets and velocity factor must all be finite and '
          'positive.',
      fieldPath: 'options',
    );
  }
}

final class _SeamMetrics {
  const _SeamMetrics({
    required this.positionError,
    required this.rotationDegrees,
    required this.velocitySpikeRatio,
    required this.velocitySeamJump,
    required this.velocityInteriorMaxDiff,
    required this.velocitySpike,
  });

  static const _SeamMetrics zero = _SeamMetrics(
    positionError: 0,
    rotationDegrees: 0,
    velocitySpikeRatio: 0,
    velocitySeamJump: 0,
    velocityInteriorMaxDiff: 0,
    velocitySpike: false,
  );

  final double positionError;
  final double rotationDegrees;
  final double velocitySpikeRatio;
  final double velocitySeamJump;
  final double velocityInteriorMaxDiff;
  final bool velocitySpike;
}

_SeamMetrics _measureSeam({
  required MotionClip clip,
  required SkeletonDefinition skeleton,
  required int rootIndex,
  required bool extractedPolicy,
  required double spikeFactor,
}) {
  final duration = clip.duration;
  final jointCount = skeleton.jointCount;
  final steps = math.max(8, math.min(2400, (duration * 120).round()));
  final sampleCount = steps + 1;
  final h = duration / steps;
  final sampler = ClipSampler(clip, skeleton: skeleton);
  final local = PoseBuffer(skeleton);
  final component = PoseBuffer(skeleton);

  final relPos = Float64List(sampleCount * jointCount * 3);
  final relRot = Float64List(sampleCount * jointCount * 4);
  final rootPos = Float64List(sampleCount * 3);
  final rootRot = Float64List(sampleCount * 4);
  final rootTrack = clip.rootTrack;
  final rtTrans = rootTrack == null ? null : Float64List(sampleCount * 3);
  final rtRot = rootTrack == null ? null : Float64List(sampleCount * 4);

  for (var i = 0; i < sampleCount; i++) {
    final time = i == steps ? duration : i * h;
    sampler.sampleAt(local, time);
    local.toComponentSpace(component);
    final rT = Float64List.fromList(<double>[
      component.translations[rootIndex * 3],
      component.translations[rootIndex * 3 + 1],
      component.translations[rootIndex * 3 + 2],
    ]);
    final rR = Float64List.fromList(
      quatNormalize(<double>[
        component.rotations[rootIndex * 4],
        component.rotations[rootIndex * 4 + 1],
        component.rotations[rootIndex * 4 + 2],
        component.rotations[rootIndex * 4 + 3],
      ]),
    );
    rootPos.setRange(i * 3, i * 3 + 3, rT);
    rootRot.setRange(i * 4, i * 4 + 4, rR);
    final inverseRootR = quatNormalize(quatConjugate(rR));
    for (var j = 0; j < jointCount; j++) {
      final tJ = <double>[
        component.translations[j * 3],
        component.translations[j * 3 + 1],
        component.translations[j * 3 + 2],
      ];
      final relT = quatRotateVector(inverseRootR, <double>[
        tJ[0] - rT[0],
        tJ[1] - rT[1],
        tJ[2] - rT[2],
      ]);
      final relP = (i * jointCount + j) * 3;
      relPos[relP] = relT[0];
      relPos[relP + 1] = relT[1];
      relPos[relP + 2] = relT[2];
      final rJ = quatNormalize(<double>[
        component.rotations[j * 4],
        component.rotations[j * 4 + 1],
        component.rotations[j * 4 + 2],
        component.rotations[j * 4 + 3],
      ]);
      final relR = quatNormalize(quatMultiply(inverseRootR, rJ));
      final relQ = (i * jointCount + j) * 4;
      relRot.setRange(relQ, relQ + 4, relR);
    }
    if (rootTrack != null) {
      final sample = _sampleRootTrack(rootTrack, time);
      rtTrans!.setRange(i * 3, i * 3 + 3, sample.translation);
      rtRot!.setRange(i * 4, i * 4 + 4, sample.rotation);
    }
  }

  final lastIndex = sampleCount - 1;
  final rootT0 = <double>[rootPos[0], rootPos[1], rootPos[2]];
  final rootR0 = <double>[rootRot[0], rootRot[1], rootRot[2], rootRot[3]];
  final rootTT = <double>[
    rootPos[lastIndex * 3],
    rootPos[lastIndex * 3 + 1],
    rootPos[lastIndex * 3 + 2],
  ];
  final rootRT = <double>[
    rootRot[lastIndex * 4],
    rootRot[lastIndex * 4 + 1],
    rootRot[lastIndex * 4 + 2],
    rootRot[lastIndex * 4 + 3],
  ];

  List<double> cycleTranslation;
  List<double> cycleRotation;
  if (extractedPolicy) {
    cycleTranslation = const <double>[0, 0, 0];
    cycleRotation = const <double>[0, 0, 0, 1];
  } else {
    cycleRotation = quatNormalize(quatMultiply(rootRT, quatConjugate(rootR0)));
    final rotatedRoot = quatRotateVector(cycleRotation, rootT0);
    cycleTranslation = <double>[
      rootTT[0] - rotatedRoot[0],
      rootTT[1] - rotatedRoot[1],
      rootTT[2] - rotatedRoot[2],
    ];
  }

  var positionError = 0.0;
  var rotationErrorRadians = 0.0;
  for (var j = 0; j < jointCount; j++) {
    final p0Index = j * 3;
    final pTIndex = (lastIndex * jointCount + j) * 3;
    final q0Index = j * 4;
    final qTIndex = (lastIndex * jointCount + j) * 4;
    final relT0 = <double>[
      relPos[p0Index],
      relPos[p0Index + 1],
      relPos[p0Index + 2],
    ];
    final relTT = <double>[
      relPos[pTIndex],
      relPos[pTIndex + 1],
      relPos[pTIndex + 2],
    ];
    final rot0 = quatNormalize(
      quatMultiply(rootR0, <double>[
        relRot[q0Index],
        relRot[q0Index + 1],
        relRot[q0Index + 2],
        relRot[q0Index + 3],
      ]),
    );
    final rotT = quatNormalize(
      quatMultiply(rootRT, <double>[
        relRot[qTIndex],
        relRot[qTIndex + 1],
        relRot[qTIndex + 2],
        relRot[qTIndex + 3],
      ]),
    );
    final world0 = applyRigidTranslation(rootT0, rootR0, relT0);
    final worldT = applyRigidTranslation(rootTT, rootRT, relTT);
    final expected = applyRigidTranslation(
      cycleTranslation,
      cycleRotation,
      world0,
    );
    final expectedRotation = quatNormalize(quatMultiply(cycleRotation, rot0));
    final dx = worldT[0] - expected[0];
    final dy = worldT[1] - expected[1];
    final dz = worldT[2] - expected[2];
    final distance = math.sqrt(dx * dx + dy * dy + dz * dz);
    if (distance > positionError) positionError = distance;
    final angle = quaternionAngle(rotT, expectedRotation);
    if (angle > rotationErrorRadians) rotationErrorRadians = angle;
  }

  // Velocity signals: root-relative joint positions/angular velocities for all
  // policies, root world position/angular velocity for all policies, and the
  // root-track delta trajectory when present.
  final extraPosSignals = 3 + (rootTrack != null ? 3 : 0);
  final extraRotSignals = 3 + (rootTrack != null ? 3 : 0);
  final signalCount =
      jointCount * 3 + jointCount * 3 + extraPosSignals + extraRotSignals;
  final firstVel = Float64List(signalCount);
  final prevVel = Float64List(signalCount);
  final currVel = Float64List(signalCount);
  final maxInterior = Float64List(signalCount);

  final rootPosOffset = jointCount * 6;
  final rootRotOffset = rootPosOffset + 3;
  final rtTransOffset = rootPosOffset + 6;
  final rtRotOffset = rtTransOffset + 3;

  for (var i = 0; i < steps; i++) {
    currVel.fillRange(0, signalCount, 0);
    for (var j = 0; j < jointCount; j++) {
      final p0 = (i * jointCount + j) * 3;
      final p1 = ((i + 1) * jointCount + j) * 3;
      for (var c = 0; c < 3; c++) {
        currVel[j * 3 + c] = (relPos[p1 + c] - relPos[p0 + c]) / h;
      }
      final q0 = (i * jointCount + j) * 4;
      final q1 = ((i + 1) * jointCount + j) * 4;
      final omega = _angularVelocityBetween(
        <double>[relRot[q0], relRot[q0 + 1], relRot[q0 + 2], relRot[q0 + 3]],
        <double>[relRot[q1], relRot[q1 + 1], relRot[q1 + 2], relRot[q1 + 3]],
        h,
      );
      final base = jointCount * 3 + j * 3;
      currVel[base] = omega[0];
      currVel[base + 1] = omega[1];
      currVel[base + 2] = omega[2];
    }
    final rootP0 = i * 3;
    final rootP1 = (i + 1) * 3;
    for (var c = 0; c < 3; c++) {
      currVel[rootPosOffset + c] =
          (rootPos[rootP1 + c] - rootPos[rootP0 + c]) / h;
    }
    final rootQ0 = i * 4;
    final rootQ1 = (i + 1) * 4;
    final rootOmega = _angularVelocityBetween(
      <double>[
        rootRot[rootQ0],
        rootRot[rootQ0 + 1],
        rootRot[rootQ0 + 2],
        rootRot[rootQ0 + 3],
      ],
      <double>[
        rootRot[rootQ1],
        rootRot[rootQ1 + 1],
        rootRot[rootQ1 + 2],
        rootRot[rootQ1 + 3],
      ],
      h,
    );
    currVel[rootRotOffset] = rootOmega[0];
    currVel[rootRotOffset + 1] = rootOmega[1];
    currVel[rootRotOffset + 2] = rootOmega[2];
    if (rootTrack != null) {
      final p0 = i * 3;
      final p1 = (i + 1) * 3;
      for (var c = 0; c < 3; c++) {
        currVel[rtTransOffset + c] = (rtTrans![p1 + c] - rtTrans[p0 + c]) / h;
      }
      final q0 = i * 4;
      final q1 = (i + 1) * 4;
      final omega = _angularVelocityBetween(
        <double>[rtRot![q0], rtRot[q0 + 1], rtRot[q0 + 2], rtRot[q0 + 3]],
        <double>[rtRot[q1], rtRot[q1 + 1], rtRot[q1 + 2], rtRot[q1 + 3]],
        h,
      );
      currVel[rtRotOffset] = omega[0];
      currVel[rtRotOffset + 1] = omega[1];
      currVel[rtRotOffset + 2] = omega[2];
    }
    if (i == 0) {
      firstVel.setAll(0, currVel);
    } else {
      for (var s = 0; s < signalCount; s++) {
        final diff = (currVel[s] - prevVel[s]).abs();
        if (diff > maxInterior[s]) maxInterior[s] = diff;
      }
    }
    prevVel.setAll(0, currVel);
  }

  final rtCycleRotation = rootTrack == null
      ? null
      : quatNormalize(
          quatMultiply(<double>[
            rtRot![lastIndex * 4],
            rtRot[lastIndex * 4 + 1],
            rtRot[lastIndex * 4 + 2],
            rtRot[lastIndex * 4 + 3],
          ], quatConjugate(<double>[rtRot[0], rtRot[1], rtRot[2], rtRot[3]])),
        );

  var maxRatio = 0.0;
  var maxSeamJump = 0.0;
  var maxInteriorValue = 0.0;
  var spike = false;
  for (var s = 0; s < signalCount; s++) {
    double jump;
    if (s >= rootPosOffset && s < rootPosOffset + 3) {
      final c = s - rootPosOffset;
      final firstVec = <double>[
        firstVel[rootPosOffset],
        firstVel[rootPosOffset + 1],
        firstVel[rootPosOffset + 2],
      ];
      final rotated = quatRotateVector(cycleRotation, firstVec);
      jump = (prevVel[s] - rotated[c]).abs();
    } else if (s >= rootRotOffset && s < rootRotOffset + 3) {
      final c = s - rootRotOffset;
      final firstVec = <double>[
        firstVel[rootRotOffset],
        firstVel[rootRotOffset + 1],
        firstVel[rootRotOffset + 2],
      ];
      final rotated = quatRotateVector(cycleRotation, firstVec);
      jump = (prevVel[s] - rotated[c]).abs();
    } else if (rtCycleRotation != null &&
        s >= rtTransOffset &&
        s < rtTransOffset + 3) {
      final c = s - rtTransOffset;
      final firstVec = <double>[
        firstVel[rtTransOffset],
        firstVel[rtTransOffset + 1],
        firstVel[rtTransOffset + 2],
      ];
      final rotated = quatRotateVector(rtCycleRotation, firstVec);
      jump = (prevVel[s] - rotated[c]).abs();
    } else if (rtCycleRotation != null &&
        s >= rtRotOffset &&
        s < rtRotOffset + 3) {
      final c = s - rtRotOffset;
      final firstVec = <double>[
        firstVel[rtRotOffset],
        firstVel[rtRotOffset + 1],
        firstVel[rtRotOffset + 2],
      ];
      final rotated = quatRotateVector(rtCycleRotation, firstVec);
      jump = (prevVel[s] - rotated[c]).abs();
    } else {
      jump = (prevVel[s] - firstVel[s]).abs();
    }
    final interior = maxInterior[s];
    final ratio = jump / math.max(interior, 1e-6);
    if (ratio > maxRatio) maxRatio = ratio;
    if (jump > maxSeamJump) maxSeamJump = jump;
    if (interior > maxInteriorValue) maxInteriorValue = interior;
    if (jump > spikeFactor * math.max(interior, 1e-6)) spike = true;
  }

  return _SeamMetrics(
    positionError: positionError,
    rotationDegrees: rotationErrorRadians * 180 / math.pi,
    velocitySpikeRatio: maxRatio,
    velocitySeamJump: maxSeamJump,
    velocityInteriorMaxDiff: maxInteriorValue,
    velocitySpike: spike,
  );
}

List<double> _angularVelocityBetween(
  List<double> from,
  List<double> to,
  double h,
) {
  final delta = quatNormalize(quatMultiply(to, quatConjugate(from)));
  final vector = _rotationVector(delta);
  if (h <= 0) return const <double>[0, 0, 0];
  return <double>[vector[0] / h, vector[1] / h, vector[2] / h];
}

List<double> _rotationVector(List<double> q) {
  var x = q[0];
  var y = q[1];
  var z = q[2];
  var w = q[3];
  if (w < 0) {
    x = -x;
    y = -y;
    z = -z;
    w = -w;
  }
  final length = math.sqrt(x * x + y * y + z * z);
  if (length <= 1e-12) return const <double>[0, 0, 0];
  final angle = 2 * math.atan2(length, w);
  final scale = angle / length;
  return <double>[x * scale, y * scale, z * scale];
}

List<double> _quatFromRotationVector(List<double> v) {
  final length = math.sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
  if (length <= 1e-12) return Float64List.fromList(<double>[0, 0, 0, 1]);
  final axis = <double>[v[0] / length, v[1] / length, v[2] / length];
  return Float64List.fromList(quatFromAxisAngle(axis, length));
}

({MotionClip clip, bool changed}) _correctClip({
  required MotionClip clip,
  required SkeletonDefinition skeleton,
  required int rootIndex,
  required bool extractedPolicy,
  required double windowSeconds,
}) {
  final duration = clip.duration;
  final windowStart = duration - windowSeconds;
  var changed = false;
  final correctedTracks = <MotionTrack>[];
  for (final track in clip.tracks) {
    final selected = extractedPolicy || track.jointIndex != rootIndex;
    if (!selected ||
        track.interpolation == MotionInterpolation.constant ||
        track.times.isEmpty) {
      correctedTracks.add(track);
      continue;
    }
    final correction = _trackCorrection(track, duration);
    if (correction == null) {
      correctedTracks.add(track);
      continue;
    }
    correctedTracks.add(
      _correctTrack(track, duration, windowStart, windowSeconds, correction),
    );
    changed = true;
  }
  if (!changed) return (clip: clip, changed: false);
  final newClip = MotionClip(
    id: clip.id,
    skeletonFingerprint: clip.skeletonFingerprint,
    duration: clip.duration,
    tracks: List<MotionTrack>.unmodifiable(correctedTracks),
    curves: clip.curves,
    markers: clip.markers,
    contactWindows: clip.contactWindows,
    rootTrack: clip.rootTrack,
    metadata: clip.metadata,
  );
  validateMotionClip(newClip, skeleton: skeleton);
  return (clip: newClip, changed: true);
}

final class _TrackCorrection {
  const _TrackCorrection({
    required this.isRotation,
    required this.additiveDelta,
    required this.rotationDeltaVector,
    required this.slopeVector,
  });

  final bool isRotation;
  final List<double> additiveDelta;
  final List<double> rotationDeltaVector;
  final List<double> slopeVector;
}

_TrackCorrection? _trackCorrection(MotionTrack track, double duration) {
  final first = _evaluateTrack(track, 0);
  final last = _evaluateTrack(track, duration);
  final isRotation = track.channel == MotionChannel.rotation;
  List<double> delta;
  List<double> deltaVec;
  List<double> slope;
  if (isRotation) {
    final deltaQ = quatNormalize(quatMultiply(first, quatConjugate(last)));
    deltaVec = _rotationVector(deltaQ);
    final maxAngle = math.sqrt(
      deltaVec[0] * deltaVec[0] +
          deltaVec[1] * deltaVec[1] +
          deltaVec[2] * deltaVec[2],
    );
    if (maxAngle < 1e-9) return null;
    delta = const <double>[];
    final eps = math.min(1e-4, duration * 1e-4);
    final startQ = _evaluateTrack(track, eps);
    final endQ = _evaluateTrack(track, duration - eps);
    final startOmega = _angularVelocityBetween(first, startQ, eps);
    final endOmega = _angularVelocityBetween(endQ, last, eps);
    slope = <double>[
      startOmega[0] - endOmega[0],
      startOmega[1] - endOmega[1],
      startOmega[2] - endOmega[2],
    ];
  } else {
    delta = <double>[for (var c = 0; c < first.length; c++) first[c] - last[c]];
    var maxDelta = 0.0;
    for (final value in delta) {
      if (value.abs() > maxDelta) maxDelta = value.abs();
    }
    if (maxDelta < 1e-9) return null;
    deltaVec = const <double>[];
    final eps = math.min(1e-4, duration * 1e-4);
    final startNext = _evaluateTrack(track, eps);
    final endPrev = _evaluateTrack(track, duration - eps);
    slope = <double>[
      for (var c = 0; c < first.length; c++)
        (startNext[c] - first[c]) / eps - (last[c] - endPrev[c]) / eps,
    ];
  }
  return _TrackCorrection(
    isRotation: isRotation,
    additiveDelta: delta,
    rotationDeltaVector: deltaVec,
    slopeVector: slope,
  );
}

double _smoothstep(double u) {
  if (u <= 0) return 0;
  if (u >= 1) return 1;
  return 3 * u * u - 2 * u * u * u;
}

double _h11(double u) => u * u * u - u * u;

List<double> _correctedTrackValue(
  MotionTrack track,
  double time,
  double duration,
  double windowStart,
  double windowSeconds,
  _TrackCorrection correction,
) {
  final original = _evaluateTrack(track, time);
  if (time <= windowStart + _timeEpsilon || windowSeconds <= 0) {
    return original;
  }
  final u = ((time - windowStart) / windowSeconds).clamp(0.0, 1.0);
  final w = _smoothstep(u);
  final h11 = _h11(u);
  if (correction.isRotation) {
    final offset = <double>[
      for (var c = 0; c < 3; c++)
        correction.rotationDeltaVector[c] * w +
            windowSeconds * correction.slopeVector[c] * h11,
    ];
    final correctionQuat = _quatFromRotationVector(offset);
    return List<double>.from(
      quatNormalize(quatMultiply(correctionQuat, original)),
    );
  }
  return <double>[
    for (var c = 0; c < original.length; c++)
      original[c] +
          correction.additiveDelta[c] * w +
          windowSeconds * correction.slopeVector[c] * h11,
  ];
}

MotionTrack _correctTrack(
  MotionTrack track,
  double duration,
  double windowStart,
  double windowSeconds,
  _TrackCorrection correction,
) {
  final times = <double>[];
  final values = <double>[];
  final isCubic = track.interpolation == MotionInterpolation.cubicSpline;
  final n = track.times.length;

  for (var k = 0; k < n; k++) {
    final keyTime = track.times[k];
    if (keyTime < windowStart - _timeEpsilon) {
      times.add(keyTime);
      _appendRawKey(values, track, k);
    }
  }
  final sampleTimes = <double>{windowStart, duration};
  for (var k = 0; k < n; k++) {
    final keyTime = track.times[k];
    if (keyTime > windowStart + _timeEpsilon &&
        keyTime < duration - _timeEpsilon) {
      sampleTimes.add(keyTime);
    }
  }
  for (var k = 1; k <= 8; k++) {
    sampleTimes.add(windowStart + windowSeconds * k / 8);
  }
  final sortedTimes = sampleTimes.where((t) => t >= 0 && t <= duration).toList()
    ..sort();
  final uniqueTimes = <double>[];
  for (final time in sortedTimes) {
    if (uniqueTimes.isNotEmpty &&
        (time - uniqueTimes.last).abs() <= _timeEpsilon) {
      continue;
    }
    uniqueTimes.add(time);
  }
  if (uniqueTimes.isEmpty || uniqueTimes.first > windowStart + _timeEpsilon) {
    uniqueTimes.insert(0, windowStart);
  }
  final eps = math.min(1e-4, math.max(1e-7, windowSeconds * 0.01));
  for (final time in uniqueTimes) {
    final value = _correctedTrackValue(
      track,
      time,
      duration,
      windowStart,
      windowSeconds,
      correction,
    );
    if (isCubic) {
      final before = _correctedTrackValue(
        track,
        math.max(0, time - eps),
        duration,
        windowStart,
        windowSeconds,
        correction,
      );
      final after = _correctedTrackValue(
        track,
        math.min(duration, time + eps),
        duration,
        windowStart,
        windowSeconds,
        correction,
      );
      final span = math.min(duration, time + eps) - math.max(0, time - eps);
      final derivative = span > 0
          ? <double>[
              for (var c = 0; c < value.length; c++)
                (after[c] - before[c]) / span,
            ]
          : List<double>.filled(value.length, 0);
      _appendCubicKey(values, derivative, value, derivative);
    } else {
      values.addAll(value);
    }
    times.add(time);
  }
  return MotionTrack(
    jointIndex: track.jointIndex,
    channel: track.channel,
    interpolation: track.interpolation,
    times: Float64List.fromList(times),
    values: Float64List.fromList(values),
  );
}

// ---------------------------------------------------------------------------
// Metadata helpers
// ---------------------------------------------------------------------------

int? _resolveMetadataRootIndex(
  Map<String, Object?> rootMotion,
  int? fallbackIndex,
  SkeletonDefinition? skeleton,
) {
  if (skeleton == null) return null;
  int? rootIndex;
  final rootJointId = rootMotion['rootJointId'];
  if (rootJointId is String) {
    rootIndex = lookupJointReference(skeleton, rootJointId);
  }
  rootIndex ??= fallbackIndex;
  if (rootIndex == null || rootIndex < 0 || rootIndex >= skeleton.jointCount) {
    return null;
  }
  return rootIndex;
}

void _updateStartTransform(
  Map<String, Object?> rootMotion, {
  required ({List<double> translation, List<double> rotation}) Function(double)
  newClipBuilder,
  required ({List<double> translation, List<double> rotation})? oldStartDelta,
}) {
  final poseAtZero = newClipBuilder(0);
  List<double> translation;
  List<double> rotation;
  if (oldStartDelta != null) {
    final composed = composeRigid(
      oldStartDelta.translation,
      oldStartDelta.rotation,
      poseAtZero.translation,
      poseAtZero.rotation,
    );
    translation = composed.translation;
    rotation = composed.rotation;
  } else {
    translation = poseAtZero.translation;
    rotation = poseAtZero.rotation;
  }
  rootMotion['startTranslation'] = List<double>.unmodifiable(translation);
  rootMotion['startRotation'] = List<double>.unmodifiable(rotation);
}

({List<double> translation, List<double> rotation}) _jointWorldAt({
  required String clipId,
  required SkeletonDefinition skeleton,
  required int rootIndex,
  required List<MotionTrack> tracks,
  required List<ScalarCurve> curves,
  required List<MotionMarker> markers,
  required List<ContactWindow> contactWindows,
  required RootMotionTrack? rootTrack,
  required Map<String, Object?> metadata,
  required double time,
}) {
  final temporary = MotionClip(
    id: clipId,
    skeletonFingerprint: skeleton.fingerprint,
    duration: 1.0,
    tracks: tracks,
    curves: curves,
    markers: markers,
    contactWindows: contactWindows,
    rootTrack: rootTrack,
    metadata: metadata,
  );
  final sampler = ClipSampler(temporary, skeleton: skeleton);
  final local = PoseBuffer(skeleton);
  final component = PoseBuffer(skeleton);
  sampler.sampleAt(local, time);
  local.toComponentSpace(component);
  return (
    translation: List<double>.from(<double>[
      component.translations[rootIndex * 3],
      component.translations[rootIndex * 3 + 1],
      component.translations[rootIndex * 3 + 2],
    ]),
    rotation: List<double>.from(
      quatNormalize(<double>[
        component.rotations[rootIndex * 4],
        component.rotations[rootIndex * 4 + 1],
        component.rotations[rootIndex * 4 + 2],
        component.rotations[rootIndex * 4 + 3],
      ]),
    ),
  );
}

// ---------------------------------------------------------------------------
// Low-level track/curve/root-track evaluation
// ---------------------------------------------------------------------------

List<double> _evaluateTrack(MotionTrack track, double time) {
  final times = track.times;
  final n = times.length;
  final comp = track.componentCount;
  if (n == 0) return List<double>.filled(comp, 0);
  final values = track.values;
  if (track.interpolation == MotionInterpolation.constant || n == 1) {
    return _trackKeyValue(track, 0);
  }
  final k = _locateKey(times, time);
  if (k < 0) return _trackKeyValue(track, 0);
  if (k >= n - 1) return _trackKeyValue(track, n - 1);
  if (time == times[k]) return _trackKeyValue(track, k);
  switch (track.interpolation) {
    case MotionInterpolation.constant:
      return _trackKeyValue(track, 0);
    case MotionInterpolation.step:
      return _trackKeyValue(track, k);
    case MotionInterpolation.linear:
      final u = (time - times[k]) / (times[k + 1] - times[k]);
      final offset0 = k * comp;
      final offset1 = (k + 1) * comp;
      if (track.channel == MotionChannel.rotation) {
        return List<double>.from(
          quatSlerpIntoWrapper(values, offset0, values, offset1, u),
        );
      }
      return <double>[
        for (var c = 0; c < comp; c++)
          values[offset0 + c] + (values[offset1 + c] - values[offset0 + c]) * u,
      ];
    case MotionInterpolation.cubicSpline:
      final dt = times[k + 1] - times[k];
      final u = (time - times[k]) / dt;
      final base0 = k * 3 * comp;
      final base1 = (k + 1) * 3 * comp;
      final result = <double>[];
      for (var c = 0; c < comp; c++) {
        final v0 = values[base0 + comp + c];
        final out0 = values[base0 + 2 * comp + c];
        final v1 = values[base1 + comp + c];
        final in1 = values[base1 + c];
        result.add(_hermite(v0, out0, v1, in1, dt, u));
      }
      if (track.channel == MotionChannel.rotation) {
        return List<double>.from(quatNormalize(result));
      }
      return result;
  }
}

List<double> _trackKeyValue(MotionTrack track, int key) {
  final comp = track.componentCount;
  final stride = track.valueStride;
  final offset =
      key * stride +
      (track.interpolation == MotionInterpolation.cubicSpline ? comp : 0);
  final result = List<double>.generate(
    comp,
    (c) => track.values[offset + c],
    growable: false,
  );
  if (track.channel == MotionChannel.rotation) {
    return List<double>.from(quatNormalize(result));
  }
  return result;
}

List<double> quatSlerpIntoWrapper(
  Float64List values,
  int offset0,
  Float64List other,
  int offset1,
  double u,
) {
  return List<double>.from(
    quatSlerp(
      <double>[
        values[offset0],
        values[offset0 + 1],
        values[offset0 + 2],
        values[offset0 + 3],
      ],
      <double>[
        other[offset1],
        other[offset1 + 1],
        other[offset1 + 2],
        other[offset1 + 3],
      ],
      u,
    ),
  );
}

double _hermite(
  double v0,
  double out0,
  double v1,
  double in1,
  double dt,
  double u,
) {
  final u2 = u * u;
  final u3 = u2 * u;
  final h00 = 2 * u3 - 3 * u2 + 1;
  final h10 = u3 - 2 * u2 + u;
  final h01 = -2 * u3 + 3 * u2;
  final h11 = u3 - u2;
  return h00 * v0 + dt * h10 * out0 + h01 * v1 + dt * h11 * in1;
}

int _locateKey(Float64List times, double time) {
  final n = times.length;
  if (n == 0) return -1;
  if (time < times[0]) return -1;
  if (time >= times[n - 1]) return n - 1;
  var lo = 0;
  var hi = n - 1;
  var result = -1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    if (times[mid] <= time) {
      result = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return result;
}

List<double> _leftDerivativeAt(MotionTrack track, double time) {
  if (track.interpolation != MotionInterpolation.cubicSpline) {
    return List<double>.filled(track.componentCount, 0);
  }
  return _cubicDerivativeAt(track, time: time, left: true);
}

List<double> _rightDerivativeAt(MotionTrack track, double time) {
  if (track.interpolation != MotionInterpolation.cubicSpline) {
    return List<double>.filled(track.componentCount, 0);
  }
  return _cubicDerivativeAt(track, time: time, left: false);
}

List<double> _cubicDerivativeAt(
  MotionTrack track, {
  required double time,
  required bool left,
}) {
  final times = track.times;
  final n = times.length;
  final comp = track.componentCount;
  if (n < 2) return List<double>.filled(comp, 0);
  if (time < times[0] - _timeEpsilon || time > times[n - 1] + _timeEpsilon) {
    return List<double>.filled(comp, 0);
  }
  if (left && (time - times[0]).abs() <= _timeEpsilon) {
    return List<double>.filled(comp, 0);
  }
  if (!left && (time - times[n - 1]).abs() <= _timeEpsilon) {
    return List<double>.filled(comp, 0);
  }
  // Find an adjacent key pair around the sample time.
  int k;
  if (time <= times[0]) {
    k = 0;
  } else if (time >= times[n - 1]) {
    k = n - 2;
  } else {
    final located = _locateKey(times, time);
    if (left && located >= 0 && times[located] == time && located > 0) {
      k = located - 1;
    } else if (located < n - 1) {
      k = located;
    } else {
      k = n - 2;
    }
  }
  final dt = times[k + 1] - times[k];
  final u = ((time - times[k]) / dt).clamp(0.0, 1.0);
  final base0 = k * 3 * comp;
  final base1 = (k + 1) * 3 * comp;
  final values = track.values;
  final u2 = u * u;
  final dh00 = 6 * u2 - 6 * u;
  final dh10 = 3 * u2 - 4 * u + 1;
  final dh01 = -6 * u2 + 6 * u;
  final dh11 = 3 * u2 - 2 * u;
  return <double>[
    for (var c = 0; c < comp; c++)
      (dh00 * values[base0 + comp + c] +
              dt * dh10 * values[base0 + 2 * comp + c] +
              dh01 * values[base1 + comp + c] +
              dt * dh11 * values[base1 + c]) /
          dt,
  ];
}

List<double> _leftDerivativeAtTrackPeriodic(
  MotionTrack track,
  double contact,
  double duration,
) {
  if (track.interpolation != MotionInterpolation.cubicSpline) {
    return List<double>.filled(track.componentCount, 0);
  }
  if (contact > _timeEpsilon) {
    return _leftDerivativeAt(track, contact);
  }
  final times = track.times;
  if (times.isEmpty ||
      duration < times.first - _timeEpsilon ||
      duration > times.last + _timeEpsilon) {
    return List<double>.filled(track.componentCount, 0);
  }
  return _cubicDerivativeAt(track, time: duration, left: true);
}

double _evaluateCurve(ScalarCurve curve, double time) {
  final times = curve.times;
  final n = times.length;
  if (n == 0) return 0;
  if (curve.interpolation == MotionInterpolation.constant || n == 1) {
    return _curveKeyValue(curve, 0);
  }
  final k = _locateKey(times, time);
  if (k < 0) return _curveKeyValue(curve, 0);
  if (k >= n - 1) return _curveKeyValue(curve, n - 1);
  if (time == times[k]) return _curveKeyValue(curve, k);
  switch (curve.interpolation) {
    case MotionInterpolation.constant:
      return curve.values[0];
    case MotionInterpolation.step:
      final base =
          k * (curve.interpolation == MotionInterpolation.cubicSpline ? 3 : 1);
      return curve.values[base];
    case MotionInterpolation.linear:
      final u = (time - times[k]) / (times[k + 1] - times[k]);
      return curve.values[k] + (curve.values[k + 1] - curve.values[k]) * u;
    case MotionInterpolation.cubicSpline:
      final dt = times[k + 1] - times[k];
      final u = (time - times[k]) / dt;
      return _hermite(
        curve.values[k * 3 + 1],
        curve.values[k * 3 + 2],
        curve.values[(k + 1) * 3 + 1],
        curve.values[(k + 1) * 3],
        dt,
        u,
      );
  }
}

double _curveKeyValue(ScalarCurve curve, int key) {
  if (curve.interpolation == MotionInterpolation.cubicSpline) {
    return curve.values[key * 3 + 1];
  }
  return curve.values[key];
}

double _leftCurveDerivativeAt(ScalarCurve curve, double time) {
  if (curve.interpolation != MotionInterpolation.cubicSpline) return 0;
  return _cubicCurveDerivativeAt(curve, time: time, left: true);
}

double _rightCurveDerivativeAt(ScalarCurve curve, double time) {
  if (curve.interpolation != MotionInterpolation.cubicSpline) return 0;
  return _cubicCurveDerivativeAt(curve, time: time, left: false);
}

double _cubicCurveDerivativeAt(
  ScalarCurve curve, {
  required double time,
  required bool left,
}) {
  final times = curve.times;
  final n = times.length;
  if (n < 2) return 0;
  if (time < times[0] - _timeEpsilon || time > times[n - 1] + _timeEpsilon) {
    return 0;
  }
  if (left && (time - times[0]).abs() <= _timeEpsilon) {
    return 0;
  }
  if (!left && (time - times[n - 1]).abs() <= _timeEpsilon) {
    return 0;
  }
  int k;
  if (time <= times[0]) {
    k = 0;
  } else if (time >= times[n - 1]) {
    k = n - 2;
  } else {
    final located = _locateKey(times, time);
    if (left && located >= 0 && times[located] == time && located > 0) {
      k = located - 1;
    } else if (located < n - 1) {
      k = located;
    } else {
      k = n - 2;
    }
  }
  final dt = times[k + 1] - times[k];
  final u = ((time - times[k]) / dt).clamp(0.0, 1.0);
  final u2 = u * u;
  final dh00 = 6 * u2 - 6 * u;
  final dh10 = 3 * u2 - 4 * u + 1;
  final dh01 = -6 * u2 + 6 * u;
  final dh11 = 3 * u2 - 2 * u;
  final v0 = curve.values[k * 3 + 1];
  final out0 = curve.values[k * 3 + 2];
  final v1 = curve.values[(k + 1) * 3 + 1];
  final in1 = curve.values[(k + 1) * 3];
  return (dh00 * v0 + dt * dh10 * out0 + dh01 * v1 + dt * dh11 * in1) / dt;
}

double _leftCurveDerivativeAtPeriodic(
  ScalarCurve curve,
  double contact,
  double duration,
) {
  if (curve.interpolation != MotionInterpolation.cubicSpline) return 0;
  if (contact > _timeEpsilon) {
    return _leftCurveDerivativeAt(curve, contact);
  }
  final times = curve.times;
  if (times.isEmpty ||
      duration < times.first - _timeEpsilon ||
      duration > times.last + _timeEpsilon) {
    return 0;
  }
  return _cubicCurveDerivativeAt(curve, time: duration, left: true);
}

({List<double> translation, List<double> rotation}) _sampleRootTrack(
  RootMotionTrack rt,
  double time,
) {
  final n = rt.times.length;
  if (n == 0) {
    return (
      translation: const <double>[0, 0, 0],
      rotation: const <double>[0, 0, 0, 1],
    );
  }
  if (n == 1) {
    return (
      translation: <double>[
        rt.translations[0],
        rt.translations[1],
        rt.translations[2],
      ],
      rotation: List<double>.from(
        quatNormalize(<double>[
          rt.rotations[0],
          rt.rotations[1],
          rt.rotations[2],
          rt.rotations[3],
        ]),
      ),
    );
  }
  if (time <= rt.times[0]) {
    return _rootTrackKey(rt, 0);
  }
  if (time >= rt.times[n - 1]) {
    return _rootTrackKey(rt, n - 1);
  }
  final k = _locateKey(rt.times, time);
  if (k < 0) return _rootTrackKey(rt, 0);
  if (k >= n - 1) return _rootTrackKey(rt, n - 1);
  if (time == rt.times[k]) return _rootTrackKey(rt, k);
  final u = (time - rt.times[k]) / (rt.times[k + 1] - rt.times[k]);
  final t0 = _rootTrackKey(rt, k);
  final t1 = _rootTrackKey(rt, k + 1);
  return (
    translation: <double>[
      for (var c = 0; c < 3; c++)
        t0.translation[c] + (t1.translation[c] - t0.translation[c]) * u,
    ],
    rotation: List<double>.from(quatSlerp(t0.rotation, t1.rotation, u)),
  );
}

({List<double> translation, List<double> rotation}) _rootTrackKey(
  RootMotionTrack rt,
  int key,
) {
  return (
    translation: <double>[
      rt.translations[key * 3],
      rt.translations[key * 3 + 1],
      rt.translations[key * 3 + 2],
    ],
    rotation: List<double>.from(
      quatNormalize(<double>[
        rt.rotations[key * 4],
        rt.rotations[key * 4 + 1],
        rt.rotations[key * 4 + 2],
        rt.rotations[key * 4 + 3],
      ]),
    ),
  );
}

void _appendRawKey(List<double> values, MotionTrack track, int key) {
  final stride = track.valueStride;
  final offset = key * stride;
  for (var c = 0; c < stride; c++) {
    values.add(track.values[offset + c]);
  }
}

List<double> _rawKeyValueList(MotionTrack track, int key) {
  final stride = track.valueStride;
  final offset = key * stride;
  return <double>[for (var c = 0; c < stride; c++) track.values[offset + c]];
}

void _appendCubicKey(
  List<double> values,
  List<double> inTangent,
  List<double> value,
  List<double> outTangent,
) {
  values.addAll(inTangent);
  values.addAll(value);
  values.addAll(outTangent);
}

List<double> _cubicKeyValues(
  List<double> inTangent,
  List<double> value,
  List<double> outTangent,
) {
  return <double>[...inTangent, ...value, ...outTangent];
}

List<double> bodyValuesOf(List<double> value) => List<double>.of(value);

Diagnostic _diag(
  String code,
  String message, {
  required String resourceId,
  DiagnosticSeverity severity = DiagnosticSeverity.error,
  String? fieldPath,
  String? remediation,
}) {
  return Diagnostic(
    stage: _stage,
    code: code,
    severity: severity,
    message: message,
    resourceId: resourceId,
    fieldPath: fieldPath,
    remediation: remediation,
  );
}

SceneLocomotionException _exception(
  String code,
  String message, {
  String? resourceId,
  String? fieldPath,
  String? remediation,
}) {
  return SceneLocomotionException(<Diagnostic>[
    Diagnostic(
      stage: _stage,
      code: code,
      severity: DiagnosticSeverity.error,
      message: message,
      resourceId: resourceId,
      fieldPath: fieldPath,
      remediation: remediation,
    ),
  ], message: message);
}
