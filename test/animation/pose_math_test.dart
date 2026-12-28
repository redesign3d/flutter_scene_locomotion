import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_math.dart';

import 'pose_fixtures.dart';
import 'pose_reference.dart';

List<double> _axisAngle(double ax, double ay, double az, double radians) {
  return fixtureAxisAngle(ax, ay, az, radians);
}

List<double> _referenceSlerp(List<double> a, List<double> b, double t) {
  final na = refNormalizeQuat(a);
  var nb = refNormalizeQuat(b);
  var dot = na[0] * nb[0] + na[1] * nb[1] + na[2] * nb[2] + na[3] * nb[3];
  if (dot < 0) {
    nb = <double>[-nb[0], -nb[1], -nb[2], -nb[3]];
    dot = -dot;
  }
  if (dot > 0.9999999) {
    return refNormalizeQuat(<double>[
      na[0] + (nb[0] - na[0]) * t,
      na[1] + (nb[1] - na[1]) * t,
      na[2] + (nb[2] - na[2]) * t,
      na[3] + (nb[3] - na[3]) * t,
    ]);
  }
  final theta = math.acos(dot.clamp(-1.0, 1.0));
  final sinTheta = math.sin(theta);
  final wa = math.sin((1 - t) * theta) / sinTheta;
  final wb = math.sin(t * theta) / sinTheta;
  return refNormalizeQuat(<double>[
    wa * na[0] + wb * nb[0],
    wa * na[1] + wb * nb[1],
    wa * na[2] + wb * nb[2],
    wa * na[3] + wb * nb[3],
  ]);
}

double _quatDifference(List<double> a, List<double> b) {
  final na = refNormalizeQuat(a);
  final nb = refNormalizeQuat(b);
  var maxDiff = 0.0;
  for (var i = 0; i < 4; i++) {
    final direct = (na[i] - nb[i]).abs();
    final flipped = (na[i] + nb[i]).abs();
    final diff = math.min(direct, flipped);
    if (diff > maxDiff) maxDiff = diff;
  }
  return maxDiff;
}

