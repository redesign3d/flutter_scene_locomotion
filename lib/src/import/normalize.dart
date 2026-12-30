/// Coordinate, rest-pose and rig-mapping normalization for imported motion.
///
/// Converts source skeletons and takes from their declared [SourceBasis] into
/// canonical runtime data (`+Y` up, `-Z` forward, `+X` right, metres, seconds,
/// radians), resolves canonical joint identities through a [RigProfile] and
/// produces runtime [SkeletonDefinition] / [MotionClip] values.
///
/// Resolution priority for every source joint is:
/// 1. explicit full source path (`explicitMapping[source.path]`),
/// 2. profile canonical full path (already normalized path),
/// 3. explicit alias (`explicitMapping[source.id]` or unique display name),
/// 4. profile alias mapping after namespace stripping (`mixamorig:`, ...),
/// 5. pass-through identity (skeleton normalization only; unmapped animated
///    take joints are rejected).
///
/// Basis conversion applies the axis permutation, handedness conversion and
/// unit scale to every local transform consistently: `local' = B * local *
/// B^-1`. `SourceBasis.facingOffsetRadians` is applied once to the world
/// orientation of the character, which changes only root local transforms and
/// never adds a second rotation at child bones. Palettes convert with
/// `IBM' = B * IBM * B^-1 * F^-1` (the inverse of converted bind-world
/// transforms).
///
/// Unresolved cross-rig takes (missing required bone, ambiguous name,
/// namespace collision, parent/topology or proportions mismatch, uncertain
/// correspondence) are rejected with structured diagnostics that name both the
/// source and target paths and the required explicit override. P0 explicitly
/// rejects retargeting until SL-036/SL-037.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../animation/motion_clip.dart';
import '../animation/pose_math.dart';
import '../core/diagnostics.dart';
import '../skeleton/profiles/rig_profile.dart';
import '../skeleton/skeleton_definition.dart';
import 'source_model.dart';

const String _stage = 'normalize';

/// Rest translation tolerance for classifying a take as directly compatible.
const double _restMatchTranslationTolerance = 1e-4;

/// Rest rotation tolerance (0.05 degrees) for direct compatibility.
const double _restMatchRotationToleranceRadians = 0.05 * math.pi / 180.0;

/// Rest scale tolerance for direct compatibility.
const double _restMatchScaleTolerance = 1e-4;

/// Absolute bone-length tolerance in metres for matching proportions.
const double _boneLengthToleranceMetres = 1e-4;

/// Relative bone-length tolerance for matching proportions.
const double _boneLengthRelativeTolerance = 1e-3;

/// How a take's skeleton relates to the normalized target rig.
enum NormalizationClassification {
  /// Matching topology, rest transforms and proportions.
  compatible,

  /// Matching topology, bone lengths and scale, but rest axes or rest
  /// transforms differ; corrected through source-to-rest deltas in the target
  /// rest frame.
  compatibleWithRestCorrection,

  /// Cross-rig skeleton requiring retargeting (topology, proportions, missing
  /// bones or unresolved correspondence). P0 rejects these until SL-036/037.
  requiresRetargeting,

  /// Malformed source data (invalid basis, tracks, rest transforms, or
  /// ambiguous mapping).
  invalid,
}

/// Normalized runtime skeleton plus the conversion record used to produce it.
final class NormalizedSkeleton {
  const NormalizedSkeleton({
    required this.definition,
    required this.sourceBasis,
    required this.basisMatrix,
    required this.inverseBasisMatrix,
    required this.sourceJointIdToRuntimeId,
    this.diagnostics = const <Diagnostic>[],
    this.metadata = const <String, Object?>{},
  });

  /// Target canonical runtime skeleton (metres, runtime basis, canonical rest).
  final SkeletonDefinition definition;

  /// Basis of the source skeleton that produced [definition].
  final SourceBasis sourceBasis;

  /// 16-value column-major source-world to runtime-world transform including
  /// unit scale, axis/handedness conversion and root facing offset.
  final List<double> basisMatrix;

  /// 16-value column-major inverse of [basisMatrix], validated against it.
  final List<double> inverseBasisMatrix;

  /// Source joint id to canonical target runtime joint id.
  final Map<String, String> sourceJointIdToRuntimeId;

  /// Non-fatal normalization diagnostics (warnings and informational notes).
  final List<Diagnostic> diagnostics;

  /// Mapping report, basis record, hierarchy, bind-to-rest adjustment, rest
  /// axes and bone lengths.
  final Map<String, Object?> metadata;
}

/// Normalized runtime clip plus classification and mapping record.
final class NormalizedTake {
  const NormalizedTake({
    required this.id,
    required this.clip,
    required this.classification,
    required this.mappingConfidence,
    required this.sourceToTargetJointIds,
    this.diagnostics = const <Diagnostic>[],
    this.metadata = const <String, Object?>{},
  });

  /// Source take id (CLI clip overrides are applied by the caller).
  final String id;

  /// Runtime clip with runtime joint indices, seconds, metres and runtime basis.
  final MotionClip clip;

  /// Compatibility classification of this take against the target rig.
  final NormalizationClassification classification;

  /// Aggregate mapping confidence in `0..1`.
  final double mappingConfidence;

  /// Source joint id to canonical target runtime joint id for mapped joints.
  final Map<String, String> sourceToTargetJointIds;

  /// Non-fatal diagnostics (informational mapping/rest-correction notes).
  final List<Diagnostic> diagnostics;

  /// Detailed source, mapping and normalization metadata.
  final Map<String, Object?> metadata;
}

/// Normalizes source skeletons and takes into canonical runtime data.
final class SkeletonNormalizer {
  const SkeletonNormalizer._();

