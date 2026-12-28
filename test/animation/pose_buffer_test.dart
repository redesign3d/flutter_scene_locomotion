import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'pose_fixtures.dart';
import 'pose_reference.dart';

/// Synthetic acceptance budgets (backlog engineering contract item 8).
const double positionBudgetMetres = 1e-4; // 0.1 mm
const double angleBudgetDegrees = 0.05;
const double scaleBudget = 1e-4;
const double quatNormBudget = 1e-5;

typedef ErrorSummary = ({
  double positionMetres,
  double angleDegrees,
  double scaleError,
  double quatNormError,
});

typedef _Matrices = List<List<double>>;

Float64List _copy(List<double> source) => Float64List.fromList(source);

({Float64List t, Float64List r, Float64List s, Uint8List a}) _snapshot(
  PoseBuffer pose,
) {
  return (
    t: _copy(pose.translations),
    r: _copy(pose.rotations),
    s: _copy(pose.scales),
    a: Uint8List.fromList(pose.authoredChannels),
  );
}

void _expectSameSnapshot(
  PoseBuffer pose,
  ({Float64List t, Float64List r, Float64List s, Uint8List a}) snap,
  String message,
) {
  for (var i = 0; i < pose.translations.length; i++) {
    expect(pose.translations[i], snap.t[i], reason: '$message t[$i]');
  }
  for (var i = 0; i < pose.rotations.length; i++) {
    expect(pose.rotations[i], snap.r[i], reason: '$message r[$i]');
  }
  for (var i = 0; i < pose.scales.length; i++) {
    expect(pose.scales[i], snap.s[i], reason: '$message s[$i]');
  }
  for (var i = 0; i < pose.authoredChannels.length; i++) {
    expect(pose.authoredChannels[i], snap.a[i], reason: '$message a[$i]');
  }
}

SceneLocomotionException _expectPoseException(void Function() action) {
  try {
    action();
  } on SceneLocomotionException catch (error) {
    return error;
  }
  fail('Expected SceneLocomotionException');
}

void _expectFinitePose(PoseBuffer pose, String message) {
  for (var i = 0; i < pose.translations.length; i++) {
    expect(pose.translations[i].isFinite, isTrue, reason: '$message t[$i]');
  }
  for (var i = 0; i < pose.rotations.length; i++) {
    expect(pose.rotations[i].isFinite, isTrue, reason: '$message r[$i]');
  }
  for (var i = 0; i < pose.scales.length; i++) {
    expect(pose.scales[i].isFinite, isTrue, reason: '$message s[$i]');
  }
}

/// Compares a component-space pose against independent reference matrices.
ErrorSummary _verifyComponent(
  PoseBuffer component,
  SkeletonDefinition skeleton,
  _Matrices referenceMatrices,
) {
  _expectFinitePose(component, 'component');
  var worstPosition = 0.0;
  var worstAngle = 0.0;
  var worstScale = 0.0;
  var worstNorm = 0.0;
  for (var j = 0; j < skeleton.jointCount; j++) {
    final ref = refDecompose(referenceMatrices[j]);
    final id = skeleton[j].id;
    final tErr = refDistance3(
      component.translations[j * 3],
      component.translations[j * 3 + 1],
      component.translations[j * 3 + 2],
      ref.tx,
      ref.ty,
      ref.tz,
    );
    final q = <double>[
      component.rotations[j * 4],
      component.rotations[j * 4 + 1],
      component.rotations[j * 4 + 2],
      component.rotations[j * 4 + 3],
    ];
    final angErr = refAngleDeg(q, <double>[ref.qx, ref.qy, ref.qz, ref.qw]);
    final sErr = <double>[
      (component.scales[j * 3] - ref.sx).abs(),
      (component.scales[j * 3 + 1] - ref.sy).abs(),
      (component.scales[j * 3 + 2] - ref.sz).abs(),
    ].reduce(math.max);
    final normErr = refQuatNormError(q);
    expect(
      tErr,
      lessThanOrEqualTo(positionBudgetMetres),
      reason: '$id translation',
    );
    expect(
      angErr,
      lessThanOrEqualTo(angleBudgetDegrees),
      reason: '$id rotation',
    );
    expect(sErr, lessThanOrEqualTo(scaleBudget), reason: '$id scale');
    expect(normErr, lessThanOrEqualTo(quatNormBudget), reason: '$id quat norm');
    worstPosition = math.max(worstPosition, tErr);
    worstAngle = math.max(worstAngle, angErr);
    worstScale = math.max(worstScale, sErr);
    worstNorm = math.max(worstNorm, normErr);
  }
  return (
    positionMetres: worstPosition,
    angleDegrees: worstAngle,
    scaleError: worstScale,
    quatNormError: worstNorm,
  );
}

/// Compares a round-tripped local pose against the original local pose.
ErrorSummary _verifyLocalRoundTrip(
  PoseBuffer actual,
  PoseBuffer original,
  SkeletonDefinition skeleton,
) {
  _expectFinitePose(actual, 'roundTrip');
  var worstPosition = 0.0;
  var worstAngle = 0.0;
  var worstScale = 0.0;
  var worstNorm = 0.0;
  for (var j = 0; j < skeleton.jointCount; j++) {
    final id = skeleton[j].id;
    final tErr = refDistance3(
      actual.translations[j * 3],
      actual.translations[j * 3 + 1],
      actual.translations[j * 3 + 2],
      original.translations[j * 3],
      original.translations[j * 3 + 1],
      original.translations[j * 3 + 2],
    );
    final actualQ = <double>[
      actual.rotations[j * 4],
      actual.rotations[j * 4 + 1],
      actual.rotations[j * 4 + 2],
      actual.rotations[j * 4 + 3],
    ];
    final angErr = refAngleDeg(actualQ, refRotationOf(original, j));
    final sErr = <double>[
      (actual.scales[j * 3] - original.scales[j * 3]).abs(),
      (actual.scales[j * 3 + 1] - original.scales[j * 3 + 1]).abs(),
      (actual.scales[j * 3 + 2] - original.scales[j * 3 + 2]).abs(),
    ].reduce(math.max);
    final normErr = refQuatNormError(actualQ);
    expect(
      tErr,
      lessThanOrEqualTo(positionBudgetMetres),
      reason: '$id translation',
    );
    expect(
      angErr,
      lessThanOrEqualTo(angleBudgetDegrees),
      reason: '$id rotation',
    );
    expect(sErr, lessThanOrEqualTo(scaleBudget), reason: '$id scale');
    expect(normErr, lessThanOrEqualTo(quatNormBudget), reason: '$id quat norm');
    worstPosition = math.max(worstPosition, tErr);
    worstAngle = math.max(worstAngle, angErr);
    worstScale = math.max(worstScale, sErr);
    worstNorm = math.max(worstNorm, normErr);
  }
  return (
    positionMetres: worstPosition,
    angleDegrees: worstAngle,
    scaleError: worstScale,
    quatNormError: worstNorm,
  );
}

