import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'fixture_io.dart';
import 'reference_math.dart';

const String humanoidFingerprint = 'skel-v1-4b2ba0752e88cca5';
const String branchedFingerprint = 'skel-v1-c79bbe4d4f82bc63';
const String duplicateNamesFingerprint = 'skel-v1-48415c01cc1153be';

SceneLocomotionException _captureFailure(void Function() action) {
  try {
    action();
  } on SceneLocomotionException catch (error) {
    return error;
  }
  fail('Expected SceneLocomotionException');
}

List<SkeletonJointInput> _replaceJoint(
  List<SkeletonJointInput> joints,
  String id, {
  String? idOverride,
  String? name,
  String? path,
  String? parentId,
  bool reparent = false,
  List<double>? translation,
  List<double>? rotation,
  List<double>? scale,
  List<String>? tags,
}) {
  return <SkeletonJointInput>[
    for (final joint in joints)
      if (joint.id == id)
        SkeletonJointInput(
          id: idOverride ?? joint.id,
          name: name ?? joint.name,
          path: path ?? joint.path,
          parentId: reparent ? parentId : joint.parentId,
          restTranslation: translation ?? joint.restTranslation,
          restRotation: rotation ?? joint.restRotation,
          restScale: scale ?? joint.restScale,
          tags: tags ?? joint.tags,
        )
      else
        joint,
  ];
}

