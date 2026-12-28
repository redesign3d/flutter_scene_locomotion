/// SL-012 skeleton normalization: basis matrices, rest transforms, palettes,
/// mapping priority and structured failure diagnostics.
library;

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/import/normalize.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_hash.dart';

import 'normalize_fixtures.dart';
import 'normalize_test_support.dart';

Map<String, Object?> _mappingEntry(
  NormalizedSkeleton normalized,
  String sourcePath,
) {
  final entries = normalized.metadata['mapping']! as List<Object?>;
  for (final entry in entries) {
    final map = entry! as Map<String, Object?>;
    if (map['sourcePath'] == sourcePath) return map;
  }
  fail('No mapping entry for source path "$sourcePath"');
}

void _expectCanonicalRest(
  NormalizedSkeleton normalized, {
  required String label,
}) {
  final definition = normalized.definition;
  expect(definition.jointCount, canonicalHumanoidJoints.length, reason: label);
  for (final spec in canonicalHumanoidJoints) {
    final index = definition.indexOfId(spec.canonicalId);
    expect(index, isNotNull, reason: '$label missing ${spec.canonicalId}');
    final joint = definition[index!];
    expect(joint.name, spec.canonicalName, reason: label);
    expectVecClose(
      joint.restTranslation,
      spec.translation,
      tolerance: 1e-9,
      reason: '$label ${spec.canonicalId}.restTranslation',
    );
    expectVecClose(
      joint.restRotation,
      const <double>[0, 0, 0, 1],
      tolerance: 1e-9,
      reason: '$label ${spec.canonicalId}.restRotation',
    );
    expectVecClose(
      joint.restScale,
      const <double>[1, 1, 1],
      tolerance: 1e-9,
      reason: '$label ${spec.canonicalId}.restScale',
    );
  }
  expect(definition.indexOfPath('Hips'), isNotNull, reason: label);
  expect(
    definition.indexOfPath(
      'Hips/Spine/Spine1/Spine2/LeftShoulder/LeftUpperArm/LeftLowerArm/LeftHand',
    ),
    isNotNull,
    reason: label,
  );
}

