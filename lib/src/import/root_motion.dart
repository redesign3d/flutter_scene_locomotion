/// Root motion extraction for normalized runtime motion clips.
///
/// Operates on the immutable runtime [MotionClip] / [SkeletonDefinition]
/// model in the canonical runtime basis (metres/radians, right-handed, `+Y`
/// up, `-Z` forward, `+X` right). Extraction decomposes the tracked root
/// joint's world transform into:
///
/// * a delta trajectory with rotation about `+Y` (heading, increasing toward
///   `+X` from `-Z`, represented as a right-handed `+Y` rotation of the
///   negative heading) and translation in clip/actor-local axes, stored in
///   [MotionClip.rootTrack] for the `inPlace` and `exportedDelta` policies;
/// * the residual pose retained in the clip tracks.
///
/// The decomposition uses rigid group algebra `W(t) = E(t) * P(t)` where
/// `E(0)` is identity, so `P(t) = E(t)^-1 * W(t)` and recomposing the
/// extracted trajectory over the pose reproduces the original root world
/// transform exactly at every sampled key time. Vertical translation and
/// yaw are only extracted when requested; otherwise they, lateral weight
/// shift and vertical bounce remain in the pose tracks.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import '../animation/motion_clip.dart';
import '../animation/pose_buffer.dart';
import '../animation/pose_math.dart';
import '../core/diagnostics.dart';
import '../skeleton/skeleton_definition.dart';
import 'root_motion_support.dart';

const String _stage = 'import';

/// How the tracked root motion is exposed on the extracted clip.
enum RootMotionPolicy {
  /// Keep authored root motion in the pose tracks; `rootTrack` is preserved
  /// unchanged and the extracted trajectory summary is recorded in metadata.
  preserve,

  /// Strip the selected root components from the pose tracks and store the
  /// extracted delta trajectory in `rootTrack` for host-driven playback.
  inPlace,

  /// Strip the selected root components from the pose tracks and treat the
  /// delta trajectory in `rootTrack` as the authoritative actor displacement.
  exportedDelta,
}

/// Options for [RootMotionExtractor.extract].
final class RootExtractionOptions {
  const RootExtractionOptions({
    this.rootJointId,
    this.hipsJointId,
    this.policy = RootMotionPolicy.inPlace,
    this.extractPlanar = true,
    this.extractVertical = false,
    this.extractYaw = false,
    this.keepLateralWeightShift = true,
    this.planarStartTransform = const <double>[],
  });

  /// Explicit root joint reference (id, full path or unique display name).
  final String? rootJointId;

  /// Explicit hips/pelvis fallback reference. Takes precedence over automatic
  /// declared-root detection when [rootJointId] is absent.
  final String? hipsJointId;

  final RootMotionPolicy policy;

  /// Extract horizontal (`X`/`Z`) displacement.
  final bool extractPlanar;

  /// Extract vertical (`Y`) displacement (for example a jump arc).
  final bool extractVertical;

  /// Extract rotation about `+Y` (heading yaw).
  final bool extractYaw;

  /// When planar extraction is active, keep the sideways component of motion
  /// relative to the heading frame in the pose (lateral weight shift).
  final bool keepLateralWeightShift;

  /// Optional `[x, y, z]` override for the output clip's planar start
  /// position. Only `x` and `z` shift the trajectory; `y` is treated as the
  /// authored start height when the list is non-empty.
  final List<double> planarStartTransform;
}

/// Result of [RootMotionExtractor.extract].
final class RootMotionResult {
  const RootMotionResult({
    required this.clip,
    required this.rootJointIndex,
    required this.startTranslation,
    required this.startRotation,
    required this.cycleDisplacement,
    required this.unwrappedYaw,
    this.diagnostics = const <Diagnostic>[],
    this.metadata = const <String, Object?>{},
  });

  final MotionClip clip;
  final int rootJointIndex;

  /// Root world translation at the start of the clip (or the explicit planar
  /// start override), `[x, y, z]` metres.
  final List<double> startTranslation;

  /// Root world rotation at the start of the clip, `[x, y, z, w]`.
  final List<double> startRotation;

