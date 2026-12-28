/// SL-012 F3 mapping test: bone-local FBX-style source rest frames mapped onto
/// world-aligned glTF-style target rest frames.
///
/// Source skeleton: root rotated 90° about Y and every child offset expressed
/// in that bone-local frame, so source rest *world positions* equal the target
/// world-aligned rest positions while local rest TRS differ.
/// Target skeleton: world-aligned local frames (identity rest rotations,
/// canonical target paths preserved).
///
/// normalizeTake must classify `compatibleWithRestCorrection` and emit tracks
/// that recompose with the target rest to match the source world poses within
/// math budgets (≤ 0.1 mm positional, ≤ 0.05° aligned angular).
library;

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/import/normalize.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';

import 'normalize_fixtures.dart';
import 'normalize_test_support.dart';

const double _positionBudgetMetres = 1e-4; // 0.1 mm math budget
const double _angleBudgetDegrees = 0.05;

List<double> _add3(List<double> a, List<double> b) => <double>[
  a[0] + b[0],
  a[1] + b[1],
  a[2] + b[2],
];

List<double> _slerp(List<double> a, List<double> b, double t) {
  var bx = b[0], by = b[1], bz = b[2], bw = b[3];
  var dot = a[0] * bx + a[1] * by + a[2] * bz + a[3] * bw;
  if (dot < 0) {
    bx = -bx;
    by = -by;
    bz = -bz;
    bw = -bw;
    dot = -dot;
  }
  if (dot > 0.999999) {
    return refQuatNormalize(<double>[
      a[0] + (bx - a[0]) * t,
      a[1] + (by - a[1]) * t,
      a[2] + (bz - a[2]) * t,
      a[3] + (bw - a[3]) * t,
    ]);
  }
  final theta = math.acos(dot > 1 ? 1.0 : dot);
  final sinTheta = math.sin(theta);
  final wa = math.sin((1 - t) * theta) / sinTheta;
  final wb = math.sin(t * theta) / sinTheta;
  return refQuatNormalize(<double>[
    a[0] * wa + bx * wb,
    a[1] * wa + by * wb,
    a[2] * wa + bz * wb,
    a[3] * wa + bw * wb,
  ]);
}

List<double> _cubicRotationAt(SourceTrack track, double time) {
  final times = track.times;
  var segment = 0;
  if (time >= times.last) {
    segment = times.length - 2;
  } else {
    while (segment < times.length - 2 && time >= times[segment + 1]) {
      segment++;
    }
  }
  final t0 = times[segment];
  final t1 = times[segment + 1];
  final dt = t1 - t0;
  final u = dt == 0 ? 0.0 : (time - t0) / dt;
  final u2 = u * u;
  final u3 = u2 * u;
  final h0 = 2 * u3 - 3 * u2 + 1;
  final h1 = u3 - 2 * u2 + u;
  final h2 = -2 * u3 + 3 * u2;
  final h3 = u3 - u2;
  final base0 = segment * 12;
  final base1 = (segment + 1) * 12;
  final result = <double>[];
  for (var c = 0; c < 4; c++) {
    final v0 = track.values[base0 + 4 + c];
    final out0 = track.values[base0 + 8 + c];
    final v1 = track.values[base1 + 4 + c];
    final in1 = track.values[base1 + c];
    result.add(h0 * v0 + dt * h1 * out0 + h2 * v1 + dt * h3 * in1);
  }
  return refQuatNormalize(result);
}

List<double> _sampleTrackValue(SourceTrack track, double time) {
  if (track.channel == MotionChannel.rotation &&
      track.interpolation == MotionInterpolation.cubicSpline) {
    return _cubicRotationAt(track, time);
  }
  final times = track.times;
  if (track.interpolation == MotionInterpolation.constant) {
    final comp = track.channel == MotionChannel.rotation ? 4 : 3;
    return <double>[for (var c = 0; c < comp; c++) track.values[c]];
  }
  var segment = 0;
  if (time >= times.last) {
    segment = times.length - 2;
  } else {
    while (segment < times.length - 2 && time >= times[segment + 1]) {
      segment++;
    }
  }
  final t0 = times[segment];
  final t1 = times[segment + 1];
  final u = t1 == t0 ? 0.0 : ((time - t0) / (t1 - t0)).clamp(0.0, 1.0);
  final comp = track.channel == MotionChannel.rotation ? 4 : 3;
  final stride = comp;
  final base0 = segment * stride;
  final base1 = (segment + 1) * stride;
  if (track.channel == MotionChannel.rotation) {
    final q0 = <double>[
      track.values[base0],
      track.values[base0 + 1],
      track.values[base0 + 2],
      track.values[base0 + 3],
    ];
    final q1 = <double>[
      track.values[base1],
      track.values[base1 + 1],
      track.values[base1 + 2],
      track.values[base1 + 3],
    ];
    return _slerp(q0, q1, u);
  }
  final v0 = <double>[
    track.values[base0],
    track.values[base0 + 1],
    track.values[base0 + 2],
  ];
  final v1 = <double>[
    track.values[base1],
    track.values[base1 + 1],
    track.values[base1 + 2],
  ];
  return <double>[
    v0[0] + (v1[0] - v0[0]) * u,
    v0[1] + (v1[1] - v0[1]) * u,
    v0[2] + (v1[2] - v0[2]) * u,
  ];
}

