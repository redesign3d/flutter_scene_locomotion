import 'dart:math' as math;

import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

/// Independent double-precision reference math for SL-004 tests.
///
/// These helpers intentionally reimplement column-major matrix composition,
/// multiplication and TRS extraction without calling production pose math.

typedef RefTrs = ({
  double tx,
  double ty,
  double tz,
  double qx,
  double qy,
  double qz,
  double qw,
  double sx,
  double sy,
  double sz,
});

List<double> refNormalizeQuat(List<double> q) {
  final len = math.sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
  if (len == 0) return <double>[0, 0, 0, 1];
  return <double>[q[0] / len, q[1] / len, q[2] / len, q[3] / len];
}

/// Independent column-major `T * R * S` composition.
List<double> refComposeTrs(
  double tx,
  double ty,
  double tz,
  List<double> rotation,
  double sx,
  double sy,
  double sz,
) {
  final q = refNormalizeQuat(rotation);
  final x = q[0];
  final y = q[1];
  final z = q[2];
  final w = q[3];
  final r00 = 1 - 2 * (y * y + z * z);
  final r10 = 2 * (x * y + z * w);
  final r20 = 2 * (x * z - y * w);
  final r01 = 2 * (x * y - z * w);
  final r11 = 1 - 2 * (x * x + z * z);
  final r21 = 2 * (y * z + x * w);
  final r02 = 2 * (x * z + y * w);
  final r12 = 2 * (y * z - x * w);
  final r22 = 1 - 2 * (x * x + y * y);
  return <double>[
    r00 * sx, r10 * sx, r20 * sx, 0, //
    r01 * sy, r11 * sy, r21 * sy, 0, //
    r02 * sz, r12 * sz, r22 * sz, 0, //
    tx, ty, tz, 1, //
  ];
}

/// Independent column-major 4x4 product.
List<double> refMatMul(List<double> a, List<double> b) {
  final out = List<double>.filled(16, 0);
  for (var column = 0; column < 4; column++) {
    for (var row = 0; row < 4; row++) {
      var sum = 0.0;
      for (var k = 0; k < 4; k++) {
        sum += a[k * 4 + row] * b[column * 4 + k];
      }
      out[column * 4 + row] = sum;
    }
  }
  return out;
}

List<double> refLocalMatrix(PoseBuffer pose, int joint) {
  return refComposeTrs(
    pose.translations[joint * 3],
    pose.translations[joint * 3 + 1],
    pose.translations[joint * 3 + 2],
    <double>[
      pose.rotations[joint * 4],
      pose.rotations[joint * 4 + 1],
      pose.rotations[joint * 4 + 2],
      pose.rotations[joint * 4 + 3],
    ],
    pose.scales[joint * 3],
    pose.scales[joint * 3 + 1],
    pose.scales[joint * 3 + 2],
  );
}

/// Independent forward evaluation of component-space matrices from a local
/// pose, recomputing each ancestor chain from scratch.
List<List<double>> refComponentMatrices(
  SkeletonDefinition skeleton,
  PoseBuffer local,
) {
  final n = skeleton.jointCount;
  final matrices = List<List<double>>.generate(
    n,
    (_) => List<double>.filled(16, 0),
  );
  for (var j = 0; j < n; j++) {
    final localMatrix = refLocalMatrix(local, j);
    final parent = skeleton[j].parent;
    matrices[j] = parent < 0
        ? localMatrix
        : refMatMul(matrices[parent], localMatrix);
  }
  return matrices;
}

