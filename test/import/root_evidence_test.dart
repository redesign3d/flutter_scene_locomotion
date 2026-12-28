import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_math.dart';
import 'package:flutter_scene_locomotion/src/import/loop_repair.dart';
import 'package:flutter_scene_locomotion/src/import/root_motion.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'root_fixtures.dart';

Map<String, Object?> _vec3(List<double> v) => <String, Object?>{
  'x': v[0],
  'y': v[1],
  'z': v[2],
};

Map<String, Object?> _quat(List<double> q) => <String, Object?>{
  'x': q[0],
  'y': q[1],
  'z': q[2],
  'w': q[3],
};

List<double> _worldPosition(
  MotionClip clip,
  SkeletonDefinition skeleton,
  int joint,
  double time,
) {
  final component = sampleComponentPose(clip, skeleton, time);
  return jointWorldPosition(component, joint);
}

List<double> _worldRotation(
  MotionClip clip,
  SkeletonDefinition skeleton,
  int joint,
  double time,
) {
  final component = sampleComponentPose(clip, skeleton, time);
  return jointWorldRotation(component, joint);
}

Map<String, Object?> _clipTrace(
  MotionClip clip,
  SkeletonDefinition skeleton, {
  required List<double> times,
  required int rootIndex,
  required int hipsIndex,
  RootMotionTrack? rootTrack,
}) {
  final rootTrackTrack = clip.rootTrack ?? rootTrack;
  return <String, Object?>{
    'clipId': clip.id,
    'skeletonFingerprint': clip.skeletonFingerprint,
    'duration': clip.duration,
    'samples': <Map<String, Object?>>[
      for (final time in times)
        <String, Object?>{
          'time': time,
          'rootWorld': _vec3(_worldPosition(clip, skeleton, rootIndex, time)),
          'rootWorldRotation': _quat(
            _worldRotation(clip, skeleton, rootIndex, time),
          ),
          'hipsWorld': _vec3(_worldPosition(clip, skeleton, hipsIndex, time)),
          'hipsWorldRotation': _quat(
            _worldRotation(clip, skeleton, hipsIndex, time),
          ),
          if (rootTrackTrack != null) ...<String, Object?>{
            'rootTrackTranslation': _vec3(
              sampleRootTrackAt(rootTrackTrack, time).translation,
            ),
            'rootTrackRotation': _quat(
              sampleRootTrackAt(rootTrackTrack, time).rotation,
            ),
          },
        },
    ],
  };
}

MotionClip _injectSeamError(MotionClip clip, SkeletonDefinition skeleton) {
  final hipsIndex = skeleton.indexOfId('hips')!;
  final tracks = <MotionTrack>[];
  for (final track in clip.tracks) {
    if (track.jointIndex != hipsIndex) {
      tracks.add(track);
      continue;
    }
    final values = List<double>.of(track.values);
    if (track.channel == MotionChannel.translation) {
      values[(track.times.length - 1) * 3] += 0.004;
    } else if (track.channel == MotionChannel.rotation) {
      final base = (track.times.length - 1) * 4;
      final offset = quatFromAxisAngle(const <double>[
        0,
        0,
        1,
      ], 0.5 * math.pi / 180);
      for (var c = 0; c < 4; c++) {
        values[base + c] = offset[c];
      }
    }
    tracks.add(
      MotionTrack(
        jointIndex: track.jointIndex,
        channel: track.channel,
        interpolation: track.interpolation,
        times: track.times,
        values: Float64List.fromList(values),
      ),
    );
  }
  return MotionClip(
    id: clip.id,
    skeletonFingerprint: clip.skeletonFingerprint,
    duration: clip.duration,
    tracks: List<MotionTrack>.unmodifiable(tracks),
    curves: clip.curves,
    markers: clip.markers,
    contactWindows: clip.contactWindows,
    rootTrack: clip.rootTrack,
    metadata: clip.metadata,
  );
}

MotionTrack _findTrack(MotionClip clip, int jointIndex, MotionChannel channel) {
  return clip.tracks.firstWhere(
    (track) => track.jointIndex == jointIndex && track.channel == channel,
  );
}

MotionClip _replaceTrackValues(
  MotionClip clip,
  int jointIndex,
  MotionChannel channel,
  List<double> values,
) {
  final tracks = <MotionTrack>[];
  for (final track in clip.tracks) {
    if (track.jointIndex == jointIndex && track.channel == channel) {
      tracks.add(
        MotionTrack(
          jointIndex: track.jointIndex,
          channel: track.channel,
          interpolation: track.interpolation,
          times: track.times,
          values: Float64List.fromList(values),
        ),
      );
    } else {
      tracks.add(track);
    }
  }
  return MotionClip(
    id: clip.id,
    skeletonFingerprint: clip.skeletonFingerprint,
    duration: clip.duration,
    tracks: List<MotionTrack>.unmodifiable(tracks),
    curves: clip.curves,
    markers: clip.markers,
    contactWindows: clip.contactWindows,
    rootTrack: clip.rootTrack,
    metadata: clip.metadata,
  );
}

