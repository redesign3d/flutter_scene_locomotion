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
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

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

double _float32(double value) {
  final data = ByteData(4)..setFloat32(0, value, Endian.big);
  return data.getFloat32(0, Endian.big);
}

List<double> _quatMultiply(List<double> a, List<double> b) {
  final ax = a[0], ay = a[1], az = a[2], aw = a[3];
  final bx = b[0], by = b[1], bz = b[2], bw = b[3];
  final x = aw * bx + ax * bw + ay * bz - az * by;
  final y = aw * by - ax * bz + ay * bw + az * bx;
  final z = aw * bz + ax * by - ay * bx + az * bw;
  final w = aw * bw - ax * bx - ay * by - az * bz;
  final norm = math.sqrt(x * x + y * y + z * z + w * w);
  return <double>[x / norm, y / norm, z / norm, w / norm];
}

List<double> _rotatedByDegrees(List<double> rotation, double degrees) {
  final half = degrees * math.pi / 180 / 2;
  return _quatMultiply(rotation, <double>[
    0,
    0,
    math.sin(half),
    math.cos(half),
  ]);
}

List<SkeletonJointInput> _replaceRestInput(
  List<SkeletonJointInput> joints,
  String id, {
  List<double>? translation,
  List<double>? rotation,
  List<double>? scale,
}) {
  return <SkeletonJointInput>[
    for (final joint in joints)
      if (joint.id == id)
        SkeletonJointInput(
          id: joint.id,
          name: joint.name,
          path: joint.path,
          parentId: joint.parentId,
          restTranslation: translation ?? joint.restTranslation,
          restRotation: rotation ?? joint.restRotation,
          restScale: scale ?? joint.restScale,
          tags: joint.tags,
        )
      else
        joint,
  ];
}

