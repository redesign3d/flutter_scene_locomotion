/// Authored, redistributable SL-012 fixtures and independent reference math.
///
/// Fixtures are built from one canonical runtime-rest humanoid description in
/// metres/right-handed runtime axes and encoded into the requested source
/// basis by test-local reference math (never by production normalization
/// code). Expected runtime outputs are the canonical description itself or
/// independent reference calculations, so production conversion is checked
/// against a separate implementation.
library;

import 'dart:math' as math;

import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';

/// One canonical humanoid joint description (runtime rest, metres).
final class CanonicalJointSpec {
  const CanonicalJointSpec({
    required this.canonicalId,
    required this.sourceName,
    required this.canonicalName,
    required this.parentId,
    required this.translation,
  });

  /// Canonical runtime joint id used by the Mixamo profile.
  final String canonicalId;

  /// Mixamo source bone name (display name before namespaces).
  final String sourceName;

  /// Canonical runtime display name.
  final String canonicalName;
  final String? parentId;
  final List<double> translation;
}

const List<CanonicalJointSpec> canonicalHumanoidJoints = <CanonicalJointSpec>[
  CanonicalJointSpec(
    canonicalId: 'hips',
    sourceName: 'Hips',
    canonicalName: 'Hips',
    parentId: null,
    translation: <double>[0, 1.0, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'spine',
    sourceName: 'Spine',
    canonicalName: 'Spine',
    parentId: 'hips',
    translation: <double>[0, 0.12, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'spine1',
    sourceName: 'Spine1',
    canonicalName: 'Spine1',
    parentId: 'spine',
    translation: <double>[0, 0.12, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'spine2',
    sourceName: 'Spine2',
    canonicalName: 'Spine2',
    parentId: 'spine1',
    translation: <double>[0, 0.12, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'neck',
    sourceName: 'Neck',
    canonicalName: 'Neck',
    parentId: 'spine2',
    translation: <double>[0, 0.12, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'head',
    sourceName: 'Head',
    canonicalName: 'Head',
    parentId: 'neck',
    translation: <double>[0, 0.12, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'leftShoulder',
    sourceName: 'LeftShoulder',
    canonicalName: 'LeftShoulder',
    parentId: 'spine2',
    translation: <double>[-0.06, 0.06, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'leftUpperArm',
    sourceName: 'LeftArm',
    canonicalName: 'LeftUpperArm',
    parentId: 'leftShoulder',
    translation: <double>[-0.1, 0, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'leftLowerArm',
    sourceName: 'LeftForeArm',
    canonicalName: 'LeftLowerArm',
    parentId: 'leftUpperArm',
    translation: <double>[-0.28, 0, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'leftHand',
    sourceName: 'LeftHand',
    canonicalName: 'LeftHand',
    parentId: 'leftLowerArm',
    translation: <double>[-0.25, 0, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'rightShoulder',
    sourceName: 'RightShoulder',
    canonicalName: 'RightShoulder',
    parentId: 'spine2',
    translation: <double>[0.06, 0.06, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'rightUpperArm',
    sourceName: 'RightArm',
    canonicalName: 'RightUpperArm',
    parentId: 'rightShoulder',
    translation: <double>[0.1, 0, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'rightLowerArm',
    sourceName: 'RightForeArm',
    canonicalName: 'RightLowerArm',
    parentId: 'rightUpperArm',
    translation: <double>[0.28, 0, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'rightHand',
    sourceName: 'RightHand',
    canonicalName: 'RightHand',
    parentId: 'rightLowerArm',
    translation: <double>[0.25, 0, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'leftUpperLeg',
    sourceName: 'LeftUpLeg',
    canonicalName: 'LeftUpperLeg',
    parentId: 'hips',
    translation: <double>[-0.1, -0.05, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'leftLowerLeg',
    sourceName: 'LeftLeg',
    canonicalName: 'LeftLowerLeg',
    parentId: 'leftUpperLeg',
    translation: <double>[0, -0.45, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'leftFoot',
    sourceName: 'LeftFoot',
    canonicalName: 'LeftFoot',
    parentId: 'leftLowerLeg',
    translation: <double>[0, -0.45, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'leftToeBase',
    sourceName: 'LeftToeBase',
    canonicalName: 'LeftToeBase',
    parentId: 'leftFoot',
    translation: <double>[0, 0, -0.12],
  ),
  CanonicalJointSpec(
    canonicalId: 'rightUpperLeg',
    sourceName: 'RightUpLeg',
    canonicalName: 'RightUpperLeg',
    parentId: 'hips',
    translation: <double>[0.1, -0.05, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'rightLowerLeg',
    sourceName: 'RightLeg',
    canonicalName: 'RightLowerLeg',
    parentId: 'rightUpperLeg',
    translation: <double>[0, -0.45, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'rightFoot',
    sourceName: 'RightFoot',
    canonicalName: 'RightFoot',
    parentId: 'rightLowerLeg',
    translation: <double>[0, -0.45, 0],
  ),
  CanonicalJointSpec(
    canonicalId: 'rightToeBase',
    sourceName: 'RightToeBase',
    canonicalName: 'RightToeBase',
    parentId: 'rightFoot',
    translation: <double>[0, 0, -0.12],
  ),
];

const List<String> requiredHumanoidIds = <String>[
  'hips',
  'spine',
  'spine1',
  'spine2',
  'neck',
  'head',
  'leftShoulder',
  'leftUpperArm',
  'leftLowerArm',
  'leftHand',
  'rightShoulder',
  'rightUpperArm',
  'rightLowerArm',
  'rightHand',
  'leftUpperLeg',
  'leftLowerLeg',
  'leftFoot',
  'rightUpperLeg',
  'rightLowerLeg',
  'rightFoot',
];

/// Common authored bases used by SL-012 tests.
const SourceBasis runtimeBasis = SourceBasis(
  rightAxis: '+X',
  upAxis: '+Y',
  forwardAxis: '-Z',
  rightHanded: true,
  unitScaleMetres: 1,
);

const SourceBasis cmZUpBasis = SourceBasis(
  rightAxis: '+X',
  upAxis: '+Z',
  forwardAxis: '+Y',
  rightHanded: true,
  unitScaleMetres: 0.01,
);

const SourceBasis facingPiBasis = SourceBasis(
  rightAxis: '+X',
  upAxis: '+Y',
  forwardAxis: '-Z',
  rightHanded: true,
  unitScaleMetres: 1,
  facingOffsetRadians: math.pi,
);

/// Left-handed `+Z`-forward source basis (X right, Y up, Z forward).
const SourceBasis leftHandedZForwardBasis = SourceBasis(
  rightAxis: '+X',
  upAxis: '+Y',
  forwardAxis: '+Z',
  rightHanded: false,
  unitScaleMetres: 1,
);

// ---------------------------------------------------------------------------
// Independent reference math (test-only)
// ---------------------------------------------------------------------------

List<int> refAxisVector(String axis) {
  final sign = axis.startsWith('-') ? -1 : 1;
  return switch (axis[1]) {
    'X' => <int>[sign, 0, 0],
    'Y' => <int>[0, sign, 0],
    _ => <int>[0, 0, sign],
  };
}

List<List<double>> _refMatrixMultiply(
  List<List<double>> a,
  List<List<double>> b,
) {
  final out = <List<double>>[
    <double>[0, 0, 0],
    <double>[0, 0, 0],
    <double>[0, 0, 0],
  ];
  for (var r = 0; r < 3; r++) {
    for (var c = 0; c < 3; c++) {
      var sum = 0.0;
      for (var k = 0; k < 3; k++) {
        sum += a[r][k] * b[k][c];
      }
      out[r][c] = sum;
    }
  }
  return out;
}

List<List<double>> _refTranspose(List<List<double>> m) => <List<double>>[
  <double>[m[0][0], m[1][0], m[2][0]],
  <double>[m[0][1], m[1][1], m[2][1]],
  <double>[m[0][2], m[1][2], m[2][2]],
];

/// Independent row-major `C` mapping source vectors to runtime axes.
List<List<double>> refC(SourceBasis basis) {
  basis.validate();
  final r = refAxisVector(basis.rightAxis);
  final u = refAxisVector(basis.upAxis);
  final f = refAxisVector(basis.forwardAxis);
  // T = [X | Y | -Z], A = [r | u | f]; C = T * A^T.
  final t = <List<double>>[
    <double>[1, 0, 0],
    <double>[0, 1, 0],
    <double>[0, 0, -1],
  ];
  final aTranspose = <List<double>>[
    for (final component in <List<int>>[r, u, f])
      <double>[
        component[0].toDouble(),
        component[1].toDouble(),
        component[2].toDouble(),
      ],
  ];
  return _refMatrixMultiply(t, aTranspose);
}

int refDetC(SourceBasis basis) {
  final c = refC(basis);
  final det =
      c[0][0] * (c[1][1] * c[2][2] - c[1][2] * c[2][1]) -
      c[0][1] * (c[1][0] * c[2][2] - c[1][2] * c[2][0]) +
      c[0][2] * (c[1][0] * c[2][1] - c[1][1] * c[2][0]);
  return det.round();
}

List<double> refQuatFromAxisAngle(List<double> axis, double radians) {
  final len = math.sqrt(
    axis[0] * axis[0] + axis[1] * axis[1] + axis[2] * axis[2],
  );
  if (len <= 0) return <double>[0, 0, 0, 1];
  final half = radians * 0.5;
  final s = math.sin(half) / len;
  return <double>[axis[0] * s, axis[1] * s, axis[2] * s, math.cos(half)];
}

List<double> refQuatMultiply(List<double> a, List<double> b) {
  final ax = a[0], ay = a[1], az = a[2], aw = a[3];
  final bx = b[0], by = b[1], bz = b[2], bw = b[3];
  return <double>[
    aw * bx + ax * bw + ay * bz - az * by,
    aw * by - ax * bz + ay * bw + az * bx,
    aw * bz + ax * by - ay * bx + az * bw,
    aw * bw - ax * bx - ay * by - az * bz,
  ];
}

List<double> refQuatConjugate(List<double> q) => <double>[
  -q[0],
  -q[1],
  -q[2],
  q[3],
];

List<double> refQuatNormalize(List<double> q) {
  final n = math.sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
  if (n <= 0) return <double>[0, 0, 0, 1];
  return <double>[q[0] / n, q[1] / n, q[2] / n, q[3] / n];
}

List<double> refQuatRotate(List<double> q, List<double> v) {
  final qn = refQuatNormalize(q);
  final p = <double>[v[0], v[1], v[2], 0];
  final r = refQuatMultiply(refQuatMultiply(qn, p), refQuatConjugate(qn));
  return <double>[r[0], r[1], r[2]];
}

double refRotationDegrees(List<double> a, List<double> b) {
  final qa = refQuatNormalize(a);
  final qb = refQuatNormalize(b);
  final dot = qa[0] * qb[0] + qa[1] * qb[1] + qa[2] * qb[2] + qa[3] * qb[3];
  final clamped = dot.abs() > 1 ? 1.0 : dot.abs();
  return 2 * math.acos(clamped) * 180 / math.pi;
}

/// Independent column-major `F * scale * C` source->runtime basis matrix.
List<double> refBasisMatrix(SourceBasis basis) {
  final c = refC(basis);
  final fQuat = refQuatFromAxisAngle(<double>[
    0,
    1,
    0,
  ], basis.facingOffsetRadians);
  final f = refQuatMatrix4(fQuat);
  final local = List<double>.filled(16, 0);
  for (var row = 0; row < 3; row++) {
    for (var col = 0; col < 3; col++) {
      local[col * 4 + row] = basis.unitScaleMetres * c[row][col];
    }
  }
  local[15] = 1;
  return refMatrixMultiply4(f, local);
}

List<double> refQuatMatrix4(List<double> q) {
  final n = refQuatNormalize(q);
  final x = n[0], y = n[1], z = n[2], w = n[3];
  return <double>[
    1 - 2 * (y * y + z * z), 2 * (x * y + z * w), 2 * (x * z - y * w), 0, //
    2 * (x * y - z * w), 1 - 2 * (x * x + z * z), 2 * (y * z + x * w), 0, //
    2 * (x * z + y * w), 2 * (y * z - x * w), 1 - 2 * (x * x + y * y), 0, //
    0, 0, 0, 1,
  ];
}

List<double> refMatrixMultiply4(List<double> a, List<double> b) {
  final out = List<double>.filled(16, 0);
  for (var col = 0; col < 4; col++) {
    for (var row = 0; row < 4; row++) {
      var sum = 0.0;
      for (var k = 0; k < 4; k++) {
        sum += a[k * 4 + row] * b[col * 4 + k];
      }
      out[col * 4 + row] = sum;
    }
  }
  return out;
}

List<double> refComposeTrs(List<double> t, List<double> q, List<double> s) {
  final r = refQuatMatrix4(q);
  return <double>[
    r[0] * s[0], r[1] * s[0], r[2] * s[0], 0, //
    r[4] * s[1], r[5] * s[1], r[6] * s[1], 0, //
    r[8] * s[2], r[9] * s[2], r[10] * s[2], 0, //
    t[0], t[1], t[2], 1,
  ];
}

List<double> refTransformPoint(List<double> matrix, List<double> p) {
  final x = p[0], y = p[1], z = p[2];
  return <double>[
    matrix[0] * x + matrix[4] * y + matrix[8] * z + matrix[12],
    matrix[1] * x + matrix[5] * y + matrix[9] * z + matrix[13],
    matrix[2] * x + matrix[6] * y + matrix[10] * z + matrix[14],
  ];
}

List<double> refMatrixInverse4(List<double> m) {
  // General 4x4 inverse via Gaussian elimination on doubles (test reference).
  final a = <List<double>>[];
  for (var r = 0; r < 4; r++) {
    final row = <double>[];
    for (var c = 0; c < 8; c++) {
      row.add(c < 4 ? m[c * 4 + r] : (c - 4 == r ? 1.0 : 0.0));
    }
    a.add(row);
  }
  for (var col = 0; col < 4; col++) {
    var pivot = col;
    for (var row = col + 1; row < 4; row++) {
      if (a[row][col].abs() > a[pivot][col].abs()) pivot = row;
    }
    final tmp = a[col];
    a[col] = a[pivot];
    a[pivot] = tmp;
    final div = a[col][col];
    for (var c = 0; c < 8; c++) {
      a[col][c] /= div;
    }
    for (var row = 0; row < 4; row++) {
      if (row == col) continue;
      final factor = a[row][col];
      for (var c = 0; c < 8; c++) {
        a[row][c] -= factor * a[col][c];
      }
    }
  }
  final out = List<double>.filled(16, 0);
  for (var col = 0; col < 4; col++) {
    for (var row = 0; row < 4; row++) {
      out[col * 4 + row] = a[row][col + 4];
    }
  }
  return out;
}

List<double> _refMat3Vec(List<List<double>> m, List<double> v) => <double>[
  m[0][0] * v[0] + m[0][1] * v[1] + m[0][2] * v[2],
  m[1][0] * v[0] + m[1][1] * v[1] + m[1][2] * v[2],
  m[2][0] * v[0] + m[2][1] * v[1] + m[2][2] * v[2],
];

/// Encodes a runtime-basis local translation into source basis/units.
List<double> refRuntimeToSourceTranslation(
  List<double> runtimeValue,
  SourceBasis basis, {
  required bool root,
}) {
  var value = runtimeValue;
  if (root && basis.facingOffsetRadians != 0) {
    final inverseFacing = refQuatConjugate(
      refQuatFromAxisAngle(<double>[0, 1, 0], basis.facingOffsetRadians),
    );
    value = refQuatRotate(inverseFacing, value);
  }
  final cTranspose = _refTranspose(refC(basis));
  final rotated = _refMat3Vec(cTranspose, value);
  return <double>[
    rotated[0] / basis.unitScaleMetres,
    rotated[1] / basis.unitScaleMetres,
    rotated[2] / basis.unitScaleMetres,
  ];
}

List<double> _refQuatInverseAxisMap(List<double> q, SourceBasis basis) {
  final c = refC(basis);
  final cTranspose = _refTranspose(c);
  final det = refDetC(basis).toDouble();
  final v = <double>[q[0], q[1], q[2]];
  final mapped = _refMat3Vec(cTranspose, v);
  return <double>[det * mapped[0], det * mapped[1], det * mapped[2], q[3]];
}

/// Encodes a runtime-basis local rotation quaternion into source basis.
List<double> refRuntimeToSourceRotation(
  List<double> runtimeValue,
  SourceBasis basis, {
  required bool root,
}) {
  var q = runtimeValue;
  if (root && basis.facingOffsetRadians != 0) {
    final inverseFacing = refQuatConjugate(
      refQuatFromAxisAngle(<double>[0, 1, 0], basis.facingOffsetRadians),
    );
    q = refQuatMultiply(inverseFacing, q);
  }
  return refQuatNormalize(_refQuatInverseAxisMap(q, basis));
}

/// Encodes a runtime-basis rotation cubic tangent into source basis.
List<double> refRuntimeToSourceRotationLinear(
  List<double> runtimeValue,
  SourceBasis basis, {
  required bool root,
}) {
  var q = runtimeValue;
  if (root && basis.facingOffsetRadians != 0) {
    final inverseFacing = refQuatConjugate(
      refQuatFromAxisAngle(<double>[0, 1, 0], basis.facingOffsetRadians),
    );
    q = refQuatMultiply(inverseFacing, q);
  }
  return _refQuatInverseAxisMap(q, basis);
}

/// Encodes a runtime-basis local scale into source basis.
List<double> refRuntimeToSourceScale(
  List<double> runtimeValue,
  SourceBasis basis,
) {
  final c = refC(basis);
  final out = List<double>.filled(3, 0);
  for (var runtimeAxis = 0; runtimeAxis < 3; runtimeAxis++) {
    for (var sourceAxis = 0; sourceAxis < 3; sourceAxis++) {
      if (c[runtimeAxis][sourceAxis] != 0) {
        out[sourceAxis] = runtimeValue[runtimeAxis];
        break;
      }
    }
  }
  return out;
}

/// Forward reference conversion of source TRS into runtime local TRS.
List<double> refSourceToRuntimeTranslation(
  List<double> sourceValue,
  SourceBasis basis, {
  required bool root,
}) {
  final c = refC(basis);
  final scaled = _refMat3Vec(c, sourceValue);
  var value = <double>[
    scaled[0] * basis.unitScaleMetres,
    scaled[1] * basis.unitScaleMetres,
    scaled[2] * basis.unitScaleMetres,
  ];
  if (root && basis.facingOffsetRadians != 0) {
    final facing = refQuatFromAxisAngle(<double>[
      0,
      1,
      0,
    ], basis.facingOffsetRadians);
    value = refQuatRotate(facing, value);
  }
  return value;
}

List<double> refSourceToRuntimeRotation(
  List<double> sourceValue,
  SourceBasis basis, {
  required bool root,
}) {
  final c = refC(basis);
  final det = refDetC(basis).toDouble();
  final v = <double>[sourceValue[0], sourceValue[1], sourceValue[2]];
  final mapped = _refMat3Vec(c, v);
  var q = <double>[
    det * mapped[0],
    det * mapped[1],
    det * mapped[2],
    sourceValue[3],
  ];
  if (root && basis.facingOffsetRadians != 0) {
    final facing = refQuatFromAxisAngle(<double>[
      0,
      1,
      0,
    ], basis.facingOffsetRadians);
    q = refQuatMultiply(facing, q);
  }
  return refQuatNormalize(q);
}

List<double> refSourceToRuntimeScale(
  List<double> sourceValue,
  SourceBasis basis,
) {
  final c = refC(basis);
  final out = List<double>.filled(3, 0);
  for (var sourceAxis = 0; sourceAxis < 3; sourceAxis++) {
    for (var runtimeAxis = 0; runtimeAxis < 3; runtimeAxis++) {
      if (c[runtimeAxis][sourceAxis] != 0) {
        out[runtimeAxis] = sourceValue[sourceAxis];
        break;
      }
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// Fixture skeleton/take builders
// ---------------------------------------------------------------------------

final class FixtureSkeleton {
  FixtureSkeleton({
    required this.skeleton,
    required this.basis,
    required this.canonicalToSourceId,
    required this.canonicalToSourcePath,
    required this.runtimeRestTranslation,
    required this.runtimeRestRotation,
    required this.runtimeRestScale,
  });

  final SourceSkeleton skeleton;
  final SourceBasis basis;
  final Map<String, String> canonicalToSourceId;
  final Map<String, String> canonicalToSourcePath;
  final Map<String, List<double>> runtimeRestTranslation;
  final Map<String, List<double>> runtimeRestRotation;
  final Map<String, List<double>> runtimeRestScale;

  String sourceIdFor(String canonicalId) => canonicalToSourceId[canonicalId]!;

  bool isSourceRoot(String canonicalId) {
    final joint = skeleton.byId(sourceIdFor(canonicalId))!;
    return joint.parentId == null;
  }

  List<double> restTranslation(String canonicalId) =>
      runtimeRestTranslation[canonicalId]!;

  List<double> restRotation(String canonicalId) =>
      runtimeRestRotation[canonicalId]!;

  List<double> restScale(String canonicalId) => runtimeRestScale[canonicalId]!;
}

final class _ResolvedJoint {
  _ResolvedJoint({
    required this.canonicalId,
    required this.sourceBaseName,
    required this.sourceId,
    required this.displayName,
    required this.parentCanonicalId,
    required this.parentSourceId,
    required this.path,
    required this.isSourceRoot,
    required this.restTranslationRuntime,
    required this.restRotationRuntime,
    required this.restScaleRuntime,
    required this.isCanonicalHumanoid,
  });

  final String canonicalId;
  final String sourceBaseName;
  final String sourceId;
  final String displayName;
  final String? parentCanonicalId;
  final String? parentSourceId;
  final String path;
  final bool isSourceRoot;
  final List<double> restTranslationRuntime;
  final List<double> restRotationRuntime;
  final List<double> restScaleRuntime;
  final bool isCanonicalHumanoid;
}

/// Builds a Mixamo-named authored source humanoid in [basis].
///
/// Runtime-intent overrides (`restTranslationRuntime`, `restRotationRuntime`,
/// `restScaleRuntime`) are specified in runtime basis/metres and converted
/// into source basis/units by reference math. Passing those overrides models a
/// take/rig whose converted runtime rest differs from the canonical target.
FixtureSkeleton buildHumanoidFixture({
  SourceBasis basis = runtimeBasis,
  String? namespace,
  bool includeArmatureRoot = false,
  Map<String, List<double>> restTranslationRuntime =
      const <String, List<double>>{},
  Map<String, List<double>> restRotationRuntime =
      const <String, List<double>>{},
  Map<String, List<double>> restScaleRuntime = const <String, List<double>>{},
  Set<String> omit = const <String>{},
  Map<String, String> parentOverrides = const <String, String>{},
  Map<String, String> rename = const <String, String>{},
  Map<String, String> displayNameOverrides = const <String, String>{},
  String rootPathPrefix = 'Armature',
}) {
  final ns = namespace ?? '';
  final omittedClosure = <String>{...omit};
  var changed = true;
  while (changed) {
    changed = false;
    for (final joint in canonicalHumanoidJoints) {
      final parent = parentOverrides[joint.canonicalId] ?? joint.parentId;
      if (parent != null &&
          omittedClosure.contains(parent) &&
          !omittedClosure.contains(joint.canonicalId)) {
        omittedClosure.add(joint.canonicalId);
        changed = true;
      }
    }
  }

  final specs = <CanonicalJointSpec>[];
  final syntheticHips = canonicalHumanoidJoints.first;
  if (includeArmatureRoot) {
    specs.add(
      const CanonicalJointSpec(
        canonicalId: '__armature',
        sourceName: 'Armature',
        canonicalName: 'Armature',
        parentId: null,
        translation: <double>[0, 0, 0],
      ),
    );
  }
  for (final joint in canonicalHumanoidJoints) {
    if (omittedClosure.contains(joint.canonicalId)) continue;
    if (includeArmatureRoot && joint.canonicalId == syntheticHips.canonicalId) {
      specs.add(
        CanonicalJointSpec(
          canonicalId: joint.canonicalId,
          sourceName: joint.sourceName,
          canonicalName: joint.canonicalName,
          parentId: '__armature',
          translation: joint.translation,
        ),
      );
    } else {
      specs.add(
        CanonicalJointSpec(
          canonicalId: joint.canonicalId,
          sourceName: joint.sourceName,
          canonicalName: joint.canonicalName,
          parentId: parentOverrides[joint.canonicalId] ?? joint.parentId,
          translation: joint.translation,
        ),
      );
    }
  }

  final resolved = <String, _ResolvedJoint>{};
  final ordered = <_ResolvedJoint>[];
  for (final spec in specs) {
    final isArmature = spec.canonicalId == '__armature';
    final baseName = isArmature
        ? spec.sourceName
        : (rename[spec.canonicalId] ?? spec.sourceName);
    final displayBase = isArmature
        ? spec.sourceName
        : (displayNameOverrides[spec.canonicalId] ?? baseName);
    final sourceId = isArmature
        ? spec.sourceIdOr(baseName, ns)
        : '$ns$baseName';
    final displayName = isArmature ? spec.sourceName : '$ns$displayBase';
    final parentSpec = spec.parentId == null ? null : resolved[spec.parentId!];
    final path = parentSpec == null
        ? (includeArmatureRoot || rootPathPrefix.isEmpty
              ? displayName
              : '$rootPathPrefix/$displayName')
        : '${parentSpec.path}/$displayName';
    final restT = <double>[
      ...(restTranslationRuntime[spec.canonicalId] ?? spec.translation),
    ];
    final restR = <double>[
      ...(restRotationRuntime[spec.canonicalId] ?? const <double>[0, 0, 0, 1]),
    ];
    final restS = <double>[
      ...(restScaleRuntime[spec.canonicalId] ?? const <double>[1, 1, 1]),
    ];
    final node = _ResolvedJoint(
      canonicalId: spec.canonicalId,
      sourceBaseName: baseName,
      sourceId: sourceId,
      displayName: displayName,
      parentCanonicalId: spec.parentId,
      parentSourceId: parentSpec?.sourceId,
      path: path,
      isSourceRoot: spec.parentId == null,
      restTranslationRuntime: restT,
      restRotationRuntime: restR,
      restScaleRuntime: restS,
      isCanonicalHumanoid: !isArmature,
    );
    resolved[spec.canonicalId] = node;
    ordered.add(node);
  }

  final sourceJoints = <SourceJoint>[];
  final canonicalToSourceId = <String, String>{};
  final canonicalToSourcePath = <String, String>{};
  final runtimeRestT = <String, List<double>>{};
  final runtimeRestR = <String, List<double>>{};
  final runtimeRestS = <String, List<double>>{};
  for (final node in ordered) {
    final sourceT = refRuntimeToSourceTranslation(
      node.restTranslationRuntime,
      basis,
      root: node.isSourceRoot,
    );
    final sourceR = refRuntimeToSourceRotation(
      node.restRotationRuntime,
      basis,
      root: node.isSourceRoot,
    );
    final sourceS = refRuntimeToSourceScale(node.restScaleRuntime, basis);
    sourceJoints.add(
      SourceJoint(
        id: node.sourceId,
        name: node.displayName,
        path: node.path,
        parentId: node.parentSourceId,
        restTranslation: List<double>.unmodifiable(sourceT),
        restRotation: List<double>.unmodifiable(sourceR),
        restScale: List<double>.unmodifiable(sourceS),
        tags: node.isCanonicalHumanoid
            ? const <String>['authored']
            : const <String>['structural'],
      ),
    );
    if (node.isCanonicalHumanoid) {
      canonicalToSourceId[node.canonicalId] = node.sourceId;
      canonicalToSourcePath[node.canonicalId] = node.path;
      runtimeRestT[node.canonicalId] = List<double>.unmodifiable(
        node.restTranslationRuntime,
      );
      runtimeRestR[node.canonicalId] = List<double>.unmodifiable(
        node.restRotationRuntime,
      );
      runtimeRestS[node.canonicalId] = List<double>.unmodifiable(
        node.restScaleRuntime,
      );
    } else {
      canonicalToSourceId[node.canonicalId] = node.sourceId;
      canonicalToSourcePath[node.canonicalId] = node.path;
      runtimeRestT[node.canonicalId] = List<double>.unmodifiable(
        node.restTranslationRuntime,
      );
      runtimeRestR[node.canonicalId] = List<double>.unmodifiable(
        node.restRotationRuntime,
      );
      runtimeRestS[node.canonicalId] = List<double>.unmodifiable(
        node.restScaleRuntime,
      );
    }
  }

  return FixtureSkeleton(
    skeleton: SourceSkeleton(
      name: 'sl012_fixture',
      joints: List<SourceJoint>.unmodifiable(sourceJoints),
    ),
    basis: basis,
    canonicalToSourceId: Map<String, String>.unmodifiable(canonicalToSourceId),
    canonicalToSourcePath: Map<String, String>.unmodifiable(
      canonicalToSourcePath,
    ),
    runtimeRestTranslation: Map<String, List<double>>.unmodifiable(
      runtimeRestT,
    ),
    runtimeRestRotation: Map<String, List<double>>.unmodifiable(runtimeRestR),
    runtimeRestScale: Map<String, List<double>>.unmodifiable(runtimeRestS),
  );
}

extension on CanonicalJointSpec {
  String sourceIdOr(String baseName, String ns) => '$ns$baseName';
}

final class RuntimeTrackSpec {
  const RuntimeTrackSpec({
    required this.canonicalId,
    required this.channel,
    required this.interpolation,
    required this.times,
    required this.runtimeValues,
  });

  final String canonicalId;
  final MotionChannel channel;
  final MotionInterpolation interpolation;
  final List<double> times;

  /// Values in runtime basis/metres/radians, per [MotionTrack] layout.
  final List<double> runtimeValues;
}

final class RuntimeEventSpec {
  const RuntimeEventSpec({
    required this.id,
    required this.time,
    this.canonicalJointId,
    this.metadata = const <String, Object?>{},
  });

  final String id;
  final double time;
  final String? canonicalJointId;
  final Map<String, Object?> metadata;
}

/// Builds a source take by encoding runtime-intent tracks into [fixture] basis.
SourceTake buildSourceTake({
  required FixtureSkeleton fixture,
  required String id,
  double duration = 1.0,
  double sourceFps = 30,
  int frameCount = 31,
  List<RuntimeTrackSpec> tracks = const <RuntimeTrackSpec>[],
  List<RuntimeEventSpec> events = const <RuntimeEventSpec>[],
  Map<String, Object?> metadata = const <String, Object?>{},
}) {
  final sourceTracks = <SourceTrack>[];
  for (final spec in tracks) {
    final sourceJointId = fixture.sourceIdFor(spec.canonicalId);
    final root = fixture.isSourceRoot(spec.canonicalId);
    final comp = spec.channel == MotionChannel.rotation ? 4 : 3;
    final cubic = spec.interpolation == MotionInterpolation.cubicSpline;
    final keys = spec.times.length;
    final stride = cubic ? comp * 3 : comp;
    final converted = <double>[];
    for (var k = 0; k < keys; k++) {
      final segments = cubic ? 3 : 1;
      for (var segment = 0; segment < segments; segment++) {
        final offset = k * stride + segment * comp;
        final raw = <double>[];
        for (var c = 0; c < comp; c++) {
          raw.add(spec.runtimeValues[offset + c]);
        }
        final isValue = !cubic || segment == 1;
        if (spec.channel == MotionChannel.translation) {
          converted.addAll(
            refRuntimeToSourceTranslation(raw, fixture.basis, root: root),
          );
        } else if (spec.channel == MotionChannel.rotation) {
          converted.addAll(
            isValue
                ? refRuntimeToSourceRotation(raw, fixture.basis, root: root)
                : refRuntimeToSourceRotationLinear(
                    raw,
                    fixture.basis,
                    root: root,
                  ),
          );
        } else {
          converted.addAll(refRuntimeToSourceScale(raw, fixture.basis));
        }
      }
    }
    sourceTracks.add(
      SourceTrack(
        jointId: sourceJointId,
        channel: spec.channel,
        interpolation: spec.interpolation,
        times: List<double>.unmodifiable(spec.times),
        values: List<double>.unmodifiable(converted),
      ),
    );
  }
  final sourceEvents = <SourceEvent>[
    for (final event in events)
      SourceEvent(
        id: event.id,
        time: event.time,
        jointId: event.canonicalJointId == null
            ? null
            : fixture.sourceIdFor(event.canonicalJointId!),
        metadata: event.metadata,
      ),
  ];
  return SourceTake(
    id: id,
    name: id,
    duration: duration,
    sourceFps: sourceFps,
    frameCount: frameCount,
    tracks: List<SourceTrack>.unmodifiable(sourceTracks),
    events: List<SourceEvent>.unmodifiable(sourceEvents),
    metadata: metadata,
  );
}

/// Builds a skin whose inverse bind matrices equal inverse bind worlds.
///
/// [bindOverrides] specifies runtime-intent bind local TRS per canonical joint
/// (defaults to the fixture rest). The returned skeleton stores matching
/// source-basis bind TRS on the joints and source-basis inverse bind matrices
/// computed by reference math.
SourceSkeleton withReferenceSkin(
  FixtureSkeleton fixture, {
  List<String> paletteCanonicalIds = const <String>[
    'hips',
    'spine2',
    'leftUpperArm',
    'leftHand',
  ],
  Map<String, List<double>> bindTranslationRuntime =
      const <String, List<double>>{},
  Map<String, List<double>> bindRotationRuntime =
      const <String, List<double>>{},
  Map<String, List<double>> bindScaleRuntime = const <String, List<double>>{},
  String skinName = 'fixture_skin',
}) {
  final sourceJoints = <SourceJoint>[];
  final bindWorldByCanonicalId = <String, List<double>>{};
  for (final joint in fixture.skeleton.joints) {
    final canonicalId = fixture.canonicalToSourceId.entries
        .firstWhere((entry) => entry.value == joint.id)
        .key;
    final root = joint.parentId == null;
    final bindT =
        bindTranslationRuntime[canonicalId] ??
        fixture.runtimeRestTranslation[canonicalId]!;
    final bindR =
        bindRotationRuntime[canonicalId] ??
        fixture.runtimeRestRotation[canonicalId]!;
    final bindS =
        bindScaleRuntime[canonicalId] ?? fixture.runtimeRestScale[canonicalId]!;
    final sourceBindT = refRuntimeToSourceTranslation(
      bindT,
      fixture.basis,
      root: root,
    );
    final sourceBindR = refRuntimeToSourceRotation(
      bindR,
      fixture.basis,
      root: root,
    );
    final sourceBindS = refRuntimeToSourceScale(bindS, fixture.basis);
    sourceJoints.add(
      SourceJoint(
        id: joint.id,
        name: joint.name,
        path: joint.path,
        parentId: joint.parentId,
        restTranslation: joint.restTranslation,
        restRotation: joint.restRotation,
        restScale: joint.restScale,
        bindTranslation: List<double>.unmodifiable(sourceBindT),
        bindRotation: List<double>.unmodifiable(sourceBindR),
        bindScale: List<double>.unmodifiable(sourceBindS),
        tags: joint.tags,
        metadata: joint.metadata,
      ),
    );
    // Source-basis bind world; its inverse is the source inverse bind matrix.
    final parentCanonicalId = joint.parentId == null
        ? null
        : fixture.canonicalToSourceId.entries
              .firstWhere((entry) => entry.value == joint.parentId)
              .key;
    final sourceLocal = refComposeTrs(sourceBindT, sourceBindR, sourceBindS);
    final sourceWorld = parentCanonicalId == null
        ? sourceLocal
        : refMatrixMultiply4(
            bindWorldByCanonicalId[parentCanonicalId]!,
            sourceLocal,
          );
    bindWorldByCanonicalId[canonicalId] = sourceWorld;
  }
  final paletteIds = <String>[];
  final ibms = <List<double>>[];
  for (final canonicalId in paletteCanonicalIds) {
    final sourceId = fixture.sourceIdFor(canonicalId);
    paletteIds.add(sourceId);
    ibms.add(
      List<double>.unmodifiable(
        refMatrixInverse4(bindWorldByCanonicalId[canonicalId]!),
      ),
    );
  }
  return SourceSkeleton(
    name: fixture.skeleton.name,
    joints: List<SourceJoint>.unmodifiable(sourceJoints),
    skins: <SourceSkin>[
      SourceSkin(
        name: skinName,
        jointIds: List<String>.unmodifiable(paletteIds),
        inverseBindMatrices: List<List<double>>.unmodifiable(ibms),
      ),
    ],
    metadata: fixture.skeleton.metadata,
  );
}
