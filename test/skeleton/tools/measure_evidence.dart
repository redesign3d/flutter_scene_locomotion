// Reproducible SL-003 measurement + negative diagnostic snapshot emitter.
//
// Run from the repository root:
//   fvm dart run test/skeleton/tools/measure_evidence.dart
//
// All numeric values and diagnostic snapshots in docs/verification/SL-003.md
// come from this script. Rest-world reference values are computed by the
// independent row-major implementation in test/skeleton/reference_math.dart.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:scene_locomotion/src/core/diagnostics.dart';
import 'package:scene_locomotion/src/skeleton/skeleton_definition.dart';

import '../fixture_io.dart';
import '../reference_math.dart';

const List<double> _identityQuaternion = <double>[0, 0, 0, 1];
const List<double> _identityMatrix = <double>[
  1, 0, 0, 0, //
  0, 1, 0, 0, //
  0, 0, 1, 0, //
  0, 0, 0, 1, //
];
const List<double> _childLocalMatrix = <double>[
  1, 0, 0, 0, //
  0, 1, 0, 0, //
  0, 0, 1, 0, //
  1, 0, 0, 1, //
];

SkeletonJointInput _joint(
  String id, {
  String? path,
  String? parentId,
  List<double> translation = const <double>[0, 0, 0],
  List<double> rotation = _identityQuaternion,
  List<double> scale = const <double>[1, 1, 1],
}) => SkeletonJointInput(
  id: id,
  name: id,
  path: path ?? 'Rig/$id',
  parentId: parentId,
  restTranslation: translation,
  restRotation: rotation,
  restScale: scale,
);

List<Map<String, Object?>> _captureDiagnostics(void Function() action) {
  try {
    action();
  } on SceneLocomotionException catch (error) {
    return <Map<String, Object?>>[
      for (final diagnostic in error.diagnostics) diagnostic.toJson(),
    ];
  }
  throw StateError('Expected SceneLocomotionException but none was thrown.');
}

Map<String, Object?> _fixtureEvidence(String id) {
  final fixture = loadFixture(id);
  final skeleton = fixture.build();
  final joints = (fixture.json['joints']! as List).cast<Map<String, Object?>>();
  final referenceWorlds = referenceRestWorldsRowMajor(joints);
  var worstWorldDelta = 0.0;
  for (final joint in skeleton.joints) {
    final expected = rowMajorToColumnMajor(referenceWorlds[joint.id]!);
    worstWorldDelta = math.max(
      worstWorldDelta,
      maxMatrixDelta(skeleton.restWorldMatrix(joint.index), expected),
    );
  }
  var worstIbmDelta = 0.0;
  var worstIbmResidual = 0.0;
  for (final palette in skeleton.skinPalettes) {
    for (var k = 0; k < palette.jointIndices.length; k++) {
      final idOfJoint = skeleton[palette.jointIndices[k]].id;
      final referenceWorld = rowMajorToColumnMajor(referenceWorlds[idOfJoint]!);
      final referenceIbm = rowMajorToColumnMajor(
        inverseAffineRowMajor(referenceWorlds[idOfJoint]!),
      );
      final ibm = palette.inverseBindMatrices[k];
      worstIbmDelta = math.max(
        worstIbmDelta,
        maxMatrixDelta(ibm, referenceIbm),
      );
      final residual = multiplyColumnMajor(referenceWorld, ibm);
      worstIbmResidual = math.max(
        worstIbmResidual,
        maxMatrixDelta(residual, identityColumnMajor),
      );
    }
  }
  final evidence = <String, Object?>{
    'fingerprint': skeleton.fingerprint,
    'jointCount': skeleton.jointCount,
    'canonicalOrder': <String>[for (final joint in skeleton.joints) joint.id],
    'sourceToRuntime': List<int>.of(skeleton.sourceToRuntime),
    'paletteNames': <String>[
      for (final palette in skeleton.skinPalettes) palette.name,
    ],
    'worstRestWorldDeltaVsReference': worstWorldDelta,
    'worstIbmDeltaVsReference': worstIbmDelta,
    'worstWorldTimesIbmResidual': worstIbmResidual,
    'rootJointId': skeleton[0].id,
    'rootRestWorldMatrix': List<double>.of(skeleton.restWorldMatrix(0)),
  };
  if (skeleton.indexOfId('hips') != null) {
    final hips = skeleton.indexOfId('hips')!;
    evidence['hipsRestWorldMatrix'] = List<double>.of(
      skeleton.restWorldMatrix(hips),
    );
  }
  return evidence;
}