bool _sameList(List<double> a, List<double> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

Map<String, Object?> _quaternionRoundTripEvidence() {
  SkeletonDefinition buildOne(List<double> rotation) {
    return SkeletonDefinition.build(
      joints: <SkeletonJointInput>[
        SkeletonJointInput(
          id: 'root',
          name: 'Root',
          path: 'Root',
          restTranslation: const <double>[0, 0, 0],
          restRotation: rotation,
          restScale: const <double>[1, 1, 1],
        ),
      ],
    );
  }

  bool idempotent(List<double> rotation) {
    final built = buildOne(rotation);
    final json1 = jsonEncode(built.toJson());
    final rebuilt = SkeletonDefinition.fromJson(
      jsonDecode(json1) as Map<String, Object?>,
    );
    final json2 = jsonEncode(rebuilt.toJson());
    return json1 == json2 &&
        rebuilt.fingerprint == built.fingerprint &&
        _sameList(rebuilt[0].restRotation, built[0].restRotation);
  }

  final known = <List<double>>[
    <double>[
      0.5050690295939699,
      0.5337461005479683,
      0.43968226594909016,
      -0.5164299376534217,
    ],
    <double>[
      -0.25804635202040216,
      0.606631644974029,
      -0.33978473828885725,
      -0.6707879390321796,
    ],
    <double>[1, 0, 0, 1e-16],
    <double>[0.7071067811865476, 0.7071067811865476, 0, -1e-16],
    qRotZ90,
  ];
  final knownEvidence = <Map<String, Object?>>[];
  for (final q in known) {
    final built = buildOne(q);
    knownEvidence.add(<String, Object?>{
      'input': q,
      'stored': List<double>.of(built[0].restRotation),
      'fingerprint': built.fingerprint,
      'roundTripIdempotent': idempotent(q),
    });
  }

  final random = math.Random(0x5EED003);
  var randomCases = 0;
  var randomIdempotent = 0;
  for (var i = 0; i < 128; i++) {
    final raw = <double>[
      for (var k = 0; k < 4; k++) random.nextDouble() * 2 - 1,
    ];
    final norm = math.sqrt(
      raw[0] * raw[0] + raw[1] * raw[1] + raw[2] * raw[2] + raw[3] * raw[3],
    );
    final unit = <double>[for (final x in raw) x / norm];
    randomCases += 1;
    if (idempotent(unit)) randomIdempotent += 1;
  }

  final base = known.first;
  final scaled = <double>[for (final x in base) x * 1.00005];
  final builtScaled = buildOne(scaled);
  final storedScaled = builtScaled[0].restRotation;
  final scaledNorm = math.sqrt(
    storedScaled[0] * storedScaled[0] +
        storedScaled[1] * storedScaled[1] +
        storedScaled[2] * storedScaled[2] +
        storedScaled[3] * storedScaled[3],
  );
  final scaledJson1 = jsonEncode(builtScaled.toJson());
  final scaledRebuilt = SkeletonDefinition.fromJson(
    jsonDecode(scaledJson1) as Map<String, Object?>,
  );
  return <String, Object?>{
    'randomUnitCases': randomCases,
    'randomUnitIdempotent': randomIdempotent,
    'known': knownEvidence,
    'nonUnitNormalizedOnce': <String, Object?>{
      'inputScale': 1.00005,
      'stored': List<double>.of(storedScaled),
      'normDeltaFrom1': (scaledNorm - 1).abs(),
      'roundTripIdempotent':
          jsonEncode(scaledRebuilt.toJson()) == scaledJson1 &&
          scaledRebuilt.fingerprint == builtScaled.fingerprint,
    },
  };
}

Map<String, Object?> _compatibilityEvidence() {
  final fixture = loadFixture('humanoid_scaled_root');
  final baseline = fixture.build();

  Map<String, Object?> reportSummary(
    SkeletonCompatibility report, {
    required bool requireOk,
  }) => <String, Object?>{
    'compatible': report.compatible,
    'requiresRetargeting': report.requiresRetargeting,
    'diagnosticsCount': report.diagnostics.length,
    'diagnosticCodes': <String>[
      for (final diagnostic in report.diagnostics) diagnostic.code,
    ],
    'maxRestTranslationDelta': report.maxRestTranslationDelta,
    'maxRestRotationDegrees': report.maxRestRotationDegrees,
    'maxRestScaleDelta': report.maxRestScaleDelta,
    'requireCompatibleOk': requireOk,
  };

  bool requireOk(SkeletonDefinition expected, SkeletonDefinition other) {
    try {
      expected.requireCompatible(other);
      return true;
    } on SceneLocomotionException {
      return false;
    }
  }

  final quantizedJoints = <SkeletonJointInput>[
    for (final joint in fixture.joints)
      SkeletonJointInput(
        id: joint.id,
        name: joint.name,
        path: joint.path,
        parentId: joint.parentId,
        restTranslation: <double>[
          for (final value in joint.restTranslation) _float32(value),
        ],
        restRotation: <double>[
          for (final value in joint.restRotation) _float32(value),
        ],
        restScale: <double>[
          for (final value in joint.restScale) _float32(value),
        ],
        tags: joint.tags,
      ),
  ];
  final quantized = SkeletonDefinition.build(
    joints: quantizedJoints,
    skinPalettes: fixture.palettes,
  );
  final quantizedReport = baseline.compareCompatibility(quantized);

  final at015 = SkeletonDefinition.build(
    joints: _replaceRestInput(
      fixture.joints,
      'chest',
      translation: const <double>[0, 0.15, 0],
    ),
    skinPalettes: fixture.palettes,
  );
  final at015f = SkeletonDefinition.build(
    joints: _replaceRestInput(
      fixture.joints,
      'chest',
      translation: <double>[0, _float32(0.15), 0],
    ),
    skinPalettes: fixture.palettes,
  );
  final report015 = at015.compareCompatibility(at015f);

  final at030f = SkeletonDefinition.build(
    joints: _replaceRestInput(
      fixture.joints,
      'chest',
      translation: const <double>[0, 0.3000000119, 0],
    ),
    skinPalettes: fixture.palettes,
  );
  final report030 = baseline.compareCompatibility(at030f);

  final spine = baseline[baseline.indexOfId('spine')!];
  final within = SkeletonDefinition.build(
    joints: _replaceRestInput(
      _replaceRestInput(
        _replaceRestInput(
          fixture.joints,
          'chest',
          translation: const <double>[0.00005, 0.3, 0],
        ),
        'spine',
        rotation: _rotatedByDegrees(spine.restRotation, 0.04),
      ),
      'head',
      scale: const <double>[1.00005, 1, 1],
    ),
    skinPalettes: fixture.palettes,
  );
  final withinReport = baseline.compareCompatibility(within);

  final overTranslation = baseline.compareCompatibility(
    SkeletonDefinition.build(
      joints: _replaceRestInput(
        fixture.joints,
        'chest',
        translation: const <double>[0.0002, 0.3, 0],
      ),
      skinPalettes: fixture.palettes,
    ),
  );
  final overRotation = baseline.compareCompatibility(
    SkeletonDefinition.build(
      joints: _replaceRestInput(
        fixture.joints,
        'spine',
        rotation: _rotatedByDegrees(spine.restRotation, 0.06),
      ),
      skinPalettes: fixture.palettes,
    ),
  );
  final overScale = baseline.compareCompatibility(
    SkeletonDefinition.build(
      joints: _replaceRestInput(
        fixture.joints,
        'head',
        scale: const <double>[1.0002, 1, 1],
      ),
      skinPalettes: fixture.palettes,
    ),
  );
  final materialTranslationSkeleton = SkeletonDefinition.build(
    joints: _replaceRestInput(
      fixture.joints,
      'chest',
      translation: const <double>[0, 0.55, 0],
    ),
    skinPalettes: fixture.palettes,
  );
  final materialTranslation = baseline.compareCompatibility(
    materialTranslationSkeleton,
  );
  final materialRotation = baseline.compareCompatibility(
    SkeletonDefinition.build(
      joints: _replaceRestInput(
        fixture.joints,
        'spine',
        rotation: _rotatedByDegrees(spine.restRotation, 30),
      ),
      skinPalettes: fixture.palettes,
    ),
  );
  final materialScale = baseline.compareCompatibility(
    SkeletonDefinition.build(
      joints: _replaceRestInput(
        fixture.joints,
        'head',
        scale: const <double>[1.25, 1, 1],
      ),
      skinPalettes: fixture.palettes,
    ),
  );

  return <String, Object?>{
    'tolerances': <String, Object?>{
      'translationMetres':
          SkeletonDefinition.compatibilityTranslationToleranceMetres,
      'rotationDegrees':
          SkeletonDefinition.compatibilityRotationToleranceDegrees,
      'scale': SkeletonDefinition.compatibilityScaleTolerance,
    },
    'float32QuantizedWholeRig': <String, Object?>{
      'fingerprintChanged': quantized.fingerprint != baseline.fingerprint,
      ...reportSummary(
        quantizedReport,
        requireOk: requireOk(baseline, quantized),
      ),
    },
    'translation015VsFloat32': <String, Object?>{
      'float32Of015': _float32(0.15),
      'fingerprintChanged': at015f.fingerprint != at015.fingerprint,
      ...reportSummary(report015, requireOk: requireOk(at015, at015f)),
    },
    'translation030Vs03000000119': <String, Object?>{
      'fingerprintChanged': at030f.fingerprint != baseline.fingerprint,
      ...reportSummary(report030, requireOk: requireOk(baseline, at030f)),
    },
    'withinBudgets': reportSummary(
      withinReport,
      requireOk: requireOk(baseline, within),
    ),
    'justOverTranslation': reportSummary(overTranslation, requireOk: false),
    'justOverRotation': reportSummary(overRotation, requireOk: false),
    'justOverScale': reportSummary(overScale, requireOk: false),
    'materialTranslation025m': reportSummary(
      materialTranslation,
      requireOk: requireOk(baseline, materialTranslationSkeleton),
    ),
    'materialRotation30deg': reportSummary(materialRotation, requireOk: false),
    'materialScale025': reportSummary(materialScale, requireOk: false),
  };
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
  final humanoidNoPalette = SkeletonDefinition.build(
    joints: humanoidFixture.joints,
  );
  final renamedHead = SkeletonDefinition.build(
    joints: <SkeletonJointInput>[
      for (final joint in humanoidFixture.joints)
        if (joint.id == 'head')
          SkeletonJointInput(
            id: 'head_v2',
            name: joint.name,
            path: joint.path,
            parentId: joint.parentId,
            restTranslation: joint.restTranslation,
            restRotation: joint.restRotation,
            restScale: joint.restScale,
            tags: joint.tags,
          )
        else
          joint,
    ],
  );
  negativeDiagnostics['incompatible_topology_ids'] = _captureDiagnostics(
    () => humanoidNoPalette.requireCompatible(renamedHead),
  );
  final reducedHead = SkeletonDefinition.build(
    joints: <SkeletonJointInput>[
      for (final joint in humanoidFixture.joints)
        if (joint.id != 'head') joint,
    ],
  );
  negativeDiagnostics['incompatible_topology_count'] = _captureDiagnostics(
    () => humanoidNoPalette.requireCompatible(reducedHead),
  );

  final evidence = <String, Object?>{
    'fixtures': fixtures,
    'handChain': _handChainEvidence(),
    'restTransformBetween': between,
    'scaleAwareBoundary': scaleBoundary,
    'quaternionRoundTrip': _quaternionRoundTripEvidence(),
    'compatibility': _compatibilityEvidence(),
    'negativeDiagnostics': negativeDiagnostics,
  };
  stdout.writeln(const JsonEncoder.withIndent('  ').convert(evidence));
}
