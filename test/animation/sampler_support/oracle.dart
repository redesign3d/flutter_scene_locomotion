/// Independent reference implementation used only by SL-005 tests.
///
/// Deliberately uses straightforward scalar math and linear scans instead of
/// the production sampler, pose_math helpers, cursor or Hermite helpers so the
/// tests compare production code against an independent oracle.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';

/// Normalizes a quaternion `[x, y, z, w]`; zero length becomes identity.
List<double> oracleNormalizeQuat(List<double> q) {
  final length = math.sqrt(
    q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3],
  );
  if (length == 0) return <double>[0, 0, 0, 1];
  return <double>[q[0] / length, q[1] / length, q[2] / length, q[3] / length];
}

/// Shortest-arc spherical interpolation between two quaternions.
List<double> oracleSlerp(List<double> rawA, List<double> rawB, double u) {
  final a = oracleNormalizeQuat(rawA);
  var b = oracleNormalizeQuat(rawB);
  var dot = a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];
  if (dot < 0) {
    b = <double>[-b[0], -b[1], -b[2], -b[3]];
    dot = -dot;
  }
  List<double> result;
  if (dot > 0.999999) {
    result = <double>[
      a[0] + (b[0] - a[0]) * u,
      a[1] + (b[1] - a[1]) * u,
      a[2] + (b[2] - a[2]) * u,
      a[3] + (b[3] - a[3]) * u,
    ];
  } else {
    final theta = math.acos(dot.clamp(-1.0, 1.0));
    final sinTheta = math.sin(theta);
    final wa = math.sin((1 - u) * theta) / sinTheta;
    final wb = math.sin(u * theta) / sinTheta;
    result = <double>[
      wa * a[0] + wb * b[0],
      wa * a[1] + wb * b[1],
      wa * a[2] + wb * b[2],
      wa * a[3] + wb * b[3],
    ];
  }
  return oracleNormalizeQuat(result);
}

double _oracleCubicComponent(
  Float64List values,
  int key0,
  int key1,
  int component,
  int componentCount,
  double dt,
  double u,
) {
  final stride = componentCount * 3;
  final base0 = key0 * stride;
  final base1 = key1 * stride;
  final v0 = values[base0 + componentCount + component];
  final out0 = values[base0 + 2 * componentCount + component];
  final v1 = values[base1 + componentCount + component];
  final in1 = values[base1 + component];
  final u2 = u * u;
  final u3 = u2 * u;
  return (2 * u3 - 3 * u2 + 1) * v0 +
      dt * (u3 - 2 * u2 + u) * out0 +
      (-2 * u3 + 3 * u2) * v1 +
      dt * (u3 - u2) * in1;
}

/// Samples scalar values for a track at an already-wrapped time `t` using a
/// linear scan over keys.
List<double> oracleSampleTrack(MotionTrack track, double t) {
  final times = track.times;
  final values = track.values;
  final n = times.length;
  final components = track.componentCount;
  final cubic = track.interpolation == MotionInterpolation.cubicSpline;
  final valueOffset = cubic ? components : 0;
  final stride = cubic ? components * 3 : components;

  List<double> keyValue(int key) => <double>[
    for (var c = 0; c < components; c++) values[key * stride + valueOffset + c],
  ];

  if (track.interpolation == MotionInterpolation.constant || n == 1) {
    return keyValue(0);
  }
  if (t < times[0]) return keyValue(0);
  if (t >= times[n - 1]) return keyValue(n - 1);
  var k = 0;
  while (k + 1 < n && times[k + 1] <= t) {
    k++;
  }
  if (t == times[k]) return keyValue(k);
  if (track.interpolation == MotionInterpolation.step) return keyValue(k);
  final t0 = times[k];
  final t1 = times[k + 1];
  final u = (t - t0) / (t1 - t0);
  if (track.interpolation == MotionInterpolation.linear) {
    final a = keyValue(k);
    final b = keyValue(k + 1);
    if (track.channel == MotionChannel.rotation) {
      return oracleSlerp(a, b, u);
    }
    return <double>[
      for (var c = 0; c < components; c++) a[c] + (b[c] - a[c]) * u,
    ];
  }
  // cubicSpline
  if (track.channel == MotionChannel.rotation) {
    final raw = <double>[
      for (var c = 0; c < 4; c++)
        _oracleCubicComponent(values, k, k + 1, c, 4, t1 - t0, u),
    ];
    return oracleNormalizeQuat(raw);
  }
  return <double>[
    for (var c = 0; c < 3; c++)
      _oracleCubicComponent(values, k, k + 1, c, 3, t1 - t0, u),
  ];
}

/// Samples a scalar curve at an already-wrapped time `t`.
double oracleSampleCurve(ScalarCurve curve, double t) {
  final times = curve.times;
  final values = curve.values;
  final n = times.length;
  if (curve.interpolation == MotionInterpolation.constant || n == 1) {
    return curve.interpolation == MotionInterpolation.cubicSpline
        ? values[1]
        : values[0];
  }
  final stride = curve.interpolation == MotionInterpolation.cubicSpline ? 3 : 1;
  final valueOffset = stride == 3 ? 1 : 0;
  double valueAt(int key) => values[key * stride + valueOffset];
  if (t < times[0]) return valueAt(0);
  if (t >= times[n - 1]) return valueAt(n - 1);
  var k = 0;
  while (k + 1 < n && times[k + 1] <= t) {
    k++;
  }
  if (t == times[k]) return valueAt(k);
  switch (curve.interpolation) {
    case MotionInterpolation.constant:
      return valueAt(0);
    case MotionInterpolation.step:
      return valueAt(k);
    case MotionInterpolation.linear:
      final u = (t - times[k]) / (times[k + 1] - times[k]);
      final a = valueAt(k);
      final b = valueAt(k + 1);
      return a + (b - a) * u;
    case MotionInterpolation.cubicSpline:
      final dt = times[k + 1] - times[k];
      final u = (t - times[k]) / dt;
      return _oracleCubicComponent(values, k, k + 1, 0, 1, dt, u);
  }
}

/// Wraps a local time using the documented sampleAt convention.
double oracleWrapTime(double duration, double t) {
  if (duration == 0) return 0;
  if (t >= 0 && t <= duration) return t;
  var wrapped = t % duration;
  if (wrapped < 0) wrapped += duration;
  if (wrapped >= duration) wrapped = 0;
  return wrapped;
}

/// Angle in radians between two rotations given as `[x, y, z, w]`.
double quatAngle(AngleQuat a, AngleQuat b) =>
    2 *
    math.acos(
      (a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w).abs().clamp(0.0, 1.0),
    );

/// Simple named quaternion for test comparisons.
final class AngleQuat {
  const AngleQuat(this.x, this.y, this.z, this.w);
  final double x;
  final double y;
  final double z;
  final double w;
}
