import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'sampler_support/fixtures.dart';
import 'sampler_support/oracle.dart';

/// One linear translation track: x(t) = 10 * t over [0, 1].
MotionClip buildRampClip(SkeletonDefinition skeleton) {
  return MotionClip(
    id: 'ramp',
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
    ],
  );
}

double sampledX(ClipSampler sampler, PoseBuffer pose) {
  sampler.sampleInto(pose);
  return pose.translations[0];
}

void main() {
  late SkeletonDefinition skeleton;
  late MotionClip ramp;

  setUp(() {
    skeleton = buildSamplerSkeleton();
    ramp = buildRampClip(skeleton);
  });

  group('advance state', () {
    test('sequential playback, wraps, large jumps and pause', () {
      final sampler = ClipSampler(ramp);
      final pose = PoseBuffer(skeleton);

      expect(sampler.localTime, 0);
      expect(sampler.direction, 1);
      expect(sampler.loopCount, 0);
      expect(sampler.unwrappedTime, 0);
      expect(sampledX(sampler, pose), closeTo(0, 1e-12));

      sampler.advance(0.25);
      expect(sampler.localTime, closeTo(0.25, 1e-12));
      expect(sampler.direction, 1);
      expect(sampler.loopCount, 0);
      expect(sampler.unwrappedTime, closeTo(0.25, 1e-12));
      expect(sampledX(sampler, pose), closeTo(2.5, 1e-12));

      sampler.advance(0.5);
      expect(sampler.localTime, closeTo(0.75, 1e-12));
      expect(sampler.loopCount, 0);
      expect(sampledX(sampler, pose), closeTo(7.5, 1e-12));

      // Wrap forward past the end: local time wraps, loop count increments.
      sampler.advance(0.5);
      expect(sampler.direction, 1);
      expect(sampler.loopCount, 1);
      expect(sampler.localTime, closeTo(0.25, 1e-12));
      expect(sampler.unwrappedTime, closeTo(1.25, 1e-12));
      expect(sampledX(sampler, pose), closeTo(2.5, 1e-12));

      // Large jump crossing multiple loops.
      sampler.advance(7.0);
      expect(sampler.loopCount, 8);
      expect(sampler.localTime, closeTo(0.25, 1e-12));
      expect(sampler.unwrappedTime, closeTo(8.25, 1e-12));
      expect(sampledX(sampler, pose), closeTo(2.5, 1e-12));

      // rate == 0 is a pause: nothing changes, including direction.
      sampler.advance(0.5, rate: 0);
      expect(sampler.loopCount, 8);
      expect(sampler.localTime, closeTo(0.25, 1e-12));
      expect(sampler.direction, 1);

      // Exact reverse cancellation lands on a loop boundary.
      sampler.advance(0.25, reverse: true);
      expect(sampler.direction, -1);
      expect(sampler.loopCount, 8);
      expect(sampler.localTime, 0);
      expect(sampler.unwrappedTime, 8.0);
      expect(sampledX(sampler, pose), 0);

      // Reverse across a boundary decrements loop count.
      sampler.advance(0.25, reverse: true);
      expect(sampler.direction, -1);
      expect(sampler.loopCount, 7);
      expect(sampler.localTime, closeTo(0.75, 1e-12));
      expect(sampler.unwrappedTime, closeTo(7.75, 1e-12));
      expect(sampledX(sampler, pose), closeTo(7.5, 1e-12));

      // Negative rate reverses as well.
      sampler.advance(0.25, rate: -2);
      expect(sampler.direction, -1);
      expect(sampler.loopCount, 7);
      expect(sampler.localTime, closeTo(0.25, 1e-12));
      expect(sampledX(sampler, pose), closeTo(2.5, 1e-12));

      // A full reverse loop keeps the same local time one loop earlier.
      sampler.advance(1.0, reverse: true);
      expect(sampler.loopCount, 6);
      expect(sampler.localTime, closeTo(0.25, 1e-12));

      // Forward again flips direction and unwrapped time advances.
      sampler.advance(0.5);
      expect(sampler.direction, 1);
      expect(sampler.loopCount, 6);
      expect(sampler.localTime, closeTo(0.75, 1e-12));
      expect(sampler.unwrappedTime, closeTo(6.75, 1e-12));
    });

    test('clamped one-shot advances and never changes loop count', () {
      final sampler = ClipSampler(ramp);
      final pose = PoseBuffer(skeleton);

      sampler.advance(0.6, loop: false);
      expect(sampler.localTime, closeTo(0.6, 1e-12));
      expect(sampler.loopCount, 0);
      expect(sampler.direction, 1);
      expect(sampledX(sampler, pose), closeTo(6.0, 1e-12));

      sampler.advance(0.8, loop: false);
      expect(sampler.localTime, 1.0);
      expect(sampler.loopCount, 0);
      expect(sampledX(sampler, pose), 10.0);

      sampler.advance(0.25, loop: false, reverse: true);
      expect(sampler.localTime, closeTo(0.75, 1e-12));
      expect(sampler.direction, -1);
      expect(sampler.loopCount, 0);
      expect(sampledX(sampler, pose), closeTo(7.5, 1e-12));

      sampler.advance(2.0, loop: false, reverse: true);
      expect(sampler.localTime, 0);
      expect(sampler.direction, -1);
      expect(sampler.loopCount, 0);
      expect(sampledX(sampler, pose), 0.0);

      sampler.advance(0.25, loop: false);
      expect(sampler.localTime, closeTo(0.25, 1e-12));
      expect(sampler.direction, 1);
      expect(sampler.loopCount, 0);
    });

    test('overflow throws atomically and leaves state unchanged', () {
      final sampler = ClipSampler(ramp);
      final pose = PoseBuffer(skeleton);

      // Establish reverse playback state: local=0.75, loop=-1, dir=-1.
      sampler.advance(0.25, reverse: true);
      expect(sampler.localTime, closeTo(0.75, 1e-12));
      expect(sampler.loopCount, -1);
      expect(sampler.direction, -1);
      expect(sampler.unwrappedTime, closeTo(-0.25, 1e-12));

      void expectOverflow({required bool reverse}) {
        SceneLocomotionException? error;
        try {
          sampler.advance(1e300, reverse: reverse);
        } catch (caught) {
          expect(caught, isA<SceneLocomotionException>());
          error = caught as SceneLocomotionException;
        }
        expect(error, isNotNull);
        expect(error!.diagnostics.single.code, 'sampler.time_overflow');
        expect(error.diagnostics.single.stage, 'sampler');
        // Atomic failure: no clock, loop or direction mutation.
        expect(sampler.localTime, closeTo(0.75, 1e-12));
        expect(sampler.loopCount, -1);
        expect(sampler.direction, -1);
        expect(sampler.unwrappedTime, closeTo(-0.25, 1e-12));
        expect(sampledX(sampler, pose), closeTo(7.5, 1e-12));
      }

      // Reverse overflow must not change the already-reversed direction.
      expectOverflow(reverse: true);
      // Forward overflow from reverse-directed state must not flip direction.
      expectOverflow(reverse: false);

      // Forward overflow from reset state leaves the default state intact.
      final fresh = ClipSampler(ramp);
      SceneLocomotionException? error;
      try {
        fresh.advance(1e300);
      } catch (caught) {
        error = caught as SceneLocomotionException;
      }
      expect(error, isNotNull);
      expect(error!.diagnostics.single.code, 'sampler.time_overflow');
      expect(fresh.localTime, 0);
      expect(fresh.loopCount, 0);
      expect(fresh.direction, 1);
      expect(fresh.unwrappedTime, 0);
    });

    test('seek after reverse preserves direction and resets loop count', () {
      final sampler = ClipSampler(ramp);
      final pose = PoseBuffer(skeleton);

      sampler.advance(0.25, reverse: true);
      expect(sampler.localTime, closeTo(0.75, 1e-12));
      expect(sampler.direction, -1);
      expect(sampler.loopCount, -1);
      expect(sampledX(sampler, pose), closeTo(7.5, 1e-12));

      sampler.seek(0.5);
      expect(sampler.localTime, closeTo(0.5, 1e-12));
      expect(sampler.loopCount, 0);
      expect(sampler.direction, -1);
      expect(sampledX(sampler, pose), closeTo(5.0, 1e-12));

      sampler.advance(0.25, reverse: true);
      expect(sampler.localTime, closeTo(0.25, 1e-12));
      expect(sampler.direction, -1);
      expect(sampler.loopCount, 0);
      expect(sampledX(sampler, pose), closeTo(2.5, 1e-12));

      sampler.advance(0.5, reverse: true);
      expect(sampler.localTime, closeTo(0.75, 1e-12));
      expect(sampler.loopCount, -1);
      expect(sampler.unwrappedTime, closeTo(-0.25, 1e-12));

      // seek clamps out-of-range times and keeps the direction.
      sampler.seek(-5);
      expect(sampler.localTime, 0);
      expect(sampler.loopCount, 0);
      expect(sampler.direction, -1);
      sampler.seek(5);
      expect(sampler.localTime, 1.0);
      expect(sampler.loopCount, 0);
      expect(sampler.direction, -1);
      expect(sampledX(sampler, pose), 10.0);

      // reset restores time, loop count and direction.
      sampler.advance(0.25, reverse: true);
      sampler.reset();
      expect(sampler.localTime, 0);
      expect(sampler.loopCount, 0);
      expect(sampler.direction, 1);
      expect(sampler.unwrappedTime, 0);
    });

    test('sampleAt wraps loops and negative times without touching state', () {
      final sampler = ClipSampler(ramp);
      final pose = PoseBuffer(skeleton);
      sampler.advance(0.25);
      final before = (sampler.localTime, sampler.loopCount, sampler.direction);

      for (final t in <double>[
        -7.25,
        -1.25,
        -1.0,
        -0.25,
        -0.0,
        0.0,
        0.25,
        0.5,
        1.0,
        1.25,
        2.25,
        10.25,
        12345.25,
        -12345.25,
      ]) {
        sampler.sampleAt(pose, t);
        final wrapped = oracleWrapTime(1.0, t);
        expect(
          pose.translations[0],
          closeTo(10 * wrapped, 1e-12),
          reason: 'sampleAt($t) wrapped to $wrapped',
        );
        expect(sampler.localTime, before.$1);
        expect(sampler.loopCount, before.$2);
        expect(sampler.direction, before.$3);
      }

      // Exact endpoints are sampled directly; exact multiples wrap to 0.
      sampler.sampleAt(pose, 0.25);
      final quarter = pose.translations[0];
      for (final k in <double>[1, 2, 7, -1, -3]) {
        sampler.sampleAt(pose, k + 0.25);
        expect(
          pose.translations[0],
          closeTo(quarter, 1e-12),
          reason: 'multiple loop k=$k',
        );
      }
      sampler.sampleAt(pose, 2.0);
      expect(pose.translations[0], 0.0);
      sampler.sampleAt(pose, 3.0);
      expect(pose.translations[0], 0.0);
    });
  });

  group('two players of one clip', () {
    test('unrelated times and rates keep independent clocks and cursors', () {
      final shared = MotionClip(
        id: 'shared_source',
        skeletonFingerprint: skeleton.fingerprint,
        duration: 2.0,
        tracks: <MotionTrack>[
          MotionTrack(
            jointIndex: 0,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: f64(<double>[0, 0.5, 1.5, 2.0]),
            values: f64(<double>[
              0, 0, 0, //
              5, 0, 0, //
              -2, 1, 0, //
              8, 0, 0, //
            ]),
          ),
          MotionTrack(
            jointIndex: 1,
            channel: MotionChannel.scale,
            interpolation: MotionInterpolation.step,
            times: f64(<double>[0, 1.0, 2.0]),
            values: f64(<double>[
              1, 1, 1, //
              2, 2, 2, //
              0.5, 0.5, 0.5, //
            ]),
          ),
        ],
      );
      final a = ClipSampler(shared);
      final b = ClipSampler(shared);
      expect(identical(a.clip, b.clip), isTrue);
      final poseA = PoseBuffer(skeleton);
      final poseB = PoseBuffer(skeleton);
      final track = shared.tracks[0];

      a.seek(0.4);
      b.seek(1.25);
      a.sampleInto(poseA);
      b.sampleInto(poseB);
      expect(
        poseA.translations[0],
        closeTo(oracleSampleTrack(track, 0.4)[0], 1e-12),
      );
      expect(
        poseB.translations[0],
        closeTo(oracleSampleTrack(track, 1.25)[0], 1e-12),
      );
      expect(a.localTime, closeTo(0.4, 1e-12));
      expect(b.localTime, closeTo(1.25, 1e-12));

      // Advance both at different rates and directions.
      a.advance(0.25, rate: 1.0);
      b.advance(0.25, rate: 2.0, reverse: true);
      expect(a.localTime, closeTo(0.65, 1e-12));
      expect(a.loopCount, 0);
      expect(a.direction, 1);
      expect(b.localTime, closeTo(0.75, 1e-12));
      expect(b.loopCount, 0);
      expect(b.direction, -1);

      // Recording one player's search counters never moves with the other.
      final aBinaryBefore = a.binarySearchCount;
      final bBinaryBefore = b.binarySearchCount;
      a.sampleInto(poseA);
      expect(b.localTime, closeTo(0.75, 1e-12));
      expect(b.loopCount, 0);
      expect(b.direction, -1);
      expect(b.binarySearchCount, bBinaryBefore);
      expect(a.binarySearchCount, aBinaryBefore);
      b.sampleInto(poseB);
      expect(a.localTime, closeTo(0.65, 1e-12));
      expect(a.binarySearchCount, aBinaryBefore);
      expect(
        poseA.translations[0],
        closeTo(oracleSampleTrack(track, 0.65)[0], 1e-12),
      );
      expect(
        poseB.translations[0],
        closeTo(oracleSampleTrack(track, 0.75)[0], 1e-12),
      );
      expect(poseA.translations[0], isNot(closeTo(poseB.translations[0], 0.1)));

      // B advances forward twice as fast and wraps while A stays put;
      // resetting A leaves B untouched.
      b.advance(0.5, rate: 2.0);
      expect(b.localTime, closeTo(1.75, 1e-12));
      expect(b.loopCount, 0);
      expect(b.direction, 1);
      b.advance(0.5, rate: 2.0);
      expect(b.localTime, closeTo(0.75, 1e-12));
      expect(b.loopCount, 1);
      expect(b.direction, 1);
      a.reset();
      expect(a.localTime, 0);
      expect(a.loopCount, 0);
      expect(a.direction, 1);
      expect(b.localTime, closeTo(0.75, 1e-12));
      expect(b.loopCount, 1);

      // Sampling the same clip at another player's time in a separate buffer
      // never changes the other player's buffer contents.
      a.sampleInto(poseA);
      final poseAValue = poseA.translations[0];
      final poseBValue = poseB.translations[0];
      b.sampleInto(poseB);
      expect(poseA.translations[0], poseAValue);
      expect(
        poseB.translations[0],
        closeTo(oracleSampleTrack(track, 0.75)[0], 1e-12),
      );
      expect(poseB.translations[0], isNot(poseAValue));
      expect(poseBValue, isNot(poseAValue));

      // Same local time but opposite direction samples the same source value.
      final atOne = ClipSampler(shared)..seek(1.25);
      final atOneReverse = ClipSampler(shared)..seek(1.25);
      atOneReverse.advance(0.5, reverse: true);
      atOneReverse.advance(0.5);
      expect(atOneReverse.localTime, closeTo(1.25, 1e-12));
      final p1 = PoseBuffer(skeleton);
      final p2 = PoseBuffer(skeleton);
      atOne.sampleInto(p1);
      atOneReverse.sampleInto(p2);
      expect(p2.translations[0], closeTo(p1.translations[0], 1e-12));
    });
  });
}
