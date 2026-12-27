import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../core/diagnostics.dart';

const String _buildStage = 'skeleton';
const String _resolveStage = 'skeleton.resolve';
const String _jsonStage = 'skeleton.json';
const String _compatibilityStage = 'skeleton.compatibility';
const String _transformStage = 'skeleton.transform';

const int _schemaVersion = 1;
const double _quaternionUnitTolerance = 1e-4;
// Inputs already this close to unit length are preserved verbatim so repeated
// JSON round-trips do not drift by 1 ulp through re-normalization.
const double _quaternionPreserveTolerance = 1e-12;
const double _affineTolerance = 1e-6;
const double _shearTolerance = 1e-5;
const double _singularScaleTolerance = 1e-12;
const double _singularRelativeTolerance = 1e-12;

/// One immutable joint in canonical runtime order.
///
/// [parent] is the runtime index of the parent, or `-1` for a root joint.
/// [children] holds direct child runtime indices. All list fields are
/// unmodifiable.
final class SkeletonJoint {
  const SkeletonJoint({
    required this.index,
    required this.id,
    required this.name,
    required this.path,
    required this.parent,
    required this.children,
    required this.restTranslation,
    required this.restRotation,
    required this.restScale,
    required this.tags,
  });

  final int index;
  final String id;
  final String name;
  final String path;
  final int parent;
  final List<int> children;

  /// Local rest translation `[x, y, z]` in canonical metres.
  final List<double> restTranslation;

  /// Local rest rotation `[x, y, z, w]`, unit length with a canonical sign
  /// (`w >= 0`; ties broken by the first non-zero component being positive).
  ///
  /// Inputs already within 1e-12 of unit norm are preserved verbatim (after
  /// canonical sign and `-0.0` cleanup) so `toJson`/`fromJson` round-trips are
  /// idempotent; inputs within 1e-4 of unit but outside 1e-12 are normalized
  /// once on build.
  final List<double> restRotation;

  /// Local rest scale `[x, y, z]`.
  final List<double> restScale;
  final List<String> tags;
}

/// Input description of one joint before validation and canonical ordering.
final class SkeletonJointInput {
  const SkeletonJointInput({
    required this.id,
    required this.name,
    required this.path,
    this.parentId,
    required this.restTranslation,
    required this.restRotation,
    required this.restScale,
    this.tags = const <String>[],
  });

  final String id;
  final String name;
  final String path;
  final String? parentId;
  final List<double> restTranslation;
  final List<double> restRotation;
  final List<double> restScale;
  final List<String> tags;
}

/// Input description of one skin palette (`inverseBindMatrices` are 16 values
/// each, column-major).
final class SkinPaletteInput {
  const SkinPaletteInput({
    this.name = '',
    required this.jointIds,
    required this.inverseBindMatrices,
  });

  final String name;
  final List<String> jointIds;
  final List<List<double>> inverseBindMatrices;
}

/// Validated skin palette. Entry order is preserved exactly because it is the
/// skin joint index order used by mesh weights. [jointIndices] are runtime
/// indices; [inverseBindMatrices] are 16-value column-major matrices aligned
/// with [jointIndices].
final class SkinPalette {
  const SkinPalette({
    required this.name,
    required this.jointIndices,
    required this.inverseBindMatrices,
  });

  final String name;
  final List<int> jointIndices;
  final List<List<double>> inverseBindMatrices;
}

/// Result of resolving required joint paths against scene node paths.
///
/// Available paths that the skeleton does not require are reported in
/// [unrelatedPaths] instead of being treated as errors. Required joints whose
/// path is absent are reported in [missingJoints].
final class SkeletonPathMapping {
  const SkeletonPathMapping({
    required this.jointPaths,
    required this.unrelatedPaths,
    required this.missingJoints,
  });

  /// Runtime joint index to the resolved scene node path.
  final Map<int, String> jointPaths;

  /// Sorted scene paths that are not required by this skeleton.
  final List<String> unrelatedPaths;

  /// Runtime indices of required joints with no matching scene path.
  final List<int> missingJoints;

  bool get isComplete => missingJoints.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'jointPaths': <String, String>{
      for (final entry in jointPaths.entries) '${entry.key}': entry.value,
    },
    'unrelatedPaths': List<String>.of(unrelatedPaths),
    'missingJoints': List<int>.of(missingJoints),
  };
}

/// Result of comparing two skeletons for direct-binding compatibility.
final class SkeletonCompatibility {
  const SkeletonCompatibility({
    required this.compatible,
    required this.leftFingerprint,
    required this.rightFingerprint,
    required this.diagnostics,
    required this.maxRestTranslationDelta,
    required this.maxRestRotationDegrees,
    required this.maxRestScaleDelta,
  });

  /// True when fingerprints are equal, or when topology/ordered ids/parents
  /// match and every rest delta is within the float32 precision budgets on
  /// [SkeletonDefinition]; compatible reports always have empty [diagnostics].
  final bool compatible;
  final String leftFingerprint;
  final String rightFingerprint;
  final List<Diagnostic> diagnostics;

  /// Largest Euclidean rest translation difference in metres across joints
  /// with matching runtime indices.
  final double maxRestTranslationDelta;

  /// Largest shortest-arc rest rotation difference in degrees across joints
  /// with matching runtime indices.
  final double maxRestRotationDegrees;
  final double maxRestScaleDelta;

  /// True when [compatible] is false; direct binding should be replaced by
  /// retargeting to the target skeleton.
  bool get requiresRetargeting => !compatible;

  Map<String, Object?> toJson() => <String, Object?>{
    'compatible': compatible,
    'leftFingerprint': leftFingerprint,
    'rightFingerprint': rightFingerprint,
    'diagnostics': <Object?>[
      for (final diagnostic in diagnostics) diagnostic.toJson(),
    ],
    'maxRestTranslationDelta': maxRestTranslationDelta,
    'maxRestRotationDegrees': maxRestRotationDegrees,
    'maxRestScaleDelta': maxRestScaleDelta,
  };
}

/// Immutable rig definition with deterministic canonical joint order.
///
/// Joints are stored parent-first in a canonical order derived from full paths
/// (roots and siblings sorted by path), independent of input order. Display
/// names may repeat; look up ambiguous names with [resolveName], which fails
/// instead of selecting the first match, or resolve explicitly by path/index.
final class SkeletonDefinition {
  SkeletonDefinition._({
    required this.fingerprint,
    required this.joints,
    required this.roots,
    required this.skinPalettes,
    required this.sourceToRuntime,
    required Map<String, int> idIndex,
    required Map<String, int> pathIndex,
    required Map<String, List<int>> nameIndex,
    required this.restWorldMatrices,
  }) : _idIndex = idIndex,
       _pathIndex = pathIndex,
       _nameIndex = nameIndex;

  /// Version of the fingerprint payload. Bump when canonical inputs change.
  static const int fingerprintVersion = 1;

  /// Canonical runtime units and basis baked into every fingerprint.
  static const String canonicalUnits =
      'metres,radians,right-handed,+Y-up,-Z-forward';

  /// Direct-binding rest translation tolerance (0.1 mm / contract budget).
  static const double compatibilityTranslationToleranceMetres = 1e-4;

  /// Direct-binding rest rotation tolerance (0.05 degrees / contract budget).
  static const double compatibilityRotationToleranceDegrees = 0.05;

  /// Direct-binding rest scale tolerance (contract budget).
  static const double compatibilityScaleTolerance = 1e-4;

  final String fingerprint;
  final List<SkeletonJoint> joints;
  final List<int> roots;
  final List<SkinPalette> skinPalettes;

  /// Maps an index in the caller's `joints` input list to its canonical
  /// runtime index.
  final List<int> sourceToRuntime;

  /// Rest-pose world matrices in canonical runtime order, column-major. They
  /// are computed from parent world × local TRS so non-uniform scales compose
  /// as full matrices rather than TRS decomposition.
  final List<List<double>> restWorldMatrices;

