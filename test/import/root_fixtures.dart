/// Authored synthetic fixtures for SL-013 root motion, trimming and loop seam
/// verification. All data is generated in code; no external assets.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_math.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

const double straightLoopDistance = 1.77;
const double straightLoopDuration = 1.0;
const int straightLoopFrames = 30;

SkeletonDefinition buildRootMotionSkeleton() {
  return SkeletonDefinition.build(
    joints: const <SkeletonJointInput>[
      SkeletonJointInput(
        id: 'root',
        name: 'Root',
        path: 'Root',
        tags: <String>['root'],
        restTranslation: <double>[0, 0, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'hips',
        name: 'Hips',
        path: 'Root/Hips',
        parentId: 'root',
        restTranslation: <double>[0, 0.95, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'spine',
        name: 'Spine',
        path: 'Root/Hips/Spine',
        parentId: 'hips',
        restTranslation: <double>[0, 0.2, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'head',
        name: 'Head',
        path: 'Root/Hips/Spine/Head',
        parentId: 'spine',
        restTranslation: <double>[0, 0.3, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'foot_l',
        name: 'Foot_L',
        path: 'Root/Hips/Foot_L',
        parentId: 'hips',
        restTranslation: <double>[-0.1, -0.85, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'foot_r',
        name: 'Foot_R',
        path: 'Root/Hips/Foot_R',
        parentId: 'hips',
        restTranslation: <double>[0.1, -0.85, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
    ],
  );
}

SkeletonDefinition buildHipsFallbackSkeleton() {
  return SkeletonDefinition.build(
    joints: const <SkeletonJointInput>[
      SkeletonJointInput(
        id: 'armature',
        name: 'Armature',
        path: 'Armature',
        restTranslation: <double>[0, 0, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'hips',
        name: 'Hips',
        path: 'Armature/Hips',
        parentId: 'armature',
        restTranslation: <double>[0, 0.95, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'spine',
        name: 'Spine',
        path: 'Armature/Hips/Spine',
        parentId: 'hips',
        restTranslation: <double>[0, 0.2, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'head',
        name: 'Head',
        path: 'Armature/Hips/Spine/Head',
        parentId: 'spine',
        restTranslation: <double>[0, 0.3, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
    ],
  );
}

Float64List _f64(List<double> values) => Float64List.fromList(values);

Float64List _frameTimes(int frames, double duration) {
  return Float64List.fromList(<double>[
    for (var i = 0; i <= frames; i++) i * duration / frames,
  ]);
}

/// Straight 1.77 m walk loop with lateral sway, vertical bounce, a spine
/// rotation, scalar curve, markers and contact windows. Root translation is
/// authored in the pose, so extraction is required for in-place playback.
MotionClip buildStraightWalkClip({
  SkeletonDefinition? skeleton,
  double distance = straightLoopDistance,
  double duration = straightLoopDuration,
  int frames = straightLoopFrames,
  double lateralAmplitude = 0.03,
  double bounceAmplitude = 0.02,
  double spineRotationAmplitude = 0.08,
  double rollAmplitude = 0.04,
  bool repeatEndFrame = true,
  String id = 'walk_straight_177',
}) {
  final rig = skeleton ?? buildRootMotionSkeleton();
  final times = _frameTimes(frames, duration);
  final keyCount = times.length;
  final rootTranslation = <double>[];
  final hipsTranslation = <double>[];
  final hipsRotation = <double>[];
  final spineRotation = <double>[];
  for (var i = 0; i < keyCount; i++) {
    final t = times[i];
    final phase = 2 * math.pi * t / duration;
    final progress = t / duration;
    final z = -distance * progress;
    rootTranslation.addAll(<double>[0, 0, z]);
    final sway = lateralAmplitude * math.sin(phase);
    final bounce = bounceAmplitude * math.sin(2 * phase);
    final lastFrameAdjustment = (!repeatEndFrame && i == keyCount - 1)
        ? 0.06
        : 0.0;
    hipsTranslation.addAll(<double>[
      sway + lastFrameAdjustment,
      0.95 + bounce,
      0,
    ]);
    final roll = rollAmplitude * math.sin(phase);
    hipsRotation.addAll(_quatZ(roll));
    final pitch = spineRotationAmplitude * math.sin(phase);
    spineRotation.addAll(_quatX(pitch));
  }
  final rootIndex = rig.indexOfId('root')!;
  final hipsIndex = rig.indexOfId('hips')!;
  final spineIndex = rig.indexOfId('spine')!;
  return MotionClip(
    id: id,
    skeletonFingerprint: rig.fingerprint,
    duration: duration,
    tracks: <MotionTrack>[
      MotionTrack(
        jointIndex: rootIndex,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: _f64(rootTranslation),
      ),
      MotionTrack(
        jointIndex: rootIndex,
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: _constantQuatKeys(keyCount, const <double>[0, 0, 0, 1]),
      ),
      MotionTrack(
        jointIndex: hipsIndex,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: _f64(hipsTranslation),
      ),
      MotionTrack(
        jointIndex: hipsIndex,
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: _f64(hipsRotation),
      ),
      MotionTrack(
        jointIndex: spineIndex,
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: _f64(spineRotation),
      ),
    ],
    curves: <ScalarCurve>[
      ScalarCurve(
        id: 'speedScale',
        interpolation: MotionInterpolation.linear,
        times: _f64(<double>[0, 0.25, 0.5, 0.75, duration]),
        values: _f64(<double>[1, 1.05, 1, 0.95, 1]),
      ),
    ],
    markers: <MotionMarker>[
      const MotionMarker(
        id: 'contact_left',
        time: 0.25,
        bone: 'Root/Hips/Foot_L',
        side: 'left',
        confidence: 0.9,
        metadata: <String, Object?>{
          'event': 'touchdown',
          'provenance': 'authored',
        },
      ),
      const MotionMarker(
        id: 'contact_right',
        time: 0.75,
        bone: 'Root/Hips/Foot_R',
        side: 'right',
        confidence: 0.9,
        metadata: <String, Object?>{
          'event': 'touchdown',
          'provenance': 'authored',
        },
      ),
      const MotionMarker(
        id: 'mid_left',
        time: 0.5,
        bone: 'Root/Hips/Foot_L',
        side: 'left',
        confidence: 0.8,
        metadata: <String, Object?>{'event': 'mid_stance'},
      ),
    ],
    contactWindows: const <ContactWindow>[
      ContactWindow(
        id: 'left_stance',
        side: 'left',
        startTime: 0.2,
        endTime: 0.5,
        loaded: true,
      ),
      ContactWindow(
        id: 'right_stance',
        side: 'right',
        startTime: 0.7,
        endTime: 0.95,
        loaded: true,
      ),
    ],
    metadata: const <String, Object?>{
      'source': <String, Object?>{
        'format': 'synthetic',
        'fps': 30,
        'frameCount': 30,
        'takeName': 'straight_walk_177',
      },
      'semanticTags': <String>['locomotion', 'walk'],
    },
  );
}

/// Quarter-circle (90-degree) turning loop of radius [radius] metres.
MotionClip buildTurningLoopClip({
  SkeletonDefinition? skeleton,
  double radius = 1.0,
  double duration = 2.0,
  int frames = 60,
  String id = 'turn_loop_90',
}) {
  final rig = skeleton ?? buildRootMotionSkeleton();
  final times = _frameTimes(frames, duration);
  final keyCount = times.length;
  final rootTranslation = <double>[];
  final rootRotation = <double>[];
  final hipsTranslation = <double>[];
  for (var i = 0; i < keyCount; i++) {
    final t = times[i];
    final u = t / duration;
    final theta = (math.pi / 2) * u;
    rootTranslation.addAll(<double>[
      radius * (1 - math.cos(theta)),
      0,
      -radius * math.sin(theta),
    ]);
    rootRotation.addAll(_quatY(-theta));
    final phase = 2 * math.pi * u;
    hipsTranslation.addAll(<double>[
      0.02 * math.sin(phase),
      0.95 + 0.015 * math.sin(2 * phase),
      0,
    ]);
  }
  final rootIndex = rig.indexOfId('root')!;
  final hipsIndex = rig.indexOfId('hips')!;
  return MotionClip(
    id: id,
    skeletonFingerprint: rig.fingerprint,
    duration: duration,
    tracks: <MotionTrack>[
      MotionTrack(
        jointIndex: rootIndex,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: _f64(rootTranslation),
      ),
      MotionTrack(
        jointIndex: rootIndex,
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: _f64(rootRotation),
      ),
      MotionTrack(
        jointIndex: hipsIndex,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: _f64(hipsTranslation),
      ),
    ],
    markers: const <MotionMarker>[
      MotionMarker(
        id: 'turn_contact',
        time: 0.5,
        bone: 'Root/Hips/Foot_L',
        side: 'left',
        confidence: 0.85,
      ),
    ],
    metadata: const <String, Object?>{
      'source': <String, Object?>{
        'format': 'synthetic',
        'fps': 30,
        'frameCount': 60,
      },
    },
  );
}

/// Hips-fallback walk loop: the skeleton root is a static armature and the
/// animated planar/lateral/vertical trajectory lives on the hips joint.
MotionClip buildHipsFallbackWalkClip({
  SkeletonDefinition? skeleton,
  double distance = straightLoopDistance,
  double duration = straightLoopDuration,
  int frames = straightLoopFrames,
  double lateralAmplitude = 0.035,
  double bounceAmplitude = 0.025,
  String id = 'walk_hips_fallback',
}) {
  final rig = skeleton ?? buildHipsFallbackSkeleton();
  final times = _frameTimes(frames, duration);
  final keyCount = times.length;
  final hipsTranslation = <double>[];
  final hipsRotation = <double>[];
  for (var i = 0; i < keyCount; i++) {
    final t = times[i];
    final phase = 2 * math.pi * t / duration;
    final progress = t / duration;
    hipsTranslation.addAll(<double>[
      lateralAmplitude * math.sin(phase),
      0.95 + bounceAmplitude * math.sin(2 * phase),
      -distance * progress,
    ]);
    hipsRotation.addAll(_quatY(0));
  }
  final hipsIndex = rig.indexOfId('hips')!;
  return MotionClip(
    id: id,
    skeletonFingerprint: rig.fingerprint,
    duration: duration,
    tracks: <MotionTrack>[
      MotionTrack(
        jointIndex: hipsIndex,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: _f64(hipsTranslation),
      ),
      MotionTrack(
        jointIndex: hipsIndex,
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: _f64(hipsRotation),
      ),
    ],
    metadata: const <String, Object?>{
      'source': <String, Object?>{
        'format': 'synthetic',
        'fps': 30,
        'frameCount': 30,
      },
    },
  );
}

/// Jump clip with an authored vertical arc of [heightMetres] and zero planar
/// travel. Marked as a jump so loop repair does not auto-loop it.
MotionClip buildJumpClip({
  SkeletonDefinition? skeleton,
  double heightMetres = 0.8,
  double duration = 1.0,
  int frames = 30,
  String id = 'jump_vertical',
}) {
  final rig = skeleton ?? buildRootMotionSkeleton();
  final times = _frameTimes(frames, duration);
  final keyCount = times.length;
  final rootTranslation = <double>[];
  final hipsTranslation = <double>[];
  for (var i = 0; i < keyCount; i++) {
    final t = times[i];
    final u = t / duration;
    final height = 4 * heightMetres * u * (1 - u);
    rootTranslation.addAll(<double>[0, height, 0]);
    hipsTranslation.addAll(<double>[0, 0.95, 0]);
  }
  final rootIndex = rig.indexOfId('root')!;
  final hipsIndex = rig.indexOfId('hips')!;
  return MotionClip(
    id: id,
    skeletonFingerprint: rig.fingerprint,
    duration: duration,
    tracks: <MotionTrack>[
      MotionTrack(
        jointIndex: rootIndex,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: _f64(rootTranslation),
      ),
      MotionTrack(
        jointIndex: rootIndex,
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: _constantQuatKeys(keyCount, const <double>[0, 0, 0, 1]),
      ),
      MotionTrack(
        jointIndex: hipsIndex,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: _f64(hipsTranslation),
      ),
    ],
    markers: const <MotionMarker>[
      MotionMarker(id: 'jump_takeoff', time: 0.1, side: 'both'),
      MotionMarker(id: 'jump_land', time: 0.9, side: 'both'),
    ],
    metadata: const <String, Object?>{
      'semanticTags': <String>['jump', 'oneShot'],
      'source': <String, Object?>{
        'format': 'synthetic',
        'fps': 30,
        'frameCount': 30,
      },
    },
  );
}

/// One-shot clip whose start and end poses differ substantially (a lunge).
MotionClip buildOneShotClip({
  SkeletonDefinition? skeleton,
  double duration = 1.0,
  int frames = 30,
  String id = 'one_shot_lunge',
}) {
  final rig = skeleton ?? buildRootMotionSkeleton();
  final times = _frameTimes(frames, duration);
  final hipsTranslation = <double>[];
  final spineRotation = <double>[];
  for (var i = 0; i < times.length; i++) {
    final u = times[i] / duration;
    // Start upright, finish leaning forward with shifted hips.
    hipsTranslation.addAll(<double>[0.25 * u, 0.95 - 0.1 * u, -0.4 * u]);
    spineRotation.addAll(_quatX(0.6 * u));
  }
  final hipsIndex = rig.indexOfId('hips')!;
  final spineIndex = rig.indexOfId('spine')!;
  return MotionClip(
    id: id,
    skeletonFingerprint: rig.fingerprint,
    duration: duration,
    tracks: <MotionTrack>[
      MotionTrack(
        jointIndex: hipsIndex,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: _f64(hipsTranslation),
      ),
      MotionTrack(
        jointIndex: spineIndex,
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: _f64(spineRotation),
      ),
    ],
    metadata: const <String, Object?>{
      'semanticTags': <String>['oneShot'],
      'source': <String, Object?>{
        'format': 'synthetic',
        'fps': 30,
        'frameCount': 30,
      },
    },
  );
}

/// Turn-in-place one-shot clip (90 degrees of yaw on the root pose).
MotionClip buildTurnOneShotClip({
  SkeletonDefinition? skeleton,
  double duration = 1.0,
  int frames = 30,
  String id = 'turn_one_shot_90',
}) {
  final rig = skeleton ?? buildRootMotionSkeleton();
  final times = _frameTimes(frames, duration);
  final rootRotation = <double>[];
  for (var i = 0; i < times.length; i++) {
    final u = times[i] / duration;
    rootRotation.addAll(_quatY(-(math.pi / 2) * u));
  }
  final rootIndex = rig.indexOfId('root')!;
  return MotionClip(
    id: id,
    skeletonFingerprint: rig.fingerprint,
    duration: duration,
    tracks: <MotionTrack>[
      MotionTrack(
        jointIndex: rootIndex,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: _f64(List<double>.filled(times.length * 3, 0)),
      ),
      MotionTrack(
        jointIndex: rootIndex,
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: _f64(rootRotation),
      ),
    ],
    metadata: const <String, Object?>{
      'semanticTags': <String>['turn', 'oneShot'],
      'source': <String, Object?>{
        'format': 'synthetic',
        'fps': 30,
        'frameCount': 30,
      },
    },
  );
}

Float64List _constantQuatKeys(int count, List<double> quat) {
  final out = Float64List(count * 4);
  for (var i = 0; i < count; i++) {
    for (var c = 0; c < 4; c++) {
      out[i * 4 + c] = quat[c];
    }
  }
  return out;
}

List<double> _quatX(double radians) {
  return List<double>.from(quatFromAxisAngle(const <double>[1, 0, 0], radians));
}

List<double> _quatY(double radians) {
  return List<double>.from(quatFromAxisAngle(const <double>[0, 1, 0], radians));
}

List<double> _quatZ(double radians) {
  return List<double>.from(quatFromAxisAngle(const <double>[0, 0, 1], radians));
}

/// Samples the local pose of [clip] at [time] into a fresh buffer.
PoseBuffer sampleLocalPose(
  MotionClip clip,
  SkeletonDefinition skeleton,
  double time,
) {
  final sampler = ClipSampler(clip, skeleton: skeleton);
  final buffer = PoseBuffer(skeleton);
  sampler.sampleAt(buffer, time);
  return buffer;
}

/// Samples the component/world pose of [clip] at [time].
PoseBuffer sampleComponentPose(
  MotionClip clip,
  SkeletonDefinition skeleton,
  double time,
) {
  final local = sampleLocalPose(clip, skeleton, time);
  final component = PoseBuffer(skeleton);
  local.toComponentSpace(component);
  return component;
}

/// Simple group transform sample of a [RootMotionTrack] using the runtime
/// linear translation / shortest-arc rotation interpolation convention.
({List<double> translation, List<double> rotation}) sampleRootTrackAt(
  RootMotionTrack track,
  double time,
) {
  final n = track.times.length;
  if (n == 1 || time <= track.times[0]) {
    return (
      translation: <double>[
        track.translations[0],
        track.translations[1],
        track.translations[2],
      ],
      rotation: quatNormalize(<double>[
        track.rotations[0],
        track.rotations[1],
        track.rotations[2],
        track.rotations[3],
      ]),
    );
  }
  if (time >= track.times[n - 1]) {
    return (
      translation: <double>[
        track.translations[(n - 1) * 3],
        track.translations[(n - 1) * 3 + 1],
        track.translations[(n - 1) * 3 + 2],
      ],
      rotation: quatNormalize(<double>[
        track.rotations[(n - 1) * 4],
        track.rotations[(n - 1) * 4 + 1],
        track.rotations[(n - 1) * 4 + 2],
        track.rotations[(n - 1) * 4 + 3],
      ]),
    );
  }
  var lo = 0;
  var hi = n - 1;
  var result = 0;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    if (track.times[mid] <= time) {
      result = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  if (track.times[result] == time) {
    return (
      translation: <double>[
        track.translations[result * 3],
        track.translations[result * 3 + 1],
        track.translations[result * 3 + 2],
      ],
      rotation: quatNormalize(<double>[
        track.rotations[result * 4],
        track.rotations[result * 4 + 1],
        track.rotations[result * 4 + 2],
        track.rotations[result * 4 + 3],
      ]),
    );
  }
  final next = result + 1;
  final span = track.times[next] - track.times[result];
  final u = (time - track.times[result]) / span;
  final q0 = <double>[
    track.rotations[result * 4],
    track.rotations[result * 4 + 1],
    track.rotations[result * 4 + 2],
    track.rotations[result * 4 + 3],
  ];
  final q1 = <double>[
    track.rotations[next * 4],
    track.rotations[next * 4 + 1],
    track.rotations[next * 4 + 2],
    track.rotations[next * 4 + 3],
  ];
  return (
    translation: <double>[
      for (var c = 0; c < 3; c++)
        track.translations[result * 3 + c] +
            (track.translations[next * 3 + c] -
                    track.translations[result * 3 + c]) *
                u,
    ],
    rotation: List<double>.from(quatSlerp(q0, q1, u)),
  );
}

/// Applies a rigid transform `(translation, rotation)` to a point.
List<double> applyRigid(
  List<double> translation,
  List<double> rotation,
  List<double> point,
) {
  final rotated = quatRotateVector(rotation, point);
  return <double>[
    translation[0] + rotated[0],
    translation[1] + rotated[1],
    translation[2] + rotated[2],
  ];
}

/// Composes two rigid transforms `a * b`.
({List<double> translation, List<double> rotation}) composeRigidTransforms(
  List<double> ta,
  List<double> ra,
  List<double> tb,
  List<double> rb,
) {
  final rotated = quatRotateVector(ra, tb);
  return (
    translation: <double>[
      ta[0] + rotated[0],
      ta[1] + rotated[1],
      ta[2] + rotated[2],
    ],
    rotation: List<double>.from(quatNormalize(quatMultiply(ra, rb))),
  );
}

/// Shortest-arc angle in degrees between two quaternions.
double angleDegrees(List<double> a, List<double> b) {
  final an = quatNormalize(a);
  final bn = quatNormalize(b);
  var dot = an[0] * bn[0] + an[1] * bn[1] + an[2] * bn[2] + an[3] * bn[3];
  if (dot < 0) dot = -dot;
  if (dot > 1) dot = 1;
  return 2 * math.acos(dot) * 180 / math.pi;
}

double vec3Distance(List<double> a, List<double> b) {
  final dx = a[0] - b[0];
  final dy = a[1] - b[1];
  final dz = a[2] - b[2];
  return math.sqrt(dx * dx + dy * dy + dz * dz);
}

List<double> jointWorldPosition(PoseBuffer component, int joint) {
  return <double>[
    component.translations[joint * 3],
    component.translations[joint * 3 + 1],
    component.translations[joint * 3 + 2],
  ];
}

List<double> jointWorldRotation(PoseBuffer component, int joint) {
  return quatNormalize(<double>[
    component.rotations[joint * 4],
    component.rotations[joint * 4 + 1],
    component.rotations[joint * 4 + 2],
    component.rotations[joint * 4 + 3],
  ]);
}