void main() {
  group('SL-003 canonical topology', () {
    test('humanoid_scaled_root builds parent-first canonical arrays', () {
      final fixture = loadFixture('humanoid_scaled_root');
      final skeleton = fixture.build();

      expect(skeleton.joints.map((joint) => joint.id).toList(), <String>[
        'root',
        'hips',
        'leftUpperLeg',
        'leftLowerLeg',
        'leftFoot',
        'rightUpperLeg',
        'rightLowerLeg',
        'rightFoot',
        'spine',
        'chest',
        'leftShoulder',
        'leftUpperArm',
        'leftLowerArm',
        'leftHand',
        'neck',
        'head',
        'rightShoulder',
        'rightUpperArm',
        'rightLowerArm',
        'rightHand',
      ]);
      expect(skeleton.jointCount, 20);
      expect(skeleton.roots, <int>[0]);
      expect(skeleton.sourceToRuntime, <int>[
        13,
        0,
        7,
        9,
        11,
        1,
        3,
        8,
        15,
        18,
        4,
        14,
        5,
        12,
        16,
        10,
        17,
        2,
        19,
        6,
      ]);
      for (var source = 0; source < fixture.joints.length; source++) {
        final runtime = skeleton.sourceToRuntime[source];
        expect(skeleton[runtime].id, fixture.joints[source].id);
        expect(skeleton.indexOfId(fixture.joints[source].id), runtime);
      }

      // Parent-before-child invariant and exact topology.
      for (var index = 0; index < skeleton.jointCount; index++) {
        final joint = skeleton[index];
        expect(joint.index, index);
        expect(joint.parent, lessThan(index));
        for (final child in joint.children) {
          expect(skeleton[child].parent, index);
        }
      }
      expect(skeleton[0].parent, -1);
      expect(skeleton[0].children, <int>[1]);
      expect(skeleton[1].children, <int>[2, 5, 8]);
      expect(skeleton[9].children, <int>[10, 14, 16]);
      expect(skeleton[13].children, isEmpty);

      // Stable paths and semantic tags.
      expect(
        skeleton[4].path,
        'Armature/Root/Hips/LeftUpperLeg/LeftLowerLeg/LeftFoot',
      );
      expect(
        skeleton.indexOfPath('Armature/Root/Hips/Spine/Chest/Neck/Head'),
        15,
      );
      expect(skeleton[0].tags, <String>['root']);
      expect(skeleton[13].tags, <String>['tip', 'left']);
      expect(skeleton[4].restTranslation, <double>[0, -0.42, 0]);
      expect(skeleton[0].restScale, <double>[2, 2, 2]);

      // All collections are unmodifiable.
      expect(() => skeleton.joints.add(skeleton[0]), throwsUnsupportedError);
      expect(() => skeleton.roots.add(0), throwsUnsupportedError);
      expect(() => skeleton.sourceToRuntime.add(0), throwsUnsupportedError);
      expect(() => skeleton[0].children.add(0), throwsUnsupportedError);
      expect(() => skeleton[0].restTranslation[0] = 5, throwsUnsupportedError);
      expect(() => skeleton[0].tags.add('x'), throwsUnsupportedError);
      expect(
        () => skeleton.restWorldMatrices[0][0] = 5,
        throwsUnsupportedError,
      );

      // Skin palettes preserve caller entry order and map ids once.
      expect(skeleton.skinPalettes.map((p) => p.name), <String>[
        'body',
        'arms',
      ]);
      expect(skeleton.skinPalettes[0].jointIndices, <int>[
        1,
        8,
        9,
        14,
        15,
        2,
        3,
        4,
        5,
        6,
        7,
      ]);
      expect(skeleton.skinPalettes[1].jointIndices, <int>[
        9,
        10,
        11,
        12,
        13,
        16,
        17,
        18,
        19,
      ]);
      expect(
        skeleton.skinPalettes[0].jointIndices,
        contains(9),
        reason: 'chest is shared between body and arms palettes',
      );
      expect(skeleton.skinPalettes[1].jointIndices, contains(9));
      expect(
        skeleton.skinPalettes[1].inverseBindMatrices[0],
        skeleton.skinPalettes[0].inverseBindMatrices[2],
        reason: 'shared chest joint keeps identical inverse bind matrix',
      );
      expect(
        () => skeleton.skinPalettes.add(skeleton.skinPalettes[0]),
        throwsUnsupportedError,
      );
      expect(
        () => skeleton.skinPalettes[0].jointIndices.add(0),
        throwsUnsupportedError,
      );
      expect(
        () => skeleton.skinPalettes[0].inverseBindMatrices[0][0] = 1,
        throwsUnsupportedError,
      );
    });

    test('branched_nonhumanoid keeps branch topology without humanoid names', () {
      final fixture = loadFixture('branched_nonhumanoid');
      final skeleton = fixture.build();

      expect(skeleton.joints.map((joint) => joint.id).toList(), <String>[
        'base',
        'trunk',
        'limb_left',
        'fork_left',
        'fork_tip_left',
        'tip_left',
        'limb_right',
        'tip_right',
        'tail',
        'tail_tip',
      ]);
      expect(skeleton.sourceToRuntime, <int>[4, 1, 9, 0, 6, 3, 8, 5, 2, 7]);
      expect(skeleton.roots, <int>[0]);
      expect(skeleton[0].children, <int>[1]);
      expect(skeleton[1].children, <int>[2, 6, 8]);
      expect(skeleton[2].children, <int>[3, 5]);
      expect(skeleton[6].children, <int>[7]);
      expect(skeleton[8].children, <int>[9]);
      expect(skeleton[0].tags, <String>['root']);
      expect(skeleton[3].tags, <String>['branch', 'left']);

      // No humanoid assumption: no joint id/name is a humanoid bone name.
      final humanoidNames = <String>{
        'hips',
        'spine',
        'chest',
        'head',
        'leftHand',
        'rightFoot',
      };
      expect(
        skeleton.joints.where((joint) => humanoidNames.contains(joint.id)),
        isEmpty,
      );

      expect(skeleton.skinPalettes.map((p) => p.name), <String>[
        'trunkSkin',
        'canopySkin',
      ]);
      expect(skeleton.skinPalettes[0].jointIndices, <int>[0, 1, 2, 6, 8]);
      expect(skeleton.skinPalettes[1].jointIndices, <int>[1, 2, 3, 4, 6, 7, 9]);
      // Shared joints across the two palettes resolve to the same runtime index.
      final shared = skeleton.skinPalettes[0].jointIndices.toSet().intersection(
        skeleton.skinPalettes[1].jointIndices.toSet(),
      );
      expect(shared, <int>{1, 2, 6});
    });

    test('fingerprints are deterministic golden values and versioned', () {
      expect(
        loadFixture('humanoid_scaled_root').build().fingerprint,
        humanoidFingerprint,
      );
      expect(
        loadFixture('branched_nonhumanoid').build().fingerprint,
        branchedFingerprint,
      );
      expect(
        loadFixture('duplicate_names').build().fingerprint,
        duplicateNamesFingerprint,
      );
      for (final golden in <String>[
        humanoidFingerprint,
        branchedFingerprint,
        duplicateNamesFingerprint,
      ]) {
        expect(golden, matches(RegExp(r'^skel-v1-[0-9a-f]{16}$')));
      }
      final json = loadFixture('humanoid_scaled_root').build().toJson();
      expect(json['schemaVersion'], 1);
      expect(json['fingerprintVersion'], SkeletonDefinition.fingerprintVersion);
      expect(json['units'], SkeletonDefinition.canonicalUnits);
      expect(json['units'], 'metres,radians,right-handed,+Y-up,-Z-forward');
    });
  });

  group('SL-003 reorder and quaternion-sign equivalence', () {
    for (final fixtureId in <String>[
      'humanoid_scaled_root',
      'branched_nonhumanoid',
    ]) {
      test(
        '$fixtureId reordered equivalent input yields identical normalized rig',
        () {
          final fixture = loadFixture(fixtureId);
          final baseline = fixture.build();
          final permutations = <String, List<int>>{
            'reversed': <int>[
              for (var i = fixture.joints.length - 1; i >= 0; i--) i,
            ],
            'rotated': <int>[
              for (var i = 0; i < fixture.joints.length; i++)
                (i + 7) % fixture.joints.length,
            ],
            'swap_halves': <int>[
              for (
                var i = fixture.joints.length ~/ 2;
                i < fixture.joints.length;
                i++
              )
                i,
              for (var i = 0; i < fixture.joints.length ~/ 2; i++) i,
            ],
          };
          for (final entry in permutations.entries) {
            final reordered = fixture.build(jointOrder: entry.value);
            expect(
              reordered.fingerprint,
              baseline.fingerprint,
              reason: '${entry.key} permutation keeps fingerprint',
            );
            expect(
              reordered.joints.map((joint) => joint.id).toList(),
              baseline.joints.map((joint) => joint.id).toList(),
            );
            expect(reordered.roots, baseline.roots);
            for (var runtime = 0; runtime < baseline.jointCount; runtime++) {
              final expected = baseline[runtime];
              final actual = reordered[runtime];
              expect(actual.path, expected.path);
              expect(
                actual.parent,
                expected.parent < 0
                    ? -1
                    : baseline.indexOfId(reordered[expected.parent].id),
              );
              expect(actual.children, expected.children);
              expect(actual.restTranslation, expected.restTranslation);
              expect(actual.restRotation, expected.restRotation);
              expect(actual.restScale, expected.restScale);
              expect(actual.tags, expected.tags);
              expect(
                maxMatrixDelta(
                  reordered.restWorldMatrix(runtime),
                  baseline.restWorldMatrix(runtime),
                ),
                lessThanOrEqualTo(1e-12),
              );
            }
            for (var source = 0; source < fixture.joints.length; source++) {
              final inputJoint = fixture.joints[entry.value[source]];
              expect(
                reordered.sourceToRuntime[source],
                baseline.indexOfId(inputJoint.id),
              );
            }
            expect(
              reordered.skinPalettes
                  .map((p) => p.jointIndices.toList())
                  .toList(),
              baseline.skinPalettes
                  .map((p) => p.jointIndices.toList())
                  .toList(),
            );
            expect(
              reordered.skinPalettes
                  .map((p) => p.inverseBindMatrices.length)
                  .toList(),
              baseline.skinPalettes
                  .map((p) => p.inverseBindMatrices.length)
                  .toList(),
            );
            for (var p = 0; p < baseline.skinPalettes.length; p++) {
              for (
                var k = 0;
                k < baseline.skinPalettes[p].jointIndices.length;
                k++
              ) {
                expect(
                  maxMatrixDelta(
                    reordered.skinPalettes[p].inverseBindMatrices[k],
                    baseline.skinPalettes[p].inverseBindMatrices[k],
                  ),
                  0.0,
                );
              }
            }
          }
        },
      );
    }

    test(
      'negative quaternion signs normalize to identical rest data and fingerprint',
      () {
        final fixture = loadFixture('humanoid_scaled_root');
        final baseline = fixture.build();
        final negated = <SkeletonJointInput>[
          for (final joint in fixture.joints)
            SkeletonJointInput(
              id: joint.id,
              name: joint.name,
              path: joint.path,
              parentId: joint.parentId,
              restTranslation: joint.restTranslation,
              restRotation: <double>[
                -joint.restRotation[0],
                -joint.restRotation[1],
                -joint.restRotation[2],
                -joint.restRotation[3],
              ],
              restScale: joint.restScale,
              tags: joint.tags,
            ),
        ];
        final fromNegated = SkeletonDefinition.build(
          joints: negated,
          skinPalettes: fixture.palettes,
        );
        expect(fromNegated.fingerprint, baseline.fingerprint);
        for (var runtime = 0; runtime < baseline.jointCount; runtime++) {
          final rotation = fromNegated[runtime].restRotation;
          expect(rotation, baseline[runtime].restRotation);
          final norm = math.sqrt(
            rotation[0] * rotation[0] +
                rotation[1] * rotation[1] +
                rotation[2] * rotation[2] +
                rotation[3] * rotation[3],
          );
          expect(norm, closeTo(1.0, 1e-12));
          // Canonical hemisphere: w >= 0, ties broken by first non-zero > 0.
          if (rotation[3] != 0) {
            expect(rotation[3], greaterThan(0));
          } else {
            final firstNonZero = rotation
                .take(3)
                .firstWhere((component) => component != 0);
            expect(firstNonZero, greaterThan(0));
          }
          expect(
            maxMatrixDelta(
              fromNegated.restWorldMatrix(runtime),
              baseline.restWorldMatrix(runtime),
            ),
            lessThanOrEqualTo(1e-12),
          );
        }
        // The 180-degree rotations have w == 0 and must canonicalize x positive.
        final leftHand = fromNegated[fromNegated.indexOfId('leftHand')!];
        expect(leftHand.restRotation, <double>[1, 0, 0, 0]);
        // The exact negated input [1,0,0,0] -> [-1,0,0,0] path is covered above,
        // and an explicit [-1,0,0,0] input also canonicalizes.
        final explicit = SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            const SkeletonJointInput(
              id: 'a',
              name: 'A',
              path: 'A',
              restTranslation: <double>[0, 0, 0],
              restRotation: <double>[-1, 0, 0, 0],
              restScale: <double>[1, 1, 1],
            ),
          ],
        );
        expect(explicit[0].restRotation, <double>[1, 0, 0, 0]);
      },
    );
  });

  group('SL-003 names and paths', () {
    test(
      'duplicate short names fail resolution and require explicit paths',
      () {
        final skeleton = loadFixture('duplicate_names').build();
        expect(skeleton.indexOfPath('Rig/Root/Left/Joint'), 1);
        expect(skeleton.indexOfPath('Rig/Root/Middle/Joint'), 3);
        expect(skeleton.indexOfPath('Rig/Root/Right/Joint'), 4);
        expect(skeleton.indexesOfName('Joint'), <int>[1, 3, 4]);
        expect(skeleton.indexesOfName('Unique'), <int>[2]);
        expect(skeleton.resolveName('Unique'), 2);

        final failure = _captureFailure(() => skeleton.resolveName('Joint'));
        expect(failure.diagnostics, hasLength(1));
        final diagnostic = failure.diagnostics.single;
        expect(diagnostic.stage, 'skeleton.resolve');
        expect(diagnostic.code, 'skeleton.ambiguous_name');
        expect(diagnostic.severity, DiagnosticSeverity.error);
        expect(diagnostic.message, contains('matches 3 joints'));
        expect(diagnostic.message, contains('Rig/Root/Left/Joint'));
        expect(diagnostic.message, contains('Rig/Root/Middle/Joint'));
        expect(diagnostic.message, contains('Rig/Root/Right/Joint'));
        expect(diagnostic.message, contains('runtime[1]'));
        expect(diagnostic.message, contains('runtime[3]'));
        expect(diagnostic.message, contains('runtime[4]'));
        expect(diagnostic.remediation, contains('full path'));
        expect(failure.message, contains('Ambiguous joint name'));

        // Explicit path and runtime index select exact nodes, never the first.
        expect(
          skeleton[skeleton.indexOfPath('Rig/Root/Right/Joint')!].id,
          'right',
        );
        expect(skeleton[3].id, 'middle');
        expect(skeleton[4].id, 'right');

        final unknown = _captureFailure(() => skeleton.resolveName('Missing'));
        expect(unknown.diagnostics.single.code, 'skeleton.unknown_name');
        expect(unknown.diagnostics.single.stage, 'skeleton.resolve');
        expect(
          unknown.diagnostics.single.message,
          'No joint has display name "Missing".',
        );
      },
    );

    test('branched duplicate display names are all reported', () {
      final skeleton = loadFixture('branched_nonhumanoid').build();
      expect(skeleton.indexesOfName('Limb'), <int>[2, 6]);
      expect(skeleton.indexesOfName('Tip'), <int>[5, 7, 9]);
      final limbFailure = _captureFailure(() => skeleton.resolveName('Limb'));
      expect(limbFailure.diagnostics.single.code, 'skeleton.ambiguous_name');
      expect(
        limbFailure.diagnostics.single.message,
        contains('matches 2 joints'),
      );
      expect(
        limbFailure.diagnostics.single.message,
        contains('Rig/Base/Trunk/LimbLeft'),
      );
      expect(
        limbFailure.diagnostics.single.message,
        contains('Rig/Base/Trunk/LimbRight'),
      );
      final tipFailure = _captureFailure(() => skeleton.resolveName('Tip'));
      expect(
        tipFailure.diagnostics.single.message,
        contains('matches 3 joints'),
      );
      expect(
        tipFailure.diagnostics.single.message,
        contains('Rig/Base/Trunk/LimbLeft/Tip'),
      );
      expect(
        tipFailure.diagnostics.single.message,
        contains('Rig/Base/Trunk/LimbRight/Tip'),
      );
      expect(
        tipFailure.diagnostics.single.message,
        contains('Rig/Base/Trunk/Tail/Tip'),
      );
    });

    test(
      'mapScenePaths separates unrelated scene nodes from required joints',
      () {
        final fixture = loadFixture('humanoid_scaled_root');
        final skeleton = fixture.build();
        final requiredPaths = skeleton.joints
            .map((joint) => joint.path)
            .toList();
        final extras = <String>[
          'Camera',
          'Light',
          'Armature/Root/AttachedWeapon',
          'Armature/Root/Hips/PropAttached',
        ];
        final complete = skeleton.mapScenePaths(<String>[
          ...requiredPaths,
          ...extras,
        ]);
        expect(complete.isComplete, isTrue);
        expect(complete.missingJoints, isEmpty);
        expect(complete.jointPaths, hasLength(20));
        expect(complete.jointPaths[0], 'Armature/Root');
        expect(
          complete.jointPaths[13],
          'Armature/Root/Hips/Spine/Chest/LeftShoulder/LeftUpperArm/LeftLowerArm/LeftHand',
        );
        expect(complete.unrelatedPaths, <String>[
          'Armature/Root/AttachedWeapon',
          'Armature/Root/Hips/PropAttached',
          'Camera',
          'Light',
        ]);

        final missingId = 'leftHand';
        final missingIndex = skeleton.indexOfId(missingId)!;
        final missingPath = skeleton[missingIndex].path;
        final renamedPath = missingPath.replaceFirst('LeftHand', 'RenamedHand');
        final available = <String>[
          for (final path in requiredPaths)
            if (path != missingPath) path,
          renamedPath,
          'Camera',
        ];
        final missing = skeleton.mapScenePaths(available);
        expect(missing.isComplete, isFalse);
        expect(missing.missingJoints, <int>[missingIndex]);
        expect(missing.unrelatedPaths, <String>[renamedPath, 'Camera']);
        expect(missing.jointPaths.containsKey(missingIndex), isFalse);

        final overridden = skeleton.mapScenePaths(
          available,
          overrides: <int, String>{missingIndex: renamedPath},
        );
        expect(overridden.isComplete, isTrue);
        expect(overridden.missingJoints, isEmpty);
        expect(overridden.jointPaths[missingIndex], renamedPath);
        expect(overridden.unrelatedPaths, <String>['Camera']);

        expect(
          () => skeleton.mapScenePaths(
            available,
            overrides: <int, String>{99: 'x'},
          ),
          throwsRangeError,
        );
      },
    );

    test('branched rig maps paths without humanoid mapping assumptions', () {
      final skeleton = loadFixture('branched_nonhumanoid').build();
      final available = <String>[
        ...skeleton.joints.map((joint) => joint.path),
        'Rig/Base/Trunk/LimbLeft/Fork/Leaf',
        'World/Floor',
      ];
      final mapping = skeleton.mapScenePaths(available);
      expect(mapping.isComplete, isTrue);
      expect(mapping.jointPaths.length, skeleton.jointCount);
      expect(mapping.unrelatedPaths, <String>[
        'Rig/Base/Trunk/LimbLeft/Fork/Leaf',
        'World/Floor',
      ]);
    });
  });

  group('SL-003 JSON', () {
    for (final fixtureId in <String>[
      'humanoid_scaled_root',
      'branched_nonhumanoid',
      'duplicate_names',
    ]) {
      test('$fixtureId toJson/fromJson round-trips deterministically', () {
        final skeleton = loadFixture(fixtureId).build();
        final json = skeleton.toJson();
        final encoded = jsonEncode(json);
        final decoded = jsonDecode(encoded) as Map<String, Object?>;
        final restored = SkeletonDefinition.fromJson(decoded);
        expect(jsonEncode(restored.toJson()), encoded);
        expect(restored.fingerprint, skeleton.fingerprint);
        expect(restored.jointCount, skeleton.jointCount);
        expect(restored.roots, skeleton.roots);
        expect(restored.sourceToRuntime, skeleton.sourceToRuntime);
        for (var i = 0; i < skeleton.jointCount; i++) {
          final a = skeleton[i];
          final b = restored[i];
          expect(b.id, a.id);
          expect(b.name, a.name);
          expect(b.path, a.path);
          expect(b.parent, a.parent);
          expect(b.children, a.children);
          expect(b.restTranslation, a.restTranslation);
          expect(b.restRotation, a.restRotation);
          expect(b.restScale, a.restScale);
          expect(b.tags, a.tags);
          expect(
            maxMatrixDelta(
              restored.restWorldMatrix(i),
              skeleton.restWorldMatrix(i),
            ),
            0.0,
          );
        }
        expect(restored.skinPalettes.length, skeleton.skinPalettes.length);
        for (var p = 0; p < skeleton.skinPalettes.length; p++) {
          expect(restored.skinPalettes[p].name, skeleton.skinPalettes[p].name);
          expect(
            restored.skinPalettes[p].jointIndices,
            skeleton.skinPalettes[p].jointIndices,
          );
          expect(
            restored.skinPalettes[p].inverseBindMatrices.length,
            skeleton.skinPalettes[p].inverseBindMatrices.length,
          );
        }
        // Deterministic across repeated builds of the same input.
        expect(jsonEncode(loadFixture(fixtureId).build().toJson()), encoded);
      });
    }

    test('fromJson rejects tampered fingerprint and unsupported versions', () {
      final skeleton = loadFixture('duplicate_names').build();
      Map<String, Object?> mutableJson() =>
          jsonDecode(jsonEncode(skeleton.toJson())) as Map<String, Object?>;

      final tampered = mutableJson();
      tampered['fingerprint'] = 'skel-v1-0000000000000000';
      final fingerprintFailure = _captureFailure(
        () => SkeletonDefinition.fromJson(tampered),
      );
      expect(
        fingerprintFailure.diagnostics.single.code,
        'skeleton.fingerprint_mismatch',
      );
      expect(fingerprintFailure.diagnostics.single.stage, 'skeleton.json');
      expect(fingerprintFailure.diagnostics.single.fieldPath, 'fingerprint');

      final badSchema = mutableJson()..['schemaVersion'] = 2;
      final schemaFailure = _captureFailure(
        () => SkeletonDefinition.fromJson(badSchema),
      );
      expect(
        schemaFailure.diagnostics.single.code,
        'skeleton.unsupported_schema',
      );
      expect(schemaFailure.diagnostics.single.fieldPath, 'schemaVersion');

      final badUnits = mutableJson()..['units'] = 'centimetres';
      final unitsFailure = _captureFailure(
        () => SkeletonDefinition.fromJson(badUnits),
      );
      expect(
        unitsFailure.diagnostics.single.code,
        'skeleton.unsupported_units',
      );
      expect(unitsFailure.diagnostics.single.fieldPath, 'units');

      final badTypes = mutableJson()..['joints'] = 'not-a-list';
      final typeFailure = _captureFailure(
        () => SkeletonDefinition.fromJson(badTypes),
      );
      expect(typeFailure.diagnostics.single.code, 'skeleton.invalid_json');
      expect(typeFailure.diagnostics.single.fieldPath, 'joints');

      final badPermutation = mutableJson()
        ..['sourceToRuntime'] = <int>[0, 0, 2, 3, 4];
      final permutationFailure = _captureFailure(
        () => SkeletonDefinition.fromJson(badPermutation),
      );
      expect(
        permutationFailure.diagnostics.single.code,
        'skeleton.invalid_json',
      );
      expect(
        permutationFailure.diagnostics.single.fieldPath,
        'sourceToRuntime[1]',
      );

      final badJointField = mutableJson();
      final joints = (badJointField['joints']! as List)
          .cast<Map<String, Object?>>();
      joints[0]['restTranslation'] = <double>[0, 0];
      final jointFailure = _captureFailure(
        () => SkeletonDefinition.fromJson(badJointField),
      );
      expect(jointFailure.diagnostics.single.code, 'skeleton.invalid_json');
      expect(
        jointFailure.diagnostics.single.fieldPath,
        'joints[0].restTranslation',
      );
    });
  });

  group('SL-003 quaternion round-trip idempotence', () {
    SkeletonDefinition buildSingleRotation(List<double> rotation) {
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

    void expectIdempotentRoundTrip(List<double> input, {String? label}) {
      final reason = label ?? 'q=$input';
      final built = buildSingleRotation(input);
      final stored = built[0].restRotation;
      expect(stored, hasLength(4), reason: reason);
      expect(stored.every((value) => value.isFinite), isTrue, reason: reason);
      final norm = math.sqrt(
        stored[0] * stored[0] +
            stored[1] * stored[1] +
            stored[2] * stored[2] +
            stored[3] * stored[3],
      );
      expect((norm - 1).abs(), lessThanOrEqualTo(1e-12), reason: reason);
      if (stored[3] != 0) {
        expect(stored[3], greaterThan(0), reason: '$reason canonical w');
      } else {
        final firstNonZero = stored
            .take(3)
            .firstWhere((component) => component != 0);
        expect(firstNonZero, greaterThan(0), reason: '$reason tie-break');
      }
      final json1 = jsonEncode(built.toJson());
      final rebuilt = SkeletonDefinition.fromJson(
        jsonDecode(json1) as Map<String, Object?>,
      );
      expect(rebuilt[0].restRotation, stored, reason: '$reason stored drift');
      expect(rebuilt.fingerprint, built.fingerprint, reason: '$reason fp');
      final json2 = jsonEncode(rebuilt.toJson());
      expect(json2, json1, reason: '$reason json drift');
      final third = SkeletonDefinition.fromJson(
        jsonDecode(json2) as Map<String, Object?>,
      );
      expect(third[0].restRotation, stored, reason: '$reason third drift');
      expect(third.fingerprint, built.fingerprint, reason: '$reason 3rd fp');
    }

    test(
      'arbitrary unit and w-near-zero quaternions round-trip idempotently',
      () {
        final known = <List<double>>[
          // Regressions for old always-divide-by-norm behavior (fingerprint
          // mismatch on fromJson for non-axis normalized quaternions).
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
          <double>[
            0.5050690295939699,
            -0.5337461005479683,
            -0.43968226594909016,
            -0.5164299376534217,
          ],
          qRotZ90,
          qRotX90,
          // w == 0 (180-degree rotations) and exact/near-zero sign ties.
          <double>[0.6, 0.8, 0, 0],
          <double>[0, 1, 0, 0],
          <double>[0, 0, -1, 0],
          <double>[1, 0, 0, 1e-16],
          <double>[1, 0, 0, -1e-16],
          <double>[0.7071067811865476, 0.7071067811865476, 0, 1e-16],
          <double>[0.7071067811865476, 0.7071067811865476, 0, -1e-16],
          <double>[0.7071067811865476, 0.7071067811865476, 0, 0],
        ];
        for (final q in known) {
          expectIdempotentRoundTrip(q);
          expectIdempotentRoundTrip(<double>[
            -q[0],
            -q[1],
            -q[2],
            -q[3],
          ], label: 'negated $q');
        }

        final random = math.Random(0x5EED003);
        for (var i = 0; i < 128; i++) {
          final raw = <double>[
            for (var k = 0; k < 4; k++) random.nextDouble() * 2 - 1,
          ];
          final norm = math.sqrt(
            raw[0] * raw[0] +
                raw[1] * raw[1] +
                raw[2] * raw[2] +
                raw[3] * raw[3],
          );
          final unit = <double>[for (final x in raw) x / norm];
          expectIdempotentRoundTrip(unit, label: 'random[$i] q=$unit');
          expectIdempotentRoundTrip(<double>[
            -unit[0],
            -unit[1],
            -unit[2],
            -unit[3],
          ], label: 'random[$i] -q');
        }
      },
    );

    test('sign-flipped non-axis pairs canonicalize identically', () {
      final random = math.Random(0x51A03);
      for (var i = 0; i < 32; i++) {
        final raw = <double>[
          for (var k = 0; k < 4; k++) random.nextDouble() * 2 - 1,
        ];
        var norm = math.sqrt(
          raw[0] * raw[0] + raw[1] * raw[1] + raw[2] * raw[2] + raw[3] * raw[3],
        );
        if (norm < 1e-3) norm = 1;
        final unit = <double>[for (final x in raw) x / norm];
        final positive = buildSingleRotation(unit);
        final negative = buildSingleRotation(<double>[
          -unit[0],
          -unit[1],
          -unit[2],
          -unit[3],
        ]);
        expect(
          negative[0].restRotation,
          positive[0].restRotation,
          reason: 'pair $i',
        );
        expect(negative.fingerprint, positive.fingerprint, reason: 'pair $i');
      }
    });

    test('non-unit inputs within tolerance normalize once and round-trip', () {
      final base = <double>[
        0.5050690295939699,
        0.5337461005479683,
        0.43968226594909016,
        -0.5164299376534217,
      ];
      for (final scale in <double>[1.00005, 0.99995, 1.00001]) {
        final scaled = <double>[for (final x in base) x * scale];
        final built = buildSingleRotation(scaled);
        final stored = built[0].restRotation;
        // Normalization happened once (raw scaled values are not preserved).
        expect(stored, isNot(scaled));
        final norm = math.sqrt(
          stored[0] * stored[0] +
              stored[1] * stored[1] +
              stored[2] * stored[2] +
              stored[3] * stored[3],
        );
        expect((norm - 1).abs(), lessThanOrEqualTo(1e-12));
        final json1 = jsonEncode(built.toJson());
        final rebuilt = SkeletonDefinition.fromJson(
          jsonDecode(json1) as Map<String, Object?>,
        );
        expect(rebuilt[0].restRotation, stored, reason: 'scale $scale');
        expect(rebuilt.fingerprint, built.fingerprint, reason: 'scale $scale');
        expect(jsonEncode(rebuilt.toJson()), json1, reason: 'scale $scale');
      }
    });
  });

  group('SL-003 fingerprint identity separation', () {
    test(
      'display names, tags and palette names do not change skeleton identity',
      () {
        final fixture = loadFixture('humanoid_scaled_root');
        final baseline = fixture.build();
        final renamedJoints = <SkeletonJointInput>[
          for (final joint in fixture.joints)
            SkeletonJointInput(
              id: joint.id,
              name: 'MeshBone_${joint.name}',
              path: joint.path,
              parentId: joint.parentId,
              restTranslation: joint.restTranslation,
              restRotation: joint.restRotation,
              restScale: joint.restScale,
              tags: <String>[...joint.tags, 'material_gold'],
            ),
        ];
        final renamedPalettes = <SkinPaletteInput>[
          for (final palette in fixture.palettes)
            SkinPaletteInput(
              name: 'material_${palette.name}',
              jointIds: palette.jointIds,
              inverseBindMatrices: palette.inverseBindMatrices,
            ),
        ];
        final variant = SkeletonDefinition.build(
          joints: renamedJoints,
          skinPalettes: renamedPalettes,
        );
        expect(variant.fingerprint, baseline.fingerprint);
        expect(
          variant.joints.map((joint) => joint.id).toList(),
          baseline.joints.map((joint) => joint.id).toList(),
        );
        expect(variant.skinPalettes.map((p) => p.name).toList(), <String>[
          'material_body',
          'material_arms',
        ]);
      },
    );

    test('topology, ids and each rest component change the fingerprint', () {
      final fixture = loadFixture('branched_nonhumanoid');
      final baseline = fixture.build();
      final mutations = <String, List<SkeletonJointInput>>{
        'parent changed': _replaceJoint(
          fixture.joints,
          'tip_left',
          reparent: true,
          parentId: 'trunk',
        ),
        'id renamed': _replaceJoint(
          fixture.joints,
          'tail_tip',
          idOverride: 'tail_tip_v2',
        ),
        'translation changed': _replaceJoint(
          fixture.joints,
          'trunk',
          translation: <double>[0, 0.85, 0],
        ),
        'rotation changed': _replaceJoint(
          fixture.joints,
          'limb_left',
          rotation: <double>[0, 0, 0, 1],
        ),
        'scale changed': _replaceJoint(
          fixture.joints,
          'base',
          scale: <double>[1.6, 1.5, 1.5],
        ),
        'joint removed': <SkeletonJointInput>[
          for (final joint in fixture.joints)
            if (joint.id != 'tail_tip') joint,
        ],
      };
      final seen = <String>{baseline.fingerprint};
      for (final entry in mutations.entries) {
        final mutated = SkeletonDefinition.build(joints: entry.value);
        expect(
          mutated.fingerprint,
          isNot(baseline.fingerprint),
          reason: '${entry.key} must change fingerprint',
        );
        expect(
          seen.add(mutated.fingerprint),
          isTrue,
          reason: '${entry.key} must be distinct from other mutations',
        );
      }
    });
  });

  group('SL-003 direct-binding compatibility', () {
    test('identical skeleton is compatible', () {
      final fixture = loadFixture('humanoid_scaled_root');
      final left = fixture.build();
      final right = SkeletonDefinition.build(
        joints: fixture.joints.reversed.toList(),
        skinPalettes: fixture.palettes,
      );
      final report = left.compareCompatibility(right);
      expect(report.compatible, isTrue);
      expect(report.requiresRetargeting, isFalse);
      expect(report.diagnostics, isEmpty);
      expect(report.maxRestTranslationDelta, 0.0);
      expect(report.maxRestRotationDegrees, 0.0);
      expect(report.maxRestScaleDelta, 0.0);
      expect(report.toJson()['compatible'], isTrue);
      expect(() => left.requireCompatible(right), returnsNormally);
    });

    test('changed parent fails direct binding and suggests retargeting', () {
      final fixture = loadFixture('branched_nonhumanoid');
      final baseline = fixture.build();
      final modified = SkeletonDefinition.build(
        joints: _replaceJoint(
          fixture.joints,
          'tip_left',
          reparent: true,
          parentId: 'trunk',
        ),
        skinPalettes: fixture.palettes,
      );
      expect(modified.fingerprint, isNot(baseline.fingerprint));
      final report = baseline.compareCompatibility(modified);
      expect(report.compatible, isFalse);
      expect(report.requiresRetargeting, isTrue);
      expect(report.leftFingerprint, baseline.fingerprint);
      expect(report.rightFingerprint, modified.fingerprint);
      final parentDiagnostic = report.diagnostics.firstWhere(
        (diagnostic) => diagnostic.code == 'skeleton.incompatible_parent',
      );
      expect(parentDiagnostic.stage, 'skeleton.compatibility');
      expect(parentDiagnostic.severity, DiagnosticSeverity.error);
      expect(parentDiagnostic.nodeId, 'tip_left');
      expect(parentDiagnostic.fieldPath, contains('.parent'));
      expect(
        parentDiagnostic.message,
        contains('parent changed from "limb_left" (left) to "trunk" (right)'),
      );
      expect(parentDiagnostic.remediation, contains('Retarget'));
      expect(
        report.diagnostics.every((d) => d.remediation!.contains('Retarget')),
        isTrue,
      );
      expect(report.toJson()['diagnostics'], isA<List<Object?>>());

      final failure = _captureFailure(
        () => baseline.requireCompatible(modified),
      );
      expect(failure.message, contains('not directly compatible'));
      expect(
        failure.diagnostics.map((diagnostic) => diagnostic.code),
        contains('skeleton.incompatible_parent'),
      );
      expect(
        failure.diagnostics.every(
          (diagnostic) => diagnostic.remediation!.contains('Retarget'),
        ),
        isTrue,
      );
    });

    test(
      'materially different rest translation, rotation and scale are diagnosed',
      () {
        final fixture = loadFixture('humanoid_scaled_root');
        final baseline = fixture.build();

        final translated = SkeletonDefinition.build(
          joints: _replaceJoint(
            fixture.joints,
            'chest',
            translation: <double>[0, 0.55, 0],
          ),
          skinPalettes: fixture.palettes,
        );
        final translationReport = baseline.compareCompatibility(translated);
        expect(translationReport.compatible, isFalse);
        expect(translationReport.maxRestTranslationDelta, closeTo(0.25, 1e-12));
        final translationDiagnostic = translationReport.diagnostics.firstWhere(
          (diagnostic) => diagnostic.code == 'skeleton.incompatible_rest',
        );
        expect(translationDiagnostic.nodeId, 'chest');
        expect(translationDiagnostic.message, contains('0.250000 m'));
        expect(translationDiagnostic.remediation, contains('Retarget'));

        // Rotate spine by an extra 30 degrees about +Z relative to baseline.
        final baselineSpine = baseline[baseline.indexOfId('spine')!];
        final angle = math.pi / 6;
        final deltaRotation = <double>[
          0,
          0,
          math.sin(angle / 2),
          math.cos(angle / 2),
        ];
        final rotatedQuaternion = _quatMultiply(
          baselineSpine.restRotation,
          deltaRotation,
        );
        final rotated = SkeletonDefinition.build(
          joints: _replaceJoint(
            fixture.joints,
            'spine',
            rotation: rotatedQuaternion,
          ),
          skinPalettes: fixture.palettes,
        );
        final rotationReport = baseline.compareCompatibility(rotated);
        expect(rotationReport.compatible, isFalse);
        expect(rotationReport.maxRestRotationDegrees, closeTo(30.0, 1e-6));
        final rotationDiagnostic = rotationReport.diagnostics.firstWhere(
          (diagnostic) => diagnostic.code == 'skeleton.incompatible_rest',
        );
        expect(rotationDiagnostic.nodeId, 'spine');
        expect(rotationDiagnostic.message, contains('30.0000 deg'));

        final scaled = SkeletonDefinition.build(
          joints: _replaceJoint(
            fixture.joints,
            'head',
            scale: <double>[1.25, 1, 1],
          ),
          skinPalettes: fixture.palettes,
        );
        final scaleReport = baseline.compareCompatibility(scaled);
        expect(scaleReport.compatible, isFalse);
        expect(scaleReport.maxRestScaleDelta, closeTo(0.25, 1e-12));
        final scaleDiagnostic = scaleReport.diagnostics.firstWhere(
          (diagnostic) => diagnostic.code == 'skeleton.incompatible_rest',
        );
        expect(scaleDiagnostic.nodeId, 'head');
        expect(scaleDiagnostic.message, contains('0.250000'));
      },
    );

    test('float32 scene-node TRS rounding within budgets is compatible', () {
      double float32(double value) {
        final data = ByteData(4)..setFloat32(0, value, Endian.big);
        return data.getFloat32(0, Endian.big);
      }

      final fixture = loadFixture('humanoid_scaled_root');
      List<SkeletonJointInput> quantizedInputs() {
        return <SkeletonJointInput>[
          for (final joint in fixture.joints)
            SkeletonJointInput(
              id: joint.id,
              name: joint.name,
              path: joint.path,
              parentId: joint.parentId,
              restTranslation: <double>[
                for (final value in joint.restTranslation) float32(value),
              ],
              restRotation: <double>[
                for (final value in joint.restRotation) float32(value),
              ],
              restScale: <double>[
                for (final value in joint.restScale) float32(value),
              ],
              tags: joint.tags,
            ),
        ];
      }

      final baseline = fixture.build();
      final quantized = SkeletonDefinition.build(
        joints: quantizedInputs(),
        skinPalettes: fixture.palettes,
      );
      expect(quantized.fingerprint, isNot(baseline.fingerprint));
      final report = baseline.compareCompatibility(quantized);
      expect(report.compatible, isTrue);
      expect(report.requiresRetargeting, isFalse);
      expect(report.diagnostics, isEmpty);
      expect(report.maxRestTranslationDelta, lessThanOrEqualTo(1e-4));
      expect(report.maxRestRotationDegrees, lessThanOrEqualTo(0.05));
      expect(report.maxRestScaleDelta, lessThanOrEqualTo(1e-4));
      expect(report.toJson()['diagnostics'], isEmpty);
      expect(() => baseline.requireCompatible(quantized), returnsNormally);

      // 0.15 vs float32(0.15) (~5.96e-9 m) and 0.3 vs 0.3000000119
      // (~1.19e-8 m) both stay within the 0.1 mm budget.
      expect(float32(0.15), closeTo(0.15000000596046448, 1e-15));
      final at015 = SkeletonDefinition.build(
        joints: _replaceJoint(
          fixture.joints,
          'chest',
          translation: <double>[0, 0.15, 0],
        ),
        skinPalettes: fixture.palettes,
      );
      final at015f = SkeletonDefinition.build(
        joints: _replaceJoint(
          fixture.joints,
          'chest',
          translation: <double>[0, float32(0.15), 0],
        ),
        skinPalettes: fixture.palettes,
      );
      final report015 = at015.compareCompatibility(at015f);
      expect(report015.compatible, isTrue);
      expect(report015.diagnostics, isEmpty);
      expect(
        report015.maxRestTranslationDelta,
        closeTo(5.960464477539063e-9, 1e-12),
      );

      final at030 = SkeletonDefinition.build(
        joints: _replaceJoint(
          fixture.joints,
          'chest',
          translation: <double>[0, 0.3, 0],
        ),
        skinPalettes: fixture.palettes,
      );
      final at030f = SkeletonDefinition.build(
        joints: _replaceJoint(
          fixture.joints,
          'chest',
          translation: <double>[0, 0.3000000119, 0],
        ),
        skinPalettes: fixture.palettes,
      );
      final report030 = at030.compareCompatibility(at030f);
      expect(report030.compatible, isTrue);
      expect(report030.diagnostics, isEmpty);
      expect(
        report030.maxRestTranslationDelta,
        closeTo(1.190000000000003e-8, 1e-12),
      );
    });

    test('rest delta budgets accept just-below and reject just-above', () {
      final fixture = loadFixture('humanoid_scaled_root');
      final baseline = fixture.build();
      final spine = baseline[baseline.indexOfId('spine')!];

      List<double> rotatedByDegrees(double degrees) {
        final half = degrees * math.pi / 180 / 2;
        return _quatMultiply(spine.restRotation, <double>[
          0,
          0,
          math.sin(half),
          math.cos(half),
        ]);
      }

      // Within budgets: 5e-5 m translation, 0.04 deg rotation, 5e-5 scale.
      final within = SkeletonDefinition.build(
        joints: _replaceJoint(
          _replaceJoint(
            _replaceJoint(
              fixture.joints,
              'chest',
              translation: <double>[0.00005, 0.3, 0],
            ),
            'spine',
            rotation: rotatedByDegrees(0.04),
          ),
          'head',
          scale: <double>[1.00005, 1, 1],
        ),
        skinPalettes: fixture.palettes,
      );
      final withinReport = baseline.compareCompatibility(within);
      expect(withinReport.compatible, isTrue);
      expect(withinReport.diagnostics, isEmpty);
      expect(withinReport.maxRestTranslationDelta, closeTo(5e-5, 1e-9));
      expect(withinReport.maxRestRotationDegrees, closeTo(0.04, 1e-6));
      expect(withinReport.maxRestScaleDelta, closeTo(5e-5, 1e-9));
      expect(() => baseline.requireCompatible(within), returnsNormally);

      // Just above each budget stays incompatible with retargeting diagnostics.
      final overTranslation = baseline.compareCompatibility(
        SkeletonDefinition.build(
          joints: _replaceJoint(
            fixture.joints,
            'chest',
            translation: <double>[0.0002, 0.3, 0],
          ),
          skinPalettes: fixture.palettes,
        ),
      );
      expect(overTranslation.compatible, isFalse);
      expect(
        overTranslation.diagnostics.map((d) => d.code),
        contains('skeleton.incompatible_rest'),
      );
      expect(overTranslation.maxRestTranslationDelta, closeTo(2e-4, 1e-9));

      final overRotation = baseline.compareCompatibility(
        SkeletonDefinition.build(
          joints: _replaceJoint(
            fixture.joints,
            'spine',
            rotation: rotatedByDegrees(0.06),
          ),
          skinPalettes: fixture.palettes,
        ),
      );
      expect(overRotation.compatible, isFalse);
      expect(
        overRotation.diagnostics.map((d) => d.code),
        contains('skeleton.incompatible_rest'),
      );
      expect(overRotation.maxRestRotationDegrees, closeTo(0.06, 1e-6));
      expect(overRotation.diagnostics.first.remediation, contains('Retarget'));

      final overScale = baseline.compareCompatibility(
        SkeletonDefinition.build(
          joints: _replaceJoint(
            fixture.joints,
            'head',
            scale: <double>[1.0002, 1, 1],
          ),
          skinPalettes: fixture.palettes,
        ),
      );
      expect(overScale.compatible, isFalse);
      expect(
        overScale.diagnostics.map((d) => d.code),
        contains('skeleton.incompatible_rest'),
      );
      expect(overScale.maxRestScaleDelta, closeTo(2e-4, 1e-9));
    });

    test('changed id order or joint count is a topology incompatibility', () {
      final fixture = loadFixture('duplicate_names');
      final baseline = fixture.build();

      final renamed = SkeletonDefinition.build(
        joints: _replaceJoint(
          fixture.joints,
          'middle',
          idOverride: 'middle_v2',
        ),
        skinPalettes: <SkinPaletteInput>[
          SkinPaletteInput(
            name: 'all',
            jointIds: <String>[
              for (final jointId in fixture.palettes.first.jointIds)
                if (jointId == 'middle') 'middle_v2' else jointId,
            ],
            inverseBindMatrices: fixture.palettes.first.inverseBindMatrices,
          ),
        ],
      );
      final renameReport = baseline.compareCompatibility(renamed);
      expect(renameReport.compatible, isFalse);
      expect(
        renameReport.diagnostics.map((diagnostic) => diagnostic.code),
        contains('skeleton.incompatible_topology'),
      );

      final reduced = SkeletonDefinition.build(
        joints: <SkeletonJointInput>[
          for (final joint in fixture.joints)
            if (joint.id != 'left_unique') joint,
        ],
      );
      final countReport = baseline.compareCompatibility(reduced);
      expect(countReport.compatible, isFalse);
      expect(
        countReport.diagnostics.single.code,
        'skeleton.incompatible_topology',
      );
      expect(
        countReport.diagnostics.single.message,
        contains('5 (left) versus 4 (right)'),
      );
    });
  });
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
