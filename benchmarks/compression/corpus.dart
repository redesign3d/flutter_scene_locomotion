/// SL-015 authored reference corpus for motion compression and decoding.
///
/// All data is deterministic, synthetic and originally authored for this
/// repository (CC0 / redistributable). No external captures or network assets
/// are used. The corpus exercises:
///
/// * `redundant_linear` — collinear translation/rotation ramps, constant
///   rest channels, a non-rest constant channel and an end-effector offset.
/// * `high_frequency` — dense 120 Hz oscillating rotation/translation tracks
///   (8–12 Hz) on arms, wrist, feet, spine, head and a 1.8 m lever arm.
/// * `walk_loop` — looping 30 Hz gait with loop endpoints, local extrema,
///   markers, contact windows, root track and wrist/foot/head/long-lever
///   motion.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_math.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

/// Builds the reference humanoid rig with wrists, feet, head and a 1.8 m
/// lever arm (`lever_tip` is tagged as an effector).
SkeletonDefinition buildCompressionSkeleton() {
  SkeletonJointInput joint(
    String id,
    String? parentId,
    List<double> translation, {
    List<String> tags = const <String>[],
  }) {
    final path = parentId == null ? id : '$parentId/$id';
    return SkeletonJointInput(
      id: id,
      name: id,
      path: path,
      parentId: parentId,
      restTranslation: translation,
      restRotation: const <double>[0, 0, 0, 1],
      restScale: const <double>[1, 1, 1],
      tags: tags,
    );
  }

  return SkeletonDefinition.build(
    joints: <SkeletonJointInput>[
      joint(
        'hips',
        null,
        const <double>[0, 1, 0],
        tags: const <String>['root'],
      ),
      joint('spine', 'hips', const <double>[0, 0.15, 0]),
      joint('chest', 'spine', const <double>[0, 0.2, 0]),
      joint('neck', 'chest', const <double>[0, 0.1, 0]),
      joint('head', 'neck', const <double>[0, 0.12, 0]),
      joint('shoulder_l', 'chest', const <double>[0.18, 0.08, 0]),
      joint('upper_arm_l', 'shoulder_l', const <double>[0.12, 0, 0]),
      joint('forearm_l', 'upper_arm_l', const <double>[0.28, 0, 0]),
      joint('wrist_l', 'forearm_l', const <double>[0.26, 0, 0]),
      joint('shoulder_r', 'chest', const <double>[-0.18, 0.08, 0]),
      joint('upper_arm_r', 'shoulder_r', const <double>[-0.12, 0, 0]),
      joint('forearm_r', 'upper_arm_r', const <double>[-0.28, 0, 0]),
      joint('wrist_r', 'forearm_r', const <double>[-0.26, 0, 0]),
      joint('thigh_l', 'hips', const <double>[0.1, -0.05, 0]),
      joint('shin_l', 'thigh_l', const <double>[0, -0.42, 0]),
      joint('ankle_l', 'shin_l', const <double>[0, -0.42, 0]),
      joint('foot_l', 'ankle_l', const <double>[0, -0.06, 0.15]),
      joint('thigh_r', 'hips', const <double>[-0.1, -0.05, 0]),
      joint('shin_r', 'thigh_r', const <double>[0, -0.42, 0]),
      joint('ankle_r', 'shin_r', const <double>[0, -0.42, 0]),
      joint('foot_r', 'ankle_r', const <double>[0, -0.06, 0.15]),
      joint('lever_base', 'chest', const <double>[0.3, 0.25, 0]),
      joint('lever_mid', 'lever_base', const <double>[0.9, 0, 0]),
      joint(
        'lever_tip',
        'lever_mid',
        const <double>[0.9, 0, 0],
        tags: const <String>['effector', 'long_lever'],
      ),
    ],
  );
}

Float64List _times(int count, int samplesPerSecond, double duration) {
  final out = Float64List(count);
  for (var i = 0; i < count; i++) {
    out[i] = i / samplesPerSecond;
  }
  if (count > 0) out[count - 1] = duration;
  return out;
}

