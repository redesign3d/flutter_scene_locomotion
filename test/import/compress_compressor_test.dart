import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip_decode.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_math.dart';
import 'package:flutter_scene_locomotion/src/import/compress.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_clip_codec.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import '../../benchmarks/compression/corpus.dart';

// ---------------------------------------------------------------------------
// Independent test-side measurement (separate from production error summary)
// ---------------------------------------------------------------------------

List<double> _independentProbeTimes(MotionClip clip, int samplesPerSecond) {
  final times = <double>{0.0, clip.duration};
  for (final track in clip.tracks) {
    for (var i = 0; i < track.times.length; i++) {
      times.add(track.times[i]);
      if (i + 1 < track.times.length) {
        times.add((track.times[i] + track.times[i + 1]) * 0.5);
      }
    }
  }
  if (clip.duration > 0) {
    final count = (clip.duration * samplesPerSecond).ceil();
    for (var i = 0; i <= count; i++) {
      final time = i / samplesPerSecond;
      if (time <= clip.duration) times.add(time);
    }
  }
  return times.toList()..sort();
}

bool _isEffectorJoint(SkeletonJoint joint) {
  final text = '${joint.id} ${joint.name} ${joint.tags.join(' ')}'
      .toLowerCase();
  for (final token in <String>[
    'wrist',
    'hand',
    'foot',
    'ankle',
    'toe',
    'head',
    'effector',
  ]) {
    if (text.contains(token)) return true;
  }
  return false;
}

double _independentAngleDegrees(Float64List a, int ao, Float64List b, int bo) {
  double norm(Float64List v, int o) {
    final x = v[o], y = v[o + 1], z = v[o + 2], w = v[o + 3];
    return math.sqrt(x * x + y * y + z * z + w * w);
  }

  final na = norm(a, ao);
  final nb = norm(b, bo);
  final ax = a[ao] / na, ay = a[ao + 1] / na, az = a[ao + 2] / na;
  final aw = a[ao + 3] / na;
  var bx = b[bo] / nb, by = b[bo + 1] / nb, bz = b[bo + 2] / nb;
  var bw = b[bo + 3] / nb;
  final dot = ax * bx + ay * by + az * bz + aw * bw;
  if (dot < 0) {
    bx = -bx;
    by = -by;
    bz = -bz;
    bw = -bw;
  }
  final dx = ax - bx, dy = ay - by, dz = az - bz, dw = aw - bw;
  final sx = ax + bx, sy = ay + by, sz = az + bz, sw = aw + bw;
  final diff = math.sqrt(dx * dx + dy * dy + dz * dz + dw * dw);
  final sum = math.sqrt(sx * sx + sy * sy + sz * sz + sw * sw);
  return 4 * math.atan2(diff, sum) * 180 / math.pi;
}

void _computeWorld(
  PoseBuffer pose,
  SkeletonDefinition skeleton,
  Float64List matrices,
  Float64List temp,
) {
  for (var j = 0; j < skeleton.jointCount; j++) {
    composeTrsMatrixInto(
      pose.translations,
      j * 3,
      pose.rotations,
      j * 4,
      pose.scales,
      j * 3,
      temp,
      0,
    );
    final parent = skeleton[j].parent;
    if (parent < 0) {
      matrices.setRange(j * 16, j * 16 + 16, temp);
    } else {
      multiplyMatrix4Into(matrices, parent * 16, temp, 0, matrices, j * 16);
    }
  }
}

final class _ErrorRecord {
  _ErrorRecord({
    required this.worstWorld,
    required this.worstEffector,
    required this.worstOther,
    required this.worstAngularDegrees,
    required this.worstScale,
    required this.worstRoot,
    required this.worstRootCycle,
    required this.rms,
    required this.probeCount,
  });

  final double worstWorld;
  final double worstEffector;
  final double worstOther;
  final double worstAngularDegrees;
  final double worstScale;
  final double worstRoot;
  final double worstRootCycle;
  final double rms;
  final int probeCount;
}

