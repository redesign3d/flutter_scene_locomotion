/// Reusable local-space and component-space pose storage.
///
/// Layout is fixed per [SkeletonDefinition] and contiguous:
/// * `translations`: `3 * jointCount` doubles `[x, y, z]` per joint.
/// * `rotations`: `4 * jointCount` doubles `[x, y, z, w]` unit quaternions.
/// * `scales`: `3 * jointCount` doubles per joint.
/// * `authoredChannels`: one byte per joint, bit 1 = translation, bit 2 =
///   rotation, bit 4 = scale.
///
/// Joint order is the skeleton's canonical parent-first runtime order.
///
/// Aliasing rules for [PoseBuffer.toComponentSpace] and
/// [PoseBuffer.fromComponentSpace]:
/// * The input buffer is read-only for the duration of the call.
/// * `output` may be the same buffer as the input; intermediates live in the
///   output's own [PoseScratch], so live input values are never corrupted.
/// * Each [PoseBuffer] owns its scratch arrays; a call never allocates and
///   never writes any buffer other than `output`.
/// * Two concurrent readers may share one input as long as they write to
///   distinct outputs.
/// * Conversions are atomic: if a diagnostic is thrown, `output` is unchanged.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../core/diagnostics.dart';
import '../skeleton/skeleton_definition.dart';
import 'pose_math.dart';

const String _poseStage = 'pose';

/// Instance-owned scratch arrays sized once for a skeleton.
///
/// Every [PoseBuffer] owns one [PoseScratch]. Conversions reuse these arrays
/// instead of allocating, and expose the storage so allocation/reuse checks
/// can compare array identities. Callers must not read or mutate the fields
/// between conversions; their contents are overwritten on each call.
final class PoseScratch {
  PoseScratch(this.skeleton)
    : jointCount = skeleton.jointCount,
      componentMatrices = Float64List(skeleton.jointCount * 16),
      decomposedTrs = Float64List(skeleton.jointCount * 10),
      tempMatrix = Float64List(16),
      inverseMatrix = Float64List(16),
      localMatrix = Float64List(16);

  final SkeletonDefinition skeleton;
  final int jointCount;

  /// Cached component-space matrices, 16 column-major doubles per joint.
  final Float64List componentMatrices;

  /// Decomposed TRS per joint: `[tx, ty, tz, qx, qy, qz, qw, sx, sy, sz]`.
  final Float64List decomposedTrs;

  /// Single local matrix used while composing component matrices.
  final Float64List tempMatrix;

  /// Inverse parent component matrix used by component-to-local conversion.
  final Float64List inverseMatrix;

  /// Single local matrix used by component-to-local conversion.
  final Float64List localMatrix;

  /// Total bytes held by this scratch.
  int get byteLength =>
      componentMatrices.lengthInBytes +
      decomposedTrs.lengthInBytes +
      tempMatrix.lengthInBytes +
      inverseMatrix.lengthInBytes +
      localMatrix.lengthInBytes;
}

/// Mutable pose with fixed typed-array layout and an owned scratch buffer.
///
/// A new buffer starts at the skeleton rest reference with no authored
/// channels. Calling [resetToReference] restores that exact reference and
/// clears authored-channel bits, so missing tracks never see stale values.
final class PoseBuffer {
  PoseBuffer(this.skeleton)
    : jointCount = skeleton.jointCount,
      translations = Float64List(skeleton.jointCount * 3),
      rotations = Float64List(skeleton.jointCount * 4),
      scales = Float64List(skeleton.jointCount * 3),
      authoredChannels = Uint8List(skeleton.jointCount),
      scratch = PoseScratch(skeleton) {
    resetToReference();
  }

  /// Authored-channel bit for translation.
  static const int translationChannel = 1;

  /// Authored-channel bit for rotation.
  static const int rotationChannel = 2;

  /// Authored-channel bit for scale.
  static const int scaleChannel = 4;

  /// All three authored-channel bits.
  static const int allChannels = 7;

  final SkeletonDefinition skeleton;
  final int jointCount;

  /// Local translations, `[x, y, z]` per joint.
  final Float64List translations;

  /// Local rotations, `[x, y, z, w]` per joint.
  final Float64List rotations;

  /// Local scales, `[x, y, z]` per joint.
  final Float64List scales;

  /// Per-joint authored channel bits (`1` translation, `2` rotation, `4`
  /// scale).
  final Uint8List authoredChannels;