final class _ReferencePose {
  _ReferencePose();
  final Map<String, List<double>> worldPosition = <String, List<double>>{};
  final Map<String, List<double>> worldRotation = <String, List<double>>{};
}

_ReferencePose _referenceFk(
  SourceSkeleton skeleton,
  List<SourceTrack> tracks,
  double time,
) {
  final trackByJointChannel = <String, SourceTrack>{
    for (final track in tracks)
      '${track.jointId}:${track.channel.index}': track,
  };
  final pose = _ReferencePose();
  for (final joint in skeleton.joints) {
    final restT = joint.restTranslation;
    final restR = refQuatNormalize(joint.restRotation);
    var localT = restT;
    var localR = restR;
    final translationTrack =
        trackByJointChannel['${joint.id}:${MotionChannel.translation.index}'];
    if (translationTrack != null) {
      localT = _sampleTrackValue(translationTrack, time);
    }
    final rotationTrack =
        trackByJointChannel['${joint.id}:${MotionChannel.rotation.index}'];
    if (rotationTrack != null) {
      localR = _sampleTrackValue(rotationTrack, time);
    }
    final parentId = joint.parentId;
    if (parentId == null) {
      pose.worldPosition[joint.id] = localT;
      pose.worldRotation[joint.id] = localR;
    } else {
      final parentT = pose.worldPosition[parentId]!;
      final parentR = pose.worldRotation[parentId]!;
      pose.worldPosition[joint.id] = _add3(
        parentT,
        refQuatRotate(parentR, localT),
      );
      pose.worldRotation[joint.id] = refQuatMultiply(parentR, localR);
    }
  }
  return pose;
}