List<double> _axisQuat(double ax, double ay, double az, double radians) {
  final length = math.sqrt(ax * ax + ay * ay + az * az);
  return quatFromAxisAngle(<double>[
    ax / length,
    ay / length,
    az / length,
  ], radians);
}

MotionTrack _translationTrack(
  SkeletonDefinition skeleton,
  String jointId,
  Float64List times,
  List<double> Function(double time) valueAt, {
  bool forceLoopEndpoints = false,
}) {
  final values = Float64List(times.length * 3);
  for (var i = 0; i < times.length; i++) {
    final value = valueAt(times[i]);
    values.setRange(i * 3, i * 3 + 3, value);
  }
  if (forceLoopEndpoints && times.length > 1) {
    values.setRange((times.length - 1) * 3, times.length * 3, values, 0);
  }
  return MotionTrack(
    jointIndex: skeleton.indexOfId(jointId)!,
    channel: MotionChannel.translation,
    interpolation: MotionInterpolation.linear,
    times: times,
    values: values,
  );
}

MotionTrack _rotationTrack(
  SkeletonDefinition skeleton,
  String jointId,
  Float64List times,
  List<double> Function(double time) quatAt, {
  bool forceLoopEndpoints = false,
}) {
  final values = Float64List(times.length * 4);
  for (var i = 0; i < times.length; i++) {
    final q = quatAt(times[i]);
    values.setRange(i * 4, i * 4 + 4, q);
  }
  if (forceLoopEndpoints && times.length > 1) {
    values.setRange((times.length - 1) * 4, times.length * 4, values, 0);
  }
  return MotionTrack(
    jointIndex: skeleton.indexOfId(jointId)!,
    channel: MotionChannel.rotation,
    interpolation: MotionInterpolation.linear,
    times: times,
    values: values,
  );
}

MotionTrack _scaleTrack(
  SkeletonDefinition skeleton,
  String jointId,
  Float64List times,
  List<double> value,
) {
  final values = Float64List(times.length * 3);
  for (var i = 0; i < times.length; i++) {
    values.setRange(i * 3, i * 3 + 3, value);
  }
  return MotionTrack(
    jointIndex: skeleton.indexOfId(jointId)!,
    channel: MotionChannel.scale,
    interpolation: MotionInterpolation.linear,
    times: times,
    values: values,
  );
}

MotionTrack _animatedScaleTrack(
  SkeletonDefinition skeleton,
  String jointId,
  Float64List times,
  List<double> Function(double time) valueAt, {
  bool forceLoopEndpoints = false,
}) {
  final values = Float64List(times.length * 3);
  for (var i = 0; i < times.length; i++) {
    values.setRange(i * 3, i * 3 + 3, valueAt(times[i]));
  }
  if (forceLoopEndpoints && times.length > 1) {
    values.setRange((times.length - 1) * 3, times.length * 3, values, 0);
  }
  return MotionTrack(
    jointIndex: skeleton.indexOfId(jointId)!,
    channel: MotionChannel.scale,
    interpolation: MotionInterpolation.linear,
    times: times,
    values: values,
  );
}

List<MotionTrack> _sorted(List<MotionTrack> tracks) {
  tracks.sort((a, b) {
    final joint = a.jointIndex.compareTo(b.jointIndex);
    return joint != 0 ? joint : a.channel.index.compareTo(b.channel.index);
  });
  return tracks;
}

/// Collinear ramps at 30 Hz plus constant channels. Interior keys are exactly
/// redundant for linear/slerp reconstruction.
MotionClip buildRedundantLinearClip(SkeletonDefinition skeleton) {
  const duration = 2.0;
  const fps = 30;
  final times = _times(61, fps, duration);
  final tracks = <MotionTrack>[
    _translationTrack(skeleton, 'hips', times, (time) {
      final u = time / duration;
      return <double>[1.77 * u, 1.0, -0.2 * u];
    }),
    _rotationTrack(skeleton, 'spine', times, (time) {
      return _axisQuat(0, 1, 0, 0.6 * (time / duration));
    }),
    _rotationTrack(skeleton, 'forearm_l', times, (time) {
      return _axisQuat(0, 0, 1, 0.9 * (time / duration));
    }),
    _rotationTrack(skeleton, 'thigh_l', times, (time) {
      return _axisQuat(1, 0, 0, -0.7 * (time / duration));
    }),
    _rotationTrack(skeleton, 'neck', times, (time) {
      return const <double>[0, 0, 0, 1];
    }),
    _scaleTrack(skeleton, 'chest', times, const <double>[1, 1, 1]),
    _translationTrack(
      skeleton,
      'foot_l',
      times,
      (time) => const <double>[0.005, -0.06, 0.15],
    ),
  ];
  return MotionClip(
    id: 'redundant_linear',
    skeletonFingerprint: skeleton.fingerprint,
    duration: duration,
    tracks: _sorted(tracks),
    metadata: const <String, Object?>{
      'fixture': 'SL-015 authored reference corpus',
      'profileTarget': 'redundant linear tracks',
    },
  );
}

