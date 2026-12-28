import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'fixture_io.dart';
import 'reference_math.dart';

void _expectMatrixClose(
  List<double> actual,
  List<double> expected, {
  double tolerance = 1e-12,
  String? reason,
}) {
  expect(actual, hasLength(16));
  expect(
    actual.every((value) => value.isFinite),
    isTrue,
    reason: 'matrix must contain only finite values',
  );
  final delta = maxMatrixDelta(actual, expected);
  expect(
    delta,
    lessThanOrEqualTo(tolerance),
    reason:
        '${reason ?? 'matrix mismatch'}: max delta $delta\nactual=$actual\nexpected=$expected',
  );
}

void main() {
  group('SL-003 rest-world probes', () {
    test('hand-computed three-joint chain matches explicit matrices', () {
      const rootIbm = <double>[
        0, -0.5, 0, 0, //
        0.5, 0, 0, 0, //
        0, 0, 0.5, 0, //
        -1, 0.5, -1.5, 1, //
      ];
      final skeleton = SkeletonDefinition.build(
        joints: <SkeletonJointInput>[
          const SkeletonJointInput(
            id: 'root',
            name: 'Root',
            path: 'Root',
            restTranslation: <double>[1, 2, 3],
            restRotation: qRotZ90,
            restScale: <double>[2, 2, 2],
          ),
          const SkeletonJointInput(
            id: 'child',
            name: 'Child',
            path: 'Root/Child',
            parentId: 'root',
            restTranslation: <double>[0, 1, 0],
            restRotation: qIdentity,
            restScale: <double>[1, 1, 1],
          ),
          const SkeletonJointInput(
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
      expect(skeleton.joints.map((joint) => joint.id).toList(), <String>[
        'root',
        'child',
        'grandchild',
      ]);
      // Column-major expected matrices derived by hand in test notes.
      _expectMatrixClose(skeleton.restWorldMatrix(0), const <double>[
        0, 2, 0, 0, //
        -2, 0, 0, 0, //
        0, 0, 2, 0, //
        1, 2, 3, 1, //
      ], reason: 'root = T(1,2,3) * Rz(90) * S(2)');
      _expectMatrixClose(skeleton.restWorldMatrix(1), const <double>[
        0, 2, 0, 0, //
        -2, 0, 0, 0, //
        0, 0, 2, 0, //
        -1, 2, 3, 1, //
      ], reason: 'child translation adds 2 * Rz(90) * (0,1,0) = (-2,0,0)');
      _expectMatrixClose(skeleton.restWorldMatrix(2), const <double>[
        0, 2, 0, 0, //
        0, 0, 2, 0, //
        2, 0, 0, 0, //
        -1, 4, 3, 1, //
      ], reason: 'grandchild compounds Rx(90) and translated offset');
      expect(skeleton.restWorldMatrix(0), skeleton.restWorldMatrices[0]);
      expect(
        maxMatrixDelta(
          skeleton.skinPalettes.single.inverseBindMatrices.single,
          rootIbm,
        ),
        0.0,
      );
      final product = multiplyColumnMajor(
        skeleton.restWorldMatrix(0),
        skeleton.skinPalettes.single.inverseBindMatrices.single,
      );
      _expectMatrixClose(
        product,
        identityColumnMajor,
        reason: 'restWorld(root) * inverseBind(root) must be identity',
      );
      _expectMatrixClose(
        skeleton.restTransformBetween(0, 0),
        identityColumnMajor,
      );
      _expectMatrixClose(skeleton.restTransformBetween(0, 1), <double>[
        1, 0, 0, 0, //
        0, 1, 0, 0, //
        0, 0, 1, 0, //
        0, 1, 0, 1, //
      ], reason: 'child local translation relative to root is (0,1,0)');
    });

    test(
      'humanoid_scaled_root reproduces independent rest worlds and two palettes',
      () {
        final fixture = loadFixture('humanoid_scaled_root');
        final skeleton = fixture.build();
        final referenceWorlds = referenceRestWorldsRowMajor(
          (fixture.json['joints']! as List).cast<Map<String, Object?>>(),
        );

        // Scaled root: uniform 2x scale with no rotation/translation.
        _expectMatrixClose(skeleton.restWorldMatrix(0), const <double>[
          2, 0, 0, 0, //
          0, 2, 0, 0, //
          0, 0, 2, 0, //
          0, 0, 0, 1, //
        ], reason: 'scaled root world matrix');
        // Hips translation is scaled by the root: (0,1,0) -> (0,2,0).
        final hips = skeleton[skeleton.indexOfId('hips')!];
        expect(hips.parent, 0);
        expect(skeleton.restWorldMatrix(hips.index)[12], closeTo(0.0, 1e-12));
        expect(skeleton.restWorldMatrix(hips.index)[13], closeTo(2.0, 1e-12));
        expect(skeleton.restWorldMatrix(hips.index)[14], closeTo(0.0, 1e-12));

        var worstDelta = 0.0;
        for (final joint in skeleton.joints) {
          final expected = rowMajorToColumnMajor(referenceWorlds[joint.id]!);
          final actual = skeleton.restWorldMatrix(joint.index);
          final delta = maxMatrixDelta(actual, expected);
          worstDelta = math.max(worstDelta, delta);
          _expectMatrixClose(actual, expected, reason: 'joint ${joint.id}');
        }
        expect(worstDelta, lessThanOrEqualTo(1e-12));

        // Two palettes with shared chest joint and valid inverse binds.
        expect(skeleton.skinPalettes, hasLength(2));
        expect(skeleton.skinPalettes.map((p) => p.name).toList(), <String>[
          'body',
          'arms',
        ]);
        final chest = skeleton.indexOfId('chest')!;
        var ibuWorst = 0.0;
        for (final palette in skeleton.skinPalettes) {
          expect(
            palette.jointIndices.length,
            palette.inverseBindMatrices.length,
          );
          expect(palette.jointIndices, contains(chest));
          for (var k = 0; k < palette.jointIndices.length; k++) {
            final joint = skeleton[palette.jointIndices[k]];
            final world = rowMajorToColumnMajor(referenceWorlds[joint.id]!);
            final ibm = palette.inverseBindMatrices[k];
            final referenceIbm = rowMajorToColumnMajor(
              inverseAffineRowMajor(referenceWorlds[joint.id]!),
            );
            _expectMatrixClose(
              ibm,
              referenceIbm,
              reason: 'IBM ${palette.name}/${joint.id}',
            );
            final product = multiplyColumnMajor(world, ibm);
            ibuWorst = math.max(
              ibuWorst,
              maxMatrixDelta(product, identityColumnMajor),
            );
            _expectMatrixClose(
              product,
              identityColumnMajor,
              reason: 'world * IBM ${palette.name}/${joint.id}',
            );
          }
        }
        expect(ibuWorst, lessThanOrEqualTo(1e-12));
        // Shared chest entry is identical in both palettes.
        final bodyChest = skeleton.skinPalettes[0].jointIndices.indexOf(chest);
        final armsChest = skeleton.skinPalettes[1].jointIndices.indexOf(chest);
        expect(bodyChest, greaterThanOrEqualTo(0));
        expect(armsChest, greaterThanOrEqualTo(0));
        expect(
          maxMatrixDelta(
            skeleton.skinPalettes[0].inverseBindMatrices[bodyChest],
            skeleton.skinPalettes[1].inverseBindMatrices[armsChest],
          ),
          0.0,
        );

        // Transform between two non-adjacent skin joints.
        final leftHand = skeleton.indexOfId('leftHand')!;
        final rightHand = skeleton.indexOfId('rightHand')!;
        final between = skeleton.restTransformBetween(leftHand, rightHand);
        final expectedBetween = rowMajorToColumnMajor(
          multiplyRowMajor(
            inverseAffineRowMajor(referenceWorlds['leftHand']!),
            referenceWorlds['rightHand']!,
          ),
        );
        _expectMatrixClose(
          between,
          expectedBetween,
          reason: 'leftHand -> rightHand',
        );
        _expectMatrixClose(
          multiplyColumnMajor(skeleton.restWorldMatrix(leftHand), between),
          skeleton.restWorldMatrix(rightHand),
          reason: 'world(leftHand) * between == world(rightHand)',
        );
        _expectMatrixClose(
          multiplyColumnMajor(
            between,
            skeleton.restTransformBetween(rightHand, leftHand),
          ),
          identityColumnMajor,
          reason: 'between(a,b) * between(b,a) == identity',
        );
      },
    );

    test(
      'branched_nonhumanoid reproduces independent rest worlds and scaled root',
      () {
        final fixture = loadFixture('branched_nonhumanoid');
        final skeleton = fixture.build();
        final referenceWorlds = referenceRestWorldsRowMajor(
          (fixture.json['joints']! as List).cast<Map<String, Object?>>(),
        );

        // Hand-computed root: T(0.5,0,0) * Ry(90) * S(1.5) column-major.
        _expectMatrixClose(skeleton.restWorldMatrix(0), const <double>[
          0, 0, -1.5, 0, //
          0, 1.5, 0, 0, //
          1.5, 0, 0, 0, //
          0.5, 0, 0, 1, //
        ], reason: 'branched scaled root world matrix');

        var worstDelta = 0.0;
        for (final joint in skeleton.joints) {
          final expected = rowMajorToColumnMajor(referenceWorlds[joint.id]!);
          final actual = skeleton.restWorldMatrix(joint.index);
          worstDelta = math.max(worstDelta, maxMatrixDelta(actual, expected));
          _expectMatrixClose(actual, expected, reason: 'joint ${joint.id}');
        }
        expect(worstDelta, lessThanOrEqualTo(1e-12));

        // Two palettes sharing trunk/limb joints.
        expect(skeleton.skinPalettes, hasLength(2));
        expect(skeleton.skinPalettes.map((p) => p.name).toList(), <String>[
          'trunkSkin',
          'canopySkin',
        ]);
        final sharedIds = <String>{'trunk', 'limb_left', 'limb_right'};
        for (final palette in skeleton.skinPalettes) {
          expect(
            palette.inverseBindMatrices.length,
            palette.jointIndices.length,
          );
          for (final id in sharedIds) {
            final index = skeleton.indexOfId(id)!;
            expect(
              palette.jointIndices,
              contains(index),
              reason: '${palette.name} shares $id',
            );
            final slot = palette.jointIndices.indexOf(index);
            final referenceIbm = rowMajorToColumnMajor(
              inverseAffineRowMajor(referenceWorlds[id]!),
            );
            _expectMatrixClose(
              palette.inverseBindMatrices[slot],
              referenceIbm,
              reason: 'IBM ${palette.name}/$id',
            );
            _expectMatrixClose(
              multiplyColumnMajor(
                rowMajorToColumnMajor(referenceWorlds[id]!),
                palette.inverseBindMatrices[slot],
              ),
              identityColumnMajor,
              reason: 'world * IBM ${palette.name}/$id',
            );
          }
        }

        // Transform between branch tip and fork tip (shared via limb_left).
        final tipLeft = skeleton.indexOfId('tip_left')!;
        final forkTipLeft = skeleton.indexOfId('fork_tip_left')!;
        final between = skeleton.restTransformBetween(tipLeft, forkTipLeft);
        final expectedBetween = rowMajorToColumnMajor(
          multiplyRowMajor(
            inverseAffineRowMajor(referenceWorlds['tip_left']!),
            referenceWorlds['fork_tip_left']!,
          ),
        );
        _expectMatrixClose(
          between,
          expectedBetween,
          reason: 'tip_left -> fork_tip_left',
        );
        _expectMatrixClose(
          multiplyColumnMajor(skeleton.restWorldMatrix(tipLeft), between),
          skeleton.restWorldMatrix(forkTipLeft),
        );
      },
    );

    test('duplicate_names reproduces independent rest worlds and palette', () {
      final fixture = loadFixture('duplicate_names');
      final skeleton = fixture.build();
      final referenceWorlds = referenceRestWorldsRowMajor(
        (fixture.json['joints']! as List).cast<Map<String, Object?>>(),
      );
      var worstWorldDelta = 0.0;
      for (final joint in skeleton.joints) {
        final expected = rowMajorToColumnMajor(referenceWorlds[joint.id]!);
        final actual = skeleton.restWorldMatrix(joint.index);
        worstWorldDelta = math.max(
          worstWorldDelta,
          maxMatrixDelta(actual, expected),
        );
        _expectMatrixClose(actual, expected, reason: 'joint ${joint.id}');
      }
      expect(worstWorldDelta, lessThanOrEqualTo(1e-12));

      expect(skeleton.skinPalettes, hasLength(1));
      final palette = skeleton.skinPalettes.single;
      expect(palette.name, 'all');
      expect(palette.jointIndices, <int>[0, 1, 2, 3, 4]);
      var worstIbmDelta = 0.0;
      var worstWorldIbmResidual = 0.0;
      for (var k = 0; k < palette.jointIndices.length; k++) {
        final id = skeleton[palette.jointIndices[k]].id;
        final expectedIbm = rowMajorToColumnMajor(
          inverseAffineRowMajor(referenceWorlds[id]!),
        );
        final ibm = palette.inverseBindMatrices[k];
        worstIbmDelta = math.max(
          worstIbmDelta,
          maxMatrixDelta(ibm, expectedIbm),
        );
        _expectMatrixClose(ibm, expectedIbm, reason: 'IBM $id');
        final residual = multiplyColumnMajor(
          rowMajorToColumnMajor(referenceWorlds[id]!),
          ibm,
        );
        worstWorldIbmResidual = math.max(
          worstWorldIbmResidual,
          maxMatrixDelta(residual, identityColumnMajor),
        );
        _expectMatrixClose(
          residual,
          identityColumnMajor,
          reason: 'world*IBM $id',
        );
      }
      expect(worstIbmDelta, lessThanOrEqualTo(1e-12));
      expect(worstWorldIbmResidual, lessThanOrEqualTo(1e-12));

      final left = skeleton.indexOfId('left')!;
      final leftUnique = skeleton.indexOfId('left_unique')!;
      final between = skeleton.restTransformBetween(left, leftUnique);
      final expectedBetween = rowMajorToColumnMajor(
        multiplyRowMajor(
          inverseAffineRowMajor(referenceWorlds['left']!),
          referenceWorlds['left_unique']!,
        ),
      );
      _expectMatrixClose(
        between,
        expectedBetween,
        reason: 'left -> left_unique',
      );
      _expectMatrixClose(
        multiplyColumnMajor(skeleton.restWorldMatrix(left), between),
        skeleton.restWorldMatrix(leftUnique),
      );
    });

    test('tiny and huge valid uniform scales stay invertible', () {
      const expectedChildLocal = <double>[
        1, 0, 0, 0, //
        0, 1, 0, 0, //
        0, 0, 1, 0, //
        1, 0, 0, 1, //
      ];
      for (final scale in <double>[1e-4, 1e-5, 2e-12, 1e4]) {
        final skeleton = SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            SkeletonJointInput(
              id: 'root',
              name: 'Root',
              path: 'Root',
              restTranslation: const <double>[0, 0, 0],
              restRotation: qIdentity,
              restScale: <double>[scale, scale, scale],
            ),
            SkeletonJointInput(
              id: 'child',
              name: 'Child',
              path: 'Root/Child',
              parentId: 'root',
              restTranslation: const <double>[1, 0, 0],
              restRotation: qIdentity,
              restScale: const <double>[1, 1, 1],
            ),
          ],
        );
        final between = skeleton.restTransformBetween(0, 1);
        _expectMatrixClose(
          between,
          expectedChildLocal,
          reason: 'scale $scale between root and child',
        );
        // Tolerance scales with matrix magnitude so 1e4-scale products use
        // relative double precision rather than an absolute 1e-12 bound.
        _expectMatrixClose(
          multiplyColumnMajor(skeleton.restWorldMatrix(0), between),
          skeleton.restWorldMatrix(1),
          tolerance: math.max(1e-12, 1e-12 * scale),
          reason: 'scale $scale world(root) * between == world(child)',
        );
      }
    });

    test('non-invertible rest world fails with structured diagnostic', () {
      final skeleton = SkeletonDefinition.build(
        joints: <SkeletonJointInput>[
          const SkeletonJointInput(
            id: 'root',
            name: 'Root',
            path: 'Armature/Root',
            restTranslation: <double>[0, 0, 0],
            restRotation: qIdentity,
            restScale: <double>[1e300, 1e300, 1e300],
          ),
          const SkeletonJointInput(
            id: 'child',
            name: 'Child',
            path: 'Armature/Root/Child',
            parentId: 'root',
            restTranslation: <double>[1, 0, 0],
            restRotation: qIdentity,
            restScale: <double>[1, 1, 1],
          ),
        ],
      );
      SceneLocomotionException? failure;
      try {
        skeleton.restTransformBetween(0, 1);
      } on SceneLocomotionException catch (error) {
        failure = error;
      }
      expect(failure, isNotNull, reason: 'must throw SceneLocomotionException');
      final diagnostic = failure!.diagnostics.single;
      expect(diagnostic.stage, 'skeleton.transform');
      expect(diagnostic.code, 'skeleton.singular_transform');
      expect(diagnostic.severity, DiagnosticSeverity.error);
      expect(diagnostic.nodeId, 'root');
      expect(diagnostic.fieldPath, 'joints[0].restWorldMatrix');
      expect(diagnostic.message, contains('Armature/Root'));
      expect(diagnostic.message, contains('Armature/Root/Child'));
      expect(diagnostic.remediation, contains('double precision'));
      expect(failure.message, 'Unable to invert rest world transform.');
    });

    test('out-of-range joint access throws RangeError', () {
      final skeleton = loadFixture('duplicate_names').build();
      expect(() => skeleton[-1], throwsRangeError);
      expect(() => skeleton[skeleton.jointCount], throwsRangeError);
      expect(() => skeleton.restWorldMatrix(-1), throwsRangeError);
      expect(
        () => skeleton.restWorldMatrix(skeleton.jointCount),
        throwsRangeError,
      );
      expect(() => skeleton.restTransformBetween(0, 99), throwsRangeError);
      expect(() => skeleton.restTransformBetween(-1, 0), throwsRangeError);
    });
  });
}
