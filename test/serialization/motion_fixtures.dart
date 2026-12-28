import 'dart:typed_data';

import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

/// Deterministic three-joint chain used by every SL-006 serialization test.
SkeletonDefinition buildSerializationSkeleton() {
  return SkeletonDefinition.build(
    joints: const <SkeletonJointInput>[
      SkeletonJointInput(
        id: 'hips',
        name: 'Hips',
        path: 'Root/Hips',
        restTranslation: <double>[0, 1, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
        tags: <String>['root'],
      ),
      SkeletonJointInput(
        id: 'spine',
        name: 'Spine',
        path: 'Root/Hips/Spine',
        parentId: 'hips',
        restTranslation: <double>[0, 0.5, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'arm',
        name: 'Arm',
        path: 'Root/Hips/Spine/Arm',
        parentId: 'spine',
        restTranslation: <double>[0.2, 0.2, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
    ],
  );
}

/// A compatible topology with different rest data, so its fingerprint differs.
SkeletonDefinition buildOtherSerializationSkeleton() {
  return SkeletonDefinition.build(
    joints: const <SkeletonJointInput>[
      SkeletonJointInput(
        id: 'hips',
        name: 'Hips',
        path: 'Root/Hips',
        restTranslation: <double>[0, 1, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'spine',
        name: 'Spine',
        path: 'Root/Hips/Spine',
        parentId: 'hips',
        restTranslation: <double>[0, 0.55, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'arm',
        name: 'Arm',
        path: 'Root/Hips/Spine/Arm',
        parentId: 'spine',
        restTranslation: <double>[0.2, 0.2, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
    ],
  );
}

Float64List f64(List<double> values) => Float64List.fromList(values);

/// Primary lossless fixture covering every channel, interpolation mode,
/// curves, markers (including null/empty strings), contacts, root track and
/// structured metadata.
MotionClip buildRichWalkClip({
  SkeletonDefinition? skeleton,
  Map<String, Object?>? metadataOverride,
}) {
  final rig = skeleton ?? buildSerializationSkeleton();
  final metadata =
      metadataOverride ??
      <String, Object?>{
        'rootPolicy': 'rootTrack',
        'sourceTimebase': <String, Object?>{
          'kind': 'frames',
          'fps': 30,
          'nativeStartFrame': 5,
        },
        'metadataReferences': <String, Object?>{
          'source': 'sources/walk_rich.glb',
          'contacts': <String, Object?>{
            'sidecar': 'sidecars/walk_rich.contacts.json',
            'hash': 'sha256:deadbeef',
          },
        },
        'author': 'SL-006 deterministic fixture',
        'tags': <Object?>['walk', 'unit-test'],
        'nested': <String, Object?>{
          'z': 1,
          'a': <Object?>[true, null, 2.5],
          'ratio': 1.0 / 3.0,
        },
      };
  return MotionClip(
    id: 'walk_rich',
    skeletonFingerprint: rig.fingerprint,
    duration: 2,
    tracks: <MotionTrack>[
      MotionTrack(
        jointIndex: 0,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: f64(<double>[0, 0.5, 1, 2]),
        values: f64(<double>[
          0,
          1,
          0,
          0.1,
          1.05,
          -0.25,
          1.0 / 3.0,
          1.2,
          -0.5,
          0.75,
          1.1,
          0.125,
        ]),
      ),
      MotionTrack(
        jointIndex: 0,
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.cubicSpline,
        times: f64(<double>[0, 0.5, 1, 2]),
        values: f64(<double>[
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          1,
          0,
          0,
          0,
          0,
          0,
          0.05,
          0,
          0,
          0,
          0.3826834323650898,
          0,
          0.9238795325112867,
          0,
          0.05,
          0,
          0,
          0,
          -0.05,
          0,
          0,
          0,
          0.7071067811865475,
          0,
          0.7071067811865475,
          0,
          0.05,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0.9238795325112867,
          0,
          0.3826834323650898,
          0,
          0,
          0,
          0,
        ]),
      ),
      MotionTrack(
        jointIndex: 1,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.step,
        times: f64(<double>[0, 1, 2]),
        values: f64(<double>[0, 0.5, 0, 0, 0.5, 0.05, 0, 0.5, 0]),
      ),
      MotionTrack(
        jointIndex: 2,
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.constant,
        times: f64(<double>[0]),
        values: f64(<double>[0, 0, 0, 1]),
      ),
      MotionTrack(
        jointIndex: 2,
        channel: MotionChannel.scale,
        interpolation: MotionInterpolation.linear,
        times: f64(<double>[0, 2]),
        values: f64(<double>[1, 1, 1, 1.05, 1.05, 1.05]),
      ),
    ],
    curves: <ScalarCurve>[
      ScalarCurve(
        id: 'speedFactor',
        interpolation: MotionInterpolation.linear,
        times: f64(<double>[0, 1, 2]),
        values: f64(<double>[0, 1, 0.25]),
      ),
      ScalarCurve(
        id: 'crouchBlend',
        interpolation: MotionInterpolation.cubicSpline,
        times: f64(<double>[0, 2]),
        values: f64(<double>[0, 0, 0, 0, 1, 0]),
      ),
    ],
    markers: <MotionMarker>[
      const MotionMarker(
        id: 'footfall_left',
        time: 0.25,
        bone: 'arm',
        side: 'left',
        confidence: 0.9,
        metadata: <String, Object?>{
          'source': 'authored',
          'tags': <Object?>['a', 'b'],
          'nested': <String, Object?>{'k': 1, 'd': 2.5},
        },
      ),
      const MotionMarker(id: 'loop_end', time: 2, confidence: 1),
      const MotionMarker(
        id: 'empty_strings',
        time: 1,
        bone: '',
        side: '',
        confidence: 0,
        metadata: <String, Object?>{
          'note': 'empty strings stay distinct from null',
        },
      ),
    ],
    contactWindows: const <ContactWindow>[
      ContactWindow(
        id: 'contact_left',
        side: 'left',
        startTime: 0,
        endTime: 0.4,
        loaded: true,
      ),
      ContactWindow(
        id: 'contact_right',
        side: 'right',
        startTime: 0.5,
        endTime: 0.9,
        loaded: false,
      ),
    ],
    rootTrack: RootMotionTrack(
      jointIndex: 0,
      times: f64(<double>[0, 1, 2]),
      translations: f64(<double>[0, 0, 0, 0, 0, -0.5, 0, 0, -1]),
      rotations: f64(<double>[
        0,
        0,
        0,
        1,
        0,
        0.13052619222005157,
        0,
        0.9914448613738104,
        0,
        0.25881904510252074,
        0,
        0.9659258262890683,
      ]),
    ),
    metadata: metadata,
  );
}

/// Small in-place clip with no root track, used for adding-clip diff tests.
MotionClip buildSimpleIdleClip({SkeletonDefinition? skeleton}) {
  final rig = skeleton ?? buildSerializationSkeleton();
  return MotionClip(
    id: 'idle_simple',
    skeletonFingerprint: rig.fingerprint,
    duration: 1.5,
    tracks: <MotionTrack>[
      MotionTrack(
        jointIndex: 0,
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.linear,
        times: f64(<double>[0, 0.75, 1.5]),
        values: f64(<double>[
          0,
          0,
          0,
          1,
          0,
          0.04997916927067833,
          0,
          0.9987502603949663,
          0,
          0,
          0,
          1,
        ]),
      ),
    ],
    markers: const <MotionMarker>[MotionMarker(id: 'loop_end', time: 1.5)],
  );
}

/// Boundary fixture: zero-duration constant clip with single-key track/curve.
MotionClip buildZeroDurationClip({SkeletonDefinition? skeleton}) {
  final rig = skeleton ?? buildSerializationSkeleton();
  return MotionClip(
    id: 'stance_hold',
    skeletonFingerprint: rig.fingerprint,
    duration: 0,
    tracks: <MotionTrack>[
      MotionTrack(
        jointIndex: 0,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.constant,
        times: f64(<double>[0]),
        values: f64(<double>[0, 1, 0]),
      ),
    ],
    curves: <ScalarCurve>[
      ScalarCurve(
        id: 'blend',
        interpolation: MotionInterpolation.constant,
        times: f64(<double>[0]),
        values: f64(<double>[1]),
      ),
    ],
  );
}