  /// Normalizes [source] with [basis] into a canonical runtime skeleton.
  ///
  /// Throws [SceneLocomotionException] with structured diagnostics for invalid
  /// basis/rest/skin data, invalid or missing parents, missing required
  /// profile joints, unclear or colliding names, and missing/unknown target
  /// overrides.
  static NormalizedSkeleton normalizeSkeleton({
    required SourceSkeleton source,
    required SourceBasis basis,
    String profile = 'mixamo',
    Map<String, String> explicitMapping = const <String, String>{},
  }) {
    final rigProfile = _requireProfile(profile);
    final b = _BasisTransform.build(basis);
    final view = _SourceView.build(
      source: source,
      basisTransform: b,
      diagnostics: null,
    );
    final diagnostics = <Diagnostic>[];
    diagnostics.addAll(view.warnings);

    final resolver = _SkeletonMappingResolver(
      view: view,
      profile: rigProfile,
      explicitMapping: explicitMapping,
      diagnostics: diagnostics,
    );
    final mappings = resolver.resolve();
    resolver.validateParentsAndRequired();
    if (diagnostics.any((d) => d.severity == DiagnosticSeverity.error)) {
      _throwDiagnostics(diagnostics, 'Skeleton normalization failed.');
    }

    // Build target joint identity/paths and converted TRS.
    final targetIds = List<String>.filled(view.joints.length, '');
    final targetNames = List<String>.filled(view.joints.length, '');
    final targetPaths = List<String>.filled(view.joints.length, '');
    final canonicalParentIds = <String, String?>{};
    final requiredIds = <String>[];

    for (var i = 0; i < view.joints.length; i++) {
      final mapping = mappings[i];
      final joint = view.joints[i];
      final rule = mapping.rule;
      if (rule != null) {
        targetIds[i] = rule.id;
        targetNames[i] = rule.name;
      } else if (mapping.method == _MappingMethod.passThrough) {
        targetIds[i] = joint.id;
        targetNames[i] = joint.name;
      } else {
        targetIds[i] = mapping.targetId!;
        targetNames[i] = mapping.targetId!;
      }
    }
    for (final rule in rigProfile.joints) {
      if (rule.required) requiredIds.add(rule.id);
    }
    // Target paths are derived from resolved parent chains.
    String pathOf(int index, List<int> visiting) {
      if (targetPaths[index].isNotEmpty) return targetPaths[index];
      if (visiting.contains(index)) {
        return targetNames[index];
      }
      visiting.add(index);
      final parent = view.parentIndex[index];
      final name = targetNames[index];
      final path = parent < 0 ? name : '${pathOf(parent, visiting)}/$name';
      visiting.removeLast();
      targetPaths[index] = path;
      return path;
    }

    for (var i = 0; i < view.joints.length; i++) {
      pathOf(i, <int>[]);
    }

    for (var i = 0; i < view.joints.length; i++) {
      final mapping = mappings[i];
      final targetId = targetIds[i];
      canonicalParentIds[targetId] = mapping.canonicalParentId;
    }

    // Verify unique target path/name collisions not caught by id check.
    final pathOwners = <String, int>{};
    for (var i = 0; i < view.joints.length; i++) {
      final previous = pathOwners[targetPaths[i]];
      if (previous != null) {
        diagnostics.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.duplicate_target_path',
            severity: DiagnosticSeverity.error,
            message:
                'Target path collision at targetPath "${targetPaths[i]}": '
                'sourcePath "${view.joints[previous].path}" and sourcePath '
                '"${view.joints[i].path}" resolve to the same target path. '
                'classification=invalid.',
            resourceId: source.name,
            nodeId: targetIds[i],
            fieldPath: 'joints[$i]',
            remediation:
                'Provide explicitMapping entries keyed by full source path '
                '(required override) so every joint resolves to a unique '
                'canonical target id.',
          ),
        );
      } else {
        pathOwners[targetPaths[i]] = i;
      }
    }
    if (diagnostics.any((d) => d.severity == DiagnosticSeverity.error)) {
      _throwDiagnostics(diagnostics, 'Skeleton normalization failed.');
    }

    final jointInputs = <SkeletonJointInput>[];
    for (var i = 0; i < view.joints.length; i++) {
      final joint = view.joints[i];
      final rest = view.restRuntime[i];
      final rule = mappings[i].rule;
      final tags = <String>{
        ...joint.tags,
        if (rule != null) ...rule.tags,
      }.toList(growable: false);
      final parentIndex = view.parentIndex[i];
      jointInputs.add(
        SkeletonJointInput(
          id: targetIds[i],
          name: targetNames[i],
          path: targetPaths[i],
          parentId: parentIndex < 0 ? null : targetIds[parentIndex],
          restTranslation: List<double>.of(rest.translation),
          restRotation: List<double>.of(rest.rotation),
          restScale: List<double>.of(rest.scale),
          tags: tags,
        ),
      );
    }

    // Convert skins: validate source IBMs and convert via B * IBM * B^-1 * F^-1.
    final paletteInputs = <SkinPaletteInput>[];
    final inverseBindReports = <Map<String, Object?>>[];
    for (var p = 0; p < source.skins.length; p++) {
      final skin = source.skins[p];
      if (skin.jointIds.length != skin.inverseBindMatrices.length) {
        diagnostics.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.invalid_skin',
            severity: DiagnosticSeverity.error,
            message:
                'Source skin "${skin.name}" has ${skin.jointIds.length} joint '
                'id(s) but ${skin.inverseBindMatrices.length} inverse bind '
                'matrix/matrices. classification=invalid.',
            resourceId: source.name,
            fieldPath: 'skins[$p].inverseBindMatrices',
            remediation:
                'Supply exactly one 16-value column-major inverse bind matrix '
                'per skin joint in palette order.',
          ),
        );
        continue;
      }
      final mappedJointIds = <String>[];
      final matrices = <List<double>>[];
      var maxEntryError = 0.0;
      var maxTranslationError = 0.0;
      var compared = 0;
      for (var entry = 0; entry < skin.jointIds.length; entry++) {
        final sourceJointId = skin.jointIds[entry];
        final sourceIndex = view.idIndex[sourceJointId];
        if (sourceIndex == null) {
          diagnostics.add(
            Diagnostic(
              stage: _stage,
              code: 'normalize.invalid_skin',
              severity: DiagnosticSeverity.error,
              message:
                  'Source skin "${skin.name}" references unknown joint '
                  '"$sourceJointId" at entry $entry. classification=invalid.',
              resourceId: source.name,
              fieldPath: 'skins[$p].jointIds[$entry]',
              remediation: 'Use a joint id declared in the source skeleton.',
            ),
          );
          continue;
        }
        final ibm = skin.inverseBindMatrices[entry];
        if (!_isValidAffineMatrix(ibm)) {
          diagnostics.add(
            Diagnostic(
              stage: _stage,
              code: 'normalize.invalid_inverse_bind',
              severity: DiagnosticSeverity.error,
              message:
                  'Inverse bind matrix $entry of skin "${skin.name}" for '
                  'sourcePath "${view.joints[sourceIndex].path}" is not a '
                  'finite affine 4x4 matrix. classification=invalid.',
              resourceId: source.name,
              nodeId: sourceJointId,
              fieldPath: 'skins[$p].inverseBindMatrices[$entry]',
              remediation:
                  'Provide a finite column-major 4x4 inverse bind matrix with '
                  'bottom row [0,0,0,1].',
            ),
          );
          continue;
        }
        final converted = b.convertInverseBind(ibm);
        final expected = _tryInvert4(view.bindWorld[sourceIndex]);
        if (expected != null) {
          var entryError = 0.0;
          for (var k = 0; k < 16; k++) {
            entryError = math.max(
              entryError,
              (converted[k] - expected[k]).abs(),
            );
          }
          maxEntryError = math.max(maxEntryError, entryError);
          maxTranslationError = math.max(
            maxTranslationError,
            _distance3(
              <double>[converted[12], converted[13], converted[14]],
              <double>[expected[12], expected[13], expected[14]],
            ),
          );
          compared++;
        }
        mappedJointIds.add(targetIds[sourceIndex]);
        matrices.add(converted);
      }
      inverseBindReports.add(<String, Object?>{
        'name': skin.name,
        'entries': skin.jointIds.length,
        'comparedAgainstBindWorld': compared,
        'maxAbsEntryError': maxEntryError,
        'maxTranslationErrorMetres': maxTranslationError,
      });
      if (compared > 0 && maxEntryError > 1e-3) {
        diagnostics.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.inverse_bind_mismatch',
            severity: DiagnosticSeverity.warning,
            message:
                'Skin "${skin.name}" inverse bind matrices differ from the '
                'inverse bind pose derived from joint bind TRS by up to '
                '${maxEntryError.toStringAsExponential(3)} (max translation '
                'error ${maxTranslationError.toStringAsExponential(3)} m).',
            resourceId: source.name,
            remediation:
                'Verify the source bind pose and inverse bind matrices match; '
                'converted matrices preserve the source bind pose.',
          ),
        );
      }
      if (mappedJointIds.length == skin.jointIds.length) {
        paletteInputs.add(
          SkinPaletteInput(
            name: skin.name,
            jointIds: mappedJointIds,
            inverseBindMatrices: matrices,
          ),
        );
      }
    }
    if (diagnostics.any((d) => d.severity == DiagnosticSeverity.error)) {
      _throwDiagnostics(diagnostics, 'Skeleton normalization failed.');
    }

    final definition = SkeletonDefinition.build(
      joints: jointInputs,
      skinPalettes: paletteInputs,
    );

    // Verify bone lengths and record rest axes / bone lengths.
    final boneLengths = <String, double>{};
    final restAxes = <String, List<double>>{};
    for (var i = 0; i < view.joints.length; i++) {
      final targetId = targetIds[i];
      final world =
          definition.restWorldMatrices[definition.indexOfId(targetId)!];
      restAxes[targetId] = _rotationFromMatrix(world);
      final parent = view.parentIndex[i];
      if (parent < 0) continue;
      final parentWorld = definition
          .restWorldMatrices[definition.indexOfId(targetIds[parent])!];
      final length = _distance3(
        <double>[world[12], world[13], world[14]],
        <double>[parentWorld[12], parentWorld[13], parentWorld[14]],
      );
      boneLengths[targetId] = length;
      final rule = mappings[i].rule;
      if ((rule != null && !rule.required) || rule == null) continue;
      if (!length.isFinite || length <= 1e-9) {
        diagnostics.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.invalid_bone_length',
            severity: DiagnosticSeverity.error,
            message:
                'Bone length for target "$targetId" at targetPath '
                '"${targetPaths[i]}" is $length m (sourcePath '
                '"${view.joints[i].path}"); rest axes cannot form a '
                'non-degenerate bone. classification=invalid.',
            resourceId: source.name,
            nodeId: targetId,
            fieldPath: 'joints[$i]',
            remediation:
                'Fix the source rest translations/rotations or provide an '
                'explicitMapping override to the correct source bone.',
          ),
        );
      }
    }
    if (diagnostics.any((d) => d.severity == DiagnosticSeverity.error)) {
      _throwDiagnostics(diagnostics, 'Skeleton normalization failed.');
    }

    // Mapping report and confidence.
    final mappingReport = <Map<String, Object?>>[];
    final confidences = <double>[];
    var mappedCount = 0;
    for (var i = 0; i < view.joints.length; i++) {
      final mapping = mappings[i];
      final joint = view.joints[i];
      final targetId = targetIds[i];
      mappingReport.add(<String, Object?>{
        'sourceId': joint.id,
        'sourceName': joint.name,
        'sourcePath': joint.path,
        'targetId': targetId,
        'targetPath': targetPaths[i],
        'method': mapping.method.jsonName,
        'confidence': mapping.confidence,
        'strippedNamespace': mapping.strippedNamespace,
        if (mapping.baseName != null) 'baseName': mapping.baseName,
        if (mapping.canonicalParentId != null)
          'canonicalParentId': mapping.canonicalParentId,
      });
      if (mapping.method != _MappingMethod.passThrough) {
        mappedCount++;
        if (mapping.rule == null || mapping.rule!.required) {
          confidences.add(mapping.confidence);
        }
      }
      if (mapping.strippedNamespace) {
        diagnostics.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.namespace_stripped',
            severity: DiagnosticSeverity.info,
            message:
                'Stripped namespace from sourcePath "${joint.path}" name '
                '"${joint.name}" -> base "${mapping.baseName}" mapped to '
                'target "$targetId".',
            resourceId: source.name,
            nodeId: joint.id,
          ),
        );
      }
    }
    if (confidences.isEmpty && mappedCount > 0) {
      for (final mapping in mappings) {
        if (mapping.method != _MappingMethod.passThrough) {
          confidences.add(mapping.confidence);
        }
      }
    }
    final mappingConfidence = confidences.isEmpty
        ? 1.0
        : confidences.reduce((a, b) => a + b) / confidences.length;

    final sourcePathToTargetId = <String, String>{
      for (var i = 0; i < view.joints.length; i++)
        view.joints[i].path: targetIds[i],
    };
    final hierarchy = <Map<String, Object?>>[
      for (var i = 0; i < view.joints.length; i++)
        <String, Object?>{
          'sourceId': view.joints[i].id,
          'sourcePath': view.joints[i].path,
          'sourceParentId': view.joints[i].parentId,
          'targetId': targetIds[i],
          'targetPath': targetPaths[i],
          'targetParentId': view.parentIndex[i] < 0
              ? null
              : targetIds[view.parentIndex[i]],
        },
    ];
    final bindAdjustments = <Map<String, Object?>>[];
    var maxBindTranslation = 0.0;
    var maxBindRotationDegrees = 0.0;
    var maxBindScale = 0.0;
    for (var i = 0; i < view.joints.length; i++) {
      final rest = view.restRuntime[i];
      final bind = view.bindRuntime[i];
      final translationDelta = _distance3(rest.translation, bind.translation);
      final rotationDegrees = _rotationDegreesBetween(
        rest.rotation,
        bind.rotation,
      );
      final scaleDelta = _maxAbsDelta(rest.scale, bind.scale);
      maxBindTranslation = math.max(maxBindTranslation, translationDelta);
      maxBindRotationDegrees = math.max(
        maxBindRotationDegrees,
        rotationDegrees,
      );
      maxBindScale = math.max(maxBindScale, scaleDelta);
      if (translationDelta > 1e-9 ||
          rotationDegrees > 1e-6 ||
          scaleDelta > 1e-9) {
        bindAdjustments.add(<String, Object?>{
          'targetId': targetIds[i],
          'sourcePath': view.joints[i].path,
          'translationDeltaMetres': translationDelta,
          'rotationDeltaDegrees': rotationDegrees,
          'scaleDelta': scaleDelta,
        });
      }
    }

    final metadata = <String, Object?>{
      'profile': rigProfile.name,
      'sourceSkeletonName': source.name,
      'sourceBasis': basis.toJson(),
      'rightHanded': basis.rightHanded,
      'forwardAxis': basis.forwardAxis,
      'upAxis': basis.upAxis,
      'rightAxis': basis.rightAxis,
      'unitScaleMetres': basis.unitScaleMetres,
      'scale': basis.unitScaleMetres,
      'facingOffsetRadians': basis.facingOffsetRadians,
      'basisMatrix': List<double>.of(b.basisMatrix),
      'inverseBasisMatrix': List<double>.of(b.inverseBasisMatrix),
      'mapping': mappingReport,
      'mappingConfidence': mappingConfidence,
      'hierarchy': hierarchy,
      'sourcePathToTargetId': sourcePathToTargetId,
      'sourceIdToTargetId': <String, String>{
        for (var i = 0; i < view.joints.length; i++)
          view.joints[i].id: targetIds[i],
      },
      'canonicalParents': canonicalParentIds,
      'requiredTargetJointIds': requiredIds,
      'bindToRestAdjustment': <String, Object?>{
        'joints': bindAdjustments,
        'adjustedJointCount': bindAdjustments.length,
        'maxTranslationDeltaMetres': maxBindTranslation,
        'maxRotationDeltaDegrees': maxBindRotationDegrees,
        'maxScaleDelta': maxBindScale,
      },
      'restAxes': restAxes,
      'boneLengths': boneLengths,
      'inverseBindValidation': inverseBindReports,
      'facingAppliedToRootPaths': <String>[
        for (var i = 0; i < view.joints.length; i++)
          if (view.parentIndex[i] < 0) view.joints[i].path,
      ],
    };

    return NormalizedSkeleton(
      definition: definition,
      sourceBasis: basis,
      basisMatrix: List<double>.unmodifiable(b.basisMatrix),
      inverseBasisMatrix: List<double>.unmodifiable(b.inverseBasisMatrix),
      sourceJointIdToRuntimeId: Map<String, String>.unmodifiable(
        metadata['sourceIdToTargetId']! as Map<String, String>,
      ),
      diagnostics: List<Diagnostic>.unmodifiable(diagnostics),
      metadata: Map<String, Object?>.unmodifiable(metadata),
    );
  }

  /// Normalizes [take] onto [target], classifying compatibility and applying
  /// matching-topology rest correction.
  ///
  /// Throws [SceneLocomotionException] with structured diagnostics for
  /// malformed tracks, missing required bones, ambiguous/colliding names,
  /// topology or proportion mismatches, and uncertain correspondences that
  /// lack an authored explicit mapping. P0 rejects [NormalizationClassification
  /// .requiresRetargeting] cases until SL-036/037.
  static NormalizedTake normalizeTake({
    required SourceTake take,
    required SourceSkeleton sourceSkeleton,
    required SourceBasis basis,
    required NormalizedSkeleton target,
    String profile = 'mixamo',
    Map<String, String> explicitMapping = const <String, String>{},
  }) {
    final rigProfile = _requireProfile(profile);
    final b = _BasisTransform.build(basis);
    final view = _SourceView.build(
      source: sourceSkeleton,
      basisTransform: b,
      diagnostics: null,
    );
    final diagnostics = <Diagnostic>[];
    diagnostics.addAll(view.warnings);

    _validateTakeStructure(take, view, diagnostics);
    if (diagnostics.any((d) => d.severity == DiagnosticSeverity.error)) {
      _throwDiagnostics(diagnostics, 'Invalid source take.');
    }

    final targetDef = target.definition;
    final targetProfile =
        RigProfile.byName(
          target.metadata['profile'] is String
              ? target.metadata['profile']! as String
              : profile,
        ) ??
        rigProfile;
    final requiredTargetIds = _requiredTargetIds(target, targetProfile);
    final sourcePathToTargetId = target.metadata['sourcePathToTargetId'] is Map
        ? (target.metadata['sourcePathToTargetId']! as Map)
              .cast<String, String>()
        : const <String, String>{};

    final resolver = _TakeMappingResolver(
      view: view,
      profile: rigProfile,
      explicitMapping: explicitMapping,
      target: target,
      sourcePathToTargetId: sourcePathToTargetId,
      diagnostics: diagnostics,
    );
    final mappings = resolver.resolve();
    resolver.validateRequiredAndAnimated(take, requiredTargetIds);
    resolver.validateTopology(mappings);
    if (diagnostics.any((d) => d.severity == DiagnosticSeverity.error)) {
      _throwDiagnostics(diagnostics, 'Take normalization failed.');
    }

    // Classification: compare rest transforms, scales and bone lengths.
    final restCorrections = _evaluateCompatibility(
      view: view,
      target: target,
      mappings: mappings,
      diagnostics: diagnostics,
    );
    if (diagnostics.any((d) => d.severity == DiagnosticSeverity.error)) {
      _throwDiagnostics(
        diagnostics,
        'Take requires retargeting or is invalid.',
      );
    }
    final classification = restCorrections == null
        ? NormalizationClassification.compatible
        : NormalizationClassification.compatibleWithRestCorrection;

    final tracks = _convertTracks(
      take: take,
      view: view,
      b: b,
      target: target,
      mappings: mappings,
      restCorrections: restCorrections,
      diagnostics: diagnostics,
    );
    final events = _convertEvents(
      take: take,
      view: view,
      mappings: mappings,
      target: target,
      diagnostics: diagnostics,
    );
    if (diagnostics.any((d) => d.severity == DiagnosticSeverity.error)) {
      _throwDiagnostics(diagnostics, 'Take normalization failed.');
    }

    final sourceToTarget = <String, String>{};
    final mappingReport = <Map<String, Object?>>[];
    final confidenceValues = <double>[];
    for (var i = 0; i < view.joints.length; i++) {
      final mapping = mappings[i];
      if (mapping.targetIndex == null) continue;
      final joint = view.joints[i];
      final targetJoint = targetDef[mapping.targetIndex!];
      final resolvedTargetId = targetJoint.id;
      sourceToTarget[joint.id] = resolvedTargetId;
      mappingReport.add(<String, Object?>{
        'sourceId': joint.id,
        'sourceName': joint.name,
        'sourcePath': joint.path,
        'targetId': resolvedTargetId,
        'targetPath': targetJoint.path,
        'method': mapping.method.jsonName,
        'confidence': mapping.confidence,
        'strippedNamespace': mapping.strippedNamespace,
        if (mapping.baseName != null) 'baseName': mapping.baseName,
      });
      confidenceValues.add(mapping.confidence);
      if (mapping.strippedNamespace) {
        diagnostics.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.namespace_stripped',
            severity: DiagnosticSeverity.info,
            message:
                'Stripped namespace from sourcePath "${joint.path}" name '
                '"${joint.name}" -> base "${mapping.baseName}" mapped to '
                'target "$resolvedTargetId".',
            resourceId: take.id,
            nodeId: joint.id,
          ),
        );
      }
    }
    final mappingConfidence = confidenceValues.isEmpty
        ? 1.0
        : confidenceValues.reduce((a, b) => a + b) / confidenceValues.length;

    final clipId = take.id.isNotEmpty ? take.id : take.name;
    final clipMetadata = <String, Object?>{
      'source': <String, Object?>{
        'format':
            take.metadata['format'] ??
            sourceSkeleton.metadata['format'] ??
            target.metadata['format'] ??
            'unknown',
        'basis': basis.toJson(),
        'fps': take.sourceFps,
        'frameCount': take.frameCount,
        'takeId': take.id,
        'takeName': take.name,
        if (take.metadata['sourcePath'] != null)
          'sourcePath': take.metadata['sourcePath'],
        'sourceSkeletonName': sourceSkeleton.name,
        'targetSkeletonName': targetDef.fingerprint,
      },
      'normalization': <String, Object?>{
        'profile': rigProfile.name,
        'classification': classification.name,
        'confidence': mappingConfidence,
        'mapping': mappingReport,
        'restCorrection': restCorrections?.toJson(),
        'sourceToTargetJointIds': sourceToTarget,
      },
      if (take.metadata.isNotEmpty) 'take': take.metadata,
    };

    final clip = MotionClip(
      id: clipId,
      skeletonFingerprint: targetDef.fingerprint,
      duration: take.duration,
      tracks: tracks,
      markers: events,
      metadata: Map<String, Object?>.unmodifiable(clipMetadata),
    );
    validateMotionClip(clip, skeleton: targetDef);

    if (classification ==
        NormalizationClassification.compatibleWithRestCorrection) {
      diagnostics.add(
        Diagnostic(
          stage: _stage,
          code: 'normalize.rest_correction_applied',
          severity: DiagnosticSeverity.info,
          message:
              'Take "${take.id}" classified compatibleWithRestCorrection; '
              'corrected ${restCorrections!.jointCount} joint rest '
              'frame(s) (max rotation '
              '${restCorrections.maxRotationDegrees.toStringAsFixed(4)} deg, '
              'max translation '
              '${restCorrections.maxTranslationDeltaMetres.toStringAsFixed(6)}'
              ' m).',
          resourceId: take.id,
        ),
      );
    }

    return NormalizedTake(
      id: clipId,
      clip: clip,
      classification: classification,
      mappingConfidence: mappingConfidence,
      sourceToTargetJointIds: Map<String, String>.unmodifiable(sourceToTarget),
      diagnostics: List<Diagnostic>.unmodifiable(diagnostics),
      metadata: Map<String, Object?>.unmodifiable(<String, Object?>{
        'source': clipMetadata['source'],
        'normalization': clipMetadata['normalization'],
        'mapping': mappingReport,
        'restCorrection': restCorrections?.toJson(),
        'requiredTargetJointIds': requiredTargetIds,
        'unmappedUnanimatedJoints': <String>[
          for (var i = 0; i < view.joints.length; i++)
            if (mappings[i].targetIndex == null) view.joints[i].path,
        ],
      }),
    );
  }
}