  /// Instance-owned scratch storage reused by conversions.
  final PoseScratch scratch;

  int _dirtyStart = 0;
  int _dirtyEnd = 0;

  /// First joint index changed since [clearDirty], or [jointCount] when no
  /// joint is dirty.
  int get dirtyStart => _dirtyStart;

  /// One past the last joint index changed since [clearDirty], or `0` when no
  /// joint is dirty.
  int get dirtyEnd => _dirtyEnd;

  /// Whether any joint changed since [clearDirty].
  bool get hasDirty => _dirtyStart < _dirtyEnd;

  /// Total bytes owned by this pose (arrays plus scratch).
  int get byteLength =>
      translations.lengthInBytes +
      rotations.lengthInBytes +
      scales.lengthInBytes +
      authoredChannels.lengthInBytes +
      scratch.byteLength;

  /// Clears dirty tracking; no joints are dirty afterwards.
  void clearDirty() {
    _dirtyStart = jointCount;
    _dirtyEnd = 0;
  }

  void _markDirty(int joint) {
    if (joint < _dirtyStart) _dirtyStart = joint;
    if (joint + 1 > _dirtyEnd) _dirtyEnd = joint + 1;
  }

  void _markAllDirty() {
    _dirtyStart = 0;
    _dirtyEnd = jointCount;
  }

  void _checkJoint(int joint) {
    RangeError.checkValidIndex(joint, skeleton.joints, 'joint');
  }

  static void _requireFinite(double value, String name, int joint) {
    if (!value.isFinite) {
      throw ArgumentError.value(value, name, 'must be finite (joint $joint)');
    }
  }

  /// Resets every joint to the skeleton's local rest TRS and clears authored
  /// channel bits.
  void resetToReference() {
    for (var j = 0; j < jointCount; j++) {
      final joint = skeleton[j];
      translations.setAll(j * 3, joint.restTranslation);
      rotations.setAll(j * 4, joint.restRotation);
      scales.setAll(j * 3, joint.restScale);
    }
    authoredChannels.fillRange(0, jointCount, 0);
    _markAllDirty();
  }

  /// Resets every joint to identity local TRS (`[0,0,0]`, `[0,0,0,1]`,
  /// `[1,1,1]`) and clears authored channel bits.
  ///
  /// The skeleton rest pose remains the canonical reference used by
  /// [resetToReference]; this is an explicit identity-local reset.
  void setIdentityReference() {
    for (var j = 0; j < jointCount; j++) {
      final t = j * 3;
      translations[t] = 0;
      translations[t + 1] = 0;
      translations[t + 2] = 0;
      final r = j * 4;
      rotations[r] = 0;
      rotations[r + 1] = 0;
      rotations[r + 2] = 0;
      rotations[r + 3] = 1;
      scales[t] = 1;
      scales[t + 1] = 1;
      scales[t + 2] = 1;
    }
    authoredChannels.fillRange(0, jointCount, 0);
    _markAllDirty();
  }

  /// Clears all authored-channel bits without touching TRS values.
  void clearAuthoredChannels() {
    authoredChannels.fillRange(0, jointCount, 0);
    _markAllDirty();
  }

  /// Copies every array and authored-channel bit from [other].
  ///
  /// Buffers must target skeletons with the same fingerprint and joint count.
  /// Copying a buffer onto itself is a no-op.
  void copyFrom(PoseBuffer other) {
    if (identical(other, this)) return;
    _requireCompatible(other);
    translations.setAll(0, other.translations);
    rotations.setAll(0, other.rotations);
    scales.setAll(0, other.scales);
    authoredChannels.setAll(0, other.authoredChannels);
    _markAllDirty();
  }

  void _requireCompatible(PoseBuffer other) {
    if (other.jointCount != jointCount ||
        other.skeleton.fingerprint != skeleton.fingerprint) {
      throw ArgumentError.value(
        other.skeleton.fingerprint,
        'other',
        'pose buffer skeleton must match "${skeleton.fingerprint}" with '
            '$jointCount '
            'joints',
      );
    }
  }

