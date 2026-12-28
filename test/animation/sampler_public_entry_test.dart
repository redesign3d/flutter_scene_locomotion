import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

void main() {
  test(
    'motion clip and sampler are reachable from the package entry point',
    () {
      final skeleton = SkeletonDefinition.build(
        joints: const <SkeletonJointInput>[
          SkeletonJointInput(
            id: 'root',
            name: 'Root',
            path: 'Root',
            restTranslation: <double>[0, 0, 0],
            restRotation: <double>[0, 0, 0, 1],
            restScale: <double>[1, 1, 1],
          ),
        ],
      );
      final clip = MotionClip(
        id: 'public_entry',
        skeletonFingerprint: skeleton.fingerprint,
        duration: 1,
        tracks: <MotionTrack>[
          MotionTrack(
            jointIndex: 0,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: Float64List.fromList(<double>[0, 1]),
            values: Float64List.fromList(<double>[0, 0, 0, 2, 4, 6]),
          ),
        ],
      );
      validateMotionClip(clip, skeleton: skeleton);
      final sampler = ClipSampler(clip, skeleton: skeleton);
      final pose = PoseBuffer(skeleton);
      sampler.seek(0.5);
      sampler.sampleInto(pose);
      expect(pose.translations[0], closeTo(1, 1e-12));
      expect(pose.translations[1], closeTo(2, 1e-12));
      expect(pose.translations[2], closeTo(3, 1e-12));
    },
  );
}