RigProfile _requireProfile(String name) {
  final profile = RigProfile.byName(name);
  if (profile != null) return profile;
  throw SceneLocomotionException(<Diagnostic>[
    Diagnostic(
      stage: _stage,
      code: 'normalize.unknown_profile',
      severity: DiagnosticSeverity.error,
      message: 'Unknown rig profile "$name". classification=invalid.',
      resourceId: name,
      fieldPath: 'profile',
      remediation:
          'Use one of the built-in profiles: '
          '${RigProfile.builtInNames.join(', ')}.',
    ),
  ], message: 'Unknown rig profile "$name".');
}

List<String> _requiredTargetIds(NormalizedSkeleton target, RigProfile profile) {
  final recorded = target.metadata['requiredTargetJointIds'];
  if (recorded is List) {
    return <String>[
      for (final item in recorded)
        if (item is String) item,
    ];
  }
  return <String>[
    for (final rule in profile.joints)
      if (rule.required && target.definition.indexOfId(rule.id) != null)
        rule.id,
  ];
}

void _throwDiagnostics(List<Diagnostic> diagnostics, String message) {
  final errors = <Diagnostic>[
    for (final diagnostic in diagnostics)
      if (diagnostic.severity == DiagnosticSeverity.error) diagnostic,
  ];
  throw SceneLocomotionException(
    List<Diagnostic>.unmodifiable(errors.isEmpty ? diagnostics : errors),
    message: message,
  );
}

// ---------------------------------------------------------------------------
// Basis conversion
// ---------------------------------------------------------------------------

final class _BasisTransform {
  _BasisTransform._({
    required this.basis,
    required this.c,
    required this.detC,
    required this.scale,
    required this.hasFacing,
    required this.facingQuat,
    required this.facingMatrix,
    required this.facingInverseMatrix,
    required this.local,
    required this.localInverse,
    required this.basisMatrix,
    required this.inverseBasisMatrix,
  });

  final SourceBasis basis;

  /// Row-major 3x3 signed permutation mapping source vectors to runtime axes.
  final List<List<int>> c;
  final int detC;
  final double scale;
  final bool hasFacing;
  final List<double> facingQuat;
  final List<double> facingMatrix;
  final List<double> facingInverseMatrix;

  /// Column-major 4x4 `scale * C`.
  final List<double> local;
  final List<double> localInverse;

  /// Column-major source-world -> runtime-world transform (`F * scale * C`).
  final List<double> basisMatrix;
  final List<double> inverseBasisMatrix;

  factory _BasisTransform.build(SourceBasis basis) {
    basis.validate();
    final r = _axisVector(basis.rightAxis);
    final u = _axisVector(basis.upAxis);
    final f = _axisVector(basis.forwardAxis);
    const t = <List<int>>[
      <int>[1, 0, 0],
      <int>[0, 1, 0],
      <int>[0, 0, -1],
    ];
    final sourceToRuntimeRows = <List<int>>[
      <int>[r[0], r[1], r[2]],
      <int>[u[0], u[1], u[2]],
      <int>[f[0], f[1], f[2]],
    ];
    final rows = _matrixMultiply3(t, sourceToRuntimeRows);
    final det = _determinant3(rows);
    if (det != 1 && det != -1) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _stage,
          code: 'normalize.invalid_basis',
          severity: DiagnosticSeverity.error,
          message:
              'Basis axis conversion determinant is $det (expected ±1). '
              'classification=invalid.',
          fieldPath: 'basis',
          remediation:
              'Provide three orthogonal signed axes matching rightHanded.',
        ),
      ], message: 'Invalid source basis.');
    }
    if ((det == 1) != basis.rightHanded) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _stage,
          code: 'normalize.invalid_basis',
          severity: DiagnosticSeverity.error,
          message:
              'Basis handedness mismatch: determinant $det versus '
              'rightHanded=${basis.rightHanded}. classification=invalid.',
          fieldPath: 'basis',
          remediation: 'Declare rightHanded to match the axis order.',
        ),
      ], message: 'Invalid source basis.');
    }

    final scale = basis.unitScaleMetres;
    final local = List<double>.filled(16, 0);
    for (var row = 0; row < 3; row++) {
      for (var col = 0; col < 3; col++) {
        local[col * 4 + row] = scale * rows[row][col];
      }
    }
    local[15] = 1;
    final localInverse = List<double>.filled(16, 0);
    if (!invertMatrix4Into(local, 0, localInverse, 0)) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _stage,
          code: 'normalize.invalid_basis',
          severity: DiagnosticSeverity.error,
          message:
              'Basis conversion matrix is singular. classification=invalid.',
          fieldPath: 'basis',
          remediation: 'Use a positive finite unitScaleMetres.',
        ),
      ], message: 'Invalid source basis.');
    }
    final facingQuat = quatFromAxisAngle(<double>[
      0,
      1,
      0,
    ], basis.facingOffsetRadians);
    final facingMatrix = quatToMatrix4(facingQuat);
    final facingInverseMatrix = quatToMatrix4(quatConjugate(facingQuat));
    final basisMatrix = multiplyMatrix4(facingMatrix, local);
    final inverseBasisMatrix = List<double>.filled(16, 0);
    if (!invertMatrix4Into(basisMatrix, 0, inverseBasisMatrix, 0)) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _stage,
          code: 'normalize.invalid_basis',
          severity: DiagnosticSeverity.error,
          message: 'Basis matrix is not invertible. classification=invalid.',
          fieldPath: 'basis',
          remediation: 'Use finite orthogonal axes with a positive unit scale.',
        ),
      ], message: 'Invalid source basis.');
    }
    final product = multiplyMatrix4(basisMatrix, inverseBasisMatrix);
    var maxError = 0.0;
    for (var i = 0; i < 16; i++) {
      final expected = i % 5 == 0 ? 1.0 : 0.0;
      maxError = math.max(maxError, (product[i] - expected).abs());
    }
    if (!maxError.isFinite || maxError > 1e-9) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _stage,
          code: 'normalize.invalid_basis_matrix',
          severity: DiagnosticSeverity.error,
          message:
              'Basis matrix inverse validation failed (max error '
              '${maxError.toStringAsExponential(3)}). classification=invalid.',
          fieldPath: 'basis',
          remediation:
              'Provide an orthonormal basis with positive finite scale.',
        ),
      ], message: 'Invalid basis matrix inverse.');
    }
    return _BasisTransform._(
      basis: basis,
      c: rows,
      detC: det,
      scale: scale,
      hasFacing: basis.facingOffsetRadians != 0.0,
      facingQuat: facingQuat,
      facingMatrix: facingMatrix,
      facingInverseMatrix: facingInverseMatrix,
      local: local,
      localInverse: localInverse,
      basisMatrix: basisMatrix,
      inverseBasisMatrix: inverseBasisMatrix,
    );
  }

  /// Converts a local TRS translation vector from source to runtime.
  List<double> convertTranslation(List<double> v, {required bool root}) {
    final scaled = _mat3Vector(c, v, scale);
    if (!root || !hasFacing) return scaled;
    return _applyLinear4(facingMatrix, scaled);
  }

  /// Linear map applied to translation values and their cubic tangents.
  List<double> convertTranslationLinear(List<double> v, {required bool root}) =>
      convertTranslation(v, root: root);

  /// Converts a local rotation quaternion `[x,y,z,w]` from source to runtime.
  List<double> convertRotation(List<double> q, {required bool root}) {
    final moved = _convertQuatByBasis(q);
    if (!root || !hasFacing) return quatNormalize(moved);
    return quatNormalize(quatMultiply(facingQuat, moved));
  }

  /// Linear conversion of a rotation quaternion or its cubic tangent.
  List<double> convertRotationLinear(List<double> q, {required bool root}) {
    final moved = _convertQuatByBasis(q);
    if (!root || !hasFacing) return moved;
    return quatMultiply(facingQuat, moved);
  }

  List<double> _convertQuatByBasis(List<double> q) {
    final vx = q[0], vy = q[1], vz = q[2];
    final vector = <double>[vx, vy, vz];
    final out = <double>[0, 0, 0, q[3]];
    for (var row = 0; row < 3; row++) {
      var sum = 0.0;
      for (var col = 0; col < 3; col++) {
        sum += c[row][col] * vector[col];
      }
      out[row] = detC * sum;
    }
    return out;
  }

  /// Converts local scale by permuting axes through the signed permutation C.
  List<double> convertScale(List<double> s) {
    final out = List<double>.filled(3, 0);
    for (var sourceAxis = 0; sourceAxis < 3; sourceAxis++) {
      for (var runtimeAxis = 0; runtimeAxis < 3; runtimeAxis++) {
        if (c[runtimeAxis][sourceAxis] != 0) {
          out[runtimeAxis] = s[sourceAxis];
          break;
        }
      }
    }
    return out;
  }

  /// Linear map for scale values and cubic scale tangents.
  List<double> convertScaleLinear(List<double> s) => convertScale(s);

  /// Converts a source inverse bind matrix to runtime (`B * IBM * B^-1 * F^-1`).
  List<double> convertInverseBind(List<double> ibm) {
    var result = multiplyMatrix4(local, multiplyMatrix4(ibm, localInverse));
    if (hasFacing) {
      result = multiplyMatrix4(result, facingInverseMatrix);
    }
    return List<double>.unmodifiable(result);
  }
}

List<double> _applyLinear4(List<double> m, List<double> v) {
  final x = v[0], y = v[1], z = v[2];
  return <double>[
    m[0] * x + m[4] * y + m[8] * z,
    m[1] * x + m[5] * y + m[9] * z,
    m[2] * x + m[6] * y + m[10] * z,
  ];
}

List<double> _mat3Vector(List<List<int>> c, List<double> v, double scale) {
  return <double>[
    scale * (c[0][0] * v[0] + c[0][1] * v[1] + c[0][2] * v[2]),
    scale * (c[1][0] * v[0] + c[1][1] * v[1] + c[1][2] * v[2]),
    scale * (c[2][0] * v[0] + c[2][1] * v[1] + c[2][2] * v[2]),
  ];
}

List<int> _axisVector(String axis) {
  final sign = axis.startsWith('-') ? -1 : 1;
  return switch (axis[1]) {
    'X' => <int>[sign, 0, 0],
    'Y' => <int>[0, sign, 0],
    _ => <int>[0, 0, sign],
  };
}

List<List<int>> _matrixMultiply3(List<List<int>> a, List<List<int>> b) {
  final out = <List<int>>[
    <int>[0, 0, 0],
    <int>[0, 0, 0],
    <int>[0, 0, 0],
  ];
  for (var row = 0; row < 3; row++) {
    for (var col = 0; col < 3; col++) {
      var sum = 0;
      for (var k = 0; k < 3; k++) {
        sum += a[row][k] * b[k][col];
      }
      out[row][col] = sum;
    }
  }
  return out;
}

int _determinant3(List<List<int>> m) {
  return m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) -
      m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0]) +
      m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0]);
}

// ---------------------------------------------------------------------------
// Source skeleton view (validation + converted rest/bind TRS/world)
// ---------------------------------------------------------------------------

final class _Trs {
  const _Trs({
    required this.translation,
    required this.rotation,
    required this.scale,
  });

  final List<double> translation;
  final List<double> rotation;
  final List<double> scale;
}

final class _SourceView {
  _SourceView._({
    required this.source,
    required this.b,
    required this.parentIndex,
    required this.idIndex,
    required this.pathIndex,
    required this.nameIndex,
    required this.restRaw,
    required this.bindRaw,
    required this.restRuntime,
    required this.bindRuntime,
    required this.restWorld,
    required this.bindWorld,
    required this.warnings,
  });

  final SourceSkeleton source;
  final _BasisTransform b;
  final List<int> parentIndex;
  final Map<String, int> idIndex;
  final Map<String, int> pathIndex;
  final Map<String, List<int>> nameIndex;
  final List<_Trs> restRaw;
  final List<_Trs> bindRaw;
  final List<_Trs> restRuntime;
  final List<_Trs> bindRuntime;
  final List<List<double>> restWorld;
  final List<List<double>> bindWorld;
  final List<Diagnostic> warnings;

  List<SourceJoint> get joints => source.joints;

