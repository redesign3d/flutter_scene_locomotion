import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

/// Two authored recoveries. A supine actor rolls into a sit, a prone one
/// pushes onto hands and knees. Both rise through a deep squat.
MotionClip getUp(SkeletonDefinition rig, bool faceUp) {
  final times = Float64List.fromList([0, .27, .54, .88, 1.22]);
  final tracks = <MotionTrack>[];
  final hips = rig.resolveName('Hips'), rest = rig[hips].restTranslation;
  tracks.add(
    MotionTrack(
      jointIndex: hips,
      channel: MotionChannel.translation,
      interpolation: MotionInterpolation.linear,
      times: times,
      values: Float64List.fromList([
        for (final h in [.12, .21, .42, .65, 1.0]) ...[
          rest[0],
          rest[1] * h,
          rest[2],
        ],
      ]),
    ),
  );
  void rotate(String id, List<double> angles) {
    final i = rig.resolveName(id), q = Rotation.read(rig[i].restRotation);
    tracks.add(
      MotionTrack(
        jointIndex: i,
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: Float64List.fromList([
          for (final a in angles) ...(q * Rotation.axis(V3.right, a)).xyzw,
        ]),
      ),
    );
  }

  rotate(
    'Hips',
    faceUp ? [pi / 2, 1.1, .12, -.32, 0] : [-pi / 2, -1.23, -.88, -.43, 0],
  );
  rotate('Spine', faceUp ? [0, -.52, -.65, -.26, 0] : [0, .4, .25, .18, 0]);
  for (final side in ['Left', 'Right']) {
    rotate(
      '${side}UpperLeg',
      faceUp ? [0, .14, .95, 1.2, 0] : [0, .64, 1.7, 1.3, 0],
    );
    rotate('${side}LowerLeg', [0, -.56, -1.9, -1.44, 0]);
    rotate(
      '${side}UpperArm',
      faceUp ? [0, -.45, .42, .5, 0] : [0, .8, 1, .65, 0],
    );
    rotate('${side}LowerArm', [0, .75, .54, .23, 0]);
  }
  tracks.sort(
    (a, b) => a.jointIndex == b.jointIndex
        ? a.channel.index - b.channel.index
        : a.jointIndex - b.jointIndex,
  );
  return MotionClip(
    id: faceUp ? 'sit-up' : 'push-up',
    skeletonFingerprint: rig.fingerprint,
    duration: times.last,
    tracks: tracks,
  );
}

PhysicalAnimation buildPhysics(SkeletonDefinition rig) {
  int j(String name) => rig.resolveName(name);
  return PhysicalAnimation(
    rig,
    PlanePhysics(),
    pelvis: j('Hips'),
    head: j('Head'),
    left: j('LeftUpperLeg'),
    right: j('RightUpperLeg'),
    // Imported rigs can contain coincident IK and attachment controls. Only
    // anatomical bones form physical links; omitted descendants follow them.
    joints: [
      for (final name in [
        'Hips',
        'Spine',
        'Chest',
        'Head',
        for (final side in ['Left', 'Right'])
          for (final part in [
            'UpperLeg',
            'LowerLeg',
            'Foot',
            'UpperArm',
            'LowerArm',
            'Hand',
          ])
            '$side$part',
      ])
        if (rig.joints.any((joint) => joint.name == name)) j(name),
    ],
    masses: {j('Hips'): 4, j('Chest'): 3},
    radii: {j('Head'): .12, j('Hips'): .11, j('Chest'): .105},
    limits: [
      for (final s in ['Left', 'Right'])
        (
          a: j('${s}UpperLeg'),
          b: j('${s}LowerLeg'),
          c: j('${s}Foot'),
          minAngle: .27,
          maxAngle: pi,
        ),
    ],
    faceUpClip: getUp(rig, true),
    faceDownClip: getUp(rig, false),
  );
}
