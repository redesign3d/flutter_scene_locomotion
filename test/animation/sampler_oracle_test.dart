import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'sampler_support/fixtures.dart';
import 'sampler_support/oracle.dart';

final double _s45 = math.sin(math.pi / 4);
final double _c45 = math.cos(math.pi / 4);
final double _s225 = math.sin(math.pi / 8);
final double _c225 = math.cos(math.pi / 8);

/// Clip exercising every interpolation mode on nonuniform keys.
///
/// Track order is sorted by (jointIndex, channel):
/// (0, translation cubic), (0, scale constant), (1, translation linear),
/// (1, rotation linear), (2, rotation cubic), (2, scale step).
MotionClip buildOracleClip(SkeletonDefinition skeleton) {
  final tracks = <MotionTrack>[
    MotionTrack(
      jointIndex: 0,
      channel: MotionChannel.translation,
      interpolation: MotionInterpolation.cubicSpline,
      times: f64(<double>[0, 0.4, 1.0]),
      values: f64(<double>[
        // key 0: in, value, out
        0, 0, 0, 0, 0, 0, 2, 0, -1, //
        // key 1
        0.5, -1, 0, 1, 2, 3, -1, 0.5, 2, //
        // key 2
        0, 0, 0, 3, -1, 0, 0, 0, 0, //
      ]),
    ),
    MotionTrack(
      jointIndex: 0,
      channel: MotionChannel.scale,
      interpolation: MotionInterpolation.constant,
      times: f64(<double>[0]),
      values: f64(<double>[1.5, 1.5, 1.5]),
    ),
    MotionTrack(
      jointIndex: 1,
      channel: MotionChannel.translation,
      interpolation: MotionInterpolation.linear,
      times: f64(<double>[0, 0.25, 0.6, 1.0]),
      values: f64(<double>[
        0, 0, 0, //
        1, 2, 3, //
        -1, 0.5, 4, //
        2, -2, 1, //
      ]),
    ),
    MotionTrack(
      jointIndex: 1,
      channel: MotionChannel.rotation,
      interpolation: MotionInterpolation.linear,
      times: f64(<double>[0, 0.4, 1.0]),
      values: f64(<double>[
        0, 0, 0, 1, // identity
        // -90 degrees about Z stored as the negative of [0,0,-s45,c45],
        // exercising shortest-arc sign handling against identity.
        0, 0, _s45, -_c45, //
        _s45, 0, 0, _c45, // +90 degrees about X
      ]),
    ),
    MotionTrack(
      jointIndex: 2,
      channel: MotionChannel.rotation,
      interpolation: MotionInterpolation.cubicSpline,
      times: f64(<double>[0, 0.5, 1.0]),
      values: f64(<double>[
        // key 0: in, value identity, out
        0, 0, 0, 0, 0, 0, 0, 1, 0.2, 0, 0.1, 0, //
        // key 1: 45 deg about X
        -0.2, 0.3, 0.1, -0.1, _s225, 0, 0, _c225, 0.1, -0.2, 0.05, 0.15, //
        // key 2: 90 deg about Y
        0.1, 0, 0, 0, 0, _s45, 0, _c45, 0, 0, 0, 0, //
      ]),
    ),
    MotionTrack(
      jointIndex: 2,
      channel: MotionChannel.scale,
      interpolation: MotionInterpolation.step,
      times: f64(<double>[0, 0.5, 1.0]),
      values: f64(<double>[
        1, 1, 1, //
        2, 3, 4, //
        0.5, 0.5, 0.5, //
      ]),
    ),
  ];
  return MotionClip(
    id: 'oracle_all_modes',
    skeletonFingerprint: skeleton.fingerprint,
    duration: 1.0,
    tracks: tracks,
    curves: const <ScalarCurve>[],
    markers: const <MotionMarker>[],
    contactWindows: const <ContactWindow>[],
  );
}