/// Dense 120 Hz oscillating tracks (8–12 Hz) including wrist, feet, head and a
/// 1.8 m lever arm.
MotionClip buildHighFrequencyClip(SkeletonDefinition skeleton) {
  const duration = 2.0;
  const fps = 120;
  final times = _times(241, fps, duration);
  double wave(double time, double hz, [double phase = 0]) =>
      math.sin(2 * math.pi * hz * time + phase);

  final tracks = <MotionTrack>[
    _translationTrack(skeleton, 'hips', times, (time) {
      return <double>[0.02 * wave(time, 11), 1.0 + 0.05 * wave(time, 9), 0];
    }),
    _rotationTrack(skeleton, 'spine', times, (time) {
      return _axisQuat(1, 0, 0, 0.2 * wave(time, 8));
    }),
    _rotationTrack(skeleton, 'head', times, (time) {
      return _axisQuat(0, 1, 0, 0.15 * wave(time, 9));
    }),
    _rotationTrack(skeleton, 'shoulder_l', times, (time) {
      return _axisQuat(1, 0, 0, 0.35 * wave(time, 8, 0.3));
    }),
    _rotationTrack(skeleton, 'upper_arm_l', times, (time) {
      return _axisQuat(1, 0, 0, 0.3 * wave(time, 8, 0.6));
    }),
    _rotationTrack(skeleton, 'forearm_l', times, (time) {
      return _axisQuat(0, 0, 1, 0.3 * wave(time, 10));
    }),
    _rotationTrack(skeleton, 'wrist_l', times, (time) {
      return _axisQuat(0, 0, 1, 0.25 * wave(time, 12));
    }),
    _rotationTrack(skeleton, 'thigh_l', times, (time) {
      return _axisQuat(1, 0, 0, 0.3 * wave(time, 6));
    }),
    _rotationTrack(skeleton, 'foot_l', times, (time) {
      return _axisQuat(1, 0, 0, 0.2 * wave(time, 6, 0.4));
    }),
    _rotationTrack(skeleton, 'lever_base', times, (time) {
      return _axisQuat(0, 1, 0, 0.2 * wave(time, 8));
    }),
    _rotationTrack(skeleton, 'lever_mid', times, (time) {
      return _axisQuat(0, 1, 0, 0.25 * wave(time, 8, 0.5));
    }),
    _rotationTrack(skeleton, 'lever_tip', times, (time) {
      return _axisQuat(0, 0, 1, 0.25 * wave(time, 8, 1.0));
    }),
  ];
  return MotionClip(
    id: 'high_frequency',
    skeletonFingerprint: skeleton.fingerprint,
    duration: duration,
    tracks: _sorted(tracks),
    metadata: const <String, Object?>{
      'fixture': 'SL-015 authored reference corpus',
      'profileTarget': 'high-frequency dense tracks',
    },
  );
}