  static _SourceView build({
    required SourceSkeleton source,
    required _BasisTransform basisTransform,
    required List<Diagnostic>? diagnostics,
  }) {
    final errors = <Diagnostic>[];
    final warnings = <Diagnostic>[];
    final joints = source.joints;
    final n = joints.length;
    if (n == 0) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _stage,
          code: 'normalize.empty_skeleton',
          severity: DiagnosticSeverity.error,
          message:
              'Source skeleton "${source.name}" contains no joints. '
              'classification=invalid.',
          resourceId: source.name,
          fieldPath: 'joints',
        ),
      ], message: 'Invalid source skeleton.');
    }
    final idIndex = <String, int>{};
    final pathIndex = <String, int>{};
    final nameIndex = <String, List<int>>{};
    for (var i = 0; i < n; i++) {
      final joint = joints[i];
      if (joint.id.isEmpty) {
        errors.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.invalid_joint',
            severity: DiagnosticSeverity.error,
            message:
                'Joint at index $i has an empty id. classification=invalid.',
            resourceId: source.name,
            fieldPath: 'joints[$i].id',
          ),
        );
      } else if (idIndex.containsKey(joint.id)) {
        errors.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.duplicate_source_id',
            severity: DiagnosticSeverity.error,
            message:
                'Duplicate source joint id "${joint.id}" at joints[$i] '
                '(sourcePath "${joint.path}"). classification=invalid.',
            resourceId: source.name,
            nodeId: joint.id,
            fieldPath: 'joints[$i].id',
            remediation: 'Make source joint ids unique.',
          ),
        );
      } else {
        idIndex[joint.id] = i;
      }
      if (joint.path.isEmpty) {
        errors.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.invalid_joint',
            severity: DiagnosticSeverity.error,
            message:
                'Joint "${joint.id}" has an empty path. classification=invalid.',
            resourceId: source.name,
            nodeId: joint.id,
            fieldPath: 'joints[$i].path',
          ),
        );
      } else if (pathIndex.containsKey(joint.path)) {
        errors.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.duplicate_source_path',
            severity: DiagnosticSeverity.error,
            message:
                'Duplicate source joint path "${joint.path}" at joints[$i]. '
                'classification=invalid.',
            resourceId: source.name,
            nodeId: joint.id,
            fieldPath: 'joints[$i].path',
            remediation: 'Include the parent segment in every joint path.',
          ),
        );
      } else {
        pathIndex[joint.path] = i;
      }
      (nameIndex[joint.name] ??= <int>[]).add(i);
    }

    final parentIndex = List<int>.filled(n, -1);
    for (var i = 0; i < n; i++) {
      final parentId = joints[i].parentId;
      if (parentId == null) continue;
      final parent = idIndex[parentId];
      if (parent == null) {
        errors.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.missing_parent',
            severity: DiagnosticSeverity.error,
            message:
                'Joint "${joints[i].id}" at sourcePath "${joints[i].path}" '
                'references missing parent "$parentId". '
                'classification=invalid.',
            resourceId: source.name,
            nodeId: joints[i].id,
            fieldPath: 'joints[$i].parentId',
            remediation: 'Reference an existing source joint id.',
          ),
        );
      } else {
        parentIndex[i] = parent;
      }
    }
    // Cycle detection.
    final state = List<int>.filled(n, 0);
    for (var start = 0; start < n; start++) {
      if (state[start] != 0) continue;
      final chain = <int>[];
      int? cursor = start;
      while (cursor != null && cursor >= 0 && state[cursor] == 0) {
        state[cursor] = 1;
        chain.add(cursor);
        cursor = parentIndex[cursor];
      }
      if (cursor != null && cursor >= 0 && state[cursor] == 1) {
        final cycle = chain.sublist(chain.indexOf(cursor));
        errors.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.parent_cycle',
            severity: DiagnosticSeverity.error,
            message:
                'Source joint parent cycle: '
                '${cycle.map((i) => joints[i].path).join(' -> ')}. '
                'classification=invalid.',
            resourceId: source.name,
            fieldPath: 'joints',
            remediation: 'Break the parent cycle in the source skeleton.',
          ),
        );
      }
      for (final item in chain) {
        state[item] = 2;
      }
    }
    if (errors.isNotEmpty) {
      throw SceneLocomotionException(
        List<Diagnostic>.unmodifiable(errors),
        message: 'Invalid source skeleton.',
      );
    }

    final restRaw = <_Trs>[];
    final bindRaw = <_Trs>[];
    final restRuntime = <_Trs>[];
    final bindRuntime = <_Trs>[];
    for (var i = 0; i < n; i++) {
      final joint = joints[i];
      final root = parentIndex[i] < 0;
      restRaw.add(
        _validateTrs(
          joint.restTranslation,
          joint.restRotation,
          joint.restScale,
          source: source,
          joint: joint,
          label: 'rest',
          diagnostics: errors,
          warnings: warnings,
        ),
      );
      bindRaw.add(
        _validateTrs(
          joint.bindTranslation,
          joint.bindRotation,
          joint.bindScale,
          source: source,
          joint: joint,
          label: 'bind',
          diagnostics: errors,
          warnings: warnings,
        ),
      );
      final rawRest = restRaw.last;
      final rawBind = bindRaw.last;
      restRuntime.add(
        _Trs(
          translation: List<double>.unmodifiable(
            basisTransform.convertTranslation(rawRest.translation, root: root),
          ),
          rotation: List<double>.unmodifiable(
            basisTransform.convertRotation(rawRest.rotation, root: root),
          ),
          scale: List<double>.unmodifiable(
            basisTransform.convertScale(rawRest.scale),
          ),
        ),
      );
      bindRuntime.add(
        _Trs(
          translation: List<double>.unmodifiable(
            basisTransform.convertTranslation(rawBind.translation, root: root),
          ),
          rotation: List<double>.unmodifiable(
            basisTransform.convertRotation(rawBind.rotation, root: root),
          ),
          scale: List<double>.unmodifiable(
            basisTransform.convertScale(rawBind.scale),
          ),
        ),
      );
    }
    if (errors.isNotEmpty) {
      throw SceneLocomotionException(
        List<Diagnostic>.unmodifiable(errors),
        message: 'Invalid source skeleton.',
      );
    }

    final restWorld = _computeWorld(restRuntime, parentIndex);
    final bindWorld = _computeWorld(bindRuntime, parentIndex);
    final view = _SourceView._(
      source: source,
      b: basisTransform,
      parentIndex: parentIndex,
      idIndex: idIndex,
      pathIndex: pathIndex,
      nameIndex: nameIndex,
      restRaw: restRaw,
      bindRaw: bindRaw,
      restRuntime: restRuntime,
      bindRuntime: bindRuntime,
      restWorld: restWorld,
      bindWorld: bindWorld,
      warnings: warnings,
    );
    diagnostics?.addAll(warnings);
    return view;
  }
}

_Trs _validateTrs(
  List<double> translation,
  List<double> rotation,
  List<double> scale, {
  required SourceSkeleton source,
  required SourceJoint joint,
  required String label,
  required List<Diagnostic> diagnostics,
  required List<Diagnostic> warnings,
}) {
  void fail(String detail) {
    diagnostics.add(
      Diagnostic(
        stage: _stage,
        code: 'normalize.invalid_$label',
        severity: DiagnosticSeverity.error,
        message:
            'Joint "${joint.id}" at sourcePath "${joint.path}" has invalid '
            '$label transform: $detail classification=invalid.',
        resourceId: source.name,
        nodeId: joint.id,
        remediation: 'Provide finite local TRS values and unit quaternions.',
      ),
    );
  }

  if (translation.length != 3 || translation.any((v) => !v.isFinite)) {
    fail('rest/bind translation must be three finite numbers.');
  }
  if (scale.length != 3 || scale.any((v) => !v.isFinite)) {
    fail('rest/bind scale must be three finite numbers.');
  } else if (scale.any((v) => v.abs() <= 1e-12)) {
    fail('rest/bind scale components must be non-zero.');
  }
  List<double>? normalizedRotation;
  if (rotation.length != 4 || rotation.any((v) => !v.isFinite)) {
    fail('rest/bind rotation must be four finite numbers [x,y,z,w].');
  } else {
    final norm = math.sqrt(
      rotation[0] * rotation[0] +
          rotation[1] * rotation[1] +
          rotation[2] * rotation[2] +
          rotation[3] * rotation[3],
    );
    if (!norm.isFinite || norm <= 1e-9) {
      fail('rest/bind rotation quaternion has zero length.');
    } else {
      if ((norm - 1).abs() > 1e-4) {
        warnings.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.rest_axis_normalized',
            severity: DiagnosticSeverity.warning,
            message:
                'Joint "${joint.id}" at sourcePath "${joint.path}" $label '
                'rotation quaternion norm is ${norm.toStringAsFixed(6)}; '
                'normalized to unit length.',
            resourceId: source.name,
            nodeId: joint.id,
          ),
        );
      }
      normalizedRotation = quatNormalize(rotation);
    }
  }
  if (diagnostics.any((d) => d.severity == DiagnosticSeverity.error)) {
    // Return finite placeholders so callers can keep collecting diagnostics.
    return const _Trs(
      translation: <double>[0, 0, 0],
      rotation: <double>[0, 0, 0, 1],
      scale: <double>[1, 1, 1],
    );
  }
  return _Trs(
    translation: List<double>.unmodifiable(translation),
    rotation: List<double>.unmodifiable(normalizedRotation!),
    scale: List<double>.unmodifiable(scale),
  );
}

List<List<double>> _computeWorld(List<_Trs> local, List<int> parentIndex) {
  final n = local.length;
  final world = List<List<double>?>.filled(n, null);
  List<double> resolve(int index) {
    final existing = world[index];
    if (existing != null) return existing;
    final matrix = composeTrsMatrix(
      local[index].translation,
      local[index].rotation,
      local[index].scale,
    );
    final parent = parentIndex[index];
    final result = parent < 0
        ? matrix
        : multiplyMatrix4(resolve(parent), matrix);
    world[index] = List<double>.unmodifiable(result);
    return world[index]!;
  }

  for (var i = 0; i < n; i++) {
    resolve(i);
  }
  return List<List<double>>.unmodifiable(world.cast<List<double>>());
}

bool _isValidAffineMatrix(List<double> m) {
  if (m.length != 16) return false;
  for (final value in m) {
    if (!value.isFinite) return false;
  }
  return m[3].abs() <= 1e-6 &&
      m[7].abs() <= 1e-6 &&
      m[11].abs() <= 1e-6 &&
      (m[15] - 1).abs() <= 1e-6;
}

List<double>? _tryInvert4(List<double> m) {
  final out = List<double>.filled(16, 0);
  if (!invertMatrix4Into(m, 0, out, 0)) return null;
  return out;
}

List<double> _rotationFromMatrix(List<double> matrix) {
  final out = List<double>.filled(10, 0);
  final issue = decomposeTrsMatrixInto(matrix, 0, out, 0);
  if (issue != MatrixDecompositionIssue.none) {
    throw SceneLocomotionException(<Diagnostic>[
      Diagnostic(
        stage: _stage,
        code: 'normalize.invalid_transform',
        severity: DiagnosticSeverity.error,
        message:
            'Cannot extract rest rotation from world matrix (${issue.name}). '
            'classification=invalid.',
        remediation: 'Check rest TRS values for sheared or singular scale.',
      ),
    ], message: 'Invalid normalized transform.');
  }
  return List<double>.unmodifiable(<double>[out[3], out[4], out[5], out[6]]);
}

// ---------------------------------------------------------------------------
// Mapping resolution
// ---------------------------------------------------------------------------

enum _MappingMethod {
  explicitFullPath,
  profileFullPath,
  explicitAlias,
  profile,
  profileNamespace,
  passThrough,
  explicitCustom,
}

extension on _MappingMethod {
  String get jsonName => switch (this) {
    _MappingMethod.explicitFullPath => 'explicitFullPath',
    _MappingMethod.profileFullPath => 'profileFullPath',
    _MappingMethod.explicitAlias => 'explicitAlias',
    _MappingMethod.profile => 'profile',
    _MappingMethod.profileNamespace => 'profileNamespace',
    _MappingMethod.passThrough => 'passThrough',
    _MappingMethod.explicitCustom => 'explicitCustom',
  };
}

final class _JointMapping {
  _JointMapping({
    required this.sourceIndex,
    this.targetId,
    this.targetIndex,
    required this.method,
    required this.confidence,
    this.rule,
    this.baseName,
    this.strippedNamespace = false,
    this.uncertainTargetId,
  }) : canonicalParentId = null;

  final int sourceIndex;
  String? targetId;
  int? targetIndex;
  _MappingMethod method;
  double confidence;
  RigJointRule? rule;
  String? baseName;
  bool strippedNamespace;
  String? uncertainTargetId;
  String? canonicalParentId;
}

ProfileNameMatch? _profileExactMatch(SourceJoint joint, RigProfile profile) {
  final byName = profile.matchName(joint.name);
  if (byName != null) return byName;
  if (joint.id.isNotEmpty && joint.id != joint.name) {
    return profile.matchName(joint.id);
  }
  return null;
}

ProfileNameMatch? _profileUncertainMatch(
  SourceJoint joint,
  RigProfile profile,
) {
  final byName = profile.matchUncertain(joint.name);
  if (byName != null) return byName;
  if (joint.id.isNotEmpty && joint.id != joint.name) {
    return profile.matchUncertain(joint.id);
  }
  return null;
}

/// Shared namespace/duplicate-name collision detection among joints resolved by
/// profile mapping.
void _reportProfileCollisions({
  required _SourceView view,
  required List<_JointMapping> mappings,
  required List<Diagnostic> diagnostics,
  required String resourceId,
  required String Function(int sourceIndex, RigJointRule rule) targetPathFor,
}) {
  final groups = <String, List<int>>{};
  for (var i = 0; i < view.joints.length; i++) {
    final joint = view.joints[i];
    final raw = joint.name.isNotEmpty ? joint.name : joint.id;
    final base = stripSourceNamespace(raw);
    if (base.isEmpty) continue;
    (groups[base] ??= <int>[]).add(i);
  }
  final reported = <String>{};
  for (final entry in groups.entries) {
    if (entry.value.length < 2) continue;
    final indices = entry.value;
    final profileResolved = <int>[
      for (final index in indices)
        if (mappings[index].method == _MappingMethod.profile ||
            mappings[index].method == _MappingMethod.profileNamespace)
          index,
    ];
    if (profileResolved.length < 2) continue;
    final rules = <RigJointRule>{
      for (final index in profileResolved) mappings[index].rule!,
    };
    final rawNames = <String>{
      for (final index in indices)
        view.joints[index].name.isNotEmpty
            ? view.joints[index].name
            : view.joints[index].id,
    };
    final namespaceCollision = rawNames.length > 1;
    final key = '${entry.key}:${rules.map((r) => r.id).join(',')}';
    if (!reported.add(key)) continue;
    final paths = indices
        .map((index) => '"${view.joints[index].path}"')
        .join(' and ');
    final targetRule = rules.first;
    final targetPath = targetPathFor(profileResolved.first, targetRule);
    diagnostics.add(
      Diagnostic(
        stage: _stage,
        code: namespaceCollision
            ? 'normalize.namespace_collision'
            : 'normalize.ambiguous_mapping',
        severity: DiagnosticSeverity.error,
        message: namespaceCollision
            ? 'Namespace stripping collision: source paths $paths both reduce '
                  'to base "${entry.key}" for target "${targetRule.id}" at '
                  'targetPath "$targetPath"; classification=invalid.'
            : 'Ambiguous duplicate source name "${entry.key}" for target '
                  '"${targetRule.id}" at targetPath "$targetPath": source '
                  'paths $paths; classification=invalid.',
        resourceId: resourceId,
        nodeId: targetRule.id,
        fieldPath: 'joints',
        remediation:
            'Provide explicitMapping entries keyed by full source path for '
            'each colliding joint (required override).',
      ),
    );
  }
}

final class _SkeletonMappingResolver {
  _SkeletonMappingResolver({
    required this.view,
    required this.profile,
    required this.explicitMapping,
    required this.diagnostics,
  });

  final _SourceView view;
  final RigProfile profile;
  final Map<String, String> explicitMapping;
  final List<Diagnostic> diagnostics;
  late List<_JointMapping> _mappings;
  final Map<String, int> _claims = <String, int>{};

