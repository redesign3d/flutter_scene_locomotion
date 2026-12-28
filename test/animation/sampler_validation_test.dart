import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'sampler_support/fixtures.dart';

MotionTrack linearTranslation({
  int jointIndex = 0,
  Float64List? times,
  Float64List? values,
}) {
  return MotionTrack(
    jointIndex: jointIndex,
    channel: MotionChannel.translation,
    interpolation: MotionInterpolation.linear,
    times: times ?? f64(<double>[0, 1]),
    values: values ?? f64(<double>[0, 0, 0, 1, 2, 3]),
  );
}

MotionClip clipWith({
  String id = 'clip',
  String? fingerprint,
  double duration = 1.0,
  List<MotionTrack>? tracks,
  List<ScalarCurve> curves = const <ScalarCurve>[],
  List<MotionMarker> markers = const <MotionMarker>[],
  List<ContactWindow> contactWindows = const <ContactWindow>[],
  RootMotionTrack? rootTrack,
  Map<String, Object?> metadata = const <String, Object?>{},
  SkeletonDefinition? skeleton,
}) {
  return MotionClip(
    id: id,
    skeletonFingerprint: fingerprint ?? skeleton!.fingerprint,
    duration: duration,
    tracks: tracks ?? <MotionTrack>[linearTranslation()],
    curves: curves,
    markers: markers,
    contactWindows: contactWindows,
    rootTrack: rootTrack,
    metadata: metadata,
  );
}

List<String> signatureOf(SceneLocomotionException error) => <String>[
  for (final diagnostic in error.diagnostics)
    '${diagnostic.stage}|${diagnostic.code}|${diagnostic.fieldPath ?? ''}|'
        '${diagnostic.message}',
];

/// Asserts that validation and the sampler constructor throw structured
/// diagnostics containing [expectedCodes], identically on repeated calls.
void expectInvalidClip(
  MotionClip clip,
  List<String> expectedCodes, {
  SkeletonDefinition? skeleton,
}) {
  List<String>? firstSignature;
  for (var attempt = 0; attempt < 2; attempt++) {
    SceneLocomotionException? validationError;
    try {
      validateMotionClip(clip, skeleton: skeleton);
    } on SceneLocomotionException catch (error) {
      validationError = error;
    }
    expect(
      validationError,
      isNotNull,
      reason: 'validateMotionClip expected $expectedCodes for "${clip.id}"',
    );
    final diagnostics = validationError!.diagnostics;
    final codes = <String>[for (final d in diagnostics) d.code];
    for (final expected in expectedCodes) {
      expect(
        codes,
        contains(expected),
        reason: 'expected $expected in $codes for "${clip.id}"',
      );
    }
    for (final diagnostic in diagnostics) {
      expect(diagnostic.stage, 'motion');
      expect(diagnostic.severity, DiagnosticSeverity.error);
      expect(diagnostic.message, isNotEmpty);
    }
    final signature = signatureOf(validationError);
    if (attempt == 0) {
      firstSignature = signature;
    } else {
      expect(signature, firstSignature, reason: 'nondeterministic diagnostics');
    }
  }

  SceneLocomotionException? samplerError;
  try {
    ClipSampler(clip, skeleton: skeleton);
  } on SceneLocomotionException catch (error) {
    samplerError = error;
  }
  expect(
    samplerError,
    isNotNull,
    reason: 'ClipSampler must validate clip "${clip.id}"',
  );
  expect(signatureOf(samplerError!), firstSignature);
  expect(
    samplerError.diagnostics.map((d) => d.code),
    containsAll(expectedCodes),
  );
}