void main() {
  test(
    'F3 bone-local FBX rest frames map to world-aligned GLB target frames with matching world poses',
    () {
      final worldAlignedFixture = buildHumanoidFixture();
      final target = SkeletonNormalizer.normalizeSkeleton(
        source: worldAlignedFixture.skeleton,
        basis: runtimeBasis,
      );
      final targetDefinition = target.definition;

      // Bone-local source frames: root rotated 90° about Y and child offsets
      // rotated into the root's local frame; rest world positions stay equal
      // to the world-aligned target rest positions.
      final frameYaw = refQuatFromAxisAngle(<double>[0, 1, 0], math.pi / 2);
      final frameYawInverse = refQuatConjugate(frameYaw);
      final canonical = buildHumanoidFixture();
      final canonicalToSourceId = canonical.canonicalToSourceId;
      final sourceJointBySourceId = <String, SourceJoint>{};
      final sourceJoints = <SourceJoint>[];
      for (final canonicalJoint in canonicalHumanoidJoints) {
        final targetJointSource = canonical.skeleton.byId(
          canonicalToSourceId[canonicalJoint.canonicalId]!,
        )!;
        final isRoot = canonicalJoint.parentId == null;
        final sourceTranslation = isRoot
            ? List<double>.of(targetJointSource.restTranslation)
            : refQuatRotate(frameYawInverse, targetJointSource.restTranslation);
        final sourceRotation = isRoot
            ? List<double>.of(frameYaw)
            : const <double>[0, 0, 0, 1];
        final parentSourceId = canonicalJoint.parentId == null
            ? null
            : canonicalToSourceId[canonicalJoint.parentId!];
        final sourceJoint = SourceJoint(
          id: targetJointSource.id,
          name: targetJointSource.name,
          path: targetJointSource.path,
          parentId: parentSourceId,
          restTranslation: List<double>.unmodifiable(sourceTranslation),
          restRotation: List<double>.unmodifiable(sourceRotation),
          restScale: List<double>.unmodifiable(targetJointSource.restScale),
          tags: targetJointSource.tags,
        );
        sourceJoints.add(sourceJoint);
        sourceJointBySourceId[sourceJoint.id] = sourceJoint;
      }
      final sourceSkeleton = SourceSkeleton(
        name: 'f3_bone_local_rig',
        joints: List<SourceJoint>.unmodifiable(sourceJoints),
      );

      // Rest world positions match target; local TRS differs.
      final sourceRestPose = _referenceFk(
        sourceSkeleton,
        const <SourceTrack>[],
        0,
      );
      final rootSourceId = canonicalToSourceId['hips']!;
      final leftArmSourceId = canonicalToSourceId['leftUpperArm']!;
      final leftForeArmSourceId = canonicalToSourceId['leftLowerArm']!;
      final sourceRestRootRotation =
          sourceRestPose.worldRotation[rootSourceId]!;
      expect(
        refRotationDegrees(sourceRestRootRotation, const <double>[0, 0, 0, 1]),
        closeTo(90, 1e-6),
        reason: 'source bone-local root carries the 90 degree frame yaw',
      );
      expect(sourceSkeleton.byId(leftArmSourceId)!.restRotation, <double>[
        0,
        0,
        0,
        1,
      ]);
      expectVecClose(
        sourceSkeleton.byId(leftForeArmSourceId)!.restTranslation,
        refQuatRotate(
          frameYawInverse,
          canonical.skeleton
              .byId(canonicalToSourceId['leftLowerArm']!)!
              .restTranslation,
        ),
        tolerance: 1e-12,
      );
      expect(
        sourceSkeleton.byId(leftForeArmSourceId)!.restTranslation,
        isNot(
          equals(
            targetDefinition[targetDefinition.indexOfId('leftLowerArm')!]
                .restTranslation,
          ),
        ),
      );
      var maxRestPositionDifference = 0.0;
      for (final spec in canonicalHumanoidJoints) {
        final sourceId = canonicalToSourceId[spec.canonicalId]!;
        final targetIndex = targetDefinition.indexOfId(spec.canonicalId)!;
        final sourcePosition = sourceRestPose.worldPosition[sourceId]!;
        final targetRestWorld = targetDefinition.restWorldMatrices[targetIndex];
        final targetPosition = <double>[
          targetRestWorld[12],
          targetRestWorld[13],
          targetRestWorld[14],
        ];
        final delta = length3(subtract3(sourcePosition, targetPosition));
        maxRestPositionDifference = math.max(maxRestPositionDifference, delta);
      }
      expect(
        maxRestPositionDifference,
        lessThanOrEqualTo(1e-9),
        reason:
            'source bone-local and target world-aligned rest worlds share positions',
      );

      // Target paths are preserved (canonical normalized paths).
      expect(
        targetDefinition[targetDefinition.indexOfId('leftHand')!].path,
        'Hips/Spine/Spine1/Spine2/LeftShoulder/LeftUpperArm/LeftLowerArm/LeftHand',
      );

      // Source local tracks in bone-local frames (runtime basis already).
      final rootRest = sourceJointBySourceId[rootSourceId]!.restTranslation;
      final handsRest = sourceJointBySourceId[canonicalToSourceId['leftHand']!]!
          .restTranslation;
      final rootHeading = refQuatMultiply(
        frameYaw,
        refQuatFromAxisAngle(<double>[0, 1, 0], -30 * math.pi / 180),
      );
      final leftArmRaise = refQuatFromAxisAngle(<double>[
        0,
        0,
        1,
      ], -math.pi / 2);
      final leftElbowBend = refQuatFromAxisAngle(<double>[
        1,
        0,
        0,
      ], 45 * math.pi / 180);
      final spineTwist = refQuatFromAxisAngle(<double>[
        0,
        0,
        1,
      ], 20 * math.pi / 180);
      final head0 = <double>[0, 0, 0, 1];
      final head1 = refQuatFromAxisAngle(<double>[0, 1, 0], 15 * math.pi / 180);
      final head2 = refQuatFromAxisAngle(<double>[0, 1, 0], 30 * math.pi / 180);
      const headIn0 = <double>[0, 0, 0, 0];
      const headOut0 = <double>[0.05, 0.02, 0, 0];
      const headIn1 = <double>[0.04, 0.01, 0, 0];
      const headOut1 = <double>[0.06, 0, 0.01, 0];
      const headIn2 = <double>[0.02, 0, 0, 0];
      const headOut2 = <double>[0, 0, 0, 0];
      final sourceTracks = <SourceTrack>[
        SourceTrack(
          jointId: rootSourceId,
          channel: MotionChannel.translation,
          interpolation: MotionInterpolation.linear,
          times: const <double>[0, 1],
          values: <double>[
            ...rootRest,
            rootRest[0],
            rootRest[1],
            rootRest[2] - 1,
          ],
        ),
        SourceTrack(
          jointId: rootSourceId,
          channel: MotionChannel.rotation,
          interpolation: MotionInterpolation.linear,
          times: const <double>[0, 1],
          values: <double>[...frameYaw, ...rootHeading],
        ),
        SourceTrack(
          jointId: leftArmSourceId,
          channel: MotionChannel.rotation,
          interpolation: MotionInterpolation.linear,
          times: const <double>[0, 1],
          values: <double>[0, 0, 0, 1, ...leftArmRaise],
        ),
        SourceTrack(
          jointId: leftForeArmSourceId,
          channel: MotionChannel.rotation,
          interpolation: MotionInterpolation.linear,
          times: const <double>[0, 1],
          values: <double>[0, 0, 0, 1, ...leftElbowBend],
        ),
        SourceTrack(
          jointId: canonicalToSourceId['leftHand']!,
          channel: MotionChannel.translation,
          interpolation: MotionInterpolation.linear,
          times: const <double>[0, 1],
          values: <double>[
            ...handsRest,
            handsRest[0],
            handsRest[1] + 0.05,
            handsRest[2],
          ],
        ),
        SourceTrack(
          jointId: canonicalToSourceId['spine']!,
          channel: MotionChannel.rotation,
          interpolation: MotionInterpolation.linear,
          times: const <double>[0, 1],
          values: <double>[0, 0, 0, 1, ...spineTwist],
        ),
        SourceTrack(
          jointId: canonicalToSourceId['head']!,
          channel: MotionChannel.rotation,
          interpolation: MotionInterpolation.cubicSpline,
          times: const <double>[0, 0.5, 1],
          values: <double>[
            ...headIn0,
            ...head0,
            ...headOut0,
            ...headIn1,
            ...head1,
            ...headOut1,
            ...headIn2,
            ...head2,
            ...headOut2,
          ],
        ),
      ];
      final take = SourceTake(
        id: 'f3_bone_local_take',
        name: 'f3_bone_local_take',
        duration: 1.0,
        sourceFps: 30,
        frameCount: 31,
        tracks: List<SourceTrack>.unmodifiable(sourceTracks),
      );

      // A tiny scale roundoff on one child must not switch the hips
      // from world frame alignment to a rotating local rest delta.
      final rounded = SkeletonNormalizer.normalizeTake(
        take: take,
        basis: runtimeBasis,
        target: target,
        sourceSkeleton: SourceSkeleton(
          name: sourceSkeleton.name,
          joints: [
            for (final j in sourceJoints)
              if (j.id == leftForeArmSourceId)
                SourceJoint(
                  id: j.id,
                  name: j.name,
                  path: j.path,
                  parentId: j.parentId,
                  restTranslation: j.restTranslation,
                  restRotation: j.restRotation,
                  restScale: const [1.00000012, 1, 1],
                  tags: j.tags,
                )
              else
                j,
          ],
        ),
      );
      expect(
        (rounded.metadata['restCorrection'] as Map)['frameAligned'],
        isTrue,
      );

      final result = SkeletonNormalizer.normalizeTake(
        take: take,
        sourceSkeleton: sourceSkeleton,
        basis: runtimeBasis,
        target: target,
      );
      expect(
        result.classification,
        NormalizationClassification.compatibleWithRestCorrection,
      );
      final correction =
          result.metadata['restCorrection']! as Map<String, Object?>;
      expect(correction['frameAligned'], isTrue);
      expect(correction['frameAlignmentMode'], 'worldPoseAligned');
      expect(correction['jointCount'], 22);
      expect(result.sourceToTargetJointIds[rootSourceId], 'hips');
      expect(result.sourceToTargetJointIds[leftArmSourceId], 'leftUpperArm');

      // Target head cubic track values and tangents are frame-aligned linearly.
      final headTrack = result.clip.tracks.firstWhere(
        (track) =>
            track.jointIndex == targetDefinition.indexOfId('head') &&
            track.channel == MotionChannel.rotation,
      );
      expect(headTrack.interpolation, MotionInterpolation.cubicSpline);
      final alignedHead1Value = refQuatNormalize(
        refQuatMultiply(frameYaw, refQuatMultiply(head1, frameYawInverse)),
      );
      final alignedHeadOut0 = refQuatMultiply(
        frameYaw,
        refQuatMultiply(headOut0, frameYawInverse),
      );
      final alignedHeadIn1 = refQuatMultiply(
        frameYaw,
        refQuatMultiply(headIn1, frameYawInverse),
      );
      expectVecClose(headTrack.values.sublist(4, 8), head0, tolerance: 1e-9);
      expectVecClose(
        headTrack.values.sublist(16, 20),
        alignedHead1Value,
        tolerance: 1e-9,
      );
      expectVecClose(
        headTrack.values.sublist(8, 12),
        alignedHeadOut0,
        tolerance: 1e-9,
      );
      expectVecClose(
        headTrack.values.sublist(12, 16),
        alignedHeadIn1,
        tolerance: 1e-9,
      );

      // Recompose target rest + normalized tracks and compare against source
      // world poses (positions exact; orientations aligned to target rest).
      final sourceRestWorldRotation = <String, List<double>>{
        for (final joint in sourceSkeleton.joints)
          joint.id: sourceRestPose.worldRotation[joint.id]!,
      };
      var maxPositionError = 0.0;
      var maxAlignedAngleError = 0.0;
      final sampleTimes = <double>[0, 0.25, 0.5, 0.75, 1.0];
      for (final time in sampleTimes) {
        final sourcePose = _referenceFk(sourceSkeleton, sourceTracks, time);
        final targetPose = sampleClip(result.clip, targetDefinition, time);
        for (final spec in canonicalHumanoidJoints) {
          final sourceId = canonicalToSourceId[spec.canonicalId]!;
          final targetIndex = targetDefinition.indexOfId(spec.canonicalId)!;
          final sourcePosition = sourcePose.worldPosition[sourceId]!;
          final targetPosition = <double>[
            targetPose.world.translations[targetIndex * 3],
            targetPose.world.translations[targetIndex * 3 + 1],
            targetPose.world.translations[targetIndex * 3 + 2],
          ];
          final positionError = length3(
            subtract3(sourcePosition, targetPosition),
          );
          maxPositionError = math.max(maxPositionError, positionError);
          expect(
            positionError,
            lessThanOrEqualTo(_positionBudgetMetres),
            reason:
                't=$time ${spec.canonicalId} target world position '
                '$targetPosition vs source $sourcePosition',
          );
          final sourceWorldRotation = sourcePose.worldRotation[sourceId]!;
          final sourceRestRotation = sourceRestWorldRotation[sourceId]!;
          // Target rest world orientation is identity, so the rest-frame
          // alignment is conj(sourceRestWorldRotation).
          final alignedSourceRotation = refQuatNormalize(
            refQuatMultiply(
              sourceWorldRotation,
              refQuatConjugate(sourceRestRotation),
            ),
          );
          final targetWorldRotation = <double>[
            targetPose.world.rotations[targetIndex * 4],
            targetPose.world.rotations[targetIndex * 4 + 1],
            targetPose.world.rotations[targetIndex * 4 + 2],
            targetPose.world.rotations[targetIndex * 4 + 3],
          ];
          final angleError = refRotationDegrees(
            targetWorldRotation,
            alignedSourceRotation,
          );
          maxAlignedAngleError = math.max(maxAlignedAngleError, angleError);
          expect(
            angleError,
            lessThanOrEqualTo(_angleBudgetDegrees),
            reason:
                't=$time ${spec.canonicalId} aligned orientation error '
                '$angleError deg',
          );
        }
        final start = sampleClip(result.clip, targetDefinition, 0);
        if (time == 0) {
          expect(maxReferenceDelta(start), lessThan(1e-9));
        }
      }
      // Keep numeric evidence available for the verification report.
      // ignore: avoid_print
      print(
        'SL012_F3_MEASUREMENTS '
        'maxPositionErrorMetres=${maxPositionError.toStringAsExponential(3)} '
        'maxAlignedAngleErrorDegrees=${maxAlignedAngleError.toStringAsExponential(3)}',
      );
    },
  );
}
