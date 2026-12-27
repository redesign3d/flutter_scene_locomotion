/// Shared rigid-transform and joint lookup helpers for root motion extraction,
/// trimming and loop seam repair.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../animation/pose_math.dart';
import '../skeleton/skeleton_definition.dart';

/// Resolves [reference] against runtime joint id, full path, or a unique
/// display name. Returns `null` when no unique joint matches.
int? lookupJointReference(SkeletonDefinition skeleton, String reference) {
  final byId = skeleton.indexOfId(reference);
  if (byId != null) return byId;
  final byPath = skeleton.indexOfPath(reference);
  if (byPath != null) return byPath;
  final byName = skeleton.indexesOfName(reference);
  if (byName.length == 1) return byName.single;
  return null;
}

/// Heading yaw in radians for runtime basis `+Y` up, `-Z` forward, `+X` right.
///
/// Heading increases from `-Z` toward `+X`; the corresponding right-handed
/// quaternion is a rotation about `+Y` by `-yaw`. A rotation with no usable
/// horizontal forward axis falls back to the local right axis and finally `0`.
double headingYaw(List<double> rotation) {
  final forward = quatRotateVector(rotation, const <double>[0, 0, -1]);
  final horizontal = math.sqrt(
    forward[0] * forward[0] + forward[2] * forward[2],
  );
  if (horizontal > 1e-9) {
    return math.atan2(forward[0], -forward[2]);
  }
  final right = quatRotateVector(rotation, const <double>[1, 0, 0]);
  final rightHorizontal = math.sqrt(right[0] * right[0] + right[2] * right[2]);
  if (rightHorizontal > 1e-9) {
    return math.atan2(right[2], right[0]);
  }
  return 0;
}

/// Shortest signed angular difference from [from] to [to] in `(-pi, pi]`.
double shortestAngleDelta(double from, double to) {
  final delta = to - from;
  return math.atan2(math.sin(delta), math.cos(delta));
}

/// Shortest-arc quaternion angle in radians between [a] and [b].
double quaternionAngle(List<double> a, List<double> b) {
  final an = quatNormalize(a);
  final bn = quatNormalize(b);
  var dot = an[0] * bn[0] + an[1] * bn[1] + an[2] * bn[2] + an[3] * bn[3];
  if (dot < 0) dot = -dot;
  if (dot > 1) dot = 1;
  return 2 * math.acos(dot);
}

/// Rigid group composition `(t1, r1) * (t2, r2)`.
///
/// The result applies [r2] inside [r1] and maps local `(t2, r2)` into the
/// outer frame: `t = t1 + r1 * t2`, `r = r1 * r2`.
({Float64List translation, Float64List rotation}) composeRigid(
  List<double> t1,
  List<double> r1,
  List<double> t2,
  List<double> r2,
) {
  final rotated = quatRotateVector(r1, t2);
  final translation = Float64List(3);
  translation[0] = t1[0] + rotated[0];
  translation[1] = t1[1] + rotated[1];
  translation[2] = t1[2] + rotated[2];
  final rotation = Float64List.fromList(quatNormalize(quatMultiply(r1, r2)));
  return (translation: translation, rotation: rotation);
}

/// Rigid group inverse of `(t, r)`.
({Float64List translation, Float64List rotation}) invertRigid(
  List<double> t,
  List<double> r,
) {
  final inverseRotation = Float64List.fromList(quatNormalize(quatConjugate(r)));
  final negative = Float64List.fromList(<double>[-t[0], -t[1], -t[2]]);
  final rotated = quatRotateVector(inverseRotation, negative);
  return (
    translation: Float64List.fromList(rotated),
    rotation: inverseRotation,
  );
}

/// Rotation about `+Y` by `-yaw`, matching [headingYaw].
Float64List yawRotationQuaternion(double yaw) {
  return Float64List.fromList(quatFromAxisAngle(const <double>[0, 1, 0], -yaw));
}

/// Angle of a pure heading quaternion about `+Y` in `(-pi, pi]`.
double yawFromRotationQuaternion(List<double> rotation) {
  return headingYaw(rotation);
}

/// Applies a rigid transform `(t, r)` to a 3-vector [point].
List<double> applyRigidTranslation(
  List<double> t,
  List<double> r,
  List<double> point,
) {
  final rotated = quatRotateVector(r, point);
  return <double>[t[0] + rotated[0], t[1] + rotated[1], t[2] + rotated[2]];
}

/// Applies a rigid rotation [r] to a 3-vector [point].
List<double> rotateVector(List<double> r, List<double> point) {
  return List<double>.from(quatRotateVector(r, point));
}