void main() {
  late SkeletonDefinition skeleton;
  late SkeletonDefinition otherSkeleton;

  setUp(() {
    skeleton = buildSamplerSkeleton();
    otherSkeleton = buildOtherSamplerSkeleton();
  });

  group('clip structure validation', () {
    test('rejects duplicate, unsorted, negative and non-finite times', () {
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          tracks: <MotionTrack>[
            linearTranslation(
              times: f64(<double>[0, 0.5, 0.5, 1.0]),
              values: f64(<double>[0, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3]),
            ),
          ],
        ),
        <String>['motion.duplicate_time'],
      );

      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          tracks: <MotionTrack>[
            linearTranslation(
              times: f64(<double>[0, 0.6, 0.4]),
              values: f64(<double>[0, 0, 0, 1, 1, 1, 2, 2, 2]),
            ),
          ],
        ),
        <String>['motion.unsorted_time'],
      );

      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          tracks: <MotionTrack>[
            linearTranslation(times: f64(<double>[-0.1, 0.5])),
          ],
        ),
        <String>['motion.negative_time'],
      );

      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          tracks: <MotionTrack>[
            linearTranslation(times: f64(<double>[0, double.nan])),
          ],
        ),
        <String>['motion.nonfinite_time'],
      );

      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          tracks: <MotionTrack>[
            linearTranslation(times: f64(<double>[0, double.infinity])),
          ],
        ),
        <String>['motion.nonfinite_time'],
      );
    });

    test('rejects wrong component counts and non-finite values', () {
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          tracks: <MotionTrack>[
            linearTranslation(
              times: f64(<double>[0, 1]),
              values: f64(<double>[0, 0, 0, 1, 2]),
            ),
          ],
        ),
        <String>['motion.invalid_component_count'],
      );

      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          tracks: <MotionTrack>[
            MotionTrack(
              jointIndex: 0,
              channel: MotionChannel.rotation,
              interpolation: MotionInterpolation.linear,
              times: f64(<double>[0, 1]),
              values: f64(<double>[0, 0, 0, 1, 0, 0]),
            ),
          ],
        ),
        <String>['motion.invalid_component_count'],
      );

      // Cubic spline requires in-tangent, value, out-tangent per key (18 for
      // two translation keys), not the plain linear stride (6).
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          tracks: <MotionTrack>[
            MotionTrack(
              jointIndex: 0,
              channel: MotionChannel.translation,
              interpolation: MotionInterpolation.cubicSpline,
              times: f64(<double>[0, 1]),
              values: f64(<double>[0, 0, 0, 1, 2, 3]),
            ),
          ],
        ),
        <String>['motion.invalid_component_count'],
      );

      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          tracks: <MotionTrack>[
            linearTranslation(values: f64(<double>[0, 0, 0, 1, double.nan, 3])),
          ],
        ),
        <String>['motion.nonfinite_value'],
      );

      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          tracks: <MotionTrack>[
            linearTranslation(
              values: f64(<double>[0, 0, 0, 1, double.infinity, 3]),
            ),
          ],
        ),
        <String>['motion.nonfinite_value'],
      );
    });

    test('rejects empty tracks, multi-key constant and zero-duration keys', () {
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          tracks: <MotionTrack>[
            linearTranslation(times: f64(<double>[]), values: f64(<double>[])),
          ],
        ),
        <String>['motion.empty_track'],
      );

      final constantMultiKey = clipWith(
        skeleton: skeleton,
        tracks: <MotionTrack>[
          MotionTrack(
            jointIndex: 0,
            channel: MotionChannel.scale,
            interpolation: MotionInterpolation.constant,
            times: f64(<double>[0, 1]),
            values: f64(<double>[1, 1, 1, 2, 2, 2]),
          ),
        ],
      );
      expectInvalidClip(constantMultiKey, <String>[
        'motion.invalid_constant_track',
      ]);

      final zeroMultiKey = clipWith(
        skeleton: skeleton,
        duration: 0,
        tracks: <MotionTrack>[
          linearTranslation(times: f64(<double>[0, 1])),
        ],
      );
      expectInvalidClip(zeroMultiKey, <String>['motion.zero_duration_track']);

      final zeroSingleKey = clipWith(
        skeleton: skeleton,
        duration: 0,
        tracks: <MotionTrack>[
          linearTranslation(
            times: f64(<double>[0]),
            values: f64(<double>[1, 2, 3]),
          ),
        ],
      );
      validateMotionClip(zeroSingleKey, skeleton: skeleton);
      final sampler = ClipSampler(zeroSingleKey, skeleton: skeleton);
      final pose = PoseBuffer(skeleton);
      sampler.advance(2.5);
      sampler.sampleInto(pose);
      expectVec3Close(
        readVec3(pose.translations, 0),
        <double>[1, 2, 3],
        tolerance: 0,
        label: 'zero single key',
      );
    });

    test('rejects target indices out of range or negative', () {
      final negativeJoint = clipWith(
        skeleton: skeleton,
        tracks: <MotionTrack>[
          linearTranslation(
            jointIndex: -1,
            times: f64(<double>[0]),
            values: f64(<double>[0, 0, 0]),
          ),
        ],
      );
      expectInvalidClip(negativeJoint, <String>['motion.joint_out_of_range']);

      final tooHigh = clipWith(
        skeleton: skeleton,
        tracks: <MotionTrack>[
          linearTranslation(
            jointIndex: 3,
            times: f64(<double>[0]),
            values: f64(<double>[0, 0, 0]),
          ),
        ],
      );
      expectInvalidClip(tooHigh, <String>[
        'motion.joint_out_of_range',
      ], skeleton: skeleton);

      // Without a skeleton at construction, the upper range is checked when
      // sampling into a PoseBuffer.
      final sampler = ClipSampler(tooHigh);
      final pose = PoseBuffer(skeleton);
      SceneLocomotionException? error;
      try {
        sampler.sampleInto(pose);
      } on SceneLocomotionException catch (caught) {
        error = caught;
      }
      expect(error, isNotNull);
      expect(error!.diagnostics.single.code, 'sampler.joint_out_of_range');
      expect(error.diagnostics.single.stage, 'sampler');

      // Root track indices are validated the same way.
      final badRoot = clipWith(
        skeleton: skeleton,
        rootTrack: RootMotionTrack(
          jointIndex: 5,
          times: f64(<double>[0]),
          translations: f64(<double>[0, 0, 0]),
          rotations: f64(<double>[0, 0, 0, 1]),
        ),
      );
      expectInvalidClip(badRoot, <String>[
        'motion.joint_out_of_range',
      ], skeleton: skeleton);
    });

    test('rejects unsorted and duplicate tracks', () {
      final unsorted = clipWith(
        skeleton: skeleton,
        tracks: <MotionTrack>[
          linearTranslation(
            jointIndex: 2,
            times: f64(<double>[0]),
            values: f64(<double>[0, 0, 0]),
          ),
          linearTranslation(
            jointIndex: 0,
            times: f64(<double>[0]),
            values: f64(<double>[0, 0, 0]),
          ),
        ],
      );
      expectInvalidClip(unsorted, <String>['motion.track_order']);

      final wrongChannelOrder = clipWith(
        skeleton: skeleton,
        tracks: <MotionTrack>[
          MotionTrack(
            jointIndex: 0,
            channel: MotionChannel.scale,
            interpolation: MotionInterpolation.step,
            times: f64(<double>[0]),
            values: f64(<double>[1, 1, 1]),
          ),
          linearTranslation(
            jointIndex: 0,
            times: f64(<double>[0]),
            values: f64(<double>[0, 0, 0]),
          ),
        ],
      );
      expectInvalidClip(wrongChannelOrder, <String>['motion.track_order']);

      final duplicate = clipWith(
        skeleton: skeleton,
        tracks: <MotionTrack>[
          linearTranslation(
            jointIndex: 0,
            times: f64(<double>[0]),
            values: f64(<double>[0, 0, 0]),
          ),
          linearTranslation(
            jointIndex: 0,
            times: f64(<double>[1]),
            values: f64(<double>[1, 1, 1]),
          ),
        ],
      );
      expectInvalidClip(duplicate, <String>['motion.duplicate_track']);
    });

    test('rejects invalid id, fingerprint, duration, fingerprint mismatch', () {
      expectInvalidClip(clipWith(skeleton: skeleton, id: ''), <String>[
        'motion.invalid_id',
      ]);
      expectInvalidClip(clipWith(skeleton: skeleton, fingerprint: ''), <String>[
        'motion.invalid_fingerprint',
      ]);
      expectInvalidClip(clipWith(skeleton: skeleton, duration: -1), <String>[
        'motion.invalid_duration',
      ]);
      expectInvalidClip(
        clipWith(skeleton: skeleton, duration: double.nan),
        <String>['motion.invalid_duration'],
      );
      expectInvalidClip(
        clipWith(skeleton: skeleton, duration: double.infinity),
        <String>['motion.invalid_duration'],
      );
      expectInvalidClip(clipWith(skeleton: skeleton), <String>[
        'motion.skeleton_mismatch',
      ], skeleton: otherSkeleton);

      // Runtime sampleInto mismatch is reported by the sampler stage.
      final sampler = ClipSampler(clipWith(skeleton: skeleton));
      final otherPose = PoseBuffer(otherSkeleton);
      SceneLocomotionException? error;
      try {
        sampler.sampleInto(otherPose);
      } on SceneLocomotionException catch (caught) {
        error = caught;
      }
      expect(error, isNotNull);
      expect(error!.diagnostics.single.code, 'sampler.skeleton_mismatch');
      expect(error.diagnostics.single.stage, 'sampler');
      expect(error.diagnostics.single.resourceId, 'clip');
    });
  });

  group('curve, root, marker and window validation', () {
    test('rejects invalid scalar curve data', () {
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          curves: <ScalarCurve>[
            ScalarCurve(
              id: 'dup',
              interpolation: MotionInterpolation.linear,
              times: f64(<double>[0, 0.5, 0.5]),
              values: f64(<double>[1, 2, 3]),
            ),
          ],
        ),
        <String>['motion.duplicate_time'],
      );
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          curves: <ScalarCurve>[
            ScalarCurve(
              id: 'length',
              interpolation: MotionInterpolation.linear,
              times: f64(<double>[0, 1]),
              values: f64(<double>[1]),
            ),
          ],
        ),
        <String>['motion.invalid_component_count'],
      );
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          curves: <ScalarCurve>[
            ScalarCurve(
              id: 'cubic_length',
              interpolation: MotionInterpolation.cubicSpline,
              times: f64(<double>[0]),
              values: f64(<double>[1]),
            ),
          ],
        ),
        <String>['motion.invalid_component_count'],
      );
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          curves: <ScalarCurve>[
            ScalarCurve(
              id: 'constant_multi',
              interpolation: MotionInterpolation.constant,
              times: f64(<double>[0, 1]),
              values: f64(<double>[1, 2]),
            ),
          ],
        ),
        <String>['motion.invalid_constant_track'],
      );
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          curves: <ScalarCurve>[
            ScalarCurve(
              id: 'empty',
              interpolation: MotionInterpolation.linear,
              times: f64(<double>[]),
              values: f64(<double>[]),
            ),
          ],
        ),
        <String>['motion.empty_track'],
      );
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          duration: 0,
          curves: <ScalarCurve>[
            ScalarCurve(
              id: 'zero_multi',
              interpolation: MotionInterpolation.linear,
              times: f64(<double>[0, 1]),
              values: f64(<double>[1, 2]),
            ),
          ],
        ),
        <String>['motion.zero_duration_track'],
      );
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          curves: <ScalarCurve>[
            ScalarCurve(
              id: '',
              interpolation: MotionInterpolation.linear,
              times: f64(<double>[0]),
              values: f64(<double>[1, double.nan]),
            ),
          ],
        ),
        <String>['motion.invalid_id', 'motion.nonfinite_value'],
      );
    });

    test('rejects invalid root track data', () {
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          rootTrack: RootMotionTrack(
            jointIndex: 0,
            times: f64(<double>[0, 1]),
            translations: f64(<double>[0, 0, 0, 1, 0]),
            rotations: f64(<double>[0, 0, 0, 1, 0, 0, 0, 1]),
          ),
        ),
        <String>['motion.invalid_component_count'],
      );
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          rootTrack: RootMotionTrack(
            jointIndex: 0,
            times: f64(<double>[0, 1]),
            translations: f64(<double>[0, 0, 0, 1, 0, 0]),
            rotations: f64(<double>[0, 0, 0, 1, 0, 0, 0]),
          ),
        ),
        <String>['motion.invalid_component_count'],
      );
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          rootTrack: RootMotionTrack(
            jointIndex: 0,
            times: f64(<double>[0, 0]),
            translations: f64(<double>[0, 0, 0, 1, 0, 0]),
            rotations: f64(<double>[0, 0, 0, 1, 0, 0, 0, 1]),
          ),
        ),
        <String>['motion.duplicate_time'],
      );
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          duration: 0,
          rootTrack: RootMotionTrack(
            jointIndex: 0,
            times: f64(<double>[0, 1]),
            translations: f64(<double>[0, 0, 0, 1, 0, 0]),
            rotations: f64(<double>[0, 0, 0, 1, 0, 0, 0, 1]),
          ),
        ),
        <String>['motion.zero_duration_track'],
      );
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          rootTrack: RootMotionTrack(
            jointIndex: 0,
            times: f64(<double>[0]),
            translations: f64(<double>[0, 0, 0]),
            rotations: f64(<double>[0, 0, 0, double.nan]),
          ),
        ),
        <String>['motion.nonfinite_value'],
      );
    });

    test('rejects invalid markers and contact windows', () {
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          markers: <MotionMarker>[
            const MotionMarker(id: 'm', time: -0.1, confidence: 1),
          ],
        ),
        <String>['motion.invalid_marker'],
      );
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          markers: <MotionMarker>[
            const MotionMarker(id: 'm', time: double.nan, confidence: 1),
          ],
        ),
        <String>['motion.invalid_marker'],
      );
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          markers: <MotionMarker>[
            const MotionMarker(id: 'm', time: 0.5, confidence: double.infinity),
          ],
        ),
        <String>['motion.invalid_marker'],
      );
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          markers: <MotionMarker>[
            const MotionMarker(id: '', time: 0.5, confidence: 1),
          ],
        ),
        <String>['motion.invalid_id'],
      );
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          contactWindows: <ContactWindow>[
            const ContactWindow(
              id: 'left',
              side: 'left',
              startTime: 0.6,
              endTime: 0.2,
              loaded: true,
            ),
          ],
        ),
        <String>['motion.invalid_contact_window'],
      );
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          contactWindows: <ContactWindow>[
            const ContactWindow(
              id: 'left',
              side: 'left',
              startTime: -0.1,
              endTime: 0.2,
              loaded: false,
            ),
          ],
        ),
        <String>['motion.invalid_contact_window'],
      );
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          contactWindows: <ContactWindow>[
            const ContactWindow(
              id: 'left',
              side: 'left',
              startTime: 0.2,
              endTime: double.nan,
              loaded: false,
            ),
          ],
        ),
        <String>['motion.invalid_contact_window'],
      );
      expectInvalidClip(
        clipWith(
          skeleton: skeleton,
          contactWindows: <ContactWindow>[
            const ContactWindow(
              id: '',
              side: 'left',
              startTime: 0.2,
              endTime: 0.4,
              loaded: false,
            ),
          ],
        ),
        <String>['motion.invalid_id'],
      );
    });
  });

  group('valid clip and sampler argument guards', () {
    test('valid clip with all metadata passes and preserves fields', () {
      final full = clipWith(
        skeleton: skeleton,
        id: 'full_clip',
        tracks: <MotionTrack>[
          linearTranslation(
            jointIndex: 0,
            times: f64(<double>[0, 0.5, 1.0]),
            values: f64(<double>[0, 0, 0, 1, 2, 3, 2, 4, 6]),
          ),
          MotionTrack(
            jointIndex: 1,
            channel: MotionChannel.rotation,
            interpolation: MotionInterpolation.cubicSpline,
            times: f64(<double>[0, 1.0]),
            values: f64(<double>[
              0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, //
              0, 0, 0, 0, 0, 0, math.sin(math.pi / 4), math.cos(math.pi / 4),
              0, 0, 0, 0, //
            ]),
          ),
          MotionTrack(
            jointIndex: 2,
            channel: MotionChannel.scale,
            interpolation: MotionInterpolation.step,
            times: f64(<double>[0, 1.0]),
            values: f64(<double>[1, 1, 1, 2, 2, 2]),
          ),
        ],
        curves: <ScalarCurve>[
          ScalarCurve(
            id: 'control',
            interpolation: MotionInterpolation.linear,
            times: f64(<double>[0, 1]),
            values: f64(<double>[0, 1]),
          ),
        ],
        markers: const <MotionMarker>[
          MotionMarker(
            id: 'footfall_left',
            time: 0.5,
            bone: 'Root/Spine/Tip',
            side: 'left',
            confidence: 0.9,
            metadata: <String, Object?>{'source': 'authored'},
          ),
        ],
        contactWindows: const <ContactWindow>[
          ContactWindow(
            id: 'left_contact',
            side: 'left',
            startTime: 0.1,
            endTime: 0.4,
            loaded: true,
          ),
        ],
        rootTrack: RootMotionTrack(
          jointIndex: 0,
          times: f64(<double>[0, 1]),
          translations: f64(<double>[0, 0, 0, 1, 0, 0]),
          rotations: f64(<double>[0, 0, 0, 1, 0, 0, 0, 1]),
        ),
        metadata: const <String, Object?>{'source': 'synthetic'},
      );

      validateMotionClip(full, skeleton: skeleton);
      final sampler = ClipSampler(full, skeleton: skeleton);
      expect(sampler.clip.id, 'full_clip');
      expect(sampler.clip.metadata['source'], 'synthetic');
      expect(sampler.clip.markers.single.id, 'footfall_left');
      expect(sampler.clip.markers.single.bone, 'Root/Spine/Tip');
      expect(sampler.clip.markers.single.side, 'left');
      expect(sampler.clip.markers.single.confidence, 0.9);
      expect(sampler.clip.contactWindows.single.loaded, isTrue);
      expect(sampler.clip.rootTrack!.jointIndex, 0);

      final pose = PoseBuffer(skeleton);
      sampler.seek(0.5);
      sampler.sampleInto(pose);
      expectVec3Close(readVec3(pose.translations, 0), <double>[
        1,
        2,
        3,
      ], label: 'full clip translation at 0.5');
      expectVec3Close(readVec3(pose.scales, 2), <double>[
        1,
        1,
        1,
      ], label: 'full clip step scale at 0.5');

      // Root track is not written to the pose: joint0 translation comes from
      // the track (1,2,3), not the root track (0.5,0,0).
      expect(
        readVec3(pose.translations, 0)[1],
        closeTo(2, 1e-12),
        reason: 'root track must not overwrite pose track',
      );
    });

    test('invalid sampler arguments throw structured diagnostics', () {
      final sampler = ClipSampler(clipWith(skeleton: skeleton));
      final pose = PoseBuffer(skeleton);

      void expectSamplerError(void Function() action, String code) {
        SceneLocomotionException? error;
        try {
          action();
        } on SceneLocomotionException catch (caught) {
          error = caught;
        }
        expect(error, isNotNull, reason: 'expected $code');
        expect(error!.diagnostics.first.code, code);
        expect(error.diagnostics.first.stage, 'sampler');
      }

      expectSamplerError(
        () => sampler.seek(double.nan),
        'sampler.invalid_time',
      );
      expectSamplerError(
        () => sampler.sampleAt(pose, double.infinity),
        'sampler.invalid_time',
      );
      expectSamplerError(
        () => sampler.sampleAt(pose, double.negativeInfinity),
        'sampler.invalid_time',
      );
      expectSamplerError(
        () => sampler.advance(-0.1),
        'sampler.invalid_advance',
      );
      expectSamplerError(
        () => sampler.advance(double.nan),
        'sampler.invalid_advance',
      );
      expectSamplerError(
        () => sampler.advance(0.1, rate: double.infinity),
        'sampler.invalid_advance',
      );
      expectSamplerError(
        () => sampler.advance(0.1, rate: double.nan),
        'sampler.invalid_advance',
      );
      expectSamplerError(() => sampler.advance(1e300), 'sampler.time_overflow');

      // Negative delta is rejected and leaves the clock unchanged.
      expect(sampler.localTime, 0);
      expect(sampler.loopCount, 0);
      expect(sampler.direction, 1);
    });
  });
}
