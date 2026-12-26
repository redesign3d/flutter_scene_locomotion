/// Binds evaluated local joint transforms to a loaded Flutter Scene model.
///
/// The binding is the single renderer boundary of the runtime: animation
/// instances own clocks, cursors and [PoseBuffer] storage, and commit a final
/// local pose once per presented frame through [FlutterSceneBinding]. It is
/// the only package component that writes renderer joint nodes.
///
/// Ownership rules:
/// * Only the nodes mapped to [SkeletonDefinition.joints] are controlled.
///   [modelRoot], its placement transform, non-skeletal parents, sockets,
///   meshes, materials, skins (palettes and inverse bind matrices) and
///   unrelated animations are never modified.
/// * A controlled node is owned exclusively by one live binding in this
///   package. Binding another model that resolves to the same node fails
///   with `binding.ownership_conflict` and writes nothing.
/// * Hosts must stop overlapping engine animation clips on the bound model
///   (do not play `Node.createAnimationClip` clips or an external
///   `AnimationPlayer` against the bound nodes). The engine's scene tick
///   updates such clips; the binding detects the resulting external write on
///   the next commit or presented-frame boundary and fails with
///   `binding.external_transform_write` instead of silently mixing writers.
/// * [commitPose] never advances a clock. One final commit per visible
///   instance per presented frame is the supported call pattern.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';

import '../animation/pose_buffer.dart';
import '../core/diagnostics.dart';
import '../core/lifecycle.dart';
import '../skeleton/skeleton_definition.dart';

const String _bindingStage = 'binding';

/// Tolerance for detecting an external write between binding operations.
const double kBindingWriteTolerance = 1e-6;

/// One presented frame's final commit accounting for a binding.
///
/// Emitted by [FlutterSceneBinding.beforeTick] (the scene tick listener
/// boundary) when at least one [FlutterSceneBinding.commitPose] call occurred
/// since the previous boundary and the bound model was effectively visible
/// and mounted. Exactly one record is logged per visible instance per
/// presented frame; the last commit in the window is the presented pose.
final class BindingCommitRecord {
  const BindingCommitRecord({
    required this.frame,
    required this.commitsInWindow,
    required this.jointCount,
    required this.poseDigest,
    required this.visible,
    required this.mounted,
  });

  /// Zero-based presented frame index (counted from the binding's first tick).
  final int frame;

  /// Number of successful [FlutterSceneBinding.commitPose] calls in the
  /// window closed by this presented frame. The supported host pattern yields
  /// `1`.
  final int commitsInWindow;

  /// Number of joint nodes written.
  final int jointCount;

  /// Deterministic digest of the final local TRS state presented this frame.
  final String poseDigest;

  /// Whether the bound model was effectively visible at the boundary.
  final bool visible;

  /// Whether the bound model was mounted in the scene (or no scene was
  /// supplied to the binding).
  final bool mounted;

  Map<String, Object?> toJson() => <String, Object?>{
    'frame': frame,
    'commitsInWindow': commitsInWindow,
    'jointCount': jointCount,
    'poseDigest': poseDigest,
    'visible': visible,
    'mounted': mounted,
  };
}

/// Resolved mapping of skeleton joints to scene nodes and their rest state.
final class _JointBinding {
  _JointBinding({
    required this.runtimeIndex,
    required this.node,
    required this.scenePath,
  });

  final int runtimeIndex;
  final Node node;
  final String scenePath;
}

final class _OwnerBox {
  _OwnerBox(this.binding);
  FlutterSceneBinding? binding;
}

final class _ResolvedModel {
  const _ResolvedModel({required this.paths, required this.nodes});

  final Map<int, String> paths;
  final List<Node> nodes;
}

