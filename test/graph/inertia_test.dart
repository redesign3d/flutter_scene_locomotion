import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

import 'core_test.dart' show invalid, rig, record;

void main() {
  test('024 compound orientation has no false spin after a sub-frame exit', () {
    // All components must be non-zero. A missing cross-product term in
    // log(q * inverse(q)) grows into a large velocity at a narrow exit gate.
    final source = PoseBuffer(rig)..setRotation(0, .1, .7, -.5, .5);
    final target = PoseBuffer(rig)..setRotation(0, -.3, .1, .7, sqrt(.41));
    final decay = InertialDecay(source, source, 1 / 6000, .22);
    final out = PoseBuffer(rig)..copyFrom(target);
    decay.apply(out, 0);
    final dot = List.generate(
      4,
      (j) => source.rotations[j] * out.rotations[j],
    ).reduce((a, b) => a + b);
    expect(dot.abs(), closeTo(1, 1e-10));
    out.copyFrom(target);
    decay.apply(out, 1 / 120);
    expect(decay.velocity.sublist(3, 6), everyElement(closeTo(0, 1e-9)));
  });

  test('024 crossing rotation axes, antipodes, entry and exit derivatives', () {
    const dt = .01, epsilon = 1e-6;
    final log = <Object>[];
    for (final angle in [1e-10, .8, pi - 1e-6]) {
      final before = PoseBuffer(rig), start = PoseBuffer(rig);
      final a = sin(angle / 2), b = cos(angle / 2);
      // Source spins about X at 2 rad/s after a static rotation about Z.
      // Use the negative representative for the previous quaternion.
      for (int j = 0; j < rig.jointCount; j++) {
        before
          ..setRotation(
            j,
            sin(dt) * b,
            -sin(dt) * a,
            -cos(dt) * a,
            -cos(dt) * b,
          )
          ..setScale(j, 1 - .2 * dt, 1, 1);
        start
          ..setRotation(j, 0, 0, a, b)
          ..setScale(j, 1, 1, 1);
      }
      final decay = InertialDecay(start, before, dt, .5);
      final rows = <List<double>>[];
      for (final t in [
        0.0,
        epsilon,
        for (int k = 1; k < 60; k++) k / 120,
        .5 - epsilon,
        .5,
      ]) {
        final out = PoseBuffer(rig);
        for (int j = 0; j < rig.jointCount; j++) {
          out
            ..setRotation(j, 0, sin(.5 * t), 0, cos(.5 * t))
            ..setScale(j, 1.3 - .1 * t, 1, 1);
        }
        decay.apply(out, t);
        for (int j = 0; j < rig.jointCount; j++) {
          final q = out.rotations.sublist(j * 4, j * 4 + 4);
          expect(q.every((x) => x.isFinite), isTrue);
          expect(q.fold<double>(0, (v, x) => v + x * x), closeTo(1, 1e-9));
          if (j > 0) expect(q, out.rotations.sublist(0, 4));
        }
        rows.add([t, ...out.rotations.sublist(0, 4), out.scales[0]]);
      }
      final enter = [
        for (int k = 1; k <= 5; k++) (rows[1][k] - rows.first[k]) / epsilon,
      ];
      final exit = [
        for (int k = 1; k <= 5; k++)
          (rows.last[k] - rows[rows.length - 2][k]) / epsilon,
      ];
      final expected = [b, -a, 0.0, 0.0, .2];
      final end = [0.0, .5 * cos(.25), 0.0, -.5 * sin(.25), -.1];
      for (int k = 0; k < 5; k++) {
        expect(enter[k], closeTo(expected[k], .0001));
        expect(exit[k], closeTo(end[k], .0001));
      }
      log.add({
        'angle': angle,
        'joints': rig.jointCount,
        'samples': rows,
        'entry': enter,
        'expectedEntry': expected,
        'exit': exit,
        'expectedExit': end,
      });
    }
    record('024-rotation', log);
    final pose = PoseBuffer(rig);
    expect(() => InertialDecay(pose, null, 0, .2, durations: {0: -1}), invalid);
    final snap = InertialDecay(pose, null, 0, 0);
    final out = PoseBuffer(rig)..setTranslation(0, 2, 3, 4);
    snap.apply(out, 0);
    expect(out.translations.sublist(0, 3), [2, 3, 4]);
  });
}