/// Looping 30 Hz gait with loop endpoints, local extrema, markers, contact
/// windows, root track and wrist/foot/head/long-lever motion.
MotionClip buildWalkLoopClip(SkeletonDefinition skeleton) {
  const duration = 2.0;
  const fps = 30;
  final times = _times(61, fps, duration);
  double cycle(double time, [double phase = 0]) =>
      math.sin(2 * math.pi * time / duration + phase);
  double doubleCycle(double time, [double phase = 0]) =>
      math.sin(4 * math.pi * time / duration + phase);

  List<double> identity(double time) => const <double>[0, 0, 0, 1];

  MotionTrack loopRotation(
    String jointId,
    List<double> axis,
    double amplitude, {
    bool twice = false,
    double phase = 0,
  }) {
    return _rotationTrack(
      skeleton,
      jointId,
      times,
      (time) => _axisQuat(
        axis[0],
        axis[1],
        axis[2],
        amplitude * (twice ? doubleCycle(time, phase) : cycle(time, phase)),
      ),
      forceLoopEndpoints: true,
    );
  }

  final tracks = <MotionTrack>[
    _translationTrack(skeleton, 'hips', times, (time) {
      return <double>[0.02 * doubleCycle(time), 1.0 + 0.03 * cycle(time), 0];
    }, forceLoopEndpoints: true),
    loopRotation('hips', const <double>[0, 1, 0], 0.15),
    loopRotation('spine', const <double>[1, 0, 0], 0.08),
    loopRotation('chest', const <double>[0, 0, 1], 0.06),
    _rotationTrack(skeleton, 'neck', times, identity, forceLoopEndpoints: true),
    _scaleTrack(skeleton, 'chest', times, const <double>[1, 1, 1]),
    loopRotation('head', const <double>[0, 1, 0], 0.1, twice: true),
    loopRotation('shoulder_l', const <double>[1, 0, 0], 0.12),
    loopRotation('upper_arm_l', const <double>[1, 0, 0], 0.35),
    loopRotation(
      'forearm_l',
      const <double>[1, 0, 0],
      0.25,
      phase: 1.5707963267948966,
    ),
    loopRotation('wrist_l', const <double>[0, 0, 1], 0.2, twice: true),
    loopRotation('shoulder_r', const <double>[1, 0, 0], -0.12),
    loopRotation('upper_arm_r', const <double>[1, 0, 0], -0.35),
    loopRotation(
      'forearm_r',
      const <double>[1, 0, 0],
      -0.25,
      phase: 1.5707963267948966,
    ),
    loopRotation('wrist_r', const <double>[0, 0, 1], -0.2, twice: true),
    loopRotation('thigh_l', const <double>[1, 0, 0], 0.45),
    loopRotation(
      'shin_l',
      const <double>[1, 0, 0],
      0.25,
      phase: 1.5707963267948966,
    ),
    loopRotation('ankle_l', const <double>[1, 0, 0], 0.15, phase: 0.4),
    loopRotation('foot_l', const <double>[1, 0, 0], 0.1, phase: 0.8),
    _translationTrack(
      skeleton,
      'foot_l',
      times,
      (time) => const <double>[0.005, -0.06, 0.15],
    ),
    loopRotation('thigh_r', const <double>[1, 0, 0], -0.45),
    loopRotation(
      'shin_r',
      const <double>[1, 0, 0],
      -0.25,
      phase: 1.5707963267948966,
    ),
    loopRotation('ankle_r', const <double>[1, 0, 0], -0.15, phase: 0.4),
    loopRotation('foot_r', const <double>[1, 0, 0], -0.1, phase: 0.8),
    loopRotation('lever_base', const <double>[0, 1, 0], 0.2),
    loopRotation(
      'lever_mid',
      const <double>[0, 1, 0],
      0.25,
      phase: 1.0471975511965976,
    ),
    loopRotation('lever_tip', const <double>[0, 0, 1], 0.2, twice: true),
  ];

  return MotionClip(
    id: 'walk_loop',
    skeletonFingerprint: skeleton.fingerprint,
    duration: duration,
    tracks: _sorted(tracks),
    markers: const <MotionMarker>[
      MotionMarker(
        id: 'foot_l_touchdown',
        time: 0.0,
        bone: 'foot_l',
        side: 'left',
        confidence: 0.95,
        metadata: <String, Object?>{'source': 'authored'},
      ),
      MotionMarker(
        id: 'foot_r_touchdown',
        time: 1.0,
        bone: 'foot_r',
        side: 'right',
        confidence: 0.9,
        metadata: <String, Object?>{'source': 'authored'},
      ),
      MotionMarker(
        id: 'foot_l_touchdown_end',
        time: 2.0,
        bone: 'foot_l',
        side: 'left',
        confidence: 0.95,
        metadata: <String, Object?>{'source': 'authored'},
      ),
    ],
    contactWindows: const <ContactWindow>[
      ContactWindow(
        id: 'left_stance',
        side: 'left',
        startTime: 0.0,
        endTime: 0.6,
        loaded: true,
      ),
      ContactWindow(
        id: 'right_stance',
        side: 'right',
        startTime: 1.0,
        endTime: 1.6,
        loaded: true,
      ),
    ],
    rootTrack: RootMotionTrack(
      jointIndex: skeleton.indexOfId('hips')!,
      times: Float64List.fromList(const <double>[0, 0.5, 1, 1.5, 2]),
      translations: Float64List.fromList(const <double>[
        0, 0, 0, //
        0, 0, -0.4425, //
        0, 0, -0.885, //
        0, 0, -1.3275, //
        0, 0, -1.77, //
      ]),
      rotations: Float64List.fromList(const <double>[
        0, 0, 0, 1, //
        0, 0, 0, 1, //
        0, 0, 0, 1, //
        0, 0, 0, 1, //
        0, 0, 0, 1, //
      ]),
    ),
    metadata: const <String, Object?>{
      'fixture': 'SL-015 authored reference corpus',
      'profileTarget': 'looping locomotion, markers, contacts, root track',
      'loop': true,
    },
  );
}