  final Map<String, int> _idIndex;
  final Map<String, int> _pathIndex;
  final Map<String, List<int>> _nameIndex;

  /// Validates [joints] and [skinPalettes], then builds the canonical rig.
  ///
  /// Throws [SceneLocomotionException] with structured diagnostics for empty
  /// rigs, duplicate ids/paths, missing parents, cycles, invalid or singular
  /// rest TRS, and invalid, singular, sheared, duplicate or out-of-range skin
  /// palette entries.
  factory SkeletonDefinition.build({
    required List<SkeletonJointInput> joints,
    List<SkinPaletteInput> skinPalettes = const <SkinPaletteInput>[],
  }) {
    final diagnostics = <Diagnostic>[];
    if (joints.isEmpty) {
      diagnostics.add(
        const Diagnostic(
          stage: _buildStage,
          code: 'skeleton.empty',
          severity: DiagnosticSeverity.error,
          message: 'Skeleton must contain at least one joint.',
          fieldPath: 'joints',
          remediation: 'Provide at least one root joint.',
        ),
      );
      throw SceneLocomotionException(
        diagnostics,
        message: 'Invalid skeleton definition.',
      );
    }

    final n = joints.length;
    final normalizedTranslations = List<List<double>?>.filled(n, null);
    final normalizedRotations = List<List<double>?>.filled(n, null);
    final normalizedScales = List<List<double>?>.filled(n, null);

    for (var i = 0; i < n; i++) {
      final joint = joints[i];
      final fieldBase = 'joints[$i]';
      if (joint.id.isEmpty) {
        diagnostics.add(
          Diagnostic(
            stage: _buildStage,
            code: 'skeleton.invalid_id',
            severity: DiagnosticSeverity.error,
            message: 'Joint at $fieldBase has an empty id.',
            fieldPath: '$fieldBase.id',
            remediation: 'Give every joint a non-empty stable id.',
          ),
        );
      }
      if (joint.path.isEmpty) {
        diagnostics.add(
          Diagnostic(
            stage: _buildStage,
            code: 'skeleton.invalid_path',
            severity: DiagnosticSeverity.error,
            message: 'Joint "${joint.id}" has an empty path.',
            nodeId: joint.id.isEmpty ? null : joint.id,
            fieldPath: '$fieldBase.path',
            remediation: 'Give every joint a non-empty full scene path.',
          ),
        );
      }

      final translation = _validateVector(
        joint.restTranslation,
        length: 3,
        fieldPath: '$fieldBase.restTranslation',
        nodeId: joint.id,
        label: 'rest translation',
        diagnostics: diagnostics,
      );
      if (translation != null) {
        normalizedTranslations[i] = translation;
      }

      final scale = _validateScale(
        joint.restScale,
        fieldPath: '$fieldBase.restScale',
        nodeId: joint.id,
        diagnostics: diagnostics,
      );
      if (scale != null) {
        normalizedScales[i] = scale;
      }

      final rotation = _validateRotation(
        joint.restRotation,
        fieldPath: '$fieldBase.restRotation',
        nodeId: joint.id,
        diagnostics: diagnostics,
      );
      if (rotation != null) {
        normalizedRotations[i] = rotation;
      }
    }

    final idToSources = <String, List<int>>{};
    final pathToSource = <String, int>{};
    for (var i = 0; i < n; i++) {
      final joint = joints[i];
      if (joint.id.isNotEmpty) {
        final first = idToSources[joint.id];
        if (first != null) {
          diagnostics.add(
            Diagnostic(
              stage: _buildStage,
              code: 'skeleton.duplicate_id',
              severity: DiagnosticSeverity.error,
              message:
                  'Duplicate joint id "${joint.id}" at joints[$i] '
                  '(first declared at joints[${first.first}]).',
              nodeId: joint.id,
              fieldPath: 'joints[$i].id',
              remediation: 'Joint ids must be unique within a skeleton.',
            ),
          );
          first.add(i);
        } else {
          idToSources[joint.id] = <int>[i];
        }
      }
      if (joint.path.isNotEmpty) {
        final first = pathToSource[joint.path];
        if (first != null) {
          diagnostics.add(
            Diagnostic(
              stage: _buildStage,
              code: 'skeleton.duplicate_path',
              severity: DiagnosticSeverity.error,
              message:
                  'Duplicate joint path "${joint.path}" at joints[$i] '
                  '(first declared at joints[$first]).',
              nodeId: joint.id.isEmpty ? null : joint.id,
              fieldPath: 'joints[$i].path',
              remediation:
                  'Joint paths must be unique; include the parent segment.',
            ),
          );
        } else {
          pathToSource[joint.path] = i;
        }
      }
    }

    // Resolve unambiguous parent references even when unrelated duplicate ids
    // exist, so missing parents and cycles are still reported. A reference to a
    // duplicated id is itself ambiguous and reported as ambiguous_parent.
    final parentOf = List<int?>.filled(n, null);
    for (var i = 0; i < n; i++) {
      final parentId = joints[i].parentId;
      if (parentId == null) continue;
      final parentSources = idToSources[parentId];
      if (parentSources == null) {
        diagnostics.add(
          Diagnostic(
            stage: _buildStage,
            code: 'skeleton.missing_parent',
            severity: DiagnosticSeverity.error,
            message:
                'Joint "${joints[i].id}" references missing parent '
                '"$parentId".',
            nodeId: joints[i].id,
            fieldPath: 'joints[$i].parentId',
            remediation:
                'Reference an existing joint id, or leave parentId null for '
                'a root joint.',
          ),
        );
      } else if (parentSources.length > 1) {
        final locations = parentSources
            .map((source) => 'joints[$source]')
            .join(', ');
        diagnostics.add(
          Diagnostic(
            stage: _buildStage,
            code: 'skeleton.ambiguous_parent',
            severity: DiagnosticSeverity.error,
            message:
                'Joint "${joints[i].id}" references parent id "$parentId" '
                'that is duplicated ($locations).',
            nodeId: joints[i].id,
            fieldPath: 'joints[$i].parentId',
            remediation:
                'Make joint ids unique so the parent reference resolves to '
                'exactly one joint.',
          ),
        );
      } else {
        parentOf[i] = parentSources.single;
      }
    }

    // Cycle detection over unambiguous parent edges; missing/ambiguous edges
    // were already reported and stay null so they cannot hide other cycles.
    final state = List<int>.filled(n, 0);
    for (var start = 0; start < n; start++) {
      if (state[start] != 0) continue;
      final chain = <int>[];
      int? cursor = start;
      while (cursor != null && state[cursor] == 0) {
        state[cursor] = 1;
        chain.add(cursor);
        cursor = parentOf[cursor];
      }
      if (cursor != null && state[cursor] == 1) {
        final cycleStart = chain.indexOf(cursor);
        final cycleSources = chain.sublist(cycleStart);
        final cycleIds = cycleSources.reversed
            .map((source) => joints[source].id)
            .toList(growable: false);
        diagnostics.add(
          Diagnostic(
            stage: _buildStage,
            code: 'skeleton.cycle',
            severity: DiagnosticSeverity.error,
            message:
                'Joint parent cycle detected: '
                '${cycleIds.join(' -> ')} -> ${cycleIds.first}.',
            nodeId: cycleIds.first,
            fieldPath: 'joints[${cycleSources.last}].parentId',
            remediation:
                'Break the cycle by making one joint a root or pointing it '
                'at a joint outside the cycle.',
          ),
        );
      }
      for (final source in chain) {
        state[source] = 2;
      }
    }

    if (diagnostics.isNotEmpty) {
      throw SceneLocomotionException(
        diagnostics,
        message: 'Invalid skeleton definition.',
      );
    }

    // Canonical order: roots and siblings sorted by full path, pre-order DFS.
    final childrenBySource = <int, List<int>>{
      for (var i = 0; i < n; i++) i: <int>[],
    };
    final rootsBySource = <int>[];
    for (var i = 0; i < n; i++) {
      final parent = parentOf[i];
      if (parent == null) {
        rootsBySource.add(i);
      } else {
        childrenBySource[parent]!.add(i);
      }
    }
    int compareByPath(int a, int b) => joints[a].path.compareTo(joints[b].path);
    rootsBySource.sort(compareByPath);
    for (final children in childrenBySource.values) {
      children.sort(compareByPath);
    }

    final order = <int>[];
    final stack = <int>[...rootsBySource.reversed];
    while (stack.isNotEmpty) {
      final current = stack.removeLast();
      order.add(current);
      final children = childrenBySource[current]!;
      for (var k = children.length - 1; k >= 0; k--) {
        stack.add(children[k]);
      }
    }
    if (order.length != n) {
      // Defensive: cycle validation above guarantees every joint is reachable.
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _buildStage,
          code: 'skeleton.cycle',
          severity: DiagnosticSeverity.error,
          message:
              'Skeleton parent graph is not a forest; '
              '${n - order.length} joint(s) are unreachable from a root.',
          fieldPath: 'joints',
          remediation: 'Remove parent cycles so every joint reaches a root.',
        ),
      ], message: 'Invalid skeleton definition.');
    }

    final sourceToRuntime = List<int>.filled(n, 0);
    for (var runtime = 0; runtime < n; runtime++) {
      sourceToRuntime[order[runtime]] = runtime;
    }

    final runtimeJoints = <SkeletonJoint>[];
    final idToRuntime = <String, int>{};
    final pathToRuntime = <String, int>{};
    final nameBuckets = <String, List<int>>{};
    for (var runtime = 0; runtime < n; runtime++) {
      final source = order[runtime];
      final input = joints[source];
      final parentSource = parentOf[source];
      final children = List<int>.unmodifiable(<int>[
        for (final child in childrenBySource[source]!) sourceToRuntime[child],
      ]);
      final joint = SkeletonJoint(
        index: runtime,
        id: input.id,
        name: input.name,
        path: input.path,
        parent: parentSource == null ? -1 : sourceToRuntime[parentSource],
        children: children,
        restTranslation: normalizedTranslations[source]!,
        restRotation: normalizedRotations[source]!,
        restScale: normalizedScales[source]!,
        tags: List<String>.unmodifiable(input.tags),
      );
      runtimeJoints.add(joint);
      idToRuntime[input.id] = runtime;
      pathToRuntime[input.path] = runtime;
      (nameBuckets[input.name] ??= <int>[]).add(runtime);
    }

    final restWorld = <List<double>>[];
    for (final joint in runtimeJoints) {
      final local = _composeLocalMatrix(
        joint.restTranslation,
        joint.restRotation,
        joint.restScale,
      );
      final world = joint.parent < 0
          ? local
          : _multiply4(restWorld[joint.parent], local);
      restWorld.add(List<double>.unmodifiable(world));
    }

    // Skin palettes keep caller entry order; joint ids resolve once here.
    final paletteDiagnostics = <Diagnostic>[];
    final runtimePalettes = <SkinPalette>[];
    for (var p = 0; p < skinPalettes.length; p++) {
      final input = skinPalettes[p];
      final fieldBase = 'skinPalettes[$p]';
      final resourceId = input.name.isEmpty ? fieldBase : input.name;
      var paletteHasError = false;

      if (input.jointIds.isEmpty) {
        paletteHasError = true;
        paletteDiagnostics.add(
          Diagnostic(
            stage: _buildStage,
            code: 'skeleton.invalid_palette',
            severity: DiagnosticSeverity.error,
            message: 'Skin palette "$resourceId" contains no joints.',
            resourceId: resourceId,
            fieldPath: '$fieldBase.jointIds',
            remediation: 'Provide at least one joint id and its inverse bind.',
          ),
        );
      }
      if (input.jointIds.length != input.inverseBindMatrices.length) {
        paletteHasError = true;
        paletteDiagnostics.add(
          Diagnostic(
            stage: _buildStage,
            code: 'skeleton.palette_length_mismatch',
            severity: DiagnosticSeverity.error,
            message:
                'Skin palette "$resourceId" has ${input.jointIds.length} '
                'joint id(s) but ${input.inverseBindMatrices.length} inverse '
                'bind matrix/matrices.',
            resourceId: resourceId,
            fieldPath: '$fieldBase.inverseBindMatrices',
            remediation:
                'Supply exactly one inverse bind matrix per palette joint, in '
                'the same order.',
          ),
        );
      }

      final seenJointIds = <String>{};
      final jointIndices = <int>[];
      for (var j = 0; j < input.jointIds.length; j++) {
        final jointId = input.jointIds[j];
        if (!seenJointIds.add(jointId)) {
          paletteHasError = true;
          paletteDiagnostics.add(
            Diagnostic(
              stage: _buildStage,
              code: 'skeleton.duplicate_palette_joint',
              severity: DiagnosticSeverity.error,
              message:
                  'Skin palette "$resourceId" lists joint "$jointId" more '
                  'than once (entry $j).',
              resourceId: resourceId,
              nodeId: jointId,
              fieldPath: '$fieldBase.jointIds[$j]',
              remediation: 'List each joint at most once per skin palette.',
            ),
          );
        }
        final runtimeIndex = idToRuntime[jointId];
        if (runtimeIndex == null) {
          paletteHasError = true;
          paletteDiagnostics.add(
            Diagnostic(
              stage: _buildStage,
              code: 'skeleton.palette_unknown_joint',
              severity: DiagnosticSeverity.error,
              message:
                  'Skin palette "$resourceId" references unknown joint id '
                  '"$jointId" at entry $j.',
              resourceId: resourceId,
              nodeId: jointId,
              fieldPath: '$fieldBase.jointIds[$j]',
              remediation:
                  'Use a joint id that exists in the skeleton definition.',
            ),
          );
        } else {
          jointIndices.add(runtimeIndex);
        }
      }

      final matrices = <List<double>>[];
      for (var m = 0; m < input.inverseBindMatrices.length; m++) {
        final matrix = input.inverseBindMatrices[m];
        final fieldPath = '$fieldBase.inverseBindMatrices[$m]';
        final matrixDiagnostic = _validateMatrix(
          matrix,
          fieldPath: fieldPath,
          label: 'Inverse bind matrix',
          resourceId: resourceId,
          nodeId: m < input.jointIds.length ? input.jointIds[m] : null,
        );
        if (matrixDiagnostic != null) {
          paletteHasError = true;
          paletteDiagnostics.add(matrixDiagnostic);
        }
        matrices.add(List<double>.unmodifiable(matrix));
      }

      if (!paletteHasError) {
        runtimePalettes.add(
          SkinPalette(
            name: input.name,
            jointIndices: List<int>.unmodifiable(jointIndices),
            inverseBindMatrices: List<List<double>>.unmodifiable(matrices),
          ),
        );
      }
    }

    if (paletteDiagnostics.isNotEmpty) {
      throw SceneLocomotionException(
        paletteDiagnostics,
        message: 'Invalid skin palette definition.',
      );
    }

    final roots = List<int>.unmodifiable(<int>[
      for (final joint in runtimeJoints)
        if (joint.parent < 0) joint.index,
    ]);
    final nameIndex = <String, List<int>>{
      for (final entry in nameBuckets.entries)
        entry.key: List<int>.unmodifiable(entry.value),
    };

    return SkeletonDefinition._(
      fingerprint: _computeFingerprint(runtimeJoints),
      joints: List<SkeletonJoint>.unmodifiable(runtimeJoints),
      roots: roots,
      skinPalettes: List<SkinPalette>.unmodifiable(runtimePalettes),
      sourceToRuntime: List<int>.unmodifiable(sourceToRuntime),
      idIndex: Map<String, int>.unmodifiable(idToRuntime),
      pathIndex: Map<String, int>.unmodifiable(pathToRuntime),
      nameIndex: Map<String, List<int>>.unmodifiable(nameIndex),
      restWorldMatrices: List<List<double>>.unmodifiable(restWorld),
    );
  }

  int get jointCount => joints.length;

  // One lazy, read-only copy of the canonical values shared by every pose
  // on this rig. No per-joint Iterable copies in the sampler's reset path.
  late final _restTranslations = Float64List.fromList([
    for (final joint in joints) ...joint.restTranslation,
  ]);
  late final _restRotations = Float64List.fromList([
    for (final joint in joints) ...joint.restRotation,
  ]);
  late final _restScales = Float64List.fromList([
    for (final joint in joints) ...joint.restScale,
  ]);

  /// Copies local reference transforms in runtime order. The three
  /// destinations require at least 3N, 4N and 3N elements respectively.
  /// The packed reference costs 80 bytes per joint once per skeleton.
  void copyRestInto(
    Float64List translations,
    Float64List rotations,
    Float64List scales,
  ) {
    if (translations.length < 3 * jointCount ||
        rotations.length < 4 * jointCount ||
        scales.length < 3 * jointCount) {
      throw ArgumentError('short rest pose destination');
    }
    translations.setRange(0, 3 * jointCount, _restTranslations);
    rotations.setRange(0, 4 * jointCount, _restRotations);
    scales.setRange(0, 3 * jointCount, _restScales);
  }

  int? indexOfId(String id) => _idIndex[id];

  int? indexOfPath(String path) => _pathIndex[path];

  /// All runtime indices whose display name equals [name], in canonical order.
  List<int> indexesOfName(String name) => _nameIndex[name] ?? const <int>[];

  /// Resolves a unique display name to its runtime joint index.
  ///
  /// Throws [SceneLocomotionException] with `skeleton.unknown_name` when no
  /// joint matches and `skeleton.ambiguous_name` when several joints share the
  /// name. Ambiguous names never fall back to the first match; callers must
  /// disambiguate with [indexOfPath]/[resolveName] or an explicit index.
  int resolveName(String name) {
    final matches = _nameIndex[name] ?? const <int>[];
    if (matches.length == 1) return matches.single;
    if (matches.isEmpty) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _resolveStage,
          code: 'skeleton.unknown_name',
          severity: DiagnosticSeverity.error,
          message: 'No joint has display name "$name".',
          resourceId: fingerprint,
          remediation:
              'Look up joints by stable id or full path instead of display '
              'name.',
        ),
      ], message: 'Unable to resolve joint name "$name".');
    }
    final details = <String>[
      for (final index in matches)
        'runtime[$index] id="${joints[index].id}" path="${joints[index].path}"',
    ];
    throw SceneLocomotionException(<Diagnostic>[
      Diagnostic(
        stage: _resolveStage,
        code: 'skeleton.ambiguous_name',
        severity: DiagnosticSeverity.error,
        message:
            'Joint display name "$name" matches ${matches.length} joints: '
            '${details.join(', ')}.',
        resourceId: fingerprint,
        remediation:
            'Disambiguate with the explicit full path or runtime index; a '
            'duplicate short name is never resolved to the first match.',
      ),
    ], message: 'Ambiguous joint name "$name".');
  }

  SkeletonJoint operator [](int index) {
    if (index < 0 || index >= joints.length) {
      throw RangeError.index(
        index,
        joints,
        'index',
        'Joint index out of range',
        joints.length,
      );
    }
    return joints[index];
  }

  /// Rest-pose world matrix for [index] (column-major, 16 values).
  List<double> restWorldMatrix(int index) {
    if (index < 0 || index >= restWorldMatrices.length) {
      throw RangeError.index(
        index,
        restWorldMatrices,
        'index',
        'Joint index out of range',
        restWorldMatrices.length,
      );
    }
    return restWorldMatrices[index];
  }

  /// Rest-pose transform that maps a point from [toJoint]'s local space into
  /// [fromJoint]'s local space: `inverse(restWorld[fromJoint]) *
  /// restWorld[toJoint]`, column-major.
  ///
  /// Equivalently `restWorld[fromJoint] * result == restWorld[toJoint]`, so the
  /// result is the pose of [toJoint] expressed in [fromJoint]'s frame. Works
  /// for any pair of joints, including non-adjacent skin joints.
  ///
  /// Inversion uses a scale-aware relative singularity test, so tiny or large
  /// finite scales accepted by [build] remain invertible. If the rest world
  /// matrix of [fromJoint] cannot be inverted in double precision (singular,
  /// non-finite determinant, or overflow/underflow), a
  /// [SceneLocomotionException] with `skeleton.singular_transform` is thrown
  /// naming the joint id and path.
  List<double> restTransformBetween(int fromJoint, int toJoint) {
    final fromWorld = restWorldMatrix(fromJoint);
    final toWorld = restWorldMatrix(toJoint);
    if (fromJoint == toJoint) {
      return List<double>.unmodifiable(<double>[
        1, 0, 0, 0, //
        0, 1, 0, 0, //
        0, 0, 1, 0, //
        0, 0, 0, 1, //
      ]);
    }
    Never failInversion(String detail) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _transformStage,
          code: 'skeleton.singular_transform',
          severity: DiagnosticSeverity.error,
          message:
              'Cannot compute rest transform between '
              '"${joints[fromJoint].path}" and "${joints[toJoint].path}": '
              '$detail',
          resourceId: fingerprint,
          nodeId: joints[fromJoint].id,
          fieldPath: 'joints[$fromJoint].restWorldMatrix',
          remediation:
              'Use non-zero finite rest scale components within a range whose '
              'products do not underflow or overflow double precision.',
        ),
      ], message: 'Unable to invert rest world transform.');
    }

    final inverse = _tryInvertAffine4(fromWorld);
    if (inverse == null) {
      failInversion(
        'rest world matrix of "${joints[fromJoint].path}" is singular or '
        'outside finite double range.',
      );
    }
    final result = _multiply4(inverse, toWorld);
    if (result.any((value) => !value.isFinite)) {
      failInversion('the composed transform contains non-finite values.');
    }
    return List<double>.unmodifiable(result);
  }

  /// Maps scene node paths onto required joints.
  ///
  /// [overrides] maps runtime joint indices to explicit scene paths (for
  /// example when the scene node was renamed or to disambiguate). Available
  /// paths the skeleton does not require are returned in
  /// [SkeletonPathMapping.unrelatedPaths]; missing required joints are
  /// returned in [SkeletonPathMapping.missingJoints].
  SkeletonPathMapping mapScenePaths(
    Iterable<String> availablePaths, {
    Map<int, String> overrides = const <int, String>{},
  }) {
    for (final index in overrides.keys) {
      if (index < 0 || index >= joints.length) {
        throw RangeError.index(
          index,
          joints,
          'overrides',
          'Override joint index out of range',
          joints.length,
        );
      }
    }
    final available = <String>{...availablePaths};
    final jointPaths = <int, String>{};
    final missing = <int>[];
    final required = <String>{};
    for (var index = 0; index < joints.length; index++) {
      final target = overrides[index] ?? joints[index].path;
      required.add(target);
      if (available.contains(target)) {
        jointPaths[index] = target;
      } else {
        missing.add(index);
      }
    }
    final unrelated =
        available
            .where((path) => !required.contains(path))
            .toList(growable: false)
          ..sort();
    return SkeletonPathMapping(
      jointPaths: Map<int, String>.unmodifiable(jointPaths),
      unrelatedPaths: List<String>.unmodifiable(unrelated),
      missingJoints: List<int>.unmodifiable(missing),
    );
  }

  /// Compares this skeleton (expected) with [other] (target) for direct
  /// binding. This method never throws for a mismatch; it returns an immutable
  /// report with the measured max rest deltas. `compatible` is true when
  /// fingerprints are equal, or when the canonical topology/ordered ids/parents
  /// match and every joint's rest deltas are within the documented budgets:
  /// translation <= [compatibilityTranslationToleranceMetres] (0.1 mm),
  /// rotation <= [compatibilityRotationToleranceDegrees] (0.05 deg), and scale
  /// <= [compatibilityScaleTolerance]. The tolerances absorb float32 scene-node
  /// TRS quantization for direct binding even when the exact fingerprint differs
  /// by representation rounding; clip/manifest compatibility still uses exact
  /// [fingerprint] equality. Compatible reports have no diagnostics (measured
  /// max deltas may still be non-zero); material rest changes or topology/id/
  /// parent mismatches produce stage `skeleton.compatibility` error diagnostics
  /// (incompatible_topology, incompatible_parent, incompatible_rest) with
  /// retargeting remediation.
  SkeletonCompatibility compareCompatibility(SkeletonDefinition other) {
    if (fingerprint == other.fingerprint) {
      return SkeletonCompatibility(
        compatible: true,
        leftFingerprint: fingerprint,
        rightFingerprint: other.fingerprint,
        diagnostics: const <Diagnostic>[],
        maxRestTranslationDelta: 0,
        maxRestRotationDegrees: 0,
        maxRestScaleDelta: 0,
      );
    }
    const remediation =
        'Direct binding requires matching topology and rest transforms within '
        'float32 scene precision. Retarget the motion to the target skeleton '
        'instead of binding it directly.';
    final diagnostics = <Diagnostic>[];
    var maxTranslation = 0.0;
    var maxRotationDegrees = 0.0;
    var maxScale = 0.0;
    if (joints.length != other.joints.length) {
      diagnostics.add(
        Diagnostic(
          stage: _compatibilityStage,
          code: 'skeleton.incompatible_topology',
          severity: DiagnosticSeverity.error,
          message:
              'Joint count differs: ${joints.length} (left) versus '
              '${other.joints.length} (right).',
          resourceId: fingerprint,
          remediation: remediation,
        ),
      );
    } else {
      for (var index = 0; index < joints.length; index++) {
        final left = joints[index];
        final right = other.joints[index];
        if (left.id != right.id) {
          diagnostics.add(
            Diagnostic(
              stage: _compatibilityStage,
              code: 'skeleton.incompatible_topology',
              severity: DiagnosticSeverity.error,
              message:
                  'Joint id at runtime index $index differs: "${left.id}" '
                  '(left) versus "${right.id}" (right).',
              resourceId: fingerprint,
              fieldPath: 'joints[$index].id',
              remediation: remediation,
            ),
          );
          continue;
        }
        if (left.parent != right.parent) {
          final leftParent = left.parent < 0
              ? '<root>'
              : joints[left.parent].id;
          final rightParent = right.parent < 0
              ? '<root>'
              : other.joints[right.parent].id;
          diagnostics.add(
            Diagnostic(
              stage: _compatibilityStage,
              code: 'skeleton.incompatible_parent',
              severity: DiagnosticSeverity.error,
              message:
                  'Joint "${left.id}" parent changed from "$leftParent" '
                  '(left) to "$rightParent" (right).',
              resourceId: fingerprint,
              nodeId: left.id,
              fieldPath: 'joints[$index].parent',
              remediation: remediation,
            ),
          );
        }
        final translationDelta = _distance3(
          left.restTranslation,
          right.restTranslation,
        );
        final rotationDelta = _rotationDegreesBetween(
          left.restRotation,
          right.restRotation,
        );
        final scaleDelta = _maxScaleDelta(left.restScale, right.restScale);
        maxTranslation = math.max(maxTranslation, translationDelta);
        maxRotationDegrees = math.max(maxRotationDegrees, rotationDelta);
        maxScale = math.max(maxScale, scaleDelta);
        if (translationDelta > compatibilityTranslationToleranceMetres ||
            rotationDelta > compatibilityRotationToleranceDegrees ||
            scaleDelta > compatibilityScaleTolerance) {
          diagnostics.add(
            Diagnostic(
              stage: _compatibilityStage,
              code: 'skeleton.incompatible_rest',
              severity: DiagnosticSeverity.error,
              message:
                  'Joint "${left.id}" rest transform differs: translation '
                  '${translationDelta.toStringAsFixed(6)} m, rotation '
                  '${rotationDelta.toStringAsFixed(4)} deg, scale '
                  '${scaleDelta.toStringAsFixed(6)}.',
              resourceId: fingerprint,
              nodeId: left.id,
              fieldPath: 'joints[$index].restTransform',
              remediation: remediation,
            ),
          );
        }
      }
    }
    final compatible = diagnostics.isEmpty;
    return SkeletonCompatibility(
      compatible: compatible,
      leftFingerprint: fingerprint,
      rightFingerprint: other.fingerprint,
      diagnostics: compatible
          ? const <Diagnostic>[]
          : List<Diagnostic>.unmodifiable(diagnostics),
      maxRestTranslationDelta: maxTranslation,
      maxRestRotationDegrees: maxRotationDegrees,
      maxRestScaleDelta: maxScale,
    );
  }

  /// Throws [SceneLocomotionException] with the [compareCompatibility]
  /// diagnostics unless [other] is directly compatible with this skeleton
  /// (identical fingerprints, or matching topology/ids/parents with rest deltas
  /// within the documented float32 budgets). Use before direct binding;
  /// mismatch diagnostics carry retargeting remediation and name the offending
  /// joint/parent or rest deltas.
  void requireCompatible(SkeletonDefinition other) {
    final report = compareCompatibility(other);
    if (report.compatible) return;
    throw SceneLocomotionException(
      report.diagnostics,
      message:
          'Skeleton "$fingerprint" is not directly compatible with '
          '"${other.fingerprint}".',
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': _schemaVersion,
    'fingerprintVersion': fingerprintVersion,
    'fingerprint': fingerprint,
    'units': canonicalUnits,
    'joints': <Object?>[
      for (final joint in joints)
        <String, Object?>{
          'index': joint.index,
          'id': joint.id,
          'name': joint.name,
          'path': joint.path,
          'parent': joint.parent,
          'children': List<int>.of(joint.children),
          'restTranslation': List<double>.of(joint.restTranslation),
          'restRotation': List<double>.of(joint.restRotation),
          'restScale': List<double>.of(joint.restScale),
          'tags': List<String>.of(joint.tags),
        },
    ],
    'roots': List<int>.of(roots),
    'skinPalettes': <Object?>[
      for (final palette in skinPalettes)
        <String, Object?>{
          'name': palette.name,
          'jointIds': <String>[
            for (final index in palette.jointIndices) joints[index].id,
          ],
          'inverseBindMatrices': <Object?>[
            for (final matrix in palette.inverseBindMatrices)
              List<double>.of(matrix),
          ],
        },
    ],
    'sourceToRuntime': List<int>.of(sourceToRuntime),
  };

  /// Rebuilds and revalidates a definition produced by [toJson].
  ///
  /// Derived fields (`index`, `children`, `roots`) are recomputed. The
  /// recorded fingerprint must match the rebuilt skeleton.
  factory SkeletonDefinition.fromJson(Map<String, Object?> json) {
    Never fail(
      String code,
      String message,
      String fieldPath, {
      String? remediation,
    }) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _jsonStage,
          code: code,
          severity: DiagnosticSeverity.error,
          message: message,
          fieldPath: fieldPath,
          remediation: remediation,
        ),
      ], message: 'Invalid skeleton JSON.');
    }

    Map<String, Object?> requireMap(Object? value, String fieldPath) {
      if (value is Map<String, Object?>) return value;
      if (value is Map && value.keys.every((key) => key is String)) {
        return value.cast<String, Object?>();
      }
      fail('skeleton.invalid_json', '$fieldPath must be an object.', fieldPath);
    }

    List<Object?> requireList(Object? value, String fieldPath) {
      if (value is List) return value.cast<Object?>();
      fail('skeleton.invalid_json', '$fieldPath must be an array.', fieldPath);
    }

    String requireString(Object? value, String fieldPath) {
      if (value is String) return value;
      fail('skeleton.invalid_json', '$fieldPath must be a string.', fieldPath);
    }

    int requireInt(Object? value, String fieldPath) {
      if (value is int) return value;
      fail(
        'skeleton.invalid_json',
        '$fieldPath must be an integer.',
        fieldPath,
      );
    }

    List<double> requireDoubles(
      Object? value,
      String fieldPath, {
      int? length,
    }) {
      final list = requireList(value, fieldPath);
      if (length != null && list.length != length) {
        fail(
          'skeleton.invalid_json',
          '$fieldPath must contain $length number(s), found ${list.length}.',
          fieldPath,
        );
      }
      return <double>[
        for (var i = 0; i < list.length; i++)
          if (list[i] is num)
            (list[i]! as num).toDouble()
          else
            fail(
              'skeleton.invalid_json',
              '$fieldPath[$i] must be a number.',
              '$fieldPath[$i]',
            ),
      ];
    }

    final schemaVersion = requireInt(json['schemaVersion'], 'schemaVersion');
    if (schemaVersion != _schemaVersion) {
      fail(
        'skeleton.unsupported_schema',
        'Unsupported skeleton schemaVersion $schemaVersion; '
            'expected $_schemaVersion.',
        'schemaVersion',
      );
    }
    final jsonFingerprintVersion = requireInt(
      json['fingerprintVersion'],
      'fingerprintVersion',
    );
    if (jsonFingerprintVersion != fingerprintVersion) {
      fail(
        'skeleton.unsupported_schema',
        'Unsupported fingerprintVersion $jsonFingerprintVersion; '
            'expected $fingerprintVersion.',
        'fingerprintVersion',
      );
    }
    final units = requireString(json['units'], 'units');
    if (units != canonicalUnits) {
      fail(
        'skeleton.unsupported_units',
        'Unsupported units "$units"; expected "$canonicalUnits".',
        'units',
        remediation: 'Normalize the skeleton to canonical runtime units first.',
      );
    }
    final recordedFingerprint = requireString(
      json['fingerprint'],
      'fingerprint',
    );
    final rawJoints = requireList(json['joints'], 'joints');
    final rawSourceToRuntime = requireList(
      json['sourceToRuntime'],
      'sourceToRuntime',
    );
    final jointCount = rawJoints.length;
    if (rawSourceToRuntime.length != jointCount) {
      fail(
        'skeleton.invalid_json',
        'sourceToRuntime must contain $jointCount entries, found '
            '${rawSourceToRuntime.length}.',
        'sourceToRuntime',
      );
    }
    final sourceToRuntime = <int>[];
    final seenRuntime = List<bool>.filled(jointCount, false);
    for (var source = 0; source < jointCount; source++) {
      final runtime = requireInt(
        rawSourceToRuntime[source],
        'sourceToRuntime[$source]',
      );
      if (runtime < 0 || runtime >= jointCount) {
        fail(
          'skeleton.invalid_json',
          'sourceToRuntime[$source] = $runtime is out of range 0..'
              '${jointCount - 1}.',
          'sourceToRuntime[$source]',
        );
      }
      if (seenRuntime[runtime]) {
        fail(
          'skeleton.invalid_json',
          'sourceToRuntime must be a permutation; runtime index $runtime '
              'appears more than once.',
          'sourceToRuntime[$source]',
        );
      }
      seenRuntime[runtime] = true;
      sourceToRuntime.add(runtime);
    }

    final parsedJoints =
        <
          ({
            String id,
            String name,
            String path,
            int parent,
            List<double> translation,
            List<double> rotation,
            List<double> scale,
            List<String> tags,
          })
        >[];
    for (var runtime = 0; runtime < jointCount; runtime++) {
      final fieldBase = 'joints[$runtime]';
      final map = requireMap(rawJoints[runtime], fieldBase);
      final parent = requireInt(map['parent'], '$fieldBase.parent');
      if (parent < -1 || parent >= jointCount) {
        fail(
          'skeleton.invalid_json',
          '$fieldBase.parent = $parent is out of range -1..'
              '${jointCount - 1}.',
          '$fieldBase.parent',
        );
      }
      final rawTags = map['tags'];
      final tags = <String>[];
      if (rawTags != null) {
        final tagList = requireList(rawTags, '$fieldBase.tags');
        for (var t = 0; t < tagList.length; t++) {
          tags.add(requireString(tagList[t], '$fieldBase.tags[$t]'));
        }
      }
      parsedJoints.add((
        id: requireString(map['id'], '$fieldBase.id'),
        name: requireString(map['name'], '$fieldBase.name'),
        path: requireString(map['path'], '$fieldBase.path'),
        parent: parent,
        translation: requireDoubles(
          map['restTranslation'],
          '$fieldBase.restTranslation',
          length: 3,
        ),
        rotation: requireDoubles(
          map['restRotation'],
          '$fieldBase.restRotation',
          length: 4,
        ),
        scale: requireDoubles(
          map['restScale'],
          '$fieldBase.restScale',
          length: 3,
        ),
        tags: tags,
      ));
    }

    final rawPalettes = json['skinPalettes'];
    final paletteInputs = <SkinPaletteInput>[];
    if (rawPalettes != null) {
      final paletteList = requireList(rawPalettes, 'skinPalettes');
      for (var p = 0; p < paletteList.length; p++) {
        final fieldBase = 'skinPalettes[$p]';
        final map = requireMap(paletteList[p], fieldBase);
        final rawName = map['name'];
        final name = rawName == null
            ? ''
            : requireString(rawName, '$fieldBase.name');
        final jointIdList = requireList(map['jointIds'], '$fieldBase.jointIds');
        final jointIds = <String>[
          for (var j = 0; j < jointIdList.length; j++)
            requireString(jointIdList[j], '$fieldBase.jointIds[$j]'),
        ];
        final matrixList = requireList(
          map['inverseBindMatrices'],
          '$fieldBase.inverseBindMatrices',
        );
        final matrices = <List<double>>[
          for (var m = 0; m < matrixList.length; m++)
            requireDoubles(matrixList[m], '$fieldBase.inverseBindMatrices[$m]'),
        ];
        paletteInputs.add(
          SkinPaletteInput(
            name: name,
            jointIds: jointIds,
            inverseBindMatrices: matrices,
          ),
        );
      }
    }

    final inputs = <SkeletonJointInput>[];
    for (var source = 0; source < jointCount; source++) {
      final runtime = sourceToRuntime[source];
      final joint = parsedJoints[runtime];
      final parentId = joint.parent < 0 ? null : parsedJoints[joint.parent].id;
      inputs.add(
        SkeletonJointInput(
          id: joint.id,
          name: joint.name,
          path: joint.path,
          parentId: parentId,
          restTranslation: joint.translation,
          restRotation: joint.rotation,
          restScale: joint.scale,
          tags: joint.tags,
        ),
      );
    }

    final built = SkeletonDefinition.build(
      joints: inputs,
      skinPalettes: paletteInputs,
    );
    if (built.fingerprint != recordedFingerprint) {
      fail(
        'skeleton.fingerprint_mismatch',
        'Recorded fingerprint "$recordedFingerprint" does not match the '
            'rebuilt skeleton fingerprint "${built.fingerprint}".',
        'fingerprint',
        remediation:
            'Regenerate the JSON from the skeleton instead of editing joint '
            'identity, topology or rest data by hand.',
      );
    }
    return built;
  }
}