  /// Writes a local translation and marks the translation channel authored.
  void setTranslation(int joint, double x, double y, double z) {
    _checkJoint(joint);
    _requireFinite(x, 'x', joint);
    _requireFinite(y, 'y', joint);
    _requireFinite(z, 'z', joint);
    final o = joint * 3;
    translations[o] = x;
    translations[o + 1] = y;
    translations[o + 2] = z;
    authoredChannels[joint] |= translationChannel;
    _markDirty(joint);
  }

  /// Writes a local rotation, normalizing `[x, y, z, w]`, and marks the
  /// rotation channel authored.
  ///
  /// Throws [ArgumentError] for non-finite components or a zero-length
  /// quaternion (magnitude at most 1e-12).
  void setRotation(int joint, double x, double y, double z, double w) {
    _checkJoint(joint);
    _requireFinite(x, 'x', joint);
    _requireFinite(y, 'y', joint);
    _requireFinite(z, 'z', joint);
    _requireFinite(w, 'w', joint);
    final largest = math.max(
      math.max(x.abs(), y.abs()),
      math.max(z.abs(), w.abs()),
    );
    if (largest <= 1e-12) {
      throw ArgumentError(
        'Rotation quaternion for joint $joint must have non-zero length',
      );
    }
    final sx = x / largest;
    final sy = y / largest;
    final sz = z / largest;
    final sw = w / largest;
    final inv = 1.0 / math.sqrt(sx * sx + sy * sy + sz * sz + sw * sw);
    final o = joint * 4;
    rotations[o] = sx * inv;
    rotations[o + 1] = sy * inv;
    rotations[o + 2] = sz * inv;
    rotations[o + 3] = sw * inv;
    authoredChannels[joint] |= rotationChannel;
    _markDirty(joint);
  }

  /// Writes a local scale and marks the scale channel authored.
  ///
  /// Zero scale is representable locally; component-space conversion reports a
  /// singular-transform diagnostic when it cannot be inverted or decomposed.
  void setScale(int joint, double x, double y, double z) {
    _checkJoint(joint);
    _requireFinite(x, 'x', joint);
    _requireFinite(y, 'y', joint);
    _requireFinite(z, 'z', joint);
    final o = joint * 3;
    scales[o] = x;
    scales[o + 1] = y;
    scales[o + 2] = z;
    authoredChannels[joint] |= scaleChannel;
    _markDirty(joint);
  }

  /// Writes translation, normalized rotation and scale for one joint and marks
  /// all three channels authored. Validates every value before writing.
  void setJointTRS(
    int joint,
    double tx,
    double ty,
    double tz,
    double qx,
    double qy,
    double qz,
    double qw,
    double sx,
    double sy,
    double sz,
  ) {
    _checkJoint(joint);
    _requireFinite(tx, 'tx', joint);
    _requireFinite(ty, 'ty', joint);
    _requireFinite(tz, 'tz', joint);
    _requireFinite(qx, 'qx', joint);
    _requireFinite(qy, 'qy', joint);
    _requireFinite(qz, 'qz', joint);
    _requireFinite(qw, 'qw', joint);
    _requireFinite(sx, 'sx', joint);
    _requireFinite(sy, 'sy', joint);
    _requireFinite(sz, 'sz', joint);
    final largest = math.max(
      math.max(qx.abs(), qy.abs()),
      math.max(qz.abs(), qw.abs()),
    );
    if (largest <= 1e-12) {
      throw ArgumentError(
        'Rotation quaternion for joint $joint must have non-zero length',
      );
    }
    final ax = qx / largest;
    final ay = qy / largest;
    final az = qz / largest;
    final aw = qw / largest;
    final inv = 1.0 / math.sqrt(ax * ax + ay * ay + az * az + aw * aw);
    final t = joint * 3;
    translations[t] = tx;
    translations[t + 1] = ty;
    translations[t + 2] = tz;
    final r = joint * 4;
    rotations[r] = ax * inv;
    rotations[r + 1] = ay * inv;
    rotations[r + 2] = az * inv;
    rotations[r + 3] = aw * inv;
    scales[t] = sx;
    scales[t + 1] = sy;
    scales[t + 2] = sz;
    authoredChannels[joint] |= allChannels;
    _markDirty(joint);
  }

  /// Reads a local translation into `out[0..3)`.
  void getTranslation(int joint, List<double> out) {
    _checkJoint(joint);
    _checkOut(out, 3);
    final o = joint * 3;
    out[0] = translations[o];
    out[1] = translations[o + 1];
    out[2] = translations[o + 2];
  }

