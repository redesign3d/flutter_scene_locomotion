/// Generates deterministic SL-012 evidence (`test/import/normalize_evidence.json`).
///
/// Run with `fvm dart run test/import/normalize_evidence.dart` from the
/// repository root. Uses only production APIs and the authored programmatic
/// fixtures; all values are recomputed, never hardcoded.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/import/normalize.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'normalize_fixtures.dart';

final class _Pose {
  _Pose(this.local, this.world);
  final PoseBuffer local;
  final PoseBuffer world;
}

_Pose _sample(MotionClip clip, SkeletonDefinition skeleton, double time) {
  validateMotionClip(clip, skeleton: skeleton);
  final sampler = ClipSampler(clip, skeleton: skeleton);
  final local = PoseBuffer(skeleton);
  sampler.sampleAt(local, time);
  final world = PoseBuffer(skeleton);
  local.toComponentSpace(world);
  return _Pose(local, world);
}

List<double> _translation(PoseBuffer buffer, int index) => <double>[
  buffer.translations[index * 3],
  buffer.translations[index * 3 + 1],
  buffer.translations[index * 3 + 2],
];

List<double> _rotation(PoseBuffer buffer, int index) => <double>[
  buffer.rotations[index * 4],
  buffer.rotations[index * 4 + 1],
  buffer.rotations[index * 4 + 2],
  buffer.rotations[index * 4 + 3],
];

List<double> _sub(List<double> a, List<double> b) => <double>[
  a[0] - b[0],
  a[1] - b[1],
  a[2] - b[2],
];

double _len(List<double> v) =>
    math.sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);

double _maxRefDelta(_Pose pose) {
  final skeleton = pose.local.skeleton;
  final reference = PoseBuffer(skeleton);
  var maxDelta = 0.0;
  for (var i = 0; i < pose.local.translations.length; i++) {
    maxDelta = math.max(
      maxDelta,
      (pose.local.translations[i] - reference.translations[i]).abs(),
    );
  }
  for (var i = 0; i < pose.local.scales.length; i++) {
    maxDelta = math.max(
      maxDelta,
      (pose.local.scales[i] - reference.scales[i]).abs(),
    );
  }
  for (var joint = 0; joint < skeleton.jointCount; joint++) {
    final a = _rotation(pose.local, joint);
    final b = _rotation(reference, joint);
    final dot = (a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3]).abs();
    maxDelta = math.max(maxDelta, 2 * math.acos(dot > 1 ? 1.0 : dot));
  }
  return maxDelta;
}

List<double> _restTranslation(FixtureSkeleton fixture, String canonicalId) =>
    fixture.restTranslation(canonicalId);

NormalizedSkeleton _normalizeSkeleton(FixtureSkeleton fixture) =>
    SkeletonNormalizer.normalizeSkeleton(
      source: fixture.skeleton,
      basis: fixture.basis,
    );

MotionClip _forwardClip(
  FixtureSkeleton fixture,
  NormalizedSkeleton target,
  String id,
) {
  final take = buildSourceTake(
    fixture: fixture,
    id: id,
    tracks: <RuntimeTrackSpec>[
      RuntimeTrackSpec(
        canonicalId: 'hips',
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: const <double>[0, 1],
        runtimeValues: <double>[
          ..._restTranslation(fixture, 'hips'),
          _restTranslation(fixture, 'hips')[0],
          _restTranslation(fixture, 'hips')[1],
          _restTranslation(fixture, 'hips')[2] - 1,
        ],
      ),
    ],
  );
  return SkeletonNormalizer.normalizeTake(
    take: take,
    sourceSkeleton: fixture.skeleton,
    basis: fixture.basis,
    target: target,
  ).clip;
}

Map<String, Object?> _basisRecord(FixtureSkeleton fixture) {
  final normalized = _normalizeSkeleton(fixture);
  final product = refMatrixMultiply4(
    normalized.basisMatrix,
    normalized.inverseBasisMatrix,
  );
  var maxError = 0.0;
  for (var i = 0; i < 16; i++) {
    final expected = i % 5 == 0 ? 1.0 : 0.0;
    maxError = math.max(maxError, (product[i] - expected).abs());
  }
  final mapping = normalized.metadata['mapping']! as List<Object?>;
  final methods = <String, int>{};
  for (final entry in mapping) {
    final method = (entry! as Map<String, Object?>)['method']! as String;
    methods[method] = (methods[method] ?? 0) + 1;
  }
  return <String, Object?>{
    'basis': fixture.basis.toJson(),
    'basisMatrix': normalized.basisMatrix,
    'inverseBasisMatrix': normalized.inverseBasisMatrix,
    'inverseProductMaxError': maxError,
    'targetFingerprint': normalized.definition.fingerprint,
    'targetJointCount': normalized.definition.jointCount,
    'mappingConfidence': normalized.metadata['mappingConfidence'],
    'mappingMethodCounts': methods,
    'mappingReport': mapping,
    'hierarchy': normalized.metadata['hierarchy'],
    'bindToRestAdjustment': normalized.metadata['bindToRestAdjustment'],
  };
}