List<double>? _validateVector(
  List<double> input, {
  required int length,
  required String fieldPath,
  required String? nodeId,
  required String label,
  required List<Diagnostic> diagnostics,
}) {
  if (input.length != length) {
    diagnostics.add(
      Diagnostic(
        stage: _buildStage,
        code: 'skeleton.invalid_trs',
        severity: DiagnosticSeverity.error,
        message: '$label must contain $length values, found ${input.length}.',
        nodeId: nodeId,
        fieldPath: fieldPath,
      ),
    );
    return null;
  }
  for (var i = 0; i < length; i++) {
    if (!input[i].isFinite) {
      diagnostics.add(
        Diagnostic(
          stage: _buildStage,
          code: 'skeleton.invalid_trs',
          severity: DiagnosticSeverity.error,
          message: '$label contains a non-finite value at index $i.',
          nodeId: nodeId,
          fieldPath: '$fieldPath[$i]',
        ),
      );
      return null;
    }
  }
  return List<double>.unmodifiable(<double>[
    for (final value in input) value == 0.0 ? 0.0 : value,
  ]);
}

List<double>? _validateScale(
  List<double> input, {
  required String fieldPath,
  required String? nodeId,
  required List<Diagnostic> diagnostics,
}) {
  final vector = _validateVector(
    input,
    length: 3,
    fieldPath: fieldPath,
    nodeId: nodeId,
    label: 'rest scale',
    diagnostics: diagnostics,
  );
  if (vector == null) return null;
  for (var i = 0; i < 3; i++) {
    if (vector[i].abs() <= _singularScaleTolerance) {
      diagnostics.add(
        Diagnostic(
          stage: _buildStage,
          code: 'skeleton.singular_transform',
          severity: DiagnosticSeverity.error,
          message:
              'Local rest scale component $i is ${vector[i]} (magnitude <= '
              '$_singularScaleTolerance); the local transform is singular.',
          nodeId: nodeId,
          fieldPath: '$fieldPath[$i]',
          remediation: 'Use non-zero finite scale components.',
        ),
      );
      return null;
    }
  }
  return vector;
}