  /// Reads a local rotation into `out[0..4)`.
  void getRotation(int joint, List<double> out) {
    _checkJoint(joint);
    _checkOut(out, 4);
    final o = joint * 4;
    out[0] = rotations[o];
    out[1] = rotations[o + 1];
    out[2] = rotations[o + 2];
    out[3] = rotations[o + 3];
  }

  /// Reads a local scale into `out[0..3)`.
  void getScale(int joint, List<double> out) {
    _checkJoint(joint);
    _checkOut(out, 3);
    final o = joint * 3;
    out[0] = scales[o];
    out[1] = scales[o + 1];
    out[2] = scales[o + 2];
  }

  static void _checkOut(List<double> out, int count) {
    if (out.length < count) {
      throw ArgumentError.value(
        out.length,
        'out',
        'needs at least $count elements',
      );
    }
  }

  /// Converts this local-space pose to component space (actor-relative world
  /// space) in [output].
  ///
  /// The output may alias this buffer. Missing or non-representable transforms
  /// produce structured diagnostics and leave [output] unchanged:
  /// `pose.nonFiniteInput` for non-finite input arrays, `pose.singular` when a
  /// scale basis is zero-length or the linear basis is not invertible, and
  /// `pose.shear` when nonuniform scale composed with a relative rotation
  /// produces a basis that cannot be represented as TRS.
  void toComponentSpace(PoseBuffer output) {
    _requireCompatible(output);
    _validateFiniteInput('toComponentSpace');
    final mats = output.scratch.componentMatrices;
    final tempMatrix = output.scratch.tempMatrix;
    for (var j = 0; j < jointCount; j++) {
      final parent = skeleton[j].parent;
      final localOffset = j * 16;
      composeTrsMatrixInto(
        translations,
        j * 3,
        rotations,
        j * 4,
        scales,
        j * 3,
        tempMatrix,
        0,
      );
      if (parent < 0) {
        mats.setRange(localOffset, localOffset + 16, tempMatrix);
      } else {
        multiplyMatrix4Into(
          mats,
          parent * 16,
          tempMatrix,
          0,
          mats,
          localOffset,
        );
      }
    }
    _decomposeComponentMatrices(output, operation: 'toComponentSpace');
    _writeDecomposed(output);
  }

  /// Converts this component-space pose back to local space in [output].
  ///
  /// The output may alias this buffer. Component transforms are recomposed to
  /// matrices, each parent inverse is evaluated once and cached, and the
  /// resulting local matrix is decomposed. Non-representable local transforms
  /// (shear created by a nonuniformly scaled parent with a relative rotation)
  /// throw `pose.shear`; a singular ancestor throws `pose.singular`; non-finite
  /// input arrays throw `pose.nonFiniteInput`. [output] is unchanged on throw.
  void fromComponentSpace(PoseBuffer output) {
    _requireCompatible(output);
    _validateFiniteInput('fromComponentSpace');
    final mats = output.scratch.componentMatrices;
    final trs = output.scratch.decomposedTrs;
    for (var j = 0; j < jointCount; j++) {
      composeTrsMatrixInto(
        translations,
        j * 3,
        rotations,
        j * 4,
        scales,
        j * 3,
        mats,
        j * 16,
      );
    }
    final inverseMatrix = output.scratch.inverseMatrix;
    final localMatrix = output.scratch.localMatrix;
    for (var j = 0; j < jointCount; j++) {
      final joint = skeleton[j];
      final parent = joint.parent;
      final target = j * 10;
      if (parent < 0) {
        _copyLocalTrsInto(trs, target, j);
        continue;
      }
      if (!invertMatrix4Into(mats, parent * 16, inverseMatrix, 0)) {
        _throwDiagnostic(
          code: 'pose.singular',
          operation: 'fromComponentSpace',
          joint: joint,
          message:
              'Component transform for parent joint '
              '"${skeleton[parent].id}" of joint "${joint.id}" is singular '
              'and cannot be inverted.',
          remediation:
              'Keep ancestor scales non-zero and finite so local transforms '
              'can be recovered.',
        );
      }
      multiplyMatrix4Into(inverseMatrix, 0, mats, j * 16, localMatrix, 0);
      final issue = decomposeTrsMatrixInto(localMatrix, 0, trs, target);
      if (issue != MatrixDecompositionIssue.none) {
        _throwDecomposition(issue, joint, 'fromComponentSpace');
      }
    }
    _writeDecomposed(output);
  }

