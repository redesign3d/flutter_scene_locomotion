// Independent test-only reference math and fixture definitions for SL-003.
//
// This file deliberately does not import package production code. Row-major
// 4x4 matrices are used here so the expected values are computed with a
// different storage layout than the production column-major implementation.

import 'dart:math' as math;

const double _half = 0.7071067811865476; // sqrt(0.5), nearest double

const List<double> qIdentity = <double>[0, 0, 0, 1];
const List<double> qRotX90 = <double>[_half, 0, 0, _half];
const List<double> qRotY90 = <double>[0, _half, 0, _half];
const List<double> qRotZ90 = <double>[0, 0, _half, _half];
const List<double> qRotZNeg90 = <double>[0, 0, -_half, _half];
const List<double> qRotYNeg90 = <double>[0, -_half, 0, _half];
const List<double> qRotXNeg90 = <double>[-_half, 0, 0, _half];
const List<double> qRotX180 = <double>[1, 0, 0, 0];

List<double> referenceLocalRowMajor(
  List<double> translation,
  List<double> rotation,
  List<double> scale,
) {
  final norm = math.sqrt(
    rotation[0] * rotation[0] +
        rotation[1] * rotation[1] +
        rotation[2] * rotation[2] +
        rotation[3] * rotation[3],
  );
  final x = rotation[0] / norm;
  final y = rotation[1] / norm;
  final z = rotation[2] / norm;
  final w = rotation[3] / norm;
  final r00 = 1 - 2 * (y * y + z * z);
  final r01 = 2 * (x * y - z * w);
  final r02 = 2 * (x * z + y * w);
  final r10 = 2 * (x * y + z * w);
  final r11 = 1 - 2 * (x * x + z * z);
  final r12 = 2 * (y * z - x * w);
  final r20 = 2 * (x * z - y * w);
  final r21 = 2 * (y * z + x * w);
  final r22 = 1 - 2 * (x * x + y * y);
  final sx = scale[0];
  final sy = scale[1];
  final sz = scale[2];
  return <double>[
    r00 * sx, r01 * sy, r02 * sz, translation[0], //
    r10 * sx, r11 * sy, r12 * sz, translation[1], //
    r20 * sx, r21 * sy, r22 * sz, translation[2], //
    0, 0, 0, 1, //
  ];
}

List<double> multiplyRowMajor(List<double> a, List<double> b) {
  final out = List<double>.filled(16, 0);
  for (var row = 0; row < 4; row++) {
    for (var column = 0; column < 4; column++) {
      var sum = 0.0;
      for (var k = 0; k < 4; k++) {
        sum += a[row * 4 + k] * b[k * 4 + column];
      }
      out[row * 4 + column] = sum;
    }
  }
  return out;
}

List<double> inverseAffineRowMajor(List<double> m) {
  final a = m[0], b = m[1], c = m[2];
  final d = m[4], e = m[5], f = m[6];
  final g = m[8], h = m[9], i = m[10];
  final determinant =
      a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g);
  if (determinant.abs() < 1e-18) {
    throw StateError('Reference inverse of singular matrix.');
  }
  final invDet = 1 / determinant;
  final i00 = (e * i - f * h) * invDet;
  final i01 = (c * h - b * i) * invDet;
  final i02 = (b * f - c * e) * invDet;
  final i10 = (f * g - d * i) * invDet;
  final i11 = (a * i - c * g) * invDet;
  final i12 = (c * d - a * f) * invDet;
  final i20 = (d * h - e * g) * invDet;
  final i21 = (b * g - a * h) * invDet;
  final i22 = (a * e - b * d) * invDet;
  final tx = m[3], ty = m[7], tz = m[11];
  return <double>[
    i00, i01, i02, -(i00 * tx + i01 * ty + i02 * tz), //
    i10, i11, i12, -(i10 * tx + i11 * ty + i12 * tz), //
    i20, i21, i22, -(i20 * tx + i21 * ty + i22 * tz), //
    0, 0, 0, 1, //
  ];
}

List<double> rowMajorToColumnMajor(List<double> m) => <double>[
  for (var column = 0; column < 4; column++)
    for (var row = 0; row < 4; row++) m[row * 4 + column],
];

const List<double> identityColumnMajor = <double>[
  1, 0, 0, 0, //
  0, 1, 0, 0, //
  0, 0, 1, 0, //
  0, 0, 0, 1, //
];