  /// Extracted delta over the clip as a chord `[x, y, z]` metres. `x`/`z` are
  /// zero unless planar extraction is enabled and `y` is zero unless vertical
  /// extraction is enabled.
  final List<double> cycleDisplacement;

  /// Continuous heading change accumulated over the clip in radians relative
  /// to the start heading.
  final double unwrappedYaw;

  final List<Diagnostic> diagnostics;
  final Map<String, Object?> metadata;
}

/// Extracts root motion from a clip according to [options].
final class RootMotionExtractor {
  /// Extracts root motion from [clip] on [skeleton].
  ///
  /// Throws [SceneLocomotionException] with structured diagnostics when the
  /// clip/skeleton is invalid, the root joint cannot be resolved, or options
  /// are invalid. Non-fatal provenance such as the explicit hips fallback is
  /// reported in [RootMotionResult.diagnostics].
  static RootMotionResult extract({
    required MotionClip clip,
    required SkeletonDefinition skeleton,
    RootExtractionOptions options = const RootExtractionOptions(),
  }) {
    final sampler = ClipSampler(clip, skeleton: skeleton);
    final diagnostics = <Diagnostic>[];
    final resolved = _resolveRootJoint(skeleton, options, diagnostics);
    final rootIndex = resolved.index;
    final joint = skeleton[rootIndex];

    final startOverride = _resolveStartTransform(
      options.planarStartTransform,
      clip.id,
    );

    final times = _collectSampleTimes(clip, skeleton, rootIndex);
    final sampleCount = times.length;
    final worldTranslation = Float64List(sampleCount * 3);
    final worldRotation = Float64List(sampleCount * 4);
    final worldScale = Float64List(sampleCount * 3);
    final parentMatrices = Float64List(sampleCount * 16);
    final hasParent = joint.parent >= 0;

    final local = PoseBuffer(skeleton);
    final component = PoseBuffer(skeleton);
    for (var i = 0; i < sampleCount; i++) {
      sampler.sampleAt(local, times[i]);
      local.toComponentSpace(component);
      final tOffset = rootIndex * 3;
      final rOffset = rootIndex * 4;
      worldTranslation[i * 3] = component.translations[tOffset];
      worldTranslation[i * 3 + 1] = component.translations[tOffset + 1];
      worldTranslation[i * 3 + 2] = component.translations[tOffset + 2];
      final normalizedRotation = quatNormalize(
        Float64List.fromList(<double>[
          component.rotations[rOffset],
          component.rotations[rOffset + 1],
          component.rotations[rOffset + 2],
          component.rotations[rOffset + 3],
        ]),
      );
      for (var c = 0; c < 4; c++) {
        worldRotation[i * 4 + c] = normalizedRotation[c];
      }
      for (var c = 0; c < 3; c++) {
        worldScale[i * 3 + c] = component.scales[tOffset + c];
      }
      if (hasParent) {
        final parent = joint.parent;
        final pMatrix = composeTrsMatrix(
          <double>[
            component.translations[parent * 3],
            component.translations[parent * 3 + 1],
            component.translations[parent * 3 + 2],
          ],
          <double>[
            component.rotations[parent * 4],
            component.rotations[parent * 4 + 1],
            component.rotations[parent * 4 + 2],
            component.rotations[parent * 4 + 3],
          ],
          <double>[
            component.scales[parent * 3],
            component.scales[parent * 3 + 1],
            component.scales[parent * 3 + 2],
          ],
        );
        parentMatrices.setRange(i * 16, i * 16 + 16, pMatrix);
      }
    }

    if (startOverride != null) {
      final shiftX = startOverride[0] - worldTranslation[0];
      final shiftZ = startOverride[2] - worldTranslation[2];
      for (var i = 0; i < sampleCount; i++) {
        worldTranslation[i * 3] += shiftX;
        worldTranslation[i * 3 + 2] += shiftZ;
      }
    }

    // Raw heading per sample and continuous unwrapped heading relative to 0.
    final rawYaw = Float64List(sampleCount);
    final unwrappedYawAt = Float64List(sampleCount);
    for (var i = 0; i < sampleCount; i++) {
      final rotation = Float64List.fromList(<double>[
        for (var c = 0; c < 4; c++) worldRotation[i * 4 + c],
      ]);
      rawYaw[i] = headingYaw(rotation);
      if (i == 0) {
        unwrappedYawAt[0] = 0;
      } else {
        final delta = shortestAngleDelta(rawYaw[i - 1], rawYaw[i]);
        unwrappedYawAt[i] = unwrappedYawAt[i - 1] + delta;
      }
    }
    final startYaw = rawYaw[0];
    final unwrappedYaw = unwrappedYawAt[sampleCount - 1];

    // Extracted delta trajectory E(t): identity at t=0.
    final deltaTranslation = Float64List(sampleCount * 3);
    final deltaRotation = Float64List(sampleCount * 4);
    deltaRotation[3] = 1;
    final startX = worldTranslation[0];
    final startY = worldTranslation[1];
    final startZ = worldTranslation[2];
    var ex = 0.0;
    var ez = 0.0;
    for (var i = 1; i < sampleCount; i++) {
      final previous = i - 1;
      final currentHeading = startYaw + unwrappedYawAt[i];
      final referenceHeading = options.extractYaw ? currentHeading : startYaw;
      final forwardX = math.sin(referenceHeading);
      final forwardZ = -math.cos(referenceHeading);
      if (options.extractPlanar) {
        if (options.keepLateralWeightShift) {
          final dx = worldTranslation[i * 3] - worldTranslation[previous * 3];
          final dz =
              worldTranslation[i * 3 + 2] - worldTranslation[previous * 3 + 2];
          final forward = dx * forwardX + dz * forwardZ;
          ex += forward * forwardX;
          ez += forward * forwardZ;
        } else {
          ex = worldTranslation[i * 3] - startX;
          ez = worldTranslation[i * 3 + 2] - startZ;
        }
      }
      final ey = options.extractVertical
          ? worldTranslation[i * 3 + 1] - startY
          : 0.0;
      deltaTranslation[i * 3] = ex;
      deltaTranslation[i * 3 + 1] = ey;
      deltaTranslation[i * 3 + 2] = ez;
      if (options.extractYaw) {
        final yawQuat = yawRotationQuaternion(unwrappedYawAt[i]);
        if (options.extractPlanar && (startX != 0 || startZ != 0)) {
          // E(t) maps the starting pose to the moving root. Rotate the
          // initial offset once per sample, outside accumulated travel.
          final rotated = quatRotateVector(yawQuat, [startX, 0, startZ]);
          deltaTranslation[i * 3] += startX - rotated[0];
          deltaTranslation[i * 3 + 2] += startZ - rotated[2];
        }
        for (var c = 0; c < 4; c++) {
          deltaRotation[i * 4 + c] = yawQuat[c];
        }
      } else {
        deltaRotation[i * 4 + 3] = 1;
      }
    }

    final startTranslation = List<double>.unmodifiable(<double>[
      startX,
      startY,
      startZ,
    ]);
    final startRotation = List<double>.unmodifiable(<double>[
      for (var c = 0; c < 4; c++) worldRotation[c],
    ]);
    final cycleDisplacement = List<double>.unmodifiable(<double>[
      deltaTranslation[(sampleCount - 1) * 3],
      deltaTranslation[(sampleCount - 1) * 3 + 1],
      deltaTranslation[(sampleCount - 1) * 3 + 2],
    ]);

    final preserve = options.policy == RootMotionPolicy.preserve;
    final List<MotionTrack> newTracks;
    final RootMotionTrack? newRootTrack;
    if (preserve) {
      newTracks = clip.tracks;
      newRootTrack = clip.rootTrack;
    } else {
      newTracks = _buildExtractedTracks(
        clip: clip,
        skeleton: skeleton,
        rootIndex: rootIndex,
        hasParent: hasParent,
        times: times,
        worldTranslation: worldTranslation,
        worldRotation: worldRotation,
        worldScale: worldScale,
        parentMatrices: parentMatrices,
        deltaTranslation: deltaTranslation,
        deltaRotation: deltaRotation,
        startTranslation: startTranslation,
        startRotation: startRotation,
      );
      newRootTrack = RootMotionTrack(
        jointIndex: rootIndex,
        times: Float64List.fromList(times),
        translations: Float64List.fromList(deltaTranslation),
        rotations: Float64List.fromList(deltaRotation),
      );
    }

    final rootMotionMetadata =
        Map<String, Object?>.unmodifiable(<String, Object?>{
          'policy': options.policy.name,
          'rootJointId': joint.id,
          'rootJointIndex': rootIndex,
          'rootJointSource': resolved.source,
          'startTranslation': startTranslation,
          'startRotation': startRotation,
          'cycleDisplacement': cycleDisplacement,
          'unwrappedYaw': unwrappedYaw,
          'startYaw': startYaw,
          'extractPlanar': options.extractPlanar,
          'extractVertical': options.extractVertical,
          'extractYaw': options.extractYaw,
          'keepLateralWeightShift': options.keepLateralWeightShift,
          'rootTrackSpace': preserve ? 'none' : 'delta',
          'authority': switch (options.policy) {
            RootMotionPolicy.preserve => 'pose',
            RootMotionPolicy.inPlace => 'host',
            RootMotionPolicy.exportedDelta => 'rootTrack',
          },
          'provenance':
              'root_motion.dart; FK sampled at root/anchor key times; '
              'runtime basis +Y up, -Z forward, +X right',
        });

    final newMetadata = Map<String, Object?>.unmodifiable(<String, Object?>{
      ...clip.metadata,
      'rootMotion': rootMotionMetadata,
    });
    final extractedClip = MotionClip(
      id: clip.id,
      skeletonFingerprint: clip.skeletonFingerprint,
      duration: clip.duration,
      tracks: newTracks,
      curves: clip.curves,
      markers: clip.markers,
      contactWindows: clip.contactWindows,
      rootTrack: newRootTrack,
      metadata: newMetadata,
    );
    validateMotionClip(extractedClip, skeleton: skeleton);

    return RootMotionResult(
      clip: extractedClip,
      rootJointIndex: rootIndex,
      startTranslation: startTranslation,
      startRotation: startRotation,
      cycleDisplacement: cycleDisplacement,
      unwrappedYaw: unwrappedYaw,
      diagnostics: List<Diagnostic>.unmodifiable(diagnostics),
      metadata: rootMotionMetadata,
    );
  }
}