  /// Copies local TRS for [joint] into the decomposed scratch slot at [target]
  /// (roots are identical in local and component space).
  void _copyLocalTrsInto(Float64List trs, int target, int joint) {
    final t = joint * 3;
    trs[target] = translations[t];
    trs[target + 1] = translations[t + 1];
    trs[target + 2] = translations[t + 2];
    final r = joint * 4;
    trs[target + 3] = rotations[r];
    trs[target + 4] = rotations[r + 1];
    trs[target + 5] = rotations[r + 2];
    trs[target + 6] = rotations[r + 3];
    trs[target + 7] = scales[t];
    trs[target + 8] = scales[t + 1];
    trs[target + 9] = scales[t + 2];
  }

  void _decomposeComponentMatrices(
    PoseBuffer output, {
    required String operation,
  }) {
    final mats = output.scratch.componentMatrices;
    final trs = output.scratch.decomposedTrs;
    for (var j = 0; j < jointCount; j++) {
      final joint = skeleton[j];
      final target = j * 10;
      if (joint.parent < 0) {
        _copyLocalTrsInto(trs, target, j);
        continue;
      }
      final issue = decomposeTrsMatrixInto(mats, j * 16, trs, target);
      if (issue != MatrixDecompositionIssue.none) {
        _throwDecomposition(issue, joint, operation);
      }
    }
  }

  void _writeDecomposed(PoseBuffer output) {
    final trs = output.scratch.decomposedTrs;
    for (var j = 0; j < jointCount; j++) {
      final s = j * 10;
      final t = j * 3;
      output.translations[t] = trs[s];
      output.translations[t + 1] = trs[s + 1];
      output.translations[t + 2] = trs[s + 2];
      final r = j * 4;
      output.rotations[r] = trs[s + 3];
      output.rotations[r + 1] = trs[s + 4];
      output.rotations[r + 2] = trs[s + 5];
      output.rotations[r + 3] = trs[s + 6];
      output.scales[t] = trs[s + 7];
      output.scales[t + 1] = trs[s + 8];
      output.scales[t + 2] = trs[s + 9];
    }
    output.authoredChannels.setAll(0, authoredChannels);
    output._markAllDirty();
  }

  void _validateFiniteInput(String operation) {
    for (var j = 0; j < jointCount; j++) {
      final joint = skeleton[j];
      for (var c = 0; c < 3; c++) {
        final t = translations[j * 3 + c];
        if (!t.isFinite) {
          _throwNonFinite(operation, joint, j, 'translations', c, t);
        }
        final s = scales[j * 3 + c];
        if (!s.isFinite) {
          _throwNonFinite(operation, joint, j, 'scales', c, s);
        }
      }
      for (var c = 0; c < 4; c++) {
        final r = rotations[j * 4 + c];
        if (!r.isFinite) {
          _throwNonFinite(operation, joint, j, 'rotations', c, r);
        }
      }
    }
  }

  Never _throwNonFinite(
    String operation,
    SkeletonJoint joint,
    int jointIndex,
    String field,
    int component,
    double value,
  ) {
    _throwDiagnostic(
      code: 'pose.nonFiniteInput',
      operation: operation,
      joint: joint,
      message:
          'Joint "${joint.id}" has non-finite $field[$component] = $value.',
      fieldPath: 'joints[$jointIndex].$field[$component]',
      remediation:
          'Sanitize input pose data before converting between local and '
          'component space.',
    );
  }

