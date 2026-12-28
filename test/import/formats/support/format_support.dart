/// Shared test helpers for SL-011 format importer tests.
///
/// Independent interpolation/FK oracles live here (tests only), along with
/// fixture loaders and a small bridge from canonical [SourceAsset] data into
/// the production runtime sampler so evaluation assertions exercise real
/// production code.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

const String formatsSeedDir = 'test/import/formats';

File fixtureFile(String name) => File('$formatsSeedDir/fixtures/$name');

Uint8List fixtureBytes(String name) => fixtureFile(name).readAsBytesSync();

String fixtureText(String name) => fixtureFile(name).readAsStringSync();

// ---------------------------------------------------------------------------
// Independent vector/quaternion math (tests only; no production math imports).
// ---------------------------------------------------------------------------

List<double> quatIdentity() => <double>[0, 0, 0, 1];

List<double> quatMul(List<double> a, List<double> b) {
  final ax = a[0], ay = a[1], az = a[2], aw = a[3];
  final bx = b[0], by = b[1], bz = b[2], bw = b[3];
  return <double>[
    aw * bx + ax * bw + ay * bz - az * by,
    aw * by - ax * bz + ay * bw + az * bx,
    aw * bz + ax * by - ay * bx + az * bw,
    aw * bw - ax * bx - ay * by - az * bz,
  ];
}

List<double> quatConj(List<double> q) => <double>[-q[0], -q[1], -q[2], q[3]];

List<double> quatNormalize(List<double> q) {
  final length = math.sqrt(
    q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3],
  );
  if (length == 0) return quatIdentity();
  return <double>[q[0] / length, q[1] / length, q[2] / length, q[3] / length];
}

List<double> quatAxisAngle(String axis, double radians) {
  final half = radians * 0.5;
  final s = math.sin(half);
  final c = math.cos(half);
  return switch (axis) {
    'X' => <double>[s, 0, 0, c],
    'Y' => <double>[0, s, 0, c],
    'Z' => <double>[0, 0, s, c],
    _ => throw ArgumentError.value(axis, 'axis'),
  };
}

List<double> quatFromEulerOrder(String order, Map<String, double> radians) {
  var q = quatIdentity();
  for (final axis in order.split('')) {
    q = quatMul(q, quatAxisAngle(axis, radians[axis]!));
  }
  return quatNormalize(q);
}

List<double> quatRotateVector(List<double> q, List<double> v) {
  final p = <double>[v[0], v[1], v[2], 0];
  final rotated = quatMul(quatMul(q, p), quatConj(q));
  return <double>[rotated[0], rotated[1], rotated[2]];
}

double quatDot(List<double> a, List<double> b) =>
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];

/// Shortest-arc angular difference in radians.
double quatAngle(List<double> a, List<double> b) {
  final dot = quatDot(quatNormalize(a), quatNormalize(b)).abs().clamp(0.0, 1.0);
  return 2 * math.acos(dot);
}

List<double> quatSlerp(List<double> a, List<double> b, double u) {
  var dot = quatDot(a, b);
  var target = b;
  if (dot < 0) {
    dot = -dot;
    target = <double>[-b[0], -b[1], -b[2], -b[3]];
  }
  if (dot > 0.9995) {
    return quatNormalize(<double>[
      a[0] + (target[0] - a[0]) * u,
      a[1] + (target[1] - a[1]) * u,
      a[2] + (target[2] - a[2]) * u,
      a[3] + (target[3] - a[3]) * u,
    ]);
  }
  final theta = math.acos(dot.clamp(-1.0, 1.0));
  final sinTheta = math.sin(theta);
  final w0 = math.sin((1 - u) * theta) / sinTheta;
  final w1 = math.sin(u * theta) / sinTheta;
  return quatNormalize(<double>[
    a[0] * w0 + target[0] * w1,
    a[1] * w0 + target[1] * w1,
    a[2] * w0 + target[2] * w1,
    a[3] * w0 + target[3] * w1,
  ]);
}

// ---------------------------------------------------------------------------
// Independent SourceTrack evaluator.
// ---------------------------------------------------------------------------

List<double> _keyValue(SourceTrack track, int key) {
  final components = track.channel == MotionChannel.rotation ? 4 : 3;
  final cubic = track.interpolation == MotionInterpolation.cubicSpline;
  final stride = cubic ? components * 3 : components;
  final offset = key * stride + (cubic ? components : 0);
  return track.values.sublist(offset, offset + components);
}