void expectSampleMatchesOracle(
  PoseBuffer pose,
  MotionClip clip,
  double sampleTime,
  String label,
) {
  for (final track in clip.tracks) {
    final expected = oracleSampleTrack(track, sampleTime);
    final joint = track.jointIndex;
    switch (track.channel) {
      case MotionChannel.translation:
        expectVec3Close(
          readVec3(pose.translations, joint),
          expected,
          label: '$label track joint $joint translation',
        );
      case MotionChannel.scale:
        expectVec3Close(
          readVec3(pose.scales, joint),
          expected,
          label: '$label track joint $joint scale',
        );
      case MotionChannel.rotation:
        expectQuatClose(
          readQuat(pose.rotations, joint),
          expected,
          label: '$label track joint $joint rotation',
        );
    }
  }
}

void main() {
  late SkeletonDefinition skeleton;
  late MotionClip clip;

  setUp(() {
    skeleton = buildSamplerSkeleton();
    clip = buildOracleClip(skeleton);
  });

  group('oracle samples', () {
    test(
      'matches keys and between-key samples for all interpolation modes',
      () {
        final times = <double>[
          0.0,
          0.05,
          0.1,
          0.25,
          0.3,
          0.4,
          0.45,
          0.5,
          0.6,
          0.75,
          0.9,
          0.99,
          1.0,
        ];
        final pose = PoseBuffer(skeleton);
        for (final t in times) {
          final sampler = ClipSampler(clip);
          sampler.sampleAt(pose, t);
          expectSampleMatchesOracle(pose, clip, t, 't=$t');

          // Omitted channels stay at the skeleton reference.
          expectQuatClose(
            readQuat(pose.rotations, 0),
            restRotation(skeleton, 0),
            label: 't=$t omitted joint0 rotation',
          );
          expectVec3Close(
            readVec3(pose.scales, 1),
            restScale(skeleton, 1),
            label: 't=$t omitted joint1 scale',
          );
          expectVec3Close(
            readVec3(pose.translations, 2),
            restTranslation(skeleton, 2),
            label: 't=$t omitted joint2 translation',
          );

          // Authored channel bits reflect the tracks that wrote each joint.
          expect(pose.authoredChannels[0], 1 | 4, reason: 't=$t joint0 bits');
          expect(pose.authoredChannels[1], 1 | 2, reason: 't=$t joint1 bits');
          expect(pose.authoredChannels[2], 2 | 4, reason: 't=$t joint2 bits');
        }
      },
    );

    test('sampleInto at seeked times matches oracle and keeps state', () {
      final sampler = ClipSampler(clip);
      final pose = PoseBuffer(skeleton);
      for (final t in <double>[0.0, 0.2, 0.4, 0.5, 0.8, 1.0]) {
        sampler.seek(t);
        final before = (
          sampler.localTime,
          sampler.loopCount,
          sampler.direction,
        );
        sampler.sampleInto(pose);
        expectSampleMatchesOracle(pose, clip, t, 'seek $t');
        expect(sampler.localTime, before.$1);
        expect(sampler.loopCount, before.$2);
        expect(sampler.direction, before.$3);
      }
    });

    test('exact endpoints return exact boundary key values', () {
      final sampler = ClipSampler(clip);
      final pose = PoseBuffer(skeleton);

      sampler.sampleAt(pose, 0.0);
      expectVec3Close(
        readVec3(pose.translations, 1),
        <double>[0, 0, 0],
        tolerance: 0,
        label: 'start key linear translation',
      );
      expectVec3Close(
        readVec3(pose.scales, 2),
        <double>[1, 1, 1],
        tolerance: 0,
        label: 'start key step scale',
      );

      sampler.sampleAt(pose, 1.0);
      expectVec3Close(
        readVec3(pose.translations, 0),
        <double>[3, -1, 0],
        tolerance: 0,
        label: 'end key cubic translation value',
      );
      expectVec3Close(
        readVec3(pose.translations, 1),
        <double>[2, -2, 1],
        tolerance: 0,
        label: 'end key linear translation',
      );
      expectVec3Close(
        readVec3(pose.scales, 2),
        <double>[0.5, 0.5, 0.5],
        tolerance: 0,
        label: 'end key step scale',
      );
      expectQuatClose(
        readQuat(pose.rotations, 2),
        <double>[0, _s45, 0, _c45],
        angleTolerance: 1e-12,
        label: 'end key cubic rotation',
      );
    });

    test('trimmed track range clamps outside first and last keys', () {
      final trimmed = MotionClip(
        id: 'trimmed',
        skeletonFingerprint: skeleton.fingerprint,
        duration: 1.0,
        tracks: <MotionTrack>[
          MotionTrack(
            jointIndex: 0,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: f64(<double>[0.2, 0.8]),
            values: f64(<double>[1, 1, 1, 5, 5, 5]),
          ),
        ],
      );
      final sampler = ClipSampler(trimmed);
      final pose = PoseBuffer(skeleton);
      sampler.sampleAt(pose, 0.0);
      expectVec3Close(readVec3(pose.translations, 0), <double>[
        1,
        1,
        1,
      ], label: 't=0 before first key');
      sampler.sampleAt(pose, 0.2);
      expectVec3Close(
        readVec3(pose.translations, 0),
        <double>[1, 1, 1],
        tolerance: 0,
        label: 't=0.2 first key',
      );
      sampler.sampleAt(pose, 0.5);
      expectVec3Close(readVec3(pose.translations, 0), <double>[
        3,
        3,
        3,
      ], label: 't=0.5 midpoint');
      sampler.sampleAt(pose, 0.8);
      expectVec3Close(
        readVec3(pose.translations, 0),
        <double>[5, 5, 5],
        tolerance: 0,
        label: 't=0.8 last key',
      );
      sampler.sampleAt(pose, 1.0);
      expectVec3Close(readVec3(pose.translations, 0), <double>[
        5,
        5,
        5,
      ], label: 't=1.0 after last key');
    });
  });

  group('single-key and zero-duration clips', () {
    test('single-key tracks of every mode return that key at all times', () {
      final single = MotionClip(
        id: 'single_keys',
        skeletonFingerprint: skeleton.fingerprint,
        duration: 2.0,
        tracks: <MotionTrack>[
          MotionTrack(
            jointIndex: 0,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: f64(<double>[0.7]),
            values: f64(<double>[4, 5, 6]),
          ),
          MotionTrack(
            jointIndex: 0,
            channel: MotionChannel.rotation,
            interpolation: MotionInterpolation.step,
            times: f64(<double>[0.3]),
            values: f64(<double>[0, 0, _s45, _c45]),
          ),
          MotionTrack(
            jointIndex: 0,
            channel: MotionChannel.scale,
            interpolation: MotionInterpolation.cubicSpline,
            times: f64(<double>[1.1]),
            values: f64(<double>[
              9, 9, 9, // in-tangent (ignored)
              2, 3, 4, // value
              -9, -9, -9, // out-tangent (ignored)
            ]),
          ),
          MotionTrack(
            jointIndex: 1,
            channel: MotionChannel.scale,
            interpolation: MotionInterpolation.constant,
            times: f64(<double>[0.0]),
            values: f64(<double>[1.25, 1.25, 1.25]),
          ),
        ],
      );
      final pose = PoseBuffer(skeleton);
      for (final samplerTime in <double>[-3.0, 0.0, 0.3, 0.7, 1.1, 2.0, 5.5]) {
        final sampler = ClipSampler(single);
        if (samplerTime >= 0 && samplerTime <= 2.0) {
          sampler.seek(samplerTime);
          sampler.sampleInto(pose);
        } else {
          sampler.sampleAt(pose, samplerTime);
        }
        expectVec3Close(
          readVec3(pose.translations, 0),
          <double>[4, 5, 6],
          tolerance: 0,
          label: 'single translation at $samplerTime',
        );
        expectQuatClose(
          readQuat(pose.rotations, 0),
          <double>[0, 0, _s45, _c45],
          angleTolerance: 1e-12,
          label: 'single rotation at $samplerTime',
        );
        expectVec3Close(
          readVec3(pose.scales, 0),
          <double>[2, 3, 4],
          tolerance: 0,
          label: 'single cubic scale at $samplerTime',
        );
        expectVec3Close(
          readVec3(pose.scales, 1),
          <double>[1.25, 1.25, 1.25],
          tolerance: 0,
          label: 'single constant scale at $samplerTime',
        );
      }
    });

    test('zero-duration clip samples its single keys everywhere', () {
      final zero = MotionClip(
        id: 'zero_duration',
        skeletonFingerprint: skeleton.fingerprint,
        duration: 0,
        tracks: <MotionTrack>[
          MotionTrack(
            jointIndex: 0,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: f64(<double>[0.0]),
            values: f64(<double>[1, 2, 3]),
          ),
          MotionTrack(
            jointIndex: 1,
            channel: MotionChannel.rotation,
            interpolation: MotionInterpolation.linear,
            times: f64(<double>[0.0]),
            values: f64(<double>[0, 0, _s45, _c45]),
          ),
        ],
        curves: <ScalarCurve>[
          ScalarCurve(
            id: 'hold',
            interpolation: MotionInterpolation.constant,
            times: f64(<double>[0.0]),
            values: f64(<double>[7.5]),
          ),
        ],
        rootTrack: RootMotionTrack(
          jointIndex: 0,
          times: f64(<double>[0.0]),
          translations: f64(<double>[0.5, 0, 0]),
          rotations: f64(<double>[0, 0, 0, 1]),
        ),
      );
      final sampler = ClipSampler(zero, skeleton: skeleton);
      final pose = PoseBuffer(skeleton);

      expect(sampler.localTime, 0);
      expect(sampler.loopCount, 0);
      expect(sampler.direction, 1);
      for (final t in <double>[0, 0.5, 5, -3]) {
        sampler.sampleAt(pose, t);
        expectVec3Close(
          readVec3(pose.translations, 0),
          <double>[1, 2, 3],
          tolerance: 0,
          label: 'zero-duration sampleAt $t translation',
        );
        expectQuatClose(
          readQuat(pose.rotations, 1),
          <double>[0, 0, _s45, _c45],
          angleTolerance: 1e-12,
          label: 'zero-duration sampleAt $t rotation',
        );
        expect(sampler.sampleCurve(zero.curves.single, t), 7.5);
      }

      sampler.advance(5.0);
      expect(sampler.localTime, 0);
      expect(sampler.loopCount, 0);
      expect(sampler.direction, 1);
      sampler.advance(2.0, reverse: true);
      expect(sampler.localTime, 0);
      expect(sampler.loopCount, 0);
      expect(sampler.direction, -1);
      sampler.seek(9.0);
      expect(sampler.localTime, 0);
      expect(sampler.loopCount, 0);

      // Root track data is preserved on the clip but pose sampling uses tracks
      // only, so joint 1 translation stays at the reference.
      expect(zero.rootTrack!.jointIndex, 0);
      expectVec3Close(
        readVec3(pose.translations, 1),
        restTranslation(skeleton, 1),
        label: 'root track not written into pose',
      );
    });

    test('zero-duration clip with no tracks samples the reference pose', () {
      final empty = MotionClip(
        id: 'zero_empty',
        skeletonFingerprint: skeleton.fingerprint,
        duration: 0,
      );
      final sampler = ClipSampler(empty, skeleton: skeleton);
      final pose = PoseBuffer(skeleton);
      pose.setTranslation(2, 9, 9, 9);
      sampler.advance(3.0);
      sampler.sampleInto(pose);
      for (var joint = 0; joint < skeleton.jointCount; joint++) {
        expectJointRest(pose, joint, label: 'zero empty joint $joint');
        expect(pose.authoredChannels[joint], 0);
      }
    });
  });
}