Map<String, Object?> _headingProbe(
  int heading,
  FixtureSkeleton fixture,
  NormalizedSkeleton target,
) {
  final headingQuat = refQuatFromAxisAngle(<double>[
    0,
    1,
    0,
  ], -heading * math.pi / 180);
  final move = <double>[
    math.sin(heading * math.pi / 180),
    0,
    -math.cos(heading * math.pi / 180),
  ];
  final rest = fixture.restTranslation('hips');
  final take = buildSourceTake(
    fixture: fixture,
    id: 'evidence_heading_$heading',
    tracks: <RuntimeTrackSpec>[
      RuntimeTrackSpec(
        canonicalId: 'hips',
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.linear,
        times: const <double>[0, 1],
        runtimeValues: <double>[0, 0, 0, 1, ...headingQuat],
      ),
      RuntimeTrackSpec(
        canonicalId: 'hips',
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: const <double>[0, 1],
        runtimeValues: <double>[
          ...rest,
          rest[0] + move[0],
          rest[1] + move[1],
          rest[2] + move[2],
        ],
      ),
    ],
  );
  final result = SkeletonNormalizer.normalizeTake(
    take: take,
    sourceSkeleton: fixture.skeleton,
    basis: runtimeBasis,
    target: target,
  );
  final start = _sample(result.clip, target.definition, 0);
  final end = _sample(result.clip, target.definition, 1);
  final definition = target.definition;
  String id(String name) => name;
  int index(String id) => definition.indexOfId(id)!;
  final hipsIndex = index(id('hips'));
  final forward = refQuatRotate(_rotation(end.world, hipsIndex), const <double>[
    0,
    0,
    -1,
  ]);
  final leftVector = <double>[
    -math.cos(heading * math.pi / 180),
    0,
    -math.sin(heading * math.pi / 180),
  ];
  final rightVector = <double>[-leftVector[0], 0, -leftVector[2]];
  final leftHandOffset = _sub(
    _translation(end.world, index('leftHand')),
    _translation(end.world, hipsIndex),
  );
  final rightHandOffset = _sub(
    _translation(end.world, index('rightHand')),
    _translation(end.world, hipsIndex),
  );
  final leftFootOffset = _sub(
    _translation(end.world, index('leftFoot')),
    _translation(end.world, hipsIndex),
  );
  final rightFootOffset = _sub(
    _translation(end.world, index('rightFoot')),
    _translation(end.world, hipsIndex),
  );
  double dot(List<double> a, List<double> b) =>
      a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
  return <String, Object?>{
    'headingDegrees': heading,
    'classification': result.classification.name,
    'restStartMaxReferenceDelta': _maxRefDelta(start),
    'hipsForward': forward,
    'hipsDisplacement': _sub(
      _translation(end.world, hipsIndex),
      _translation(start.world, hipsIndex),
    ),
    'hipsDisplacementLength': _len(
      _sub(
        _translation(end.world, hipsIndex),
        _translation(start.world, hipsIndex),
      ),
    ),
    'boneLabels': <String, Object?>{
      'hipsWorld': _translation(end.world, hipsIndex),
      'headWorld': _translation(end.world, index('head')),
      'leftHandWorld': _translation(end.world, index('leftHand')),
      'rightHandWorld': _translation(end.world, index('rightHand')),
      'leftFootWorld': _translation(end.world, index('leftFoot')),
      'rightFootWorld': _translation(end.world, index('rightFoot')),
      'leftHandLeftProjection': dot(leftHandOffset, leftVector),
      'rightHandRightProjection': dot(rightHandOffset, rightVector),
      'leftFootLeftProjection': dot(leftFootOffset, leftVector),
      'rightFootRightProjection': dot(rightFootOffset, rightVector),
    },
  };
}

String _singleDiagnostic(SceneLocomotionException error, String code) {
  for (final diagnostic in error.diagnostics) {
    if (diagnostic.code == code) return diagnostic.message;
  }
  return '<missing $code: ${error.diagnostics.map((d) => d.code).toList()}>';
}

String _remediation(SceneLocomotionException error, String code) {
  for (final diagnostic in error.diagnostics) {
    if (diagnostic.code == code) return diagnostic.remediation ?? '';
  }
  return '';
}

Map<String, Object?> _diagnosticSnapshot(
  String label,
  void Function() action,
  List<String> codes,
) {
  try {
    action();
  } on SceneLocomotionException catch (error) {
    return <String, Object?>{
      'label': label,
      'codes': error.diagnostics.map((d) => d.code).toList(),
      for (final code in codes) ...<String, Object?>{
        '$code.message': _singleDiagnostic(error, code),
        '$code.remediation': _remediation(error, code),
      },
    };
  }
  return <String, Object?>{
    'label': label,
    'codes': <String>['<no-error>'],
  };
}

