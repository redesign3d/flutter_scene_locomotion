import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'reference_math.dart';

const List<double> identityQuaternion = <double>[0, 0, 0, 1];
const List<double> identityBind = <double>[
  1, 0, 0, 0, //
  0, 1, 0, 0, //
  0, 0, 1, 0, //
  0, 0, 0, 1, //
];

SkeletonJointInput joint(
  String id, {
  String? name,
  String? path,
  String? parentId,
  List<double> translation = const <double>[0, 0, 0],
  List<double> rotation = identityQuaternion,
  List<double> scale = const <double>[1, 1, 1],
  List<String> tags = const <String>[],
}) => SkeletonJointInput(
  id: id,
  name: name ?? id,
  path: path ?? 'Rig/$id',
  parentId: parentId,
  restTranslation: translation,
  restRotation: rotation,
  restScale: scale,
  tags: tags,
);

SceneLocomotionException _captureFailure(void Function() action) {
  try {
    action();
  } on SceneLocomotionException catch (error) {
    return error;
  }
  fail('Expected SceneLocomotionException');
}

SceneLocomotionException _expectDiagnostic(
  void Function() action, {
  required String code,
  String stage = 'skeleton',
  String? nodeId,
  String? fieldPath,
  String? resourceId,
  String? messageContains,
  String? remediationContains,
  bool expectNodeIdAbsent = false,
  bool expectResourceIdAbsent = false,
}) {
  final failure = _captureFailure(action);
  expect(failure.diagnostics, isNotEmpty);
  final diagnostic = failure.diagnostics.first;
  expect(diagnostic.code, code);
  expect(diagnostic.stage, stage);
  expect(diagnostic.severity, DiagnosticSeverity.error);
  if (expectNodeIdAbsent) {
    expect(diagnostic.nodeId, isNull);
  } else if (nodeId != null) {
    expect(diagnostic.nodeId, nodeId);
  }
  if (expectResourceIdAbsent) {
    expect(diagnostic.resourceId, isNull);
  } else if (resourceId != null) {
    expect(diagnostic.resourceId, resourceId);
  }
  if (fieldPath != null) {
    expect(diagnostic.fieldPath, fieldPath);
  }
  if (messageContains != null) {
    expect(diagnostic.message, contains(messageContains));
  }
  if (remediationContains != null) {
    expect(diagnostic.remediation, contains(remediationContains));
  }
  return failure;
}