MotionClip _copyWithMetadata(MotionClip clip, Map<String, Object?> metadata) {
  return MotionClip(
    id: clip.id,
    skeletonFingerprint: clip.skeletonFingerprint,
    duration: clip.duration,
    tracks: clip.tracks,
    curves: clip.curves,
    markers: clip.markers,
    contactWindows: clip.contactWindows,
    rootTrack: clip.rootTrack,
    metadata: Map<String, Object?>.unmodifiable(metadata),
  );
}

List<double> _outAndBackRootValues(Float64List times, double duration) {
  final values = <double>[];
  for (final time in times) {
    values.addAll(<double>[0, 0, -0.5 * math.sin(math.pi * time / duration)]);
  }
  return values;
}

double _trackPeakY(MotionClip clip, int rootIndex) {
  final track = _findTrack(clip, rootIndex, MotionChannel.translation);
  var peak = 0.0;
  for (var i = 0; i < track.times.length; i++) {
    final y = track.values[i * 3 + 1];
    if (y > peak) peak = y;
  }
  return peak;
}

Map<String, Object?> _repairSummary(
  LoopRepairResult result, {
  Map<String, Object?> extra = const <String, Object?>{},
}) {
  return <String, Object?>{
    'repaired': result.repaired,
    'seamPositionError': result.seamPositionError,
    'seamRotationDegrees': result.seamRotationDegrees,
    'metadata': result.metadata,
    'diagnostics': result.diagnostics
        .map((diagnostic) => diagnostic.toJson())
        .toList(),
    ...extra,
  };
}

Map<String, Object?> _rootVelocityTrace(
  MotionClip clip,
  SkeletonDefinition skeleton,
  int rootIndex,
) {
  const steps = 120;
  final h = clip.duration / steps;
  final indices = <int>{0, 1, 2, 3, steps - 3, steps - 2, steps - 1, steps};
  final sortedIndices = indices.toList()..sort();
  final positions = <int, List<double>>{};
  for (final index in sortedIndices) {
    final time = index == steps ? clip.duration : index * h;
    positions[index] = _worldPosition(clip, skeleton, rootIndex, time);
  }
  final samples = <Map<String, Object?>>[];
  for (final index in sortedIndices) {
    final time = index == steps ? clip.duration : index * h;
    samples.add(<String, Object?>{
      'index': index,
      'time': time,
      'rootWorldPosition': _vec3(positions[index]!),
    });
  }
  final intervalIndices = <int>[0, 1, 2, steps - 3, steps - 2, steps - 1];
  final intervalVelocities = <Map<String, Object?>>[];
  for (final index in intervalIndices) {
    final p0 = positions[index]!;
    final p1 = positions[index + 1]!;
    intervalVelocities.add(<String, Object?>{
      'intervalIndex': index,
      'startTime': index * h,
      'endTime': index + 1 == steps ? clip.duration : (index + 1) * h,
      'velocity': _vec3(<double>[
        (p1[0] - p0[0]) / h,
        (p1[1] - p0[1]) / h,
        (p1[2] - p0[2]) / h,
      ]),
    });
  }
  final p0 = positions[0]!;
  final p1 = positions[1]!;
  final pLast0 = positions[steps - 1]!;
  final pLast1 = positions[steps]!;
  final firstVelocity = <double>[
    (p1[0] - p0[0]) / h,
    (p1[1] - p0[1]) / h,
    (p1[2] - p0[2]) / h,
  ];
  final lastVelocity = <double>[
    (pLast1[0] - pLast0[0]) / h,
    (pLast1[1] - pLast0[1]) / h,
    (pLast1[2] - pLast0[2]) / h,
  ];
  return <String, Object?>{
    'sampleIndices': sortedIndices,
    'samples': samples,
    'intervalVelocities': intervalVelocities,
    'firstIntervalVelocity': _vec3(firstVelocity),
    'lastIntervalVelocity': _vec3(lastVelocity),
    'rawSeamJumpVector': _vec3(<double>[
      (lastVelocity[0] - firstVelocity[0]).abs(),
      (lastVelocity[1] - firstVelocity[1]).abs(),
      (lastVelocity[2] - firstVelocity[2]).abs(),
    ]),
  };
}