  List<_JointMapping> resolve() {
    final joints = view.joints;
    final mappings = <_JointMapping>[];
    // Pre-pass: canonical profile paths (display-name based) for full-path
    // matches.
    final profilePathToRule = <String, RigJointRule>{};
    for (final rule in profile.joints) {
      profilePathToRule[_profileDisplayPath(rule, profile)] = rule;
    }
    String? resolveExplicitTarget(String value, String sourcePath) {
      final resolved = _resolveProfileTargetReference(value, profile);
      if (resolved != null) return resolved;
      if (value.isEmpty || value.contains('/')) {
        diagnostics.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.unknown_target_joint',
            severity: DiagnosticSeverity.error,
            message:
                'Explicit mapping for sourcePath "$sourcePath" targets '
                'unknown target path "$value" (expected a canonical profile '
                'joint id or canonical display path such as '
                '"${profile.joints.isEmpty ? 'Hips/Spine' : profile.canonicalDisplayPath(profile.joints.first.id)}"). '
                'classification=invalid.',
            resourceId: view.source.name,
            fieldPath: 'explicitMapping.$sourcePath',
            remediation:
                'Use a canonical target joint id or canonical target path '
                'from the rig profile (required override).',
          ),
        );
        return null;
      }
      // Explicit custom target joint id not present in the profile.
      return value;
    }

    final ambiguousAliasKeys = <String>{};
    for (final entry in explicitMapping.entries) {
      final key = entry.key;
      if (view.pathIndex.containsKey(key) || view.idIndex.containsKey(key)) {
        continue;
      }
      final byName = view.nameIndex[key];
      if (byName != null && byName.length > 1) {
        ambiguousAliasKeys.add(key);
        final paths = byName
            .map((index) => '"${joints[index].path}"')
            .join(' and ');
        diagnostics.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.ambiguous_mapping',
            severity: DiagnosticSeverity.error,
            message:
                'Explicit alias "$key" -> "${entry.value}" is ambiguous: '
                'source paths $paths share that display name; '
                'classification=invalid.',
            resourceId: view.source.name,
            nodeId: key,
            fieldPath: 'explicitMapping.$key',
            remediation:
                'Key explicitMapping by full source path instead of the '
                'ambiguous display name (required override).',
          ),
        );
      }
    }

    for (var i = 0; i < joints.length; i++) {
      final joint = joints[i];
      String? targetId;
      var method = _MappingMethod.passThrough;
      var confidence = 1.0;
      RigJointRule? rule;
      String? baseName;
      var strippedNamespace = false;

      // 1. Explicit full path.
      final explicitPath = explicitMapping[joint.path];
      if (explicitPath != null) {
        targetId = resolveExplicitTarget(explicitPath, joint.path);
        if (targetId != null) {
          method = _MappingMethod.explicitFullPath;
          confidence = 1.0;
        }
      }
      // 2. Profile canonical full path.
      if (targetId == null) {
        final pathRule = profilePathToRule[joint.path];
        if (pathRule != null) {
          targetId = pathRule.id;
          rule = pathRule;
          method = _MappingMethod.profileFullPath;
          confidence = 1.0;
        }
      }
      // 3. Explicit alias (id first, then unique display name).
      if (targetId == null) {
        String? aliasValue = explicitMapping[joint.id];
        if (aliasValue == null &&
            !ambiguousAliasKeys.contains(joint.name) &&
            !view.pathIndex.containsKey(joint.name) &&
            !view.idIndex.containsKey(joint.name)) {
          aliasValue = explicitMapping[joint.name];
        }
        if (aliasValue != null) {
          targetId = resolveExplicitTarget(aliasValue, joint.path);
          if (targetId != null) {
            method = _MappingMethod.explicitAlias;
            confidence = 1.0;
          }
        }
      }
      // 4. Profile mapping after namespace stripping.
      if (targetId == null) {
        final exact = _profileExactMatch(joint, profile);
        if (exact != null) {
          final match = exact;
          baseName = match.baseName;
          strippedNamespace = match.strippedNamespace;
          rule = match.rule;
          targetId = rule.id;
          method = strippedNamespace
              ? _MappingMethod.profileNamespace
              : _MappingMethod.profile;
          confidence = match.confidence;
        } else {
          // Uncertain candidates are recorded on the mapping below and only
          // reported when a required target remains unresolved.
        }
      }

      if (targetId != null) {
        final ruleFromProfile = rule ?? profile.byId(targetId);
        if (ruleFromProfile != null) {
          rule = ruleFromProfile;
        } else if (method != _MappingMethod.passThrough) {
          // Explicit custom target id not present in the profile.
          if (targetId.isEmpty) {
            diagnostics.add(
              Diagnostic(
                stage: _stage,
                code: 'normalize.unknown_target_joint',
                severity: DiagnosticSeverity.error,
                message:
                    'Explicit mapping for sourcePath "${joint.path}" has an '
                    'empty target id. classification=invalid.',
                resourceId: view.source.name,
                nodeId: joint.id,
                fieldPath: 'explicitMapping.${joint.path}',
                remediation: 'Provide a non-empty canonical target joint id.',
              ),
            );
          } else {
            method = _MappingMethod.explicitCustom;
          }
        }
      } else {
        // 5. Pass-through identity for unmapped source joints.
        targetId = joint.id;
        method = _MappingMethod.passThrough;
        confidence = 1.0;
      }

      final mapping = _JointMapping(
        sourceIndex: i,
        targetId: targetId,
        method: method,
        confidence: confidence,
        rule: rule,
        baseName: baseName,
        strippedNamespace: strippedNamespace,
        uncertainTargetId: _profileUncertainMatch(joint, profile)?.rule.id,
      );
      mappings.add(mapping);
    }

    _reportProfileCollisions(
      view: view,
      mappings: mappings,
      diagnostics: diagnostics,
      resourceId: view.source.name,
      targetPathFor: (sourceIndex, rule) => _profileDisplayPath(rule, profile),
    );

    // Duplicate target id claims: explicit overrides can naturally conflict with
    // profile mappings; each source joint must resolve to a unique target.
    for (var i = 0; i < mappings.length; i++) {
      final mapping = mappings[i];
      final targetId = mapping.targetId!;
      final previous = _claims[targetId];
      if (previous != null) {
        final targetPath = mapping.rule != null
            ? _profileDisplayPath(mapping.rule!, profile)
            : targetId;
        diagnostics.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.duplicate_target_joint',
            severity: DiagnosticSeverity.error,
            message:
                'Two source joints map to target "$targetId" at targetPath '
                '"$targetPath": sourcePath "${joints[previous].path}" and '
                'sourcePath "${joints[i].path}". classification=invalid.',
            resourceId: view.source.name,
            nodeId: targetId,
            fieldPath: 'joints[$i]',
            remediation:
                'Provide explicitMapping entries keyed by full source path to '
                'disambiguate (required override).',
          ),
        );
      } else {
        _claims[targetId] = i;
      }
    }

    _mappings = mappings;
    return mappings;
  }

  void validateParentsAndRequired() {
    final joints = view.joints;
    final mappings = _mappings;

    // Required profile joints.
    for (final rule in profile.joints) {
      if (!rule.required) continue;
      if (_claims.containsKey(rule.id)) continue;
      final targetPath = _profileDisplayPath(rule, profile);
      final uncertain = <int>[
        for (var i = 0; i < joints.length; i++)
          if (mappings[i].uncertainTargetId == rule.id &&
              mappings[i].method == _MappingMethod.passThrough)
            i,
      ];
      if (uncertain.isNotEmpty) {
        final candidate = uncertain.first;
        diagnostics.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.requires_authored_map',
            severity: DiagnosticSeverity.error,
            message:
                'Uncertain correspondence for required target "${rule.id}" at '
                'targetPath "$targetPath": sourcePath '
                '"${joints[candidate].path}" name "${joints[candidate].name}" '
                'only loosely matches profile alias (confidence 0.7). '
                'classification=requiresRetargeting.',
            resourceId: view.source.name,
            nodeId: rule.id,
            fieldPath: 'joints.${joints[candidate].path}',
            remediation:
                'Provide an authored explicitMapping entry '
                '{"${joints[candidate].path}": "${rule.id}"} '
                '(required override).',
          ),
        );
        continue;
      }
      final sourceParentPath = _nearestMappedParentSourcePath(rule);
      diagnostics.add(
        Diagnostic(
          stage: _stage,
          code: 'normalize.missing_required_joint',
          severity: DiagnosticSeverity.error,
          message:
              'Missing required target joint "${rule.id}" at targetPath '
              '"$targetPath": sourcePath "$sourceParentPath" has no matching '
              'child in skeleton "${view.source.name}". '
              'classification=requiresRetargeting.',
          resourceId: view.source.name,
          nodeId: rule.id,
          fieldPath: 'joints',
          remediation:
              'Include the bone in the source rig or provide explicitMapping '
              'keyed by full source path (required override).',
        ),
      );
    }

    // Parent relationship verification.
    for (var i = 0; i < joints.length; i++) {
      final mapping = mappings[i];
      final rule = mapping.rule;
      if (mapping.method == _MappingMethod.passThrough) continue;
      final expectedParent = rule?.parentId;
      if (expectedParent != null) {
        final parentIndex = view.parentIndex[i];
        final actualParentTarget = parentIndex < 0
            ? null
            : mappings[parentIndex].targetId;
        final expectedPath = profile.byId(expectedParent) != null
            ? _profileDisplayPath(profile.byId(expectedParent)!, profile)
            : expectedParent;
        if (actualParentTarget != expectedParent) {
          final actualPath = parentIndex < 0
              ? '<root>'
              : joints[parentIndex].path;
          final actualTarget = actualParentTarget ?? '<root>';
          diagnostics.add(
            Diagnostic(
              stage: _stage,
              code: 'normalize.invalid_parent',
              severity: DiagnosticSeverity.error,
              message:
                  'Invalid parent for target "${mapping.targetId}" at '
                  'targetPath "${_profileDisplayPath(rule!, profile)}": sourcePath '
                  '"${joints[i].path}" is parented under sourcePath '
                  '"$actualPath" (target "$actualTarget") but expected parent '
                  '"$expectedParent" at targetPath "$expectedPath". '
                  'classification=requiresRetargeting.',
              resourceId: view.source.name,
              nodeId: mapping.targetId,
              fieldPath: 'joints[$i].parentId',
              remediation:
                  'Correct the source hierarchy or provide explicitMapping '
                  'entries for the intended joints (required override); P0 '
                  'rejects retargeting until SL-036/037.',
            ),
          );
        }
      } else if (rule != null) {
        // Profile root: no canonical ancestor may exist, though pass-through
        // structural ancestors (for example an Armature node) are tolerated.
        var cursor = view.parentIndex[i];
        while (cursor >= 0) {
          final ancestor = mappings[cursor];
          if (ancestor.method != _MappingMethod.passThrough) {
            diagnostics.add(
              Diagnostic(
                stage: _stage,
                code: 'normalize.invalid_parent',
                severity: DiagnosticSeverity.error,
                message:
                    'Profile root target "${rule.id}" at targetPath '
                    '"${_profileDisplayPath(rule, profile)}" has non-structural '
                    'ancestor target "${ancestor.targetId}" from sourcePath '
                    '"${joints[cursor].path}" (sourcePath "${joints[i].path}"). '
                    'classification=requiresRetargeting.',
                resourceId: view.source.name,
                nodeId: rule.id,
                fieldPath: 'joints[$i].parentId',
                remediation:
                    'Make the profile root a root of the source hierarchy or '
                    'provide explicitMapping overrides (required override); P0 '
                    'rejects retargeting until SL-036/037.',
              ),
            );
            break;
          }
          cursor = view.parentIndex[cursor];
        }
      }
      mapping.canonicalParentId = _canonicalParentFor(i);
    }
  }

  String? _canonicalParentFor(int sourceIndex) {
    final mapping = _mappings[sourceIndex];
    if (mapping.rule != null) return mapping.rule!.parentId;
    final parent = view.parentIndex[sourceIndex];
    if (parent < 0) return null;
    return _mappings[parent].targetId;
  }

  String _nearestMappedParentSourcePath(RigJointRule rule) {
    final joints = view.joints;
    final parentId = rule.parentId;
    if (parentId != null) {
      for (var i = 0; i < joints.length; i++) {
        if (_mappings[i].targetId == parentId) return joints[i].path;
      }
    } else {
      for (var i = 0; i < joints.length; i++) {
        if (view.parentIndex[i] < 0) return joints[i].path;
      }
    }
    return view.source.name;
  }
}

String _profileDisplayPath(RigJointRule rule, RigProfile profile) =>
    profile.canonicalDisplayPath(rule.id);

/// Resolves an explicit mapping value against the profile's canonical joint
/// ids and canonical display paths (for example `Hips/Spine/Spine1`).
String? _resolveProfileTargetReference(String value, RigProfile profile) {
  if (value.isEmpty) return null;
  if (profile.byId(value) != null) return value;
  for (final rule in profile.joints) {
    if (profile.canonicalDisplayPath(rule.id) == value) return rule.id;
  }
  return null;
}

final class _TakeMappingResolver {
  _TakeMappingResolver({
    required this.view,
    required this.profile,
    required this.explicitMapping,
    required this.target,
    required this.sourcePathToTargetId,
    required this.diagnostics,
  });

  final _SourceView view;
  final RigProfile profile;
  final Map<String, String> explicitMapping;
  final NormalizedSkeleton target;
  final Map<String, String> sourcePathToTargetId;
  final List<Diagnostic> diagnostics;
  late List<_JointMapping> _mappings;
  final Map<int, int> _targetClaims = <int, int>{};

  int? _resolveTargetRef(String value) {
    final definition = target.definition;
    return definition.indexOfId(value) ?? definition.indexOfPath(value);
  }

  String _targetPathForId(String targetId) {
    final index = target.definition.indexOfId(targetId);
    if (index != null) return target.definition[index].path;
    final rule = profile.byId(targetId);
    if (rule != null) return _profileDisplayPath(rule, profile);
    return targetId;
  }

