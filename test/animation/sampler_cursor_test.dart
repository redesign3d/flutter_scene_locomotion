import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'sampler_support/fixtures.dart';
import 'sampler_support/oracle.dart';

/// 100-key linear translation track: x = key index at times i * 0.1.
MotionTrack buildLaneTrack() {
  final times = List<double>.generate(100, (i) => i * 0.1);
  final values = <double>[];
  for (var i = 0; i < 100; i++) {
    values.addAll(<double>[i.toDouble(), 0, 0]);
  }
  return MotionTrack(
    jointIndex: 0,
    channel: MotionChannel.translation,
    interpolation: MotionInterpolation.linear,
    times: f64(times),
    values: f64(values),
  );
}

MotionClip buildLaneClip(SkeletonDefinition skeleton) {
  return MotionClip(
    id: 'lane_100',
    skeletonFingerprint: skeleton.fingerprint,
    duration: 9.9,
    tracks: <MotionTrack>[buildLaneTrack()],
  );
}

List<String> diagnosticCodes(Object error) {
  if (error is! SceneLocomotionException) return <String>['not-structured'];
  return <String>[for (final d in error.diagnostics) d.code];
}

void main() {
  late SkeletonDefinition skeleton;

  setUp(() {
    skeleton = buildSamplerSkeleton();
  });

  group('search cursor', () {
    test('sequential playback advances cursor; seeks binary search', () {
      final clip = buildLaneClip(skeleton);
      final track = clip.tracks.single;
      final sampler = ClipSampler(clip);
      final pose = PoseBuffer(skeleton);

      sampler.sampleInto(pose);
      expect(sampler.binarySearchCount, 0);
      expect(sampler.cursorAdvanceCount, 0);
      expect(pose.translations[0], 0);

      // Sequential 0.05 s steps walk the cursor without binary searches.
      for (var i = 0; i < 20; i++) {
        sampler.advance(0.05);
        sampler.sampleInto(pose);
        final expected = oracleSampleTrack(track, sampler.localTime)[0];
        expect(pose.translations[0], closeTo(expected, 1e-12));
      }
      expect(sampler.binarySearchCount, 0);
      expect(sampler.cursorAdvanceCount, greaterThan(0));
      final sequentialAdvances = sampler.cursorAdvanceCount;

      // Discontinuous seek invalidates the cursor; next sample binary searches.
      sampler.seek(7.33);
      sampler.sampleInto(pose);
      expect(sampler.binarySearchCount, 1);
      expect(
        pose.translations[0],
        closeTo(oracleSampleTrack(track, 7.33)[0], 1e-12),
      );

      // Sequential advance after the seek resumes cursor advancement.
      sampler.advance(0.02);
      sampler.sampleInto(pose);
      expect(sampler.binarySearchCount, 1);
      expect(sampler.cursorAdvanceCount, greaterThan(sequentialAdvances));
      expect(
        pose.translations[0],
        closeTo(oracleSampleTrack(track, sampler.localTime)[0], 1e-12),
      );
      sampler.advance(0.1);
      sampler.sampleInto(pose);
      expect(sampler.binarySearchCount, 1);
      expect(
        pose.translations[0],
        closeTo(oracleSampleTrack(track, sampler.localTime)[0], 1e-12),
      );

      // Large backward jump uses binary search.
      sampler.sampleAt(pose, 2.22);
      expect(sampler.binarySearchCount, 2);
      expect(
        pose.translations[0],
        closeTo(oracleSampleTrack(track, 2.22)[0], 1e-12),
      );

      // Large forward jump uses binary search.
      sampler.sampleAt(pose, 8.88);
      expect(sampler.binarySearchCount, 3);
      expect(
        pose.translations[0],
        closeTo(oracleSampleTrack(track, 8.88)[0], 1e-12),
      );

      // Exact key hit after a binary search returns the exact key value.
      sampler.sampleAt(pose, 5.0);
      expect(sampler.binarySearchCount, 4);
      expect(pose.translations[0], 50.0);

      // reset invalidates cursor; sampling at t=0 hits the first-key shortcut.
      sampler.reset();
      sampler.sampleInto(pose);
      expect(sampler.binarySearchCount, 4);
      expect(pose.translations[0], 0);
      sampler.advance(0.05);
      sampler.sampleInto(pose);
      expect(sampler.binarySearchCount, 4);
      expect(sampler.cursorAdvanceCount, greaterThan(sequentialAdvances + 2));
    });

    test('two samplers own independent cursor counters', () {
      final clip = buildLaneClip(skeleton);
      final poseA = PoseBuffer(skeleton);
      final poseB = PoseBuffer(skeleton);
      final a = ClipSampler(clip);
      final b = ClipSampler(clip);

      a.seek(1.0);
      a.sampleInto(poseA);
      expect(a.binarySearchCount, 1);
      expect(b.binarySearchCount, 0);

      b.seek(8.0);
      b.sampleInto(poseB);
      expect(a.binarySearchCount, 1);
      expect(b.binarySearchCount, 1);
      expect(poseA.translations[0], 10.0);
      expect(poseB.translations[0], 80.0);

      a.advance(0.05);
      a.sampleInto(poseA);
      expect(a.cursorAdvanceCount, 1);
      expect(a.binarySearchCount, 1);
      expect(b.cursorAdvanceCount, 0);
      expect(b.binarySearchCount, 1);
      expect(b.localTime, closeTo(8.0, 1e-12));
      expect(poseB.translations[0], 80.0);

      b.advance(0.05);
      b.sampleInto(poseB);
      expect(b.cursorAdvanceCount, 1);
      expect(b.binarySearchCount, 1);
      expect(a.cursorAdvanceCount, 1);
      expect(
        poseA.translations[0],
        closeTo(oracleSampleTrack(clip.tracks.single, 1.05)[0], 1e-12),
      );
      expect(
        poseB.translations[0],
        closeTo(oracleSampleTrack(clip.tracks.single, 8.05)[0], 1e-12),
      );
    });
  });

  group('sparse channels and stale memory', () {
    test('sampleInto resets all omitted channels to the reference', () {
      final clip = MotionClip(
        id: 'sparse',
        skeletonFingerprint: skeleton.fingerprint,
        duration: 1.0,
        tracks: <MotionTrack>[
          MotionTrack(
            jointIndex: 1,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: f64(<double>[0, 1]),
            values: f64(<double>[1, 2, 3, 5, 6, 7]),
          ),
          MotionTrack(
            jointIndex: 2,
            channel: MotionChannel.rotation,
            interpolation: MotionInterpolation.step,
            times: f64(<double>[0, 0.5, 1.0]),
            values: f64(<double>[
              0, 0, 0, 1, //
              0, 0, math.sin(math.pi / 4), math.cos(math.pi / 4), //
              1, 0, 0, 0, //
            ]),
          ),
        ],
      );
      final sampler = ClipSampler(clip, skeleton: skeleton);
      final pose = PoseBuffer(skeleton);

      // Pollute every joint and authored-channel bit.
      for (var joint = 0; joint < skeleton.jointCount; joint++) {
        pose.setJointTRS(
          joint,
          9.0 + joint,
          8.0 + joint,
          7.0 + joint,
          0,
          0.6,
          0,
          0.8,
          3,
          4,
          5,
        );
      }
      for (var joint = 0; joint < skeleton.jointCount; joint++) {
        expect(pose.authoredChannels[joint], PoseBuffer.allChannels);
      }

      sampler.seek(0.5);
      sampler.sampleInto(pose);

      expectJointRest(pose, 0, label: 'sparse untouched joint0');
      expect(pose.authoredChannels[0], 0);

      expectVec3Close(readVec3(pose.translations, 1), <double>[
        3,
        4,
        5,
      ], label: 'sparse joint1 translation');
      expectQuatClose(
        readQuat(pose.rotations, 1),
        restRotation(skeleton, 1),
        label: 'sparse joint1 rotation reset',
      );
      expectVec3Close(
        readVec3(pose.scales, 1),
        restScale(skeleton, 1),
        label: 'sparse joint1 scale reset',
      );
      expect(pose.authoredChannels[1], PoseBuffer.translationChannel);

      expectVec3Close(
        readVec3(pose.translations, 2),
        restTranslation(skeleton, 2),
        label: 'sparse joint2 translation reset',
      );
      expectQuatClose(readQuat(pose.rotations, 2), <double>[
        0,
        0,
        math.sin(math.pi / 4),
        math.cos(math.pi / 4),
      ], label: 'sparse joint2 rotation');
      expectVec3Close(
        readVec3(pose.scales, 2),
        restScale(skeleton, 2),
        label: 'sparse joint2 scale reset',
      );
      expect(pose.authoredChannels[2], PoseBuffer.rotationChannel);

      // Reusing the buffer for a different sparse clip must not leak the
      // previous clip's joint1/joint2 values.
      final other = MotionClip(
        id: 'sparse_other',
        skeletonFingerprint: skeleton.fingerprint,
        duration: 1.0,
        tracks: <MotionTrack>[
          MotionTrack(
            jointIndex: 0,
            channel: MotionChannel.scale,
            interpolation: MotionInterpolation.step,
            times: f64(<double>[0, 1]),
            values: f64(<double>[2, 2, 2, 4, 4, 4]),
          ),
        ],
      );
      final otherSampler = ClipSampler(other, skeleton: skeleton);
      otherSampler.seek(0.75);
      otherSampler.sampleInto(pose);
      expectVec3Close(readVec3(pose.scales, 0), <double>[
        2,
        2,
        2,
      ], label: 'second clip scale at 0.75');
      expect(pose.authoredChannels[0], PoseBuffer.scaleChannel);
      for (var joint = 1; joint < skeleton.jointCount; joint++) {
        expectJointRest(pose, joint, label: 'stale reset joint $joint');
        expect(pose.authoredChannels[joint], 0);
      }
    });

    test('sampleTrackInto writes one channel and leaves others untouched', () {
      final clip = MotionClip(
        id: 'two_tracks',
        skeletonFingerprint: skeleton.fingerprint,
        duration: 1.0,
        tracks: <MotionTrack>[
          MotionTrack(
            jointIndex: 0,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: f64(<double>[0, 1]),
            values: f64(<double>[0, 0, 0, 10, 0, 0]),
          ),
          MotionTrack(
            jointIndex: 1,
            channel: MotionChannel.rotation,
            interpolation: MotionInterpolation.linear,
            times: f64(<double>[0, 1]),
            values: f64(<double>[
              0,
              0,
              0,
              1,
              0,
              0,
              math.sin(math.pi / 4),
              math.cos(math.pi / 4),
            ]),
          ),
        ],
      );
      final sampler = ClipSampler(clip, skeleton: skeleton);
      final pose = PoseBuffer(skeleton);
      pose.setTranslation(0, 7, 7, 7);
      pose.setJointTRS(1, 9, 8, 7, 0, 0.6, 0, 0.8, 3, 4, 5);
      pose.setTranslation(2, 6, 5, 4);

      final before = (sampler.localTime, sampler.loopCount, sampler.direction);
      sampler.sampleTrackInto(clip.tracks[0], pose, 0.25);
      expectVec3Close(readVec3(pose.translations, 0), <double>[
        2.5,
        0,
        0,
      ], label: 'track-only translation');
      expectQuatClose(
        readQuat(pose.rotations, 0),
        restRotation(skeleton, 0),
        label: 'track-only joint0 rotation untouched',
      );
      expectVec3Close(
        readVec3(pose.scales, 0),
        restScale(skeleton, 0),
        label: 'track-only joint0 scale untouched',
      );
      // Untouched joints keep their polluted values.
      expectVec3Close(
        readVec3(pose.translations, 1),
        <double>[9, 8, 7],
        tolerance: 0,
        label: 'track-only joint1 translation untouched',
      );
      expectVec3Close(
        readVec3(pose.scales, 1),
        <double>[3, 4, 5],
        tolerance: 0,
        label: 'track-only joint1 scale untouched',
      );
      expectVec3Close(
        readVec3(pose.translations, 2),
        <double>[6, 5, 4],
        tolerance: 0,
        label: 'track-only joint2 untouched',
      );
      expect(sampler.localTime, before.$1);
      expect(sampler.loopCount, before.$2);
      expect(sampler.direction, before.$3);

      sampler.sampleTrackInto(clip.tracks[1], pose, 0.5);
      expectQuatClose(readQuat(pose.rotations, 1), <double>[
        0,
        0,
        math.sin(math.pi / 8),
        math.cos(math.pi / 8),
      ], label: 'track-only joint1 rotation');
      // Joint1 translation/scale pollution survives; only rotation changed.
      expectVec3Close(
        readVec3(pose.translations, 1),
        <double>[9, 8, 7],
        tolerance: 0,
        label: 'track-only joint1 translation still untouched',
      );
      expectVec3Close(
        readVec3(pose.scales, 1),
        <double>[3, 4, 5],
        tolerance: 0,
        label: 'track-only joint1 scale still untouched',
      );
      expect(pose.authoredChannels[1], PoseBuffer.allChannels);

      // Foreign track: validated, binary searched, writes only its channel.
      final foreign = MotionTrack(
        jointIndex: 2,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: f64(<double>[0, 1]),
        values: f64(<double>[0, 0, 0, 4, 0, 0]),
      );
      final binaryBefore = sampler.binarySearchCount;
      sampler.sampleTrackInto(foreign, pose, 0.5);
      expectVec3Close(readVec3(pose.translations, 2), <double>[
        2,
        0,
        0,
      ], label: 'foreign track sample');
      expect(sampler.binarySearchCount, binaryBefore + 1);
      expect(pose.authoredChannels[2], PoseBuffer.translationChannel);
      expect(sampler.localTime, before.$1);

      // Foreign tracks reuse clip cursors only when identical to a clip track.
      final lane = buildLaneClip(skeleton);
      final laneSampler = ClipSampler(lane, skeleton: skeleton);
      final lanePose = PoseBuffer(skeleton);
      final laneTrack = lane.tracks.single;
      laneSampler.sampleTrackInto(laneTrack, lanePose, 2.0);
      expect(lanePose.translations[0], 20.0);
      expect(laneSampler.binarySearchCount, 1);
      laneSampler.sampleTrackInto(laneTrack, lanePose, 2.05);
      expect(laneSampler.cursorAdvanceCount, 1);
      expect(laneSampler.binarySearchCount, 1);
      expect(
        lanePose.translations[0],
        closeTo(oracleSampleTrack(laneTrack, 2.05)[0], 1e-12),
      );
      laneSampler.sampleTrackInto(laneTrack, lanePose, 8.8);
      expect(laneSampler.binarySearchCount, 2);

      // Invalid inputs fail deterministically.
      final badTime = <Object>[];
      try {
        sampler.sampleTrackInto(clip.tracks[0], pose, double.nan);
      } catch (error) {
        badTime.add(error);
      }
      expect(badTime, hasLength(1));
      expect(diagnosticCodes(badTime.single), contains('sampler.invalid_time'));

      final badValues = <Object>[];
      try {
        sampler.sampleTrackInto(
          MotionTrack(
            jointIndex: 0,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: f64(<double>[0, 1]),
            values: f64(<double>[0, 0, 0]),
          ),
          pose,
          0.5,
        );
      } catch (error) {
        badValues.add(error);
      }
      expect(badValues, hasLength(1));
      expect(
        diagnosticCodes(badValues.single),
        contains('motion.invalid_component_count'),
      );

      final badJoint = <Object>[];
      try {
        sampler.sampleTrackInto(
          MotionTrack(
            jointIndex: 3,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: f64(<double>[0, 1]),
            values: f64(<double>[0, 0, 0, 1, 0, 0]),
          ),
          pose,
          0.5,
        );
      } catch (error) {
        badJoint.add(error);
      }
      expect(badJoint, hasLength(1));
      expect(
        diagnosticCodes(badJoint.single),
        contains('motion.joint_out_of_range'),
      );
    });
  });

  group('scalar control curves', () {
    late MotionClip curveClip;
    late ScalarCurve constantCurve;
    late ScalarCurve stepCurve;
    late ScalarCurve linearCurve;
    late ScalarCurve cubicCurve;

    setUp(() {
      constantCurve = ScalarCurve(
        id: 'constant',
        interpolation: MotionInterpolation.constant,
        times: f64(<double>[0]),
        values: f64(<double>[2.5]),
      );
      stepCurve = ScalarCurve(
        id: 'step',
        interpolation: MotionInterpolation.step,
        times: f64(<double>[0, 0.5, 1.0]),
        values: f64(<double>[1, 4, 2]),
      );
      linearCurve = ScalarCurve(
        id: 'linear',
        interpolation: MotionInterpolation.linear,
        times: f64(<double>[0, 0.5, 1.0]),
        values: f64(<double>[0, 10, 4]),
      );
      cubicCurve = ScalarCurve(
        id: 'cubic',
        interpolation: MotionInterpolation.cubicSpline,
        times: f64(<double>[0, 0.4, 1.0]),
        values: f64(<double>[
          0, 1, 2, // key 0: in, value, out
          3, 5, -1, // key 1
          0, 2, 0, // key 2
        ]),
      );
      curveClip = MotionClip(
        id: 'curves_only',
        skeletonFingerprint: skeleton.fingerprint,
        duration: 1.0,
        curves: <ScalarCurve>[
          constantCurve,
          stepCurve,
          linearCurve,
          cubicCurve,
        ],
      );
    });

    test('evaluates every scalar interpolation mode with wrapping', () {
      final sampler = ClipSampler(curveClip, skeleton: skeleton);
      final curves = <ScalarCurve>[
        constantCurve,
        stepCurve,
        linearCurve,
        cubicCurve,
      ];
      final times = <double>[
        0.0,
        0.1,
        0.25,
        0.4,
        0.5,
        0.6,
        0.75,
        0.9,
        1.0,
        1.33,
        -0.25,
        -3.6,
        7.6,
      ];
      for (final t in times) {
        final wrapped = oracleWrapTime(1.0, t);
        for (final curve in curves) {
          expect(
            sampler.sampleCurve(curve, t),
            closeTo(oracleSampleCurve(curve, wrapped), 1e-12),
            reason: '${curve.id} @ $t (wrapped $wrapped)',
          );
        }
      }
      // Exact key values.
      expect(sampler.sampleCurve(constantCurve, 0.5), 2.5);
      expect(sampler.sampleCurve(stepCurve, 0.5), 4);
      expect(sampler.sampleCurve(linearCurve, 0.5), 10);
      expect(sampler.sampleCurve(cubicCurve, 0.4), 5);

      // Sampling curves does not move the playback clock.
      sampler.seek(0.25);
      final before = (sampler.localTime, sampler.loopCount, sampler.direction);
      sampler.sampleCurve(linearCurve, 0.9);
      expect(sampler.localTime, before.$1);
      expect(sampler.loopCount, before.$2);
      expect(sampler.direction, before.$3);

      // A clip with only curves samples the reference pose.
      final pose = PoseBuffer(skeleton);
      sampler.sampleInto(pose);
      for (var joint = 0; joint < skeleton.jointCount; joint++) {
        expectJointRest(pose, joint, label: 'curves-only joint $joint');
        expect(pose.authoredChannels[joint], 0);
      }
    });

    test('single-key scalar curves return that key for every mode', () {
      final stepSingle = ScalarCurve(
        id: 'step_single',
        interpolation: MotionInterpolation.step,
        times: f64(<double>[0.4]),
        values: f64(<double>[3.5]),
      );
      final linearSingle = ScalarCurve(
        id: 'linear_single',
        interpolation: MotionInterpolation.linear,
        times: f64(<double>[1.2]),
        values: f64(<double>[7.25]),
      );
      // Cubic single-key values are [inTangent, value, outTangent]; only the
      // middle value (values[1]) is returned, never the tangents.
      final cubicSingle = ScalarCurve(
        id: 'cubic_single',
        interpolation: MotionInterpolation.cubicSpline,
        times: f64(<double>[0.8]),
        values: f64(<double>[99, 4.5, -99]),
      );
      final constantSingle = ScalarCurve(
        id: 'constant_single',
        interpolation: MotionInterpolation.constant,
        times: f64(<double>[0.2]),
        values: f64(<double>[1.25]),
      );
      final singleClip = MotionClip(
        id: 'single_key_curves',
        skeletonFingerprint: skeleton.fingerprint,
        duration: 2.0,
        curves: <ScalarCurve>[
          constantSingle,
          stepSingle,
          linearSingle,
          cubicSingle,
        ],
      );
      final sampler = ClipSampler(singleClip, skeleton: skeleton);
      final times = <double>[-1.0, 0.0, 0.2, 0.4, 0.8, 1.2, 2.0, 5.5];
      for (final t in times) {
        expect(
          sampler.sampleCurve(constantSingle, t),
          1.25,
          reason: 'constant single key @ $t',
        );
        expect(
          sampler.sampleCurve(stepSingle, t),
          3.5,
          reason: 'step single key @ $t',
        );
        expect(
          sampler.sampleCurve(linearSingle, t),
          7.25,
          reason: 'linear single key @ $t',
        );
        expect(
          sampler.sampleCurve(cubicSingle, t),
          4.5,
          reason: 'cubic single key middle value @ $t',
        );
        expect(
          sampler.sampleCurve(cubicSingle, t),
          isNot(anyOf(99.0, -99.0)),
          reason: 'cubic single key must not use tangents @ $t',
        );
      }
      // A zero-duration clip accepts the same single-key curves.
      final zeroSingle = MotionClip(
        id: 'zero_single_curves',
        skeletonFingerprint: skeleton.fingerprint,
        duration: 0,
        curves: <ScalarCurve>[
          constantSingle,
          stepSingle,
          linearSingle,
          cubicSingle,
        ],
      );
      validateMotionClip(zeroSingle, skeleton: skeleton);
      final zeroSampler = ClipSampler(zeroSingle, skeleton: skeleton);
      expect(zeroSampler.sampleCurve(cubicSingle, 3.0), 4.5);
      expect(zeroSampler.sampleCurve(linearSingle, -3.0), 7.25);
    });

    test('foreign valid curves sample; invalid foreign curves throw', () {
      final sampler = ClipSampler(curveClip, skeleton: skeleton);
      final foreign = ScalarCurve(
        id: 'foreign',
        interpolation: MotionInterpolation.linear,
        times: f64(<double>[0.2, 0.8]),
        values: f64(<double>[1, 5]),
      );
      expect(sampler.sampleCurve(foreign, 0.0), 1);
      expect(sampler.sampleCurve(foreign, 0.5), closeTo(3, 1e-12));
      expect(sampler.sampleCurve(foreign, 1.0), 5);

      final badLength = <Object>[];
      try {
        sampler.sampleCurve(
          ScalarCurve(
            id: 'bad_length',
            interpolation: MotionInterpolation.linear,
            times: f64(<double>[0, 1]),
            values: f64(<double>[1]),
          ),
          0.5,
        );
      } catch (error) {
        badLength.add(error);
      }
      expect(badLength, hasLength(1));
      expect(
        diagnosticCodes(badLength.single),
        contains('motion.invalid_component_count'),
      );

      final badTimes = <Object>[];
      try {
        sampler.sampleCurve(
          ScalarCurve(
            id: 'bad_times',
            interpolation: MotionInterpolation.linear,
            times: f64(<double>[0.5, 0.5]),
            values: f64(<double>[1, 2]),
          ),
          0.5,
        );
      } catch (error) {
        badTimes.add(error);
      }
      expect(badTimes, hasLength(1));
      expect(
        diagnosticCodes(badTimes.single),
        contains('motion.duplicate_time'),
      );

      final badTime = <Object>[];
      try {
        sampler.sampleCurve(linearCurve, double.infinity);
      } catch (error) {
        badTime.add(error);
      }
      expect(badTime, hasLength(1));
      expect(diagnosticCodes(badTime.single), contains('sampler.invalid_time'));
    });
  });
}