Map<String, Object?> _handChainEvidence() {
  const rootIbm = <double>[
    0, -0.5, 0, 0, //
    0.5, 0, 0, 0, //
    0, 0, 0.5, 0, //
    -1, 0.5, -1.5, 1, //
  ];
  const expected = <String, List<double>>{
    'root': <double>[0, 2, 0, 0, -2, 0, 0, 0, 0, 0, 2, 0, 1, 2, 3, 1],
    'child': <double>[0, 2, 0, 0, -2, 0, 0, 0, 0, 0, 2, 0, -1, 2, 3, 1],
    'grandchild': <double>[
      0, 2, 0, 0, //
      0, 0, 2, 0, //
      2, 0, 0, 0, //
      -1, 4, 3, 1, //
    ],
  };
  final skeleton = SkeletonDefinition.build(
    joints: const <SkeletonJointInput>[
      SkeletonJointInput(
        id: 'root',
        name: 'Root',
        path: 'Root',
        restTranslation: <double>[1, 2, 3],
        restRotation: qRotZ90,
        restScale: <double>[2, 2, 2],
      ),
      SkeletonJointInput(
        id: 'child',
        name: 'Child',
        path: 'Root/Child',
        parentId: 'root',
        restTranslation: <double>[0, 1, 0],
        restRotation: qIdentity,
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'grandchild',
        name: 'Grandchild',
        path: 'Root/Child/Grandchild',
        parentId: 'child',
        restTranslation: <double>[1, 0, 0],
        restRotation: qRotX90,
        restScale: <double>[1, 1, 1],
      ),
    ],
    skinPalettes: const <SkinPaletteInput>[
      SkinPaletteInput(
        name: 'probe',
        jointIds: <String>['root'],
        inverseBindMatrices: <List<double>>[rootIbm],
      ),
    ],
  );
  final rootProduct = multiplyColumnMajor(skeleton.restWorldMatrix(0), rootIbm);
  return <String, Object?>{
    'joints': <String, Object?>{
      for (final joint in skeleton.joints)
        joint.id: <String, Object?>{
          'maxAbsDeltaVsLiteral': maxMatrixDelta(
            skeleton.restWorldMatrix(joint.index),
            expected[joint.id]!,
          ),
          'measured': List<double>.of(skeleton.restWorldMatrix(joint.index)),
        },
    },
    'rootIbmDeltaVsLiteral': maxMatrixDelta(
      skeleton.skinPalettes.single.inverseBindMatrices.single,
      rootIbm,
    ),
    'rootWorldTimesIbmResidual': maxMatrixDelta(
      rootProduct,
      identityColumnMajor,
    ),
  };
}

Map<String, Object?> _betweenEvidence(
  SkeletonDefinition skeleton,
  Map<String, Object?> fixtureJson,
  String fromId,
  String toId,
) {
  final referenceWorlds = referenceRestWorldsRowMajor(
    (fixtureJson['joints']! as List).cast<Map<String, Object?>>(),
  );
  final fromIndex = skeleton.indexOfId(fromId)!;
  final toIndex = skeleton.indexOfId(toId)!;
  final between = skeleton.restTransformBetween(fromIndex, toIndex);
  final expected = rowMajorToColumnMajor(
    multiplyRowMajor(
      inverseAffineRowMajor(referenceWorlds[fromId]!),
      referenceWorlds[toId]!,
    ),
  );
  final product = multiplyColumnMajor(
    skeleton.restWorldMatrix(fromIndex),
    between,
  );
  return <String, Object?>{
    'from': fromId,
    'to': toId,
    'matrix': List<double>.of(between),
    'deltaVsReference': maxMatrixDelta(between, expected),
    'worldTimesBetweenVsToWorldDelta': maxMatrixDelta(
      product,
      skeleton.restWorldMatrix(toIndex),
    ),
  };
}

