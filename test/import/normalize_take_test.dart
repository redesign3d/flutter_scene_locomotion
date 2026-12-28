/// SL-012 take normalization: classification, rest correction, heading probes,
/// quaternion sign/tangent continuity and structured rejection diagnostics.
library;

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/import/normalize.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';

import 'normalize_fixtures.dart';
import 'normalize_test_support.dart';

NormalizedSkeleton _normalizeTarget(FixtureSkeleton fixture) =>
    SkeletonNormalizer.normalizeSkeleton(
      source: fixture.skeleton,
      basis: fixture.basis,
    );

List<RuntimeTrackSpec> _restTracks(FixtureSkeleton fixture) {
  final tracks = <RuntimeTrackSpec>[];
  for (final spec in canonicalHumanoidJoints) {
    if (!fixture.canonicalToSourceId.containsKey(spec.canonicalId)) continue;
    tracks.add(
      RuntimeTrackSpec(
        canonicalId: spec.canonicalId,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: const <double>[0, 1],
        runtimeValues: <double>[
          ...fixture.restTranslation(spec.canonicalId),
          ...fixture.restTranslation(spec.canonicalId),
        ],
      ),
    );
    tracks.add(
      RuntimeTrackSpec(
        canonicalId: spec.canonicalId,
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.linear,
        times: const <double>[0, 1],
        runtimeValues: <double>[
          ...fixture.restRotation(spec.canonicalId),
          ...fixture.restRotation(spec.canonicalId),
        ],
      ),
    );
    tracks.add(
      RuntimeTrackSpec(
        canonicalId: spec.canonicalId,
        channel: MotionChannel.scale,
        interpolation: MotionInterpolation.linear,
        times: const <double>[0, 1],
        runtimeValues: <double>[
          ...fixture.restScale(spec.canonicalId),
          ...fixture.restScale(spec.canonicalId),
        ],
      ),
    );
  }
  return tracks;
}

List<double> _forwardTranslationTrack(
  List<double> rest,
  List<double> displacement,
) => <double>[
  ...rest,
  rest[0] + displacement[0],
  rest[1] + displacement[1],
  rest[2] + displacement[2],
];