/// Non-constant interior-key scale tracks for quantization evidence: chest
/// nonuniform scale plus uniform head/foot/thigh scale, all looping at 30 Hz.
/// Quantized storage must keep measured scale error nonzero and within 0.001,
/// and escalate precision when a tighter scale budget is requested.
MotionClip buildScaleMotionClip(SkeletonDefinition skeleton) {
  const duration = 2.0;
  final times = _times(61, 30, duration);
  double wave(double time, [double phase = 0]) =>
      math.sin(math.pi * time + phase);
  final tracks = <MotionTrack>[
    _animatedScaleTrack(
      skeleton,
      'chest',
      times,
      (time) => <double>[
        1.0 + 0.04 * wave(time),
        1.0 + 0.03 * wave(time, 0.7),
        1.0 + 0.02 * wave(time, 1.4),
      ],
      forceLoopEndpoints: true,
    ),
    _animatedScaleTrack(skeleton, 'head', times, (time) {
      final value = 1.0 + 0.05 * wave(time, 0.25);
      return <double>[value, value, value];
    }, forceLoopEndpoints: true),
    _animatedScaleTrack(skeleton, 'thigh_l', times, (time) {
      final value = 1.0 + 0.03 * wave(time, 1.1);
      return <double>[value, value, value];
    }, forceLoopEndpoints: true),
    _animatedScaleTrack(skeleton, 'foot_l', times, (time) {
      final value = 1.0 + 0.02 * wave(time, 0.9);
      return <double>[value, value, value];
    }, forceLoopEndpoints: true),
  ];
  return MotionClip(
    id: 'scale_motion',
    skeletonFingerprint: skeleton.fingerprint,
    duration: duration,
    tracks: _sorted(tracks),
    markers: const <MotionMarker>[
      MotionMarker(
        id: 'scale_peak',
        time: 0.5,
        bone: 'chest',
        confidence: 0.9,
        metadata: <String, Object?>{'source': 'authored'},
      ),
      MotionMarker(
        id: 'scale_loop',
        time: 2.0,
        bone: 'chest',
        confidence: 0.9,
        metadata: <String, Object?>{'source': 'authored'},
      ),
    ],
    metadata: const <String, Object?>{
      'fixture': 'SL-015 authored reference corpus',
      'profileTarget': 'non-constant interior-key scale tracks',
      'loop': true,
    },
  );
}

/// The reference corpus used by SL-015 tests and the compression benchmark.
List<MotionClip> buildCompressionCorpus(SkeletonDefinition skeleton) {
  return <MotionClip>[
    buildRedundantLinearClip(skeleton),
    buildHighFrequencyClip(skeleton),
    buildWalkLoopClip(skeleton),
    buildScaleMotionClip(skeleton),
  ];
}