_ErrorRecord _measureIndependent({
  required MotionClip original,
  required SkeletonDefinition skeleton,
  required void Function(PoseBuffer output, double time) sampleReconstructed,
  int samplesPerSecond = 120,
  List<double>? probeTimes,
}) {
  final probes =
      probeTimes ?? _independentProbeTimes(original, samplesPerSecond);
  final sampler = ClipSampler(original, skeleton: skeleton);
  final poseA = PoseBuffer(skeleton);
  final poseB = PoseBuffer(skeleton);
  final matsA = Float64List(skeleton.jointCount * 16);
  final matsB = Float64List(skeleton.jointCount * 16);
  final temp = Float64List(16);
  final roots = skeleton.roots.toSet();
  final effector = List<bool>.generate(
    skeleton.jointCount,
    (j) => _isEffectorJoint(skeleton[j]),
  );
  var worstWorld = 0.0;
  var worstEffector = 0.0;
  var worstOther = 0.0;
  var worstAngular = 0.0;
  var worstScale = 0.0;
  var worstRoot = 0.0;
  var sumSquares = 0.0;
  var count = 0;
  final startA = <int, List<double>>{};
  final startB = <int, List<double>>{};
  final endA = <int, List<double>>{};
  final endB = <int, List<double>>{};
  for (final time in probes) {
    sampler.sampleAt(poseA, time);
    sampleReconstructed(poseB, time);
    _computeWorld(poseA, skeleton, matsA, temp);
    _computeWorld(poseB, skeleton, matsB, temp);
    for (var j = 0; j < skeleton.jointCount; j++) {
      final o = j * 16 + 12;
      final dx = matsA[o] - matsB[o];
      final dy = matsA[o + 1] - matsB[o + 1];
      final dz = matsA[o + 2] - matsB[o + 2];
      final distance = math.sqrt(dx * dx + dy * dy + dz * dz);
      expect(distance.isFinite, isTrue, reason: 'non-finite world error j=$j');
      if (distance > worstWorld) worstWorld = distance;
      if (effector[j] && distance > worstEffector) worstEffector = distance;
      if (!effector[j] && !roots.contains(j) && distance > worstOther) {
        worstOther = distance;
      }
      if (roots.contains(j)) {
        if (distance > worstRoot) worstRoot = distance;
        if (time == 0) {
          startA[j] = <double>[matsA[o], matsA[o + 1], matsA[o + 2]];
          startB[j] = <double>[matsB[o], matsB[o + 1], matsB[o + 2]];
        }
        if (time == original.duration) {
          endA[j] = <double>[matsA[o], matsA[o + 1], matsA[o + 2]];
          endB[j] = <double>[matsB[o], matsB[o + 1], matsB[o + 2]];
        }
      }
      final angle = _independentAngleDegrees(
        poseA.rotations,
        j * 4,
        poseB.rotations,
        j * 4,
      );
      expect(angle.isFinite, isTrue);
      if (angle > worstAngular) worstAngular = angle;
      for (var c = 0; c < 3; c++) {
        final scaleDiff = (poseA.scales[j * 3 + c] - poseB.scales[j * 3 + c])
            .abs();
        if (scaleDiff > worstScale) worstScale = scaleDiff;
      }
      expect(scaleDiffFinite(poseA, poseB, j), isTrue);
      sumSquares += distance * distance;
      count++;
    }
  }
  var worstRootCycle = 0.0;
  for (final root in roots) {
    final a0 = startA[root], a1 = endA[root];
    final b0 = startB[root], b1 = endB[root];
    if (a0 == null || a1 == null || b0 == null || b1 == null) continue;
    for (var c = 0; c < 3; c++) {
      final expected = a1[c] - a0[c];
      final actual = b1[c] - b0[c];
      final diff = (actual - expected).abs();
      if (diff > worstRootCycle) worstRootCycle = diff;
    }
  }
  return _ErrorRecord(
    worstWorld: worstWorld,
    worstEffector: worstEffector,
    worstOther: worstOther,
    worstAngularDegrees: worstAngular,
    worstScale: worstScale,
    worstRoot: worstRoot,
    worstRootCycle: worstRootCycle,
    rms: count == 0 ? 0 : math.sqrt(sumSquares / count),
    probeCount: probes.length,
  );
}

bool scaleDiffFinite(PoseBuffer a, PoseBuffer b, int joint) {
  for (var c = 0; c < 3; c++) {
    if (!(a.scales[joint * 3 + c] - b.scales[joint * 3 + c]).isFinite) {
      return false;
    }
  }
  return true;
}

void _expectBudgets(
  _ErrorRecord errors, {
  double effector = 0.003,
  double other = 0.005,
  double angularDegrees = 0.5,
  double scale = 0.001,
  double root = 0.001,
}) {
  expect(
    errors.worstEffector,
    lessThanOrEqualTo(effector),
    reason: 'effector world error ${errors.worstEffector} > $effector',
  );
  expect(
    errors.worstOther,
    lessThanOrEqualTo(other),
    reason: 'other world error ${errors.worstOther} > $other',
  );
  expect(
    errors.worstWorld,
    lessThanOrEqualTo(other),
    reason: 'overall world error ${errors.worstWorld} > $other',
  );
  expect(
    errors.worstAngularDegrees,
    lessThanOrEqualTo(angularDegrees),
    reason: 'angular error ${errors.worstAngularDegrees} > $angularDegrees',
  );
  expect(
    errors.worstScale,
    lessThanOrEqualTo(scale),
    reason: 'scale error ${errors.worstScale} > $scale',
  );
  expect(
    errors.worstRoot,
    lessThanOrEqualTo(root),
    reason: 'root error ${errors.worstRoot} > $root',
  );
  expect(
    errors.worstRootCycle,
    lessThanOrEqualTo(root),
    reason: 'root cycle error ${errors.worstRootCycle} > $root',
  );
}

MotionTrack? _findTrack(
  MotionClip clip,
  SkeletonDefinition skeleton,
  String jointId,
  MotionChannel channel,
) {
  final joint = skeleton.indexOfId(jointId)!;
  for (final track in clip.tracks) {
    if (track.jointIndex == joint && track.channel == channel) return track;
  }
  return null;
}

List<Map<String, Object?>> _rows(CompressionReport report) =>
    (report.metadata['tracks']! as List).cast<Map<String, Object?>>();

Map<String, Object?> _row(
  CompressionReport report,
  String jointId,
  String channel,
) => _rows(
  report,
).firstWhere((row) => row['jointId'] == jointId && row['channel'] == channel);