/// Pose binding for one loaded Flutter Scene model instance.
///
/// Construct with [FlutterSceneBinding.bind], which resolves every skeleton
/// joint once to a scene node by full path, saves the nodes' original local
/// transforms as the rest pose and claims exclusive ownership of the joint
/// nodes. [commitPose] writes the final local TRS of each joint through the
/// public [Node.position], [Node.rotation] and [Node.scale] setters so the
/// engine invalidates cached world transforms, bounds and render items.
final class FlutterSceneBinding extends SceneTickListener
    implements PoseBinding {
  FlutterSceneBinding._({
    required Node modelRoot,
    required SkeletonDefinition skeleton,
    required Map<int, String> jointOverrides,
    required Scene? scene,
    required List<_JointBinding> joints,
    required Float64List restTrs,
    required Float64List lastAppliedTrs,
    required String modelFingerprint,
    required String skeletonFingerprint,
  }) : _modelRoot = modelRoot,
       _skeleton = skeleton,
       _jointOverrides = Map<int, String>.unmodifiable(jointOverrides),
       _scene = scene,
       _joints = joints,
       _restTrs = restTrs,
       _lastAppliedTrs = lastAppliedTrs,
       _stagedTrs = Float64List(joints.length * 10),
       _currentTrs = Float64List(10),
       _modelFingerprint = modelFingerprint,
       _skeletonFingerprint = skeletonFingerprint {
    if (scene != null) {
      scene.addTickListener(this);
    }
  }

  /// Loads the skeleton joints of [modelRoot] and attaches this binding.
  ///
  /// Joints are resolved once by full scene path (see
  /// [SkeletonDefinition.mapScenePaths]); each joint path is matched against
  /// paths relative to [modelRoot] (`Armature/Hips/Spine`) and paths that
  /// include [modelRoot]'s own name (`root/Armature/Hips/Spine`). [modelRoot]
  /// itself is never controlled so model placement is never overwritten.
  /// [jointOverrides] maps runtime joint indices to explicit scene paths.
  ///
  /// Fails with structured diagnostics and claims no ownership when joints
  /// are missing, ambiguous, map to the same node, are owned by another
  /// binding, or when the scene joint hierarchy/rest TRS is not directly
  /// compatible with [skeleton] according to
  /// [SkeletonDefinition.compareCompatibility] (parent topology mismatch or
  /// rest mismatch; retarget instead of binding an incompatible model).
  ///
  /// When [scene] is supplied the binding registers itself as a
  /// [SceneTickListener] to account for presented frames (see
  /// [commitLog]). Without a scene, presented frames are not observed;
  /// [presentedCommitCount] stays `0` and [commitLog] stays empty.
  factory FlutterSceneBinding.bind({
    required Node modelRoot,
    required SkeletonDefinition skeleton,
    Map<int, String> jointOverrides = const <int, String>{},
    Scene? scene,
  }) {
    final resolved = _resolveModel(modelRoot, skeleton, jointOverrides);
    final restTrs = Float64List(resolved.nodes.length * 10);
    for (var runtime = 0; runtime < resolved.nodes.length; runtime++) {
      _readNodeTrs(resolved.nodes[runtime], restTrs, runtime * 10);
    }
    final diagnostics = <Diagnostic>[
      ..._rigCompatibilityDiagnostics(skeleton, resolved.nodes),
    ];
    _checkOwnership(resolved.nodes, self: null, diagnostics: diagnostics);
    if (diagnostics.isNotEmpty) {
      throw SceneLocomotionException(
        diagnostics,
        message: 'Unable to bind model "${modelRoot.name}" to skeleton.',
      );
    }

    final joints = <_JointBinding>[
      for (var runtime = 0; runtime < resolved.nodes.length; runtime++)
        _JointBinding(
          runtimeIndex: runtime,
          node: resolved.nodes[runtime],
          scenePath: resolved.paths[runtime]!,
        ),
    ];
    final binding = FlutterSceneBinding._(
      modelRoot: modelRoot,
      skeleton: skeleton,
      jointOverrides: jointOverrides,
      scene: scene,
      joints: joints,
      restTrs: restTrs,
      lastAppliedTrs: Float64List.fromList(restTrs),
      modelFingerprint: _fingerprintModel(resolved.paths, restTrs),
      skeletonFingerprint: skeleton.fingerprint,
    );
    binding._claimOwnership();
    return binding;
  }

  Node _modelRoot;
  final SkeletonDefinition _skeleton;
  final Map<int, String> _jointOverrides;
  final Scene? _scene;
  List<_JointBinding> _joints;
  final Float64List _restTrs;
  final Float64List _lastAppliedTrs;
  final Float64List _stagedTrs;
  final Float64List _currentTrs;
  final String _modelFingerprint;
  final String _skeletonFingerprint;
  final List<BindingCommitRecord> _commitLog = <BindingCommitRecord>[];

  bool _attached = true;
  bool _hasCommittedPose = false;
  int _commitCount = 0;
  int _presentedCommitCount = 0;
  int _hiddenWindowCount = 0;
  int _unmountedWindowCount = 0;
  int _conflictWindowCount = 0;
  int _restResetCount = 0;
  int _rebindCount = 0;
  int _windowCommits = 0;
  int _frameIndex = 0;
  Diagnostic? _externalWriteAtBoundary;

  static final Expando<_OwnerBox> _owner = Expando<_OwnerBox>(
    'scene_locomotion.bindingOwner',
  );

  /// The currently bound model root.
  Node get modelRoot => _modelRoot;

  /// The rig this binding drives.
  @override
  SkeletonDefinition get skeleton => _skeleton;

  /// Whether this binding still controls its model.
  @override
  bool get isAttached => _attached;

  /// Deterministic fingerprint of the resolved model's joint paths and rest
  /// transforms, reported by [rebind] and [clone] mismatch diagnostics.
  String get modelFingerprint => _modelFingerprint;

  /// Fingerprint of the bound [skeleton].
  String get skeletonFingerprint => _skeletonFingerprint;

  /// Number of [commitPose] calls that wrote the model.
  int get commitCount => _commitCount;

  /// Number of presented-frame boundaries at which a visible, mounted
  /// instance logged its final commit.
  int get presentedCommitCount => _presentedCommitCount;

  /// Presented-frame windows whose commits were suppressed because the model
  /// was hidden (`visible == false` on the model or an ancestor).
  int get hiddenWindowCount => _hiddenWindowCount;

  /// Presented-frame windows whose commits were suppressed because the model
  /// was not mounted in the binding's scene.
  int get unmountedWindowCount => _unmountedWindowCount;

  /// Presented-frame windows whose commits were suppressed because an
  /// external writer had replaced controlled joint transforms.
  int get conflictWindowCount => _conflictWindowCount;

  /// Number of [resetToRest] calls.
  int get restResetCount => _restResetCount;

  /// Number of successful [rebind] swaps.
  int get rebindCount => _rebindCount;

  /// One record per presented frame that logged the final visible commit.
  List<BindingCommitRecord> get commitLog =>
      List<BindingCommitRecord>.unmodifiable(_commitLog);

  /// Resolved scene path of each runtime joint.
  Map<int, String> get jointScenePaths =>
      Map<int, String>.unmodifiable(<int, String>{
        for (final joint in _joints) joint.runtimeIndex: joint.scenePath,
      });

  /// The node controlling runtime joint [index], or `null` if out of range.
  Node? nodeForJoint(int index) =>
      index < 0 || index >= _joints.length ? null : _joints[index].node;

  /// Writes the final local pose from [pose] to the bound joint nodes.
  ///
  /// Validates the pose and checks that no external writer replaced the
  /// transforms this binding last wrote before modifying any node, so a
  /// rejected commit leaves the model unchanged. One call performs one write
  /// pass, increments [commitCount] and never advances a clock or mutates
  /// [pose]. Joints not authored in [pose] use the pose buffer's reference
  /// values, which the sampler fills.
  @override
  void commitPose(PoseBuffer pose) {
    _requireAttached('commit');
    if (pose.skeleton.fingerprint != _skeleton.fingerprint ||
        pose.jointCount != _joints.length) {
      _throwBinding(
        'binding.pose_skeleton_mismatch',
        'Pose for skeleton "${pose.skeleton.fingerprint}" does not match the '
            'bound skeleton "$_skeletonFingerprint".',
        resourceId: _skeletonFingerprint,
        fieldPath: 'pose.skeleton',
        remediation: 'Commit a PoseBuffer built for the bound skeleton.',
      );
    }
    final jointCount = _joints.length;
    for (var runtime = 0; runtime < jointCount; runtime++) {
      _stagePoseJoint(pose, runtime);
    }
    if (_externalWriteAtBoundary != null) {
      final diagnostic = _externalWriteAtBoundary!;
      _externalWriteAtBoundary = null;
      throw SceneLocomotionException(<Diagnostic>[
        diagnostic,
      ], message: 'External write detected on a controlled joint.');
    }
    _verifyNoExternalWrites(throwOnConflict: true);
    for (var runtime = 0; runtime < jointCount; runtime++) {
      _writeNodeTrs(_joints[runtime].node, _stagedTrs, runtime * 10);
      _lastAppliedTrs.setRange(
        runtime * 10,
        runtime * 10 + 10,
        _stagedTrs,
        runtime * 10,
      );
    }
    _hasCommittedPose = true;
    _commitCount += 1;
    _windowCommits += 1;
  }

  /// Restores every controlled joint to its saved original local transform.
  ///
  /// Does not detach the binding or change [commitCount]. The restored state
  /// becomes the reference for the next external-write check, and a later
  /// [rebind] leaves a fresh model at rest rather than restoring a stale pose.
  void resetToRest() {
    _requireAttached('resetToRest');
    for (var runtime = 0; runtime < _joints.length; runtime++) {
      _writeNodeTrs(_joints[runtime].node, _restTrs, runtime * 10);
      _lastAppliedTrs.setRange(
        runtime * 10,
        runtime * 10 + 10,
        _restTrs,
        runtime * 10,
      );
    }
    _hasCommittedPose = false;
    _externalWriteAtBoundary = null;
    _restResetCount += 1;
  }

  /// Hot-swaps the controlled model to [newModelRoot] built from the same
  /// compatible rig.
  ///
  /// Resolves and validates the new model completely before changing any
  /// state: a missing joint, an ownership conflict or a rig whose scene parent
  /// topology or rest data fails [SkeletonDefinition.compareCompatibility]
  /// throws `binding.rebind_fingerprint_mismatch` (plus the compatibility
  /// diagnostics) / `binding.ownership_conflict` and leaves the current model,
  /// ownership and pose untouched. On success the
  /// old joint nodes are released (no later commit can write them), the new
  /// nodes are claimed, their original transforms are saved as rest, and the
  /// last committed pose (if any) is reapplied to the new joint tree.
  void rebind(Node newModelRoot) {
    _requireAttached('rebind');
    if (identical(newModelRoot, _modelRoot)) return;
    final resolved = _resolveModel(newModelRoot, _skeleton, _jointOverrides);
    final newRest = Float64List(resolved.nodes.length * 10);
    for (var runtime = 0; runtime < resolved.nodes.length; runtime++) {
      _readNodeTrs(resolved.nodes[runtime], newRest, runtime * 10);
    }
    final diagnostics = <Diagnostic>[
      ..._rigCompatibilityDiagnostics(
        _skeleton,
        resolved.nodes,
        failureCode: 'binding.rebind_fingerprint_mismatch',
        failureMessage:
            'Replacement model "${newModelRoot.name}" is not directly '
            'compatible with skeleton "$_skeletonFingerprint" (expected model '
            'fingerprint $_modelFingerprint).',
        contextRemediation:
            'Rebind a model with the same rig topology and rest pose, or keep '
            'the current binding and retarget instead.',
      ),
    ];
    _checkOwnership(resolved.nodes, self: this, diagnostics: diagnostics);
    if (diagnostics.isNotEmpty) {
      throw SceneLocomotionException(
        diagnostics,
        message:
            'Rebind to "${newModelRoot.name}" failed; current binding is '
            'unchanged.',
      );
    }

    final previousIds = <Node>{for (final joint in _joints) joint.node};
    final nextIds = <Node>{...resolved.nodes};
    for (final node in previousIds) {
      if (!nextIds.contains(node) && identical(_owner[node]?.binding, this)) {
        _owner[node]?.binding = null;
      }
    }
    final previousPose = Float64List.fromList(_lastAppliedTrs);
    final hadPose = _hasCommittedPose;
    final joints = <_JointBinding>[
      for (var runtime = 0; runtime < resolved.nodes.length; runtime++)
        _JointBinding(
          runtimeIndex: runtime,
          node: resolved.nodes[runtime],
          scenePath: resolved.paths[runtime]!,
        ),
    ];
    _joints = joints;
    _modelRoot = newModelRoot;
    _restTrs.setAll(0, newRest);
    _lastAppliedTrs.setAll(0, newRest);
    _claimOwnership();
    _rebindCount += 1;
    _externalWriteAtBoundary = null;
    if (hadPose) {
      for (var runtime = 0; runtime < _joints.length; runtime++) {
        _writeNodeTrs(_joints[runtime].node, previousPose, runtime * 10);
        _lastAppliedTrs.setRange(
          runtime * 10,
          runtime * 10 + 10,
          previousPose,
          runtime * 10,
        );
      }
      _hasCommittedPose = true;
    } else {
      _hasCommittedPose = false;
    }
  }

  /// Creates an independent binding for [clonedModelRoot], usually obtained
  /// from `modelRoot.clone()`.
  ///
  /// The clone resolves the same joint paths against its own node tree,
  /// validates its scene parent topology and rest data against the binding's
  /// skeleton with [SkeletonDefinition.compareCompatibility] (throwing
  /// `binding.clone_fingerprint_mismatch` plus the compatibility diagnostics
  /// without claiming ownership on mismatch), claims exclusive ownership of
  /// the clone's nodes and starts from the source binding's saved rest
  /// transforms (the cloned nodes are moved to that rest). It shares no mutable pose or transform state with this binding,
  /// so both instances can be posed independently while sharing the same
  /// immutable skeleton and geometry. Pass [scene] to register the clone's
  /// presented-frame listener.
  FlutterSceneBinding clone(Node clonedModelRoot, {Scene? scene}) {
    _requireAttached('clone');
    final resolved = _resolveModel(clonedModelRoot, _skeleton, _jointOverrides);
    final diagnostics = <Diagnostic>[
      ..._rigCompatibilityDiagnostics(
        _skeleton,
        resolved.nodes,
        failureCode: 'binding.clone_fingerprint_mismatch',
        failureMessage:
            'Clone target "${clonedModelRoot.name}" is not directly compatible '
            'with skeleton "$_skeletonFingerprint".',
        contextRemediation:
            'Clone a model tree created from a rest-pose instance of this rig, '
            'or retarget the motion instead of binding it directly.',
      ),
    ];
    _checkOwnership(resolved.nodes, self: null, diagnostics: diagnostics);
    if (diagnostics.isNotEmpty) {
      throw SceneLocomotionException(
        diagnostics,
        message: 'Unable to clone binding onto "${clonedModelRoot.name}".',
      );
    }
    final joints = <_JointBinding>[
      for (var runtime = 0; runtime < resolved.nodes.length; runtime++)
        _JointBinding(
          runtimeIndex: runtime,
          node: resolved.nodes[runtime],
          scenePath: resolved.paths[runtime]!,
        ),
    ];
    final clone = FlutterSceneBinding._(
      modelRoot: clonedModelRoot,
      skeleton: _skeleton,
      jointOverrides: _jointOverrides,
      scene: scene,
      joints: joints,
      restTrs: Float64List.fromList(_restTrs),
      lastAppliedTrs: Float64List.fromList(_restTrs),
      modelFingerprint: _modelFingerprint,
      skeletonFingerprint: _skeletonFingerprint,
    );
    clone._claimOwnership();
    for (var runtime = 0; runtime < joints.length; runtime++) {
      _writeNodeTrs(joints[runtime].node, _restTrs, runtime * 10);
    }
    return clone;
  }

  /// Restores the model's original joint transforms and releases ownership.
  ///
  /// Idempotent. After detach, [isAttached] is `false` and any further
  /// [commitPose], [resetToRest], [rebind] or [clone] throws
  /// `binding.detached`. A detached binding registered with a scene is
  /// removed from its tick listeners.
  @override
  void detach() {
    if (!_attached) return;
    for (var runtime = 0; runtime < _joints.length; runtime++) {
      _writeNodeTrs(_joints[runtime].node, _restTrs, runtime * 10);
      _lastAppliedTrs.setRange(
        runtime * 10,
        runtime * 10 + 10,
        _restTrs,
        runtime * 10,
      );
    }
    for (final joint in _joints) {
      if (identical(_owner[joint.node]?.binding, this)) {
        _owner[joint.node]!.binding = null;
      }
    }
    _scene?.removeTickListener(this);
    _attached = false;
    _windowCommits = 0;
    _externalWriteAtBoundary = null;
    _hasCommittedPose = false;
  }

  /// Presented-frame boundary called by [Scene]'s tick (or directly by a
  /// headless driver).
  ///
  /// Closes the commit window opened since the previous boundary. If one or
  /// more [commitPose] calls occurred while the model was effectively visible
  /// and mounted, exactly one [BindingCommitRecord] is logged for the frame;
  /// hidden or unmounted windows are counted and suppressed. External writes
  /// to controlled joints are noted without throwing inside the render tick
  /// and surface on the next [commitPose].
  @override
  void beforeTick(double deltaSeconds) {
    if (!_attached) return;
    if (_windowCommits > 0) {
      final visible = _isEffectivelyVisible();
      final mounted = _isMounted();
      final conflict = _verifyNoExternalWrites(
        throwOnConflict: false,
        rememberForNextCommit: true,
      );
      if (conflict) {
        _conflictWindowCount += 1;
      } else if (visible && mounted) {
        _commitLog.add(
          BindingCommitRecord(
            frame: _frameIndex,
            commitsInWindow: _windowCommits,
            jointCount: _joints.length,
            poseDigest: _digestTrs(_lastAppliedTrs),
            visible: visible,
            mounted: mounted,
          ),
        );
        _presentedCommitCount += 1;
      } else if (!visible) {
        _hiddenWindowCount += 1;
      } else {
        _unmountedWindowCount += 1;
      }
    }
    _windowCommits = 0;
    _frameIndex += 1;
  }

  // ---------------------------------------------------------------- internals

  void _claimOwnership() {
    for (final joint in _joints) {
      _owner[joint.node] = _OwnerBox(this);
    }
  }

  bool _isEffectivelyVisible() {
    for (
      Node? current = _modelRoot;
      current != null;
      current = current.parent
    ) {
      if (!current.visible) return false;
    }
    return true;
  }

  bool _isMounted() {
    final scene = _scene;
    if (scene == null) return true;
    var node = _modelRoot;
    while (true) {
      if (identical(node, scene.root)) return true;
      final parent = node.parent;
      if (parent == null) return false;
      node = parent;
    }
  }

  void _requireAttached(String operation) {
    if (_attached) return;
    _throwBinding(
      'binding.detached',
      'Cannot $operation a detached FlutterSceneBinding for skeleton '
          '"$_skeletonFingerprint".',
      resourceId: _skeletonFingerprint,
      remediation:
          'Create a new FlutterSceneBinding.bind(...) for the model; detach '
          'is terminal for this binding.',
    );
  }

  void _stagePoseJoint(PoseBuffer pose, int runtime) {
    final t = runtime * 3;
    final r = runtime * 4;
    final s = runtime * 3;
    final tx = pose.translations[t];
    final ty = pose.translations[t + 1];
    final tz = pose.translations[t + 2];
    final qx = pose.rotations[r];
    final qy = pose.rotations[r + 1];
    final qz = pose.rotations[r + 2];
    final qw = pose.rotations[r + 3];
    final sx = pose.scales[s];
    final sy = pose.scales[s + 1];
    final sz = pose.scales[s + 2];
    if (!tx.isFinite ||
        !ty.isFinite ||
        !tz.isFinite ||
        !qx.isFinite ||
        !qy.isFinite ||
        !qz.isFinite ||
        !qw.isFinite ||
        !sx.isFinite ||
        !sy.isFinite ||
        !sz.isFinite) {
      _throwBinding(
        'binding.non_finite_pose',
        'Pose joint "$runtime" contains a non-finite TRS component.',
        resourceId: _skeletonFingerprint,
        nodeId: runtime < _joints.length ? _joints[runtime].scenePath : null,
        fieldPath: 'pose.joints[$runtime]',
        remediation:
            'Clear the pose to the rest reference or remove the '
            'non-finite sample before committing.',
      );
    }
    final norm = math.sqrt(qx * qx + qy * qy + qz * qz + qw * qw);
    if (!norm.isFinite || norm < 1e-12) {
      _throwBinding(
        'binding.invalid_rotation',
        'Pose joint "$runtime" has a zero-length or non-finite quaternion.',
        resourceId: _skeletonFingerprint,
        nodeId: runtime < _joints.length ? _joints[runtime].scenePath : null,
        fieldPath: 'pose.joints[$runtime].rotation',
        remediation: 'Supply a unit quaternion (x, y, z, w).',
      );
    }
    final offset = runtime * 10;
    _stagedTrs[offset] = tx;
    _stagedTrs[offset + 1] = ty;
    _stagedTrs[offset + 2] = tz;
    _stagedTrs[offset + 3] = qx / norm;
    _stagedTrs[offset + 4] = qy / norm;
    _stagedTrs[offset + 5] = qz / norm;
    _stagedTrs[offset + 6] = qw / norm;
    _stagedTrs[offset + 7] = sx;
    _stagedTrs[offset + 8] = sy;
    _stagedTrs[offset + 9] = sz;
  }

  /// Checks that every controlled node still holds the transforms this
  /// binding last wrote (or its saved rest before the first commit).
  ///
  /// Any difference means another writer (usually an overlapping engine
  /// animation clip advanced by the scene tick, an external [AnimationPlayer]
  /// or a direct node edit) took control of a joint.
  bool _verifyNoExternalWrites({
    required bool throwOnConflict,
    bool rememberForNextCommit = false,
  }) {
    final diagnostics = <Diagnostic>[];
    for (var runtime = 0; runtime < _joints.length; runtime++) {
      final joint = _joints[runtime];
      _readNodeTrs(joint.node, _currentTrs, 0);
      final offset = runtime * 10;
      if (_trsDiffer(_currentTrs, 0, _lastAppliedTrs, offset)) {
        diagnostics.add(
          Diagnostic(
            stage: _bindingStage,
            code: 'binding.external_transform_write',
            severity: DiagnosticSeverity.error,
            message:
                'Controlled joint "${_skeleton[joint.runtimeIndex].id}" at '
                '"${joint.scenePath}" was modified outside this binding. Stop '
                'overlapping engine animation clips and other writers on the '
                'bound nodes before committing.',
            resourceId: _skeletonFingerprint,
            nodeId: joint.scenePath,
            fieldPath: 'joints[${joint.runtimeIndex}]',
            remediation:
                'Remove or stop engine clips bound to the model '
                '(Node.removeAnimationClip / do not play clips on the visible '
                'model) and let one FlutterSceneBinding own the joint '
                'transforms.',
          ),
        );
      }
    }
    if (diagnostics.isEmpty) return false;
    if (rememberForNextCommit) {
      _externalWriteAtBoundary ??= diagnostics.first;
    }
    if (throwOnConflict) {
      throw SceneLocomotionException(
        diagnostics,
        message: 'External write detected on controlled joints.',
      );
    }
    return true;
  }

  void _throwBinding(
    String code,
    String message, {
    String? resourceId,
    String? nodeId,
    String? fieldPath,
    String? remediation,
  }) {
    throw SceneLocomotionException(<Diagnostic>[
      Diagnostic(
        stage: _bindingStage,
        code: code,
        severity: DiagnosticSeverity.error,
        message: message,
        resourceId: resourceId,
        nodeId: nodeId,
        fieldPath: fieldPath,
        remediation: remediation,
      ),
    ], message: message);
  }

  // ------------------------------------------------------------ static helpers

  static _ResolvedModel _resolveModel(
    Node modelRoot,
    SkeletonDefinition skeleton,
    Map<int, String> jointOverrides,
  ) {
    final candidates = _collectCandidatePaths(modelRoot);
    final mapping = skeleton.mapScenePaths(
      candidates.keys,
      overrides: jointOverrides,
    );
    final diagnostics = <Diagnostic>[];
    for (final runtime in mapping.missingJoints) {
      final expected = jointOverrides[runtime] ?? skeleton[runtime].path;
      diagnostics.add(
        Diagnostic(
          stage: _bindingStage,
          code: 'binding.missing_joint',
          severity: DiagnosticSeverity.error,
          message:
              'No node under "${modelRoot.name}" matches joint '
              '"${skeleton[runtime].id}" path "$expected".',
          resourceId: skeleton.fingerprint,
          nodeId: expected,
          fieldPath: 'joints[$runtime].path',
          remediation:
              'Bind the loaded model whose node paths match the skeleton. The '
              'model root itself is placement and is never controlled; pass a '
              'parent node as modelRoot if the skeleton root is the model '
              'root.',
        ),
      );
    }
    final nodes = <Node?>[]..length = skeleton.jointCount;
    for (var runtime = 0; runtime < skeleton.jointCount; runtime++) {
      final path = mapping.jointPaths[runtime];
      if (path == null) continue;
      final matches = candidates[path]!;
      if (matches.length > 1) {
        diagnostics.add(
          Diagnostic(
            stage: _bindingStage,
            code: 'binding.ambiguous_joint_path',
            severity: DiagnosticSeverity.error,
            message:
                'Joint "${skeleton[runtime].id}" path "$path" matches '
                '${matches.length} scene nodes; duplicate display paths never '
                'select the first node.',
            resourceId: skeleton.fingerprint,
            nodeId: path,
            fieldPath: 'joints[$runtime].path',
            remediation:
                'Rename duplicate nodes or supply an explicit full path in '
                'jointOverrides for this runtime joint.',
          ),
        );
        continue;
      }
      nodes[runtime] = matches.single;
    }
    final seen = <Node, int>{};
    for (var runtime = 0; runtime < skeleton.jointCount; runtime++) {
      final node = nodes[runtime];
      if (node == null) continue;
      final earlier = seen[node];
      if (earlier != null) {
        diagnostics.add(
          Diagnostic(
            stage: _bindingStage,
            code: 'binding.duplicate_joint_node',
            severity: DiagnosticSeverity.error,
            message:
                'Joints $earlier and $runtime resolve to the same node '
                '"${mapping.jointPaths[runtime]}"; one node cannot represent '
                'two joints.',
            resourceId: skeleton.fingerprint,
            nodeId: mapping.jointPaths[runtime],
            fieldPath: 'joints[$runtime].path',
            remediation:
                'Map each runtime joint to a distinct scene node path.',
          ),
        );
      } else {
        seen[node] = runtime;
      }
    }
    if (diagnostics.isNotEmpty) {
      throw SceneLocomotionException(
        diagnostics,
        message: 'Unable to resolve skeleton joints on "${modelRoot.name}".',
      );
    }
    return _ResolvedModel(
      paths: <int, String>{
        for (final entry in mapping.jointPaths.entries) entry.key: entry.value,
      },
      nodes: <Node>[for (final node in nodes) node!],
    );
  }

  /// Scene path candidates for every descendant of [modelRoot].
  ///
  /// Both the path relative to [modelRoot] (`Rig/Hips`) and the path that
  /// starts with [modelRoot]'s name (`root/Rig/Hips`) are offered so either
  /// skeleton path convention resolves against one node tree. [modelRoot]
  /// itself is excluded so placement transforms are never controlled.
  static Map<String, List<Node>> _collectCandidatePaths(Node modelRoot) {
    final candidates = <String, List<Node>>{};
    void visit(Node node, List<String> segments) {
      final relative = segments.join('/');
      final names = <String>[
        relative,
        if (modelRoot.name.isNotEmpty) '${modelRoot.name}/$relative',
      ];
      for (final path in names) {
        final bucket = candidates.putIfAbsent(path, () => <Node>[]);
        if (!bucket.contains(node)) bucket.add(node);
      }
      for (final child in node.children) {
        visit(child, <String>[...segments, child.name]);
      }
    }

    for (final child in modelRoot.children) {
      visit(child, <String>[child.name]);
    }
    return candidates;
  }

  static void _checkOwnership(
    List<Node> nodes, {
    required FlutterSceneBinding? self,
    required List<Diagnostic> diagnostics,
  }) {
    for (final node in nodes) {
      final owner = _owner[node]?.binding;
      if (owner != null && !identical(owner, self)) {
        diagnostics.add(
          Diagnostic(
            stage: _bindingStage,
            code: 'binding.ownership_conflict',
            severity: DiagnosticSeverity.error,
            message:
                'Node "${node.name}" is already controlled by another '
                'FlutterSceneBinding in this package.',
            nodeId: node.name,
            remediation:
                'Detach the existing binding or bind an unowned model/clone. '
                'Controlled transforms have exactly one owner.',
          ),
        );
      }
    }
  }

  static void _readNodeTrs(Node node, Float64List out, int offset) {
    final p = node.position;
    out[offset] = p.x;
    out[offset + 1] = p.y;
    out[offset + 2] = p.z;
    final r = node.rotation;
    out[offset + 3] = r.x;
    out[offset + 4] = r.y;
    out[offset + 5] = r.z;
    out[offset + 6] = r.w;
    final s = node.scale;
    out[offset + 7] = s.x;
    out[offset + 8] = s.y;
    out[offset + 9] = s.z;
  }

  /// Writes one node's local TRS through the documented public setters.
  ///
  /// Rotation is assigned first so a matrix-authored node gets an authored
  /// decomposition before translation and scale are written; every setter
  /// marks the node's world transform, bounds and render items stale.
  static void _writeNodeTrs(Node node, Float64List source, int offset) {
    final rotation = node.rotation;
    rotation.setValues(
      source[offset + 3],
      source[offset + 4],
      source[offset + 5],
      source[offset + 6],
    );
    node.rotation = rotation;
    final position = node.position;
    position.setValues(source[offset], source[offset + 1], source[offset + 2]);
    node.position = position;
    final scale = node.scale;
    scale.setValues(source[offset + 7], source[offset + 8], source[offset + 9]);
    node.scale = scale;
  }

  static bool _trsDiffer(
    Float64List a,
    int aOffset,
    Float64List b,
    int bOffset,
  ) {
    for (var i = 0; i < 3; i++) {
      if ((a[aOffset + i] - b[bOffset + i]).abs() > kBindingWriteTolerance) {
        return true;
      }
    }
    // Rotation is sign-ambiguous: q and -q are the same rotation, so compare
    // the rotation block with the sign aligned by their dot product.
    var dot = 0.0;
    for (var i = 3; i < 7; i++) {
      dot += a[aOffset + i] * b[bOffset + i];
    }
    final sign = dot < 0 ? -1.0 : 1.0;
    for (var i = 3; i < 7; i++) {
      final delta = (a[aOffset + i] * sign - b[bOffset + i]).abs();
      if (delta > kBindingWriteTolerance) return true;
    }
    for (var i = 7; i < 10; i++) {
      if ((a[aOffset + i] - b[bOffset + i]).abs() > kBindingWriteTolerance) {
        return true;
      }
    }
    return false;
  }

  /// Derives the scene joint parent topology (nearest controlled joint
  /// ancestor of each joint node) and rest TRS from the resolved nodes, then
  /// compares the result against [skeleton] with
  /// [SkeletonDefinition.compareCompatibility].
  ///
  /// A skeleton whose parent or rest data differs from the loaded scene
  /// hierarchy fails direct binding with the compatibility diagnostics (which
  /// carry retargeting remediation), even when every joint path and local rest
  /// value still resolves.
  static List<Diagnostic> _rigCompatibilityDiagnostics(
    SkeletonDefinition skeleton,
    List<Node> nodes, {
    String? failureCode,
    String? failureMessage,
    String? contextRemediation,
  }) {
    final runtimeByNode = Map<Node, int>.identity();
    for (var runtime = 0; runtime < nodes.length; runtime++) {
      runtimeByNode[nodes[runtime]] = runtime;
    }
    final inputs = <SkeletonJointInput>[];
    for (var runtime = 0; runtime < nodes.length; runtime++) {
      final node = nodes[runtime];
      int? sceneParent;
      for (
        Node? current = node.parent;
        current != null;
        current = current.parent
      ) {
        final parentRuntime = runtimeByNode[current];
        if (parentRuntime != null) {
          sceneParent = parentRuntime;
          break;
        }
      }
      final joint = skeleton[runtime];
      final t = node.position;
      final r = node.rotation;
      final s = node.scale;
      inputs.add(
        SkeletonJointInput(
          id: joint.id,
          name: joint.name,
          path: joint.path,
          parentId: sceneParent == null ? null : skeleton[sceneParent].id,
          restTranslation: <double>[t.x, t.y, t.z],
          restRotation: <double>[r.x, r.y, r.z, r.w],
          restScale: <double>[s.x, s.y, s.z],
          tags: joint.tags,
        ),
      );
    }
    final modelSkeleton = SkeletonDefinition.build(joints: inputs);
    final report = skeleton.compareCompatibility(modelSkeleton);
    if (report.compatible) return const <Diagnostic>[];
    if (failureCode == null) return report.diagnostics;
    return <Diagnostic>[
      Diagnostic(
        stage: _bindingStage,
        code: failureCode,
        severity: DiagnosticSeverity.error,
        message:
            failureMessage ??
            'Model rig is not directly compatible with skeleton '
                '"${skeleton.fingerprint}".',
        resourceId: skeleton.fingerprint,
        remediation:
            contextRemediation ??
            'Bind a model built from the same rig fingerprint, or retarget '
                'the motion to this rig instead of binding it directly.',
      ),
      ...report.diagnostics,
    ];
  }

  static String _fingerprintModel(Map<int, String> paths, Float64List restTrs) {
    final bytes = <int>[];
    for (var runtime = 0; runtime < paths.length; runtime++) {
      final path = paths[runtime] ?? '';
      for (final unit in path.codeUnits) {
        bytes.add(unit & 0xff);
        bytes.add((unit >> 8) & 0xff);
      }
      bytes.add(0);
      final offset = runtime * 10;
      for (var i = 0; i < 10; i++) {
        var value = restTrs[offset + i];
        if (i >= 3 && i < 7 && restTrs[offset + 6] < 0) {
          value = -value;
        }
        final quantized = (value * 1e6).round();
        bytes.add(quantized & 0xff);
        bytes.add((quantized >> 8) & 0xff);
        bytes.add((quantized >> 16) & 0xff);
        bytes.add((quantized >> 24) & 0xff);
      }
    }
    return _hexHash(bytes);
  }

  static String _digestTrs(Float64List trs) {
    final bytes = <int>[];
    for (var runtime = 0; runtime < trs.length ~/ 10; runtime++) {
      final offset = runtime * 10;
      for (var i = 0; i < 10; i++) {
        var value = trs[offset + i];
        if (i >= 3 && i < 7 && trs[offset + 6] < 0) {
          value = -value;
        }
        final quantized = (value * 1e6).round();
        bytes.add(quantized & 0xff);
        bytes.add((quantized >> 8) & 0xff);
        bytes.add((quantized >> 16) & 0xff);
        bytes.add((quantized >> 24) & 0xff);
      }
    }
    return _hexHash(bytes);
  }

  /// Deterministic portable hash (two rolling hashes modulo 31-bit primes, no
  /// 64-bit integer overflow on web).
  static String _hexHash(List<int> bytes) {
    const primeA = 2147483647;
    const primeB = 2147483629;
    var a = 7;
    var b = 11;
    for (final byte in bytes) {
      a = (a * 31 + byte) % primeA;
      b = (b * 37 + byte) % primeB;
    }
    return a.toRadixString(16).padLeft(8, '0') +
        b.toRadixString(16).padLeft(8, '0');
  }
}
