/// SL-015 motion compression and measured decode reporting.
///
/// [MotionCompressor] wraps the portable codec 2 compression engine
/// ([MotionClipCompression]) and codec ([MotionClipCodec.encodeCompressed]) so
/// the authoring pipeline can compress clips, decode them back through the
/// production path and report measured world/angular/scale/root errors, key
/// counts, bytes and cold/warm decode cost.
library;

import 'dart:typed_data';

import '../animation/motion_clip.dart';
import '../animation/motion_clip_decode.dart';
import '../animation/pose_buffer.dart';
import '../core/diagnostics.dart';
import '../serialization/motion_clip_codec.dart';
import '../skeleton/skeleton_definition.dart';

export '../animation/motion_clip_decode.dart'
    show CompressionProfile, CompressionSettings;

/// Measured compression outcome for one clip.
final class CompressionReport {
  const CompressionReport({
    required this.clipId,
    required this.codec,
    required this.originalBytes,
    required this.outputBytes,
    required this.originalKeyCount,
    required this.retainedKeyCount,
    required this.worstWorldErrorMetres,
    required this.peakErrorMetres,
    required this.rmsErrorMetres,
    this.worstJoint,
    this.worstTimeSeconds,
    this.decodeSampleMicroseconds = 0,
    this.diagnostics = const <Diagnostic>[],
    this.metadata = const <String, Object?>{},
  });

  final String clipId;

  /// Codec identifier written by this profile (`slmotion-codec-2`).
  final String codec;
  final int originalBytes;
  final int outputBytes;
  final int originalKeyCount;
  final int retainedKeyCount;
  final double worstWorldErrorMetres;

  /// Peak world-space position error; equal to [worstWorldErrorMetres].
  final double peakErrorMetres;
  final double rmsErrorMetres;
  final String? worstJoint;
  final double? worstTimeSeconds;

  /// Cold decode + first sample cost in microseconds (averaged over a batch).
  final int decodeSampleMicroseconds;
  final List<Diagnostic> diagnostics;
  final Map<String, Object?> metadata;

  Map<String, Object?> toJson() => <String, Object?>{
    'clipId': clipId,
    'codec': codec,
    'originalBytes': originalBytes,
    'outputBytes': outputBytes,
    'originalKeyCount': originalKeyCount,
    'retainedKeyCount': retainedKeyCount,
    'worstWorldErrorMetres': worstWorldErrorMetres,
    'peakErrorMetres': peakErrorMetres,
    'rmsErrorMetres': rmsErrorMetres,
    'worstJoint': worstJoint,
    'worstTimeSeconds': worstTimeSeconds,
    'decodeSampleMicroseconds': decodeSampleMicroseconds,
    'diagnostics': <Object?>[
      for (final diagnostic in diagnostics) diagnostic.toJson(),
    ],
    'metadata': metadata,
  };
}

/// Compressed payload, report and reconstructed clip.
final class CompressionResult {
  const CompressionResult({
    required this.payload,
    required this.report,
    required this.clip,
  });

  final Uint8List payload;
  final CompressionReport report;

  /// Decoded reconstructed clip (the same clip [MotionCompressor.decode]
  /// returns for [payload]).
  final MotionClip clip;
}

/// Compresses motion clips with measured error budgets.
final class MotionCompressor {
  MotionCompressor._();

  /// Codec identifier reported by [compression].
  static const String codecId = 'slmotion-codec-2';