List<double> multiplyColumnMajor(List<double> a, List<double> b) {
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

double maxMatrixDelta(List<double> a, List<double> b) {
  assert(a.length == 16 && b.length == 16);
  var delta = 0.0;
  for (var i = 0; i < 16; i++) {
    final difference = (a[i] - b[i]).abs();
    if (difference.isNaN) return double.nan;
    if (difference > delta) delta = difference;
  }
  return delta;
}

/// Independent rest-world computation: walks parent ids recursively and
/// composes row-major matrices.
Map<String, List<double>> referenceRestWorldsRowMajor(
  List<Map<String, Object?>> joints,
) {
  final byId = <String, Map<String, Object?>>{
    for (final joint in joints) joint['id']! as String: joint,
  };
  final worlds = <String, List<double>>{};
  List<double> worldOf(String id) {
    final cached = worlds[id];
    if (cached != null) return cached;
    final joint = byId[id]!;
    List<double> doubles(Object? value) => <double>[
      for (final entry in (value! as List)) (entry as num).toDouble(),
    ];
    final local = referenceLocalRowMajor(
      doubles(joint['restTranslation']),
      doubles(joint['restRotation']),
      doubles(joint['restScale']),
    );
    final parentId = joint['parentId'] as String?;
    final world = parentId == null
        ? local
        : multiplyRowMajor(worldOf(parentId), local);
    worlds[id] = world;
    return world;
  }

  for (final joint in joints) {
    worldOf(joint['id']! as String);
  }
  return worlds;
}

Map<String, Object?> fixtureJoint({
  required String id,
  required String name,
  required String path,
  String? parentId,
  List<double> translation = const <double>[0, 0, 0],
  List<double> rotation = qIdentity,
  List<double> scale = const <double>[1, 1, 1],
  List<String> tags = const <String>[],
}) => <String, Object?>{
  'id': id,
  'name': name,
  'path': path,
  'parentId': parentId,
  'restTranslation': List<double>.of(translation),
  'restRotation': List<double>.of(rotation),
  'restScale': List<double>.of(scale),
  'tags': List<String>.of(tags),
};

Map<String, Object?> humanoidScaledRootFixture() => <String, Object?>{
  'id': 'humanoid_scaled_root',
  'description':
      '20-joint humanoid, uniform 2x scaled root, two palettes sharing chest, '
      'deliberately shuffled input order.',
  // Deliberately non-canonical input order.
  'joints': <Map<String, Object?>>[
    fixtureJoint(
      id: 'leftHand',
      name: 'Hand',
      path:
          'Armature/Root/Hips/Spine/Chest/LeftShoulder/LeftUpperArm/LeftLowerArm/LeftHand',
      parentId: 'leftLowerArm',
      translation: const [0.22, 0, 0],
      rotation: qRotX180,
      scale: const [1, 1.2, 1],
      tags: const ['tip', 'left'],
    ),
    fixtureJoint(
      id: 'root',
      name: 'Root',
      path: 'Armature/Root',
      translation: const [0, 0, 0],
      scale: const [2, 2, 2],
      tags: const ['root'],
    ),
    fixtureJoint(
      id: 'rightFoot',
      name: 'Foot',
      path: 'Armature/Root/Hips/RightUpperLeg/RightLowerLeg/RightFoot',
      parentId: 'rightLowerLeg',
      translation: const [0, -0.42, 0],
      rotation: qRotX90,
      tags: const ['tip', 'right'],
    ),
    fixtureJoint(
      id: 'chest',
      name: 'Chest',
      path: 'Armature/Root/Hips/Spine/Chest',
      parentId: 'spine',
      translation: const [0, 0.3, 0],
      rotation: qRotX90,
    ),
    fixtureJoint(
      id: 'leftUpperArm',
      name: 'UpperArm',
      path: 'Armature/Root/Hips/Spine/Chest/LeftShoulder/LeftUpperArm',
      parentId: 'leftShoulder',
      translation: const [0.12, 0, 0],
      rotation: qRotYNeg90,
      tags: const ['left'],
    ),
    fixtureJoint(
      id: 'hips',
      name: 'Hips',
      path: 'Armature/Root/Hips',
      parentId: 'root',
      translation: const [0, 1, 0],
    ),
    fixtureJoint(
      id: 'leftLowerLeg',
      name: 'LowerLeg',
      path: 'Armature/Root/Hips/LeftUpperLeg/LeftLowerLeg',
      parentId: 'leftUpperLeg',
      translation: const [0, -0.45, 0],
      tags: const ['left'],
    ),
    fixtureJoint(
      id: 'spine',
      name: 'Spine',
      path: 'Armature/Root/Hips/Spine',
      parentId: 'hips',
      translation: const [0, 0.25, 0],
      rotation: qRotZ90,
    ),
    fixtureJoint(
      id: 'head',
      name: 'Head',
      path: 'Armature/Root/Hips/Spine/Chest/Neck/Head',
      parentId: 'neck',
      translation: const [0, 0.12, 0],
      tags: const ['tip'],
    ),
    fixtureJoint(
      id: 'rightLowerArm',
      name: 'LowerArm',
      path:
          'Armature/Root/Hips/Spine/Chest/RightShoulder/RightUpperArm/RightLowerArm',
      parentId: 'rightUpperArm',
      translation: const [-0.25, 0, 0],
      tags: const ['right'],
    ),
    fixtureJoint(
      id: 'leftFoot',
      name: 'Foot',
      path: 'Armature/Root/Hips/LeftUpperLeg/LeftLowerLeg/LeftFoot',
      parentId: 'leftLowerLeg',
      translation: const [0, -0.42, 0],
      rotation: qRotX90,
      tags: const ['tip', 'left'],
    ),
    fixtureJoint(
      id: 'neck',
      name: 'Neck',
      path: 'Armature/Root/Hips/Spine/Chest/Neck',
      parentId: 'chest',
      translation: const [0, 0.15, 0],
      rotation: qRotY90,
    ),
    fixtureJoint(
      id: 'rightUpperLeg',
      name: 'UpperLeg',
      path: 'Armature/Root/Hips/RightUpperLeg',
      parentId: 'hips',
      translation: const [-0.1, -0.05, 0],
      rotation: qRotZ90,
      tags: const ['right'],
    ),
    fixtureJoint(
      id: 'leftLowerArm',
      name: 'LowerArm',
      path:
          'Armature/Root/Hips/Spine/Chest/LeftShoulder/LeftUpperArm/LeftLowerArm',
      parentId: 'leftUpperArm',
      translation: const [0.25, 0, 0],
      tags: const ['left'],
    ),
    fixtureJoint(
      id: 'rightShoulder',
      name: 'Shoulder',
      path: 'Armature/Root/Hips/Spine/Chest/RightShoulder',
      parentId: 'chest',
      translation: const [-0.18, 0.05, 0],
      rotation: qRotZ90,
      tags: const ['right'],
    ),
    fixtureJoint(
      id: 'leftShoulder',
      name: 'Shoulder',
      path: 'Armature/Root/Hips/Spine/Chest/LeftShoulder',
      parentId: 'chest',
      translation: const [0.18, 0.05, 0],
      rotation: qRotZNeg90,
      tags: const ['left'],
    ),
    fixtureJoint(
      id: 'rightUpperArm',
      name: 'UpperArm',
      path: 'Armature/Root/Hips/Spine/Chest/RightShoulder/RightUpperArm',
      parentId: 'rightShoulder',
      translation: const [-0.12, 0, 0],
      rotation: qRotY90,
      tags: const ['right'],
    ),
    fixtureJoint(
      id: 'leftUpperLeg',
      name: 'UpperLeg',
      path: 'Armature/Root/Hips/LeftUpperLeg',
      parentId: 'hips',
      translation: const [0.1, -0.05, 0],
      rotation: qRotZNeg90,
      tags: const ['left'],
    ),
    fixtureJoint(
      id: 'rightHand',
      name: 'Hand',
      path:
          'Armature/Root/Hips/Spine/Chest/RightShoulder/RightUpperArm/RightLowerArm/RightHand',
      parentId: 'rightLowerArm',
      translation: const [-0.22, 0, 0],
      rotation: qRotX180,
      tags: const ['tip', 'right'],
    ),
    fixtureJoint(
      id: 'rightLowerLeg',
      name: 'LowerLeg',
      path: 'Armature/Root/Hips/RightUpperLeg/RightLowerLeg',
      parentId: 'rightUpperLeg',
      translation: const [0, -0.45, 0],
      tags: const ['right'],
    ),
  ],
  'skinPalettes': <Map<String, Object?>>[
    <String, Object?>{
      'name': 'body',
      'jointIds': <String>[
        'hips',
        'spine',
        'chest',
        'neck',
        'head',
        'leftUpperLeg',
        'leftLowerLeg',
        'leftFoot',
        'rightUpperLeg',
        'rightLowerLeg',
        'rightFoot',
      ],
    },
    <String, Object?>{
      'name': 'arms',
      'jointIds': <String>[
        'chest',
        'leftShoulder',
        'leftUpperArm',
        'leftLowerArm',
        'leftHand',
        'rightShoulder',
        'rightUpperArm',
        'rightLowerArm',
        'rightHand',
      ],
    },
  ],
};

Map<String, Object?> branchedNonHumanoidFixture() => <String, Object?>{
  'id': 'branched_nonhumanoid',
  'description':
      'Branched non-humanoid rig with duplicate display names, 1.5x scaled '
      'root, two palettes sharing trunk/limb joints.',
  'joints': <Map<String, Object?>>[
    fixtureJoint(
      id: 'fork_tip_left',
      name: 'ForkTip',
      path: 'Rig/Base/Trunk/LimbLeft/Fork/Tip',
      parentId: 'fork_left',
      translation: const [0, 0.25, 0],
      rotation: qRotZNeg90,
      tags: const ['tip', 'left'],
    ),
    fixtureJoint(
      id: 'trunk',
      name: 'Trunk',
      path: 'Rig/Base/Trunk',
      parentId: 'base',
      translation: const [0, 0.8, 0],
      tags: const ['trunk'],
    ),
    fixtureJoint(
      id: 'tail_tip',
      name: 'Tip',
      path: 'Rig/Base/Trunk/Tail/Tip',
      parentId: 'tail',
      translation: const [0, 0, -0.4],
      tags: const ['tip'],
    ),
    fixtureJoint(
      id: 'base',
      name: 'Base',
      path: 'Rig/Base',
      translation: const [0.5, 0, 0],
      rotation: qRotY90,
      scale: const [1.5, 1.5, 1.5],
      tags: const ['root'],
    ),
    fixtureJoint(
      id: 'limb_right',
      name: 'Limb',
      path: 'Rig/Base/Trunk/LimbRight',
      parentId: 'trunk',
      translation: const [0.4, 0.6, -0.1],
      rotation: qRotZNeg90,
      tags: const ['branch', 'right'],
    ),
    fixtureJoint(
      id: 'fork_left',
      name: 'Fork',
      path: 'Rig/Base/Trunk/LimbLeft/Fork',
      parentId: 'limb_left',
      translation: const [0, 0.3, 0],
      rotation: qRotYNeg90,
      tags: const ['branch', 'left'],
    ),
    fixtureJoint(
      id: 'tail',
      name: 'Tail',
      path: 'Rig/Base/Trunk/Tail',
      parentId: 'trunk',
      translation: const [0, 0.1, -0.5],
      rotation: qRotXNeg90,
      tags: const ['branch'],
    ),
    fixtureJoint(
      id: 'tip_left',
      name: 'Tip',
      path: 'Rig/Base/Trunk/LimbLeft/Tip',
      parentId: 'limb_left',
      translation: const [-0.5, 0, 0],
      rotation: qRotX90,
      tags: const ['tip', 'left'],
    ),
    fixtureJoint(
      id: 'limb_left',
      name: 'Limb',
      path: 'Rig/Base/Trunk/LimbLeft',
      parentId: 'trunk',
      translation: const [-0.4, 0.6, 0.1],
      rotation: qRotZ90,
      tags: const ['branch', 'left'],
    ),
    fixtureJoint(
      id: 'tip_right',
      name: 'Tip',
      path: 'Rig/Base/Trunk/LimbRight/Tip',
      parentId: 'limb_right',
      translation: const [0.5, 0, 0],
      rotation: qRotY90,
      tags: const ['tip', 'right'],
    ),
  ],
  'skinPalettes': <Map<String, Object?>>[
    <String, Object?>{
      'name': 'trunkSkin',
      'jointIds': <String>['base', 'trunk', 'limb_left', 'limb_right', 'tail'],
    },
    <String, Object?>{
      'name': 'canopySkin',
      'jointIds': <String>[
        'trunk',
        'limb_left',
        'fork_left',
        'fork_tip_left',
        'limb_right',
        'tip_right',
        'tail_tip',
      ],
    },
  ],
};

Map<String, Object?> duplicateNamesFixture() => <String, Object?>{
  'id': 'duplicate_names',
  'description':
      'Three branches with display name "Joint"; one unique name; full paths '
      'disambiguate.',
  'joints': <Map<String, Object?>>[
    fixtureJoint(
      id: 'middle',
      name: 'Joint',
      path: 'Rig/Root/Middle/Joint',
      parentId: 'root',
      translation: const [0, 1, 0],
    ),
    fixtureJoint(id: 'root', name: 'Root', path: 'Rig/Root'),
    fixtureJoint(
      id: 'left_unique',
      name: 'Unique',
      path: 'Rig/Root/Left/Joint/Unique',
      parentId: 'left',
      translation: const [0, 0.2, 0],
    ),
    fixtureJoint(
      id: 'right',
      name: 'Joint',
      path: 'Rig/Root/Right/Joint',
      parentId: 'root',
      translation: const [0, 0, 1],
    ),
    fixtureJoint(
      id: 'left',
      name: 'Joint',
      path: 'Rig/Root/Left/Joint',
      parentId: 'root',
      translation: const [1, 0, 0],
      rotation: qRotZ90,
    ),
  ],
  'skinPalettes': <Map<String, Object?>>[
    <String, Object?>{
      'name': 'all',
      'jointIds': <String>['root', 'left', 'left_unique', 'middle', 'right'],
    },
  ],
};