List<double>? _validateRotation(
  List<double> input, {
  required String fieldPath,
  required String? nodeId,
  required List<Diagnostic> diagnostics,
}) {
  if (input.length != 4) {
    diagnostics.add(
      Diagnostic(
        stage: _buildStage,
        code: 'skeleton.invalid_rotation',
        severity: DiagnosticSeverity.error,
        message:
            'Rest rotation must contain 4 values [x, y, z, w], found '
            '${input.length}.',
        nodeId: nodeId,
        fieldPath: fieldPath,
      ),
    );
    return null;
  }
  for (var i = 0; i < 4; i++) {
    if (!input[i].isFinite) {
      diagnostics.add(
        Diagnostic(
          stage: _buildStage,
          code: 'skeleton.invalid_rotation',
          severity: DiagnosticSeverity.error,
          message: 'Rest rotation contains a non-finite value at index $i.',
          nodeId: nodeId,
          fieldPath: '$fieldPath[$i]',
        ),
      );
      return null;
    }
  }
  final norm = math.sqrt(
    input[0] * input[0] +
        input[1] * input[1] +
        input[2] * input[2] +
        input[3] * input[3],
  );
  if (norm <= 0 || (norm - 1).abs() > _quaternionUnitTolerance) {
    diagnostics.add(
      Diagnostic(
        stage: _buildStage,
        code: 'skeleton.invalid_rotation',
        severity: DiagnosticSeverity.error,
        message:
            'Rest rotation quaternion norm is $norm; expected unit length '
            'within $_quaternionUnitTolerance of 1.',
        nodeId: nodeId,
        fieldPath: fieldPath,
        remediation:
            'Normalize the quaternion [x, y, z, w] before building the rig.',
      ),
    );
    return null;
  }
  // Preserve already-unit quaternions verbatim so repeated build/fromJson
  // passes cannot drift components by 1 ulp; only genuinely non-unit inputs
  // within _quaternionUnitTolerance are normalized (once).
  final preserve = (norm - 1).abs() <= _quaternionPreserveTolerance;
  final qx = preserve ? input[0] : input[0] / norm;
  final qy = preserve ? input[1] : input[1] / norm;
  final qz = preserve ? input[2] : input[2] / norm;
  final qw = preserve ? input[3] : input[3] / norm;
  bool negate;
  if (qw < 0) {
    negate = true;
  } else if (qw > 0) {
    negate = false;
  } else if (qx != 0) {
    negate = qx < 0;
  } else if (qy != 0) {
    negate = qy < 0;
  } else {
    negate = qz < 0;
  }
  final sign = negate ? -1.0 : 1.0;
  double canonical(double value) {
    final result = value * sign;
    return result == 0.0 ? 0.0 : result;
  }

  return List<double>.unmodifiable(<double>[
    canonical(qx),
    canonical(qy),
    canonical(qz),
    canonical(qw),
  ]);
}