({int index, String source}) _resolveRootJoint(
  SkeletonDefinition skeleton,
  RootExtractionOptions options,
  List<Diagnostic> diagnostics,
) {
  final explicitRoot = options.rootJointId;
  if (explicitRoot != null) {
    final index = lookupJointReference(skeleton, explicitRoot);
    if (index == null) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _stage,
          code: 'rootMotion.unknown_root_joint',
          severity: DiagnosticSeverity.error,
          message:
              'Root joint "$explicitRoot" was not found by id, path or unique '
              'display name.',
          fieldPath: 'rootJointId',
          remediation: 'Pass a joint id, path or unique name from the rig.',
        ),
      ], message: 'Invalid root joint selection.');
    }
    return (index: index, source: 'explicitRoot');
  }
  final explicitHips = options.hipsJointId;
  if (explicitHips != null) {
    final index = lookupJointReference(skeleton, explicitHips);
    if (index == null) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _stage,
          code: 'rootMotion.unknown_hips_joint',
          severity: DiagnosticSeverity.error,
          message:
              'Hips fallback joint "$explicitHips" was not found by id, path '
              'or unique display name.',
          fieldPath: 'hipsJointId',
          remediation: 'Pass a joint id, path or unique name from the rig.',
        ),
      ], message: 'Invalid hips fallback selection.');
    }
    diagnostics.add(
      Diagnostic(
        stage: _stage,
        code: 'rootMotion.hips_fallback',
        severity: DiagnosticSeverity.info,
        message:
            'Using explicit hips fallback joint "${skeleton[index].id}" for '
            'root motion extraction.',
        resourceId: skeleton.fingerprint,
        fieldPath: 'hipsJointId',
      ),
    );
    return (index: index, source: 'explicitHipsFallback');
  }
  final candidates = <int>{};
  for (final root in skeleton.roots) {
    final joint = skeleton[root];
    if (_isDeclaredRoot(joint.tags, joint.id, joint.name, joint.path)) {
      candidates.add(root);
    }
  }
  if (candidates.isEmpty && skeleton.roots.length == 1) {
    candidates.add(skeleton.roots.single);
  }
  if (candidates.length == 1) {
    return (index: candidates.single, source: 'declaredRoot');
  }
  if (candidates.length > 1) {
    throw SceneLocomotionException(<Diagnostic>[
      Diagnostic(
        stage: _stage,
        code: 'rootMotion.ambiguous_root_joint',
        severity: DiagnosticSeverity.error,
        message:
            'Multiple candidate root joints were found: '
            '${candidates.map((i) => skeleton[i].id).join(', ')}.',
        fieldPath: 'rootJointId',
        remediation:
            'Set rootJointId explicitly or provide hipsJointId for an '
            'explicit hips fallback.',
      ),
    ], message: 'Ambiguous root joint selection.');
  }
  throw SceneLocomotionException(<Diagnostic>[
    Diagnostic(
      stage: _stage,
      code: 'rootMotion.missing_root_joint',
      severity: DiagnosticSeverity.error,
      message:
          'No declared root joint was found; the rig has '
          '${skeleton.roots.length} root joint(s).',
      fieldPath: 'rootJointId',
      remediation:
          'Tag a root joint with "root", pass rootJointId, or pass '
          'hipsJointId for an explicit hips fallback.',
    ),
  ], message: 'Missing root joint selection.');
}