  List<_JointMapping> resolve() {
    final joints = view.joints;
    final definition = target.definition;
    final mappings = <_JointMapping>[];

    final ambiguousAliasKeys = <String>{};
    for (final entry in explicitMapping.entries) {
      final key = entry.key;
      if (view.pathIndex.containsKey(key) || view.idIndex.containsKey(key)) {
        continue;
      }
      final byName = view.nameIndex[key];
      if (byName != null && byName.length > 1) {
        ambiguousAliasKeys.add(key);
        final paths = byName
            .map((index) => '"${joints[index].path}"')
            .join(' and ');
        diagnostics.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.ambiguous_mapping',
            severity: DiagnosticSeverity.error,
            message:
                'Explicit alias "$key" -> "${entry.value}" is ambiguous: '
                'source paths $paths share that display name; '
                'classification=invalid.',
            resourceId: view.source.name,
            nodeId: key,
            fieldPath: 'explicitMapping.$key',
            remediation:
                'Key explicitMapping by full source path instead of the '
                'ambiguous display name (required override).',
          ),
        );
      }
    }

    for (var i = 0; i < joints.length; i++) {
      final joint = joints[i];
      int? targetIndex;
      var method = _MappingMethod.passThrough;
      var confidence = 1.0;
      RigJointRule? rule;
      String? baseName;
      var strippedNamespace = false;

      void applyExplicit(String value, _MappingMethod explicitMethod) {
        final resolved = _resolveTargetRef(value);
        if (resolved == null) {
          diagnostics.add(
            Diagnostic(
              stage: _stage,
              code: 'normalize.unknown_target_joint',
              severity: DiagnosticSeverity.error,
              message:
                  'Explicit mapping for sourcePath "${joint.path}" targets '
                  'unknown target joint "$value" at targetPath "$value". '
                  'classification=invalid.',
              resourceId: view.source.name,
              nodeId: joint.id,
              fieldPath: 'explicitMapping',
              remediation:
                  'Use an existing target joint id or path from the normalized '
                  'target skeleton (required override).',
            ),
          );
          return;
        }
        targetIndex = resolved;
        method = explicitMethod;
        confidence = 1.0;
        rule = profile.byId(definition[resolved].id);
      }

      // 1. Explicit full path.
      final explicitPath = explicitMapping[joint.path];
      if (explicitPath != null) {
        applyExplicit(explicitPath, _MappingMethod.explicitFullPath);
      }
      // 2. Full path matches against target paths / target source path record.
      if (targetIndex == null) {
        final pathIndex = definition.indexOfPath(joint.path);
        if (pathIndex != null) {
          targetIndex = pathIndex;
          method = _MappingMethod.profileFullPath;
          confidence = 1.0;
          rule = profile.byId(definition[pathIndex].id);
        } else {
          final mappedId = sourcePathToTargetId[joint.path];
          if (mappedId != null) {
            final resolved = definition.indexOfId(mappedId);
            if (resolved != null) {
              targetIndex = resolved;
              method = _MappingMethod.profileFullPath;
              confidence = 1.0;
              rule = profile.byId(mappedId);
            }
          }
        }
      }
      // Profile canonical display path (already-normalized path without target
      // path prefix differences).
      if (targetIndex == null) {
        final exact = _profileExactMatch(joint, profile);
        if (exact != null) {
          final canonicalPath = profile.canonicalDisplayPath(exact.rule.id);
          if (joint.path == canonicalPath) {
            final resolved = definition.indexOfId(exact.rule.id);
            if (resolved != null) {
              targetIndex = resolved;
              method = _MappingMethod.profileFullPath;
              confidence = 1.0;
              rule = exact.rule;
            }
          }
        }
      }
      // 3. Explicit alias.
      if (targetIndex == null) {
        String? aliasValue = explicitMapping[joint.id];
        if (aliasValue == null &&
            !ambiguousAliasKeys.contains(joint.name) &&
            !view.pathIndex.containsKey(joint.name) &&
            !view.idIndex.containsKey(joint.name)) {
          aliasValue = explicitMapping[joint.name];
        }
        if (aliasValue != null) {
          applyExplicit(aliasValue, _MappingMethod.explicitAlias);
        }
      }
      // 4. Profile mapping after namespace stripping.
      if (targetIndex == null) {
        final exact = _profileExactMatch(joint, profile);
        if (exact != null) {
          final match = exact;
          baseName = match.baseName;
          strippedNamespace = match.strippedNamespace;
          rule = match.rule;
          final resolved = definition.indexOfId(rule!.id);
          if (resolved != null) {
            targetIndex = resolved;
            method = strippedNamespace
                ? _MappingMethod.profileNamespace
                : _MappingMethod.profile;
            confidence = match.confidence;
          } else if (rule!.required) {
            diagnostics.add(
              Diagnostic(
                stage: _stage,
                code: 'normalize.missing_target_joint',
                severity: DiagnosticSeverity.error,
                message:
                    'Required target joint "${rule!.id}" at targetPath '
                    '"${_profileDisplayPath(rule!, profile)}" is missing from the '
                    'target skeleton for sourcePath "${joint.path}". '
                    'classification=requiresRetargeting.',
                resourceId: view.source.name,
                nodeId: rule!.id,
                fieldPath: 'joints[$i]',
                remediation:
                    'Normalize the character rig with matching profile bones '
                    'or provide an explicitMapping override to an existing '
                    'target joint (required override); P0 rejects retargeting '
                    'until SL-036/037.',
              ),
            );
          }
        }
      }

      final uncertain = _profileUncertainMatch(joint, profile);
      mappings.add(
        _JointMapping(
          sourceIndex: i,
          targetId: targetIndex == null ? null : definition[targetIndex!].id,
          targetIndex: targetIndex,
          method: targetIndex == null ? _MappingMethod.passThrough : method,
          confidence: confidence,
          rule: rule,
          baseName: baseName,
          strippedNamespace: strippedNamespace,
          uncertainTargetId: uncertain?.rule.id,
        ),
      );
    }

    _reportProfileCollisions(
      view: view,
      mappings: mappings,
      diagnostics: diagnostics,
      resourceId: view.source.name,
      targetPathFor: (sourceIndex, rule) => _targetPathForId(rule.id),
    );

    // Duplicate target claims.
    for (var i = 0; i < mappings.length; i++) {
      final mapping = mappings[i];
      final targetIndex = mapping.targetIndex;
      if (targetIndex == null) continue;
      final previous = _targetClaims[targetIndex];
      if (previous != null) {
        final targetJoint = target.definition[targetIndex];
        diagnostics.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.duplicate_target_joint',
            severity: DiagnosticSeverity.error,
            message:
                'Two source joints map to target "${targetJoint.id}" at '
                'targetPath "${targetJoint.path}": sourcePath '
                '"${joints[previous].path}" and sourcePath '
                '"${joints[i].path}". classification=invalid.',
            resourceId: view.source.name,
            nodeId: targetJoint.id,
            fieldPath: 'joints[$i]',
            remediation:
                'Provide explicitMapping entries keyed by full source path '
                '(required override).',
          ),
        );
      } else {
        _targetClaims[targetIndex] = i;
      }
    }
    _mappings = mappings;
    return mappings;
  }

  void validateRequiredAndAnimated(
    SourceTake take,
    List<String> requiredTargetIds,
  ) {
    final joints = view.joints;
    final mappings = _mappings;
    final definition = target.definition;

    // Required target joints must appear in the take skeleton.
    for (final targetId in requiredTargetIds) {
      final targetIndex = definition.indexOfId(targetId);
      if (targetIndex == null) continue;
      if (_targetClaims.containsKey(targetIndex)) continue;
      final targetPath = definition[targetIndex].path;
      final uncertain = <int>[
        for (var i = 0; i < joints.length; i++)
          if (mappings[i].targetIndex == null &&
              mappings[i].uncertainTargetId == targetId)
            i,
      ];
      if (uncertain.isNotEmpty) {
        final candidate = uncertain.first;
        diagnostics.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.requires_authored_map',
            severity: DiagnosticSeverity.error,
            message:
                'Uncertain correspondence for required target "$targetId" at '
                'targetPath "$targetPath": sourcePath '
                '"${joints[candidate].path}" name "${joints[candidate].name}" '
                'only loosely matches the profile alias (confidence 0.7). '
                'classification=requiresRetargeting.',
            resourceId: take.id,
            nodeId: targetId,
            fieldPath: 'joints.${joints[candidate].path}',
            remediation:
                'Provide an authored explicitMapping entry '
                '{"${joints[candidate].path}": "$targetId"} '
                '(required override).',
          ),
        );
        continue;
      }
      final parentSource = _nearestMappedSourcePath(targetIndex);
      diagnostics.add(
        Diagnostic(
          stage: _stage,
          code: 'normalize.missing_required_joint',
          severity: DiagnosticSeverity.error,
          message:
              'Missing required target joint "$targetId" at targetPath '
              '"$targetPath": sourcePath "$parentSource" has no mapped child '
              'in take "${take.id}". classification=requiresRetargeting.',
          resourceId: take.id,
          nodeId: targetId,
          fieldPath: 'joints',
          remediation:
              'Include the bone in the source rig or provide explicitMapping '
              'keyed by full source path (required override).',
        ),
      );
    }

    // Animated or event-referenced unmapped source joints cannot be dropped.
    final animatedJoints = <String>{
      for (final track in take.tracks) track.jointId,
      for (final event in take.events)
        if (event.jointId != null) event.jointId!,
    };
    for (var i = 0; i < joints.length; i++) {
      final mapping = mappings[i];
      if (mapping.targetIndex != null) continue;
      final joint = joints[i];
      if (!animatedJoints.contains(joint.id)) continue;
      final uncertainTarget = mapping.uncertainTargetId;
      if (uncertainTarget != null) {
        diagnostics.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.requires_authored_map',
            severity: DiagnosticSeverity.error,
            message:
                'Unmapped animated joint sourcePath "${joint.path}" name '
                '"${joint.name}" loosely matches target "$uncertainTarget" at '
                'targetPath "${_targetPathForId(uncertainTarget)}" '
                '(confidence 0.7). classification=requiresRetargeting.',
            resourceId: take.id,
            nodeId: joint.id,
            fieldPath: 'joints[$i]',
            remediation:
                'Provide an authored explicitMapping entry '
                '{"${joint.path}": "$uncertainTarget"} (required override).',
          ),
        );
      } else {
        diagnostics.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.unmapped_animated_joint',
            severity: DiagnosticSeverity.error,
            message:
                'Animated source joint has no target counterpart: sourcePath '
                '"${joint.path}" (id "${joint.id}") has no targetPath in the '
                'normalized skeleton. classification=requiresRetargeting.',
            resourceId: take.id,
            nodeId: joint.id,
            fieldPath: 'joints[$i]',
            remediation:
                'Provide explicitMapping keyed by full source path mapping '
                'this joint to an existing target joint (required override); '
                'partial playback is not allowed.',
          ),
        );
      }
    }
  }

  void validateTopology(List<_JointMapping> mappings) {
    final joints = view.joints;
    final definition = target.definition;
    final mappedTargetIndices = <int>{
      for (var i = 0; i < mappings.length; i++)
        if (mappings[i].targetIndex != null) mappings[i].targetIndex!,
    };
    int? expectedParentTarget(int targetIndex) {
      var cursor = definition[targetIndex].parent;
      while (cursor >= 0) {
        if (mappedTargetIndices.contains(cursor)) return cursor;
        cursor = definition[cursor].parent;
      }
      return null;
    }

    int? nearestMappedSourceAncestor(int sourceIndex) {
      var cursor = view.parentIndex[sourceIndex];
      while (cursor >= 0) {
        if (mappings[cursor].targetIndex != null) return cursor;
        cursor = view.parentIndex[cursor];
      }
      return null;
    }

    for (var i = 0; i < joints.length; i++) {
      final mapping = mappings[i];
      final targetIndex = mapping.targetIndex;
      if (targetIndex == null) continue;
      final actualSourceParent = nearestMappedSourceAncestor(i);
      final actualTargetParent = actualSourceParent == null
          ? null
          : mappings[actualSourceParent].targetIndex;
      final expected = expectedParentTarget(targetIndex);
      if (actualTargetParent != expected) {
        final targetJoint = definition[targetIndex];
        final expectedPath = expected == null
            ? '<root>'
            : definition[expected].path;
        final actualSourcePath = actualSourceParent == null
            ? '<root>'
            : joints[actualSourceParent].path;
        diagnostics.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.incompatible_topology',
            severity: DiagnosticSeverity.error,
            message:
                'Incompatible topology for target "${targetJoint.id}" at '
                'targetPath "${targetJoint.path}": sourcePath '
                '"${joints[i].path}" has nearest mapped parent sourcePath '
                '"$actualSourcePath" but expected parent targetPath '
                '"$expectedPath". classification=requiresRetargeting.',
            resourceId: view.source.name,
            nodeId: targetJoint.id,
            fieldPath: 'joints[$i]',
            remediation:
                'Provide explicitMapping entries matching the target hierarchy '
                'or retarget the take in SL-037 (required override); P0 '
                'rejects retargeting until SL-036/037.',
          ),
        );
      }
    }
  }

  String _nearestMappedSourcePath(int targetIndex) {
    final definition = target.definition;
    var cursor = definition[targetIndex].parent;
    final mappedByTarget = <int, int>{
      for (var i = 0; i < _mappings.length; i++)
        if (_mappings[i].targetIndex != null) _mappings[i].targetIndex!: i,
    };
    while (cursor >= 0) {
      final sourceIndex = mappedByTarget[cursor];
      if (sourceIndex != null) return view.joints[sourceIndex].path;
      cursor = definition[cursor].parent;
    }
    return view.source.name;
  }
}

// ---------------------------------------------------------------------------
// Compatibility classification and rest correction
// ---------------------------------------------------------------------------

final class _RestCorrection {
  _RestCorrection({
    required this.jointCount,
    required this.maxRotationDegrees,
    required this.maxTranslationDeltaMetres,
    required this.perJoint,
    required this.frameAligned,
  });

  final int jointCount;
  final double maxRotationDegrees;
  final double maxTranslationDeltaMetres;
  final Map<int, _JointRestCorrection> perJoint;

  /// True when every mapped joint's source and target rest worlds share the
  /// same world rest positions and differ only by local frame orientations.
  /// In that case tracks are aligned in world space (matching source world
  /// poses on the target rest) instead of applying local rest deltas.
  final bool frameAligned;

  Map<String, Object?> toJson() => <String, Object?>{
    'jointCount': jointCount,
    'frameAligned': frameAligned,
    'frameAlignmentMode': frameAligned ? 'worldPoseAligned' : 'localRestDelta',
    'maxRotationDegrees': maxRotationDegrees,
    'maxTranslationDeltaMetres': maxTranslationDeltaMetres,
    'joints': <Map<String, Object?>>[
      for (final entry in perJoint.entries)
        <String, Object?>{
          'targetJointIndex': entry.key,
          'sourceRestTranslation': List<double>.of(
            entry.value.sourceRest.translation,
          ),
          'sourceRestRotation': List<double>.of(
            entry.value.sourceRest.rotation,
          ),
          'targetRestTranslation': List<double>.of(
            entry.value.targetRest.translation,
          ),
          'targetRestRotation': List<double>.of(
            entry.value.targetRest.rotation,
          ),
          'qLeft': List<double>.of(entry.value.qLeft),
          'qRight': List<double>.of(entry.value.qRight),
          'correctionQuaternion': List<double>.of(entry.value.qLeft),
          'translationOffsetMetres': List<double>.of(
            entry.value.translationOffset,
          ),
        },
    ],
  };
}

final class _JointRestCorrection {
  _JointRestCorrection({
    required this.sourceRest,
    required this.targetRest,
    required this.qLeft,
    required this.qRight,
    required this.rotationMatrix,
    required this.translationOffset,
    required this.rotationDiffers,
  });

  final _Trs sourceRest;
  final _Trs targetRest;