  Never _throwDecomposition(
    MatrixDecompositionIssue issue,
    SkeletonJoint joint,
    String operation,
  ) {
    switch (issue) {
      case MatrixDecompositionIssue.shear:
        _throwDiagnostic(
          code: 'pose.shear',
          operation: operation,
          joint: joint,
          message:
              'Transform for joint "${joint.id}" is not representable as TRS '
              'because its linear basis is sheared (orthogonality deviation '
              'above ${poseTrsShearTolerance.toStringAsExponential(0)}).',
          remediation:
              'Avoid combining nonuniform scale with a relative rotation '
              'between an ancestor and descendant, or bake the hierarchy so '
              'component transforms have orthonormal scaled bases.',
        );
      case MatrixDecompositionIssue.singular:
        _throwDiagnostic(
          code: 'pose.singular',
          operation: operation,
          joint: joint,
          message:
              'Transform for joint "${joint.id}" is singular and cannot be '
              'represented as TRS.',
          remediation:
              'Keep every scale axis non-zero and the linear basis '
              'invertible.',
        );
      case MatrixDecompositionIssue.notAffine:
        _throwDiagnostic(
          code: 'pose.notAffine',
          operation: operation,
          joint: joint,
          message:
              'Transform for joint "${joint.id}" is not an affine matrix and '
              'cannot be represented as TRS.',
          remediation: 'Use affine transforms with bottom row 0, 0, 0, 1.',
        );
      case MatrixDecompositionIssue.nonFinite:
        _throwDiagnostic(
          code: 'pose.nonFiniteInput',
          operation: operation,
          joint: joint,
          message:
              'Transform for joint "${joint.id}" contains non-finite values.',
          remediation: 'Sanitize input pose data before conversion.',
        );
      case MatrixDecompositionIssue.none:
        throw StateError('No decomposition issue to report.');
    }
  }

  Never _throwDiagnostic({
    required String code,
    required String operation,
    required SkeletonJoint joint,
    required String message,
    required String remediation,
    String? fieldPath,
  }) {
    throw SceneLocomotionException(<Diagnostic>[
      Diagnostic(
        stage: _poseStage,
        code: code,
        severity: DiagnosticSeverity.error,
        message: '$operation: $message',
        resourceId: skeleton.fingerprint,
        nodeId: joint.id,
        fieldPath: fieldPath ?? joint.path,
        remediation: remediation,
      ),
    ], message: 'Pose $operation failed.');
  }
}

/// Fixed-capacity ring buffer of instance-owned poses.
///
/// Slots are allocated once at construction and reset to the skeleton rest
/// reference, so pushing or reading history never allocates and never exposes
/// stale pool memory. Age `0` is the most recent pushed pose, age `1` the one
/// before it. Ages at or beyond [length] return reference-filled slots.
final class PoseHistory {
  PoseHistory(this.skeleton, {int capacity = 2})
    : capacity = capacity,
      _buffers = List<PoseBuffer>.generate(
        capacity,
        (_) => PoseBuffer(skeleton),
        growable: false,
      ) {
    if (capacity < 1) {
      throw ArgumentError.value(capacity, 'capacity', 'must be at least 1');
    }
  }

  final SkeletonDefinition skeleton;
  final int capacity;
  final List<PoseBuffer> _buffers;
  int _length = 0;
  int _writeIndex = -1;

  /// Number of poses pushed since construction or [reset], capped at
  /// [capacity].
  int get length => _length;

  /// Whether any pose has been pushed since construction or [reset].
  bool get isNotEmpty => _length > 0;

  /// Pose at [age] where `0` is the most recent and `1` the previous pose.
  ///
  /// Throws [RangeError] when `age` is outside `0..capacity-1`. With
  /// `capacity == 1`, [previous] returns [current].
  PoseBuffer operator [](int age) {
    if (age < 0 || age >= capacity) {
      throw RangeError.range(age, 0, capacity - 1, 'age');
    }
    final index = (_writeIndex - age) % capacity;
    return _buffers[index];
  }

  /// Most recent pose, or a reference-filled slot before the first push.
  PoseBuffer get current => this[0];

  /// Previous pose, or a reference-filled slot when fewer than two poses were
  /// pushed.
  PoseBuffer get previous => this[capacity >= 2 ? 1 : 0];

  /// Copies [source] into the next slot, reusing its arrays, and returns the
  /// updated [current] slot.
  PoseBuffer push(PoseBuffer source) {
    if (source.jointCount != skeleton.jointCount ||
        source.skeleton.fingerprint != skeleton.fingerprint) {
      throw ArgumentError.value(
        source.skeleton.fingerprint,
        'source',
        'pose history skeleton must match "${skeleton.fingerprint}" with '
            '${skeleton.jointCount} joints',
      );
    }
    final next = (_writeIndex + 1) % capacity;
    _buffers[next].copyFrom(source);
    _writeIndex = next;
    if (_length < capacity) _length++;
    return _buffers[_writeIndex];
  }

  /// Resets every slot to the rest reference and clears history length.
  void reset() {
    for (final buffer in _buffers) {
      buffer.resetToReference();
    }
    _length = 0;
    _writeIndex = -1;
  }
}