void main() {
  group('basis conversion and canonical rest', () {
    test('centimetre Z-up fixture converts to metres in runtime basis', () {
      final fixture = buildHumanoidFixture(basis: cmZUpBasis);
      final normalized = SkeletonNormalizer.normalizeSkeleton(
        source: fixture.skeleton,
        basis: cmZUpBasis,
      );
      _expectCanonicalRest(normalized, label: 'cm Z-up');
      expect(normalized.definition.indexOfId('hips'), isNotNull);
      expect(
        normalized.definition.restWorldMatrices[normalized.definition.indexOfId(
          'hips',
        )!][13],
        closeTo(1.0, 1e-9),
      );
      expectVecClose(
        normalized.basisMatrix,
        refBasisMatrix(cmZUpBasis),
        tolerance: 1e-12,
        reason: 'cm Z-up basis matrix',
      );
      // Known signed-permutation entries of the basis matrix.
      expect(normalized.basisMatrix[0], closeTo(0.01, 1e-12));
      expect(normalized.basisMatrix[6], closeTo(-0.01, 1e-12));
      expect(normalized.basisMatrix[9], closeTo(0.01, 1e-12));
      expect(normalized.sourceBasis.unitScaleMetres, 0.01);
      expect(normalized.metadata['rightHanded'], isTrue);
      expect(normalized.metadata['forwardAxis'], '+Y');
      expect(normalized.metadata['unitScaleMetres'], 0.01);
      expect(normalized.metadata['facingOffsetRadians'], 0.0);
      expect(normalized.metadata['profile'], 'mixamo');
      expect(normalized.sourceJointIdToRuntimeId['Hips'], 'hips');
      expect(normalized.sourceJointIdToRuntimeId['LeftArm'], 'leftUpperArm');
      expect(
        normalized.sourceJointIdToRuntimeId['LeftForeArm'],
        'leftLowerArm',
      );
      expect(normalized.sourceJointIdToRuntimeId['LeftUpLeg'], 'leftUpperLeg');
      expect(normalized.metadata['mappingConfidence'], 1.0);
      final mapping = normalized.metadata['mapping']! as List<Object?>;
      expect(mapping.length, canonicalHumanoidJoints.length);
      for (final entry in mapping) {
        final map = entry! as Map<String, Object?>;
        expect(map['method'], 'profile');
        expect(map['confidence'], 1.0);
      }
    });

    test('metre Y-up fixture converts identically and is deterministic', () {
      final fixture = buildHumanoidFixture(basis: runtimeBasis);
      final first = SkeletonNormalizer.normalizeSkeleton(
        source: fixture.skeleton,
        basis: runtimeBasis,
      );
      final second = SkeletonNormalizer.normalizeSkeleton(
        source: fixture.skeleton,
        basis: runtimeBasis,
      );
      _expectCanonicalRest(first, label: 'metre Y-up');
      expectVecClose(
        first.basisMatrix,
        refBasisMatrix(runtimeBasis),
        tolerance: 1e-12,
        reason: 'runtime basis matrix',
      );
      expect(first.definition.fingerprint, second.definition.fingerprint);
      final cm = buildHumanoidFixture(basis: cmZUpBasis);
      final cmNormalized = SkeletonNormalizer.normalizeSkeleton(
        source: cm.skeleton,
        basis: cmZUpBasis,
      );
      expect(
        cmNormalized.definition.fingerprint,
        first.definition.fingerprint,
        reason: 'cm Z-up and metre Y-up fixtures describe the same rig',
      );
      // Rest axes and bone lengths are recorded by the normalizer.
      final restAxes = first.metadata['restAxes']! as Map<String, Object?>;
      expectRestQuatClose(restAxes['leftUpperArm']! as List<Object?>, [
        0,
        0,
        0,
        1,
      ]);
      final boneLengths =
          first.metadata['boneLengths']! as Map<String, Object?>;
      expect(boneLengths['leftLowerArm']! as double, closeTo(0.28, 1e-9));
      expect(boneLengths['leftFoot']! as double, closeTo(0.45, 1e-9));
      final bind =
          first.metadata['bindToRestAdjustment']! as Map<String, Object?>;
      expect(bind['adjustedJointCount'], 0);
      expect(bind['maxTranslationDeltaMetres'], closeTo(0, 1e-12));
    });

    test('facing offset applies one half-turn at root only', () {
      final canonical = SkeletonNormalizer.normalizeSkeleton(
        source: buildHumanoidFixture(basis: runtimeBasis).skeleton,
        basis: runtimeBasis,
      );
      final fixture = buildHumanoidFixture(basis: facingPiBasis);
      final normalized = SkeletonNormalizer.normalizeSkeleton(
        source: fixture.skeleton,
        basis: facingPiBasis,
      );
      _expectCanonicalRest(normalized, label: 'facing pi');
      expect(
        normalized.definition.fingerprint,
        canonical.definition.fingerprint,
        reason: '+Z authored model with one half-turn matches -Z model',
      );
      expectVecClose(
        normalized.basisMatrix,
        refBasisMatrix(facingPiBasis),
        tolerance: 1e-12,
        reason: 'facing pi basis matrix',
      );
      expect(normalized.basisMatrix[0], closeTo(-1, 1e-12));
      expect(normalized.basisMatrix[5], closeTo(1, 1e-12));
      expect(normalized.basisMatrix[10], closeTo(-1, 1e-12));
      expect(
        normalized.metadata['facingOffsetRadians'],
        closeTo(math.pi, 1e-12),
      );
      expect(normalized.metadata['facingAppliedToRootPaths'], <Object?>[
        'Armature/Hips',
      ]);
    });

    test('rotated parent does not cause a second facing correction', () {
      final yaw60 = refQuatFromAxisAngle(<double>[0, 1, 0], 60 * math.pi / 180);
      final fixture = buildHumanoidFixture(
        basis: facingPiBasis,
        restRotationRuntime: <String, List<double>>{'hips': yaw60},
      );
      final normalized = SkeletonNormalizer.normalizeSkeleton(
        source: fixture.skeleton,
        basis: facingPiBasis,
      );
      final hips =
          normalized.definition[normalized.definition.indexOfId('hips')!];
      expect(
        refRotationDegrees(hips.restRotation, yaw60),
        lessThan(1e-6),
        reason: 'single facing correction leaves the parent yaw intact',
      );
      final hipsWorld = normalized
          .definition
          .restWorldMatrices[normalized.definition.indexOfId('hips')!];
      final forward = <double>[-hipsWorld[8], -hipsWorld[9], -hipsWorld[10]];
      // Runtime forward -Z rotated by +60 degrees about Y.
      final expectedForward = <double>[
        -math.sin(60 * math.pi / 180),
        0,
        -math.cos(60 * math.pi / 180),
      ];
      expectVecClose(
        forward,
        expectedForward,
        tolerance: 1e-9,
        reason: 'rotated parent forward with one facing correction',
      );
      // Every non-root local rest rotation stays identity.
      for (final joint in normalized.definition.joints) {
        if (joint.id == 'hips') continue;
        expectVecClose(
          joint.restRotation,
          const <double>[0, 0, 0, 1],
          tolerance: 1e-9,
          reason: '${joint.id} must not receive a per-bone facing turn',
        );
      }
    });

    test('left-handed +Z-forward basis reflects Z and preserves sides', () {
      final normalized = SkeletonNormalizer.normalizeSkeleton(
        source: buildHumanoidFixture(basis: leftHandedZForwardBasis).skeleton,
        basis: leftHandedZForwardBasis,
      );
      _expectCanonicalRest(normalized, label: 'left-handed Z-forward');
      expectVecClose(
        normalized.basisMatrix,
        refBasisMatrix(leftHandedZForwardBasis),
        tolerance: 1e-12,
        reason: 'left-handed basis matrix',
      );
      expect(normalized.basisMatrix[10], closeTo(-1, 1e-12));
      final definition = normalized.definition;
      final leftHandWorld =
          definition.restWorldMatrices[definition.indexOfId('leftHand')!];
      final rightHandWorld =
          definition.restWorldMatrices[definition.indexOfId('rightHand')!];
      expect(leftHandWorld[12], lessThan(0));
      expect(rightHandWorld[12], greaterThan(0));
      expect(
        normalized.definition.fingerprint,
        SkeletonNormalizer.normalizeSkeleton(
          source: buildHumanoidFixture(basis: runtimeBasis).skeleton,
          basis: runtimeBasis,
        ).definition.fingerprint,
      );
    });

    test('basis matrix inverse is stored and validated for every basis', () {
      for (final basis in <SourceBasis>[
        runtimeBasis,
        cmZUpBasis,
        facingPiBasis,
        leftHandedZForwardBasis,
      ]) {
        final normalized = SkeletonNormalizer.normalizeSkeleton(
          source: buildHumanoidFixture(basis: basis).skeleton,
          basis: basis,
        );
        expect(normalized.basisMatrix.length, 16);
        expect(normalized.inverseBasisMatrix.length, 16);
        for (final value in <double>[
          ...normalized.basisMatrix,
          ...normalized.inverseBasisMatrix,
        ]) {
          expect(value.isFinite, isTrue);
        }
        final forwardProduct = refMatrixMultiply4(
          normalized.basisMatrix,
          normalized.inverseBasisMatrix,
        );
        final inverseProduct = refMatrixMultiply4(
          normalized.inverseBasisMatrix,
          normalized.basisMatrix,
        );
        for (var i = 0; i < 16; i++) {
          final expected = i % 5 == 0 ? 1.0 : 0.0;
          expect(
            (forwardProduct[i] - expected).abs(),
            lessThan(1e-9),
            reason: 'basis * inverse entry $i',
          );
          expect(
            (inverseProduct[i] - expected).abs(),
            lessThan(1e-9),
            reason: 'inverse * basis entry $i',
          );
        }
        expect(normalized.metadata['inverseBasisMatrix'], isA<List<Object?>>());
      }
    });

    test('invalid bases are rejected with structured diagnostics', () {
      final fixture = buildHumanoidFixture();
      final invalidBases = <SourceBasis>[
        const SourceBasis(
          rightAxis: '+X',
          upAxis: '+X',
          forwardAxis: '-Z',
          rightHanded: true,
          unitScaleMetres: 1,
        ),
        const SourceBasis(
          rightAxis: '+X',
          upAxis: '+Y',
          forwardAxis: '+Z',
          rightHanded: true,
          unitScaleMetres: 1,
        ),
        const SourceBasis(
          rightAxis: '+X',
          upAxis: '+Y',
          forwardAxis: '-Z',
          rightHanded: true,
          unitScaleMetres: 0,
        ),
        const SourceBasis(
          rightAxis: '+X',
          upAxis: '+Y',
          forwardAxis: '-Z',
          rightHanded: true,
          unitScaleMetres: -2,
        ),
        const SourceBasis(
          rightAxis: '+X',
          upAxis: '+Y',
          forwardAxis: '-Z',
          rightHanded: true,
          unitScaleMetres: double.nan,
        ),
        const SourceBasis(
          rightAxis: '+X',
          upAxis: '+Y',
          forwardAxis: '-Z',
          rightHanded: true,
          unitScaleMetres: 1,
          facingOffsetRadians: double.infinity,
        ),
        const SourceBasis(
          rightAxis: '+W',
          upAxis: '+Y',
          forwardAxis: '-Z',
          rightHanded: true,
          unitScaleMetres: 1,
        ),
      ];
      for (final basis in invalidBases) {
        final error = captureLocomotionError(
          () => SkeletonNormalizer.normalizeSkeleton(
            source: fixture.skeleton,
            basis: basis,
          ),
        );
        expect(
          hasDiagnosticCode(error, 'source.invalid_basis'),
          isTrue,
          reason: 'basis ${basis.toJson()} produced ${error.diagnostics}',
        );
      }
    });
  });

  group('mapping resolution, namespaces and priorities', () {
    test('Mixamo namespaces map to identical canonical rig', () {
      final plain = SkeletonNormalizer.normalizeSkeleton(
        source: buildHumanoidFixture().skeleton,
        basis: runtimeBasis,
      );
      for (final namespace in <String>['mixamorig:', 'mixamorig1:']) {
        final fixture = buildHumanoidFixture(namespace: namespace);
        final normalized = SkeletonNormalizer.normalizeSkeleton(
          source: fixture.skeleton,
          basis: runtimeBasis,
        );
        _expectCanonicalRest(normalized, label: namespace);
        expect(
          normalized.definition.fingerprint,
          plain.definition.fingerprint,
          reason: namespace,
        );
        expect(normalized.sourceJointIdToRuntimeId['${namespace}Hips'], 'hips');
        expect(normalized.metadata['mappingConfidence'], closeTo(0.98, 1e-12));
        final entry = _mappingEntry(
          normalized,
          fixture.canonicalToSourcePath['leftUpperArm']!,
        );
        expect(entry['method'], 'profileNamespace');
        expect(entry['confidence'], 0.98);
        expect(entry['strippedNamespace'], isTrue);
        expect(entry['baseName'], 'LeftArm');
        expect(
          normalized.diagnostics.any(
            (d) => d.code == 'normalize.namespace_stripped',
          ),
          isTrue,
        );
      }
    });

    test('full path explicit beats explicit alias beats profile', () {
      // Full path override wins over an alias override that would map the same
      // source joint to rightLowerArm; profile would not recognize WeirdBone.
      final fixture = buildHumanoidFixture(
        rename: <String, String>{'leftLowerArm': 'WeirdBone'},
      );
      final weirdPath = fixture.canonicalToSourcePath['leftLowerArm']!;
      final normalized = SkeletonNormalizer.normalizeSkeleton(
        source: fixture.skeleton,
        basis: runtimeBasis,
        explicitMapping: <String, String>{
          weirdPath: 'leftLowerArm',
          'WeirdBone': 'rightLowerArm',
        },
      );
      expect(normalized.definition.indexOfId('leftLowerArm'), isNotNull);
      expect(normalized.definition.indexOfId('rightLowerArm'), isNotNull);
      final weird = _mappingEntry(normalized, weirdPath);
      expect(weird['method'], 'explicitFullPath');
      expect(weird['targetId'], 'leftLowerArm');
      final rightForeArm = _mappingEntry(
        normalized,
        fixture.canonicalToSourcePath['rightLowerArm']!,
      );
      expect(rightForeArm['method'], 'profile');
      expect(rightForeArm['targetId'], 'rightLowerArm');
    });

    test('explicit alias overrides profile mapping', () {
      final fixture = buildHumanoidFixture();
      final normalized = SkeletonNormalizer.normalizeSkeleton(
        source: fixture.skeleton,
        basis: runtimeBasis,
        explicitMapping: const <String, String>{'LeftToeBase': 'leftToeExtra'},
      );
      expect(normalized.definition.indexOfId('leftToeExtra'), isNotNull);
      expect(normalized.definition.indexOfId('leftToeBase'), isNull);
      final entry = _mappingEntry(
        normalized,
        fixture.canonicalToSourcePath['leftToeBase']!,
      );
      expect(entry['method'], 'explicitCustom');
      expect(entry['targetId'], 'leftToeExtra');
      final custom = normalized
          .definition[normalized.definition.indexOfId('leftToeExtra')!];
      expect(custom.parent, normalized.definition.indexOfId('leftFoot'));
      expect(custom.path, endsWith('/leftToeExtra'));
    });

    test('profile mapping is used when no explicit override matches', () {
      final fixture = buildHumanoidFixture();
      final normalized = SkeletonNormalizer.normalizeSkeleton(
        source: fixture.skeleton,
        basis: runtimeBasis,
      );
      final entry = _mappingEntry(
        normalized,
        fixture.canonicalToSourcePath['leftLowerArm']!,
      );
      expect(entry['method'], 'profile');
      expect(entry['targetId'], 'leftLowerArm');
    });

    test(
      'explicit mapping accepts canonical target paths and rejects unknown paths',
      () {
        final reference = SkeletonNormalizer.normalizeSkeleton(
          source: buildHumanoidFixture().skeleton,
          basis: runtimeBasis,
        );
        final targetPathFor = <String, String>{
          for (final joint in reference.definition.joints) joint.id: joint.path,
        };
        expect(
          targetPathFor['leftHand'],
          'Hips/Spine/Spine1/Spine2/LeftShoulder/LeftUpperArm/LeftLowerArm/LeftHand',
        );
        expect(
          targetPathFor['leftToeBase'],
          'Hips/LeftUpperLeg/LeftLowerLeg/LeftFoot/LeftToeBase',
        );

        final renamedFixture = buildHumanoidFixture(
          rename: const <String, String>{'leftHand': 'Left_Hand'},
        );
        final renamedPath = renamedFixture.canonicalToSourcePath['leftHand']!;
        final normalized = SkeletonNormalizer.normalizeSkeleton(
          source: renamedFixture.skeleton,
          basis: runtimeBasis,
          explicitMapping: <String, String>{
            renamedPath: targetPathFor['leftHand']!,
          },
        );
        expect(
          normalized.definition.fingerprint,
          reference.definition.fingerprint,
        );
        final entry = _mappingEntry(normalized, renamedPath);
        expect(entry['method'], 'explicitFullPath');
        expect(entry['targetId'], 'leftHand');

        // Alias-keyed values may also be canonical target paths.
        final aliasFixture = buildHumanoidFixture();
        final aliasNormalized = SkeletonNormalizer.normalizeSkeleton(
          source: aliasFixture.skeleton,
          basis: runtimeBasis,
          explicitMapping: <String, String>{
            'LeftToeBase': targetPathFor['leftToeBase']!,
          },
        );
        expect(aliasNormalized.definition.indexOfId('leftToeBase'), isNotNull);
        expect(aliasNormalized.definition.jointCount, 22);
        final aliasEntry = _mappingEntry(
          aliasNormalized,
          aliasFixture.canonicalToSourcePath['leftToeBase']!,
        );
        expect(aliasEntry['method'], 'explicitAlias');
        expect(aliasEntry['targetId'], 'leftToeBase');

        final unknownPathError = captureLocomotionError(
          () => SkeletonNormalizer.normalizeSkeleton(
            source: renamedFixture.skeleton,
            basis: runtimeBasis,
            explicitMapping: <String, String>{
              renamedPath: 'Hips/Spine/NotAJoint',
            },
          ),
        );
        expectDiagnosticContains(
          unknownPathError,
          'normalize.unknown_target_joint',
          messageContains: <String>[
            'sourcePath "$renamedPath"',
            'unknown target path "Hips/Spine/NotAJoint"',
            'classification=invalid',
          ],
          remediationContains: <String>[
            'canonical target joint id',
            'canonical target path',
            'required override',
          ],
        );
      },
    );

    test('missing required bone fails with both paths and override', () {
      final fixture = buildHumanoidFixture(omit: <String>{'leftHand'});
      final error = captureLocomotionError(
        () => SkeletonNormalizer.normalizeSkeleton(
          source: fixture.skeleton,
          basis: runtimeBasis,
        ),
      );
      expectDiagnosticContains(
        error,
        'normalize.missing_required_joint',
        messageContains: <String>[
          'targetPath "Hips/Spine/Spine1/Spine2/LeftShoulder/LeftUpperArm/LeftLowerArm/LeftHand"',
          'sourcePath "Armature/Hips/Spine/Spine1/Spine2/LeftShoulder/LeftArm/LeftForeArm"',
          'classification=requiresRetargeting',
        ],
        remediationContains: <String>['explicitMapping', 'required override'],
      );
    });

    test('invalid parent relationship fails with both paths and override', () {
      final fixture = buildHumanoidFixture(
        parentOverrides: const <String, String>{'leftUpperArm': 'spine1'},
      );
      final error = captureLocomotionError(
        () => SkeletonNormalizer.normalizeSkeleton(
          source: fixture.skeleton,
          basis: runtimeBasis,
        ),
      );
      expectDiagnosticContains(
        error,
        'normalize.invalid_parent',
        messageContains: <String>[
          'sourcePath "Armature/Hips/Spine/Spine1/LeftArm"',
          'targetPath "Hips/Spine/Spine1/Spine2/LeftShoulder/LeftUpperArm"',
        ],
        remediationContains: <String>[
          'explicitMapping',
          'required override',
          'SL-036/037',
        ],
      );
    });

    test('ambiguous duplicate source names fail with both paths', () {
      final fixture = buildHumanoidFixture(
        displayNameOverrides: const <String, String>{'spine1': 'Spine'},
      );
      final error = captureLocomotionError(
        () => SkeletonNormalizer.normalizeSkeleton(
          source: fixture.skeleton,
          basis: runtimeBasis,
        ),
      );
      expectDiagnosticContains(
        error,
        'normalize.ambiguous_mapping',
        messageContains: <String>[
          'Armature/Hips/Spine',
          'Armature/Hips/Spine/Spine',
          'targetPath "Hips/Spine"',
        ],
        remediationContains: <String>['explicitMapping', 'required override'],
      );
    });

    test(
      'namespace stripping collision fails and explicit override resolves it',
      () {
        final base = buildHumanoidFixture(namespace: 'mixamorig:');
        final hips = base.skeleton.byId('mixamorig:Hips')!;
        final extra = SourceJoint(
          id: 'mixamorig1:Hips',
          name: 'mixamorig1:Hips',
          path: 'mixamorig1:Hips',
          restTranslation: hips.restTranslation,
          restRotation: hips.restRotation,
          restScale: hips.restScale,
        );
        final colliding = base.skeleton.copyWith(
          joints: <SourceJoint>[...base.skeleton.joints, extra],
        );
        final error = captureLocomotionError(
          () => SkeletonNormalizer.normalizeSkeleton(
            source: colliding,
            basis: runtimeBasis,
          ),
        );
        expectDiagnosticContains(
          error,
          'normalize.namespace_collision',
          messageContains: <String>[
            'Armature/mixamorig:Hips',
            'mixamorig1:Hips',
            'targetPath "Hips"',
          ],
          remediationContains: <String>['explicitMapping', 'required override'],
        );
        final resolved = SkeletonNormalizer.normalizeSkeleton(
          source: colliding,
          basis: runtimeBasis,
          explicitMapping: const <String, String>{
            'mixamorig:Hips': 'hips',
            'mixamorig1:Hips': 'hipsDuplicate',
          },
        );
        expect(resolved.definition.indexOfId('hips'), isNotNull);
        expect(resolved.definition.indexOfId('hipsDuplicate'), isNotNull);
        expect(
          resolved
              .definition[resolved.definition.indexOfId('hipsDuplicate')!]
              .parent,
          -1,
        );
      },
    );

    test('uncertain correspondence requires an authored map', () {
      final fixture = buildHumanoidFixture(
        rename: const <String, String>{'leftHand': 'Left_Hand'},
      );
      final renamedPath = fixture.canonicalToSourcePath['leftHand']!;
      final error = captureLocomotionError(
        () => SkeletonNormalizer.normalizeSkeleton(
          source: fixture.skeleton,
          basis: runtimeBasis,
        ),
      );
      expectDiagnosticContains(
        error,
        'normalize.requires_authored_map',
        messageContains: <String>[
          'sourcePath "$renamedPath"',
          'targetPath "Hips/Spine/Spine1/Spine2/LeftShoulder/LeftUpperArm/LeftLowerArm/LeftHand"',
          'confidence 0.7',
        ],
        remediationContains: <String>['explicitMapping', 'required override'],
      );
      final mapped = SkeletonNormalizer.normalizeSkeleton(
        source: fixture.skeleton,
        basis: runtimeBasis,
        explicitMapping: <String, String>{renamedPath: 'leftHand'},
      );
      final canonical = SkeletonNormalizer.normalizeSkeleton(
        source: buildHumanoidFixture().skeleton,
        basis: runtimeBasis,
      );
      expect(mapped.definition.fingerprint, canonical.definition.fingerprint);
      final entry = _mappingEntry(mapped, renamedPath);
      expect(entry['method'], 'explicitFullPath');
      expect(entry['targetId'], 'leftHand');
    });

    test('unknown profile and invalid rest data are structured errors', () {
      final fixture = buildHumanoidFixture();
      final profileError = captureLocomotionError(
        () => SkeletonNormalizer.normalizeSkeleton(
          source: fixture.skeleton,
          basis: runtimeBasis,
          profile: 'not-a-profile',
        ),
      );
      expectDiagnosticContains(profileError, 'normalize.unknown_profile');

      final brokenJoint = fixture.skeleton.joints.first;
      final brokenSkeleton = fixture.skeleton.copyWith(
        joints: <SourceJoint>[
          SourceJoint(
            id: brokenJoint.id,
            name: brokenJoint.name,
            path: brokenJoint.path,
            parentId: brokenJoint.parentId,
            restTranslation: brokenJoint.restTranslation,
            restRotation: const <double>[0, 0, 0, 0],
            restScale: brokenJoint.restScale,
          ),
          ...fixture.skeleton.joints.skip(1),
        ],
      );
      final restError = captureLocomotionError(
        () => SkeletonNormalizer.normalizeSkeleton(
          source: brokenSkeleton,
          basis: runtimeBasis,
        ),
      );
      expectDiagnosticContains(
        restError,
        'normalize.invalid_rest',
        messageContains: <String>['zero length'],
      );

      final degenerate = buildHumanoidFixture(
        restTranslationRuntime: const <String, List<double>>{
          'leftLowerArm': <double>[0, 0, 0],
        },
      );
      final lengthError = captureLocomotionError(
        () => SkeletonNormalizer.normalizeSkeleton(
          source: degenerate.skeleton,
          basis: runtimeBasis,
        ),
      );
      expectDiagnosticContains(
        lengthError,
        'normalize.invalid_bone_length',
        messageContains: <String>[
          'targetPath "Hips/Spine/Spine1/Spine2/LeftShoulder/LeftUpperArm/LeftLowerArm"',
          'LeftForeArm',
        ],
      );
    });

    test(
      'generic profile preserves non-humanoid rigs without required bones',
      () {
        const basis = cmZUpBasis;
        final joints = <SourceJoint>[
          SourceJoint(
            id: 'base',
            name: 'base',
            path: 'rig/base',
            restTranslation: refRuntimeToSourceTranslation(
              const <double>[0, 0, 0],
              basis,
              root: true,
            ),
            restRotation: const <double>[0, 0, 0, 1],
            restScale: const <double>[1, 1, 1],
          ),
          SourceJoint(
            id: 'trunk',
            name: 'trunk',
            path: 'rig/base/trunk',
            parentId: 'base',
            restTranslation: refRuntimeToSourceTranslation(
              const <double>[0, 0.5, 0],
              basis,
              root: false,
            ),
            restRotation: const <double>[0, 0, 0, 1],
            restScale: const <double>[1, 1, 1],
          ),
          SourceJoint(
            id: 'tip_left',
            name: 'tip_left',
            path: 'rig/base/trunk/tip_left',
            parentId: 'trunk',
            restTranslation: refRuntimeToSourceTranslation(
              const <double>[-0.2, 0.2, -0.1],
              basis,
              root: false,
            ),
            restRotation: const <double>[0, 0, 0, 1],
            restScale: const <double>[1, 1, 1],
          ),
          SourceJoint(
            id: 'tip_right',
            name: 'tip_right',
            path: 'rig/base/trunk/tip_right',
            parentId: 'trunk',
            restTranslation: refRuntimeToSourceTranslation(
              const <double>[0.3, 0.1, 0],
              basis,
              root: false,
            ),
            restRotation: const <double>[0, 0, 0, 1],
            restScale: const <double>[1, 1, 1],
          ),
        ];
        final skeleton = SourceSkeleton(name: 'prop_rig', joints: joints);
        final normalized = SkeletonNormalizer.normalizeSkeleton(
          source: skeleton,
          basis: basis,
          profile: 'generic',
        );
        expect(
          normalized.definition.joints.map((joint) => joint.id).toSet(),
          <String>{'base', 'trunk', 'tip_left', 'tip_right'},
        );
        expect(normalized.definition.indexOfPath('base/trunk') != null, isTrue);
        final tip =
            normalized.definition[normalized.definition.indexOfId('tip_left')!];
        expectVecClose(tip.restTranslation, <double>[-0.2, 0.2, -0.1]);
        final report = normalized.metadata['mapping']! as List<Object?>;
        for (final entry in report) {
          expect((entry! as Map<String, Object?>)['method'], 'passThrough');
        }
      },
    );
  });

  group('skins, bind-to-rest adjustment and inverse bind conversion', () {
    for (final basis in <SourceBasis>[
      runtimeBasis,
      cmZUpBasis,
      facingPiBasis,
    ]) {
      test(
        'converts inverse bind matrices consistently for ${basis.toJson()}',
        () {
          final fixture = buildHumanoidFixture(basis: basis);
          final skinSkeleton = withReferenceSkin(
            fixture,
            paletteCanonicalIds: const <String>[
              'hips',
              'spine2',
              'leftUpperArm',
              'leftHand',
            ],
            bindTranslationRuntime: const <String, List<double>>{
              'spine': <double>[0, 0.15, 0],
            },
            bindRotationRuntime: <String, List<double>>{
              'leftUpperArm': refQuatFromAxisAngle(<double>[0, 0, 1], 0.3),
            },
          );
          final normalized = SkeletonNormalizer.normalizeSkeleton(
            source: skinSkeleton,
            basis: basis,
          );
          _expectCanonicalRest(normalized, label: 'skin ${basis.toJson()}');
          final definition = normalized.definition;
          expect(definition.skinPalettes.length, 1);
          final palette = definition.skinPalettes.single;
          expect(palette.name, 'fixture_skin');
          expect(palette.jointIndices, <int>[
            definition.indexOfId('hips')!,
            definition.indexOfId('spine2')!,
            definition.indexOfId('leftUpperArm')!,
            definition.indexOfId('leftHand')!,
          ]);
          expect(palette.inverseBindMatrices.length, 4);

          // Independent expected bind worlds from runtime bind intents.
          final bindIntents = <String, List<double>>{
            'hips': fixture.restTranslation('hips'),
            'spine': const <double>[0, 0.15, 0],
            'spine2': fixture.restTranslation('spine2'),
            'leftUpperArm': fixture.restTranslation('leftUpperArm'),
            'leftHand': fixture.restTranslation('leftHand'),
          };
          final bindRotIntents = <String, List<double>>{
            'leftUpperArm': refQuatFromAxisAngle(<double>[0, 0, 1], 0.3),
          };
          final expectedIbms = <String, List<double>>{};
          final worldMatrices = <String, List<double>>{};
          List<double> worldFor(String canonicalId) {
            final existing = worldMatrices[canonicalId];
            if (existing != null) return existing;
            final spec = canonicalHumanoidJoints.firstWhere(
              (joint) => joint.canonicalId == canonicalId,
            );
            final bindT =
                bindIntents[canonicalId] ??
                fixture.restTranslation(canonicalId);
            final bindR =
                bindRotIntents[canonicalId] ?? const <double>[0, 0, 0, 1];
            final local = refComposeTrs(bindT, bindR, const <double>[1, 1, 1]);
            final parentId = spec.parentId;
            final matrix = parentId == null
                ? local
                : refMatrixMultiply4(worldFor(parentId), local);
            worldMatrices[canonicalId] = matrix;
            return matrix;
          }

          for (final canonicalId in const <String>[
            'hips',
            'spine2',
            'leftUpperArm',
            'leftHand',
          ]) {
            expectedIbms[canonicalId] = refMatrixInverse4(
              worldFor(canonicalId),
            );
          }
          final expectedOrder = const <String>[
            'hips',
            'spine2',
            'leftUpperArm',
            'leftHand',
          ];
          for (var j = 0; j < expectedOrder.length; j++) {
            expectVecClose(
              palette.inverseBindMatrices[j],
              expectedIbms[expectedOrder[j]]!,
              tolerance: 1e-9,
              reason: '${basis.toJson()} IBM ${expectedOrder[j]}',
            );
          }
          final bind =
              normalized.metadata['bindToRestAdjustment']!
                  as Map<String, Object?>;
          expect(bind['adjustedJointCount'], 2);
          expect(
            bind['maxTranslationDeltaMetres']! as double,
            closeTo(0.03, 1e-9),
          );
          expect(
            bind['maxRotationDeltaDegrees']! as double,
            closeTo(0.3 * 180 / math.pi, 1e-6),
          );
          final adjustments = bind['joints']! as List<Object?>;
          final adjustedIds = <String>{
            for (final entry in adjustments)
              (entry! as Map<String, Object?>)['targetId']! as String,
          };
          expect(adjustedIds, <String>{'spine', 'leftUpperArm'});
          final validation =
              normalized.metadata['inverseBindValidation']! as List<Object?>;
          expect(validation.length, 1);
          final report = validation.single! as Map<String, Object?>;
          expect(report['maxAbsEntryError']! as double, lessThan(1e-9));
          expect(
            normalized.diagnostics.any(
              (d) => d.code == 'normalize.inverse_bind_mismatch',
            ),
            isFalse,
          );
        },
      );
    }

    test('mismatched source inverse bind matrix emits a warning', () {
      final fixture = buildHumanoidFixture();
      final skinned = withReferenceSkin(fixture);
      final sourceSkin = skinned.skins.single;
      final brokenMatrices = <List<double>>[
        const <double>[
          1, 0, 0, 0, //
          0, 1, 0, 0, //
          0, 0, 1, 0, //
          0.5, 0, 0, 1,
        ],
        ...sourceSkin.inverseBindMatrices.skip(1),
      ];
      final brokenSkeleton = skinned.copyWith(
        skins: <SourceSkin>[
          SourceSkin(
            name: sourceSkin.name,
            jointIds: sourceSkin.jointIds,
            inverseBindMatrices: brokenMatrices,
          ),
        ],
      );
      final normalized = SkeletonNormalizer.normalizeSkeleton(
        source: brokenSkeleton,
        basis: runtimeBasis,
      );
      expect(
        normalized.diagnostics.any(
          (d) =>
              d.code == 'normalize.inverse_bind_mismatch' &&
              d.severity == DiagnosticSeverity.warning,
        ),
        isTrue,
      );
    });
  });

  test('fingerprint depends only on canonical normalized data', () {
    final a = SkeletonNormalizer.normalizeSkeleton(
      source: buildHumanoidFixture().skeleton,
      basis: runtimeBasis,
    );
    final b = SkeletonNormalizer.normalizeSkeleton(
      source: buildHumanoidFixture(namespace: 'mixamorig2:').skeleton,
      basis: runtimeBasis,
    );
    expect(a.definition.fingerprint, b.definition.fingerprint);
    expect(a.definition.toJson()['fingerprint'], a.definition.fingerprint);
    expect(
      motionSha256Hex(a.definition.toJson().toString().codeUnits).length,
      64,
    );
  });
}

void expectRestQuatClose(List<Object?> actual, List<double> expected) {
  expect(actual.length, 4);
  final values = <double>[for (final v in actual) (v! as num).toDouble()];
  expectVecClose(values, expected, tolerance: 1e-9, reason: 'rest axis');
}