List<double> _tangent(SourceTrack track, int key, {required bool incoming}) {
  final components = track.channel == MotionChannel.rotation ? 4 : 3;
  final stride = components * 3;
  final offset = key * stride + (incoming ? 0 : components * 2);
  return track.values.sublist(offset, offset + components);
}

List<double> evaluateSourceTrack(SourceTrack track, double time) {
  final keys = track.times.length;
  final components = track.channel == MotionChannel.rotation ? 4 : 3;
  if (keys == 1) return _keyValue(track, 0);
  if (time <= track.times.first) return _keyValue(track, 0);
  if (time >= track.times.last) return _keyValue(track, keys - 1);
  var index = 0;
  while (index < keys - 2 && time >= track.times[index + 1]) {
    index++;
  }
  final t0 = track.times[index];
  final t1 = track.times[index + 1];
  final dt = t1 - t0;
  final u = (time - t0) / dt;
  final v0 = _keyValue(track, index);
  final v1 = _keyValue(track, index + 1);
  switch (track.interpolation) {
    case MotionInterpolation.constant:
    case MotionInterpolation.step:
      return v0;
    case MotionInterpolation.linear:
      if (track.channel == MotionChannel.rotation) {
        return quatSlerp(v0, v1, u);
      }
      return <double>[
        for (var c = 0; c < components; c++) v0[c] + (v1[c] - v0[c]) * u,
      ];
    case MotionInterpolation.cubicSpline:
      final out0 = _tangent(track, index, incoming: false);
      final in1 = _tangent(track, index + 1, incoming: true);
      final u2 = u * u;
      final u3 = u2 * u;
      final h00 = 2 * u3 - 3 * u2 + 1;
      final h10 = u3 - 2 * u2 + u;
      final h01 = -2 * u3 + 3 * u2;
      final h11 = u3 - u2;
      final result = <double>[
        for (var c = 0; c < components; c++)
          h00 * v0[c] + h10 * dt * out0[c] + h01 * v1[c] + h11 * dt * in1[c],
      ];
      return track.channel == MotionChannel.rotation
          ? quatNormalize(result)
          : result;
  }
}

// ---------------------------------------------------------------------------
// Independent FK helpers over the canonical source skeleton and runtime poses.
// ---------------------------------------------------------------------------

typedef WorldJoint = ({List<double> position, List<double> rotation});

Map<String, WorldJoint> worldFromLocalPose(
  SourceSkeleton skeleton,
  Map<String, ({List<double> translation, List<double> rotation})> local,
) {
  final world = <String, WorldJoint>{};
  for (final joint in skeleton.joints) {
    final pose =
        local[joint.id] ??
        (
          translation: List<double>.of(joint.restTranslation),
          rotation: List<double>.of(joint.restRotation),
        );
    final parentWorld = joint.parentId == null ? null : world[joint.parentId!];
    if (parentWorld == null) {
      world[joint.id] = (
        position: List<double>.of(pose.translation),
        rotation: quatNormalize(pose.rotation),
      );
    } else {
      final offset = quatRotateVector(parentWorld.rotation, pose.translation);
      world[joint.id] = (
        position: <double>[
          parentWorld.position[0] + offset[0],
          parentWorld.position[1] + offset[1],
          parentWorld.position[2] + offset[2],
        ],
        rotation: quatNormalize(quatMul(parentWorld.rotation, pose.rotation)),
      );
    }
  }
  return world;
}

Map<String, WorldJoint> worldFromSourceTracks(
  SourceSkeleton skeleton,
  List<SourceTrack> tracks,
  double time,
) {
  final local = <String, ({List<double> translation, List<double> rotation})>{};
  final byJoint = <String, Map<MotionChannel, List<double>>>{};
  for (final track in tracks) {
    byJoint.putIfAbsent(
      track.jointId,
      () => <MotionChannel, List<double>>{},
    )[track.channel] = evaluateSourceTrack(
      track,
      time,
    );
  }
  for (final joint in skeleton.joints) {
    final values = byJoint[joint.id];
    local[joint.id] = (
      translation:
          values?[MotionChannel.translation] ??
          List<double>.of(joint.restTranslation),
      rotation:
          values?[MotionChannel.rotation] ??
          List<double>.of(joint.restRotation),
    );
  }
  return worldFromLocalPose(skeleton, local);
}

// ---------------------------------------------------------------------------
// Production runtime bridge (SourceSkeleton -> SkeletonDefinition ->
// MotionClip -> ClipSampler -> PoseBuffer).
// ---------------------------------------------------------------------------