void main() {
  group('SL-003 skeleton structural validation', () {
    test('empty joint list is rejected', () {
      _expectDiagnostic(
        () => SkeletonDefinition.build(joints: const <SkeletonJointInput>[]),
        code: 'skeleton.empty',
        fieldPath: 'joints',
        remediationContains: 'root joint',
      );
    });

    test('empty ids and paths are rejected', () {
      _expectDiagnostic(
        () => SkeletonDefinition.build(joints: <SkeletonJointInput>[joint('')]),
        code: 'skeleton.invalid_id',
        fieldPath: 'joints[0].id',
        expectNodeIdAbsent: true,
      );
      _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[joint('a', path: '')],
        ),
        code: 'skeleton.invalid_path',
        nodeId: 'a',
        fieldPath: 'joints[0].path',
      );
    });

    test('duplicate ids and paths are rejected', () {
      final duplicateId = _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            joint('a'),
            joint('a', path: 'Rig/Other'),
          ],
        ),
        code: 'skeleton.duplicate_id',
        nodeId: 'a',
        fieldPath: 'joints[1].id',
        messageContains: 'first declared at joints[0]',
      );
      expect(duplicateId.diagnostics, hasLength(1));

      final duplicatePath = _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            joint('a', path: 'Rig/Shared'),
            joint('b', path: 'Rig/Shared'),
          ],
        ),
        code: 'skeleton.duplicate_path',
        nodeId: 'b',
        fieldPath: 'joints[1].path',
        messageContains: 'first declared at joints[0]',
      );
      expect(duplicatePath.diagnostics, hasLength(1));
    });

    test('missing parent is reported with exact snapshot', () {
      final failure = _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            joint('root', path: 'Rig/Root'),
            joint('child', path: 'Rig/Root/Child', parentId: 'missing'),
          ],
        ),
        code: 'skeleton.missing_parent',
        nodeId: 'child',
        fieldPath: 'joints[1].parentId',
        messageContains: 'references missing parent "missing"',
        remediationContains: 'existing joint id',
      );
      expect(failure.diagnostics.single.toJson(), <String, Object?>{
        'stage': 'skeleton',
        'code': 'skeleton.missing_parent',
        'severity': 'error',
        'message': 'Joint "child" references missing parent "missing".',
        'nodeId': 'child',
        'fieldPath': 'joints[1].parentId',
        'remediation':
            'Reference an existing joint id, or leave parentId null for a '
            'root joint.',
      });
      expect(failure.message, 'Invalid skeleton definition.');
    });

    test('self-parent and two-node cycles are rejected with snapshots', () {
      final selfCycle = _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[joint('a', parentId: 'a')],
        ),
        code: 'skeleton.cycle',
        nodeId: 'a',
        fieldPath: 'joints[0].parentId',
        messageContains: 'a -> a',
      );
      expect(
        selfCycle.diagnostics.single.message,
        'Joint parent cycle detected: a -> a.',
      );
      expect(selfCycle.diagnostics.single.toJson(), <String, Object?>{
        'stage': 'skeleton',
        'code': 'skeleton.cycle',
        'severity': 'error',
        'message': 'Joint parent cycle detected: a -> a.',
        'nodeId': 'a',
        'fieldPath': 'joints[0].parentId',
        'remediation':
            'Break the cycle by making one joint a root or pointing it at a '
            'joint outside the cycle.',
      });

      final twoCycle = _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            joint('a', path: 'Rig/A', parentId: 'b'),
            joint('b', path: 'Rig/B', parentId: 'a'),
          ],
        ),
        code: 'skeleton.cycle',
        nodeId: 'b',
        fieldPath: 'joints[1].parentId',
      );
      expect(
        twoCycle.diagnostics.single.message,
        'Joint parent cycle detected: b -> a -> b.',
      );
    });
  });

  group('SL-003 rest TRS validation', () {
    test('invalid translation and scale are rejected', () {
      _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            joint('a', translation: const <double>[1, 2]),
          ],
        ),
        code: 'skeleton.invalid_trs',
        nodeId: 'a',
        fieldPath: 'joints[0].restTranslation',
        messageContains: 'must contain 3 values, found 2',
      );
      _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            joint('a', translation: const <double>[0, double.nan, 0]),
          ],
        ),
        code: 'skeleton.invalid_trs',
        nodeId: 'a',
        fieldPath: 'joints[0].restTranslation[1]',
        messageContains: 'non-finite',
      );
      _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            joint('a', scale: const <double>[1, double.infinity, 1]),
          ],
        ),
        code: 'skeleton.invalid_trs',
        nodeId: 'a',
        fieldPath: 'joints[0].restScale[1]',
        messageContains: 'non-finite',
      );
      _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            joint('a', scale: const <double>[1, 0, 1]),
          ],
        ),
        code: 'skeleton.singular_transform',
        nodeId: 'a',
        fieldPath: 'joints[0].restScale[1]',
        messageContains: 'singular',
      );
    });

    test('invalid quaternions are rejected', () {
      _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            joint('a', rotation: const <double>[0, 0, 0]),
          ],
        ),
        code: 'skeleton.invalid_rotation',
        nodeId: 'a',
        fieldPath: 'joints[0].restRotation',
        messageContains: 'found 3',
      );
      _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            joint('a', rotation: const <double>[0, 0, 0, 0]),
          ],
        ),
        code: 'skeleton.invalid_rotation',
        nodeId: 'a',
        fieldPath: 'joints[0].restRotation',
        messageContains: 'expected unit length',
      );
      _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            joint('a', rotation: const <double>[0, 0, 0, 2]),
          ],
        ),
        code: 'skeleton.invalid_rotation',
        nodeId: 'a',
        fieldPath: 'joints[0].restRotation',
        messageContains: 'norm is 2.0',
      );
      _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            joint('a', rotation: const <double>[0, double.nan, 0, 1]),
          ],
        ),
        code: 'skeleton.invalid_rotation',
        nodeId: 'a',
        fieldPath: 'joints[0].restRotation[1]',
        messageContains: 'non-finite',
      );
    });

    test('multiple diagnostics accumulate in deterministic order', () {
      List<SkeletonJointInput> malformed() => <SkeletonJointInput>[
        joint(
          'a',
          translation: const <double>[1, 2],
          rotation: const <double>[0, 0, 0, 0],
        ),
        joint('b', scale: const <double>[1, 0, 1]),
      ];
      final first = _captureFailure(
        () => SkeletonDefinition.build(joints: malformed()),
      );
      final second = _captureFailure(
        () => SkeletonDefinition.build(joints: malformed()),
      );
      expect(
        first.diagnostics.map((diagnostic) => diagnostic.code).toList(),
        <String>[
          'skeleton.invalid_trs',
          'skeleton.invalid_rotation',
          'skeleton.singular_transform',
        ],
      );
      expect(
        first.diagnostics.map((diagnostic) => diagnostic.fieldPath).toList(),
        <String>[
          'joints[0].restTranslation',
          'joints[0].restRotation',
          'joints[1].restScale[1]',
        ],
      );
      expect(
        first.diagnostics.map((diagnostic) => diagnostic.toJson()).toList(),
        second.diagnostics.map((diagnostic) => diagnostic.toJson()).toList(),
      );
    });

    test('duplicate ids still report unambiguous missing parents', () {
      final failure = _captureFailure(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            joint('a', path: 'Rig/A'),
            joint('a', path: 'Rig/Other', parentId: 'missing'),
          ],
        ),
      );
      expect(
        failure.diagnostics.map((diagnostic) => diagnostic.code).toList(),
        <String>['skeleton.duplicate_id', 'skeleton.missing_parent'],
      );
      expect(failure.diagnostics[0].nodeId, 'a');
      expect(failure.diagnostics[0].fieldPath, 'joints[1].id');
      expect(failure.diagnostics[1].nodeId, 'a');
      expect(failure.diagnostics[1].fieldPath, 'joints[1].parentId');
      expect(
        failure.diagnostics[1].message,
        contains('references missing parent "missing"'),
      );
    });

    test('duplicate ids still report cycles among unambiguous joints', () {
      final failure = _captureFailure(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            joint('a', path: 'Rig/A'),
            joint('a', path: 'Rig/Other'),
            joint('x', path: 'Rig/X', parentId: 'y'),
            joint('y', path: 'Rig/Y', parentId: 'x'),
          ],
        ),
      );
      expect(
        failure.diagnostics.map((diagnostic) => diagnostic.code).toList(),
        <String>['skeleton.duplicate_id', 'skeleton.cycle'],
      );
      expect(failure.diagnostics[1].nodeId, 'y');
      expect(failure.diagnostics[1].fieldPath, 'joints[3].parentId');
      expect(
        failure.diagnostics[1].message,
        'Joint parent cycle detected: y -> x -> y.',
      );
    });

    test('parent reference to a duplicated id is reported as ambiguous', () {
      final failure = _captureFailure(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            joint('a', path: 'Rig/A'),
            joint('a', path: 'Rig/Other'),
            joint('child', path: 'Rig/Child', parentId: 'a'),
          ],
        ),
      );
      expect(
        failure.diagnostics.map((diagnostic) => diagnostic.code).toList(),
        <String>['skeleton.duplicate_id', 'skeleton.ambiguous_parent'],
      );
      final ambiguous = failure.diagnostics[1];
      expect(ambiguous.stage, 'skeleton');
      expect(ambiguous.severity, DiagnosticSeverity.error);
      expect(ambiguous.nodeId, 'child');
      expect(ambiguous.fieldPath, 'joints[2].parentId');
      expect(
        ambiguous.message,
        contains(
          'references parent id "a" that is duplicated '
          '(joints[0], joints[1])',
        ),
      );
      expect(ambiguous.remediation, contains('unique'));

      // Unambiguous parents elsewhere still resolve when duplicates exist.
      final resolved = _captureFailure(
        () => SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            joint('a', path: 'Rig/A'),
            joint('a', path: 'Rig/Other'),
            joint('b', path: 'Rig/B'),
            joint('child', path: 'Rig/Child', parentId: 'b'),
          ],
        ),
      );
      expect(
        resolved.diagnostics.map((diagnostic) => diagnostic.code).toList(),
        <String>['skeleton.duplicate_id'],
      );
    });
  });

  group('SL-003 skin palette validation', () {
    List<SkeletonJointInput> twoJoints() => <SkeletonJointInput>[
      joint('a', path: 'Rig/A'),
      joint(
        'b',
        path: 'Rig/B',
        parentId: 'a',
        translation: const <double>[1, 0, 0],
      ),
    ];

    test('empty palette and length mismatch are rejected', () {
      _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: twoJoints(),
          skinPalettes: const <SkinPaletteInput>[
            SkinPaletteInput(
              name: 'bad',
              jointIds: <String>[],
              inverseBindMatrices: <List<double>>[],
            ),
          ],
        ),
        code: 'skeleton.invalid_palette',
        resourceId: 'bad',
        fieldPath: 'skinPalettes[0].jointIds',
        messageContains: 'contains no joints',
      );
      _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: twoJoints(),
          skinPalettes: const <SkinPaletteInput>[
            SkinPaletteInput(
              name: 'bad',
              jointIds: <String>['a'],
              inverseBindMatrices: <List<double>>[],
            ),
          ],
        ),
        code: 'skeleton.palette_length_mismatch',
        resourceId: 'bad',
        fieldPath: 'skinPalettes[0].inverseBindMatrices',
        messageContains: '1 joint id(s) but 0 inverse bind',
      );
    });

    test(
      'unknown palette joint ids and duplicate palette joints are rejected',
      () {
        _expectDiagnostic(
          () => SkeletonDefinition.build(
            joints: twoJoints(),
            skinPalettes: const <SkinPaletteInput>[
              SkinPaletteInput(
                jointIds: <String>['a', 'ghost'],
                inverseBindMatrices: <List<double>>[identityBind, identityBind],
              ),
            ],
          ),
          code: 'skeleton.palette_unknown_joint',
          resourceId: 'skinPalettes[0]',
          nodeId: 'ghost',
          fieldPath: 'skinPalettes[0].jointIds[1]',
          messageContains: 'unknown joint id "ghost"',
        );
        _expectDiagnostic(
          () => SkeletonDefinition.build(
            joints: twoJoints(),
            skinPalettes: const <SkinPaletteInput>[
              SkinPaletteInput(
                name: 'dupes',
                jointIds: <String>['a', 'a'],
                inverseBindMatrices: <List<double>>[identityBind, identityBind],
              ),
            ],
          ),
          code: 'skeleton.duplicate_palette_joint',
          resourceId: 'dupes',
          nodeId: 'a',
          fieldPath: 'skinPalettes[0].jointIds[1]',
          messageContains: 'lists joint "a" more than once',
        );
      },
    );

    test('invalid, non-affine, singular and sheared matrices are rejected', () {
      List<double> seventeen = List<double>.of(identityBind)..add(1);
      _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: twoJoints(),
          skinPalettes: <SkinPaletteInput>[
            SkinPaletteInput(
              name: 'bad',
              jointIds: const <String>['a'],
              inverseBindMatrices: <List<double>>[
                List<double>.of(identityBind).sublist(0, 15),
              ],
            ),
          ],
        ),
        code: 'skeleton.invalid_matrix',
        resourceId: 'bad',
        nodeId: 'a',
        fieldPath: 'skinPalettes[0].inverseBindMatrices[0]',
        messageContains: 'found 15',
      );
      _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: twoJoints(),
          skinPalettes: <SkinPaletteInput>[
            SkinPaletteInput(
              name: 'bad',
              jointIds: const <String>['a'],
              inverseBindMatrices: <List<double>>[seventeen],
            ),
          ],
        ),
        code: 'skeleton.invalid_matrix',
        resourceId: 'bad',
        nodeId: 'a',
        fieldPath: 'skinPalettes[0].inverseBindMatrices[0]',
        messageContains: 'found 17',
      );
      final nonFinite = List<double>.of(identityBind)..[0] = double.nan;
      _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: twoJoints(),
          skinPalettes: <SkinPaletteInput>[
            SkinPaletteInput(
              name: 'bad',
              jointIds: const <String>['a'],
              inverseBindMatrices: <List<double>>[nonFinite],
            ),
          ],
        ),
        code: 'skeleton.invalid_matrix',
        resourceId: 'bad',
        nodeId: 'a',
        fieldPath: 'skinPalettes[0].inverseBindMatrices[0]',
        messageContains: 'non-finite',
      );
      final nonAffine = List<double>.of(identityBind)..[11] = 1;
      _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: twoJoints(),
          skinPalettes: <SkinPaletteInput>[
            SkinPaletteInput(
              name: 'bad',
              jointIds: const <String>['a'],
              inverseBindMatrices: <List<double>>[nonAffine],
            ),
          ],
        ),
        code: 'skeleton.invalid_matrix',
        resourceId: 'bad',
        nodeId: 'a',
        fieldPath: 'skinPalettes[0].inverseBindMatrices[0]',
        messageContains: 'affine',
        remediationContains: 'column-major',
      );
      const singular = <double>[
        1, 0, 0, 0, //
        0, 0, 0, 0, //
        0, 0, 1, 0, //
        0, 0, 0, 1, //
      ];
      _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: twoJoints(),
          skinPalettes: const <SkinPaletteInput>[
            SkinPaletteInput(
              name: 'singular',
              jointIds: <String>['a'],
              inverseBindMatrices: <List<double>>[singular],
            ),
          ],
        ),
        code: 'skeleton.singular_transform',
        resourceId: 'singular',
        nodeId: 'a',
        fieldPath: 'skinPalettes[0].inverseBindMatrices[0]',
        messageContains: 'singular',
      );
      const sheared = <double>[
        1, 0, 0, 0, //
        0.5, 1, 0, 0, //
        0, 0, 1, 0, //
        0, 0, 0, 1, //
      ];
      _expectDiagnostic(
        () => SkeletonDefinition.build(
          joints: twoJoints(),
          skinPalettes: const <SkinPaletteInput>[
            SkinPaletteInput(
              name: 'sheared',
              jointIds: <String>['a'],
              inverseBindMatrices: <List<double>>[sheared],
            ),
          ],
        ),
        code: 'skeleton.unsupported_shear',
        resourceId: 'sheared',
        nodeId: 'a',
        fieldPath: 'skinPalettes[0].inverseBindMatrices[0]',
        messageContains: 'shear',
        remediationContains: 'shear',
      );
    });

    test(
      'scale-aware matrix validation accepts tiny and huge valid scales',
      () {
        const tinyIbm = <double>[
          1e-5, 0, 0, 0, //
          0, 1e-5, 0, 0, //
          0, 0, 1e-5, 0, //
          0, 0, 0, 1, //
        ];
        const hugeIbm = <double>[
          1e5, 0, 0, 0, //
          0, 1e5, 0, 0, //
          0, 0, 1e5, 0, //
          0, 0, 0, 1, //
        ];
        // Root scale 1e5 -> inverse bind has scale 1e-5 (old absolute volume
        // threshold rejected this valid tiny matrix as singular).
        final hugeRig = SkeletonDefinition.build(
          joints: const <SkeletonJointInput>[
            SkeletonJointInput(
              id: 'root',
              name: 'Root',
              path: 'Root',
              restTranslation: <double>[0, 0, 0],
              restRotation: qIdentity,
              restScale: <double>[1e5, 1e5, 1e5],
            ),
          ],
          skinPalettes: const <SkinPaletteInput>[
            SkinPaletteInput(
              name: 'tinyIbm',
              jointIds: <String>['root'],
              inverseBindMatrices: <List<double>>[tinyIbm],
            ),
          ],
        );
        final product = multiplyColumnMajor(
          hugeRig.restWorldMatrix(0),
          hugeRig.skinPalettes.single.inverseBindMatrices.single,
        );
        expect(
          maxMatrixDelta(product, identityColumnMajor),
          lessThanOrEqualTo(1e-12),
        );

        // Root scale 1e-5 -> inverse bind has scale 1e5.
        final tinyRig = SkeletonDefinition.build(
          joints: const <SkeletonJointInput>[
            SkeletonJointInput(
              id: 'root',
              name: 'Root',
              path: 'Root',
              restTranslation: <double>[0, 0, 0],
              restRotation: qIdentity,
              restScale: <double>[1e-5, 1e-5, 1e-5],
            ),
          ],
          skinPalettes: const <SkinPaletteInput>[
            SkinPaletteInput(
              name: 'hugeIbm',
              jointIds: <String>['root'],
              inverseBindMatrices: <List<double>>[hugeIbm],
            ),
          ],
        );
        final tinyProduct = multiplyColumnMajor(
          tinyRig.restWorldMatrix(0),
          tinyRig.skinPalettes.single.inverseBindMatrices.single,
        );
        expect(
          maxMatrixDelta(tinyProduct, identityColumnMajor),
          lessThanOrEqualTo(1e-12),
        );
      },
    );

    test(
      'multiple invalid mats report each index and a valid palette builds',
      () {
        final failure = _captureFailure(
          () => SkeletonDefinition.build(
            joints: twoJoints(),
            skinPalettes: const <SkinPaletteInput>[
              SkinPaletteInput(
                name: 'mixed',
                jointIds: <String>['a', 'b'],
                inverseBindMatrices: <List<double>>[
                  identityBind,
                  <double>[1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1],
                ],
              ),
            ],
          ),
        );
        expect(failure.diagnostics, hasLength(1));
        expect(failure.diagnostics.single.code, 'skeleton.singular_transform');
        expect(
          failure.diagnostics.single.fieldPath,
          'skinPalettes[0].inverseBindMatrices[1]',
        );
        expect(failure.diagnostics.single.nodeId, 'b');

        final valid = SkeletonDefinition.build(
          joints: twoJoints(),
          skinPalettes: const <SkinPaletteInput>[
            SkinPaletteInput(
              name: 'valid',
              jointIds: <String>['a', 'b'],
              inverseBindMatrices: <List<double>>[identityBind, identityBind],
            ),
          ],
        );
        expect(valid.skinPalettes.single.jointIndices, <int>[0, 1]);
        expect(valid.skinPalettes.single.name, 'valid');
        expect(valid.skinPalettes.single.inverseBindMatrices, hasLength(2));
      },
    );
  });
}