void main() {
  test('generates deterministic SL-013 seam and event placement trace', () {
    final skeleton = buildRootMotionSkeleton();
    final rootIndex = skeleton.indexOfId('root')!;
    final hipsIndex = skeleton.indexOfId('hips')!;
    final original = buildStraightWalkClip(skeleton: skeleton);
    final extraction = RootMotionExtractor.extract(
      clip: original,
      skeleton: skeleton,
      options: const RootExtractionOptions(policy: RootMotionPolicy.inPlace),
    );
    final extracted = extraction.clip;
    final cleanRepair = LoopSeamRepairer.repair(
      clip: extracted,
      skeleton: skeleton,
    );
    final corrupted = _injectSeamError(extracted, skeleton);
    final repaired = LoopSeamRepairer.repair(
      clip: corrupted,
      skeleton: skeleton,
      options: const LoopRepairOptions(windowSeconds: 0.1),
    );
    final trimmed = MotionClipTrimmer.trim(
      clip: extracted,
      options: const TrimOptions(startSeconds: 0.25, endSeconds: 0.75),
      skeleton: skeleton,
    );
    final rephased = MotionClipTrimmer.rephase(
      clip: extracted,
      contactTimeSeconds: 0.25,
      skeleton: skeleton,
    );

    const traceTimes = <double>[
      0.0,
      0.05,
      0.1,
      0.2,
      0.25,
      0.3,
      0.5,
      0.75,
      0.85,
      0.9,
      0.925,
      0.95,
      0.975,
      0.99,
      1.0,
    ];

    final recomposed = <Map<String, Object?>>[];
    var subsetWorstPosition = 0.0;
    var subsetWorstRotation = 0.0;
    for (final time in traceTimes) {
      final originalComponent = sampleComponentPose(original, skeleton, time);
      final extractedComponent = sampleComponentPose(extracted, skeleton, time);
      final delta = sampleRootTrackAt(extracted.rootTrack!, time);
      for (final joint in <int>[rootIndex, hipsIndex]) {
        final originalPosition = jointWorldPosition(originalComponent, joint);
        final originalRotation = jointWorldRotation(originalComponent, joint);
        final extractedPosition = jointWorldPosition(extractedComponent, joint);
        final extractedRotation = jointWorldRotation(extractedComponent, joint);
        final recomposedPosition = applyRigid(
          delta.translation,
          delta.rotation,
          extractedPosition,
        );
        final recomposedRotation = List<double>.from(
          quatNormalize(quatMultiply(delta.rotation, extractedRotation)),
        );
        final positionError = vec3Distance(
          recomposedPosition,
          originalPosition,
        );
        final rotationError = angleDegrees(
          recomposedRotation,
          originalRotation,
        );
        if (positionError > subsetWorstPosition) {
          subsetWorstPosition = positionError;
        }
        if (rotationError > subsetWorstRotation) {
          subsetWorstRotation = rotationError;
        }
        recomposed.add(<String, Object?>{
          'time': time,
          'joint': skeleton[joint].id,
          'originalPosition': _vec3(originalPosition),
          'extractedPosition': _vec3(extractedPosition),
          'deltaTranslation': _vec3(delta.translation),
          'recomposedPosition': _vec3(recomposedPosition),
          'positionErrorMetres': positionError,
          'rotationErrorDegrees': rotationError,
        });
      }
    }
    var worstRecomposePosition = 0.0;
    var worstRecomposeRotation = 0.0;
    for (var step = 0; step <= 60; step++) {
      final time = step * original.duration / 60;
      final originalComponent = sampleComponentPose(original, skeleton, time);
      final extractedComponent = sampleComponentPose(extracted, skeleton, time);
      final delta = sampleRootTrackAt(extracted.rootTrack!, time);
      for (var joint = 0; joint < skeleton.jointCount; joint++) {
        final originalPosition = jointWorldPosition(originalComponent, joint);
        final originalRotation = jointWorldRotation(originalComponent, joint);
        final extractedPosition = jointWorldPosition(extractedComponent, joint);
        final extractedRotation = jointWorldRotation(extractedComponent, joint);
        final recomposedPosition = applyRigid(
          delta.translation,
          delta.rotation,
          extractedPosition,
        );
        final recomposedRotation = List<double>.from(
          quatNormalize(quatMultiply(delta.rotation, extractedRotation)),
        );
        final positionError = vec3Distance(
          recomposedPosition,
          originalPosition,
        );
        final rotationError = angleDegrees(
          recomposedRotation,
          originalRotation,
        );
        if (positionError > worstRecomposePosition) {
          worstRecomposePosition = positionError;
        }
        if (rotationError > worstRecomposeRotation) {
          worstRecomposeRotation = rotationError;
        }
      }
    }

    final integrationTrack = extracted.rootTrack!;
    final last = integrationTrack.times.length - 1;
    final cycleTranslation = <double>[
      integrationTrack.translations[last * 3],
      integrationTrack.translations[last * 3 + 1],
      integrationTrack.translations[last * 3 + 2],
    ];
    final cycleRotation = List<double>.from(
      quatNormalize(
        quatMultiply(
          <double>[
            integrationTrack.rotations[last * 4],
            integrationTrack.rotations[last * 4 + 1],
            integrationTrack.rotations[last * 4 + 2],
            integrationTrack.rotations[last * 4 + 3],
          ],
          quatConjugate(<double>[
            integrationTrack.rotations[0],
            integrationTrack.rotations[1],
            integrationTrack.rotations[2],
            integrationTrack.rotations[3],
          ]),
        ),
      ),
    );
    var actorTranslation = <double>[0, 0, 0];
    var actorRotation = <double>[0, 0, 0, 1];
    for (var cycle = 0; cycle < 100; cycle++) {
      final composed = composeRigidTransforms(
        actorTranslation,
        actorRotation,
        cycleTranslation,
        cycleRotation,
      );
      actorTranslation = composed.translation;
      actorRotation = composed.rotation;
    }
    final integratedDistance = actorTranslation[2].abs();

    final turningOriginal = buildTurningLoopClip(skeleton: skeleton);
    final turningExtraction = RootMotionExtractor.extract(
      clip: turningOriginal,
      skeleton: skeleton,
      options: const RootExtractionOptions(
        policy: RootMotionPolicy.exportedDelta,
        extractPlanar: true,
        extractYaw: true,
        keepLateralWeightShift: false,
      ),
    );
    final turningTrack = turningExtraction.clip.rootTrack!;
    final turningLast = turningTrack.times.length - 1;
    final turningTranslation = <double>[
      turningTrack.translations[turningLast * 3],
      turningTrack.translations[turningLast * 3 + 1],
      turningTrack.translations[turningLast * 3 + 2],
    ];
    final turningRotation = List<double>.from(
      quatNormalize(<double>[
        turningTrack.rotations[turningLast * 4],
        turningTrack.rotations[turningLast * 4 + 1],
        turningTrack.rotations[turningLast * 4 + 2],
        turningTrack.rotations[turningLast * 4 + 3],
      ]),
    );
    var turnTranslation = <double>[0, 0, 0];
    var turnRotation = <double>[0, 0, 0, 1];
    final turnCyclePositions = <Map<String, Object?>>[];
    for (var cycle = 0; cycle < 4; cycle++) {
      final composed = composeRigidTransforms(
        turnTranslation,
        turnRotation,
        turningTranslation,
        turningRotation,
      );
      turnTranslation = composed.translation;
      turnRotation = composed.rotation;
      turnCyclePositions.add(<String, Object?>{
        'cycle': cycle + 1,
        'position': _vec3(turnTranslation),
        'yawDegrees': headingDegreesForTrace(turnRotation),
      });
    }

    final jumpOriginal = buildJumpClip(skeleton: skeleton);
    final jumpExtraction = RootMotionExtractor.extract(
      clip: jumpOriginal,
      skeleton: skeleton,
      options: const RootExtractionOptions(
        policy: RootMotionPolicy.exportedDelta,
        extractPlanar: true,
        extractVertical: true,
      ),
    );
    final jumpRootTrack = jumpExtraction.clip.rootTrack!;
    var jumpExtractedPeak = 0.0;
    for (var i = 0; i < jumpRootTrack.times.length; i++) {
      final y = jumpRootTrack.translations[i * 3 + 1];
      if (y > jumpExtractedPeak) jumpExtractedPeak = y;
    }
    final jumpPlanar = RootMotionExtractor.extract(
      clip: jumpOriginal,
      skeleton: skeleton,
      options: const RootExtractionOptions(
        policy: RootMotionPolicy.exportedDelta,
        extractPlanar: true,
        extractVertical: false,
      ),
    );
    final jumpSkipped = LoopSeamRepairer.repair(
      clip: jumpExtraction.clip,
      skeleton: skeleton,
    );
    var jumpSkippedPeak = 0.0;
    for (var i = 0; i < jumpSkipped.clip.rootTrack!.times.length; i++) {
      final y = jumpSkipped.clip.rootTrack!.translations[i * 3 + 1];
      if (y > jumpSkippedPeak) jumpSkippedPeak = y;
    }

    final smallOriginal = buildStraightWalkClip(
      skeleton: skeleton,
      lateralAmplitude: 0.015,
      bounceAmplitude: 0.005,
      spineRotationAmplitude: 0.02,
      rollAmplitude: 0.01,
      id: 'walk_small_seam',
    );
    final smallExtracted = RootMotionExtractor.extract(
      clip: smallOriginal,
      skeleton: skeleton,
    ).clip;
    final trimmedOnly = LoopSeamRepairer.repair(
      clip: smallExtracted,
      skeleton: skeleton,
      options: const LoopRepairOptions(
        loop: false,
        trim: TrimOptions(startSeconds: 0.25, endSeconds: 0.75),
      ),
    );
    final trimRepaired = LoopSeamRepairer.repair(
      clip: smallExtracted,
      skeleton: skeleton,
      options: const LoopRepairOptions(
        trim: TrimOptions(startSeconds: 0.25, endSeconds: 0.75),
      ),
    );

    final preserveExtracted = RootMotionExtractor.extract(
      clip: original,
      skeleton: skeleton,
      options: const RootExtractionOptions(policy: RootMotionPolicy.preserve),
    ).clip;
    final preserveClean = LoopSeamRepairer.repair(
      clip: preserveExtracted,
      skeleton: skeleton,
    );
    final rawRootTrack = _findTrack(
      original,
      rootIndex,
      MotionChannel.translation,
    );
    final rawOutAndBack = _replaceTrackValues(
      original,
      rootIndex,
      MotionChannel.translation,
      _outAndBackRootValues(rawRootTrack.times, original.duration),
    );
    final rawOutAndBackResult = LoopSeamRepairer.repair(
      clip: rawOutAndBack,
      skeleton: skeleton,
    );
    final preserveRootTrack = _findTrack(
      preserveExtracted,
      rootIndex,
      MotionChannel.translation,
    );
    final preserveOutAndBack = _replaceTrackValues(
      preserveExtracted,
      rootIndex,
      MotionChannel.translation,
      _outAndBackRootValues(preserveRootTrack.times, original.duration),
    );
    final preserveOutAndBackResult = LoopSeamRepairer.repair(
      clip: preserveOutAndBack,
      skeleton: skeleton,
    );
    final untaggedJump = _copyWithMetadata(
      jumpOriginal,
      const <String, Object?>{'source': 'untagged'},
    );
    final rawJumpResult = LoopSeamRepairer.repair(
      clip: untaggedJump,
      skeleton: skeleton,
    );
    final preserveJumpClip = RootMotionExtractor.extract(
      clip: untaggedJump,
      skeleton: skeleton,
      options: const RootExtractionOptions(policy: RootMotionPolicy.preserve),
    ).clip;
    final preserveJumpResult = LoopSeamRepairer.repair(
      clip: preserveJumpClip,
      skeleton: skeleton,
    );
    final rawJumpPeak = _trackPeakY(untaggedJump, rootIndex);
    final preserveJumpPeak = _trackPeakY(preserveJumpClip, rootIndex);

    final cubicTimes = Float64List.fromList(<double>[0, 0.5, 1.0]);
    final cubicCurve = ScalarCurve(
      id: 'cubicInOutCurve',
      interpolation: MotionInterpolation.cubicSpline,
      times: cubicTimes,
      values: Float64List.fromList(<double>[1, 0, 1, -1, 0.5, 3, 1, 0, 1]),
    );
    final cubicTrack = MotionTrack(
      jointIndex: rootIndex,
      channel: MotionChannel.translation,
      interpolation: MotionInterpolation.cubicSpline,
      times: cubicTimes,
      values: Float64List.fromList(<double>[
        1,
        0,
        0,
        0,
        0,
        0,
        1,
        0,
        0,
        -1,
        0,
        0,
        0.5,
        0,
        0,
        3,
        0,
        0,
        1,
        0,
        0,
        0,
        0,
        0,
        1,
        0,
        0,
      ]),
    );
    final cubicClip = MotionClip(
      id: 'cubic_in_out',
      skeletonFingerprint: skeleton.fingerprint,
      duration: 1.0,
      tracks: <MotionTrack>[cubicTrack],
      curves: <ScalarCurve>[cubicCurve],
    );
    final cubicRephased = MotionClipTrimmer.rephase(
      clip: cubicClip,
      contactTimeSeconds: 0.5,
      skeleton: skeleton,
    );
    final oldCubicSampler = ClipSampler(cubicClip, skeleton: skeleton);
    final newCubicSampler = ClipSampler(cubicRephased, skeleton: skeleton);
    final cubicProbeTimes = <double>[
      0,
      0.05,
      0.15,
      0.25,
      0.4,
      0.5,
      0.55,
      0.75,
      0.9,
      0.99,
      1.0,
    ];
    var cubicCurveMaxError = 0.0;
    var cubicTrackMaxError = 0.0;
    for (final time in cubicProbeTimes) {
      final curveError =
          (newCubicSampler.sampleCurve(cubicRephased.curves.single, time) -
                  oldCubicSampler.sampleCurve(cubicCurve, time + 0.5))
              .abs();
      if (curveError > cubicCurveMaxError) cubicCurveMaxError = curveError;
      final newPose = sampleLocalPose(cubicRephased, skeleton, time);
      final oldPose = sampleLocalPose(cubicClip, skeleton, time + 0.5);
      final trackError =
          (newPose.translations[rootIndex * 3] -
                  oldPose.translations[rootIndex * 3])
              .abs();
      if (trackError > cubicTrackMaxError) cubicTrackMaxError = trackError;
    }
    final newCubicCurve = cubicRephased.curves.single;
    final newCubicTrack = cubicRephased.tracks.single;
    final cubicEndBase = (newCubicCurve.times.length - 1) * 3;
    final cubicTrackEndBase = (newCubicTrack.times.length - 1) * 9;

    final trace = <String, Object?>{
      'issue': 'SL-013',
      'basis': 'right-handed,+Y-up,-Z-forward,+X-right; metres/radians',
      'fixtures': <String, Object?>{
        'skeletonFingerprint': skeleton.fingerprint,
        'straight': <String, Object?>{
          'clipId': original.id,
          'distanceMetres': straightLoopDistance,
          'durationSeconds': original.duration,
          'frames': straightLoopFrames,
          'poseTrackCount': original.tracks.length,
          'markers': <Map<String, Object?>>[
            for (final marker in original.markers)
              <String, Object?>{
                'id': marker.id,
                'time': marker.time,
                'bone': marker.bone,
                'side': marker.side,
                'confidence': marker.confidence,
              },
          ],
          'contactWindows': <Map<String, Object?>>[
            for (final window in original.contactWindows)
              <String, Object?>{
                'id': window.id,
                'side': window.side,
                'startTime': window.startTime,
                'endTime': window.endTime,
                'loaded': window.loaded,
              },
          ],
        },
      },
      'extraction': <String, Object?>{
        'rootJointIndex': extraction.rootJointIndex,
        'startTranslation': _vec3(extraction.startTranslation),
        'startRotation': _quat(extraction.startRotation),
        'cycleDisplacement': _vec3(extraction.cycleDisplacement),
        'unwrappedYaw': extraction.unwrappedYaw,
        'metadata': extraction.metadata,
      },
      'recompose': <String, Object?>{
        'fullRig': <String, Object?>{
          'sampleCount': 61,
          'jointCount': skeleton.jointCount,
          'maxPositionErrorMetres': worstRecomposePosition,
          'maxRotationErrorDegrees': worstRecomposeRotation,
        },
        'subset': <String, Object?>{
          'times': traceTimes,
          'joints': <String>['root', 'hips'],
          'maxPositionErrorMetres': subsetWorstPosition,
          'maxRotationErrorDegrees': subsetWorstRotation,
        },
        'samples': recomposed,
      },
      'seam': <String, Object?>{
        'clean': <String, Object?>{
          'repaired': cleanRepair.repaired,
          'seamPositionError': cleanRepair.seamPositionError,
          'seamRotationDegrees': cleanRepair.seamRotationDegrees,
          'metadata': cleanRepair.metadata,
        },
        'injectedBefore': <String, Object?>{
          'seamPositionError': repaired.repaired
              ? _beforePositionError(corrupted, skeleton, rootIndex)
              : repaired.seamPositionError,
          'seamRotationDegrees': repaired.repaired
              ? _beforeRotationError(corrupted, skeleton, rootIndex)
              : repaired.seamRotationDegrees,
        },
        'repaired': <String, Object?>{
          'repaired': repaired.repaired,
          'seamPositionError': repaired.seamPositionError,
          'seamRotationDegrees': repaired.seamRotationDegrees,
          'metadata': repaired.metadata,
          'diagnostics': repaired.diagnostics.map((d) => d.toJson()).toList(),
        },
      },
      'trace': <String, Object?>{
        'times': traceTimes,
        'original': _clipTrace(
          original,
          skeleton,
          times: traceTimes,
          rootIndex: rootIndex,
          hipsIndex: hipsIndex,
        ),
        'extracted': _clipTrace(
          extracted,
          skeleton,
          times: traceTimes,
          rootIndex: rootIndex,
          hipsIndex: hipsIndex,
        ),
        'corrupted': _clipTrace(
          corrupted,
          skeleton,
          times: traceTimes,
          rootIndex: rootIndex,
          hipsIndex: hipsIndex,
        ),
        'repaired': _clipTrace(
          repaired.clip,
          skeleton,
          times: traceTimes,
          rootIndex: rootIndex,
          hipsIndex: hipsIndex,
        ),
        'trimmed025To075': _clipTrace(
          trimmed,
          skeleton,
          times: const <double>[0, 0.1, 0.25, 0.5],
          rootIndex: rootIndex,
          hipsIndex: hipsIndex,
        ),
        'rephasedAt025': _clipTrace(
          rephased,
          skeleton,
          times: const <double>[0, 0.1, 0.25, 0.5, 0.75, 1.0],
          rootIndex: rootIndex,
          hipsIndex: hipsIndex,
        ),
      },
      'eventPlacement': <String, Object?>{
        'trimmed025To075': <String, Object?>{
          'markers': <Map<String, Object?>>[
            for (final marker in trimmed.markers)
              <String, Object?>{
                'id': marker.id,
                'time': marker.time,
                'metadata': marker.metadata,
              },
          ],
          'contactWindows': <Map<String, Object?>>[
            for (final window in trimmed.contactWindows)
              <String, Object?>{
                'id': window.id,
                'side': window.side,
                'startTime': window.startTime,
                'endTime': window.endTime,
                'loaded': window.loaded,
              },
          ],
        },
        'rephasedAt025': <String, Object?>{
          'markers': <Map<String, Object?>>[
            for (final marker in rephased.markers)
              <String, Object?>{
                'id': marker.id,
                'time': marker.time,
                'metadata': marker.metadata,
              },
          ],
          'contactWindows': <Map<String, Object?>>[
            for (final window in rephased.contactWindows)
              <String, Object?>{
                'id': window.id,
                'side': window.side,
                'startTime': window.startTime,
                'endTime': window.endTime,
                'loaded': window.loaded,
              },
          ],
        },
      },
      'integration': <String, Object?>{
        'cycleDisplacement': _vec3(cycleTranslation),
        'cycleRotation': _quat(cycleRotation),
        'cycles': 100,
        'distanceMetres': integratedDistance,
        'expectedMetres': 177.0,
        'errorMetres': (integratedDistance - 177.0).abs(),
      },
      'turning': <String, Object?>{
        'unwrappedYawRadians': turningExtraction.unwrappedYaw,
        'cycleDisplacement': _vec3(turningTranslation),
        'cycleRotation': _quat(turningRotation),
        'cyclePositions': turnCyclePositions,
      },
      'jump': <String, Object?>{
        'extractedVerticalPeakMetres': jumpExtractedPeak,
        'planarOnlyRootTrackPeakMetres': _rootTrackPeakY(jumpPlanar.clip),
        'repairStatus': jumpSkipped.metadata['status'],
        'skippedVerticalPeakMetres': jumpSkippedPeak,
      },
      'trimRepair': <String, Object?>{
        'trimRangeSeconds': <double>[0.25, 0.75],
        'beforeRepair': _repairSummary(
          trimmedOnly,
          extra: <String, Object?>{'status': trimmedOnly.metadata['status']},
        ),
        'afterRepair': _repairSummary(
          trimRepaired,
          extra: <String, Object?>{'status': trimRepaired.metadata['status']},
        ),
      },
      'rawPreserve': <String, Object?>{
        'preserveClean': _repairSummary(
          preserveClean,
          extra: <String, Object?>{'status': preserveClean.metadata['status']},
        ),
        'rawOutAndBack': _repairSummary(
          rawOutAndBackResult,
          extra: <String, Object?>{
            'status': rawOutAndBackResult.metadata['status'],
          },
        ),
        'preserveOutAndBack': _repairSummary(
          preserveOutAndBackResult,
          extra: <String, Object?>{
            'status': preserveOutAndBackResult.metadata['status'],
          },
        ),
        'rawUntaggedJump': _repairSummary(
          rawJumpResult,
          extra: <String, Object?>{
            'status': rawJumpResult.metadata['status'],
            'rootTrackYPeakMetres': rawJumpPeak,
          },
        ),
        'preserveUntaggedJump': _repairSummary(
          preserveJumpResult,
          extra: <String, Object?>{
            'status': preserveJumpResult.metadata['status'],
            'rootTrackYPeakMetres': preserveJumpPeak,
          },
        ),
        'velocityTrace': <String, Object?>{
          'preserveClean': _rootVelocityTrace(
            preserveExtracted,
            skeleton,
            rootIndex,
          ),
          'rawOutAndBack': _rootVelocityTrace(
            rawOutAndBack,
            skeleton,
            rootIndex,
          ),
          'rawUntaggedJump': _rootVelocityTrace(
            untaggedJump,
            skeleton,
            rootIndex,
          ),
          'preserveUntaggedJump': _rootVelocityTrace(
            preserveJumpClip,
            skeleton,
            rootIndex,
          ),
        },
      },
      'cubicRephase': <String, Object?>{
        'probeTimes': cubicProbeTimes,
        'maxCurveError': cubicCurveMaxError,
        'maxTrackError': cubicTrackMaxError,
        'newCurveTimes': newCubicCurve.times.toList(),
        'newCurveValues': newCubicCurve.values.toList(),
        'startKey': <String, Object?>{
          'in': newCubicCurve.values[0],
          'value': newCubicCurve.values[1],
          'out': newCubicCurve.values[2],
        },
        'endKey': <String, Object?>{
          'in': newCubicCurve.values[cubicEndBase],
          'value': newCubicCurve.values[cubicEndBase + 1],
          'out': newCubicCurve.values[cubicEndBase + 2],
        },
        'trackStartKeyX': <String, Object?>{
          'in': newCubicTrack.values[0],
          'value': newCubicTrack.values[3],
          'out': newCubicTrack.values[6],
        },
        'trackEndKeyX': <String, Object?>{
          'in': newCubicTrack.values[cubicTrackEndBase],
          'value': newCubicTrack.values[cubicTrackEndBase + 3],
          'out': newCubicTrack.values[cubicTrackEndBase + 6],
        },
      },
    };

    final directory = Directory('docs/verification/artifacts/SL-013')
      ..createSync(recursive: true);
    final file = File('${directory.path}/root_motion_seam_trace.json');
    file.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(trace)}\n',
    );
    expect(file.existsSync(), isTrue);
    expect(worstRecomposePosition, lessThanOrEqualTo(0.002));
    expect(worstRecomposeRotation, lessThanOrEqualTo(0.5));
    expect(subsetWorstPosition, lessThanOrEqualTo(0.002));
    expect(subsetWorstRotation, lessThanOrEqualTo(0.5));
    expect((integratedDistance - 177.0).abs(), lessThanOrEqualTo(0.01));
    expect(repaired.repaired, isTrue);
    expect(repaired.seamPositionError, lessThanOrEqualTo(0.001));
    expect(repaired.seamRotationDegrees, lessThanOrEqualTo(0.25));
    expect(jumpSkippedPeak, closeTo(0.8, 1e-6));
    expect(trimmedOnly.metadata['status'], 'skippedExplicitNonLoop');
    expect(trimmedOnly.seamPositionError, closeTo(0.046784550179241505, 1e-12));
    expect(trimmedOnly.seamRotationDegrees, closeTo(2.5482747539033856, 1e-9));
    expect(trimRepaired.repaired, isTrue);
    expect(trimRepaired.metadata['status'], 'repaired');
    expect(
      trimRepaired.seamPositionError,
      closeTo(1.734723475976807e-18, 1e-15),
    );
    expect(
      trimRepaired.seamRotationDegrees,
      closeTo(0.0000017075472925031877, 1e-9),
    );
    expect(trimRepaired.metadata['velocitySpike'], isFalse);
    expect(preserveClean.metadata['status'], 'clean');
    expect(preserveClean.metadata['velocitySpike'], isFalse);
    expect(rawOutAndBackResult.metadata['status'], 'rejected');
    expect(rawOutAndBackResult.metadata['velocitySpike'], isTrue);
    expect(preserveOutAndBackResult.metadata['status'], 'rejected');
    expect(preserveOutAndBackResult.metadata['velocitySpike'], isTrue);
    expect(rawJumpResult.metadata['status'], 'rejected');
    expect(rawJumpResult.metadata['velocitySpike'], isTrue);
    expect(preserveJumpResult.metadata['status'], 'rejected');
    expect(preserveJumpResult.metadata['velocitySpike'], isTrue);
    expect(rawJumpPeak, closeTo(0.8, 1e-9));
    expect(preserveJumpPeak, closeTo(0.8, 1e-9));
    expect(cubicCurveMaxError, lessThanOrEqualTo(1e-9));
    expect(cubicTrackMaxError, lessThanOrEqualTo(1e-9));
    expect(newCubicCurve.values[0], closeTo(-1, 1e-12));
    expect(newCubicCurve.values[2], closeTo(3, 1e-12));
    expect(newCubicCurve.values[cubicEndBase], closeTo(-1, 1e-12));
    expect(newCubicCurve.values[cubicEndBase + 2], closeTo(3, 1e-12));
    expect(newCubicTrack.values[0], closeTo(-1, 1e-12));
    expect(newCubicTrack.values[6], closeTo(3, 1e-12));
    expect(newCubicTrack.values[cubicTrackEndBase], closeTo(-1, 1e-12));
    expect(newCubicTrack.values[cubicTrackEndBase + 6], closeTo(3, 1e-12));
  });
}