bool _isDeclaredRoot(List<String> tags, String id, String name, String path) {
  for (final tag in tags) {
    if (tag.toLowerCase() == 'root') return true;
  }
  final basename = path.split('/').last.toLowerCase();
  const names = <String>{'root', 'rootmotion', 'root_motion'};
  return names.contains(id.toLowerCase()) ||
      names.contains(name.toLowerCase()) ||
      names.contains(basename);
}

List<double>? _resolveStartTransform(
  List<double> planarStartTransform,
  String resourceId,
) {
  if (planarStartTransform.isEmpty) return null;
  if (planarStartTransform.length != 3 ||
      planarStartTransform.any((value) => !value.isFinite)) {
    throw SceneLocomotionException(<Diagnostic>[
      Diagnostic(
        stage: _stage,
        code: 'rootMotion.invalid_start_transform',
        severity: DiagnosticSeverity.error,
        message:
            'planarStartTransform must be empty or contain three finite '
            'values, got $planarStartTransform.',
        resourceId: resourceId,
        fieldPath: 'planarStartTransform',
      ),
    ], message: 'Invalid planar start transform.');
  }
  return Float64List.fromList(planarStartTransform);
}

List<double> _collectSampleTimes(
  MotionClip clip,
  SkeletonDefinition skeleton,
  int rootIndex,
) {
  final ancestors = <int>{rootIndex};
  var current = skeleton[rootIndex].parent;
  while (current >= 0) {
    ancestors.add(current);
    current = skeleton[current].parent;
  }
  final times = <double>{0.0, clip.duration};
  for (final track in clip.tracks) {
    if (!ancestors.contains(track.jointIndex)) continue;
    for (final time in track.times) {
      if (time >= 0 && time <= clip.duration) {
        times.add(time);
      }
    }
  }
  final sorted = times.toList()..sort();
  if (sorted.isEmpty) return <double>[0];
  return sorted;
}