void _expectMetadataExact(MotionClip original, MotionClip decoded) {
  expect(decoded.id, original.id);
  expect(decoded.skeletonFingerprint, original.skeletonFingerprint);
  expect(decoded.duration, original.duration);
  expect(decoded.metadata, original.metadata);
  expect(decoded.curves.length, original.curves.length);
  for (var i = 0; i < original.curves.length; i++) {
    final a = original.curves[i];
    final b = decoded.curves[i];
    expect(b.id, a.id);
    expect(b.interpolation, a.interpolation);
    expect(b.times, a.times);
    expect(b.values, a.values);
  }
  expect(decoded.markers.length, original.markers.length);
  for (var i = 0; i < original.markers.length; i++) {
    final a = original.markers[i];
    final b = decoded.markers[i];
    expect(b.id, a.id);
    expect(b.time, a.time);
    expect(b.bone, a.bone);
    expect(b.side, a.side);
    expect(b.confidence, a.confidence);
    expect(b.metadata, a.metadata);
  }
  expect(decoded.contactWindows.length, original.contactWindows.length);
  for (var i = 0; i < original.contactWindows.length; i++) {
    final a = original.contactWindows[i];
    final b = decoded.contactWindows[i];
    expect(b.id, a.id);
    expect(b.side, a.side);
    expect(b.startTime, a.startTime);
    expect(b.endTime, a.endTime);
    expect(b.loaded, a.loaded);
  }
  final aRoot = original.rootTrack;
  final bRoot = decoded.rootTrack;
  if (aRoot == null) {
    expect(bRoot, isNull);
  } else {
    expect(bRoot, isNotNull);
    expect(bRoot!.jointIndex, aRoot.jointIndex);
    expect(bRoot.times, aRoot.times);
    expect(bRoot.translations, aRoot.translations);
    expect(bRoot.rotations, aRoot.rotations);
  }
}

List<double> _localExtremumTimes(MotionTrack track, int component) {
  final stride = track.valueStride;
  final times = <double>[];
  for (var i = 1; i + 1 < track.keyCount; i++) {
    final prev = track.values[(i - 1) * stride + component];
    final cur = track.values[i * stride + component];
    final next = track.values[(i + 1) * stride + component];
    final a = cur - prev;
    final b = next - cur;
    if (a != 0 && b != 0 && a.sign != b.sign) times.add(track.times[i]);
  }
  return times;
}

bool _containsTime(Float64List times, double target) {
  for (final time in times) {
    if ((time - target).abs() <= 1e-12) return true;
  }
  return false;
}

bool _isConstantTrack(MotionTrack track) {
  if (track.interpolation == MotionInterpolation.constant ||
      track.keyCount <= 1) {
    return true;
  }
  final stride = track.valueStride;
  for (var k = 1; k < track.keyCount; k++) {
    for (var c = 0; c < stride; c++) {
      if (track.values[k * stride + c] != track.values[c]) return false;
    }
  }
  return true;
}