void _expectReferenceMatrixMatch(
  PoseBuffer pose,
  _Matrices referenceMatrices,
  double tolerance,
) {
  for (var j = 0; j < pose.jointCount; j++) {
    final rebuilt = refComposeTrs(
      pose.translations[j * 3],
      pose.translations[j * 3 + 1],
      pose.translations[j * 3 + 2],
      <double>[
        pose.rotations[j * 4],
        pose.rotations[j * 4 + 1],
        pose.rotations[j * 4 + 2],
        pose.rotations[j * 4 + 3],
      ],
      pose.scales[j * 3],
      pose.scales[j * 3 + 1],
      pose.scales[j * 3 + 2],
    );
    for (var i = 0; i < 16; i++) {
      expect(
        rebuilt[i],
        closeTo(referenceMatrices[j][i], tolerance),
        reason: 'joint $j matrix[$i]',
      );
    }
  }
}

void main() {
  group('layout and reference semantics', () {
    test('contiguous typed arrays use fixed layout and start at rest', () {
      final skeleton = tenLevelChainSkeleton();
      const n = 10;
      expect(skeleton.jointCount, n);
      final pose = PoseBuffer(skeleton);
      expect(pose.skeleton, same(skeleton));
      expect(pose.jointCount, n);
      expect(pose.translations, isA<Float64List>());
      expect(pose.rotations, isA<Float64List>());
      expect(pose.scales, isA<Float64List>());
      expect(pose.authoredChannels, isA<Uint8List>());
      expect(pose.translations.length, 3 * n);
      expect(pose.rotations.length, 4 * n);
      expect(pose.scales.length, 3 * n);
      expect(pose.authoredChannels.length, n);
      expect(pose.scratch.componentMatrices.length, 16 * n);
      expect(pose.scratch.decomposedTrs.length, 10 * n);

      for (var j = 0; j < n; j++) {
        final joint = skeleton[j];
        for (var c = 0; c < 3; c++) {
          expect(pose.translations[j * 3 + c], joint.restTranslation[c]);
          expect(pose.scales[j * 3 + c], joint.restScale[c]);
        }
        for (var c = 0; c < 4; c++) {
          expect(pose.rotations[j * 4 + c], joint.restRotation[c]);
        }
        expect(pose.authoredChannels[j], 0);
      }
      expect(pose.dirtyStart, 0);
      expect(pose.dirtyEnd, n);
      expect(pose.hasDirty, isTrue);
      pose.clearDirty();
      expect(pose.dirtyStart, n);
      expect(pose.dirtyEnd, 0);
      expect(pose.hasDirty, isFalse);

      final expectedScratchBytes = (16 * n + 10 * n + 48) * 8;
      expect(pose.scratch.byteLength, expectedScratchBytes);
      expect(
        pose.byteLength,
        (3 * n + 4 * n + 3 * n) * 8 + n + expectedScratchBytes,
      );
      expect(pose.byteLength, 3274);
    });

    test('reset to reference, identity reference and channel clearing', () {
      final skeleton = tenLevelChainSkeleton();
      final pose = PoseBuffer(skeleton);
      applyVariedLocals(pose);
      pose.clearDirty();
      pose.resetToReference();
      expect(pose.hasDirty, isTrue);
      expect(pose.dirtyStart, 0);
      expect(pose.dirtyEnd, pose.jointCount);
      for (var j = 0; j < pose.jointCount; j++) {
        final joint = skeleton[j];
        for (var c = 0; c < 3; c++) {
          expect(pose.translations[j * 3 + c], joint.restTranslation[c]);
          expect(pose.scales[j * 3 + c], joint.restScale[c]);
        }
        for (var c = 0; c < 4; c++) {
          expect(pose.rotations[j * 4 + c], joint.restRotation[c]);
        }
        expect(pose.authoredChannels[j], 0);
      }

      pose.setIdentityReference();
      for (var j = 0; j < pose.jointCount; j++) {
        expect(pose.translations[j * 3], 0);
        expect(pose.translations[j * 3 + 1], 0);
        expect(pose.translations[j * 3 + 2], 0);
        expect(pose.rotations[j * 4], 0);
        expect(pose.rotations[j * 4 + 1], 0);
        expect(pose.rotations[j * 4 + 2], 0);
        expect(pose.rotations[j * 4 + 3], 1);
        expect(pose.scales[j * 3], 1);
        expect(pose.scales[j * 3 + 1], 1);
        expect(pose.scales[j * 3 + 2], 1);
        expect(pose.authoredChannels[j], 0);
      }

      applyVariedLocals(pose);
      final snap = _snapshot(pose);
      pose.clearAuthoredChannels();
      for (var j = 0; j < pose.jointCount; j++) {
        expect(pose.authoredChannels[j], 0);
      }
      for (var i = 0; i < pose.translations.length; i++) {
        expect(pose.translations[i], snap.t[i]);
      }
      for (var i = 0; i < pose.rotations.length; i++) {
        expect(pose.rotations[i], snap.r[i]);
      }
      for (var i = 0; i < pose.scales.length; i++) {
        expect(pose.scales[i], snap.s[i]);
      }
      expect(pose.hasDirty, isTrue);
    });

    test(
      'partial writes update one channel, authored bits and dirty range',
      () {
        final skeleton = tenLevelChainSkeleton();
        final pose = PoseBuffer(skeleton);
        final rest = _snapshot(pose);
        pose.clearDirty();

        pose.setTranslation(3, 1, 2, 3);
        expect(pose.authoredChannels[3], PoseBuffer.translationChannel);
        expect(pose.dirtyStart, 3);
        expect(pose.dirtyEnd, 4);
        expect(pose.translations[9], 1);
        expect(pose.translations[10], 2);
        expect(pose.translations[11], 3);
        for (var c = 0; c < 4; c++) {
          expect(pose.rotations[3 * 4 + c], rest.r[3 * 4 + c]);
        }
        for (var c = 0; c < 3; c++) {
          expect(pose.scales[3 * 3 + c], rest.s[3 * 3 + c]);
        }
        expect(pose.rotations[0], rest.r[0]);
        expect(pose.scales[0], rest.s[0]);

        // setRotation normalizes (0, 0, 0, 2) to identity.
        pose.setRotation(1, 0, 0, 0, 2);
        expect(pose.rotations[4], 0);
        expect(pose.rotations[7], 1);
        expect(pose.authoredChannels[1], PoseBuffer.rotationChannel);
        expect(pose.dirtyStart, 1);
        expect(pose.dirtyEnd, 4);

        pose.setScale(6, 2, 3, 4);
        expect(pose.authoredChannels[6], PoseBuffer.scaleChannel);
        expect(pose.dirtyStart, 1);
        expect(pose.dirtyEnd, 7);

        pose.setTranslation(1, 0.5, 0.5, 0.5);
        expect(pose.authoredChannels[1], 3);

        pose.setJointTRS(8, 4, 5, 6, 0, 0, 3, 4, 0.5, 0.75, 1.25);
        expect(pose.authoredChannels[8], PoseBuffer.allChannels);
        expect(pose.rotations[8 * 4 + 2], closeTo(0.6, 1e-12));
        expect(pose.rotations[8 * 4 + 3], closeTo(0.8, 1e-12));
        expect(pose.dirtyStart, 1);
        expect(pose.dirtyEnd, 9);

        final out3 = <double>[0, 0, 0];
        final out4 = <double>[0, 0, 0, 0];
        pose.getTranslation(8, out3);
        expect(out3, <double>[4, 5, 6]);
        pose.getScale(8, out3);
        expect(out3, <double>[0.5, 0.75, 1.25]);
        pose.getRotation(8, out4);
        expect(out4[2], closeTo(0.6, 1e-12));
        expect(out4[3], closeTo(0.8, 1e-12));
      },
    );

    test('out-of-range joints and short output buffers throw', () {
      final pose = PoseBuffer(branchedRigSkeleton());
      expect(() => pose.setTranslation(-1, 0, 0, 0), throwsRangeError);
      expect(
        () => pose.setRotation(pose.jointCount, 0, 0, 0, 1),
        throwsRangeError,
      );
      expect(() => pose.setScale(99, 1, 1, 1), throwsRangeError);
      expect(
        () => pose.setJointTRS(-2, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1),
        throwsRangeError,
      );
      expect(
        () => pose.getTranslation(pose.jointCount, <double>[0, 0, 0]),
        throwsRangeError,
      );
      expect(() => pose.getTranslation(0, <double>[0, 0]), throwsArgumentError);
      expect(() => pose.getRotation(0, <double>[0, 0, 0]), throwsArgumentError);
      expect(() => pose.getScale(0, <double>[0, 0]), throwsArgumentError);
    });

    test('nonfinite and zero-length guards reject without partial writes', () {
      final pose = PoseBuffer(tenLevelChainSkeleton());
      final rest = _snapshot(pose);
      pose.clearDirty();
      expect(
        () => pose.setJointTRS(0, 1, 2, 3, 0, 0, 0, 1, 1, double.nan, 1),
        throwsArgumentError,
      );
      expect(
        () => pose.setTranslation(2, double.infinity, 0, 0),
        throwsArgumentError,
      );
      expect(
        () => pose.setTranslation(2, 0, double.nan, 0),
        throwsArgumentError,
      );
      expect(
        () => pose.setScale(2, 1, 1, double.negativeInfinity),
        throwsArgumentError,
      );
      expect(() => pose.setRotation(2, 0, 0, 0, 0), throwsArgumentError);
      expect(
        () => pose.setRotation(2, double.nan, 0, 0, 1),
        throwsArgumentError,
      );
      expect(
        () => pose.setRotation(2, 0, 0, double.infinity, 1),
        throwsArgumentError,
      );
      expect(
        () => pose.setJointTRS(2, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1),
        throwsArgumentError,
      );
      _expectSameSnapshot(pose, rest, 'after rejected writes');
      expect(pose.hasDirty, isFalse);
      expect(pose.dirtyStart, pose.jointCount);
      expect(pose.dirtyEnd, 0);
    });

    test(
      'copyFrom copies arrays and bits, rejects mismatched rigs, ignores self',
      () {
        final skeleton = tenLevelChainSkeleton();
        final source = PoseBuffer(skeleton);
        applyVariedLocals(source);
        final dest = PoseBuffer(skeleton);
        dest.clearDirty();
        dest.copyFrom(source);
        final sourceSnap = _snapshot(source);
        _expectSameSnapshot(dest, sourceSnap, 'copied dest');
        expect(dest.hasDirty, isTrue);
        expect(dest.dirtyStart, 0);
        expect(dest.dirtyEnd, poseCount(skeleton));

        final destSnap = _snapshot(dest);
        dest.copyFrom(dest);
        _expectSameSnapshot(dest, destSnap, 'self copy');

        final changedRest = SkeletonDefinition.build(
          joints: <SkeletonJointInput>[
            for (var i = 0; i < 10; i++)
              SkeletonJointInput(
                id: 'j$i',
                name: 'j$i',
                path: i == 0 ? 'j0' : 'j${i - 1}/j$i',
                parentId: i == 0 ? null : 'j${i - 1}',
                restTranslation: i == 9
                    ? const <double>[9, 9, 9]
                    : skeleton[i].restTranslation,
                restRotation: skeleton[i].restRotation,
                restScale: skeleton[i].restScale,
              ),
          ],
        );
        expect(changedRest.fingerprint, isNot(skeleton.fingerprint));
        final changedPose = PoseBuffer(changedRest);
        final changedSnap = _snapshot(changedPose);
        expect(() => dest.copyFrom(changedPose), throwsArgumentError);
        _expectSameSnapshot(dest, destSnap, 'after incompatible copy');
        expect(() => changedPose.copyFrom(dest), throwsArgumentError);
        _expectSameSnapshot(
          changedPose,
          changedSnap,
          'after incompatible self',
        );

        final branched = PoseBuffer(branchedRigSkeleton());
        expect(() => dest.copyFrom(branched), throwsArgumentError);

        // Equivalent input order rebuilds the same fingerprint and is compatible.
        final rebuilt = tenLevelChainSkeleton();
        expect(rebuilt.fingerprint, skeleton.fingerprint);
        expect(identical(rebuilt, skeleton), isFalse);
        final rebuiltPose = PoseBuffer(rebuilt);
        rebuiltPose.copyFrom(source);
        _expectSameSnapshot(rebuiltPose, sourceSnap, 'same fingerprint copy');
        final converted = PoseBuffer(rebuilt);
        source.toComponentSpace(converted);
        expect(
          _verifyComponent(
            converted,
            skeleton,
            refComponentMatrices(skeleton, source),
          ).positionMetres,
          lessThanOrEqualTo(positionBudgetMetres),
        );
      },
    );
  });

  group('pose history and missing channels', () {
    test('ring keeps ordered history and never exposes stale slots', () {
      final skeleton = branchedRigSkeleton();
      final history = PoseHistory(skeleton, capacity: 3);
      expect(history.capacity, 3);
      expect(history.length, 0);
      expect(history.isNotEmpty, isFalse);
      expect(() => history[3], throwsRangeError);
      expect(() => history[-1], throwsRangeError);

      void expectRest(PoseBuffer buffer) {
        for (var j = 0; j < skeleton.jointCount; j++) {
          for (var c = 0; c < 3; c++) {
            expect(
              buffer.translations[j * 3 + c],
              skeleton[j].restTranslation[c],
            );
            expect(buffer.scales[j * 3 + c], skeleton[j].restScale[c]);
          }
          for (var c = 0; c < 4; c++) {
            expect(buffer.rotations[j * 4 + c], skeleton[j].restRotation[c]);
          }
          expect(buffer.authoredChannels[j], 0);
        }
      }

      expectRest(history.current);
      expectRest(history.previous);
      expectRest(history[2]);

      final p1 = PoseBuffer(skeleton);
      applyBranchedLocals(p1, phase: 0.1);
      final p2 = PoseBuffer(skeleton);
      applyBranchedLocals(p2, phase: 0.5);
      final p3 = PoseBuffer(skeleton);
      applyBranchedLocals(p3, phase: 0.9);
      final p4 = PoseBuffer(skeleton);
      applyBranchedLocals(p4, phase: 1.4);
      final s1 = _snapshot(p1);
      final s2 = _snapshot(p2);
      final s3 = _snapshot(p3);
      final s4 = _snapshot(p4);

      final returned = history.push(p1);
      expect(identical(returned, history.current), isTrue);
      expect(history.length, 1);
      _expectSameSnapshot(history.current, s1, 'history current p1');
      expectRest(history.previous);
      expectRest(history[2]);

      history.push(p2);
      expect(history.length, 2);
      _expectSameSnapshot(history.current, s2, 'history current p2');
      _expectSameSnapshot(history.previous, s1, 'history previous p1');
      expectRest(history[2]);

      history.push(p3);
      expect(history.length, 3);
      _expectSameSnapshot(history.current, s3, 'history current p3');
      _expectSameSnapshot(history.previous, s2, 'history previous p2');
      _expectSameSnapshot(history[2], s1, 'history age2 p1');

      history.push(p4);
      expect(history.length, 3);
      _expectSameSnapshot(history.current, s4, 'history current p4');
      _expectSameSnapshot(history.previous, s3, 'history previous p3');
      _expectSameSnapshot(history[2], s2, 'history age2 p2');
      // p1 was overwritten; no slot may retain stale p1 values.
      for (var age = 0; age < 3; age++) {
        final slot = history[age];
        var differsFromP1 = false;
        for (var i = 0; i < slot.translations.length; i++) {
          if (slot.translations[i] != s1.t[i]) {
            differsFromP1 = true;
            break;
          }
        }
        expect(differsFromP1, isTrue, reason: 'slot $age retains stale p1');
      }

      history.reset();
      expect(history.length, 0);
      expectRest(history.current);
      expectRest(history.previous);
      expectRest(history[2]);

      history.push(p1);
      expect(history.length, 1);
      _expectSameSnapshot(history.current, s1, 'history after reset');
      expectRest(history.previous);

      final single = PoseHistory(skeleton, capacity: 1);
      expect(single.previous, same(single.current));
      single.push(p1);
      _expectSameSnapshot(single.current, s1, 'capacity 1 current');
      single.push(p2);
      _expectSameSnapshot(single.current, s2, 'capacity 1 overwritten');
      expect(single.previous, same(single.current));

      expect(() => PoseHistory(skeleton, capacity: 0), throwsArgumentError);
      expect(
        () => history.push(PoseBuffer(tenLevelChainSkeleton())),
        throwsArgumentError,
      );
    });

    test('missing channels start from the reference, never stale memory', () {
      final skeleton = tenLevelChainSkeleton();
      final pose = PoseBuffer(skeleton);
      applyVariedLocals(pose);
      // Pretend a pooled buffer held garbage from a previous pose.
      for (var j = 0; j < skeleton.jointCount; j++) {
        pose.setScale(j, 7, 8, 9);
        pose.setRotation(j, 1, 0, 0, 0);
      }
      pose.resetToReference();
      // Sparse write: only one translation channel is authored.
      pose.setTranslation(4, 0.25, -0.5, 0.75);
      for (var j = 0; j < skeleton.jointCount; j++) {
        final joint = skeleton[j];
        for (var c = 0; c < 3; c++) {
          if (j == 4) {
            continue;
          }
          expect(pose.translations[j * 3 + c], joint.restTranslation[c]);
        }
        for (var c = 0; c < 4; c++) {
          expect(pose.rotations[j * 4 + c], joint.restRotation[c]);
        }
        for (var c = 0; c < 3; c++) {
          expect(pose.scales[j * 3 + c], joint.restScale[c]);
        }
        expect(pose.authoredChannels[j], j == 4 ? 1 : 0);
      }
      expect(pose.translations[12], 0.25);
      expect(pose.translations[13], -0.5);
      expect(pose.translations[14], 0.75);

      // Sparse pose converts from reference-backed untouched channels.
      final component = PoseBuffer(skeleton);
      pose.toComponentSpace(component);
      expect(component.authoredChannels[4], 1);
      _expectFinitePose(component, 'sparse component');
    });
  });

  group('component-space conversion', () {
    test('ten-level chain round-trips within synthetic budgets', () {
      final skeleton = tenLevelChainSkeleton();
      expect(skeleton.jointCount, 10);
      final local = PoseBuffer(skeleton);
      applyVariedLocals(local);
      final localSnap = _snapshot(local);
      final refMats = refComponentMatrices(skeleton, local);

      final component = PoseBuffer(skeleton);
      local.toComponentSpace(component);
      _expectSameSnapshot(
        local,
        localSnap,
        'local input after toComponentSpace',
      );
      _verifyComponent(component, skeleton, refMats);
      _expectReferenceMatrixMatch(component, refMats, 1e-9);

      // The cached ancestor matrices in scratch match the independent chain.
      final cached = component.scratch.componentMatrices;
      for (var j = 0; j < skeleton.jointCount; j++) {
        for (var i = 0; i < 16; i++) {
          expect(
            cached[j * 16 + i],
            closeTo(refMats[j][i], 1e-9),
            reason: 'cached matrix joint $j [$i]',
          );
        }
      }

      // Zero-length local offset at joint 5: component translation equals the
      // parent component translation, finite and without NaN.
      const zeroJoint = 5;
      expect(local.translations[zeroJoint * 3], 0);
      expect(local.translations[zeroJoint * 3 + 1], 0);
      expect(local.translations[zeroJoint * 3 + 2], 0);
      final parentT = skeleton[zeroJoint].parent;
      final zeroErr = refDistance3(
        component.translations[zeroJoint * 3],
        component.translations[zeroJoint * 3 + 1],
        component.translations[zeroJoint * 3 + 2],
        component.translations[parentT * 3],
        component.translations[parentT * 3 + 1],
        component.translations[parentT * 3 + 2],
      );
      expect(zeroErr, lessThanOrEqualTo(positionBudgetMetres));

      final componentSnap = _snapshot(component);
      final roundTrip = PoseBuffer(skeleton);
      component.fromComponentSpace(roundTrip);
      _expectSameSnapshot(
        component,
        componentSnap,
        'component input unchanged',
      );
      _verifyLocalRoundTrip(roundTrip, local, skeleton);
      _expectReferenceMatrixMatch(roundTrip, [
        for (var j = 0; j < skeleton.jointCount; j++) refLocalMatrix(local, j),
      ], 1e-9);
      expect(roundTrip.authoredChannels[5], 7);
    });

    test('rest pose component space matches skeleton rest-world matrices', () {
      final skeleton = tenLevelChainSkeleton();
      final rest = PoseBuffer(skeleton);
      final refMats = refComponentMatrices(skeleton, rest);
      for (var j = 0; j < skeleton.jointCount; j++) {
        final restWorld = skeleton.restWorldMatrix(j);
        for (var i = 0; i < 16; i++) {
          expect(
            refMats[j][i],
            closeTo(restWorld[i], 1e-12),
            reason: 'reference vs skeleton rest world joint $j [$i]',
          );
        }
      }
      final component = PoseBuffer(skeleton);
      rest.toComponentSpace(component);
      _verifyComponent(component, skeleton, refMats);
    });

    test('nonuniform scale composes as matrices and round-trips', () {
      final skeleton = nonUniformRigSkeleton();
      final local = PoseBuffer(skeleton);
      applyNonUniformLocals(local);
      final localSnap = _snapshot(local);
      final refMats = refComponentMatrices(skeleton, local);
      final component = PoseBuffer(skeleton);
      local.toComponentSpace(component);
      _expectSameSnapshot(local, localSnap, 'nonuniform local unchanged');
      _verifyComponent(component, skeleton, refMats);
      _expectReferenceMatrixMatch(component, refMats, 1e-9);

      void expectScale(String id, double sx, double sy, double sz) {
        final j = skeleton.indexOfId(id)!;
        expect(
          component.scales[j * 3],
          closeTo(sx, scaleBudget),
          reason: '$id sx',
        );
        expect(
          component.scales[j * 3 + 1],
          closeTo(sy, scaleBudget),
          reason: '$id sy',
        );
        expect(
          component.scales[j * 3 + 2],
          closeTo(sz, scaleBudget),
          reason: '$id sz',
        );
      }

      expectScale('root', 2.0, 0.5, 1.5);
      expectScale('a', 2.5, 0.625, 1.875);
      expectScale('b', 1.6, 0.4, 1.2);
      expectScale('d', 2.4, 0.3, 1.44);

      // Descendants with aligned local rotations inherit the root rotation.
      final rootIndex = skeleton.indexOfId('root')!;
      final rootQ = refRotationOf(component, rootIndex);
      for (final id in <String>['a', 'b', 'c', 'd']) {
        final j = skeleton.indexOfId(id)!;
        expect(
          refAngleDeg(refRotationOf(component, j), rootQ),
          lessThanOrEqualTo(angleBudgetDegrees),
          reason: '$id rotation',
        );
      }

      final roundTrip = PoseBuffer(skeleton);
      component.fromComponentSpace(roundTrip);
      _verifyLocalRoundTrip(roundTrip, local, skeleton);
      _expectReferenceMatrixMatch(roundTrip, [
        for (var j = 0; j < skeleton.jointCount; j++) refLocalMatrix(local, j),
      ], 1e-9);
    });

    test(
      'shear is diagnosed explicitly in both directions and output is atomic',
      () {
        final skeleton = shearRigSkeleton();
        final local = PoseBuffer(skeleton);
        applyShearLocals(local);
        final output = PoseBuffer(skeleton);
        output.setJointTRS(0, 9, 8, 7, 0, 0, 0, 1, 3, 3, 3);
        output.setJointTRS(1, 6, 5, 4, 0, 0, 0, 1, 2, 2, 2);
        final outputSnap = _snapshot(output);
        final dirtyStart = output.dirtyStart;
        final dirtyEnd = output.dirtyEnd;

        final forwardError = _expectPoseException(
          () => local.toComponentSpace(output),
        );
        expect(forwardError.diagnostics.length, 1);
        final forward = forwardError.diagnostics.single;
        expect(forward.stage, 'pose');
        expect(forward.code, 'pose.shear');
        expect(forward.severity, DiagnosticSeverity.error);
        expect(forward.resourceId, skeleton.fingerprint);
        expect(forward.nodeId, 'child');
        expect(forward.fieldPath, 'root/child');
        expect(forward.message, contains('shear'));
        expect(forward.remediation, isNotNull);
        expect(forward.remediation, isNotEmpty);
        _expectSameSnapshot(output, outputSnap, 'output after forward shear');
        expect(output.dirtyStart, dirtyStart);
        expect(output.dirtyEnd, dirtyEnd);

        // Reverse direction: parent component has nonuniform scale, child
        // component has a relative rotation, so the derived local is sheared.
        final component = PoseBuffer(skeleton);
        component.setJointTRS(0, 0, 0, 0, 0, 0, 0, 1, 2, 1, 1);
        final q = fixtureAxisAngle(0, 0, 1, math.pi / 6);
        component.setJointTRS(
          1,
          0.3,
          0.2,
          0.1,
          q[0],
          q[1],
          q[2],
          q[3],
          1,
          1,
          1,
        );
        final reverseError = _expectPoseException(
          () => component.fromComponentSpace(output),
        );
        expect(reverseError.diagnostics.length, 1);
        final reverse = reverseError.diagnostics.single;
        expect(reverse.stage, 'pose');
        expect(reverse.code, 'pose.shear');
        expect(reverse.severity, DiagnosticSeverity.error);
        expect(reverse.resourceId, skeleton.fingerprint);
        expect(reverse.nodeId, 'child');
        expect(reverse.fieldPath, 'root/child');
        expect(reverse.remediation, isNotEmpty);
        _expectSameSnapshot(output, outputSnap, 'output after reverse shear');
        expect(output.dirtyStart, dirtyStart);
        expect(output.dirtyEnd, dirtyEnd);
      },
    );

    test('singular transforms are diagnosed safely', () {
      final skeleton = shearRigSkeleton();
      final local = PoseBuffer(skeleton);
      local.setJointTRS(0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 1);
      local.setJointTRS(1, 0.3, 0.2, 0.1, 0, 0, 0, 1, 1, 1, 1);
      final output = PoseBuffer(skeleton);
      output.setJointTRS(0, 5, 5, 5, 0, 0, 0, 1, 1, 1, 1);
      final outputSnap = _snapshot(output);

      final forward = _expectPoseException(
        () => local.toComponentSpace(output),
      );
      expect(forward.diagnostics.single.stage, 'pose');
      expect(forward.diagnostics.single.code, 'pose.singular');
      expect(forward.diagnostics.single.nodeId, 'child');
      expect(forward.diagnostics.single.remediation, isNotEmpty);
      _expectSameSnapshot(output, outputSnap, 'output after forward singular');

      final component = PoseBuffer(skeleton);
      component.setJointTRS(0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 1);
      component.setJointTRS(1, 0.3, 0.2, 0.1, 0, 0, 0, 1, 1, 1, 1);
      final reverse = _expectPoseException(
        () => component.fromComponentSpace(output),
      );
      expect(reverse.diagnostics.single.code, 'pose.singular');
      expect(reverse.diagnostics.single.nodeId, 'child');
      expect(reverse.diagnostics.single.message, contains('root'));
      _expectSameSnapshot(output, outputSnap, 'output after reverse singular');
    });

    test('nonfinite input arrays are diagnosed and output stays untouched', () {
      final skeleton = tenLevelChainSkeleton();
      final local = PoseBuffer(skeleton);
      applyVariedLocals(local);
      final localSnap = _snapshot(local);
      final output = PoseBuffer(skeleton);
      output.setJointTRS(0, 1, 2, 3, 0, 0, 0, 1, 1, 1, 1);
      final outputSnap = _snapshot(output);

      local.translations[2 * 3 + 1] = double.nan;
      final forward = _expectPoseException(
        () => local.toComponentSpace(output),
      );
      final forwardDiag = forward.diagnostics.single;
      expect(forwardDiag.stage, 'pose');
      expect(forwardDiag.code, 'pose.nonFiniteInput');
      expect(forwardDiag.severity, DiagnosticSeverity.error);
      expect(forwardDiag.resourceId, skeleton.fingerprint);
      expect(forwardDiag.nodeId, skeleton[2].id);
      expect(forwardDiag.fieldPath, 'joints[2].translations[1]');
      expect(forwardDiag.remediation, isNotEmpty);
      _expectSameSnapshot(output, outputSnap, 'output after nonfinite forward');

      local.translations[2 * 3 + 1] = localSnap.t[2 * 3 + 1];
      local.rotations[7 * 4 + 2] = double.infinity;
      final reverse = _expectPoseException(
        () => local.fromComponentSpace(output),
      );
      final reverseDiag = reverse.diagnostics.single;
      expect(reverseDiag.stage, 'pose');
      expect(reverseDiag.code, 'pose.nonFiniteInput');
      expect(reverseDiag.nodeId, skeleton[7].id);
      expect(reverseDiag.fieldPath, 'joints[7].rotations[2]');
      _expectSameSnapshot(output, outputSnap, 'output after nonfinite reverse');
    });

    test('in-place aliasing preserves the live input', () {
      final skeleton = tenLevelChainSkeleton();
      final original = PoseBuffer(skeleton);
      applyVariedLocals(original);
      final originalSnap = _snapshot(original);
      final refMats = refComponentMatrices(skeleton, original);

      final separateSource = PoseBuffer(skeleton)..copyFrom(original);
      final separateComponent = PoseBuffer(skeleton);
      separateSource.toComponentSpace(separateComponent);

      final inPlace = PoseBuffer(skeleton)..copyFrom(original);
      inPlace.toComponentSpace(inPlace);
      expect(
        _verifyComponent(inPlace, skeleton, refMats).positionMetres,
        lessThanOrEqualTo(positionBudgetMetres),
      );
      for (var i = 0; i < inPlace.translations.length; i++) {
        expect(
          inPlace.translations[i],
          closeTo(separateComponent.translations[i], 1e-15),
        );
      }
      for (var i = 0; i < inPlace.rotations.length; i++) {
        expect(
          inPlace.rotations[i],
          closeTo(separateComponent.rotations[i], 1e-15),
        );
      }
      for (var i = 0; i < inPlace.scales.length; i++) {
        expect(inPlace.scales[i], closeTo(separateComponent.scales[i], 1e-15));
      }
      for (var i = 0; i < inPlace.authoredChannels.length; i++) {
        expect(
          inPlace.authoredChannels[i],
          separateComponent.authoredChannels[i],
        );
      }

      inPlace.fromComponentSpace(inPlace);
      _verifyLocalRoundTrip(inPlace, original, skeleton);
      _expectSameSnapshot(original, originalSnap, 'original source unchanged');

      // Sparse authored channels survive aliasing conversions.
      final sparse = PoseBuffer(skeleton);
      sparse.setTranslation(6, 1, 2, 3);
      sparse.toComponentSpace(sparse);
      expect(sparse.authoredChannels[6], 1);
      expect(sparse.authoredChannels[0], 0);
    });

    test('two simultaneous readers and no cross-instance writes', () {
      final skeleton = branchedRigSkeleton();
      final sharedLocal = PoseBuffer(skeleton);
      applyBranchedLocals(sharedLocal, phase: 0.3);
      final sharedLocalSnap = _snapshot(sharedLocal);
      final refMats = refComponentMatrices(skeleton, sharedLocal);

      final readerAComponent = PoseBuffer(skeleton);
      final readerBComponent = PoseBuffer(skeleton);
      sharedLocal.toComponentSpace(readerAComponent);
      _expectSameSnapshot(sharedLocal, sharedLocalSnap, 'shared local after A');
      sharedLocal.toComponentSpace(readerBComponent);
      _expectSameSnapshot(sharedLocal, sharedLocalSnap, 'shared local after B');
      for (var i = 0; i < readerAComponent.translations.length; i++) {
        expect(
          readerAComponent.translations[i],
          closeTo(readerBComponent.translations[i], 1e-15),
        );
      }
      _verifyComponent(readerAComponent, skeleton, refMats);
      _verifyComponent(readerBComponent, skeleton, refMats);

      final sharedComponent = PoseBuffer(skeleton)..copyFrom(readerAComponent);
      final sharedComponentSnap = _snapshot(sharedComponent);
      final readerALocal = PoseBuffer(skeleton);
      final readerBLocal = PoseBuffer(skeleton);
      sharedComponent.fromComponentSpace(readerALocal);
      _expectSameSnapshot(
        sharedComponent,
        sharedComponentSnap,
        'shared component after A',
      );
      sharedComponent.fromComponentSpace(readerBLocal);
      _expectSameSnapshot(
        sharedComponent,
        sharedComponentSnap,
        'shared component after B',
      );
      for (var i = 0; i < readerALocal.translations.length; i++) {
        expect(
          readerALocal.translations[i],
          closeTo(readerBLocal.translations[i], 1e-15),
        );
      }
      _verifyLocalRoundTrip(readerALocal, sharedLocal, skeleton);
      _verifyLocalRoundTrip(readerBLocal, sharedLocal, skeleton);

      final historyA = PoseHistory(skeleton, capacity: 2);
      final historyB = PoseHistory(skeleton, capacity: 2);
      historyA.push(readerAComponent);
      historyB.push(readerBLocal);
      expect(historyA.current.authoredChannels[0], 7);
      expect(historyB.current.authoredChannels[0], 7);
      expect(
        identical(historyA.current.translations, historyB.current.translations),
        isFalse,
      );

      // Stress a branch with two readers in alternating order; each write
      // must touch only its own buffers and both outputs stay consistent.
      final aComp = PoseBuffer(skeleton);
      final bComp = PoseBuffer(skeleton);
      final aLocal = PoseBuffer(skeleton);
      final bLocal = PoseBuffer(skeleton);
      for (var iteration = 0; iteration < 100; iteration++) {
        final aCompBefore = _snapshot(aComp);
        final aLocalBefore = _snapshot(aLocal);
        final bCompBefore = _snapshot(bComp);
        final bLocalBefore = _snapshot(bLocal);
        if (iteration.isEven) {
          sharedLocal.toComponentSpace(aComp);
          _expectSameSnapshot(bComp, bCompBefore, 'bComp during A read');
          _expectSameSnapshot(bLocal, bLocalBefore, 'bLocal during A read');
          _expectSameSnapshot(sharedLocal, sharedLocalSnap, 'shared local A');
          aComp.fromComponentSpace(aLocal);
          _expectSameSnapshot(bComp, bCompBefore, 'bComp during A read 2');
          _expectSameSnapshot(bLocal, bLocalBefore, 'bLocal during A read 2');
          _expectSameSnapshot(
            sharedComponent,
            sharedComponentSnap,
            'shared component A',
          );
        } else {
          sharedLocal.toComponentSpace(bComp);
          _expectSameSnapshot(aComp, aCompBefore, 'aComp during B read');
          _expectSameSnapshot(aLocal, aLocalBefore, 'aLocal during B read');
          _expectSameSnapshot(sharedLocal, sharedLocalSnap, 'shared local B');
          bComp.fromComponentSpace(bLocal);
          _expectSameSnapshot(aComp, aCompBefore, 'aComp during B read 2');
          _expectSameSnapshot(aLocal, aLocalBefore, 'aLocal during B read 2');
          _expectSameSnapshot(
            sharedComponent,
            sharedComponentSnap,
            'shared component B',
          );
        }
        if (iteration == 99) {
          _verifyComponent(aComp, skeleton, refMats);
          _verifyLocalRoundTrip(aLocal, sharedLocal, skeleton);
        }
      }
      // Alternate order to cover B first as well.
      for (var iteration = 0; iteration < 20; iteration++) {
        sharedLocal.toComponentSpace(bComp);
        bComp.fromComponentSpace(bLocal);
        _verifyLocalRoundTrip(bLocal, sharedLocal, skeleton);
        _expectSameSnapshot(
          sharedLocal,
          sharedLocalSnap,
          'shared local during B-first',
        );
        sharedComponent.fromComponentSpace(aLocal);
        _expectSameSnapshot(
          sharedComponent,
          sharedComponentSnap,
          'shared component B-first',
        );
      }

      // Distinct instances sharing one skeleton never write each other.
      final instanceAPose = PoseBuffer(skeleton);
      final instanceBPose = PoseBuffer(skeleton);
      applyBranchedLocals(instanceBPose, phase: 0.74);
      final instanceBSnap = _snapshot(instanceBPose);
      final instanceBScratch = Float64List.fromList(
        instanceBPose.scratch.componentMatrices,
      );
      applyBranchedLocals(instanceAPose, phase: 0.2);
      final instanceAComponent = PoseBuffer(skeleton);
      final instanceALocal = PoseBuffer(skeleton);
      instanceAPose.toComponentSpace(instanceAComponent);
      instanceAComponent.fromComponentSpace(instanceALocal);
      instanceAPose.setJointTRS(0, 9, 9, 9, 0, 0, 0, 1, 1, 1, 1);
      _expectSameSnapshot(instanceBPose, instanceBSnap, 'other instance pose');
      for (var i = 0; i < instanceBPose.scratch.componentMatrices.length; i++) {
        expect(instanceBPose.scratch.componentMatrices[i], instanceBScratch[i]);
      }
      expect(
        identical(instanceAPose.translations, instanceBPose.translations),
        isFalse,
      );
      expect(
        identical(
          instanceAPose.scratch.componentMatrices,
          instanceBPose.scratch.componentMatrices,
        ),
        isFalse,
      );
    });

    test('repeated evaluation reuses allocated arrays and scratch buffers', () {
      final skeleton = tenLevelChainSkeleton();
      final local = PoseBuffer(skeleton);
      applyVariedLocals(local);
      final component = PoseBuffer(skeleton);
      final roundTrip = PoseBuffer(skeleton);

      final localArrays = (
        local.translations,
        local.rotations,
        local.scales,
        local.authoredChannels,
        local.scratch.componentMatrices,
        local.scratch.decomposedTrs,
        local.scratch.tempMatrix,
        local.scratch.inverseMatrix,
        local.scratch.localMatrix,
      );
      final componentArrays = (
        component.translations,
        component.rotations,
        component.scales,
        component.authoredChannels,
        component.scratch.componentMatrices,
        component.scratch.decomposedTrs,
        component.scratch.tempMatrix,
        component.scratch.inverseMatrix,
        component.scratch.localMatrix,
      );
      final roundTripArrays = (
        roundTrip.translations,
        roundTrip.rotations,
        roundTrip.scales,
        roundTrip.authoredChannels,
        roundTrip.scratch.componentMatrices,
        roundTrip.scratch.decomposedTrs,
        roundTrip.scratch.tempMatrix,
        roundTrip.scratch.inverseMatrix,
        roundTrip.scratch.localMatrix,
      );

      void expectLocalIdentities() {
        expect(identical(local.translations, localArrays.$1), isTrue);
        expect(identical(local.rotations, localArrays.$2), isTrue);
        expect(identical(local.scales, localArrays.$3), isTrue);
        expect(identical(local.authoredChannels, localArrays.$4), isTrue);
        expect(
          identical(local.scratch.componentMatrices, localArrays.$5),
          isTrue,
        );
        expect(identical(local.scratch.decomposedTrs, localArrays.$6), isTrue);
        expect(identical(local.scratch.tempMatrix, localArrays.$7), isTrue);
        expect(identical(local.scratch.inverseMatrix, localArrays.$8), isTrue);
        expect(identical(local.scratch.localMatrix, localArrays.$9), isTrue);
      }

      void expectComponentIdentities() {
        expect(identical(component.translations, componentArrays.$1), isTrue);
        expect(identical(component.rotations, componentArrays.$2), isTrue);
        expect(identical(component.scales, componentArrays.$3), isTrue);
        expect(
          identical(component.authoredChannels, componentArrays.$4),
          isTrue,
        );
        expect(
          identical(component.scratch.componentMatrices, componentArrays.$5),
          isTrue,
        );
        expect(
          identical(component.scratch.decomposedTrs, componentArrays.$6),
          isTrue,
        );
        expect(
          identical(component.scratch.tempMatrix, componentArrays.$7),
          isTrue,
        );
        expect(
          identical(component.scratch.inverseMatrix, componentArrays.$8),
          isTrue,
        );
        expect(
          identical(component.scratch.localMatrix, componentArrays.$9),
          isTrue,
        );
      }

      void expectRoundTripIdentities() {
        expect(identical(roundTrip.translations, roundTripArrays.$1), isTrue);
        expect(identical(roundTrip.rotations, roundTripArrays.$2), isTrue);
        expect(identical(roundTrip.scales, roundTripArrays.$3), isTrue);
        expect(
          identical(roundTrip.authoredChannels, roundTripArrays.$4),
          isTrue,
        );
        expect(
          identical(roundTrip.scratch.componentMatrices, roundTripArrays.$5),
          isTrue,
        );
        expect(
          identical(roundTrip.scratch.decomposedTrs, roundTripArrays.$6),
          isTrue,
        );
        expect(
          identical(roundTrip.scratch.tempMatrix, roundTripArrays.$7),
          isTrue,
        );
        expect(
          identical(roundTrip.scratch.inverseMatrix, roundTripArrays.$8),
          isTrue,
        );
        expect(
          identical(roundTrip.scratch.localMatrix, roundTripArrays.$9),
          isTrue,
        );
      }

      final identityProbes = <(String, Object, Object Function())>[
        ('local t', localArrays.$1, () => local.translations),
        ('local r', localArrays.$2, () => local.rotations),
        ('local s', localArrays.$3, () => local.scales),
        ('local a', localArrays.$4, () => local.authoredChannels),
        (
          'local scratch matrices',
          localArrays.$5,
          () => local.scratch.componentMatrices,
        ),
        (
          'local scratch decomposed',
          localArrays.$6,
          () => local.scratch.decomposedTrs,
        ),
        ('local scratch temp', localArrays.$7, () => local.scratch.tempMatrix),
        (
          'local scratch inverse',
          localArrays.$8,
          () => local.scratch.inverseMatrix,
        ),
        (
          'local scratch local',
          localArrays.$9,
          () => local.scratch.localMatrix,
        ),
        ('component t', componentArrays.$1, () => component.translations),
        ('component r', componentArrays.$2, () => component.rotations),
        ('component s', componentArrays.$3, () => component.scales),
        ('component a', componentArrays.$4, () => component.authoredChannels),
        (
          'component scratch matrices',
          componentArrays.$5,
          () => component.scratch.componentMatrices,
        ),
        (
          'component scratch decomposed',
          componentArrays.$6,
          () => component.scratch.decomposedTrs,
        ),
        (
          'component scratch temp',
          componentArrays.$7,
          () => component.scratch.tempMatrix,
        ),
        (
          'component scratch inverse',
          componentArrays.$8,
          () => component.scratch.inverseMatrix,
        ),
        (
          'component scratch local',
          componentArrays.$9,
          () => component.scratch.localMatrix,
        ),
        ('roundTrip t', roundTripArrays.$1, () => roundTrip.translations),
        ('roundTrip r', roundTripArrays.$2, () => roundTrip.rotations),
        ('roundTrip s', roundTripArrays.$3, () => roundTrip.scales),
        ('roundTrip a', roundTripArrays.$4, () => roundTrip.authoredChannels),
        (
          'roundTrip scratch matrices',
          roundTripArrays.$5,
          () => roundTrip.scratch.componentMatrices,
        ),
        (
          'roundTrip scratch decomposed',
          roundTripArrays.$6,
          () => roundTrip.scratch.decomposedTrs,
        ),
        (
          'roundTrip scratch temp',
          roundTripArrays.$7,
          () => roundTrip.scratch.tempMatrix,
        ),
        (
          'roundTrip scratch inverse',
          roundTripArrays.$8,
          () => roundTrip.scratch.inverseMatrix,
        ),
        (
          'roundTrip scratch local',
          roundTripArrays.$9,
          () => roundTrip.scratch.localMatrix,
        ),
      ];

      for (var iteration = 0; iteration < 200; iteration++) {
        local.setTranslation(
          9,
          iteration * 0.001,
          -iteration * 0.002,
          iteration * 0.0005,
        );
        local.toComponentSpace(component);
        component.fromComponentSpace(roundTrip);
        for (final probe in identityProbes) {
          expect(
            identical(probe.$2, probe.$3()),
            isTrue,
            reason: '${probe.$1} reallocated at iteration $iteration',
          );
        }
      }
      expectLocalIdentities();
      expectComponentIdentities();
      expectRoundTripIdentities();
      _expectFinitePose(component, 'component after loop');
      _expectFinitePose(roundTrip, 'roundTrip after loop');
      _verifyComponent(
        component,
        skeleton,
        refComponentMatrices(skeleton, local),
      );
      _verifyLocalRoundTrip(roundTrip, local, skeleton);

      // Pose history reuses its preallocated slots across pushes.
      final history = PoseHistory(skeleton, capacity: 4);
      final slotIdentities = <List<Object>>[];
      for (var age = 0; age < 4; age++) {
        final slot = history[age];
        slotIdentities.add(<Object>[
          slot.translations,
          slot.rotations,
          slot.scales,
          slot.authoredChannels,
          slot.scratch.componentMatrices,
          slot.scratch.decomposedTrs,
        ]);
      }
      for (var iteration = 0; iteration < 100; iteration++) {
        local.setTranslation(0, iteration * 0.01, 0, 0);
        roundTrip.copyFrom(local);
        history.push(roundTrip);
        expect(history.length, math.min(4, iteration + 1));
      }
      expect(history.length, 4);
      for (var age = 0; age < 4; age++) {
        final slot = history[age];
        final ids = slotIdentities[age];
        expect(identical(slot.translations, ids[0]), isTrue);
        expect(identical(slot.rotations, ids[1]), isTrue);
        expect(identical(slot.scales, ids[2]), isTrue);
        expect(identical(slot.authoredChannels, ids[3]), isTrue);
        expect(identical(slot.scratch.componentMatrices, ids[4]), isTrue);
        expect(identical(slot.scratch.decomposedTrs, ids[5]), isTrue);
      }
      for (var age = 0; age < 3; age++) {
        expect(
          identical(history[age].translations, history[age + 1].translations),
          isFalse,
          reason: 'history slots share arrays',
        );
      }
      for (var i = 0; i < history.current.translations.length; i++) {
        expect(history.current.translations[i], roundTrip.translations[i]);
      }
    });

    test('zero-length direction in a branch has no NaN and round-trips', () {
      final skeleton = branchedRigSkeleton();
      final local = PoseBuffer(skeleton);
      applyBranchedLocals(local);
      final leftHand = skeleton.indexOfId('leftHand')!;
      final leftShoulder = skeleton[leftHand].parent;
      expect(leftHand, 4);
      expect(local.translations[leftHand * 3], 0);
      expect(local.translations[leftHand * 3 + 1], 0);
      expect(local.translations[leftHand * 3 + 2], 0);

      final component = PoseBuffer(skeleton);
      local.toComponentSpace(component);
      _expectFinitePose(component, 'zero-length branch component');
      final offset = refDistance3(
        component.translations[leftHand * 3],
        component.translations[leftHand * 3 + 1],
        component.translations[leftHand * 3 + 2],
        component.translations[leftShoulder * 3],
        component.translations[leftShoulder * 3 + 1],
        component.translations[leftShoulder * 3 + 2],
      );
      expect(offset, lessThanOrEqualTo(positionBudgetMetres));

      final roundTrip = PoseBuffer(skeleton);
      component.fromComponentSpace(roundTrip);
      _expectFinitePose(roundTrip, 'zero-length branch roundTrip');
      _verifyLocalRoundTrip(roundTrip, local, skeleton);
      expect(
        refDistance3(
          roundTrip.translations[leftHand * 3],
          roundTrip.translations[leftHand * 3 + 1],
          roundTrip.translations[leftHand * 3 + 2],
          0,
          0,
          0,
        ),
        lessThanOrEqualTo(positionBudgetMetres),
      );
    });
  });
}

int poseCount(SkeletonDefinition skeleton) => skeleton.jointCount;