  /// Compresses [clip], decodes the resulting codec 2 payload through
  /// [MotionClipCodec.decode] and measures reconstruction errors over source
  /// key times, between-key midpoints and a 120 Hz probe grid.
  ///
  /// Throws a [SceneLocomotionException] (`compression.budget_unreachable`) if
  /// the measured reconstruction exceeds [settings], so a budget violation is
  /// never silently accepted.
  static CompressionResult compress({
    required MotionClip clip,
    required SkeletonDefinition skeleton,
    CompressionSettings settings = const CompressionSettings(),
  }) {
    final originalBytes = MotionClipCodec.encode(clip).length;
    final payload = MotionClipCodec.encodeCompressed(
      clip,
      skeleton: skeleton,
      settings: settings,
    );
    final decoded = MotionClipCodec.decode(payload, skeleton: skeleton);
    final summary = evaluateMotionClipErrors(
      original: clip,
      reconstructed: decoded,
      skeleton: skeleton,
      samplesPerSecond: 120,
    );
    if (!summary.withinBudgets(settings, skeleton)) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: 'compression',
          code: 'compression.budget_unreachable',
          severity: DiagnosticSeverity.error,
          message:
              'Reconstructed clip "${clip.id}" exceeds the configured budgets '
              '(worst ${summary.worstWorldErrorMetres} m at '
              '${summary.worstJointId} t=${summary.worstTimeSeconds} s, '
              'angular ${summary.worstAngularErrorDegrees} deg, scale '
              '${summary.worstScaleError}).',
          resourceId: clip.id,
        ),
      ], message: 'Compression budget not met.');
    }
    final body = MotionClipDecode.readBody(payload);
    final rowByKey = <String, Map<String, Object?>>{
      for (final row in body.describeTracks())
        '${row['jointIndex']}:${row['channel']}': row,
    };
    final trackRows = <Map<String, Object?>>[];
    var originalKeyCount = 0;
    var retainedKeyCount = 0;
    for (final track in clip.tracks) {
      final key = '${track.jointIndex}:${track.channel.name}';
      final row = rowByKey[key];
      final retained = row == null ? 0 : row['keys']! as int;
      originalKeyCount += track.keyCount;
      retainedKeyCount += retained;
      trackRows.add(<String, Object?>{
        'jointIndex': track.jointIndex,
        'jointId': skeleton[track.jointIndex].id,
        'channel': track.channel.name,
        'interpolation': track.interpolation.name,
        'originalKeys': track.keyCount,
        'retainedKeys': retained,
        'storage': row == null ? 'omitted' : row['storage'],
        'precisionBits': row == null ? 0 : row['precisionBits'],
        'omitted': row == null,
      });
    }

    final sampleTime = clip.duration > 0 ? clip.duration * 0.5 : 0.0;
    final buffer = PoseBuffer(skeleton);
    for (var i = 0; i < 2; i++) {
      CompressedClipDecoder(
        payload,
        skeleton: skeleton,
      ).sampleInto(buffer, sampleTime);
    }
    const coldIterations = 25;
    final coldWatch = Stopwatch()..start();
    for (var i = 0; i < coldIterations; i++) {
      CompressedClipDecoder(
        payload,
        skeleton: skeleton,
      ).sampleInto(buffer, sampleTime);
    }
    coldWatch.stop();
    final decodeSampleMicroseconds =
        coldWatch.elapsedMicroseconds ~/ coldIterations;
    final warmDecoder = CompressedClipDecoder(payload, skeleton: skeleton);
    for (var i = 0; i < 100; i++) {
      warmDecoder.sampleInto(buffer, sampleTime);
    }
    const warmIterations = 2000;
    final warmWatch = Stopwatch()..start();
    for (var i = 0; i < warmIterations; i++) {
      final time = clip.duration > 0 ? (i % 997) / 997 * clip.duration : 0.0;
      warmDecoder.sampleInto(buffer, time);
    }
    warmWatch.stop();

    final reduction = originalBytes == 0
        ? 0.0
        : (originalBytes - payload.length) / originalBytes;
    final report = CompressionReport(
      clipId: clip.id,
      codec: codecId,
      originalBytes: originalBytes,
      outputBytes: payload.length,
      originalKeyCount: originalKeyCount,
      retainedKeyCount: retainedKeyCount,
      worstWorldErrorMetres: summary.worstWorldErrorMetres,
      peakErrorMetres: summary.peakErrorMetres,
      rmsErrorMetres: summary.rmsErrorMetres,
      worstJoint: summary.worstJointId,
      worstTimeSeconds: summary.worstTimeSeconds,
      decodeSampleMicroseconds: decodeSampleMicroseconds,
      metadata: <String, Object?>{
        'codecId': 2,
        'profile': settings.profile.name,
        'settings': <String, Object?>{
          'profile': settings.profile.name,
          'maxWristFootHeadErrorMetres': settings.maxWristFootHeadErrorMetres,
          'maxOtherErrorMetres': settings.maxOtherErrorMetres,
          'maxAngularErrorDegrees': settings.maxAngularErrorDegrees,
          'maxScaleError': settings.maxScaleError,
          'maxRootErrorMetresPerCycle': settings.maxRootErrorMetresPerCycle,
          'removeConstantChannels': settings.removeConstantChannels,
          'removeRedundantKeys': settings.removeRedundantKeys,
        },
        'probeCount': summary.probeCount,
        'probeSamplesPerSecond': 120,
        'worstEffectorErrorMetres': summary.worstEffectorErrorMetres,
        'worstOtherErrorMetres': summary.worstOtherErrorMetres,
        'worstAngularErrorDegrees': summary.worstAngularErrorDegrees,
        'worstAngularJointId': summary.worstAngularJointIndex == null
            ? null
            : skeleton[summary.worstAngularJointIndex!].id,
        'worstAngularTimeSeconds': summary.worstAngularTimeSeconds,
        'worstScaleError': summary.worstScaleError,
        'worstScaleJointId': summary.worstScaleJointIndex == null
            ? null
            : skeleton[summary.worstScaleJointIndex!].id,
        'worstScaleTimeSeconds': summary.worstScaleTimeSeconds,
        'worstLocalTranslationErrorMetres':
            summary.worstLocalTranslationErrorMetres,
        'worstRootErrorMetres': summary.worstRootErrorMetres,
        'worstRootCycleErrorMetres': summary.worstRootCycleErrorMetres,
        'worstRootTrackErrorMetres': summary.worstRootTrackErrorMetres,
        'perJointMaxWorldErrorMetres': <String, Object?>{
          for (var j = 0; j < skeleton.jointCount; j++)
            skeleton[j].id: summary.maxWorldErrorPerJoint[j],
        },
        'tracks': trackRows,
        'bodyQuantizedTrackCount': body.quantizedTrackCount,
        'bodyF64TrackCount': body.f64TrackCount,
        'sizeReductionFraction': reduction,
        'decodeSampleIterations': coldIterations,
        'decodeSampleMethod':
            'cold CompressedClipDecoder(payload)+sampleInto averaged over '
            '$coldIterations iterations',
        'warmSampleNanosecondsPerSample':
            warmWatch.elapsedMicroseconds * 1000 / warmIterations,
        'warmSampleIterations': warmIterations,
      },
    );
    return CompressionResult(payload: payload, report: report, clip: decoded);
  }

  /// Returns only the codec 2 payload bytes for [clip].
  static Uint8List encode({
    required MotionClip clip,
    required SkeletonDefinition skeleton,
    CompressionSettings settings = const CompressionSettings(),
  }) => MotionClipCodec.encodeCompressed(
    clip,
    skeleton: skeleton,
    settings: settings,
  );

  /// Decodes a payload through the production codec dispatch.
  static MotionClip decode(
    Uint8List payload, {
    required SkeletonDefinition skeleton,
  }) => MotionClipCodec.decode(payload, skeleton: skeleton);
}