SkeletonDefinition skeletonDefinitionFromSource(SourceSkeleton source) {
  return SkeletonDefinition.build(
    joints: <SkeletonJointInput>[
      for (final joint in source.joints)
        SkeletonJointInput(
          id: joint.id,
          name: joint.name,
          path: joint.path,
          parentId: joint.parentId,
          restTranslation: joint.restTranslation,
          restRotation: joint.restRotation,
          restScale: joint.restScale,
          tags: joint.tags,
        ),
    ],
    skinPalettes: <SkinPaletteInput>[
      for (final skin in source.skins)
        SkinPaletteInput(
          name: skin.name,
          jointIds: skin.jointIds,
          inverseBindMatrices: skin.inverseBindMatrices,
        ),
    ],
  );
}

MotionClip buildMotionClip(
  SourceTake take,
  SourceSkeleton source,
  SkeletonDefinition definition,
) {
  final tracks =
      <MotionTrack>[
        for (final track in take.tracks)
          MotionTrack(
            jointIndex: definition.indexOfId(track.jointId)!,
            channel: track.channel,
            interpolation: track.interpolation,
            times: Float64List.fromList(track.times),
            values: Float64List.fromList(track.values),
          ),
      ]..sort((a, b) {
        final byJoint = a.jointIndex.compareTo(b.jointIndex);
        if (byJoint != 0) return byJoint;
        return a.channel.index.compareTo(b.channel.index);
      });
  return MotionClip(
    id: take.id,
    skeletonFingerprint: definition.fingerprint,
    duration: take.duration,
    tracks: tracks,
  );
}

PoseBuffer sampleProductionClip(
  MotionClip clip,
  SkeletonDefinition definition,
  double time,
) {
  final sampler = ClipSampler(clip, skeleton: definition);
  final buffer = PoseBuffer(definition);
  sampler.sampleAt(buffer, time);
  return buffer;
}

Map<String, WorldJoint> worldFromPoseBuffer(
  PoseBuffer buffer,
  SkeletonDefinition definition,
) {
  final world = <String, WorldJoint>{};
  final scales = <String, List<double>>{};
  for (final joint in definition.joints) {
    final i = joint.index;
    final localTranslation = <double>[
      buffer.translations[i * 3],
      buffer.translations[i * 3 + 1],
      buffer.translations[i * 3 + 2],
    ];
    final localRotation = <double>[
      buffer.rotations[i * 4],
      buffer.rotations[i * 4 + 1],
      buffer.rotations[i * 4 + 2],
      buffer.rotations[i * 4 + 3],
    ];
    final localScale = <double>[
      buffer.scales[i * 3],
      buffer.scales[i * 3 + 1],
      buffer.scales[i * 3 + 2],
    ];
    if (joint.parent < 0) {
      world[joint.id] = (
        position: localTranslation,
        rotation: quatNormalize(localRotation),
      );
      scales[joint.id] = localScale;
    } else {
      final parent = definition.joints[joint.parent];
      final parentWorld = world[parent.id]!;
      final parentScale = scales[parent.id]!;
      final scaledTranslation = <double>[
        localTranslation[0] * parentScale[0],
        localTranslation[1] * parentScale[1],
        localTranslation[2] * parentScale[2],
      ];
      final offset = quatRotateVector(parentWorld.rotation, scaledTranslation);
      world[joint.id] = (
        position: <double>[
          parentWorld.position[0] + offset[0],
          parentWorld.position[1] + offset[1],
          parentWorld.position[2] + offset[2],
        ],
        rotation: quatNormalize(quatMul(parentWorld.rotation, localRotation)),
      );
      scales[joint.id] = <double>[
        parentScale[0] * localScale[0],
        parentScale[1] * localScale[1],
        parentScale[2] * localScale[2],
      ];
    }
  }
  return world;
}

void expectCloseList(
  List<double> actual,
  List<double> expected,
  double tolerance, {
  String reason = '',
}) {
  if (actual.length != expected.length) {
    throw StateError(
      'Length mismatch${reason.isEmpty ? '' : ' ($reason)'}: '
      'expected ${expected.length}, got ${actual.length}',
    );
  }
  for (var i = 0; i < actual.length; i++) {
    if (!actual[i].isFinite) {
      throw StateError(
        'Non-finite value at $i${reason.isEmpty ? '' : ' ($reason)'}',
      );
    }
    if ((actual[i] - expected[i]).abs() > tolerance) {
      throw StateError(
        'Component $i mismatch${reason.isEmpty ? '' : ' ($reason)'}: '
        'expected ${expected[i]}, got ${actual[i]} '
        '(delta ${(actual[i] - expected[i]).abs()})',
      );
    }
  }
}