void main() {
  final fixtures = <String, Object?>{
    for (final id in <String>[
      'humanoid_scaled_root',
      'branched_nonhumanoid',
      'duplicate_names',
    ])
      id: _fixtureEvidence(id),
  };

  final humanoidFixture = loadFixture('humanoid_scaled_root');
  final humanoid = humanoidFixture.build();
  final duplicateFixture = loadFixture('duplicate_names');
  final duplicateSkeleton = duplicateFixture.build();

  final between = <String, Object?>{
    'humanoid_leftHand_to_rightHand': _betweenEvidence(
      humanoid,
      humanoidFixture.json,
      'leftHand',
      'rightHand',
    ),
    'duplicate_left_to_left_unique': _betweenEvidence(
      duplicateSkeleton,
      duplicateFixture.json,
      'left',
      'left_unique',
    ),
  };

  final scaleBoundary = <String, Object?>{};
  for (final scale in <double>[1e-4, 1e-5, 2e-12, 1e4]) {
    final skeleton = SkeletonDefinition.build(
      joints: <SkeletonJointInput>[
        _joint('root', path: 'Root', scale: <double>[scale, scale, scale]),
        _joint(
          'child',
          path: 'Root/Child',
          parentId: 'root',
          translation: const <double>[1, 0, 0],
        ),
      ],
    );
    final betweenMatrix = skeleton.restTransformBetween(0, 1);
    final product = multiplyColumnMajor(
      skeleton.restWorldMatrix(0),
      betweenMatrix,
    );
    scaleBoundary[scale.toString()] = <String, Object?>{
      'betweenDeltaVsChildLocal': maxMatrixDelta(
        betweenMatrix,
        _childLocalMatrix,
      ),
      'worldTimesBetweenVsChildWorldDelta': maxMatrixDelta(
        product,
        skeleton.restWorldMatrix(1),
      ),
    };
  }

  final overflowSkeleton = SkeletonDefinition.build(
    joints: <SkeletonJointInput>[
      _joint(
        'root',
        path: 'Armature/Root',
        scale: const <double>[1e300, 1e300, 1e300],
      ),
      _joint(
        'child',
        path: 'Armature/Root/Child',
        parentId: 'root',
        translation: const <double>[1, 0, 0],
      ),
    ],
  );
  final negativeDiagnostics = <String, Object?>{
    'empty': _captureDiagnostics(
      () => SkeletonDefinition.build(joints: const <SkeletonJointInput>[]),
    ),
    'duplicate_id': _captureDiagnostics(
      () => SkeletonDefinition.build(
        joints: <SkeletonJointInput>[
          _joint('a', path: 'Rig/A'),
          _joint('a', path: 'Rig/Other'),
        ],
      ),
    ),
    'duplicate_path': _captureDiagnostics(
      () => SkeletonDefinition.build(
        joints: <SkeletonJointInput>[
          _joint('a', path: 'Rig/x'),
          _joint('b', path: 'Rig/x'),
        ],
      ),
    ),
    'missing_parent': _captureDiagnostics(
      () => SkeletonDefinition.build(
        joints: <SkeletonJointInput>[
          _joint('root', path: 'Rig/Root'),
          _joint('child', path: 'Rig/Root/Child', parentId: 'missing'),
        ],
      ),
    ),
    'cycle_self': _captureDiagnostics(
      () => SkeletonDefinition.build(
        joints: <SkeletonJointInput>[_joint('a', parentId: 'a')],
      ),
    ),
    'cycle_two': _captureDiagnostics(
      () => SkeletonDefinition.build(
        joints: <SkeletonJointInput>[
          _joint('a', path: 'Rig/A', parentId: 'b'),
          _joint('b', path: 'Rig/B', parentId: 'a'),
        ],
      ),
    ),
    'invalid_trs': _captureDiagnostics(
      () => SkeletonDefinition.build(
        joints: <SkeletonJointInput>[
          _joint('a', translation: const <double>[1, 2]),
        ],
      ),
    ),
    'invalid_rotation': _captureDiagnostics(
      () => SkeletonDefinition.build(
        joints: <SkeletonJointInput>[
          _joint('a', rotation: const <double>[0, 0, 0, 2]),
        ],
      ),
    ),
    'singular_scale': _captureDiagnostics(
      () => SkeletonDefinition.build(
        joints: <SkeletonJointInput>[
          _joint('a', scale: const <double>[1, 0, 1]),
        ],
      ),
    ),
    'duplicate_with_missing_parent': _captureDiagnostics(
      () => SkeletonDefinition.build(
        joints: <SkeletonJointInput>[
          _joint('a', path: 'Rig/A'),
          _joint('a', path: 'Rig/Other', parentId: 'missing'),
        ],
      ),
    ),
    'duplicate_with_cycle': _captureDiagnostics(
      () => SkeletonDefinition.build(
        joints: <SkeletonJointInput>[
          _joint('a', path: 'Rig/A'),
          _joint('a', path: 'Rig/Other'),
          _joint('x', path: 'Rig/X', parentId: 'y'),
          _joint('y', path: 'Rig/Y', parentId: 'x'),
        ],
      ),
    ),
    'duplicate_parent_ambiguous': _captureDiagnostics(
      () => SkeletonDefinition.build(
        joints: <SkeletonJointInput>[
          _joint('a', path: 'Rig/A'),
          _joint('a', path: 'Rig/Other'),
          _joint('child', path: 'Rig/Child', parentId: 'a'),
        ],
      ),
    ),
    'palette_unknown': _captureDiagnostics(
      () => SkeletonDefinition.build(
        joints: <SkeletonJointInput>[_joint('a')],
        skinPalettes: const <SkinPaletteInput>[
          SkinPaletteInput(
            name: 'skin',
            jointIds: <String>['a', 'ghost'],
            inverseBindMatrices: <List<double>>[
              _identityMatrix,
              _identityMatrix,
            ],
          ),
        ],
      ),
    ),
    'palette_duplicate': _captureDiagnostics(
      () => SkeletonDefinition.build(
        joints: <SkeletonJointInput>[_joint('a')],
        skinPalettes: const <SkinPaletteInput>[
          SkinPaletteInput(
            name: 'skin',
            jointIds: <String>['a', 'a'],
            inverseBindMatrices: <List<double>>[
              _identityMatrix,
              _identityMatrix,
            ],
          ),
        ],
      ),
    ),
    'palette_length': _captureDiagnostics(
      () => SkeletonDefinition.build(
        joints: <SkeletonJointInput>[_joint('a')],
        skinPalettes: const <SkinPaletteInput>[
          SkinPaletteInput(
            name: 'skin',
            jointIds: <String>['a'],
            inverseBindMatrices: <List<double>>[],
          ),
        ],
      ),
    ),
    'matrix_nonaffine': _captureDiagnostics(
      () => SkeletonDefinition.build(
        joints: <SkeletonJointInput>[_joint('a')],
        skinPalettes: <SkinPaletteInput>[
          SkinPaletteInput(
            name: 'skin',
            jointIds: const <String>['a'],
            inverseBindMatrices: <List<double>>[
              List<double>.of(_identityMatrix)..[11] = 1,
            ],
          ),
        ],
      ),
    ),
    'matrix_singular': _captureDiagnostics(
      () => SkeletonDefinition.build(
        joints: <SkeletonJointInput>[_joint('a')],
        skinPalettes: const <SkinPaletteInput>[
          SkinPaletteInput(
            name: 'skin',
            jointIds: <String>['a'],
            inverseBindMatrices: <List<double>>[
              <double>[1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1],
            ],
          ),
        ],
      ),
    ),
    'matrix_shear': _captureDiagnostics(
      () => SkeletonDefinition.build(
        joints: <SkeletonJointInput>[_joint('a')],
        skinPalettes: const <SkinPaletteInput>[
          SkinPaletteInput(
            name: 'skin',
            jointIds: <String>['a'],
            inverseBindMatrices: <List<double>>[
              <double>[1, 0, 0, 0, 0.5, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1],
            ],
          ),
        ],
      ),
    ),
    'ambiguous_name': _captureDiagnostics(
      () => duplicateSkeleton.resolveName('Joint'),
    ),
  };

  final branchedFixture = loadFixture('branched_nonhumanoid');
  final branched = branchedFixture.build();
  final reparented = SkeletonDefinition.build(
    joints: <SkeletonJointInput>[
      for (final joint in branchedFixture.joints)
        if (joint.id == 'tip_left')
          SkeletonJointInput(
            id: joint.id,
            name: joint.name,
            path: joint.path,
            parentId: 'trunk',
            restTranslation: joint.restTranslation,
            restRotation: joint.restRotation,
            restScale: joint.restScale,
            tags: joint.tags,
          )
        else
          joint,
    ],
    skinPalettes: branchedFixture.palettes,
  );
  negativeDiagnostics['incompatible_parent'] = _captureDiagnostics(
    () => branched.requireCompatible(reparented),
  );
  final movedChest = SkeletonDefinition.build(
    joints: <SkeletonJointInput>[
      for (final joint in humanoidFixture.joints)
        if (joint.id == 'chest')
          SkeletonJointInput(
            id: joint.id,
            name: joint.name,
            path: joint.path,
            parentId: joint.parentId,
            restTranslation: const <double>[0, 0.55, 0],
            restRotation: joint.restRotation,
            restScale: joint.restScale,
            tags: joint.tags,
          )
        else
          joint,
    ],
    skinPalettes: humanoidFixture.palettes,
  );
  negativeDiagnostics['incompatible_rest'] = _captureDiagnostics(
    () => humanoid.requireCompatible(movedChest),
  );
  negativeDiagnostics['non_invertible_rest_transform'] = _captureDiagnostics(
    () => overflowSkeleton.restTransformBetween(0, 1),
  );

  final evidence = <String, Object?>{
    'fixtures': fixtures,
    'handChain': _handChainEvidence(),
    'restTransformBetween': between,
    'scaleAwareBoundary': scaleBoundary,
    'negativeDiagnostics': negativeDiagnostics,
  };
  stdout.writeln(const JsonEncoder.withIndent('  ').convert(evidence));
}