void main() {
  group('quaternion normalization and algebra', () {
    test('normalize produces unit length and handles sign and zero', () {
      final q = quatNormalize(<double>[3, 4, 0, 0]);
      expect(refQuatNormError(q), lessThan(1e-12));
      expect(q[0], closeTo(0.6, 1e-12));
      expect(q[1], closeTo(0.8, 1e-12));

      final negated = quatNormalize(<double>[-3, -4, 0, 0]);
      expect(_quatDifference(q, negated), lessThan(1e-12));

      final zero = quatNormalize(<double>[0, 0, 0, 0]);
      expect(zero, <double>[0, 0, 0, 1]);

      expect(
        () => quatNormalize(<double>[double.nan, 0, 0, 1]),
        throwsArgumentError,
      );
      expect(
        () => quatNormalize(<double>[0, 0, 0, double.infinity]),
        throwsArgumentError,
      );
    });

    test('conjugate and inverse undo rotation', () {
      final q = _axisAngle(1, 2, 3, 0.9);
      final identity = quatMultiply(q, quatConjugate(q));
      expect(_quatDifference(identity, <double>[0, 0, 0, 1]), lessThan(1e-12));

      final inverse = quatInverse(q);
      final invertBack = quatMultiply(inverse, q);
      expect(
        _quatDifference(invertBack, <double>[0, 0, 0, 1]),
        lessThan(1e-12),
      );
      expect(quatInverse(<double>[0, 0, 0, 0]), <double>[0, 0, 0, 1]);
      expect(
        () => quatInverse(<double>[0, 0, double.nan, 1]),
        throwsArgumentError,
      );
    });

    test('multiply composition order matches sequential rotations', () {
      final a = _axisAngle(0.3, 1.0, -0.2, 0.7);
      final b = _axisAngle(1.0, -0.4, 0.6, 1.1);
      final v = <double>[0.4, -0.7, 0.9];
      final ab = quatMultiply(a, b);
      final composed = quatRotateVector(ab, v);
      final sequential = quatRotateVector(a, quatRotateVector(b, v));
      for (var i = 0; i < 3; i++) {
        expect(composed[i], closeTo(sequential[i], 1e-12));
      }

      final alias = Float64List.fromList(<double>[1, 2, 3, 4]);
      quatMultiplyInto(alias, 0, alias, 0, alias, 0);
      final squared = quatMultiply(<double>[1, 2, 3, 4], <double>[1, 2, 3, 4]);
      for (var i = 0; i < 4; i++) {
        expect(alias[i], closeTo(squared[i], 0));
      }
    });

    test('axis angle uses right-handed rotation and guards zero axis', () {
      final qy = quatFromAxisAngle(<double>[0, 1, 0], math.pi / 2);
      final rotatedX = quatRotateVector(qy, <double>[1, 0, 0]);
      expect(rotatedX[0], closeTo(0, 1e-12));
      expect(rotatedX[1], closeTo(0, 1e-12));
      expect(rotatedX[2], closeTo(-1, 1e-12));

      final qzNonUnitAxis = quatFromAxisAngle(<double>[0, 0, 5], math.pi / 2);
      final rotatedXz = quatRotateVector(qzNonUnitAxis, <double>[1, 0, 0]);
      expect(rotatedXz[0], closeTo(0, 1e-12));
      expect(rotatedXz[1], closeTo(1, 1e-12));
      expect(rotatedXz[2], closeTo(0, 1e-12));

      final qx = quatFromAxisAngle(<double>[2, 0, 0], math.pi / 2);
      final rotatedY = quatRotateVector(qx, <double>[0, 1, 0]);
      expect(rotatedY[0], closeTo(0, 1e-12));
      expect(rotatedY[1], closeTo(0, 1e-12));
      expect(rotatedY[2], closeTo(1, 1e-12));

      // Zero-length axis produces identity regardless of angle.
      expect(quatFromAxisAngle(<double>[0, 0, 0], 1.234), <double>[0, 0, 0, 1]);
      expect(
        () => quatFromAxisAngle(<double>[0, double.nan, 1], 0.5),
        throwsArgumentError,
      );
      expect(
        () => quatFromAxisAngle(<double>[0, 1, 0], double.infinity),
        throwsArgumentError,
      );

      // Zero-length vector and zero-length quaternion are safe.
      expect(
        quatRotateVector(_axisAngle(1, 0, 0, 0.5), <double>[0, 0, 0]),
        <double>[0, 0, 0],
      );
      final identity = quatRotateVector(
        <double>[0, 0, 0, 0],
        <double>[1, 2, 3],
      );
      expect(identity[0], closeTo(1, 1e-12));
      expect(identity[1], closeTo(2, 1e-12));
      expect(identity[2], closeTo(3, 1e-12));
      expect(
        () => quatRotateVector(
          <double>[0, 0, 0, 1],
          <double>[1, double.infinity, 0],
        ),
        throwsArgumentError,
      );
    });
  });

  group('quaternion interpolation', () {
    test('endpoints and midpoint match independent reference slerp', () {
      final a = _axisAngle(0.5, 0.7, -0.3, 0.4);
      final b = _axisAngle(-0.2, 0.9, 0.4, 2.1);
      for (final t in <double>[0, 0.25, 0.5, 0.75, 1]) {
        final actual = quatSlerp(a, b, t);
        final expected = _referenceSlerp(a, b, t);
        expect(_quatDifference(actual, expected), lessThan(1e-12));
        expect(refQuatNormError(actual), lessThan(1e-12));
      }
      expect(_quatDifference(quatSlerp(a, b, 0), a), lessThan(1e-12));
      expect(_quatDifference(quatSlerp(a, b, 1), b), lessThan(1e-12));
    });

    test('sign flips keep shortest arc and never spin', () {
      final q10 = _axisAngle(1, 0, 0, 10 * math.pi / 180);
      final q20 = _axisAngle(1, 0, 0, 20 * math.pi / 180);
      final negated = <double>[-q20[0], -q20[1], -q20[2], -q20[3]];

      final positive = quatSlerp(q10, q20, 0.5);
      final flipped = quatSlerp(q10, negated, 0.5);
      expect(_quatDifference(positive, flipped), lessThan(1e-12));
      // Midpoint is 5 degrees from q10, not 175 degrees.
      final expected = _axisAngle(1, 0, 0, 15 * math.pi / 180);
      expect(_quatDifference(positive, expected), lessThan(1e-9));
      expect(refAngleDeg(positive, q10), closeTo(5.0, 1e-6));

      // q and -q endpoints are identical rotations: constant, no spin.
      final identity = <double>[0, 0, 0, 1];
      final negIdentity = <double>[0, 0, 0, -1];
      for (final t in <double>[0, 0.25, 0.5, 0.75, 1]) {
        final mid = quatSlerp(identity, negIdentity, t);
        expect(_quatDifference(mid, identity), lessThan(1e-12));
        expect(refQuatNormError(mid), lessThan(1e-12));
      }
      // Start rotated, end negated equivalent: shortest arc 10 degrees.
      final q30 = _axisAngle(1, 0, 0, 30 * math.pi / 180);
      final negQ30 = <double>[-q30[0], -q30[1], -q30[2], -q30[3]];
      final mid2 = quatSlerp(q20, negQ30, 0.5);
      expect(
        _quatDifference(mid2, _axisAngle(1, 0, 0, 25 * math.pi / 180)),
        lessThan(1e-9),
      );
    });

    test('small angles stay accurate across the nlerp threshold', () {
      for (final degrees in <double>[1e-6, 1e-4, 1e-3, 0.01, 0.1, 1.0]) {
        final radians = degrees * math.pi / 180;
        final a = _axisAngle(0.3, -0.5, 0.8, 0.2);
        final delta = _axisAngle(0.3, -0.5, 0.8, radians);
        final b = quatMultiply(a, delta);
        final mid = quatSlerp(a, b, 0.5);
        final expected = quatMultiply(
          a,
          _axisAngle(0.3, -0.5, 0.8, radians * 0.5),
        );
        expect(_quatDifference(mid, expected), lessThan(1e-9));
        expect(refQuatNormError(mid), lessThan(1e-12));
        // Also midpoint between identity and tiny rotation about Z.
        final tiny = _axisAngle(0, 0, 1, radians);
        final expectedTiny = _axisAngle(0, 0, 1, radians * 0.5);
        final actualTiny = quatSlerp(<double>[0, 0, 0, 1], tiny, 0.5);
        expect(_quatDifference(actualTiny, expectedTiny), lessThan(1e-9));
      }
    });

    test('near-180 and exact-180 degree rotations use the short arc', () {
      for (final degrees in <double>[179.0, 179.9, 179.999, 180.0]) {
        final radians = degrees * math.pi / 180;
        final end = _axisAngle(0, 0, 1, radians);
        final mid = quatSlerp(<double>[0, 0, 0, 1], end, 0.5);
        final expected = _axisAngle(0, 0, 1, radians * 0.5);
        expect(_quatDifference(mid, expected), lessThan(1e-9));
        expect(refQuatNormError(mid), lessThan(1e-12));
      }
      // Halfway between 170 and -170 degrees (equivalent to 190) is 180.
      final a = _axisAngle(0, 0, 1, 170 * math.pi / 180);
      final b = _axisAngle(0, 0, 1, -170 * math.pi / 180);
      final mid = quatSlerp(a, b, 0.5);
      expect(
        _quatDifference(mid, _axisAngle(0, 0, 1, math.pi)),
        lessThan(1e-9),
      );
    });

    test('slerp stays normalized including extrapolation', () {
      final a = _axisAngle(1, 1, 0, 0.5);
      final b = _axisAngle(0, 1, 1, 1.7);
      for (final t in <double>[-0.5, 0, 0.1, 0.5, 0.9, 1, 1.5]) {
        final q = quatSlerp(a, b, t);
        expect(q.every((v) => v.isFinite), isTrue);
        expect(refQuatNormError(q), lessThan(1e-12));
      }
      expect(() => quatSlerp(a, b, double.nan), throwsArgumentError);
      expect(
        () => quatSlerp(
          <double>[0, 0, 0, 1],
          <double>[double.infinity, 0, 0, 1],
          0.5,
        ),
        throwsArgumentError,
      );
    });
  });

  group('matrix helpers', () {
    test('quatToMatrix4 matches rotating basis vectors', () {
      final q = _axisAngle(0.3, -0.7, 0.5, 1.3);
      final matrix = quatToMatrix4(q);
      for (var axis = 0; axis < 3; axis++) {
        final basis = <double>[0, 0, 0]..[axis] = 1;
        final rotated = quatRotateVector(q, basis);
        for (var row = 0; row < 3; row++) {
          expect(
            matrix[axis * 4 + row],
            closeTo(rotated[row], 1e-12),
            reason: 'column $axis row $row',
          );
        }
      }
      expect(matrix[3], 0);
      expect(matrix[7], 0);
      expect(matrix[11], 0);
      expect(matrix[12], 0);
      expect(matrix[13], 0);
      expect(matrix[14], 0);
      expect(matrix[15], 1);
    });

    test('composeTrsMatrix matches independent composition', () {
      final t = <double>[0.5, -0.25, 0.75];
      final q = _axisAngle(0.4, 0.8, -0.1, 1.1);
      final s = <double>[2.0, 0.5, 1.25];
      final actual = composeTrsMatrix(t, q, s);
      final expected = refComposeTrs(t[0], t[1], t[2], q, s[0], s[1], s[2]);
      for (var i = 0; i < 16; i++) {
        expect(actual[i], closeTo(expected[i], 1e-12), reason: 'index $i');
      }
      // Zero quaternion composes as identity rotation (finite guard safe).
      final withZeroQuat = composeTrsMatrix(
        <double>[1, 2, 3],
        <double>[0, 0, 0, 0],
        <double>[1, 1, 1],
      );
      expect(withZeroQuat[0], closeTo(1, 0));
      expect(withZeroQuat[5], closeTo(1, 0));
      expect(withZeroQuat[10], closeTo(1, 0));
      expect(withZeroQuat[12], closeTo(1, 0));
      expect(withZeroQuat[13], closeTo(2, 0));
      expect(withZeroQuat[14], closeTo(3, 0));
      expect(
        () => composeTrsMatrix(<double>[double.nan, 0, 0], q, s),
        throwsArgumentError,
      );
    });

    test(
      'composeTrsMatrixInto is alias-safe for translation, rotation and scale',
      () {
        final t = <double>[0.5, -0.25, 0.75];
        final q = _axisAngle(0.4, 0.8, -0.1, 1.1);
        final s = <double>[2.0, 0.5, 1.25];
        final expected = composeTrsMatrix(t, q, s);

        void expectMatches(Float64List actual, String label) {
          for (var i = 0; i < 16; i++) {
            expect(
              actual[i],
              closeTo(expected[i], 1e-12),
              reason: '$label[$i]',
            );
          }
        }

        // out aliases the translation list.
        final aliasT = Float64List(16);
        aliasT.setRange(0, 3, t);
        composeTrsMatrixInto(aliasT, 0, q, 0, s, 0, aliasT, 0);
        expectMatches(aliasT, 'aliasT');

        // out aliases the rotation list.
        final aliasQ = Float64List(16);
        aliasQ.setRange(0, 4, q);
        composeTrsMatrixInto(t, 0, aliasQ, 0, s, 0, aliasQ, 0);
        expectMatches(aliasQ, 'aliasQ');

        // out aliases the scale list.
        final aliasS = Float64List(16);
        aliasS.setRange(0, 3, s);
        composeTrsMatrixInto(t, 0, q, 0, aliasS, 0, aliasS, 0);
        expectMatches(aliasS, 'aliasS');
      },
    );

    test('matrix4ToQuat round-trips rotation and scaled TRS', () {
      final q = _axisAngle(-0.6, 0.2, 0.9, 2.4);
      final fromRotation = matrix4ToQuat(quatToMatrix4(q));
      expect(_quatDifference(fromRotation, q), lessThan(1e-12));

      final trs = composeTrsMatrix(<double>[1, 2, 3], q, <double>[2, 0.5, 1.5]);
      final fromTrs = matrix4ToQuat(trs);
      expect(_quatDifference(fromTrs, q), lessThan(1e-12));
      expect(refQuatNormError(fromTrs), lessThan(1e-12));
    });

    test('invertMatrix4 inverts affine TRS and rejects singular input', () {
      final matrix = composeTrsMatrix(
        <double>[0.5, -1.25, 3.0],
        _axisAngle(0.2, 0.9, -0.4, 1.7),
        <double>[2.0, 0.5, 1.25],
      );
      final inverse = invertMatrix4(matrix);
      final product = multiplyMatrix4(matrix, inverse);
      for (var i = 0; i < 16; i++) {
        final expected = i % 5 == 0 ? 1.0 : 0.0;
        expect(product[i], closeTo(expected, 1e-12), reason: 'index $i');
      }
      final reverse = multiplyMatrix4(inverse, matrix);
      for (var i = 0; i < 16; i++) {
        final expected = i % 5 == 0 ? 1.0 : 0.0;
        expect(reverse[i], closeTo(expected, 1e-12), reason: 'index $i');
      }

      // Aliasing: out may be the same list as input.
      final alias = Float64List.fromList(matrix);
      expect(invertMatrix4Into(alias, 0, alias, 0), isTrue);
      for (var i = 0; i < 16; i++) {
        expect(alias[i], closeTo(inverse[i], 1e-12));
      }

      // Singular: zero scale axis and coplanar axes.
      final zeroScale = composeTrsMatrix(
        <double>[0, 0, 0],
        <double>[0, 0, 0, 1],
        <double>[0, 1, 1],
      );
      expect(() => invertMatrix4(zeroScale), throwsArgumentError);
      final coplanar = <double>[
        1, 0, 0, 0, //
        0, 1, 0, 0, //
        1, 1, 0, 0, //
        0, 0, 0, 1, //
      ];
      expect(() => invertMatrix4(coplanar), throwsArgumentError);

      // Non-affine and non-finite input are rejected.
      final nonAffine = Float64List.fromList(matrix)..[3] = 0.25;
      expect(() => invertMatrix4(nonAffine), throwsArgumentError);
      final nonFinite = Float64List.fromList(matrix)..[5] = double.nan;
      expect(() => invertMatrix4(nonFinite), throwsArgumentError);
    });

    test('multiplyMatrix4Into is alias-safe for a and b', () {
      final a = composeTrsMatrix(
        <double>[0.1, 0.2, 0.3],
        _axisAngle(1, 0, 0, 0.4),
        <double>[1.5, 1, 1],
      );
      final b = composeTrsMatrix(
        <double>[-0.4, 0.7, 0.2],
        _axisAngle(0, 1, 0, 0.9),
        <double>[1, 2, 0.5],
      );
      final expected = multiplyMatrix4(a, b);
      final aliasA = Float64List.fromList(a);
      multiplyMatrix4Into(aliasA, 0, b, 0, aliasA, 0);
      for (var i = 0; i < 16; i++) {
        expect(aliasA[i], closeTo(expected[i], 1e-12));
      }
      final aliasB = Float64List.fromList(b);
      multiplyMatrix4Into(a, 0, aliasB, 0, aliasB, 0);
      for (var i = 0; i < 16; i++) {
        expect(aliasB[i], closeTo(expected[i], 1e-12));
      }
    });

    test(
      'decomposeTrsMatrixInto recovers TRS, handles mirrors and detects shear',
      () {
        final t = <double>[0.5, -0.25, 1.5];
        final q = _axisAngle(0.3, -0.8, 0.6, 1.9);
        final s = <double>[2.0, 0.5, 1.25];
        final matrix = composeTrsMatrix(t, q, s);
        final out = Float64List(10);
        expect(
          decomposeTrsMatrixInto(matrix, 0, out, 0),
          MatrixDecompositionIssue.none,
        );
        expect(out[0], closeTo(t[0], 1e-12));
        expect(out[1], closeTo(t[1], 1e-12));
        expect(out[2], closeTo(t[2], 1e-12));
        expect(_quatDifference(out.sublist(3, 7), q), lessThan(1e-12));
        expect(out[7], closeTo(s[0], 1e-12));
        expect(out[8], closeTo(s[1], 1e-12));
        expect(out[9], closeTo(s[2], 1e-12));

        // Mirrored transform: negative determinant becomes negative sx.
        final mirrored = composeTrsMatrix(t, q, <double>[-2.0, 0.5, 1.25]);
        final mirrorOut = Float64List(10);
        expect(
          decomposeTrsMatrixInto(mirrored, 0, mirrorOut, 0),
          MatrixDecompositionIssue.none,
        );
        expect(mirrorOut[7], closeTo(-2.0, 1e-12));
        expect(mirrorOut[8], closeTo(0.5, 1e-12));
        expect(mirrorOut[9], closeTo(1.25, 1e-12));
        final rebuilt = refComposeTrs(
          mirrorOut[0],
          mirrorOut[1],
          mirrorOut[2],
          mirrorOut.sublist(3, 7),
          mirrorOut[7],
          mirrorOut[8],
          mirrorOut[9],
        );
        for (var i = 0; i < 16; i++) {
          expect(rebuilt[i], closeTo(mirrored[i], 1e-12));
        }

        // Shear: diag(2,1,1) applied to a 30 degree Z rotation.
        const c = 0.8660254037844387;
        const ss = 0.49999999999999994;
        final sheared = <double>[
          2 * c, ss, 0, 0, //
          -2 * ss, c, 0, 0, //
          0, 0, 1, 0, //
          0.3, 0.2, 0.1, 1, //
        ];
        expect(
          decomposeTrsMatrixInto(sheared, 0, out, 0),
          MatrixDecompositionIssue.shear,
        );

        // Singular: zero column; coplanar columns; zero-length scale.
        final zeroColumn = <double>[
          0, 0, 0, 0, //
          0, 1, 0, 0, //
          0, 0, 1, 0, //
          0, 0, 0, 1, //
        ];
        expect(
          decomposeTrsMatrixInto(zeroColumn, 0, out, 0),
          MatrixDecompositionIssue.singular,
        );
        final coplanar = <double>[
          1, 0, 0, 0, //
          0, 1, 0, 0, //
          1, 1, 0, 0, //
          0, 0, 0, 1, //
        ];
        expect(
          decomposeTrsMatrixInto(coplanar, 0, out, 0),
          MatrixDecompositionIssue.singular,
        );

        // Non-affine and non-finite matrices report distinct issues.
        final nonAffine = Float64List.fromList(matrix)..[3] = 0.5;
        expect(
          decomposeTrsMatrixInto(nonAffine, 0, out, 0),
          MatrixDecompositionIssue.notAffine,
        );
        final nonFinite = Float64List.fromList(matrix)..[5] = double.nan;
        expect(
          decomposeTrsMatrixInto(nonFinite, 0, out, 0),
          MatrixDecompositionIssue.nonFinite,
        );
        expect(() => matrix4ToQuat(sheared), throwsArgumentError);
      },
    );
  });
}