void main() {
  group('compatible takes and heading probes', () {
    for (final basis in <SourceBasis>[runtimeBasis, cmZUpBasis]) {
      test(
        'one-metre forward move in ${basis.toJson()} travels runtime -Z',
        () {
          final fixture = buildHumanoidFixture(basis: basis);
          final target = _normalizeTarget(fixture);
          final take = buildSourceTake(
            fixture: fixture,
            id: 'walk_forward',
            tracks: <RuntimeTrackSpec>[
              RuntimeTrackSpec(
                canonicalId: 'hips',
                channel: MotionChannel.translation,
                interpolation: MotionInterpolation.linear,
                times: const <double>[0, 1],
                runtimeValues: _forwardTranslationTrack(
                  fixture.restTranslation('hips'),
                  const <double>[0, 0, -1],
                ),
              ),
            ],
          );
          final result = SkeletonNormalizer.normalizeTake(
            take: take,
            sourceSkeleton: fixture.skeleton,
            basis: basis,
            target: target,
          );
          expect(result.id, 'walk_forward');
          expect(result.classification, NormalizationClassification.compatible);
          expect(result.mappingConfidence, closeTo(1.0, 1e-12));
          expect(result.clip.id, 'walk_forward');
          expect(
            result.clip.skeletonFingerprint,
            target.definition.fingerprint,
          );
          expect(result.clip.duration, 1.0);
          expect(result.clip.tracks.length, 1);
          final track = result.clip.tracks.single;
          expect(track.jointIndex, target.definition.indexOfId('hips'));
          expect(track.channel, MotionChannel.translation);
          expect(track.times, <double>[0, 1]);
          expectVecClose(
            track.values,
            <double>[0, 1, 0, 0, 1, -1],
            tolerance: 1e-9,
            reason: '${basis.toJson()} normalized hips track',
          );
          expect(
            result.sourceToTargetJointIds[fixture.sourceIdFor('hips')],
            'hips',
          );
          expect(result.sourceToTargetJointIds.length, 22);

          final start = sampleClip(result.clip, target.definition, 0);
          expect(maxReferenceDelta(start), lessThan(1e-9));
          final end = sampleClip(result.clip, target.definition, 1);
          final hipsDelta = subtract3(
            end.worldTranslation('hips'),
            start.worldTranslation('hips'),
          );
          expectVecClose(
            hipsDelta,
            <double>[0, 0, -1],
            tolerance: 1e-9,
            reason: '${basis.toJson()} forward travel',
          );
          expect(length3(hipsDelta), closeTo(1.0, 1e-9));
          // Bone labels keep left/right sides.
          expect(
            end.worldTranslation('leftHand')[0],
            lessThan(end.worldTranslation('rightHand')[0]),
          );
          expect(
            end.worldTranslation('leftFoot')[0],
            lessThan(end.worldTranslation('rightFoot')[0]),
          );
          expect(end.localTranslation('hips')[0], closeTo(0, 1e-9));
          expect(end.localTranslation('hips')[1], closeTo(1.0, 1e-9));
          expect(end.localTranslation('hips')[2], closeTo(-1.0, 1e-9));
        },
      );
    }

    test('four heading probes keep forward, turn and bone sides', () {
      final fixture = buildHumanoidFixture();
      final target = _normalizeTarget(fixture);
      final probeSummary = <Map<String, Object?>>[];
      for (final heading in <double>[0, 90, 180, 270]) {
        final headingQuat = refQuatFromAxisAngle(<double>[
          0,
          1,
          0,
        ], -heading * math.pi / 180);
        final move = headingForwardVector(heading);
        final take = buildSourceTake(
          fixture: fixture,
          id: 'heading_${heading.toInt()}',
          tracks: <RuntimeTrackSpec>[
            RuntimeTrackSpec(
              canonicalId: 'hips',
              channel: MotionChannel.rotation,
              interpolation: MotionInterpolation.linear,
              times: const <double>[0, 1],
              runtimeValues: <double>[0, 0, 0, 1, ...headingQuat],
            ),
            RuntimeTrackSpec(
              canonicalId: 'hips',
              channel: MotionChannel.translation,
              interpolation: MotionInterpolation.linear,
              times: const <double>[0, 1],
              runtimeValues: _forwardTranslationTrack(
                fixture.restTranslation('hips'),
                move,
              ),
            ),
          ],
        );
        final result = SkeletonNormalizer.normalizeTake(
          take: take,
          sourceSkeleton: fixture.skeleton,
          basis: runtimeBasis,
          target: target,
        );
        expect(result.classification, NormalizationClassification.compatible);
        final start = sampleClip(result.clip, target.definition, 0);
        expect(maxReferenceDelta(start), lessThan(1e-9));
        final end = sampleClip(result.clip, target.definition, 1);
        final hipsRot = end.worldRotation('hips');
        final forward = refQuatRotate(hipsRot, const <double>[0, 0, -1]);
        expectVecClose(
          forward,
          headingForwardVector(heading),
          tolerance: 1e-9,
          reason: 'heading $heading forward',
        );
        final moved = subtract3(
          end.worldTranslation('hips'),
          start.worldTranslation('hips'),
        );
        expectVecClose(
          moved,
          move,
          tolerance: 1e-9,
          reason: 'heading $heading translation',
        );
        expect(length3(moved), closeTo(1.0, 1e-9));
        final leftVector = headingLeftVector(heading);
        final rightVector = headingRightVector(heading);
        final leftHand = subtract3(
          end.worldTranslation('leftHand'),
          end.worldTranslation('hips'),
        );
        final rightHand = subtract3(
          end.worldTranslation('rightHand'),
          end.worldTranslation('hips'),
        );
        final leftFoot = subtract3(
          end.worldTranslation('leftFoot'),
          end.worldTranslation('hips'),
        );
        final rightFoot = subtract3(
          end.worldTranslation('rightFoot'),
          end.worldTranslation('hips'),
        );
        expect(
          dot3(leftHand, leftVector),
          greaterThan(0.3),
          reason: 'heading $heading leftHand stays left',
        );
        expect(
          dot3(rightHand, rightVector),
          greaterThan(0.3),
          reason: 'heading $heading rightHand stays right',
        );
        expect(
          dot3(leftFoot, leftVector),
          greaterThan(0.05),
          reason: 'heading $heading leftFoot stays left',
        );
        expect(
          dot3(rightFoot, rightVector),
          greaterThan(0.05),
          reason: 'heading $heading rightFoot stays right',
        );
        if (heading == 90) {
          // 90 degree turn probe: forward now points +X, sides swap in world.
          expectVecClose(forward, <double>[1, 0, 0], tolerance: 1e-9);
          expect(
            end.worldTranslation('leftHand')[2],
            lessThan(end.worldTranslation('hips')[2]),
          );
          expect(
            end.worldTranslation('rightHand')[2],
            greaterThan(end.worldTranslation('hips')[2]),
          );
        }
        probeSummary.add(<String, Object?>{
          'headingDegrees': heading,
          'hipsForward': forward,
          'hipsDisplacement': moved,
          'leftHandOffset': leftHand,
          'rightHandOffset': rightHand,
          'leftFootOffset': leftFoot,
          'rightFootOffset': rightFoot,
          'headWorld': end.worldTranslation('head'),
        });
      }
      expect(probeSummary.length, 4);
    });

    test('left-hand raise stays on the left side without moving right arm', () {
      final fixture = buildHumanoidFixture();
      final target = _normalizeTarget(fixture);
      final raise = refQuatFromAxisAngle(<double>[0, 0, 1], -math.pi / 2);
      final take = buildSourceTake(
        fixture: fixture,
        id: 'left_arm_raise',
        tracks: <RuntimeTrackSpec>[
          RuntimeTrackSpec(
            canonicalId: 'leftUpperArm',
            channel: MotionChannel.rotation,
            interpolation: MotionInterpolation.linear,
            times: const <double>[0, 1],
            runtimeValues: <double>[0, 0, 0, 1, ...raise],
          ),
        ],
      );
      final result = SkeletonNormalizer.normalizeTake(
        take: take,
        sourceSkeleton: fixture.skeleton,
        basis: runtimeBasis,
        target: target,
      );
      expect(result.classification, NormalizationClassification.compatible);
      final start = sampleClip(result.clip, target.definition, 0);
      final end = sampleClip(result.clip, target.definition, 1);
      expect(maxReferenceDelta(start), lessThan(1e-9));
      expect(
        end.worldTranslation('leftHand')[1] -
            start.worldTranslation('leftHand')[1],
        greaterThan(0.4),
        reason: 'left hand raises upward',
      );
      expectVecClose(
        end.worldTranslation('rightHand'),
        start.worldTranslation('rightHand'),
        tolerance: 1e-9,
        reason: 'right hand stays still',
      );
      expect(end.worldTranslation('leftHand')[0], lessThan(-0.1));
      expect(end.worldTranslation('rightHand')[0], greaterThan(0.1));
      expect(
        refRotationDegrees(end.localRotation('leftUpperArm'), raise),
        lessThan(0.05),
      );
    });

    test('asymmetric foot event maps to the left foot marker', () {
      final fixture = buildHumanoidFixture();
      final target = _normalizeTarget(fixture);
      final restFoot = fixture.restTranslation('leftFoot');
      final lift = <double>[restFoot[0], restFoot[1] + 0.12, restFoot[2]];
      final take = buildSourceTake(
        fixture: fixture,
        id: 'asymmetric_step',
        duration: 1.0,
        tracks: <RuntimeTrackSpec>[
          RuntimeTrackSpec(
            canonicalId: 'leftFoot',
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: const <double>[0, 0.5, 1],
            runtimeValues: <double>[...restFoot, ...lift, ...restFoot],
          ),
        ],
        events: const <RuntimeEventSpec>[
          RuntimeEventSpec(
            id: 'footstep_left',
            time: 0.5,
            canonicalJointId: 'leftFoot',
            metadata: <String, Object?>{'side': 'left', 'note': 'authored'},
          ),
          RuntimeEventSpec(
            id: 'early_event',
            time: 0.25,
            canonicalJointId: 'head',
            metadata: <String, Object?>{'side': 'center'},
          ),
        ],
      );
      final result = SkeletonNormalizer.normalizeTake(
        take: take,
        sourceSkeleton: fixture.skeleton,
        basis: runtimeBasis,
        target: target,
      );
      expect(result.clip.markers.length, 2);
      // Markers are sorted by time.
      expect(result.clip.markers.map((marker) => marker.id).toList(), <String>[
        'early_event',
        'footstep_left',
      ]);
      final marker = result.clip.markers[1];
      expect(marker.time, 0.5);
      expect(marker.bone, 'leftFoot');
      expect(marker.side, 'left');
      expect(marker.metadata['provenance'], 'sourceEvent');
      expect(marker.metadata['sourceEventId'], 'footstep_left');
      expect(marker.metadata['sourceJointId'], fixture.sourceIdFor('leftFoot'));
      expect(marker.metadata['note'], 'authored');
      expect(result.clip.markers[0].bone, 'head');
      expect(result.clip.markers[0].side, 'center');

      final start = sampleClip(result.clip, target.definition, 0);
      final posed = sampleClip(result.clip, target.definition, 0.5);
      expect(
        posed.localTranslation('leftFoot')[1] -
            start.localTranslation('leftFoot')[1],
        closeTo(0.12, 1e-9),
      );
      expectVecClose(
        posed.localTranslation('rightFoot'),
        start.localTranslation('rightFoot'),
        tolerance: 1e-9,
      );
      expect(
        posed.worldTranslation('leftFoot')[0],
        lessThan(posed.worldTranslation('rightFoot')[0]),
      );
      expect(result.clip.metadata['source'], isA<Map<String, Object?>>());
      expect(
        result.clip.metadata['normalization'],
        isA<Map<String, Object?>>(),
      );
      final normalization =
          result.clip.metadata['normalization']! as Map<String, Object?>;
      expect(normalization['classification'], 'compatible');
      expect(normalization['confidence'], closeTo(1.0, 1e-12));
    });

    test('left-handed and centimetre bases keep sides and travel', () {
      for (final basis in <SourceBasis>[leftHandedZForwardBasis, cmZUpBasis]) {
        final fixture = buildHumanoidFixture(basis: basis);
        final target = _normalizeTarget(fixture);
        final raise = refQuatFromAxisAngle(<double>[0, 0, 1], -math.pi / 2);
        final take = buildSourceTake(
          fixture: fixture,
          id: 'side_probe_${basis.unitScaleMetres}',
          tracks: <RuntimeTrackSpec>[
            RuntimeTrackSpec(
              canonicalId: 'hips',
              channel: MotionChannel.translation,
              interpolation: MotionInterpolation.linear,
              times: const <double>[0, 1],
              runtimeValues: _forwardTranslationTrack(
                fixture.restTranslation('hips'),
                const <double>[0, 0, -1],
              ),
            ),
            RuntimeTrackSpec(
              canonicalId: 'leftUpperArm',
              channel: MotionChannel.rotation,
              interpolation: MotionInterpolation.linear,
              times: const <double>[0, 1],
              runtimeValues: <double>[0, 0, 0, 1, ...raise],
            ),
          ],
        );
        final result = SkeletonNormalizer.normalizeTake(
          take: take,
          sourceSkeleton: fixture.skeleton,
          basis: basis,
          target: target,
        );
        expect(result.classification, NormalizationClassification.compatible);
        final start = sampleClip(result.clip, target.definition, 0);
        final end = sampleClip(result.clip, target.definition, 1);
        expect(
          length3(
            subtract3(
              end.worldTranslation('hips'),
              start.worldTranslation('hips'),
            ),
          ),
          closeTo(1.0, 1e-9),
          reason: '${basis.toJson()} travel length',
        );
        expectVecClose(
          subtract3(
            end.worldTranslation('hips'),
            start.worldTranslation('hips'),
          ),
          <double>[0, 0, -1],
          tolerance: 1e-9,
        );
        expect(
          end.worldTranslation('leftHand')[1] -
              start.worldTranslation('leftHand')[1],
          greaterThan(0.4),
        );
        expect(
          end.worldTranslation('leftHand')[0],
          lessThan(end.worldTranslation('rightHand')[0]),
        );
        expect(
          end.worldTranslation('leftFoot')[0],
          lessThan(end.worldTranslation('rightFoot')[0]),
        );
      }
    });

    test('take profile mapping resolves namespaced Mixamo names', () {
      final plain = buildHumanoidFixture();
      final target = _normalizeTarget(plain);
      final fixture = buildHumanoidFixture(namespace: 'mixamorig:');
      final take = buildSourceTake(
        fixture: fixture,
        id: 'namespaced_take',
        tracks: <RuntimeTrackSpec>[
          RuntimeTrackSpec(
            canonicalId: 'hips',
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: const <double>[0, 1],
            runtimeValues: _forwardTranslationTrack(
              fixture.restTranslation('hips'),
              const <double>[0, 0, -1],
            ),
          ),
        ],
      );
      final result = SkeletonNormalizer.normalizeTake(
        take: take,
        sourceSkeleton: fixture.skeleton,
        basis: runtimeBasis,
        target: target,
      );
      expect(result.classification, NormalizationClassification.compatible);
      expect(result.mappingConfidence, closeTo(0.98, 1e-12));
      final mapping = result.metadata['mapping']! as List<Object?>;
      expect(mapping.length, 22);
      for (final entry in mapping) {
        final map = entry! as Map<String, Object?>;
        expect(map['method'], 'profileNamespace');
        expect(map['confidence'], 0.98);
        expect(map['strippedNamespace'], isTrue);
      }
      expect(
        result.sourceToTargetJointIds['mixamorig:LeftArm'],
        'leftUpperArm',
      );
      final end = sampleClip(result.clip, target.definition, 1);
      final start = sampleClip(result.clip, target.definition, 0);
      expectVecClose(
        subtract3(end.worldTranslation('hips'), start.worldTranslation('hips')),
        <double>[0, 0, -1],
        tolerance: 1e-9,
      );
    });

    test('take full-path resolution beats an explicit alias override', () {
      final fixture = buildHumanoidFixture();
      final target = _normalizeTarget(fixture);
      final take = buildSourceTake(
        fixture: fixture,
        id: 'full_path_priority',
        tracks: _restTracks(fixture),
      );
      final result = SkeletonNormalizer.normalizeTake(
        take: take,
        sourceSkeleton: fixture.skeleton,
        basis: runtimeBasis,
        target: target,
        explicitMapping: const <String, String>{'LeftArm': 'leftToeBase'},
      );
      expect(result.classification, NormalizationClassification.compatible);
      expect(result.sourceToTargetJointIds['LeftArm'], 'leftUpperArm');
      expect(result.sourceToTargetJointIds['LeftToeBase'], 'leftToeBase');
    });

    test('structural Armature root stays pass-through for takes', () {
      final fixture = buildHumanoidFixture(includeArmatureRoot: true);
      final target = _normalizeTarget(fixture);
      expect(target.definition.jointCount, 23);
      expect(target.definition.indexOfId('Armature'), isNotNull);
      expect(target.definition.indexOfId('hips'), isNotNull);
      expect(
        target.definition[target.definition.indexOfId('hips')!].parent,
        target.definition.indexOfId('Armature'),
      );
      final take = buildSourceTake(
        fixture: fixture,
        id: 'armature_root_walk',
        tracks: <RuntimeTrackSpec>[
          RuntimeTrackSpec(
            canonicalId: 'hips',
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: const <double>[0, 1],
            runtimeValues: _forwardTranslationTrack(
              fixture.restTranslation('hips'),
              const <double>[0, 0, -1],
            ),
          ),
        ],
      );
      final result = SkeletonNormalizer.normalizeTake(
        take: take,
        sourceSkeleton: fixture.skeleton,
        basis: runtimeBasis,
        target: target,
      );
      expect(result.classification, NormalizationClassification.compatible);
      final start = sampleClip(result.clip, target.definition, 0);
      expect(maxReferenceDelta(start), lessThan(1e-9));
      final end = sampleClip(result.clip, target.definition, 1);
      expectVecClose(
        subtract3(end.worldTranslation('hips'), start.worldTranslation('hips')),
        <double>[0, 0, -1],
        tolerance: 1e-9,
      );
      expect(result.metadata['unmappedUnanimatedJoints'], <Object?>[]);
    });
  });

  group('matched rest and rest correction', () {
    test('matched rest tracks return target reference with zero motion', () {
      for (final basis in <SourceBasis>[
        runtimeBasis,
        cmZUpBasis,
        facingPiBasis,
      ]) {
        final fixture = buildHumanoidFixture(basis: basis);
        final target = _normalizeTarget(fixture);
        final take = buildSourceTake(
          fixture: fixture,
          id: 'rest_only',
          tracks: _restTracks(fixture),
        );
        final result = SkeletonNormalizer.normalizeTake(
          take: take,
          sourceSkeleton: fixture.skeleton,
          basis: basis,
          target: target,
        );
        expect(result.classification, NormalizationClassification.compatible);
        expect(result.clip.tracks.length, 66);
        for (final time in <double>[0, 0.5, 1]) {
          final pose = sampleClip(result.clip, target.definition, time);
          expect(
            maxReferenceDelta(pose),
            lessThan(1e-9),
            reason: '${basis.toJson()} t=$time zero motion',
          );
        }
      }
    });

    test('matching-topology rest-axis difference applies delta correctly', () {
      final restYaw = refQuatFromAxisAngle(<double>[
        0,
        1,
        0,
      ], 35 * math.pi / 180);
      final fixture = buildHumanoidFixture(
        restRotationRuntime: <String, List<double>>{'leftUpperArm': restYaw},
      );
      final target = _normalizeTarget(buildHumanoidFixture());
      final delta = refQuatFromAxisAngle(<double>[0, 0, 1], 40 * math.pi / 180);
      final posed = refQuatNormalize(refQuatMultiply(restYaw, delta));
      final take = buildSourceTake(
        fixture: fixture,
        id: 'rest_axis_delta',
        tracks: <RuntimeTrackSpec>[
          RuntimeTrackSpec(
            canonicalId: 'leftUpperArm',
            channel: MotionChannel.rotation,
            interpolation: MotionInterpolation.linear,
            times: const <double>[0, 1],
            runtimeValues: <double>[...restYaw, ...posed],
          ),
        ],
      );
      final result = SkeletonNormalizer.normalizeTake(
        take: take,
        sourceSkeleton: fixture.skeleton,
        basis: runtimeBasis,
        target: target,
      );
      expect(
        result.classification,
        NormalizationClassification.compatibleWithRestCorrection,
      );
      expect(result.clip.skeletonFingerprint, target.definition.fingerprint);
      expect(
        result.diagnostics.any(
          (d) => d.code == 'normalize.rest_correction_applied',
        ),
        isTrue,
      );
      final correction =
          result.metadata['restCorrection']! as Map<String, Object?>;
      expect(correction['jointCount'], 1);
      expect(correction['maxRotationDegrees']! as double, closeTo(35.0, 1e-6));
      final start = sampleClip(result.clip, target.definition, 0);
      expect(maxReferenceDelta(start), lessThan(1e-9));
      final end = sampleClip(result.clip, target.definition, 1);
      expect(
        refRotationDegrees(end.localRotation('leftUpperArm'), delta),
        lessThan(0.05),
        reason: 'delta applied in target rest frame',
      );
      expectVecClose(
        end.localTranslation('leftUpperArm'),
        target
            .definition[target.definition.indexOfId('leftUpperArm')!]
            .restTranslation,
        tolerance: 1e-9,
      );
    });

    test(
      'rest translation difference corrects zero motion and forward delta',
      () {
        final fixture = buildHumanoidFixture(
          restTranslationRuntime: const <String, List<double>>{
            'hips': <double>[0.1, 1.05, -0.05],
          },
        );
        final target = _normalizeTarget(buildHumanoidFixture());
        final rest = fixture.restTranslation('hips');
        final take = buildSourceTake(
          fixture: fixture,
          id: 'rest_translation',
          tracks: <RuntimeTrackSpec>[
            RuntimeTrackSpec(
              canonicalId: 'hips',
              channel: MotionChannel.translation,
              interpolation: MotionInterpolation.linear,
              times: const <double>[0, 1],
              runtimeValues: _forwardTranslationTrack(rest, const <double>[
                0,
                0,
                -1,
              ]),
            ),
          ],
        );
        final result = SkeletonNormalizer.normalizeTake(
          take: take,
          sourceSkeleton: fixture.skeleton,
          basis: runtimeBasis,
          target: target,
        );
        expect(
          result.classification,
          NormalizationClassification.compatibleWithRestCorrection,
        );
        final correction =
            result.metadata['restCorrection']! as Map<String, Object?>;
        expect(correction['jointCount'], 1);
        final start = sampleClip(result.clip, target.definition, 0);
        expect(maxReferenceDelta(start), lessThan(1e-9));
        final end = sampleClip(result.clip, target.definition, 1);
        expectVecClose(
          sampleClip(
            result.clip,
            target.definition,
            1,
          ).localTranslation('hips'),
          <double>[0, 1, -1],
          tolerance: 1e-9,
        );
        expectVecClose(
          subtract3(
            end.worldTranslation('hips'),
            start.worldTranslation('hips'),
          ),
          <double>[0, 0, -1],
          tolerance: 1e-9,
        );
      },
    );

    test(
      'combined rotation and translation rest correction matches reference',
      () {
        final restYaw = refQuatFromAxisAngle(<double>[
          0,
          1,
          0,
        ], 30 * math.pi / 180);
        const restTranslation = <double>[0.05, 1.02, 0.03];
        final fixture = buildHumanoidFixture(
          restTranslationRuntime: const <String, List<double>>{
            'hips': restTranslation,
          },
          restRotationRuntime: <String, List<double>>{'hips': restYaw},
        );
        final target = _normalizeTarget(buildHumanoidFixture());
        const targetRestTranslation = <double>[0, 1.0, 0];
        const targetRestRotation = <double>[0, 0, 0, 1];
        final poseTranslation = <double>[
          restTranslation[0] + 0.2,
          restTranslation[1] + 0.1,
          restTranslation[2] - 0.4,
        ];
        final poseRotation = refQuatFromAxisAngle(<double>[
          1,
          0,
          0,
        ], 50 * math.pi / 180);
        final take = buildSourceTake(
          fixture: fixture,
          id: 'combined_rest_correction',
          tracks: <RuntimeTrackSpec>[
            RuntimeTrackSpec(
              canonicalId: 'hips',
              channel: MotionChannel.translation,
              interpolation: MotionInterpolation.linear,
              times: const <double>[0, 1],
              runtimeValues: <double>[...restTranslation, ...poseTranslation],
            ),
            RuntimeTrackSpec(
              canonicalId: 'hips',
              channel: MotionChannel.rotation,
              interpolation: MotionInterpolation.linear,
              times: const <double>[0, 1],
              runtimeValues: <double>[...restYaw, ...poseRotation],
            ),
          ],
        );
        final result = SkeletonNormalizer.normalizeTake(
          take: take,
          sourceSkeleton: fixture.skeleton,
          basis: runtimeBasis,
          target: target,
        );
        expect(
          result.classification,
          NormalizationClassification.compatibleWithRestCorrection,
        );
        final start = sampleClip(result.clip, target.definition, 0);
        expect(maxReferenceDelta(start), lessThan(1e-9));
        final end = sampleClip(result.clip, target.definition, 1);
        // Independent reference: targetRest * inverse(sourceRest) * sourcePose.
        final expectedRotation = refQuatMultiply(
          targetRestRotation,
          refQuatMultiply(refQuatConjugate(restYaw), poseRotation),
        );
        final rotationDelta = refQuatMultiply(
          targetRestRotation,
          refQuatConjugate(restYaw),
        );
        final localDelta = subtract3(poseTranslation, restTranslation);
        final expectedTranslation = <double>[
          targetRestTranslation[0],
          targetRestTranslation[1],
          targetRestTranslation[2],
        ];
        final rotated = refQuatRotate(rotationDelta, localDelta);
        for (var i = 0; i < 3; i++) {
          expectedTranslation[i] += rotated[i];
        }
        expect(
          refRotationDegrees(end.localRotation('hips'), expectedRotation),
          lessThan(0.05),
        );
        expectVecClose(
          end.localTranslation('hips'),
          expectedTranslation,
          tolerance: 1e-9,
        );
      },
    );

    test(
      'fixed rest-equal scale track survives rest correction; animated scale requires retargeting',
      () {
        final restYaw = refQuatFromAxisAngle(<double>[
          0,
          1,
          0,
        ], 35 * math.pi / 180);
        final fixture = buildHumanoidFixture(
          restRotationRuntime: <String, List<double>>{'leftUpperArm': restYaw},
        );
        final target = _normalizeTarget(buildHumanoidFixture());
        final fixedScaleTake = buildSourceTake(
          fixture: fixture,
          id: 'fixed_scale',
          tracks: <RuntimeTrackSpec>[
            RuntimeTrackSpec(
              canonicalId: 'leftUpperArm',
              channel: MotionChannel.scale,
              interpolation: MotionInterpolation.linear,
              times: const <double>[0, 1],
              runtimeValues: const <double>[1, 1, 1, 1, 1, 1],
            ),
          ],
        );
        final fixedResult = SkeletonNormalizer.normalizeTake(
          take: fixedScaleTake,
          sourceSkeleton: fixture.skeleton,
          basis: runtimeBasis,
          target: target,
        );
        expect(
          fixedResult.classification,
          NormalizationClassification.compatibleWithRestCorrection,
        );
        final fixedEnd = sampleClip(fixedResult.clip, target.definition, 1);
        expectVecClose(fixedEnd.localScale('leftUpperArm'), <double>[
          1,
          1,
          1,
        ], tolerance: 1e-9);

        final animatedScaleTake = buildSourceTake(
          fixture: fixture,
          id: 'animated_scale',
          tracks: <RuntimeTrackSpec>[
            RuntimeTrackSpec(
              canonicalId: 'leftUpperArm',
              channel: MotionChannel.scale,
              interpolation: MotionInterpolation.linear,
              times: const <double>[0, 1],
              runtimeValues: const <double>[1, 1, 1, 1.1, 1, 1],
            ),
          ],
        );
        final error = captureLocomotionError(
          () => SkeletonNormalizer.normalizeTake(
            take: animatedScaleTake,
            sourceSkeleton: fixture.skeleton,
            basis: runtimeBasis,
            target: target,
          ),
        );
        expectDiagnosticContains(
          error,
          'normalize.requires_retargeting',
          messageContains: <String>[
            'Armature/Hips/Spine/Spine1/Spine2/LeftShoulder/LeftArm',
            'targetPath "Hips/Spine/Spine1/Spine2/LeftShoulder/LeftUpperArm"',
            'classification=requiresRetargeting',
          ],
          remediationContains: <String>['explicitMapping', 'SL-036/037'],
        );
      },
    );
  });

  group('cross-rig classification and structured diagnostics', () {
    test('missing required bone in take includes both paths and override', () {
      final fullFixture = buildHumanoidFixture();
      final target = _normalizeTarget(fullFixture);
      final takeFixture = buildHumanoidFixture(omit: <String>{'leftHand'});
      final take = buildSourceTake(
        fixture: takeFixture,
        id: 'missing_hand',
        tracks: <RuntimeTrackSpec>[
          RuntimeTrackSpec(
            canonicalId: 'hips',
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: const <double>[0, 1],
            runtimeValues: _forwardTranslationTrack(
              takeFixture.restTranslation('hips'),
              const <double>[0, 0, -1],
            ),
          ),
        ],
      );
      final error = captureLocomotionError(
        () => SkeletonNormalizer.normalizeTake(
          take: take,
          sourceSkeleton: takeFixture.skeleton,
          basis: runtimeBasis,
          target: target,
        ),
      );
      expectDiagnosticContains(
        error,
        'normalize.missing_required_joint',
        messageContains: <String>[
          'targetPath "Hips/Spine/Spine1/Spine2/LeftShoulder/LeftUpperArm/LeftLowerArm/LeftHand"',
          'sourcePath "Armature/Hips/Spine/Spine1/Spine2/LeftShoulder/LeftArm/LeftForeArm"',
          'classification=requiresRetargeting',
        ],
        remediationContains: <String>['explicitMapping', 'required override'],
      );
    });

    test('ambiguous duplicate and namespace collision fail in takes', () {
      final fullFixture = buildHumanoidFixture();
      final target = _normalizeTarget(fullFixture);
      final duplicateFixture = buildHumanoidFixture(
        namespace: 'mixamorig:',
        displayNameOverrides: const <String, String>{'spine1': 'Spine'},
      );
      final duplicateTake = buildSourceTake(
        fixture: duplicateFixture,
        id: 'duplicate_names',
        tracks: _restTracks(duplicateFixture),
      );
      final duplicateError = captureLocomotionError(
        () => SkeletonNormalizer.normalizeTake(
          take: duplicateTake,
          sourceSkeleton: duplicateFixture.skeleton,
          basis: runtimeBasis,
          target: target,
        ),
      );
      expectDiagnosticContains(
        duplicateError,
        'normalize.ambiguous_mapping',
        messageContains: <String>[
          'Armature/mixamorig:Hips/mixamorig:Spine',
          'Armature/mixamorig:Hips/mixamorig:Spine/mixamorig:Spine',
          'targetPath "Hips/Spine"',
        ],
        remediationContains: <String>['explicitMapping', 'required override'],
      );

      final namespaceFixture = buildHumanoidFixture(namespace: 'mixamorig:');
      final hips = namespaceFixture.skeleton.byId('mixamorig:Hips')!;
      final extra = SourceJoint(
        id: 'mixamorig1:Hips',
        name: 'mixamorig1:Hips',
        path: 'mixamorig1:Hips',
        restTranslation: hips.restTranslation,
        restRotation: hips.restRotation,
        restScale: hips.restScale,
      );
      final colliding = namespaceFixture.skeleton.copyWith(
        joints: <SourceJoint>[...namespaceFixture.skeleton.joints, extra],
      );
      final collisionTake = buildSourceTake(
        fixture: namespaceFixture,
        id: 'namespace_collision',
        tracks: _restTracks(namespaceFixture),
      );
      final collisionError = captureLocomotionError(
        () => SkeletonNormalizer.normalizeTake(
          take: collisionTake,
          sourceSkeleton: colliding,
          basis: runtimeBasis,
          target: target,
        ),
      );
      expectDiagnosticContains(
        collisionError,
        'normalize.namespace_collision',
        messageContains: <String>[
          'Armature/mixamorig:Hips',
          'mixamorig1:Hips',
          'targetPath "Hips"',
        ],
        remediationContains: <String>['explicitMapping', 'required override'],
      );
    });

    test('incompatible topology is rejected with both paths and override', () {
      final fullFixture = buildHumanoidFixture();
      final target = _normalizeTarget(fullFixture);
      final topologyFixture = buildHumanoidFixture(
        parentOverrides: const <String, String>{'leftUpperArm': 'spine1'},
      );
      final take = buildSourceTake(
        fixture: topologyFixture,
        id: 'bad_topology',
        tracks: _restTracks(topologyFixture),
      );
      final error = captureLocomotionError(
        () => SkeletonNormalizer.normalizeTake(
          take: take,
          sourceSkeleton: topologyFixture.skeleton,
          basis: runtimeBasis,
          target: target,
        ),
      );
      expectDiagnosticContains(
        error,
        'normalize.incompatible_topology',
        messageContains: <String>[
          'sourcePath "Armature/Hips/Spine/Spine1/LeftArm"',
          'targetPath "Hips/Spine/Spine1/Spine2/LeftShoulder/LeftUpperArm"',
          'classification=requiresRetargeting',
        ],
        remediationContains: <String>[
          'explicitMapping',
          'required override',
          'SL-036/037',
        ],
      );
    });

    test('different bone lengths require retargeting even with explicit map', () {
      final fullFixture = buildHumanoidFixture();
      final target = _normalizeTarget(fullFixture);
      final longArmFixture = buildHumanoidFixture(
        restTranslationRuntime: const <String, List<double>>{
          'leftLowerArm': <double>[-0.35, 0, 0],
        },
      );
      final take = buildSourceTake(
        fixture: longArmFixture,
        id: 'long_arm',
        tracks: _restTracks(longArmFixture),
      );
      final sourceId = longArmFixture.sourceIdFor('leftLowerArm');
      final error = captureLocomotionError(
        () => SkeletonNormalizer.normalizeTake(
          take: take,
          sourceSkeleton: longArmFixture.skeleton,
          basis: runtimeBasis,
          target: target,
          explicitMapping: <String, String>{sourceId: 'leftLowerArm'},
        ),
      );
      expectDiagnosticContains(
        error,
        'normalize.requires_retargeting',
        messageContains: <String>[
          'sourcePath "Armature/Hips/Spine/Spine1/Spine2/LeftShoulder/LeftArm/LeftForeArm"',
          'targetPath "Hips/Spine/Spine1/Spine2/LeftShoulder/LeftUpperArm/LeftLowerArm"',
          'classification=requiresRetargeting',
        ],
        remediationContains: <String>[
          'explicitMapping',
          'required override',
          'SL-036/037',
        ],
      );
    });

    test('rest scale mismatch requires retargeting', () {
      final fullFixture = buildHumanoidFixture();
      final target = _normalizeTarget(fullFixture);
      final scaledFixture = buildHumanoidFixture(
        restScaleRuntime: const <String, List<double>>{
          'hips': <double>[1.1, 1.1, 1.1],
        },
      );
      final take = buildSourceTake(
        fixture: scaledFixture,
        id: 'scaled_rig',
        tracks: _restTracks(scaledFixture),
      );
      final error = captureLocomotionError(
        () => SkeletonNormalizer.normalizeTake(
          take: take,
          sourceSkeleton: scaledFixture.skeleton,
          basis: runtimeBasis,
          target: target,
        ),
      );
      expectDiagnosticContains(
        error,
        'normalize.requires_retargeting',
        messageContains: <String>[
          'sourcePath "Armature/Hips"',
          'targetPath "Hips"',
          'Rest scale mismatch',
          'classification=requiresRetargeting',
        ],
        remediationContains: <String>['explicitMapping', 'SL-036/037'],
      );
    });

    test(
      'unresolved cross-rig is rejected until an authored map resolves it',
      () {
        final fullFixture = buildHumanoidFixture();
        final target = _normalizeTarget(fullFixture);
        final rename = <String, String>{
          for (final spec in canonicalHumanoidJoints)
            spec.canonicalId: 'Bip_${spec.canonicalId}',
        };
        final customFixture = buildHumanoidFixture(rename: rename);
        final take = buildSourceTake(
          fixture: customFixture,
          id: 'custom_rig',
          tracks: <RuntimeTrackSpec>[
            RuntimeTrackSpec(
              canonicalId: 'hips',
              channel: MotionChannel.translation,
              interpolation: MotionInterpolation.linear,
              times: const <double>[0, 1],
              runtimeValues: _forwardTranslationTrack(
                customFixture.restTranslation('hips'),
                const <double>[0, 0, -1],
              ),
            ),
          ],
        );
        final unresolvedError = captureLocomotionError(
          () => SkeletonNormalizer.normalizeTake(
            take: take,
            sourceSkeleton: customFixture.skeleton,
            basis: runtimeBasis,
            target: target,
          ),
        );
        expect(
          hasDiagnosticCode(
            unresolvedError,
            'normalize.missing_required_joint',
          ),
          isTrue,
        );
        expect(
          hasDiagnosticCode(
            unresolvedError,
            'normalize.unmapped_animated_joint',
          ),
          isTrue,
        );
        final missing = findDiagnostic(
          unresolvedError,
          'normalize.missing_required_joint',
        )!;
        expect(missing.message, contains('targetPath'));
        expect(missing.remediation ?? '', contains('explicitMapping'));
        final unmapped = findDiagnostic(
          unresolvedError,
          'normalize.unmapped_animated_joint',
        )!;
        expect(unmapped.message, contains('Armature/Bip_hips'));
        expect(
          unmapped.message,
          contains('classification=requiresRetargeting'),
        );
        expect(unmapped.remediation ?? '', contains('required override'));

        final authoredMap = <String, String>{
          for (final entry in customFixture.canonicalToSourceId.entries)
            entry.value: entry.key,
        };
        final resolved = SkeletonNormalizer.normalizeTake(
          take: take,
          sourceSkeleton: customFixture.skeleton,
          basis: runtimeBasis,
          target: target,
          explicitMapping: authoredMap,
        );
        expect(resolved.classification, NormalizationClassification.compatible);
        expect(resolved.mappingConfidence, closeTo(1.0, 1e-12));
        expect(
          resolved.sourceToTargetJointIds[customFixture.sourceIdFor('hips')],
          'hips',
        );
        final end = sampleClip(resolved.clip, target.definition, 1);
        final start = sampleClip(resolved.clip, target.definition, 0);
        expectVecClose(
          subtract3(
            end.worldTranslation('hips'),
            start.worldTranslation('hips'),
          ),
          <double>[0, 0, -1],
          tolerance: 1e-9,
        );
        final mapping = resolved.metadata['mapping']! as List<Object?>;
        for (final entry in mapping) {
          final map = entry! as Map<String, Object?>;
          expect(map['method'], 'explicitAlias');
          expect(map['confidence'], 1.0);
        }
      },
    );

    test('uncertain correspondence in take requires authored map', () {
      final fullFixture = buildHumanoidFixture();
      final target = _normalizeTarget(fullFixture);
      final fixture = buildHumanoidFixture(
        rename: const <String, String>{'leftHand': 'Left_Hand'},
      );
      final renamedPath = fixture.canonicalToSourcePath['leftHand']!;
      final take = buildSourceTake(
        fixture: fixture,
        id: 'uncertain_hand',
        tracks: _restTracks(fixture),
      );
      final error = captureLocomotionError(
        () => SkeletonNormalizer.normalizeTake(
          take: take,
          sourceSkeleton: fixture.skeleton,
          basis: runtimeBasis,
          target: target,
        ),
      );
      expectDiagnosticContains(
        error,
        'normalize.requires_authored_map',
        messageContains: <String>[
          'sourcePath "$renamedPath"',
          'targetPath "Hips/Spine/Spine1/Spine2/LeftShoulder/LeftUpperArm/LeftLowerArm/LeftHand"',
          'confidence 0.7',
        ],
        remediationContains: <String>['explicitMapping', 'required override'],
      );
      final resolved = SkeletonNormalizer.normalizeTake(
        take: take,
        sourceSkeleton: fixture.skeleton,
        basis: runtimeBasis,
        target: target,
        explicitMapping: <String, String>{renamedPath: 'leftHand'},
      );
      expect(resolved.classification, NormalizationClassification.compatible);
      final pose = sampleClip(resolved.clip, target.definition, 0);
      expect(maxReferenceDelta(pose), lessThan(1e-9));
    });

    test('invalid take tracks are rejected with invalid classification', () {
      final fixture = buildHumanoidFixture();
      final target = _normalizeTarget(fixture);
      final hipsSourceId = fixture.sourceIdFor('hips');
      final decreasingTimes = SourceTake(
        id: 'bad_times',
        name: 'bad_times',
        duration: 1,
        tracks: <SourceTrack>[
          SourceTrack(
            jointId: hipsSourceId,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: const <double>[0, 0.5, 0.4],
            values: const <double>[0, 1, 0, 0, 1, -0.5, 0, 1, -0.4],
          ),
        ],
      );
      final timeError = captureLocomotionError(
        () => SkeletonNormalizer.normalizeTake(
          take: decreasingTimes,
          sourceSkeleton: fixture.skeleton,
          basis: runtimeBasis,
          target: target,
        ),
      );
      expectDiagnosticContains(
        timeError,
        'normalize.invalid_track',
        messageContains: <String>['strictly increasing'],
      );
      final zeroQuat = SourceTake(
        id: 'zero_quat',
        name: 'zero_quat',
        duration: 1,
        tracks: <SourceTrack>[
          SourceTrack(
            jointId: hipsSourceId,
            channel: MotionChannel.rotation,
            interpolation: MotionInterpolation.linear,
            times: const <double>[0],
            values: const <double>[0, 0, 0, 0],
          ),
        ],
      );
      final quatError = captureLocomotionError(
        () => SkeletonNormalizer.normalizeTake(
          take: zeroQuat,
          sourceSkeleton: fixture.skeleton,
          basis: runtimeBasis,
          target: target,
        ),
      );
      expectDiagnosticContains(quatError, 'normalize.invalid_track');
      final constantWithTwoKeys = SourceTake(
        id: 'bad_constant',
        name: 'bad_constant',
        duration: 1,
        tracks: <SourceTrack>[
          SourceTrack(
            jointId: hipsSourceId,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.constant,
            times: const <double>[0, 1],
            values: const <double>[0, 1, 0, 0, 1, 0],
          ),
        ],
      );
      final constantError = captureLocomotionError(
        () => SkeletonNormalizer.normalizeTake(
          take: constantWithTwoKeys,
          sourceSkeleton: fixture.skeleton,
          basis: runtimeBasis,
          target: target,
        ),
      );
      expectDiagnosticContains(
        constantError,
        'normalize.invalid_track',
        messageContains: <String>['exactly one key'],
      );
    });
  });

  group('quaternion sign continuity and cubic tangents', () {
    test(
      'cubic spline rotation flips quaternion and tangent signs together',
      () {
        final fixture = buildHumanoidFixture();
        final target = _normalizeTarget(fixture);
        final q0 = <double>[0, 0, 0, 1];
        final q1 = refQuatFromAxisAngle(<double>[0, 1, 0], 20 * math.pi / 180);
        final q2 = refQuatFromAxisAngle(<double>[0, 1, 0], 40 * math.pi / 180);
        final negQ1 = <double>[-q1[0], -q1[1], -q1[2], -q1[3]];
        const in0 = <double>[0, 0, 0, 0];
        const out0 = <double>[0.2, 0.05, 0, 0];
        const in1 = <double>[0.1, 0.2, 0, 0];
        const out1 = <double>[0.15, -0.1, 0.05, 0];
        const in2 = <double>[0.05, 0.05, 0, 0];
        const out2 = <double>[0, 0, 0, 0];
        final runtimeValues = <double>[
          ...in0,
          ...q0,
          ...out0,
          ...in1,
          ...negQ1,
          ...out1,
          ...in2,
          ...q2,
          ...out2,
        ];
        final take = buildSourceTake(
          fixture: fixture,
          id: 'cubic_sign_flip',
          duration: 1.0,
          tracks: <RuntimeTrackSpec>[
            RuntimeTrackSpec(
              canonicalId: 'leftUpperArm',
              channel: MotionChannel.rotation,
              interpolation: MotionInterpolation.cubicSpline,
              times: const <double>[0, 0.5, 1.0],
              runtimeValues: runtimeValues,
            ),
          ],
        );
        final result = SkeletonNormalizer.normalizeTake(
          take: take,
          sourceSkeleton: fixture.skeleton,
          basis: runtimeBasis,
          target: target,
        );
        expect(result.classification, NormalizationClassification.compatible);
        final track = result.clip.tracks.single;
        expect(track.interpolation, MotionInterpolation.cubicSpline);
        expect(track.values.length, 36);
        // First key remains canonical and untouched.
        expectVecClose(track.values.sublist(0, 4), in0, tolerance: 1e-9);
        expectVecClose(track.values.sublist(4, 8), q0, tolerance: 1e-9);
        expectVecClose(track.values.sublist(8, 12), out0, tolerance: 1e-9);
        // Key 1 was negated: value and both tangents flip sign together.
        final key1In = track.values.sublist(12, 16);
        final key1Value = track.values.sublist(16, 20);
        final key1Out = track.values.sublist(20, 24);
        expectVecClose(key1In, <double>[
          for (final v in in1) -v,
        ], tolerance: 1e-9);
        expectVecClose(key1Value, q1, tolerance: 1e-9);
        expectVecClose(key1Out, <double>[
          for (final v in out1) -v,
        ], tolerance: 1e-9);
        // Key 2 follows key 1 in the same hemisphere without flipping.
        expectVecClose(track.values.sublist(24, 28), in2, tolerance: 1e-9);
        expectVecClose(track.values.sublist(28, 32), q2, tolerance: 1e-9);
        expectVecClose(track.values.sublist(32, 36), out2, tolerance: 1e-9);
        // Adjacent value dot products are non-negative and first w >= 0.
        for (var key = 1; key < 3; key++) {
          final prev = (key - 1) * 12 + 4;
          final current = key * 12 + 4;
          var dot = 0.0;
          for (var c = 0; c < 4; c++) {
            dot += track.values[prev + c] * track.values[current + c];
          }
          expect(dot, greaterThanOrEqualTo(0));
        }
        // Evaluate midpoint against independent Hermite shortest-path reference.
        final pose = sampleClip(result.clip, target.definition, 0.25);
        final expected = _referenceCubicHermiteRotation(q0, out0, q1, <double>[
          for (final v in in1) -v,
        ], 0.5);
        expect(
          refRotationDegrees(pose.localRotation('leftUpperArm'), expected),
          lessThan(0.05),
        );
      },
    );

    test('linear rotation sign continuity selects shortest arc', () {
      final fixture = buildHumanoidFixture();
      final target = _normalizeTarget(fixture);
      final q1 = refQuatFromAxisAngle(<double>[0, 1, 0], 30 * math.pi / 180);
      final negQ1 = <double>[-q1[0], -q1[1], -q1[2], -q1[3]];
      final take = buildSourceTake(
        fixture: fixture,
        id: 'linear_sign_flip',
        tracks: <RuntimeTrackSpec>[
          RuntimeTrackSpec(
            canonicalId: 'leftUpperArm',
            channel: MotionChannel.rotation,
            interpolation: MotionInterpolation.linear,
            times: const <double>[0, 1],
            runtimeValues: <double>[0, 0, 0, 1, ...negQ1],
          ),
        ],
      );
      final result = SkeletonNormalizer.normalizeTake(
        take: take,
        sourceSkeleton: fixture.skeleton,
        basis: runtimeBasis,
        target: target,
      );
      final track = result.clip.tracks.single;
      expectVecClose(track.values.sublist(0, 4), <double>[0, 0, 0, 1]);
      expect(track.values[7], greaterThan(0));
      expectVecClose(track.values.sublist(4, 8), q1, tolerance: 1e-9);
      final mid = sampleClip(result.clip, target.definition, 0.5);
      final expected = refQuatSlerp(<double>[0, 0, 0, 1], q1, 0.5);
      expect(
        refRotationDegrees(mid.localRotation('leftUpperArm'), expected),
        lessThan(0.05),
      );
    });

    test('cubic translation tangents convert with basis and units', () {
      final fixture = buildHumanoidFixture(basis: cmZUpBasis);
      final target = _normalizeTarget(fixture);
      final rest = fixture.restTranslation('hips');
      const in0 = <double>[0.5, 0.1, -0.2];
      const out0 = <double>[0.3, -0.1, 0.2];
      final end = <double>[rest[0], rest[1], rest[2] - 1];
      const in1 = <double>[0.2, 0.0, -0.1];
      const out1 = <double>[0.1, 0.05, -0.05];
      final take = buildSourceTake(
        fixture: fixture,
        id: 'cubic_translation',
        tracks: <RuntimeTrackSpec>[
          RuntimeTrackSpec(
            canonicalId: 'hips',
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.cubicSpline,
            times: const <double>[0, 1],
            runtimeValues: <double>[
              ...in0,
              ...rest,
              ...out0,
              ...in1,
              ...end,
              ...out1,
            ],
          ),
        ],
      );
      final result = SkeletonNormalizer.normalizeTake(
        take: take,
        sourceSkeleton: fixture.skeleton,
        basis: cmZUpBasis,
        target: target,
      );
      final track = result.clip.tracks.single;
      expectVecClose(track.values.sublist(0, 3), in0, tolerance: 1e-9);
      expectVecClose(track.values.sublist(3, 6), rest, tolerance: 1e-9);
      expectVecClose(track.values.sublist(6, 9), out0, tolerance: 1e-9);
      expectVecClose(track.values.sublist(9, 12), in1, tolerance: 1e-9);
      expectVecClose(track.values.sublist(12, 15), end, tolerance: 1e-9);
      expectVecClose(track.values.sublist(15, 18), out1, tolerance: 1e-9);
      final pose = sampleClip(result.clip, target.definition, 0);
      expect(maxReferenceDelta(pose), lessThan(1e-9));
    });
  });
}

List<double> _referenceCubicHermiteRotation(
  List<double> v0,
  List<double> out0,
  List<double> v1,
  List<double> in1,
  double u,
) {
  final u2 = u * u;
  final u3 = u2 * u;
  final h0 = 2 * u3 - 3 * u2 + 1;
  final h1 = u3 - 2 * u2 + u;
  final h2 = -2 * u3 + 3 * u2;
  final h3 = u3 - u2;
  const dt = 0.5;
  final result = <double>[];
  for (var c = 0; c < 4; c++) {
    result.add(h0 * v0[c] + dt * h1 * out0[c] + h2 * v1[c] + dt * h3 * in1[c]);
  }
  return refQuatNormalize(result);
}

List<double> refQuatSlerp(List<double> a, List<double> b, double t) {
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