Diagnostic? _validateMatrix(
  List<double> matrix, {
  required String fieldPath,
  required String label,
  required String resourceId,
  required String? nodeId,
}) {
  if (matrix.length != 16) {
    return Diagnostic(
      stage: _buildStage,
      code: 'skeleton.invalid_matrix',
      severity: DiagnosticSeverity.error,
      message:
          '$label must contain 16 column-major values, found '
          '${matrix.length}.',
      resourceId: resourceId,
      nodeId: nodeId,
      fieldPath: fieldPath,
      remediation: 'Supply a full 4x4 column-major inverse bind matrix.',
    );
  }
  for (var i = 0; i < 16; i++) {
    if (!matrix[i].isFinite) {
      return Diagnostic(
        stage: _buildStage,
        code: 'skeleton.invalid_matrix',
        severity: DiagnosticSeverity.error,
        message: '$label contains a non-finite value at index $i.',
        resourceId: resourceId,
        nodeId: nodeId,
        fieldPath: fieldPath,
      );
    }
  }
  if (matrix[3].abs() > _affineTolerance ||
      matrix[7].abs() > _affineTolerance ||
      matrix[11].abs() > _affineTolerance ||
      (matrix[15] - 1).abs() > _affineTolerance) {
    return Diagnostic(
      stage: _buildStage,
      code: 'skeleton.invalid_matrix',
      severity: DiagnosticSeverity.error,
      message:
          '$label is not an affine transform; bottom row '
          '[${matrix[3]}, ${matrix[7]}, ${matrix[11]}, ${matrix[15]}] must '
          'be [0, 0, 0, 1] within $_affineTolerance.',
      resourceId: resourceId,
      nodeId: nodeId,
      fieldPath: fieldPath,
      remediation:
          'Supply an affine 4x4 matrix (last row 0, 0, 0, 1) in column-major '
          'order.',
    );
  }
  final c0 = <double>[matrix[0], matrix[1], matrix[2]];
  final c1 = <double>[matrix[4], matrix[5], matrix[6]];
  final c2 = <double>[matrix[8], matrix[9], matrix[10]];
  final n0 = _length3(c0);
  final n1 = _length3(c1);
  final n2 = _length3(c2);
  final determinant = _determinant3(c0, c1, c2);
  if (n0 == 0 ||
      n1 == 0 ||
      n2 == 0 ||
      !n0.isFinite ||
      !n1.isFinite ||
      !n2.isFinite) {
    return Diagnostic(
      stage: _buildStage,
      code: 'skeleton.singular_transform',
      severity: DiagnosticSeverity.error,
      message:
          '$label is singular (determinant $determinant, column norms '
          '$n0, $n1, $n2).',
      resourceId: resourceId,
      nodeId: nodeId,
      fieldPath: fieldPath,
      remediation:
          'Every inverse bind matrix must be invertible with non-zero scale.',
    );
  }
  final u0 = <double>[c0[0] / n0, c0[1] / n0, c0[2] / n0];
  final u1 = <double>[c1[0] / n1, c1[1] / n1, c1[2] / n1];
  final u2 = <double>[c2[0] / n2, c2[1] / n2, c2[2] / n2];
  // Scale-aware singularity test: use normalized columns so tiny or huge valid
  // scales are not rejected by an absolute determinant/volume threshold.
  final normalizedDeterminant = _determinant3(u0, u1, u2);
  if (!normalizedDeterminant.isFinite ||
      normalizedDeterminant.abs() <= _singularRelativeTolerance) {
    return Diagnostic(
      stage: _buildStage,
      code: 'skeleton.singular_transform',
      severity: DiagnosticSeverity.error,
      message:
          '$label is singular (determinant $determinant, normalized '
          'determinant $normalizedDeterminant, column norms $n0, $n1, $n2).',
      resourceId: resourceId,
      nodeId: nodeId,
      fieldPath: fieldPath,
      remediation:
          'Every inverse bind matrix must be invertible with non-zero scale.',
    );
  }
  final shear = <double>[
    _dot3(u0, u1).abs(),
    _dot3(u0, u2).abs(),
    _dot3(u1, u2).abs(),
  ].reduce(math.max);
  if (shear > _shearTolerance) {
    return Diagnostic(
      stage: _buildStage,
      code: 'skeleton.unsupported_shear',
      severity: DiagnosticSeverity.error,
      message:
          '$label contains unsupported shear (max normalized column dot '
          '${shear.toStringAsFixed(6)} > $_shearTolerance).',
      resourceId: resourceId,
      nodeId: nodeId,
      fieldPath: fieldPath,
      remediation:
          'Bake transforms without shear; avoid non-uniformly scaled '
          'ancestors above rotated children.',
    );
  }
  return null;
}