void main() {
  late SkeletonDefinition skeleton;
  setUp(() => skeleton = buildCompressionSkeleton());

  test(
    'reference corpus meets world, angular, scale and root budgets and preserves metadata',
    () {
      final corpus = buildCompressionCorpus(skeleton);
      expect(corpus.map((clip) => clip.id), <String>[
        'redundant_linear',
        'high_frequency',
        'walk_loop',
        'scale_motion',
      ]);
      for (final clip in corpus) {
        final result = MotionCompressor.compress(
          clip: clip,
          skeleton: skeleton,
        );
        final report = result.report;
        expect(report.clipId, clip.id);
        expect(report.codec, MotionCompressor.codecId);
        expect(report.originalBytes, MotionClipCodec.encode(clip).length);
        expect(report.outputBytes, result.payload.length);
        expect(report.outputBytes, lessThan(report.originalBytes));
        expect(report.worstWorldErrorMetres.isFinite, isTrue);
        expect(report.peakErrorMetres.isFinite, isTrue);
        expect(report.rmsErrorMetres.isFinite, isTrue);
        expect(report.peakErrorMetres, report.worstWorldErrorMetres);
        expect(
          report.rmsErrorMetres,
          lessThanOrEqualTo(report.worstWorldErrorMetres + 1e-15),
        );
        expect(report.worstJoint, isNotNull);
        expect(report.worstTimeSeconds, isNotNull);
        expect(report.decodeSampleMicroseconds, greaterThanOrEqualTo(0));
        expect(report.diagnostics, isEmpty);
        final metadata = report.metadata;
        expect(metadata['codecId'], 2);
        expect(metadata['profile'], 'boundedLoss');
        expect(metadata['probeCount'], greaterThan(100));
        expect(metadata['bodyQuantizedTrackCount'], greaterThan(0));
        expect(
          (metadata['worstAngularErrorDegrees']! as double).isFinite,
          isTrue,
        );
        expect((metadata['worstScaleError']! as double).isFinite, isTrue);
        expect((metadata['worstRootErrorMetres']! as double).isFinite, isTrue);
        final rows = _rows(report);
        expect(rows.length, clip.tracks.length, reason: clip.id);
        expect(
          rows.fold<int>(0, (sum, row) => sum + (row['originalKeys']! as int)),
          report.originalKeyCount,
        );
        expect(
          rows.fold<int>(0, (sum, row) => sum + (row['retainedKeys']! as int)),
          report.retainedKeyCount,
        );
        _expectMetadataExact(clip, result.clip);

        final errors = _measureIndependent(
          original: clip,
          skeleton: skeleton,
          sampleReconstructed: (buffer, time) {
            ClipSampler(result.clip, skeleton: skeleton).sampleAt(buffer, time);
          },
          samplesPerSecond: 120,
        );
        _expectBudgets(errors);
        expect(
          errors.worstWorld,
          closeTo(report.worstWorldErrorMetres, 1e-9),
          reason: '${clip.id} report/independent worst world mismatch',
        );
        expect(
          errors.worstAngularDegrees,
          closeTo(metadata['worstAngularErrorDegrees']! as double, 1e-9),
          reason: '${clip.id} report/independent angular mismatch',
        );
        // Effector/other report metadata agrees with the independent split.
        expect(
          metadata['worstEffectorErrorMetres']! as double,
          closeTo(errors.worstEffector, 1e-9),
        );
        expect(
          metadata['worstOtherErrorMetres']! as double,
          closeTo(errors.worstOther, 1e-9),
        );
        expect(
          metadata['worstRootErrorMetres']! as double,
          closeTo(errors.worstRoot, 1e-9),
        );
        expect(
          metadata['worstRootCycleErrorMetres']! as double,
          closeTo(errors.worstRootCycle, 1e-9),
        );
      }
    },
  );

  test(
    'redundant linear tracks lose at least 80% of interior keys in both profiles',
    () {
      final clip = buildRedundantLinearClip(skeleton);
      for (final profile in CompressionProfile.values) {
        final result = MotionCompressor.compress(
          clip: clip,
          skeleton: skeleton,
          settings: CompressionSettings(profile: profile),
        );
        final report = result.report;
        expect(report.originalKeyCount, 427);
        for (final entry in <(String, String)>[
          ('hips', 'translation'),
          ('spine', 'rotation'),
          ('forearm_l', 'rotation'),
          ('thigh_l', 'rotation'),
        ]) {
          final row = _row(report, entry.$1, entry.$2);
          final originalKeys = row['originalKeys']! as int;
          final retainedKeys = row['retainedKeys']! as int;
          final originalInterior = originalKeys - 2;
          final retainedInterior = retainedKeys - 2;
          expect(originalKeys, 61);
          expect(retainedKeys, 2, reason: '${entry.$1} ${entry.$2}');
          final removedFraction =
              (originalInterior - retainedInterior) / originalInterior;
          expect(removedFraction, greaterThanOrEqualTo(0.80));
          if (profile == CompressionProfile.lossless) {
            expect(row['storage'], 'f64');
            expect(row['precisionBits'], 64);
          } else {
            expect(row['storage'], 'u16');
            expect(row['precisionBits'], 16);
          }
        }
        final errors = _measureIndependent(
          original: clip,
          skeleton: skeleton,
          sampleReconstructed: (buffer, time) {
            ClipSampler(result.clip, skeleton: skeleton).sampleAt(buffer, time);
          },
        );
        if (profile == CompressionProfile.lossless) {
          expect(errors.worstWorld, lessThanOrEqualTo(1e-9));
          expect(errors.worstAngularDegrees, lessThanOrEqualTo(1e-6));
          expect(errors.worstScale, lessThanOrEqualTo(1e-9));
          expect(report.peakErrorMetres, lessThanOrEqualTo(1e-9));
          for (final row in _rows(report)) {
            if (row['omitted'] == true) continue;
            expect(row['storage'], 'f64');
          }
        } else {
          _expectBudgets(errors);
          expect(
            report.outputBytes,
            lessThan(report.originalBytes * 0.2),
            reason: 'redundant corpus should shrink by at least 80%',
          );
        }
      }
    },
  );

  test(
    'high-frequency tracks keep their keys and escalate precision or fall back to lossless',
    () {
      final clip = buildHighFrequencyClip(skeleton);
      final bounded = MotionCompressor.compress(clip: clip, skeleton: skeleton);
      final rotationRows = _rows(
        bounded.report,
      ).where((row) => row['channel'] == 'rotation').toList();
      expect(rotationRows.length, 11);
      for (final row in rotationRows) {
        expect(row['originalKeys'], 241);
        expect(row['retainedKeys'], 241, reason: '${row['jointId']} keys');
        expect(
          row['precisionBits']! as int,
          greaterThanOrEqualTo(32),
          reason: '${row['jointId']} precision',
        );
        expect(row['storage'], anyOf(<String>['u32', 'f64']));
      }
      expect(
        rotationRows.where((row) => row['storage'] == 'u32').length,
        greaterThanOrEqualTo(1),
      );
      final denseIds = rotationRows
          .where((row) => row['storage'] == 'u32')
          .map((row) => row['jointId'])
          .toSet();
      expect(denseIds, containsAll(<String>['wrist_l', 'lever_tip', 'head']));
      final boundedErrors = _measureIndependent(
        original: clip,
        skeleton: skeleton,
        sampleReconstructed: (buffer, time) {
          ClipSampler(bounded.clip, skeleton: skeleton).sampleAt(buffer, time);
        },
      );
      _expectBudgets(boundedErrors);

      // Smooth reducible rotation uses lower precision than dense tracks.
      final smooth = MotionCompressor.compress(
        clip: buildRedundantLinearClip(skeleton),
        skeleton: skeleton,
      );
      final smoothSpine = _row(smooth.report, 'spine', 'rotation');
      expect(smoothSpine['precisionBits'], 16);
      expect(smoothSpine['storage'], 'u16');

      // A budget that only lossless f64 can meet escalates every track.
      const tight = CompressionSettings(
        maxWristFootHeadErrorMetres: 1e-9,
        maxOtherErrorMetres: 1e-9,
        maxAngularErrorDegrees: 0,
        maxScaleError: 0,
        maxRootErrorMetresPerCycle: 1e-9,
      );
      final fallback = MotionCompressor.compress(
        clip: clip,
        skeleton: skeleton,
        settings: tight,
      );
      final tightRows = _rows(fallback.report);
      expect(tightRows.every((row) => row['storage'] == 'f64'), isTrue);
      expect(fallback.report.metadata['bodyF64TrackCount'], 12);
      expect(fallback.report.metadata['bodyQuantizedTrackCount'], 0);
      for (final row in tightRows.where(
        (row) => row['channel'] == 'rotation',
      )) {
        expect(row['retainedKeys'], row['originalKeys']);
      }
      expect(fallback.report.metadata['worstAngularErrorDegrees'], 0.0);
      expect(fallback.report.worstWorldErrorMetres, lessThanOrEqualTo(1e-9));
      expect(
        fallback.report.metadata['worstRootErrorMetres']! as double,
        lessThanOrEqualTo(1e-9),
      );
    },
  );

  test(
    'markers, contact boundaries, mandatory extrema and loop endpoints are exact',
    () {
      final clip = buildWalkLoopClip(skeleton);
      final result = MotionCompressor.compress(clip: clip, skeleton: skeleton);
      _expectMetadataExact(clip, result.clip);

      final requiredTimes = <double>[
        for (final marker in clip.markers) marker.time,
        for (final window in clip.contactWindows) ...<double>[
          window.startTime,
          window.endTime,
        ],
      ];
      expect(requiredTimes, containsAll(<double>[0.0, 1.0, 2.0, 0.6, 1.6]));

      for (final originalTrack in clip.tracks) {
        final jointId = skeleton[originalTrack.jointIndex].id;
        final decodedTrack = _findTrack(
          result.clip,
          skeleton,
          jointId,
          originalTrack.channel,
        );
        if (decodedTrack == null) {
          expect(
            _row(result.report, jointId, originalTrack.channel.name)['omitted'],
            isTrue,
            reason:
                '$jointId ${originalTrack.channel} missing without omission',
          );
          continue;
        }
        if (originalTrack.keyCount <= 1) continue;
        if (_isConstantTrack(originalTrack)) {
          expect(decodedTrack.keyCount, 1);
          for (var c = 0; c < originalTrack.componentCount; c++) {
            expect(
              decodedTrack.values[c],
              originalTrack.values[c],
              reason: '$jointId ${originalTrack.channel} constant[$c]',
            );
          }
          continue;
        }
        expect(decodedTrack.times.first, originalTrack.times.first);
        expect(decodedTrack.times.last, originalTrack.times.last);
        final stride = decodedTrack.valueStride;
        for (var c = 0; c < stride; c++) {
          expect(
            decodedTrack.values[(decodedTrack.keyCount - 1) * stride + c],
            decodedTrack.values[c],
            reason: '$jointId ${originalTrack.channel} loop endpoint[$c]',
          );
        }
        for (final time in requiredTimes) {
          if (_containsTime(originalTrack.times, time)) {
            expect(
              _containsTime(decodedTrack.times, time),
              isTrue,
              reason:
                  '$jointId ${originalTrack.channel} lost forced key time $time',
            );
          }
        }
      }

      // Mandatory local extrema retain their key times.
      final hipsSource = _findTrack(
        clip,
        skeleton,
        'hips',
        MotionChannel.translation,
      )!;
      final hipsDecoded = _findTrack(
        result.clip,
        skeleton,
        'hips',
        MotionChannel.translation,
      )!;
      for (final component in <int>[0, 1]) {
        final extrema = _localExtremumTimes(hipsSource, component);
        expect(extrema, isNotEmpty);
        for (final time in extrema) {
          expect(
            _containsTime(hipsDecoded.times, time),
            isTrue,
            reason: 'hips translation extremum $time dropped',
          );
        }
      }
      final thighSource = _findTrack(
        clip,
        skeleton,
        'thigh_l',
        MotionChannel.rotation,
      )!;
      final thighDecoded = _findTrack(
        result.clip,
        skeleton,
        'thigh_l',
        MotionChannel.rotation,
      )!;
      final xExtrema = _localExtremumTimes(thighSource, 0);
      expect(xExtrema, isNotEmpty);
      for (final time in xExtrema) {
        expect(
          _containsTime(thighDecoded.times, time),
          isTrue,
          reason: 'thigh_l rotation extremum $time dropped',
        );
      }

      // A sub-tolerance peak is retained only because it is a mandatory
      // extremum (the 0.3 mm spike is smaller than the 0.45 mm simplification
      // tolerance, so a plain residual test would discard it).
      final spikeTimes = Float64List.fromList(<double>[
        for (var i = 0; i <= 30; i++) i / 30.0,
      ]);
      final spikeValues = Float64List(spikeTimes.length * 3);
      for (var i = 0; i < spikeTimes.length; i++) {
        spikeValues[i * 3] = spikeTimes[i];
        spikeValues[i * 3 + 1] = 1.0 + (i == 15 ? 0.0003 : 0.0);
        spikeValues[i * 3 + 2] = 0.0;
      }
      final spikeClip = MotionClip(
        id: 'extrema_spike',
        skeletonFingerprint: skeleton.fingerprint,
        duration: 1.0,
        tracks: <MotionTrack>[
          MotionTrack(
            jointIndex: skeleton.indexOfId('hips')!,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: spikeTimes,
            values: spikeValues,
          ),
        ],
      );
      final spikeResult = MotionCompressor.compress(
        clip: spikeClip,
        skeleton: skeleton,
      );
      final spikeDecoded = spikeResult.clip.tracks.single;
      expect(spikeDecoded.times.length, 3);
      expect(spikeDecoded.times[0], 0.0);
      expect(spikeDecoded.times[1], 0.5);
      expect(spikeDecoded.times[2], 1.0);
      expect(spikeDecoded.values[4], closeTo(1.0003, 0.0005));
      final spikeErrors = _measureIndependent(
        original: spikeClip,
        skeleton: skeleton,
        sampleReconstructed: (buffer, time) {
          ClipSampler(
            spikeResult.clip,
            skeleton: skeleton,
          ).sampleAt(buffer, time);
        },
      );
      _expectBudgets(spikeErrors);
    },
  );

  test(
    'root accumulation and foot contacts are preserved; tightened root budget escalates',
    () {
      final clip = buildWalkLoopClip(skeleton);
      final result = MotionCompressor.compress(clip: clip, skeleton: skeleton);
      final rootTrack = result.clip.rootTrack!;
      expect(rootTrack.jointIndex, skeleton.indexOfId('hips'));
      expect(rootTrack.translations[14], -1.77);
      final decoder = MotionClipDecode.decode(
        result.payload,
        skeleton: skeleton,
      );
      final errors = _measureIndependent(
        original: clip,
        skeleton: skeleton,
        sampleReconstructed: decoder.sampleInto,
        samplesPerSecond: 120,
      );
      _expectBudgets(errors);
      expect(errors.worstRoot, lessThanOrEqualTo(0.001));
      expect(errors.worstRootCycle, lessThanOrEqualTo(0.001));
      expect(errors.worstEffector, lessThanOrEqualTo(0.003));

      // Supported feet keep their world position within 3 mm through every
      // contact window (no visible foot sliding traded for size).
      final originalSampler = ClipSampler(clip, skeleton: skeleton);
      final decodedSampler = ClipSampler(result.clip, skeleton: skeleton);
      final poseA = PoseBuffer(skeleton);
      final poseB = PoseBuffer(skeleton);
      final matsA = Float64List(skeleton.jointCount * 16);
      final matsB = Float64List(skeleton.jointCount * 16);
      final temp = Float64List(16);
      var worstContactFoot = 0.0;
      for (final window in clip.contactWindows) {
        final footIndex = skeleton.indexOfId(
          window.side == 'left' ? 'foot_l' : 'foot_r',
        )!;
        final steps = ((window.endTime - window.startTime) * 120).ceil();
        for (var i = 0; i <= steps; i++) {
          final time =
              window.startTime +
              (window.endTime - window.startTime) * (i / steps);
          originalSampler.sampleAt(poseA, time);
          decodedSampler.sampleAt(poseB, time);
          _computeWorld(poseA, skeleton, matsA, temp);
          _computeWorld(poseB, skeleton, matsB, temp);
          final offset = footIndex * 16 + 12;
          final dx = matsA[offset] - matsB[offset];
          final dy = matsA[offset + 1] - matsB[offset + 1];
          final dz = matsA[offset + 2] - matsB[offset + 2];
          final distance = math.sqrt(dx * dx + dy * dy + dz * dz);
          if (distance > worstContactFoot) worstContactFoot = distance;
        }
      }
      expect(worstContactFoot, lessThanOrEqualTo(0.003));

      const tightRoot = CompressionSettings(
        maxRootErrorMetresPerCycle: 0.00005,
      );
      final tight = MotionCompressor.compress(
        clip: clip,
        skeleton: skeleton,
        settings: tightRoot,
      );
      final tightErrors = _measureIndependent(
        original: clip,
        skeleton: skeleton,
        sampleReconstructed: (buffer, time) {
          ClipSampler(tight.clip, skeleton: skeleton).sampleAt(buffer, time);
        },
        samplesPerSecond: 120,
      );
      expect(tightErrors.worstRoot, lessThanOrEqualTo(0.00005));
      expect(tightErrors.worstRootCycle, lessThanOrEqualTo(0.00005));
      expect(tightErrors.worstEffector, lessThanOrEqualTo(0.003));
      final hipsTranslation = _row(tight.report, 'hips', 'translation');
      expect(hipsTranslation['storage'], 'f64');
      expect(hipsTranslation['retainedKeys'], 61);
      expect(
        tight.report.metadata['worstRootErrorMetres']! as double,
        lessThanOrEqualTo(0.00005),
      );
    },
  );

  test(
    'quarter-speed / between-key sampling stays within budgets and decoder matches decoded clip',
    () {
      for (final clip in buildCompressionCorpus(skeleton)) {
        final result = MotionCompressor.compress(
          clip: clip,
          skeleton: skeleton,
        );
        final decoder = MotionClipDecode.decode(
          result.payload,
          skeleton: skeleton,
        );
        final decodedSampler = ClipSampler(result.clip, skeleton: skeleton);
        final denseTimes = _independentProbeTimes(clip, 480);
        expect(denseTimes.length, greaterThan(400));
        final poseDecoder = PoseBuffer(skeleton);
        final poseClip = PoseBuffer(skeleton);
        for (final time in denseTimes) {
          decoder.sampleInto(poseDecoder, time);
          decodedSampler.sampleAt(poseClip, time);
          for (var j = 0; j < skeleton.jointCount; j++) {
            for (var c = 0; c < 3; c++) {
              expect(
                (poseDecoder.translations[j * 3 + c] -
                        poseClip.translations[j * 3 + c])
                    .abs(),
                lessThanOrEqualTo(1e-12),
                reason: '${clip.id} decoder translation j=$j t=$time',
              );
              expect(
                (poseDecoder.scales[j * 3 + c] - poseClip.scales[j * 3 + c])
                    .abs(),
                lessThanOrEqualTo(1e-12),
                reason: '${clip.id} decoder scale j=$j t=$time',
              );
            }
            final angle = _independentAngleDegrees(
              poseDecoder.rotations,
              j * 4,
              poseClip.rotations,
              j * 4,
            );
            expect(
              angle,
              lessThanOrEqualTo(1e-6),
              reason: '${clip.id} decoder rotation j=$j t=$time',
            );
          }
        }
        final errors = _measureIndependent(
          original: clip,
          skeleton: skeleton,
          sampleReconstructed: decoder.sampleInto,
          samplesPerSecond: 480,
        );
        _expectBudgets(errors);
      }
    },
  );

  test(
    'constant channels are removed or collapsed; simplification switches are honoured',
    () {
      final clip = buildRedundantLinearClip(skeleton);
      final result = MotionCompressor.compress(clip: clip, skeleton: skeleton);
      expect(
        _findTrack(result.clip, skeleton, 'neck', MotionChannel.rotation),
        isNull,
      );
      expect(
        _findTrack(result.clip, skeleton, 'chest', MotionChannel.scale),
        isNull,
      );
      final footTranslation = _findTrack(
        result.clip,
        skeleton,
        'foot_l',
        MotionChannel.translation,
      )!;
      expect(footTranslation.keyCount, 1);
      expect(footTranslation.times.single, 0.0);
      expect(footTranslation.values.toList(), <double>[0.005, -0.06, 0.15]);
      expect(_row(result.report, 'neck', 'rotation')['omitted'], isTrue);
      expect(_row(result.report, 'neck', 'rotation')['retainedKeys'], 0);
      expect(_row(result.report, 'chest', 'scale')['omitted'], isTrue);
      expect(_row(result.report, 'foot_l', 'translation')['retainedKeys'], 1);
      expect(_row(result.report, 'foot_l', 'translation')['storage'], 'f64');

      // Omitted channels sample the skeleton reference values.
      final sampler = ClipSampler(result.clip, skeleton: skeleton);
      final pose = PoseBuffer(skeleton);
      for (final time in <double>[0.0, 0.37, 1.21, 2.0]) {
        sampler.sampleAt(pose, time);
        final neck = skeleton.indexOfId('neck')!;
        final chest = skeleton.indexOfId('chest')!;
        expect(pose.rotations.sublist(neck * 4, neck * 4 + 4), <double>[
          0,
          0,
          0,
          1,
        ]);
        expect(pose.scales.sublist(chest * 3, chest * 3 + 3), <double>[
          1,
          1,
          1,
        ]);
      }

      const keepAll = CompressionSettings(
        removeConstantChannels: false,
        removeRedundantKeys: false,
      );
      final kept = MotionCompressor.compress(
        clip: clip,
        skeleton: skeleton,
        settings: keepAll,
      );
      expect(kept.report.retainedKeyCount, kept.report.originalKeyCount);
      expect(kept.report.retainedKeyCount, 427);
      expect(kept.clip.tracks.length, clip.tracks.length);
      for (final track in clip.tracks) {
        final decoded = _findTrack(
          kept.clip,
          skeleton,
          skeleton[track.jointIndex].id,
          track.channel,
        )!;
        expect(decoded.keyCount, track.keyCount);
      }
      _expectBudgets(
        _measureIndependent(
          original: clip,
          skeleton: skeleton,
          sampleReconstructed: (buffer, time) {
            ClipSampler(kept.clip, skeleton: skeleton).sampleAt(buffer, time);
          },
        ),
      );

      const keepConstantsButSimplify = CompressionSettings(
        removeConstantChannels: false,
      );
      final redundant = MotionCompressor.compress(
        clip: clip,
        skeleton: skeleton,
        settings: keepConstantsButSimplify,
      );
      expect(
        _findTrack(
          redundant.clip,
          skeleton,
          'chest',
          MotionChannel.scale,
        )!.keyCount,
        2,
      );
      expect(
        _findTrack(
          redundant.clip,
          skeleton,
          'neck',
          MotionChannel.rotation,
        )!.keyCount,
        2,
      );
      expect(redundant.report.retainedKeyCount, 14);

      const simplifyOnly = CompressionSettings(removeRedundantKeys: false);
      final unsimplified = MotionCompressor.compress(
        clip: clip,
        skeleton: skeleton,
        settings: simplifyOnly,
      );
      expect(
        _findTrack(unsimplified.clip, skeleton, 'neck', MotionChannel.rotation),
        isNull,
      );
      expect(
        _findTrack(unsimplified.clip, skeleton, 'chest', MotionChannel.scale),
        isNull,
      );
      for (final id in <String>['hips', 'spine', 'forearm_l', 'thigh_l']) {
        final channel = id == 'hips'
            ? MotionChannel.translation
            : MotionChannel.rotation;
        final decoded = _findTrack(unsimplified.clip, skeleton, id, channel)!;
        expect(decoded.keyCount, 61, reason: id);
      }
    },
  );

  test(
    'non-constant scale tracks show nonzero quantization error and escalate precision',
    () {
      final clip = buildScaleMotionClip(skeleton);
      expect(clip.tracks.map((track) => track.channel).toSet(), <MotionChannel>{
        MotionChannel.scale,
      });
      expect(clip.tracks.length, 4);
      for (final track in clip.tracks) {
        expect(track.keyCount, 61);
      }

      // Default boundedLoss: u16 scale quantization with interior keys; the
      // measured error is nonzero and within the 0.001 scale budget.
      final defaultResult = MotionCompressor.compress(
        clip: clip,
        skeleton: skeleton,
      );
      final defaultReport = defaultResult.report;
      _expectMetadataExact(clip, defaultResult.clip);
      for (final row in _rows(defaultReport)) {
        expect(row['channel'], 'scale');
        expect(row['originalKeys'], 61);
        expect(row['storage'], 'u16');
        expect(row['precisionBits'], 16);
        expect(row['retainedKeys']! as int, inInclusiveRange(2, 60));
      }
      final defaultScaleError =
          defaultReport.metadata['worstScaleError']! as double;
      expect(defaultScaleError, greaterThan(0.0));
      expect(defaultScaleError, lessThanOrEqualTo(0.001));
      expect(
        defaultReport.retainedKeyCount,
        lessThan(defaultReport.originalKeyCount),
      );
      final defaultIndependent = _measureIndependent(
        original: clip,
        skeleton: skeleton,
        sampleReconstructed: (buffer, time) {
          ClipSampler(
            defaultResult.clip,
            skeleton: skeleton,
          ).sampleAt(buffer, time);
        },
      );
      _expectBudgets(defaultIndependent);
      expect(defaultIndependent.worstScale, closeTo(defaultScaleError, 1e-12));
      expect(defaultIndependent.worstScale, greaterThan(0.0));

      // Pure quantization (redundant-key removal disabled) isolates nonzero u16
      // quantization error from reduction error.
      final quantOnly = MotionCompressor.compress(
        clip: clip,
        skeleton: skeleton,
        settings: const CompressionSettings(removeRedundantKeys: false),
      );
      expect(quantOnly.report.retainedKeyCount, 244);
      for (final row in _rows(quantOnly.report)) {
        expect(row['retainedKeys'], 61);
        expect(row['storage'], 'u16');
        expect(row['precisionBits'], 16);
      }
      final quantOnlyError =
          quantOnly.report.metadata['worstScaleError']! as double;
      expect(quantOnlyError, greaterThan(0.0));
      expect(quantOnlyError, lessThanOrEqualTo(0.001));
      final quantIndependent = _measureIndependent(
        original: clip,
        skeleton: skeleton,
        sampleReconstructed: (buffer, time) {
          ClipSampler(
            quantOnly.clip,
            skeleton: skeleton,
          ).sampleAt(buffer, time);
        },
      );
      _expectBudgets(quantIndependent);
      expect(quantIndependent.worstScale, closeTo(quantOnlyError, 1e-12));

      // Tight scale budget: u16 fails, all tracks escalate to u32 and retain
      // every interior key.
      final tight = MotionCompressor.compress(
        clip: clip,
        skeleton: skeleton,
        settings: const CompressionSettings(maxScaleError: 1e-9),
      );
      for (final row in _rows(tight.report)) {
        expect(row['storage'], 'u32');
        expect(row['precisionBits'], 32);
        expect(row['retainedKeys'], 61);
      }
      final tightError = tight.report.metadata['worstScaleError']! as double;
      expect(tightError, greaterThan(0.0));
      expect(tightError, lessThanOrEqualTo(1e-9));
      final tightIndependent = _measureIndependent(
        original: clip,
        skeleton: skeleton,
        sampleReconstructed: (buffer, time) {
          ClipSampler(tight.clip, skeleton: skeleton).sampleAt(buffer, time);
        },
      );
      _expectBudgets(tightIndependent, scale: 1e-9);
      expect(tightIndependent.worstScale, closeTo(tightError, 1e-14));

      // Zero scale budget: only exact f64 retains are acceptable.
      final exact = MotionCompressor.compress(
        clip: clip,
        skeleton: skeleton,
        settings: const CompressionSettings(maxScaleError: 0),
      );
      expect(exact.report.retainedKeyCount, 244);
      for (final row in _rows(exact.report)) {
        expect(row['storage'], 'f64');
        expect(row['precisionBits'], 64);
        expect(row['retainedKeys'], 61);
      }
      expect(exact.report.metadata['worstScaleError'], 0.0);
      final exactIndependent = _measureIndependent(
        original: clip,
        skeleton: skeleton,
        sampleReconstructed: (buffer, time) {
          ClipSampler(exact.clip, skeleton: skeleton).sampleAt(buffer, time);
        },
      );
      _expectBudgets(exactIndependent, scale: 0.0);
      expect(exactIndependent.worstScale, 0.0);

      // Lossless profile is exact f64 with all keys retained.
      final lossless = MotionCompressor.compress(
        clip: clip,
        skeleton: skeleton,
        settings: const CompressionSettings(
          profile: CompressionProfile.lossless,
        ),
      );
      for (final row in _rows(lossless.report)) {
        expect(row['storage'], 'f64');
        expect(row['retainedKeys'], 61);
      }
      expect(lossless.report.metadata['worstScaleError'], 0.0);
    },
  );

  test('compression is deterministic and encode/decode entry points agree', () {
    final clip = buildWalkLoopClip(skeleton);
    final first = MotionCompressor.encode(clip: clip, skeleton: skeleton);
    final second = MotionCompressor.encode(clip: clip, skeleton: skeleton);
    expect(first, orderedEquals(second));
    final result = MotionCompressor.compress(clip: clip, skeleton: skeleton);
    expect(result.payload, orderedEquals(first));
    final decoded = MotionCompressor.decode(first, skeleton: skeleton);
    expect(decoded.id, result.clip.id);
    expect(decoded.duration, result.clip.duration);
    expect(decoded.skeletonFingerprint, result.clip.skeletonFingerprint);
    expect(decoded.metadata, result.clip.metadata);
    _expectMetadataExact(clip, decoded);
    expect(decoded.tracks.length, result.clip.tracks.length);
    final direct = MotionClipCodec.encodeCompressed(clip, skeleton: skeleton);
    expect(direct, orderedEquals(first));
    final info = MotionClipCodec.inspect(first);
    expect(info['codec'], 2);
    expect(info['id'], clip.id);
    expect(info['byteLength'], first.length);
  });

  test('settings validation rejects non-finite and negative budgets', () {
    final clip = buildRedundantLinearClip(skeleton);
    for (final settings in <CompressionSettings>[
      const CompressionSettings(maxOtherErrorMetres: -1),
      const CompressionSettings(maxAngularErrorDegrees: double.nan),
      const CompressionSettings(maxScaleError: double.infinity),
      const CompressionSettings(maxRootErrorMetresPerCycle: -0.001),
    ]) {
      expect(
        () => MotionCompressor.compress(
          clip: clip,
          skeleton: skeleton,
          settings: settings,
        ),
        throwsA(
          isA<Object>().having(
            (error) => error.toString(),
            'message',
            contains('compression.invalid_settings'),
          ),
        ),
      );
    }
  });
}