/// Independent TRS extraction from a reference component matrix.
RefTrs refDecompose(List<double> m) {
  final c0 = <double>[m[0], m[1], m[2]];
  final c1 = <double>[m[4], m[5], m[6]];
  final c2 = <double>[m[8], m[9], m[10]];
  final len0 = math.sqrt(c0[0] * c0[0] + c0[1] * c0[1] + c0[2] * c0[2]);
  final len1 = math.sqrt(c1[0] * c1[0] + c1[1] * c1[1] + c1[2] * c1[2]);
  final len2 = math.sqrt(c2[0] * c2[0] + c2[1] * c2[1] + c2[2] * c2[2]);
  final u0 = <double>[c0[0] / len0, c0[1] / len0, c0[2] / len0];
  final u1 = <double>[c1[0] / len1, c1[1] / len1, c1[2] / len1];
  final u2 = <double>[c2[0] / len2, c2[1] / len2, c2[2] / len2];
  final det =
      u0[0] * (u1[1] * u2[2] - u1[2] * u2[1]) -
      u0[1] * (u1[0] * u2[2] - u1[2] * u2[0]) +
      u0[2] * (u1[0] * u2[1] - u1[1] * u2[0]);
  var sx = len0;
  var r0 = u0;
  if (det < 0) {
    sx = -sx;
    r0 = <double>[-u0[0], -u0[1], -u0[2]];
  }
  final r1 = u1;
  final r2 = u2;
  // Independent rotation extraction from the orthonormal basis columns.
  final trace = r0[0] + r1[1] + r2[2];
  double qx;
  double qy;
  double qz;
  double qw;
  if (trace > 0) {
    final s = math.sqrt(trace + 1) * 2;
    qw = 0.25 * s;
    qx = (r1[2] - r2[1]) / s;
    qy = (r2[0] - r0[2]) / s;
    qz = (r0[1] - r1[0]) / s;
  } else if (r0[0] >= r1[1] && r0[0] >= r2[2]) {
    final s = math.sqrt(math.max(0, 1 + r0[0] - r1[1] - r2[2])) * 2;
    qw = (r1[2] - r2[1]) / s;
    qx = 0.25 * s;
    qy = (r1[0] + r0[1]) / s;
    qz = (r2[0] + r0[2]) / s;
  } else if (r1[1] >= r2[2]) {
    final s = math.sqrt(math.max(0, 1 + r1[1] - r0[0] - r2[2])) * 2;
    qw = (r2[0] - r0[2]) / s;
    qx = (r1[0] + r0[1]) / s;
    qy = 0.25 * s;
    qz = (r2[1] + r1[2]) / s;
  } else {
    final s = math.sqrt(math.max(0, 1 + r2[2] - r0[0] - r1[1])) * 2;
    qw = (r0[1] - r1[0]) / s;
    qx = (r2[0] + r0[2]) / s;
    qy = (r2[1] + r1[2]) / s;
    qz = 0.25 * s;
  }
  final q = refNormalizeQuat(<double>[qx, qy, qz, qw]);
  return (
    tx: m[12],
    ty: m[13],
    tz: m[14],
    qx: q[0],
    qy: q[1],
    qz: q[2],
    qw: q[3],
    sx: sx,
    sy: len1,
    sz: len2,
  );
}

double refDistance3(
  double ax,
  double ay,
  double az,
  double bx,
  double by,
  double bz,
) {
  final dx = ax - bx;
  final dy = ay - by;
  final dz = az - bz;
  return math.sqrt(dx * dx + dy * dy + dz * dz);
}

/// Shortest-arc angle in degrees between two quaternions.
double refAngleDeg(List<double> a, List<double> b) {
  final na = refNormalizeQuat(a);
  final nb = refNormalizeQuat(b);
  var dot = na[0] * nb[0] + na[1] * nb[1] + na[2] * nb[2] + na[3] * nb[3];
  if (dot < 0) dot = -dot;
  if (dot > 1) dot = 1;
  return 2 * math.acos(dot) * 180 / math.pi;
}

double refQuatNormError(List<double> q) {
  final norm = math.sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
  return (norm - 1).abs();
}

List<double> refRotationOf(PoseBuffer pose, int joint) {
  return <double>[
    pose.rotations[joint * 4],
    pose.rotations[joint * 4 + 1],
    pose.rotations[joint * 4 + 2],
    pose.rotations[joint * 4 + 3],
  ];
}