double _rootTrackPeakY(MotionClip clip) {
  final track = clip.rootTrack!;
  var peak = 0.0;
  for (var i = 0; i < track.times.length; i++) {
    final y = track.translations[i * 3 + 1];
    if (y > peak) peak = y;
  }
  return peak;
}

double headingDegreesForTrace(List<double> rotation) {
  final forward = quatRotateVector(rotation, const <double>[0, 0, -1]);
  return math.atan2(forward[0], -forward[2]) * 180 / math.pi;
}

double _beforePositionError(
  MotionClip clip,
  SkeletonDefinition skeleton,
  int rootIndex,
) {
  return _boundaryError(clip, skeleton, rootIndex).$1;
}

double _beforeRotationError(
  MotionClip clip,
  SkeletonDefinition skeleton,
  int rootIndex,
) {
  return _boundaryError(clip, skeleton, rootIndex).$2;
}

(double, double) _boundaryError(
  MotionClip clip,
  SkeletonDefinition skeleton,
  int rootIndex,
) {
  final start = sampleComponentPose(clip, skeleton, 0);
  final end = sampleComponentPose(clip, skeleton, clip.duration);
  var maxPosition = 0.0;
  var maxRotation = 0.0;
  for (var j = 0; j < skeleton.jointCount; j++) {
    final p = vec3Distance(
      jointWorldPosition(start, j),
      jointWorldPosition(end, j),
    );
    final r = angleDegrees(
      jointWorldRotation(start, j),
      jointWorldRotation(end, j),
    );
    if (p > maxPosition) maxPosition = p;
    if (r > maxRotation) maxRotation = r;
  }
  return (maxPosition, maxRotation);
}