List<double> _composeLocalMatrix(
  List<double> translation,
  List<double> rotation,
  List<double> scale,
) {
  final x = rotation[0];
  final y = rotation[1];
  final z = rotation[2];
  final w = rotation[3];
  final xx = x * x;
  final yy = y * y;
  final zz = z * z;
  final xy = x * y;
  final xz = x * z;
  final yz = y * z;
  final wx = w * x;
  final wy = w * y;
  final wz = w * z;
  final r00 = 1 - 2 * (yy + zz);
  final r01 = 2 * (xy - wz);
  final r02 = 2 * (xz + wy);
  final r10 = 2 * (xy + wz);
  final r11 = 1 - 2 * (xx + zz);
  final r12 = 2 * (yz - wx);
  final r20 = 2 * (xz - wy);
  final r21 = 2 * (yz + wx);
  final r22 = 1 - 2 * (xx + yy);
  final sx = scale[0];
  final sy = scale[1];
  final sz = scale[2];
  return <double>[
    r00 * sx, r10 * sx, r20 * sx, 0, //
    r01 * sy, r11 * sy, r21 * sy, 0, //
    r02 * sz, r12 * sz, r22 * sz, 0, //
    translation[0], translation[1], translation[2], 1, //
  ];
}

List<double> _multiply4(List<double> a, List<double> b) {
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

List<double>? _tryInvertAffine4(List<double> m) {
  final a00 = m[0];
  final a10 = m[1];
  final a20 = m[2];
  final a01 = m[4];
  final a11 = m[5];
  final a21 = m[6];
  final a02 = m[8];
  final a12 = m[9];
  final a22 = m[10];
  final n0 = _length3(<double>[a00, a10, a20]);
  final n1 = _length3(<double>[a01, a11, a21]);
  final n2 = _length3(<double>[a02, a12, a22]);
  final volume = n0 * n1 * n2;
  final determinant =
      a00 * (a11 * a22 - a12 * a21) -
      a01 * (a10 * a22 - a12 * a20) +
      a02 * (a10 * a21 - a11 * a20);
  if (n0 == 0 ||
      n1 == 0 ||
      n2 == 0 ||
      !n0.isFinite ||
      !n1.isFinite ||
      !n2.isFinite ||
      !volume.isFinite ||
      volume <= 0 ||
      !determinant.isFinite ||
      determinant.abs() <= _singularRelativeTolerance * volume) {
    return null;
  }
  final invDet = 1 / determinant;
  final i00 = (a11 * a22 - a12 * a21) * invDet;
  final i01 = (a02 * a21 - a01 * a22) * invDet;
  final i02 = (a01 * a12 - a02 * a11) * invDet;
  final i10 = (a12 * a20 - a10 * a22) * invDet;
  final i11 = (a00 * a22 - a02 * a20) * invDet;
  final i12 = (a02 * a10 - a00 * a12) * invDet;
  final i20 = (a10 * a21 - a11 * a20) * invDet;
  final i21 = (a01 * a20 - a00 * a21) * invDet;
  final i22 = (a00 * a11 - a01 * a10) * invDet;
  final tx = m[12];
  final ty = m[13];
  final tz = m[14];
  final out = <double>[
    i00, i10, i20, 0, //
    i01, i11, i21, 0, //
    i02, i12, i22, 0, //
    -(i00 * tx + i01 * ty + i02 * tz),
    -(i10 * tx + i11 * ty + i12 * tz),
    -(i20 * tx + i21 * ty + i22 * tz),
    1, //
  ];
  return out.every((value) => value.isFinite) ? out : null;
}

double _length3(List<double> v) {
  final maxComponent = math.max(v[0].abs(), math.max(v[1].abs(), v[2].abs()));
  if (maxComponent == 0) return 0;
  if (!maxComponent.isFinite) return double.infinity;
  final x = v[0] / maxComponent;
  final y = v[1] / maxComponent;
  final z = v[2] / maxComponent;
  return maxComponent * math.sqrt(x * x + y * y + z * z);
}

double _dot3(List<double> a, List<double> b) =>
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2];