  /// Left quaternion multiplier applied to rotation tracks and the rotation
  /// matrix applied to translation tracks.
  final List<double> qLeft;

  /// Right quaternion multiplier applied to rotation tracks (identity for
  /// local-rest-delta corrections).
  final List<double> qRight;
  final List<double> rotationMatrix;
  final List<double> translationOffset;
  final bool rotationDiffers;
}

_RestCorrection? _evaluateCompatibility({
  required _SourceView view,
  required NormalizedSkeleton target,
  required List<_JointMapping> mappings,
  required List<Diagnostic> diagnostics,
}) {
  final definition = target.definition;
  final localPerJoint = <int, _JointRestCorrection>{};
  var needsCorrection = false;
  var maxRotationDegrees = 0.0;
  var maxTranslation = 0.0;
  var mappedCount = 0;

  // Candidate world-frame alignment: source and target rest worlds share world
  // rest positions and differ only by local frame orientations (for example an
  // FBX bone-local rest skeleton mapped onto world-aligned glTF nodes). Every
  // mapped joint's parent/joint rest alignment must be a pure rotation.
  var frameAligned = true;
  final frameAlignment = <int, ({List<double> qLeft, List<double> qRight})>{};

  int? nearestMappedSourceAncestor(int sourceIndex) {
    var cursor = view.parentIndex[sourceIndex];
    while (cursor >= 0) {
      if (mappings[cursor].targetIndex != null) return cursor;
      cursor = view.parentIndex[cursor];
    }
    return null;
  }

  final identity = _identityMatrix4();
  for (var i = 0; i < view.joints.length; i++) {
    final mapping = mappings[i];
    final targetIndex = mapping.targetIndex;
    if (targetIndex == null) continue;
    mappedCount++;
    final targetJoint = definition[targetIndex];
    final sourceRest = view.restRuntime[i];
    final targetRest = _Trs(
      translation: targetJoint.restTranslation,
      rotation: targetJoint.restRotation,
      scale: targetJoint.restScale,
    );

    final rotationDelta = _rotationDegreesBetween(
      sourceRest.rotation,
      targetRest.rotation,
    );
    final translationDelta = _distance3(
      sourceRest.translation,
      targetRest.translation,
    );
    final scaleDelta = _maxAbsDelta(sourceRest.scale, targetRest.scale);

    if (scaleDelta > _restMatchScaleTolerance) {
      diagnostics.add(
        Diagnostic(
          stage: _stage,
          code: 'normalize.requires_retargeting',
          severity: DiagnosticSeverity.error,
          message:
              'Rest scale mismatch for target "${targetJoint.id}" at '
              'targetPath "${targetJoint.path}": sourcePath '
              '"${view.joints[i].path}" scale differs by '
              '${scaleDelta.toStringAsExponential(3)}. '
              'classification=requiresRetargeting; P0 rejects retargeting '
              'until SL-036/037.',
          resourceId: view.source.name,
          nodeId: targetJoint.id,
          fieldPath: 'joints[$i].restScale',
          remediation:
              'Use a rig with matching rest scale or retarget in SL-037; P0 rejects '
              'retargeting until SL-036/037. explicitMapping (required override) '
              'cannot change bone scale.',
        ),
      );
    }

    // Bone length comparison for mapped parent-child pairs.
    final sourceParent = nearestMappedSourceAncestor(i);
    if (sourceParent != null) {
      final targetParent = _nearestTargetAncestorInMapped(
        definition,
        targetIndex,
        mappings,
      );
      if (targetParent != null) {
        final sourceLength = _distance3(
          _translationOf(view.restWorld[i]),
          _translationOf(view.restWorld[sourceParent]),
        );
        final targetLength = _distance3(
          _translationOf(definition.restWorldMatrices[targetIndex]),
          _translationOf(definition.restWorldMatrices[targetParent]),
        );
        final allowed = math.max(
          _boneLengthToleranceMetres,
          _boneLengthRelativeTolerance * math.max(sourceLength, targetLength),
        );
        if ((sourceLength - targetLength).abs() > allowed) {
          diagnostics.add(
            Diagnostic(
              stage: _stage,
              code: 'normalize.requires_retargeting',
              severity: DiagnosticSeverity.error,
              message:
                  'Bone length mismatch for target "${targetJoint.id}" at '
                  'targetPath "${targetJoint.path}": sourcePath '
                  '"${view.joints[i].path}" length '
                  '${sourceLength.toStringAsFixed(4)} m versus target '
                  '${targetLength.toStringAsFixed(4)} m '
                  '(delta ${(sourceLength - targetLength).abs().toStringAsFixed(4)}'
                  ' m). classification=requiresRetargeting; P0 rejects '
                  'retargeting until SL-036/037.',
              resourceId: view.source.name,
              nodeId: targetJoint.id,
              fieldPath: 'joints[$i].restTranslation',
              remediation:
                  'Use a rig with matching proportions or retarget in SL-037; P0 rejects '
                  'retargeting until SL-036/037. Provide explicitMapping (required '
                  'override) only to fix correspondence, not proportions.',
            ),
          );
        }
      }
    }

    if (frameAligned) {
      final sourceParentWorld = view.parentIndex[i] >= 0
          ? view.restWorld[view.parentIndex[i]]
          : identity;
      final targetParentIndex = targetJoint.parent;
      final targetParentWorld = targetParentIndex >= 0
          ? definition.restWorldMatrices[targetParentIndex]
          : identity;
      final inverseSourceJoint = _tryInvert4(view.restWorld[i]);
      final inverseSourceParent = _tryInvert4(sourceParentWorld);
      if (inverseSourceJoint == null ||
          inverseSourceParent == null ||
          !_isUniformScale(sourceRest.scale) ||
          !_isUniformScale(targetRest.scale)) {
        frameAligned = false;
      } else {
        final jointAlignment = multiplyMatrix4(
          inverseSourceJoint,
          definition.restWorldMatrices[targetIndex],
        );
        final parentAlignment = multiplyMatrix4(
          inverseSourceParent,
          targetParentWorld,
        );
        if (!_isPureRotationMatrix(jointAlignment) ||
            !_isPureRotationMatrix(parentAlignment)) {
          frameAligned = false;
        } else {
          final qParent = quatNormalize(matrix4ToQuat(parentAlignment));
          final qJoint = quatNormalize(matrix4ToQuat(jointAlignment));
          frameAlignment[targetIndex] = (
            qLeft: quatNormalize(quatConjugate(qParent)),
            qRight: qJoint,
          );
        }
      }
    }

    final needsRotation = rotationDelta > _restMatchRotationToleranceRadians;
    final needsTranslation = translationDelta > _restMatchTranslationTolerance;
    if (needsRotation || needsTranslation) {
      needsCorrection = true;
      final qCorrection = quatNormalize(
        quatMultiply(
          targetRest.rotation,
          quatConjugate(quatNormalize(sourceRest.rotation)),
        ),
      );
      // Root translations are already in the runtime world basis. A change
      // in hip rest orientation must not rotate travel into the vertical axis.
      final rotationMatrix = targetJoint.parent < 0
          ? _identityMatrix4()
          : quatToMatrix4(qCorrection);
      final rotatedSourceRest = _applyLinear4(
        rotationMatrix,
        sourceRest.translation,
      );
      final offset = <double>[
        targetRest.translation[0] - rotatedSourceRest[0],
        targetRest.translation[1] - rotatedSourceRest[1],
        targetRest.translation[2] - rotatedSourceRest[2],
      ];
      maxRotationDegrees = math.max(maxRotationDegrees, rotationDelta);
      maxTranslation = math.max(maxTranslation, translationDelta);
      localPerJoint[targetIndex] = _JointRestCorrection(
        sourceRest: sourceRest,
        targetRest: targetRest,
        qLeft: qCorrection,
        qRight: const <double>[0, 0, 0, 1],
        rotationMatrix: rotationMatrix,
        translationOffset: offset,
        rotationDiffers: needsRotation,
      );
    }
  }

  if (diagnostics.any((d) => d.severity == DiagnosticSeverity.error)) {
    return null;
  }
  if (!needsCorrection) return null;

  if (frameAligned && frameAlignment.length == mappedCount) {
    final framePerJoint = <int, _JointRestCorrection>{};
    const identityQuat = <double>[0, 0, 0, 1];
    for (var i = 0; i < view.joints.length; i++) {
      final mapping = mappings[i];
      final targetIndex = mapping.targetIndex;
      if (targetIndex == null) continue;
      final targetJoint = definition[targetIndex];
      final sourceRest = view.restRuntime[i];
      final targetRest = _Trs(
        translation: targetJoint.restTranslation,
        rotation: targetJoint.restRotation,
        scale: targetJoint.restScale,
      );
      final alignment = frameAlignment[targetIndex]!;
      final rotationDiffers =
          _rotationDegreesBetween(sourceRest.rotation, targetRest.rotation) >
              _restMatchRotationToleranceRadians ||
          _rotationDegreesBetween(alignment.qLeft, identityQuat) > 1e-6 ||
          _rotationDegreesBetween(alignment.qRight, identityQuat) > 1e-6;
      framePerJoint[targetIndex] = _JointRestCorrection(
        sourceRest: sourceRest,
        targetRest: targetRest,
        qLeft: alignment.qLeft,
        qRight: alignment.qRight,
        rotationMatrix: quatToMatrix4(alignment.qLeft),
        translationOffset: const <double>[0, 0, 0],
        rotationDiffers: rotationDiffers,
      );
    }
    return _RestCorrection(
      jointCount: framePerJoint.length,
      maxRotationDegrees: maxRotationDegrees,
      maxTranslationDeltaMetres: maxTranslation,
      perJoint: framePerJoint,
      frameAligned: true,
    );
  }

  return _RestCorrection(
    jointCount: localPerJoint.length,
    maxRotationDegrees: maxRotationDegrees,
    maxTranslationDeltaMetres: maxTranslation,
    perJoint: localPerJoint,
    frameAligned: false,
  );
}

int? _nearestTargetAncestorInMapped(
  SkeletonDefinition definition,
  int targetIndex,
  List<_JointMapping> mappings,
) {
  final mapped = <int>{
    for (final mapping in mappings)
      if (mapping.targetIndex != null) mapping.targetIndex!,
  };
  var cursor = definition[targetIndex].parent;
  while (cursor >= 0) {
    if (mapped.contains(cursor)) return cursor;
    cursor = definition[cursor].parent;
  }
  return null;
}

List<double> _translationOf(List<double> matrix) => <double>[
  matrix[12],
  matrix[13],
  matrix[14],
];

List<double> _identityMatrix4() => const <double>[
  1, 0, 0, 0, //
  0, 1, 0, 0, //
  0, 0, 1, 0, //
  0, 0, 0, 1, //
];

// FBX matrices and GLB TRS values round to float32 at every joint. A
// single rounded finger must not force local rest deltas for the entire
// skeleton (which would rotate the root trajectory into the bone frame).
// Stay an order of magnitude inside the rest matching tolerances.
const _frameRoundoff = 1e-5;

bool _isUniformScale(List<double> scale) {
  if (scale.length != 3) return false;
  for (final value in scale) {
    if (!value.isFinite) return false;
  }
  return (scale[0] - scale[1]).abs() <= _frameRoundoff &&
      (scale[0] - scale[2]).abs() <= _frameRoundoff;
}

bool _isPureRotationMatrix(List<double> m) {
  if (m.length != 16) return false;
  for (final value in m) {
    if (!value.isFinite) return false;
  }
  if (m[3].abs() > _frameRoundoff ||
      m[7].abs() > _frameRoundoff ||
      m[11].abs() > _frameRoundoff ||
      (m[15] - 1).abs() > _frameRoundoff) {
    return false;
  }
  final tx = m[12].abs();
  final ty = m[13].abs();
  final tz = m[14].abs();
  if (tx > _frameRoundoff || ty > _frameRoundoff || tz > _frameRoundoff) {
    return false;
  }
  final columns = <List<double>>[
    <double>[m[0], m[1], m[2]],
    <double>[m[4], m[5], m[6]],
    <double>[m[8], m[9], m[10]],
  ];
  for (final column in columns) {
    final norm = math.sqrt(
      column[0] * column[0] + column[1] * column[1] + column[2] * column[2],
    );
    if ((norm - 1).abs() > _frameRoundoff) return false;
  }
  for (var a = 0; a < 3; a++) {
    for (var b = a + 1; b < 3; b++) {
      final dot =
          columns[a][0] * columns[b][0] +
          columns[a][1] * columns[b][1] +
          columns[a][2] * columns[b][2];
      if (dot.abs() > _frameRoundoff) return false;
    }
  }
  final det =
      columns[0][0] *
          (columns[1][1] * columns[2][2] - columns[1][2] * columns[2][1]) -
      columns[1][0] *
          (columns[0][1] * columns[2][2] - columns[0][2] * columns[2][1]) +
      columns[2][0] *
          (columns[0][1] * columns[1][2] - columns[0][2] * columns[1][1]);
  return det > 0;
}

// ---------------------------------------------------------------------------
// Take structure validation, track/event conversion
// ---------------------------------------------------------------------------