List<MotionTrack> _buildExtractedTracks({
  required MotionClip clip,
  required SkeletonDefinition skeleton,
  required int rootIndex,
  required bool hasParent,
  required List<double> times,
  required Float64List worldTranslation,
  required Float64List worldRotation,
  required Float64List worldScale,
  required Float64List parentMatrices,
  required Float64List deltaTranslation,
  required Float64List deltaRotation,
  required List<double> startTranslation,
  required List<double> startRotation,
}) {
  final sampleCount = times.length;
  final localTranslation = Float64List(sampleCount * 3);
  final localRotation = Float64List(sampleCount * 4);
  final tempTrs = Float64List(10);
  final inverseParent = Float64List(16);

  for (var i = 0; i < sampleCount; i++) {
    final eT = <double>[
      deltaTranslation[i * 3],
      deltaTranslation[i * 3 + 1],
      deltaTranslation[i * 3 + 2],
    ];
    final eR = <double>[
      deltaRotation[i * 4],
      deltaRotation[i * 4 + 1],
      deltaRotation[i * 4 + 2],
      deltaRotation[i * 4 + 3],
    ];
    final inverseE = invertRigid(eT, eR);
    final wT = <double>[
      worldTranslation[i * 3],
      worldTranslation[i * 3 + 1],
      worldTranslation[i * 3 + 2],
    ];
    final wR = <double>[
      worldRotation[i * 4],
      worldRotation[i * 4 + 1],
      worldRotation[i * 4 + 2],
      worldRotation[i * 4 + 3],
    ];
    final poseWorld = composeRigid(
      inverseE.translation,
      inverseE.rotation,
      wT,
      wR,
    );
    if (!hasParent) {
      localTranslation[i * 3] = poseWorld.translation[0];
      localTranslation[i * 3 + 1] = poseWorld.translation[1];
      localTranslation[i * 3 + 2] = poseWorld.translation[2];
      for (var c = 0; c < 4; c++) {
        localRotation[i * 4 + c] = poseWorld.rotation[c];
      }
      continue;
    }
    final worldMatrix = composeTrsMatrix(
      poseWorld.translation,
      poseWorld.rotation,
      <double>[worldScale[i * 3], worldScale[i * 3 + 1], worldScale[i * 3 + 2]],
    );
    final parentMatrix = parentMatrices.sublist(i * 16, i * 16 + 16);
    final inverted = invertMatrix4Into(parentMatrix, 0, inverseParent, 0);
    if (!inverted) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _stage,
          code: 'rootMotion.decomposition_failed',
          severity: DiagnosticSeverity.error,
          message:
              'Parent transform of root joint '
              '"${skeleton[rootIndex].id}" is singular at time ${times[i]}.',
          resourceId: clip.id,
        ),
      ], message: 'Cannot convert extracted root transform to local space.');
    }
    final localMatrix = multiplyMatrix4(inverseParent, worldMatrix);
    final issue = decomposeTrsMatrixInto(localMatrix, 0, tempTrs, 0);
    if (issue != MatrixDecompositionIssue.none) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _stage,
          code: 'rootMotion.decomposition_failed',
          severity: DiagnosticSeverity.error,
          message:
              'Local transform of root joint '
              '"${skeleton[rootIndex].id}" cannot be decomposed at time '
              '${times[i]} (${issue.name}).',
          resourceId: clip.id,
        ),
      ], message: 'Cannot decompose extracted root transform.');
    }
    localTranslation[i * 3] = tempTrs[0];
    localTranslation[i * 3 + 1] = tempTrs[1];
    localTranslation[i * 3 + 2] = tempTrs[2];
    for (var c = 0; c < 4; c++) {
      localRotation[i * 4 + c] = tempTrs[3 + c];
    }
  }

  final translationTrack = MotionTrack(
    jointIndex: rootIndex,
    channel: MotionChannel.translation,
    interpolation: MotionInterpolation.linear,
    times: Float64List.fromList(times),
    values: localTranslation,
  );
  final rotationTrack = MotionTrack(
    jointIndex: rootIndex,
    channel: MotionChannel.rotation,
    interpolation: MotionInterpolation.linear,
    times: Float64List.fromList(times),
    values: localRotation,
  );

  final tracks = <MotionTrack>[];
  for (final track in clip.tracks) {
    if (track.jointIndex == rootIndex &&
        (track.channel == MotionChannel.translation ||
            track.channel == MotionChannel.rotation)) {
      continue;
    }
    tracks.add(track);
  }
  tracks
    ..add(translationTrack)
    ..add(rotationTrack);
  tracks.sort((a, b) {
    final jointOrder = a.jointIndex.compareTo(b.jointIndex);
    if (jointOrder != 0) return jointOrder;
    return a.channel.index.compareTo(b.channel.index);
  });
  return List<MotionTrack>.unmodifiable(tracks);
}