double _determinant3(List<double> c0, List<double> c1, List<double> c2) =>
    c0[0] * (c1[1] * c2[2] - c1[2] * c2[1]) -
    c0[1] * (c1[0] * c2[2] - c1[2] * c2[0]) +
    c0[2] * (c1[0] * c2[1] - c1[1] * c2[0]);

double _distance3(List<double> a, List<double> b) {
  final dx = a[0] - b[0];
  final dy = a[1] - b[1];
  final dz = a[2] - b[2];
  return math.sqrt(dx * dx + dy * dy + dz * dz);
}

double _rotationDegreesBetween(List<double> a, List<double> b) {
  var dot = a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];
  if (dot < 0) dot = -dot;
  if (dot > 1) dot = 1;
  return 2 * math.acos(dot) * 180 / math.pi;
}

double _maxScaleDelta(List<double> a, List<double> b) {
  var maxDelta = 0.0;
  for (var i = 0; i < 3; i++) {
    maxDelta = math.max(maxDelta, (a[i] - b[i]).abs());
  }
  return maxDelta;
}

String _computeFingerprint(List<SkeletonJoint> joints) {
  final bytes = <int>[];
  final intBuffer = ByteData(4);
  final doubleBuffer = ByteData(8);
  void writeString(String value) {
    final encoded = utf8.encode(value);
    intBuffer.setUint32(0, encoded.length, Endian.big);
    for (var i = 0; i < 4; i++) {
      bytes.add(intBuffer.getUint8(i));
    }
    bytes.addAll(encoded);
  }

  void writeInt(int value) {
    intBuffer.setUint32(0, value, Endian.big);
    for (var i = 0; i < 4; i++) {
      bytes.add(intBuffer.getUint8(i));
    }
  }

  void writeDouble(double value) {
    final canonical = value == 0.0 ? 0.0 : value;
    doubleBuffer.setFloat64(0, canonical, Endian.big);
    for (var i = 0; i < 8; i++) {
      bytes.add(doubleBuffer.getUint8(i));
    }
  }

  writeString('scene_locomotion.skeleton.fingerprint');
  writeInt(SkeletonDefinition.fingerprintVersion);
  writeString(SkeletonDefinition.canonicalUnits);
  writeInt(joints.length);
  for (final joint in joints) {
    writeInt(joint.parent + 1);
    writeString(joint.id);
    for (final value in joint.restTranslation) {
      writeDouble(value);
    }
    for (final value in joint.restRotation) {
      writeDouble(value);
    }
    for (final value in joint.restScale) {
      writeDouble(value);
    }
  }
  // Stable FNV-1a 64-bit over the canonical little-endian-free byte payload.
  var hash = BigInt.parse('cbf29ce484222325', radix: 16);
  final prime = BigInt.parse('100000001b3', radix: 16);
  final mask = (BigInt.one << 64) - BigInt.one;
  for (final byte in bytes) {
    hash = ((hash ^ BigInt.from(byte)) * prime) & mask;
  }
  final hex = hash.toRadixString(16).padLeft(16, '0');
  return 'skel-v${SkeletonDefinition.fingerprintVersion}-$hex';
}