void _validateTakeStructure(
  SourceTake take,
  _SourceView view,
  List<Diagnostic> diagnostics,
) {
  void error(String code, String message, {String? nodeId, String? fieldPath}) {
    diagnostics.add(
      Diagnostic(
        stage: _stage,
        code: code,
        severity: DiagnosticSeverity.error,
        message: '$message classification=invalid.',
        resourceId: take.id,
        nodeId: nodeId,
        fieldPath: fieldPath,
        remediation: 'Fix the source take data before normalization.',
      ),
    );
  }

  if (!take.duration.isFinite || take.duration < 0) {
    error(
      'normalize.invalid_take',
      'Take "${take.id}" duration must be finite and non-negative, got '
          '${take.duration}.',
      fieldPath: 'duration',
    );
  }
  if (!take.sourceFps.isFinite || take.sourceFps < 0) {
    error(
      'normalize.invalid_take',
      'Take "${take.id}" sourceFps must be finite and non-negative, got '
          '${take.sourceFps}.',
      fieldPath: 'sourceFps',
    );
  }
  if (take.frameCount < 0) {
    error(
      'normalize.invalid_take',
      'Take "${take.id}" frameCount must be non-negative, got '
          '${take.frameCount}.',
      fieldPath: 'frameCount',
    );
  }

  final seenChannels = <String>{};
  for (var t = 0; t < take.tracks.length; t++) {
    final track = take.tracks[t];
    final sourceIndex = view.idIndex[track.jointId];
    if (sourceIndex == null) {
      error(
        'normalize.unknown_source_joint',
        'Track $t references unknown source joint id "${track.jointId}".',
        nodeId: track.jointId,
        fieldPath: 'tracks[$t].jointId',
      );
      continue;
    }
    final channelKey = '${track.jointId}:${track.channel.index}';
    if (!seenChannels.add(channelKey)) {
      error(
        'normalize.duplicate_track',
        'Duplicate track for source joint "${track.jointId}" channel '
            '${track.channel.name} at tracks[$t].',
        nodeId: track.jointId,
        fieldPath: 'tracks[$t]',
      );
    }
    final comp = track.channel == MotionChannel.rotation ? 4 : 3;
    final keys = track.times.length;
    if (keys == 0) {
      error(
        'normalize.invalid_track',
        'Track $t for sourcePath "${view.joints[sourceIndex].path}" has no '
            'keys.',
        nodeId: track.jointId,
        fieldPath: 'tracks[$t].times',
      );
      continue;
    }
    var previous = double.negativeInfinity;
    for (var k = 0; k < keys; k++) {
      final time = track.times[k];
      if (!time.isFinite || time < 0) {
        error(
          'normalize.invalid_track',
          'Track $t key $k time $time must be finite and non-negative.',
          nodeId: track.jointId,
          fieldPath: 'tracks[$t].times[$k]',
        );
        break;
      }
      if (time <= previous) {
        error(
          'normalize.invalid_track',
          'Track $t key times must be strictly increasing: '
              '${track.times[k - 1]} then $time.',
          nodeId: track.jointId,
          fieldPath: 'tracks[$t].times[$k]',
        );
        break;
      }
      previous = time;
    }
    if (track.interpolation == MotionInterpolation.constant && keys != 1) {
      error(
        'normalize.invalid_track',
        'Constant track $t must have exactly one key, found $keys.',
        nodeId: track.jointId,
        fieldPath: 'tracks[$t].interpolation',
      );
    }
    if (take.duration == 0 && keys != 1) {
      error(
        'normalize.invalid_track',
        'Zero-duration take allows only single-key tracks; track $t has '
            '$keys keys.',
        nodeId: track.jointId,
        fieldPath: 'tracks[$t].times',
      );
    }
    final stride = track.interpolation == MotionInterpolation.cubicSpline
        ? comp * 3
        : comp;
    if (track.values.length != keys * stride) {
      error(
        'normalize.invalid_track',
        'Track $t expects ${keys * stride} value(s) ($keys key(s) × stride '
            '$stride) but has ${track.values.length}.',
        nodeId: track.jointId,
        fieldPath: 'tracks[$t].values',
      );
      continue;
    }
    for (var v = 0; v < track.values.length; v++) {
      if (!track.values[v].isFinite) {
        error(
          'normalize.invalid_track',
          'Track $t value at index $v is not finite (${track.values[v]}).',
          nodeId: track.jointId,
          fieldPath: 'tracks[$t].values[$v]',
        );
        break;
      }
    }
    if (track.channel == MotionChannel.rotation) {
      for (var k = 0; k < keys; k++) {
        final offset = track.interpolation == MotionInterpolation.cubicSpline
            ? k * 12 + 4
            : k * 4;
        final norm = math.sqrt(
          track.values[offset] * track.values[offset] +
              track.values[offset + 1] * track.values[offset + 1] +
              track.values[offset + 2] * track.values[offset + 2] +
              track.values[offset + 3] * track.values[offset + 3],
        );
        if (!norm.isFinite || norm <= 1e-9) {
          error(
            'normalize.invalid_track',
            'Rotation track $t key $k has a zero-length quaternion.',
            nodeId: track.jointId,
            fieldPath: 'tracks[$t].values[$offset]',
          );
          break;
        }
        if ((norm - 1).abs() > 1e-3) {
          error(
            'normalize.invalid_track',
            'Rotation track $t key $k quaternion norm is '
                '${norm.toStringAsFixed(6)}; expected unit length.',
            nodeId: track.jointId,
            fieldPath: 'tracks[$t].values[$offset]',
          );
          break;
        }
      }
    }
  }

  for (var e = 0; e < take.events.length; e++) {
    final event = take.events[e];
    if (event.id.isEmpty) {
      error(
        'normalize.invalid_event',
        'Event at index $e has an empty id.',
        fieldPath: 'events[$e].id',
      );
    }
    if (!event.time.isFinite || event.time < 0) {
      error(
        'normalize.invalid_event',
        'Event "${event.id}" time must be finite and non-negative, got '
            '${event.time}.',
        nodeId: event.id,
        fieldPath: 'events[$e].time',
      );
    }
    final jointId = event.jointId;
    if (jointId != null && !view.idIndex.containsKey(jointId)) {
      error(
        'normalize.invalid_event',
        'Event "${event.id}" references unknown source joint "$jointId".',
        nodeId: event.id,
        fieldPath: 'events[$e].jointId',
      );
    }
  }
}

List<MotionTrack> _convertTracks({
  required SourceTake take,
  required _SourceView view,
  required _BasisTransform b,
  required NormalizedSkeleton target,
  required List<_JointMapping> mappings,
  required _RestCorrection? restCorrections,
  required List<Diagnostic> diagnostics,
}) {
  final converted = <MotionTrack>[];
  for (var t = 0; t < take.tracks.length; t++) {
    final track = take.tracks[t];
    final sourceIndex = view.idIndex[track.jointId]!;
    final mapping = mappings[sourceIndex];
    final targetIndex = mapping.targetIndex!;
    final targetJoint = target.definition[targetIndex];
    final root = view.parentIndex[sourceIndex] < 0;
    final cubic = track.interpolation == MotionInterpolation.cubicSpline;
    final keys = track.times.length;
    final comp = track.channel == MotionChannel.rotation ? 4 : 3;
    final stride = cubic ? comp * 3 : comp;
    final values = Float64List(keys * stride);
    final correction = restCorrections?.perJoint[targetIndex];

    if (track.channel == MotionChannel.rotation) {
      for (var k = 0; k < keys; k++) {
        final base = k * stride;
        final segments = cubic ? 3 : 1;
        for (var segment = 0; segment < segments; segment++) {
          final offset = base + segment * comp;
          final raw = <double>[
            track.values[offset],
            track.values[offset + 1],
            track.values[offset + 2],
            track.values[offset + 3],
          ];
          var mapped = b.convertRotationLinear(raw, root: root);
          final isValue = !cubic || segment == 1;
          if (correction != null) {
            mapped = quatMultiply(correction.qLeft, mapped);
            mapped = quatMultiply(mapped, correction.qRight);
          }
          if (isValue) {
            final norm = math.sqrt(
              mapped[0] * mapped[0] +
                  mapped[1] * mapped[1] +
                  mapped[2] * mapped[2] +
                  mapped[3] * mapped[3],
            );
            if (norm <= 1e-12) {
              diagnostics.add(
                Diagnostic(
                  stage: _stage,
                  code: 'normalize.invalid_track',
                  severity: DiagnosticSeverity.error,
                  message:
                      'Track $t key $k produced a zero-length quaternion. '
                      'classification=invalid.',
                  resourceId: take.id,
                  nodeId: track.jointId,
                ),
              );
            } else {
              for (var c = 0; c < 4; c++) {
                mapped[c] /= norm;
              }
            }
          }
          for (var c = 0; c < 4; c++) {
            values[offset + c] = mapped[c];
          }
        }
      }
      _normalizeQuaternionSigns(values, keys, cubic);
    } else if (track.channel == MotionChannel.translation) {
      for (var k = 0; k < keys; k++) {
        final base = k * stride;
        final segments = cubic ? 3 : 1;
        for (var segment = 0; segment < segments; segment++) {
          final offset = base + segment * comp;
          final raw = <double>[
            track.values[offset],
            track.values[offset + 1],
            track.values[offset + 2],
          ];
          var mapped = b.convertTranslationLinear(raw, root: root);
          if (correction != null) {
            final rotated = _applyLinear4(correction.rotationMatrix, mapped);
            final isValue = !cubic || segment == 1;
            mapped = <double>[
              rotated[0] + (isValue ? correction.translationOffset[0] : 0),
              rotated[1] + (isValue ? correction.translationOffset[1] : 0),
              rotated[2] + (isValue ? correction.translationOffset[2] : 0),
            ];
          }
          for (var c = 0; c < 3; c++) {
            values[offset + c] = mapped[c];
          }
        }
      }
    } else {
      // Scale.
      var scaleCorrectionRejected = false;
      if (correction != null && correction.rotationDiffers) {
        final sourceRestScale = view.restRaw[sourceIndex].scale;
        for (var k = 0; k < keys; k++) {
          final base = k * stride;
          final valueOffset = cubic ? base + 4 : base;
          for (var c = 0; c < 3; c++) {
            final delta = (track.values[valueOffset + c] - sourceRestScale[c])
                .abs();
            if (delta > _restMatchScaleTolerance) {
              diagnostics.add(
                Diagnostic(
                  stage: _stage,
                  code: 'normalize.requires_retargeting',
                  severity: DiagnosticSeverity.error,
                  message:
                      'Animated scale on sourcePath '
                      '"${view.joints[sourceIndex].path}" cannot be rest-'
                      'corrected onto target "${targetJoint.id}" at targetPath '
                      '"${targetJoint.path}" because rest rotations differ. '
                      'classification=requiresRetargeting; P0 rejects '
                      'retargeting until SL-036/037.',
                  resourceId: take.id,
                  nodeId: track.jointId,
                  fieldPath: 'tracks[$t].values[$valueOffset]',
                  remediation:
                      'Use a take without animated scale or provide an authored '
                      'explicitMapping override for a matching rest rig '
                      '(required override); P0 rejects retargeting until '
                      'SL-036/037.',
                ),
              );
              scaleCorrectionRejected = true;
              break;
            }
          }
          if (scaleCorrectionRejected) break;
        }
      }
      for (var k = 0; k < keys; k++) {
        final base = k * stride;
        final segments = cubic ? 3 : 1;
        for (var segment = 0; segment < segments; segment++) {
          final offset = base + segment * comp;
          final raw = <double>[
            track.values[offset],
            track.values[offset + 1],
            track.values[offset + 2],
          ];
          final isValue = !cubic || segment == 1;
          final mapped = b.convertScaleLinear(raw);
          if (correction != null && correction.rotationDiffers) {
            for (var c = 0; c < 3; c++) {
              values[offset + c] = isValue
                  ? correction.targetRest.scale[c]
                  : 0.0;
            }
          } else {
            for (var c = 0; c < 3; c++) {
              values[offset + c] = mapped[c];
            }
          }
        }
      }
    }

    converted.add(
      MotionTrack(
        jointIndex: targetIndex,
        channel: track.channel,
        interpolation: track.interpolation,
        times: Float64List.fromList(track.times),
        values: values,
      ),
    );
  }
  converted.sort((a, b) {
    final jointCompare = a.jointIndex.compareTo(b.jointIndex);
    return jointCompare != 0
        ? jointCompare
        : a.channel.index.compareTo(b.channel.index);
  });
  return List<MotionTrack>.unmodifiable(converted);
}

List<MotionMarker> _convertEvents({
  required SourceTake take,
  required List<_JointMapping> mappings,
  required _SourceView view,
  required NormalizedSkeleton target,
  required List<Diagnostic> diagnostics,
}) {
  final markers = <MotionMarker>[];
  for (var e = 0; e < take.events.length; e++) {
    final event = take.events[e];
    String? bone;
    final jointId = event.jointId;
    if (jointId != null) {
      final sourceIndex = view.idIndex[jointId]!;
      final mapping = mappings[sourceIndex];
      final targetIndex = mapping.targetIndex;
      if (targetIndex == null) {
        diagnostics.add(
          Diagnostic(
            stage: _stage,
            code: 'normalize.unmapped_animated_joint',
            severity: DiagnosticSeverity.error,
            message:
                'Event "${event.id}" references unmapped joint sourcePath '
                '"${view.joints[sourceIndex].path}" with no targetPath in the '
                'normalized skeleton. classification=requiresRetargeting.',
            resourceId: take.id,
            nodeId: jointId,
            fieldPath: 'events[$e].jointId',
            remediation:
                'Map the event joint with explicitMapping or remove it '
                '(required override); partial playback is not allowed.',
          ),
        );
        continue;
      }
      bone = target.definition[targetIndex].id;
    }
    final metadata = <String, Object?>{
      ...event.metadata,
      'provenance': 'sourceEvent',
      'sourceEventId': event.id,
      'sourceJointId': ?jointId,
    };
    final side = event.metadata['side'];
    markers.add(
      MotionMarker(
        id: event.id,
        time: event.time,
        bone: bone,
        side: side is String ? side : null,
        confidence: 1.0,
        metadata: Map<String, Object?>.unmodifiable(metadata),
      ),
    );
  }
  markers.sort((a, b) {
    final timeCompare = a.time.compareTo(b.time);
    return timeCompare != 0 ? timeCompare : a.id.compareTo(b.id);
  });
  return List<MotionMarker>.unmodifiable(markers);
}

void _normalizeQuaternionSigns(Float64List values, int keys, bool cubic) {
  if (keys == 0) return;
  final stride = cubic ? 12 : 4;
  final valueOffset = cubic ? 4 : 0;

  bool firstNeedsFlip(int key) {
    final offset = key * stride + valueOffset;
    final w = values[offset + 3];
    if (w < 0) return true;
    if (w > 0) return false;
    for (var c = 0; c < 3; c++) {
      final value = values[offset + c];
      if (value > 0) return false;
      if (value < 0) return true;
    }
    return false;
  }

  void negateKey(int key) {
    final base = key * stride;
    for (var i = 0; i < stride; i++) {
      values[base + i] = -values[base + i];
    }
  }

  if (firstNeedsFlip(0)) negateKey(0);
  for (var k = 1; k < keys; k++) {
    final prev = (k - 1) * stride + valueOffset;
    final current = k * stride + valueOffset;
    var dot = 0.0;
    for (var c = 0; c < 4; c++) {
      dot += values[prev + c] * values[current + c];
    }
    if (dot < 0) negateKey(k);
  }
}

// ---------------------------------------------------------------------------
// Small numeric helpers
// ---------------------------------------------------------------------------

double _distance3(List<double> a, List<double> b) {
  final dx = a[0] - b[0];
  final dy = a[1] - b[1];
  final dz = a[2] - b[2];
  return math.sqrt(dx * dx + dy * dy + dz * dz);
}

double _maxAbsDelta(List<double> a, List<double> b) {
  var maxDelta = 0.0;
  for (var i = 0; i < a.length; i++) {
    maxDelta = math.max(maxDelta, (a[i] - b[i]).abs());
  }
  return maxDelta;
}

double _rotationDegreesBetween(List<double> a, List<double> b) {
  final na = quatNormalize(a);
  final nb = quatNormalize(b);
  final dot = na[0] * nb[0] + na[1] * nb[1] + na[2] * nb[2] + na[3] * nb[3];
  final clamped = dot.abs() > 1 ? 1.0 : dot.abs();
  return 2.0 * math.acos(clamped) * 180.0 / math.pi;
}