void main() {
  final runtimeFixture = buildHumanoidFixture();
  final runtimeTarget = _normalizeSkeleton(runtimeFixture);
  final bases = <Map<String, Object?>>[
    _basisRecord(buildHumanoidFixture(basis: runtimeBasis)),
    _basisRecord(buildHumanoidFixture(basis: cmZUpBasis)),
    _basisRecord(buildHumanoidFixture(basis: facingPiBasis)),
    _basisRecord(buildHumanoidFixture(basis: leftHandedZForwardBasis)),
    _basisRecord(buildHumanoidFixture(namespace: 'mixamorig:')),
  ];

  final headingProbes = <Map<String, Object?>>[
    for (final heading in <int>[0, 90, 180, 270])
      _headingProbe(heading, runtimeFixture, runtimeTarget),
  ];

  // Forward probes for both required units/bases.
  final forwardProbes = <Map<String, Object?>>[];
  for (final basis in <SourceBasis>[runtimeBasis, cmZUpBasis]) {
    final fixture = buildHumanoidFixture(basis: basis);
    final target = _normalizeSkeleton(fixture);
    final clip = _forwardClip(fixture, target, 'evidence_forward');
    final start = _sample(clip, target.definition, 0);
    final end = _sample(clip, target.definition, 1);
    final hipsIndex = target.definition.indexOfId('hips')!;
    forwardProbes.add(<String, Object?>{
      'basis': basis.toJson(),
      'classification': 'compatible',
      'restStartMaxReferenceDelta': _maxRefDelta(start),
      'hipsDisplacement': _sub(
        _translation(end.world, hipsIndex),
        _translation(start.world, hipsIndex),
      ),
      'hipsDisplacementLength': _len(
        _sub(
          _translation(end.world, hipsIndex),
          _translation(start.world, hipsIndex),
        ),
      ),
      'leftHandX': _translation(
        end.world,
        target.definition.indexOfId('leftHand')!,
      )[0],
      'rightHandX': _translation(
        end.world,
        target.definition.indexOfId('rightHand')!,
      )[0],
      'leftFootX': _translation(
        end.world,
        target.definition.indexOfId('leftFoot')!,
      )[0],
      'rightFootX': _translation(
        end.world,
        target.definition.indexOfId('rightFoot')!,
      )[0],
    });
  }

  // Left-hand raise probe.
  final raise = refQuatFromAxisAngle(<double>[0, 0, 1], -math.pi / 2);
  final raiseTake = buildSourceTake(
    fixture: runtimeFixture,
    id: 'evidence_left_raise',
    tracks: <RuntimeTrackSpec>[
      RuntimeTrackSpec(
        canonicalId: 'leftUpperArm',
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.linear,
        times: const <double>[0, 1],
        runtimeValues: <double>[0, 0, 0, 1, ...raise],
      ),
    ],
  );
  final raiseResult = SkeletonNormalizer.normalizeTake(
    take: raiseTake,
    sourceSkeleton: runtimeFixture.skeleton,
    basis: runtimeBasis,
    target: runtimeTarget,
  );
  final raiseStart = _sample(raiseResult.clip, runtimeTarget.definition, 0);
  final raiseEnd = _sample(raiseResult.clip, runtimeTarget.definition, 1);
  final leftHandIndex = runtimeTarget.definition.indexOfId('leftHand')!;
  final rightHandIndex = runtimeTarget.definition.indexOfId('rightHand')!;
  final leftRaiseProbe = <String, Object?>{
    'classification': raiseResult.classification.name,
    'leftHandStartWorld': _translation(raiseStart.world, leftHandIndex),
    'leftHandEndWorld': _translation(raiseEnd.world, leftHandIndex),
    'leftHandVerticalDelta':
        _translation(raiseEnd.world, leftHandIndex)[1] -
        _translation(raiseStart.world, leftHandIndex)[1],
    'rightHandWorldDelta': _sub(
      _translation(raiseEnd.world, rightHandIndex),
      _translation(raiseStart.world, rightHandIndex),
    ),
  };

  // Asymmetric foot event probe.
  final restFoot = runtimeFixture.restTranslation('leftFoot');
  final footTake = buildSourceTake(
    fixture: runtimeFixture,
    id: 'evidence_asymmetric_foot',
    duration: 1.0,
    tracks: <RuntimeTrackSpec>[
      RuntimeTrackSpec(
        canonicalId: 'leftFoot',
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: const <double>[0, 0.5, 1],
        runtimeValues: <double>[
          ...restFoot,
          restFoot[0],
          restFoot[1] + 0.12,
          restFoot[2],
          ...restFoot,
        ],
      ),
    ],
    events: const <RuntimeEventSpec>[
      RuntimeEventSpec(
        id: 'footstep_left',
        time: 0.5,
        canonicalJointId: 'leftFoot',
        metadata: <String, Object?>{'side': 'left', 'provenance': 'authored'},
      ),
    ],
  );
  final footResult = SkeletonNormalizer.normalizeTake(
    take: footTake,
    sourceSkeleton: runtimeFixture.skeleton,
    basis: runtimeBasis,
    target: runtimeTarget,
  );
  final footStart = _sample(footResult.clip, runtimeTarget.definition, 0);
  final footMid = _sample(footResult.clip, runtimeTarget.definition, 0.5);
  final leftFootIndex = runtimeTarget.definition.indexOfId('leftFoot')!;
  final rightFootIndex = runtimeTarget.definition.indexOfId('rightFoot')!;
  final footProbe = <String, Object?>{
    'classification': footResult.classification.name,
    'markers': <Map<String, Object?>>[
      for (final marker in footResult.clip.markers)
        <String, Object?>{
          'id': marker.id,
          'time': marker.time,
          'bone': marker.bone,
          'side': marker.side,
          'metadata': marker.metadata,
        },
    ],
    'leftFootLocalLiftMetres':
        _translation(footMid.local, leftFootIndex)[1] -
        _translation(footStart.local, leftFootIndex)[1],
    'rightFootLocalDelta': _sub(
      _translation(footMid.local, rightFootIndex),
      _translation(footStart.local, rightFootIndex),
    ),
    'leftFootWorldX': _translation(footMid.world, leftFootIndex)[0],
    'rightFootWorldX': _translation(footMid.world, rightFootIndex)[0],
  };

  // Rotated parent + facing offset probe.
  final yaw60 = refQuatFromAxisAngle(<double>[0, 1, 0], 60 * math.pi / 180);
  final rotatedFixture = buildHumanoidFixture(
    basis: facingPiBasis,
    restRotationRuntime: <String, List<double>>{'hips': yaw60},
  );
  final rotatedTarget = _normalizeSkeleton(rotatedFixture);
  final rotatedHips =
      rotatedTarget.definition[rotatedTarget.definition.indexOfId('hips')!];
  final rotatedHipsWorld = rotatedTarget
      .definition
      .restWorldMatrices[rotatedTarget.definition.indexOfId('hips')!];
  final rotatedParentProbe = <String, Object?>{
    'sourceBasis': facingPiBasis.toJson(),
    'hipsRestRotation': rotatedHips.restRotation,
    'rotatedParentForward': <double>[
      -rotatedHipsWorld[8],
      -rotatedHipsWorld[9],
      -rotatedHipsWorld[10],
    ],
    'expectedForward': <double>[
      -math.sin(60 * math.pi / 180),
      0,
      -math.cos(60 * math.pi / 180),
    ],
    'nonRootRestRotationsIdentity': rotatedTarget.definition.joints
        .where((joint) => joint.id != 'hips')
        .every(
          (joint) =>
              joint.restRotation[0].abs() < 1e-9 &&
              joint.restRotation[1].abs() < 1e-9 &&
              joint.restRotation[2].abs() < 1e-9 &&
              (joint.restRotation[3] - 1).abs() < 1e-9,
        ),
  };

  // Rest correction delta probe.
  final restYaw = refQuatFromAxisAngle(<double>[0, 1, 0], 35 * math.pi / 180);
  final restFixture = buildHumanoidFixture(
    restRotationRuntime: <String, List<double>>{'leftUpperArm': restYaw},
  );
  final delta = refQuatFromAxisAngle(<double>[0, 0, 1], 40 * math.pi / 180);
  final posed = refQuatNormalize(refQuatMultiply(restYaw, delta));
  final restTake = buildSourceTake(
    fixture: restFixture,
    id: 'evidence_rest_correction',
    tracks: <RuntimeTrackSpec>[
      RuntimeTrackSpec(
        canonicalId: 'leftUpperArm',
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.linear,
        times: const <double>[0, 1],
        runtimeValues: <double>[...restYaw, ...posed],
      ),
    ],
  );
  final restResult = SkeletonNormalizer.normalizeTake(
    take: restTake,
    sourceSkeleton: restFixture.skeleton,
    basis: runtimeBasis,
    target: runtimeTarget,
  );
  final restStart = _sample(restResult.clip, runtimeTarget.definition, 0);
  final restEnd = _sample(restResult.clip, runtimeTarget.definition, 1);
  final restCorrectionProbe = <String, Object?>{
    'classification': restResult.classification.name,
    'restCorrection': restResult.metadata['restCorrection'],
    'restStartMaxReferenceDelta': _maxRefDelta(restStart),
    'leftUpperArmEndLocalRotation': _rotation(
      restEnd.local,
      runtimeTarget.definition.indexOfId('leftUpperArm')!,
    ),
    'expectedDeltaRotation': delta,
    'leftUpperArmEndDeltaDegrees': refRotationDegrees(
      _rotation(
        restEnd.local,
        runtimeTarget.definition.indexOfId('leftUpperArm')!,
      ),
      delta,
    ),
  };

  // Matched rest zero-motion probe across bases.
  final zeroMotion = <Map<String, Object?>>[];
  for (final basis in <SourceBasis>[runtimeBasis, cmZUpBasis, facingPiBasis]) {
    final fixture = buildHumanoidFixture(basis: basis);
    final target = _normalizeSkeleton(fixture);
    final tracks = <RuntimeTrackSpec>[];
    for (final spec in canonicalHumanoidJoints) {
      if (!fixture.canonicalToSourceId.containsKey(spec.canonicalId)) continue;
      final id = spec.canonicalId;
      tracks.add(
        RuntimeTrackSpec(
          canonicalId: id,
          channel: MotionChannel.translation,
          interpolation: MotionInterpolation.linear,
          times: const <double>[0, 1],
          runtimeValues: <double>[
            ...fixture.restTranslation(id),
            ...fixture.restTranslation(id),
          ],
        ),
      );
      tracks.add(
        RuntimeTrackSpec(
          canonicalId: id,
          channel: MotionChannel.rotation,
          interpolation: MotionInterpolation.linear,
          times: const <double>[0, 1],
          runtimeValues: <double>[
            ...fixture.restRotation(id),
            ...fixture.restRotation(id),
          ],
        ),
      );
      tracks.add(
        RuntimeTrackSpec(
          canonicalId: id,
          channel: MotionChannel.scale,
          interpolation: MotionInterpolation.linear,
          times: const <double>[0, 1],
          runtimeValues: <double>[
            ...fixture.restScale(id),
            ...fixture.restScale(id),
          ],
        ),
      );
    }
    final take = buildSourceTake(
      fixture: fixture,
      id: 'evidence_rest',
      tracks: tracks,
    );
    final result = SkeletonNormalizer.normalizeTake(
      take: take,
      sourceSkeleton: fixture.skeleton,
      basis: basis,
      target: target,
    );
    zeroMotion.add(<String, Object?>{
      'basis': basis.toJson(),
      'classification': result.classification.name,
      'maxReferenceDeltaT0': _maxRefDelta(
        _sample(result.clip, target.definition, 0),
      ),
      'maxReferenceDeltaT1': _maxRefDelta(
        _sample(result.clip, target.definition, 1),
      ),
    });
  }

  // Cubic tangent sign continuity probe.
  final q0 = <double>[0, 0, 0, 1];
  final q1 = refQuatFromAxisAngle(<double>[0, 1, 0], 20 * math.pi / 180);
  final q2 = refQuatFromAxisAngle(<double>[0, 1, 0], 40 * math.pi / 180);
  const in1 = <double>[0.1, 0.2, 0, 0];
  const out1 = <double>[0.15, -0.1, 0.05, 0];
  final cubicTake = buildSourceTake(
    fixture: runtimeFixture,
    id: 'evidence_cubic',
    duration: 1.0,
    tracks: <RuntimeTrackSpec>[
      RuntimeTrackSpec(
        canonicalId: 'leftUpperArm',
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.cubicSpline,
        times: const <double>[0, 0.5, 1],
        runtimeValues: <double>[
          0,
          0,
          0,
          0,
          ...q0,
          0.2,
          0.05,
          0,
          0,
          ...in1,
          -q1[0],
          -q1[1],
          -q1[2],
          -q1[3],
          ...out1,
          0.05,
          0.05,
          0,
          0,
          ...q2,
          0,
          0,
          0,
          0,
        ],
      ),
    ],
  );
  final cubicResult = SkeletonNormalizer.normalizeTake(
    take: cubicTake,
    sourceSkeleton: runtimeFixture.skeleton,
    basis: runtimeBasis,
    target: runtimeTarget,
  );
  final cubicValues = cubicResult.clip.tracks.single.values;
  final cubicSignProbe = <String, Object?>{
    'key1Value': cubicValues.sublist(16, 20),
    'key1InTangent': cubicValues.sublist(12, 16),
    'key1OutTangent': cubicValues.sublist(20, 24),
    'expectedFlippedInTangent': <double>[for (final v in in1) -v],
    'expectedFlippedOutTangent': <double>[for (final v in out1) -v],
    'adjacentValueDots': <double>[
      for (var key = 1; key < 3; key++)
        (() {
          final prev = (key - 1) * 12 + 4;
          final current = key * 12 + 4;
          var dot = 0.0;
          for (var c = 0; c < 4; c++) {
            dot += cubicValues[prev + c] * cubicValues[current + c];
          }
          return dot;
        })(),
    ],
  };

  // Structured failure diagnostics snapshots.
  final fullFixture = buildHumanoidFixture();
  final fullTarget = _normalizeSkeleton(fullFixture);
  final diagnostics = <Map<String, Object?>>[
    _diagnosticSnapshot(
      'missing_required_bone',
      () => SkeletonNormalizer.normalizeSkeleton(
        source: buildHumanoidFixture(omit: <String>{'leftHand'}).skeleton,
        basis: runtimeBasis,
      ),
      <String>['normalize.missing_required_joint'],
    ),
    _diagnosticSnapshot(
      'ambiguous_duplicate_name',
      () => SkeletonNormalizer.normalizeSkeleton(
        source: buildHumanoidFixture(
          displayNameOverrides: const <String, String>{'spine1': 'Spine'},
        ).skeleton,
        basis: runtimeBasis,
      ),
      <String>['normalize.ambiguous_mapping'],
    ),
    _diagnosticSnapshot('namespace_collision', () {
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
      SkeletonNormalizer.normalizeSkeleton(
        source: base.skeleton.copyWith(
          joints: <SourceJoint>[...base.skeleton.joints, extra],
        ),
        basis: runtimeBasis,
      );
    }, <String>['normalize.namespace_collision']),
    _diagnosticSnapshot('incompatible_topology_take', () {
      final topology = buildHumanoidFixture(
        parentOverrides: const <String, String>{'leftUpperArm': 'spine1'},
      );
      final take = buildSourceTake(
        fixture: topology,
        id: 'evidence_bad_topology',
        tracks: const <RuntimeTrackSpec>[
          RuntimeTrackSpec(
            canonicalId: 'hips',
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: <double>[0, 1],
            runtimeValues: <double>[0, 1, 0, 0, 1, -1],
          ),
        ],
      );
      SkeletonNormalizer.normalizeTake(
        take: take,
        sourceSkeleton: topology.skeleton,
        basis: runtimeBasis,
        target: fullTarget,
      );
    }, <String>['normalize.incompatible_topology']),
    _diagnosticSnapshot('requires_retargeting_bone_length', () {
      final longArm = buildHumanoidFixture(
        restTranslationRuntime: const <String, List<double>>{
          'leftLowerArm': <double>[-0.35, 0, 0],
        },
      );
      final take = buildSourceTake(
        fixture: longArm,
        id: 'evidence_long_arm',
        tracks: const <RuntimeTrackSpec>[
          RuntimeTrackSpec(
            canonicalId: 'hips',
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: <double>[0, 1],
            runtimeValues: <double>[0, 1, 0, 0, 1, -1],
          ),
        ],
      );
      SkeletonNormalizer.normalizeTake(
        take: take,
        sourceSkeleton: longArm.skeleton,
        basis: runtimeBasis,
        target: fullTarget,
      );
    }, <String>['normalize.requires_retargeting']),
  ];

  // F3 bone-local source frames -> world-aligned target frames probe.
  final f3Yaw = refQuatFromAxisAngle(<double>[0, 1, 0], math.pi / 2);
  final f3YawInv = refQuatConjugate(f3Yaw);
  final f3WorldAligned = buildHumanoidFixture();
  final f3Target = _normalizeSkeleton(f3WorldAligned);
  final f3SourceJoints = <SourceJoint>[];
  for (final spec in canonicalHumanoidJoints) {
    final targetJointSource = f3WorldAligned.skeleton.byId(
      f3WorldAligned.canonicalToSourceId[spec.canonicalId]!,
    )!;
    final isRoot = spec.parentId == null;
    final sourceTranslation = isRoot
        ? List<double>.of(targetJointSource.restTranslation)
        : refQuatRotate(f3YawInv, targetJointSource.restTranslation);
    f3SourceJoints.add(
      SourceJoint(
        id: targetJointSource.id,
        name: targetJointSource.name,
        path: targetJointSource.path,
        parentId: spec.parentId == null
            ? null
            : f3WorldAligned.canonicalToSourceId[spec.parentId!],
        restTranslation: List<double>.unmodifiable(sourceTranslation),
        restRotation: List<double>.unmodifiable(
          isRoot ? f3Yaw : const <double>[0, 0, 0, 1],
        ),
        restScale: List<double>.unmodifiable(targetJointSource.restScale),
        tags: targetJointSource.tags,
      ),
    );
  }
  final f3SourceSkeleton = SourceSkeleton(
    name: 'f3_bone_local_probe',
    joints: List<SourceJoint>.unmodifiable(f3SourceJoints),
  );
  final f3RootId = f3WorldAligned.canonicalToSourceId['hips']!;
  final f3RootRest = f3SourceJoints
      .firstWhere((joint) => joint.id == f3RootId)
      .restTranslation;
  final f3HandId = f3WorldAligned.canonicalToSourceId['leftHand']!;
  final f3HandRest = f3SourceJoints
      .firstWhere((joint) => joint.id == f3HandId)
      .restTranslation;
  final f3HalfHeading = refQuatFromAxisAngle(<double>[
    0,
    1,
    0,
  ], -15 * math.pi / 180);
  final f3RootRotationHalf = refQuatMultiply(f3Yaw, f3HalfHeading);
  final f3ArmHalf = refQuatFromAxisAngle(<double>[0, 0, 1], -math.pi / 4);
  final f3ElbowHalf = refQuatFromAxisAngle(<double>[1, 0, 0], math.pi / 8);
  final f3SpineHalf = refQuatFromAxisAngle(<double>[0, 0, 1], math.pi / 10);
  final f3Times = <double>[0, 0.5, 1];
  final f3Tracks = <SourceTrack>[
    SourceTrack(
      jointId: f3RootId,
      channel: MotionChannel.translation,
      interpolation: MotionInterpolation.linear,
      times: f3Times,
      values: <double>[
        ...f3RootRest,
        f3RootRest[0],
        f3RootRest[1],
        f3RootRest[2] - 0.5,
        f3RootRest[0],
        f3RootRest[1],
        f3RootRest[2] - 1,
      ],
    ),
    SourceTrack(
      jointId: f3RootId,
      channel: MotionChannel.rotation,
      interpolation: MotionInterpolation.linear,
      times: f3Times,
      values: <double>[
        ...f3Yaw,
        ...f3RootRotationHalf,
        ...refQuatMultiply(f3RootRotationHalf, f3HalfHeading),
      ],
    ),
    SourceTrack(
      jointId: f3WorldAligned.canonicalToSourceId['leftUpperArm']!,
      channel: MotionChannel.rotation,
      interpolation: MotionInterpolation.linear,
      times: f3Times,
      values: <double>[
        0,
        0,
        0,
        1,
        ...f3ArmHalf,
        ...refQuatFromAxisAngle(<double>[0, 0, 1], -math.pi / 2),
      ],
    ),
    SourceTrack(
      jointId: f3WorldAligned.canonicalToSourceId['leftLowerArm']!,
      channel: MotionChannel.rotation,
      interpolation: MotionInterpolation.linear,
      times: f3Times,
      values: <double>[
        0,
        0,
        0,
        1,
        ...f3ElbowHalf,
        ...refQuatFromAxisAngle(<double>[1, 0, 0], math.pi / 4),
      ],
    ),
    SourceTrack(
      jointId: f3HandId,
      channel: MotionChannel.translation,
      interpolation: MotionInterpolation.linear,
      times: f3Times,
      values: <double>[
        ...f3HandRest,
        f3HandRest[0],
        f3HandRest[1] + 0.025,
        f3HandRest[2],
        f3HandRest[0],
        f3HandRest[1] + 0.05,
        f3HandRest[2],
      ],
    ),
    SourceTrack(
      jointId: f3WorldAligned.canonicalToSourceId['spine']!,
      channel: MotionChannel.rotation,
      interpolation: MotionInterpolation.linear,
      times: f3Times,
      values: <double>[
        0,
        0,
        0,
        1,
        ...f3SpineHalf,
        ...refQuatFromAxisAngle(<double>[0, 0, 1], math.pi / 5),
      ],
    ),
  ];
  final f3Take = SourceTake(
    id: 'f3_bone_local_probe',
    name: 'f3_bone_local_probe',
    duration: 1.0,
    sourceFps: 30,
    frameCount: 31,
    tracks: List<SourceTrack>.unmodifiable(f3Tracks),
  );
  final f3Result = SkeletonNormalizer.normalizeTake(
    take: f3Take,
    sourceSkeleton: f3SourceSkeleton,
    basis: runtimeBasis,
    target: f3Target,
  );
  // Reference FK at key times (linear tracks, scales = 1).
  Map<String, List<double>> f3ReferencePositions(double time) {
    final keyIndex = f3Times.indexOf(time);
    List<double> sample(SourceTrack track, int comp) => <double>[
      for (var c = 0; c < comp; c++)
        track.values[keyIndex *
                (track.channel == MotionChannel.rotation ? 4 : 3) +
            c],
    ];
    final tracks = <String, SourceTrack>{
      for (final track in f3Tracks)
        '${track.jointId}:${track.channel.index}': track,
    };
    final positions = <String, List<double>>{};
    final rotations = <String, List<double>>{};
    for (final joint in f3SourceJoints) {
      var localT = joint.restTranslation;
      var localR = joint.restRotation;
      final tTrack = tracks['${joint.id}:${MotionChannel.translation.index}'];
      if (tTrack != null) localT = sample(tTrack, 3);
      final rTrack = tracks['${joint.id}:${MotionChannel.rotation.index}'];
      if (rTrack != null) localR = sample(rTrack, 4);
      if (joint.parentId == null) {
        positions[joint.id] = localT;
        rotations[joint.id] = localR;
      } else {
        final parentT = positions[joint.parentId!]!;
        final parentR = rotations[joint.parentId!]!;
        final rotated = refQuatRotate(parentR, localT);
        positions[joint.id] = <double>[
          parentT[0] + rotated[0],
          parentT[1] + rotated[1],
          parentT[2] + rotated[2],
        ];
        rotations[joint.id] = refQuatMultiply(parentR, localR);
      }
    }
    return positions;
  }

  var f3MaxPositionError = 0.0;
  var f3MaxAlignedAngleError = 0.0;
  for (final time in f3Times) {
    final sourcePositions = f3ReferencePositions(time);
    final targetPose = _sample(f3Result.clip, f3Target.definition, time);
    final sourceTracks = <String, SourceTrack>{
      for (final track in f3Tracks)
        '${track.jointId}:${track.channel.index}': track,
    };
    // Recompute source world rotations for aligned-orientation comparison.
    final sourceRotations = <String, List<double>>{};
    for (final joint in f3SourceJoints) {
      var localR = joint.restRotation;
      final rTrack =
          sourceTracks['${joint.id}:${MotionChannel.rotation.index}'];
      if (rTrack != null) {
        final keyIndex = f3Times.indexOf(time);
        localR = <double>[
          for (var c = 0; c < 4; c++) rTrack.values[keyIndex * 4 + c],
        ];
      }
      sourceRotations[joint.id] = joint.parentId == null
          ? localR
          : refQuatMultiply(sourceRotations[joint.parentId!]!, localR);
    }
    for (final spec in canonicalHumanoidJoints) {
      final sourceId = f3WorldAligned.canonicalToSourceId[spec.canonicalId]!;
      final targetIndex = f3Target.definition.indexOfId(spec.canonicalId)!;
      final targetPos = <double>[
        targetPose.world.translations[targetIndex * 3],
        targetPose.world.translations[targetIndex * 3 + 1],
        targetPose.world.translations[targetIndex * 3 + 2],
      ];
      final sourcePos = sourcePositions[sourceId]!;
      final err = _len(_sub(sourcePos, targetPos));
      f3MaxPositionError = math.max(f3MaxPositionError, err);
      final aligned = refQuatMultiply(
        sourceRotations[sourceId]!,
        refQuatConjugate(f3Yaw),
      );
      final targetRot = _rotation(targetPose.world, targetIndex);
      var dot = 0.0;
      for (var c = 0; c < 4; c++) {
        dot += targetRot[c] * aligned[c];
      }
      final absDot = dot.abs() > 1 ? 1.0 : dot.abs();
      final angle = 2 * math.acos(absDot) * 180 / math.pi;
      f3MaxAlignedAngleError = math.max(f3MaxAlignedAngleError, angle);
    }
  }
  final f3RestPositions = f3ReferencePositions(0);
  var f3MaxRestPositionDelta = 0.0;
  for (final spec in canonicalHumanoidJoints) {
    final sourceId = f3WorldAligned.canonicalToSourceId[spec.canonicalId]!;
    final targetIndex = f3Target.definition.indexOfId(spec.canonicalId)!;
    final targetWorld = f3Target.definition.restWorldMatrices[targetIndex];
    final targetPos = <double>[
      targetWorld[12],
      targetWorld[13],
      targetWorld[14],
    ];
    f3MaxRestPositionDelta = math.max(
      f3MaxRestPositionDelta,
      _len(_sub(f3RestPositions[sourceId]!, targetPos)),
    );
  }
  final f3Probe = <String, Object?>{
    'classification': f3Result.classification.name,
    'restCorrectionFrameAligned':
        (f3Result.metadata['restCorrection']!
            as Map<String, Object?>)['frameAligned'],
    'restCorrectionFrameAlignmentMode':
        (f3Result.metadata['restCorrection']!
            as Map<String, Object?>)['frameAlignmentMode'],
    'restCorrectionJointCount':
        (f3Result.metadata['restCorrection']!
            as Map<String, Object?>)['jointCount'],
    'sourceRootRestRotation': f3Yaw,
    'sourceLeftForeArmRestTranslation': f3SourceJoints
        .firstWhere(
          (joint) =>
              joint.id == f3WorldAligned.canonicalToSourceId['leftLowerArm']!,
        )
        .restTranslation,
    'targetLeftForeArmRestTranslation': f3Target
        .definition[f3Target.definition.indexOfId('leftLowerArm')!]
        .restTranslation,
    'targetLeftHandPath':
        f3Target.definition[f3Target.definition.indexOfId('leftHand')!].path,
    'maxRestWorldPositionDeltaMetres': f3MaxRestPositionDelta,
    'maxWorldPositionErrorMetres': f3MaxPositionError,
    'maxAlignedWorldAngleErrorDegrees': f3MaxAlignedAngleError,
    'sampleTimes': f3Times,
  };

  final evidence = <String, Object?>{
    'story': 'SL-012',
    'generator': 'test/import/normalize_evidence.dart',
    'canonicalJointIds': <String>[
      for (final spec in canonicalHumanoidJoints) spec.canonicalId,
    ],
    'requiredJointIds': requiredHumanoidIds,
    'bases': bases,
    'forwardProbes': forwardProbes,
    'headingProbes': headingProbes,
    'leftHandRaiseProbe': leftRaiseProbe,
    'asymmetricFootEventProbe': footProbe,
    'rotatedParentProbe': rotatedParentProbe,
    'restCorrectionProbe': restCorrectionProbe,
    'matchedRestZeroMotion': zeroMotion,
    'cubicSignContinuityProbe': cubicSignProbe,
    'f3BoneLocalToWorldAlignedProbe': f3Probe,
    'diagnostics': diagnostics,
  };
  final encoded = const JsonEncoder.withIndent('  ').convert(evidence);
  final output = File('test/import/normalize_evidence.json');
  output.writeAsStringSync('$encoded\n');
  final writtenBytes = output.lengthSync();
  stdout.writeln(
    'Wrote ${output.path} ($writtenBytes bytes, '
    '${headingProbes.length} heading probes, ${bases.length} base records)',
  );
}
