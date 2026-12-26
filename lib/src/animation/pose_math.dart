/// Double-precision pose math used by pose buffers, samplers and bindings.
///
/// Conventions (shared across Epic A):
/// * Quaternions are `[x, y, z, w]` and rotate column vectors: `v' = q v q*`.
/// * Matrices are 4x4, column-major (`m[column * 4 + row]`), so translation is
///   stored at `m[12..14]` and a local transform is `T * R * S`.
/// * A transform is representable as TRS when its linear basis, after
///   removing per-axis scale, is orthonormal within [_trsShearTolerance].
///
/// Every `*Into` helper writes into caller-provided lists at an offset and
/// never allocates; the list-returning helpers are thin wrappers that allocate
/// a fresh `Float64List` result. All `*Into` helpers read their inputs into
/// locals before writing, so `out` may alias any input list.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// Orthogonality tolerance used when deciding whether a matrix is pure TRS.
const double _trsShearTolerance = 1e-6;

/// Largest component magnitude treated as a zero-length quaternion or axis.
const double _zeroLengthTolerance = 1e-12;

/// Threshold below which quaternion interpolation falls back to nlerp.
const double _slerpNlerpThreshold = 0.9999999;

/// Orthogonality deviation above which [decomposeTrsMatrixInto] reports shear.
///
/// A transform produced by composing representable TRS values in double
/// precision has deviation near machine epsilon (~1e-15). Values above this
/// tolerance indicate nonuniform scale combined with a relative rotation.
const double poseTrsShearTolerance = _trsShearTolerance;

/// Outcome of decomposing a matrix or component-space transform into TRS.
enum MatrixDecompositionIssue {
  /// The transform is representable as translation, rotation and scale.
  none,

  /// The transform is not an affine matrix (its bottom row is not 0,0,0,1).
  notAffine,

  /// The transform contains non-finite values.
  nonFinite,

  /// A scale axis is zero-length or the linear basis is not invertible.
  singular,

  /// The linear basis is sheared and cannot be represented as TRS.
  shear,
}

void _requireRange(List<double> list, int offset, int count, String name) {
  if (offset < 0 || list.length < offset + count) {
    throw RangeError(
      '$name needs $count elements at offset $offset, '
      'but length is ${list.length}',
    );
  }
}

void _requireFinite(double value, String name) {
  if (!value.isFinite) {
    throw ArgumentError.value(value, name, 'must be finite');
  }
}

void _requireFiniteList(
  List<double> values,
  int offset,
  int count,
  String name,
) {
  _requireRange(values, offset, count, name);
  for (var i = 0; i < count; i++) {
    final value = values[offset + i];
    if (!value.isFinite) {
      throw ArgumentError.value(
        value,
        '$name[${offset + i}]',
        'must be finite',
      );
    }
  }
}

/// Normalizes `q[qOffset..qOffset+4)` into `out[outOffset..outOffset+4)`.
///
/// A finite zero-length quaternion becomes the identity `[0, 0, 0, 1]`.
/// Non-finite components throw [ArgumentError].
void quatNormalizeInto(
  List<double> q,
  int qOffset,
  List<double> out,
  int outOffset,
) {
  _requireFiniteList(q, qOffset, 4, 'q');
  _requireRange(out, outOffset, 4, 'out');
  final x = q[qOffset];
  final y = q[qOffset + 1];
  final z = q[qOffset + 2];
  final w = q[qOffset + 3];
  final largest = math.max(
    math.max(x.abs(), y.abs()),
    math.max(z.abs(), w.abs()),
  );
  if (largest <= _zeroLengthTolerance) {
    out[outOffset] = 0;
    out[outOffset + 1] = 0;
    out[outOffset + 2] = 0;
    out[outOffset + 3] = 1;
    return;
  }
  final sx = x / largest;
  final sy = y / largest;
  final sz = z / largest;
  final sw = w / largest;
  final length = math.sqrt(sx * sx + sy * sy + sz * sz + sw * sw);
  final inv = 1.0 / length;
  out[outOffset] = sx * inv;
  out[outOffset + 1] = sy * inv;
  out[outOffset + 2] = sz * inv;
  out[outOffset + 3] = sw * inv;
}

/// Returns a normalized copy of `q` (first four components).
List<double> quatNormalize(List<double> q) {
  final out = Float64List(4);
  quatNormalizeInto(q, 0, out, 0);
  return out;
}

/// Hamilton product `a * b` (apply `b` first, then `a`).
///
/// All reads happen before any write, so `out` may alias `a` or `b`.
void quatMultiplyInto(
  List<double> a,
  int aOffset,
  List<double> b,
  int bOffset,
  List<double> out,
  int outOffset,
) {
  _requireFiniteList(a, aOffset, 4, 'a');
  _requireFiniteList(b, bOffset, 4, 'b');
  _requireRange(out, outOffset, 4, 'out');
  final ax = a[aOffset];
  final ay = a[aOffset + 1];
  final az = a[aOffset + 2];
  final aw = a[aOffset + 3];
  final bx = b[bOffset];
  final by = b[bOffset + 1];
  final bz = b[bOffset + 2];
  final bw = b[bOffset + 3];
  out[outOffset] = aw * bx + ax * bw + ay * bz - az * by;
  out[outOffset + 1] = aw * by - ax * bz + ay * bw + az * bx;
  out[outOffset + 2] = aw * bz + ax * by - ay * bx + az * bw;
  out[outOffset + 3] = aw * bw - ax * bx - ay * by - az * bz;
}

/// Returns the Hamilton product `a * b`.
List<double> quatMultiply(List<double> a, List<double> b) {
  final out = Float64List(4);
  quatMultiplyInto(a, 0, b, 0, out, 0);
  return out;
}

/// Conjugate `[-x, -y, -z, w]`; the inverse for unit quaternions.
void quatConjugateInto(
  List<double> q,
  int qOffset,
  List<double> out,
  int outOffset,
) {
  _requireFiniteList(q, qOffset, 4, 'q');
  _requireRange(out, outOffset, 4, 'out');
  final x = q[qOffset];
  final y = q[qOffset + 1];
  final z = q[qOffset + 2];
  final w = q[qOffset + 3];
  out[outOffset] = -x;
  out[outOffset + 1] = -y;
  out[outOffset + 2] = -z;
  out[outOffset + 3] = w;
}

/// Returns the conjugate of `q`.
List<double> quatConjugate(List<double> q) {
  final out = Float64List(4);
  quatConjugateInto(q, 0, out, 0);
  return out;
}

/// Safe quaternion inverse: normalized conjugate. Zero-length input becomes
/// the identity rotation.
List<double> quatInverse(List<double> q) {
  final normalized = Float64List(4);
  quatNormalizeInto(q, 0, normalized, 0);
  final out = Float64List(4);
  quatConjugateInto(normalized, 0, out, 0);
  return out;
}

/// Spherical linear interpolation along the shortest arc.
///
/// Inputs are normalized; if their dot product is negative, `b` is negated so
/// `q` and `-q` represent the same rotation without spinning through the long
/// arc. Near-parallel inputs (dot above 0.9999999) use normalized linear
/// interpolation to stay accurate at small angles. `t` may lie outside
/// `[0, 1]`; interpolation extrapolates and the result is always unit length.
void quatSlerpInto(
  List<double> a,
  int aOffset,
  List<double> b,
  int bOffset,
  double t,
  List<double> out,
  int outOffset,
) {
  _requireFiniteList(a, aOffset, 4, 'a');
  _requireFiniteList(b, bOffset, 4, 'b');
  _requireRange(out, outOffset, 4, 'out');
  _requireFinite(t, 't');

  var ax = a[aOffset];
  var ay = a[aOffset + 1];
  var az = a[aOffset + 2];
  var aw = a[aOffset + 3];
  var largest = math.max(
    math.max(ax.abs(), ay.abs()),
    math.max(az.abs(), aw.abs()),
  );
  if (largest <= _zeroLengthTolerance) {
    ax = 0;
    ay = 0;
    az = 0;
    aw = 1;
  } else {
    final sx = ax / largest;
    final sy = ay / largest;
    final sz = az / largest;
    final sw = aw / largest;
    final inv = 1.0 / math.sqrt(sx * sx + sy * sy + sz * sz + sw * sw);
    ax = sx * inv;
    ay = sy * inv;
    az = sz * inv;
    aw = sw * inv;
  }

  var bx = b[bOffset];
  var by = b[bOffset + 1];
  var bz = b[bOffset + 2];
  var bw = b[bOffset + 3];
  largest = math.max(
    math.max(bx.abs(), by.abs()),
    math.max(bz.abs(), bw.abs()),
  );
  if (largest <= _zeroLengthTolerance) {
    bx = 0;
    by = 0;
    bz = 0;
    bw = 1;
  } else {
    final sx = bx / largest;
    final sy = by / largest;
    final sz = bz / largest;
    final sw = bw / largest;
    final inv = 1.0 / math.sqrt(sx * sx + sy * sy + sz * sz + sw * sw);
    bx = sx * inv;
    by = sy * inv;
    bz = sz * inv;
    bw = sw * inv;
  }

  var dot = ax * bx + ay * by + az * bz + aw * bw;
  if (dot < 0) {
    bx = -bx;
    by = -by;
    bz = -bz;
    bw = -bw;
    dot = -dot;
  }

  double rx;
  double ry;
  double rz;
  double rw;
  if (dot > _slerpNlerpThreshold) {
    rx = ax + (bx - ax) * t;
    ry = ay + (by - ay) * t;
    rz = az + (bz - az) * t;
    rw = aw + (bw - aw) * t;
  } else {
    final clampedDot = dot > 1 ? 1.0 : dot;
    final theta = math.acos(clampedDot);
    final sinTheta = math.sin(theta);
    final wa = math.sin((1 - t) * theta) / sinTheta;
    final wb = math.sin(t * theta) / sinTheta;
    rx = wa * ax + wb * bx;
    ry = wa * ay + wb * by;
    rz = wa * az + wb * bz;
    rw = wa * aw + wb * bw;
  }

  // Renormalize the interpolated result to remove rounding drift.
  final outLargest = math.max(
    math.max(rx.abs(), ry.abs()),
    math.max(rz.abs(), rw.abs()),
  );
  if (outLargest <= _zeroLengthTolerance) {
    out[outOffset] = 0;
    out[outOffset + 1] = 0;
    out[outOffset + 2] = 0;
    out[outOffset + 3] = 1;
    return;
  }
  final ox = rx / outLargest;
  final oy = ry / outLargest;
  final oz = rz / outLargest;
  final ow = rw / outLargest;
  final inv = 1.0 / math.sqrt(ox * ox + oy * oy + oz * oz + ow * ow);
  out[outOffset] = ox * inv;
  out[outOffset + 1] = oy * inv;
  out[outOffset + 2] = oz * inv;
  out[outOffset + 3] = ow * inv;
}

/// Returns the shortest-arc spherical interpolation between `a` and `b`.
List<double> quatSlerp(List<double> a, List<double> b, double t) {
  final out = Float64List(4);
  quatSlerpInto(a, 0, b, 0, t, out, 0);
  return out;
}

/// Rotates the 3-vector `v` by quaternion `q`.
///
/// `q` is normalized first (zero-length becomes identity); a zero-length `v`
/// yields `[0, 0, 0]`.
void quatRotateVectorInto(
  List<double> q,
  int qOffset,
  List<double> v,
  int vOffset,
  List<double> out,
  int outOffset,
) {
  _requireFiniteList(q, qOffset, 4, 'q');
  _requireFiniteList(v, vOffset, 3, 'v');
  _requireRange(out, outOffset, 3, 'out');
  var qx = q[qOffset];
  var qy = q[qOffset + 1];
  var qz = q[qOffset + 2];
  var qw = q[qOffset + 3];
  final largest = math.max(
    math.max(qx.abs(), qy.abs()),
    math.max(qz.abs(), qw.abs()),
  );
  if (largest <= _zeroLengthTolerance) {
    qx = 0;
    qy = 0;
    qz = 0;
    qw = 1;
  } else {
    final sx = qx / largest;
    final sy = qy / largest;
    final sz = qz / largest;
    final sw = qw / largest;
    final inv = 1.0 / math.sqrt(sx * sx + sy * sy + sz * sz + sw * sw);
    qx = sx * inv;
    qy = sy * inv;
    qz = sz * inv;
    qw = sw * inv;
  }
  final vx = v[vOffset];
  final vy = v[vOffset + 1];
  final vz = v[vOffset + 2];
  // t = 2 * cross(q.xyz, v); out = v + w * t + cross(q.xyz, t)
  final tx = 2 * (qy * vz - qz * vy);
  final ty = 2 * (qz * vx - qx * vz);
  final tz = 2 * (qx * vy - qy * vx);
  out[outOffset] = vx + qw * tx + (qy * tz - qz * ty);
  out[outOffset + 1] = vy + qw * ty + (qz * tx - qx * tz);
  out[outOffset + 2] = vz + qw * tz + (qx * ty - qy * tx);
}

/// Returns `v` rotated by quaternion `q`.
List<double> quatRotateVector(List<double> q, List<double> v) {
  final out = Float64List(3);
  quatRotateVectorInto(q, 0, v, 0, out, 0);
  return out;
}

/// Builds a unit quaternion from an axis and a right-handed angle in radians.
///
/// The axis need not be unit length; a zero-length axis yields identity.
void quatFromAxisAngleInto(
  List<double> axis,
  int axisOffset,
  double radians,
  List<double> out,
  int outOffset,
) {
  _requireFiniteList(axis, axisOffset, 3, 'axis');
  _requireFinite(radians, 'radians');
  _requireRange(out, outOffset, 4, 'out');
  final ax = axis[axisOffset];
  final ay = axis[axisOffset + 1];
  final az = axis[axisOffset + 2];
  final largest = math.max(math.max(ax.abs(), ay.abs()), az.abs());
  if (largest <= _zeroLengthTolerance) {
    out[outOffset] = 0;
    out[outOffset + 1] = 0;
    out[outOffset + 2] = 0;
    out[outOffset + 3] = 1;
    return;
  }
  final sx = ax / largest;
  final sy = ay / largest;
  final sz = az / largest;
  final inv = 1.0 / math.sqrt(sx * sx + sy * sy + sz * sz);
  final half = radians * 0.5;
  final sinHalf = math.sin(half);
  out[outOffset] = sx * inv * sinHalf;
  out[outOffset + 1] = sy * inv * sinHalf;
  out[outOffset + 2] = sz * inv * sinHalf;
  out[outOffset + 3] = math.cos(half);
}

/// Returns a unit quaternion rotating by `radians` around `axis`.
List<double> quatFromAxisAngle(List<double> axis, double radians) {
  final out = Float64List(4);
  quatFromAxisAngleInto(axis, 0, radians, out, 0);
  return out;
}

/// Writes the rotation matrix of `q` as a column-major 4x4 into `out`.
///
/// Translation is zero and the homogeneous row is `[0, 0, 0, 1]`.
void quatToMatrix4Into(
  List<double> q,
  int qOffset,
  List<double> out,
  int outOffset,
) {
  _requireFiniteList(q, qOffset, 4, 'q');
  _requireRange(out, outOffset, 16, 'out');
  var x = q[qOffset];
  var y = q[qOffset + 1];
  var z = q[qOffset + 2];
  var w = q[qOffset + 3];
  final largest = math.max(
    math.max(x.abs(), y.abs()),
    math.max(z.abs(), w.abs()),
  );
  if (largest <= _zeroLengthTolerance) {
    x = 0;
    y = 0;
    z = 0;
    w = 1;
  } else {
    final sx = x / largest;
    final sy = y / largest;
    final sz = z / largest;
    final sw = w / largest;
    final inv = 1.0 / math.sqrt(sx * sx + sy * sy + sz * sz + sw * sw);
    x = sx * inv;
    y = sy * inv;
    z = sz * inv;
    w = sw * inv;
  }
  final xx = x * x;
  final yy = y * y;
  final zz = z * z;
  final xy = x * y;
  final xz = x * z;
  final yz = y * z;
  final xw = x * w;
  final yw = y * w;
  final zw = z * w;
  out[outOffset] = 1 - 2 * (yy + zz);
  out[outOffset + 1] = 2 * (xy + zw);
  out[outOffset + 2] = 2 * (xz - yw);
  out[outOffset + 3] = 0;
  out[outOffset + 4] = 2 * (xy - zw);
  out[outOffset + 5] = 1 - 2 * (xx + zz);
  out[outOffset + 6] = 2 * (yz + xw);
  out[outOffset + 7] = 0;
  out[outOffset + 8] = 2 * (xz + yw);
  out[outOffset + 9] = 2 * (yz - xw);
  out[outOffset + 10] = 1 - 2 * (xx + yy);
  out[outOffset + 11] = 0;
  out[outOffset + 12] = 0;
  out[outOffset + 13] = 0;
  out[outOffset + 14] = 0;
  out[outOffset + 15] = 1;
}

/// Returns the column-major 4x4 rotation matrix of `q`.
List<double> quatToMatrix4(List<double> q) {
  final out = Float64List(16);
  quatToMatrix4Into(q, 0, out, 0);
  return out;
}

/// Composes `T * R * S` into a column-major 4x4 matrix.
///
/// The quaternion is normalized first (zero-length becomes identity).
/// Non-finite inputs throw [ArgumentError]. All inputs are read into locals
/// before any write, so `out` may alias `translation`, `rotation` or `scale`
/// (including overlapping offsets).
void composeTrsMatrixInto(
  List<double> translation,
  int tOffset,
  List<double> rotation,
  int rOffset,
  List<double> scale,
  int sOffset,
  List<double> out,
  int outOffset,
) {
  _requireFiniteList(translation, tOffset, 3, 'translation');
  _requireFiniteList(rotation, rOffset, 4, 'rotation');
  _requireFiniteList(scale, sOffset, 3, 'scale');
  _requireRange(out, outOffset, 16, 'out');

  // Normalize the rotation without allocating.
  var x = rotation[rOffset];
  var y = rotation[rOffset + 1];
  var z = rotation[rOffset + 2];
  var w = rotation[rOffset + 3];
  final largest = math.max(
    math.max(x.abs(), y.abs()),
    math.max(z.abs(), w.abs()),
  );
  if (largest <= _zeroLengthTolerance) {
    x = 0;
    y = 0;
    z = 0;
    w = 1;
  } else {
    final sx = x / largest;
    final sy = y / largest;
    final sz = z / largest;
    final sw = w / largest;
    final inv = 1.0 / math.sqrt(sx * sx + sy * sy + sz * sz + sw * sw);
    x = sx * inv;
    y = sy * inv;
    z = sz * inv;
    w = sw * inv;
  }

  final xx = x * x;
  final yy = y * y;
  final zz = z * z;
  final xy = x * y;
  final xz = x * z;
  final yz = y * z;
  final xw = x * w;
  final yw = y * w;
  final zw = z * w;

  // Columns of R, each scaled by the matching scale axis, plus translation.
  // Read every input before the first write so `out` may alias any input.
  final sxScale = scale[sOffset];
  final syScale = scale[sOffset + 1];
  final szScale = scale[sOffset + 2];
  final tx = translation[tOffset];
  final ty = translation[tOffset + 1];
  final tz = translation[tOffset + 2];

  out[outOffset] = (1 - 2 * (yy + zz)) * sxScale;
  out[outOffset + 1] = 2 * (xy + zw) * sxScale;
  out[outOffset + 2] = 2 * (xz - yw) * sxScale;
  out[outOffset + 3] = 0;
  out[outOffset + 4] = 2 * (xy - zw) * syScale;
  out[outOffset + 5] = (1 - 2 * (xx + zz)) * syScale;
  out[outOffset + 6] = 2 * (yz + xw) * syScale;
  out[outOffset + 7] = 0;
  out[outOffset + 8] = 2 * (xz + yw) * szScale;
  out[outOffset + 9] = 2 * (yz - xw) * szScale;
  out[outOffset + 10] = (1 - 2 * (xx + yy)) * szScale;
  out[outOffset + 11] = 0;
  out[outOffset + 12] = tx;
  out[outOffset + 13] = ty;
  out[outOffset + 14] = tz;
  out[outOffset + 15] = 1;
}

/// Returns the column-major 4x4 matrix `T * R * S`.
List<double> composeTrsMatrix(
  List<double> translation,
  List<double> rotation,
  List<double> scale,
) {
  final out = Float64List(16);
  composeTrsMatrixInto(translation, 0, rotation, 0, scale, 0, out, 0);
  return out;
}

/// Writes `a * b` (column-major 4x4, apply `b` then `a`) into `out`.
///
/// All inputs are read before any writes, so `out` may alias `a` or `b`.
void multiplyMatrix4Into(
  List<double> a,
  int aOffset,
  List<double> b,
  int bOffset,
  List<double> out,
  int outOffset,
) {
  _requireFiniteList(a, aOffset, 16, 'a');
  _requireFiniteList(b, bOffset, 16, 'b');
  _requireRange(out, outOffset, 16, 'out');
  final a0 = a[aOffset];
  final a1 = a[aOffset + 1];
  final a2 = a[aOffset + 2];
  final a3 = a[aOffset + 3];
  final a4 = a[aOffset + 4];
  final a5 = a[aOffset + 5];
  final a6 = a[aOffset + 6];
  final a7 = a[aOffset + 7];
  final a8 = a[aOffset + 8];
  final a9 = a[aOffset + 9];
  final a10 = a[aOffset + 10];
  final a11 = a[aOffset + 11];
  final a12 = a[aOffset + 12];
  final a13 = a[aOffset + 13];
  final a14 = a[aOffset + 14];
  final a15 = a[aOffset + 15];
  final b0 = b[bOffset];
  final b1 = b[bOffset + 1];
  final b2 = b[bOffset + 2];
  final b3 = b[bOffset + 3];
  final b4 = b[bOffset + 4];
  final b5 = b[bOffset + 5];
  final b6 = b[bOffset + 6];
  final b7 = b[bOffset + 7];
  final b8 = b[bOffset + 8];
  final b9 = b[bOffset + 9];
  final b10 = b[bOffset + 10];
  final b11 = b[bOffset + 11];
  final b12 = b[bOffset + 12];
  final b13 = b[bOffset + 13];
  final b14 = b[bOffset + 14];
  final b15 = b[bOffset + 15];
  out[outOffset] = a0 * b0 + a4 * b1 + a8 * b2 + a12 * b3;
  out[outOffset + 1] = a1 * b0 + a5 * b1 + a9 * b2 + a13 * b3;
  out[outOffset + 2] = a2 * b0 + a6 * b1 + a10 * b2 + a14 * b3;
  out[outOffset + 3] = a3 * b0 + a7 * b1 + a11 * b2 + a15 * b3;
  out[outOffset + 4] = a0 * b4 + a4 * b5 + a8 * b6 + a12 * b7;
  out[outOffset + 5] = a1 * b4 + a5 * b5 + a9 * b6 + a13 * b7;
  out[outOffset + 6] = a2 * b4 + a6 * b5 + a10 * b6 + a14 * b7;
  out[outOffset + 7] = a3 * b4 + a7 * b5 + a11 * b6 + a15 * b7;
  out[outOffset + 8] = a0 * b8 + a4 * b9 + a8 * b10 + a12 * b11;
  out[outOffset + 9] = a1 * b8 + a5 * b9 + a9 * b10 + a13 * b11;
  out[outOffset + 10] = a2 * b8 + a6 * b9 + a10 * b10 + a14 * b11;
  out[outOffset + 11] = a3 * b8 + a7 * b9 + a11 * b10 + a15 * b11;
  out[outOffset + 12] = a0 * b12 + a4 * b13 + a8 * b14 + a12 * b15;
  out[outOffset + 13] = a1 * b12 + a5 * b13 + a9 * b14 + a13 * b15;
  out[outOffset + 14] = a2 * b12 + a6 * b13 + a10 * b14 + a14 * b15;
  out[outOffset + 15] = a3 * b12 + a7 * b13 + a11 * b14 + a15 * b15;
}

/// Returns the column-major product `a * b`.
List<double> multiplyMatrix4(List<double> a, List<double> b) {
  final out = Float64List(16);
  multiplyMatrix4Into(a, 0, b, 0, out, 0);
  return out;
}

/// Inverts an affine column-major 4x4 matrix (bottom row `0, 0, 0, 1`).
///
/// Returns `false` without writing when the input is non-finite, not affine,
/// or singular (relative determinant or zero-length basis column within
/// tolerance). `out` may alias `m`.
bool invertMatrix4Into(
  List<double> m,
  int mOffset,
  List<double> out,
  int outOffset,
) {
  _requireRange(m, mOffset, 16, 'm');
  _requireRange(out, outOffset, 16, 'out');
  for (var i = 0; i < 16; i++) {
    if (!m[mOffset + i].isFinite) return false;
  }
  final m0 = m[mOffset];
  final m1 = m[mOffset + 1];
  final m2 = m[mOffset + 2];
  final m3 = m[mOffset + 3];
  final m4 = m[mOffset + 4];
  final m5 = m[mOffset + 5];
  final m6 = m[mOffset + 6];
  final m7 = m[mOffset + 7];
  final m8 = m[mOffset + 8];
  final m9 = m[mOffset + 9];
  final m10 = m[mOffset + 10];
  final m11 = m[mOffset + 11];
  final m12 = m[mOffset + 12];
  final m13 = m[mOffset + 13];
  final m14 = m[mOffset + 14];
  final m15 = m[mOffset + 15];
  if (m3.abs() > 1e-9 ||
      m7.abs() > 1e-9 ||
      m11.abs() > 1e-9 ||
      (m15 - 1).abs() > 1e-9) {
    return false;
  }
  // Rows of the linear 3x3 part: row r is [m[r], m[4+r], m[8+r]].
  final a00 = m0;
  final a01 = m4;
  final a02 = m8;
  final a10 = m1;
  final a11 = m5;
  final a12 = m9;
  final a20 = m2;
  final a21 = m6;
  final a22 = m10;
  final n0 = math.sqrt(a00 * a00 + a10 * a10 + a20 * a20);
  final n1 = math.sqrt(a01 * a01 + a11 * a11 + a21 * a21);
  final n2 = math.sqrt(a02 * a02 + a12 * a12 + a22 * a22);
  if (n0 <= _zeroLengthTolerance ||
      n1 <= _zeroLengthTolerance ||
      n2 <= _zeroLengthTolerance) {
    return false;
  }
  final det =
      a00 * (a11 * a22 - a12 * a21) -
      a01 * (a10 * a22 - a12 * a20) +
      a02 * (a10 * a21 - a11 * a20);
  if (!det.isFinite || det.abs() <= 1e-12 * n0 * n1 * n2) {
    return false;
  }
  final invDet = 1.0 / det;
  final b00 = (a11 * a22 - a12 * a21) * invDet;
  final b01 = (a02 * a21 - a01 * a22) * invDet;
  final b02 = (a01 * a12 - a02 * a11) * invDet;
  final b10 = (a12 * a20 - a10 * a22) * invDet;
  final b11 = (a00 * a22 - a02 * a20) * invDet;
  final b12 = (a02 * a10 - a00 * a12) * invDet;
  final b20 = (a10 * a21 - a11 * a20) * invDet;
  final b21 = (a01 * a20 - a00 * a21) * invDet;
  final b22 = (a00 * a11 - a01 * a10) * invDet;
  final tx = -(b00 * m12 + b01 * m13 + b02 * m14);
  final ty = -(b10 * m12 + b11 * m13 + b12 * m14);
  final tz = -(b20 * m12 + b21 * m13 + b22 * m14);
  if (!tx.isFinite || !ty.isFinite || !tz.isFinite) return false;
  out[outOffset] = b00;
  out[outOffset + 1] = b10;
  out[outOffset + 2] = b20;
  out[outOffset + 3] = 0;
  out[outOffset + 4] = b01;
  out[outOffset + 5] = b11;
  out[outOffset + 6] = b21;
  out[outOffset + 7] = 0;
  out[outOffset + 8] = b02;
  out[outOffset + 9] = b12;
  out[outOffset + 10] = b22;
  out[outOffset + 11] = 0;
  out[outOffset + 12] = tx;
  out[outOffset + 13] = ty;
  out[outOffset + 14] = tz;
  out[outOffset + 15] = 1;
  return true;
}

/// Inverts an affine column-major 4x4 matrix, throwing [ArgumentError] when
/// it is non-finite, not affine or singular.
List<double> invertMatrix4(List<double> m) {
  final out = Float64List(16);
  if (!invertMatrix4Into(m, 0, out, 0)) {
    throw ArgumentError.value(
      m,
      'm',
      'must be a finite, invertible affine 4x4',
    );
  }
  return out;
}

/// Decomposes a column-major affine 4x4 into translation, rotation and scale.
///
/// When the result is [MatrixDecompositionIssue.none], `out[outOffset..+10)`
/// receives `[tx, ty, tz, qx, qy, qz, qw, sx, sy, sz]` with a unit rotation
/// quaternion. Negative determinant (a mirror) is represented by a negative
/// `sx` with a proper rotation. A zero-length scale axis, a coplanar basis or
/// a non-orthogonal basis (shear beyond [shearTolerance]) is reported instead
/// of silently projected. `out` may alias `matrix`.
MatrixDecompositionIssue decomposeTrsMatrixInto(
  List<double> matrix,
  int matrixOffset,
  List<double> out,
  int outOffset, {
  double shearTolerance = _trsShearTolerance,
}) {
  _requireRange(matrix, matrixOffset, 16, 'matrix');
  _requireRange(out, outOffset, 10, 'out');
  if (!shearTolerance.isFinite || shearTolerance < 0) {
    throw ArgumentError.value(shearTolerance, 'shearTolerance');
  }
  final m0 = matrix[matrixOffset];
  final m1 = matrix[matrixOffset + 1];
  final m2 = matrix[matrixOffset + 2];
  final m3 = matrix[matrixOffset + 3];
  final m4 = matrix[matrixOffset + 4];
  final m5 = matrix[matrixOffset + 5];
  final m6 = matrix[matrixOffset + 6];
  final m7 = matrix[matrixOffset + 7];
  final m8 = matrix[matrixOffset + 8];
  final m9 = matrix[matrixOffset + 9];
  final m10 = matrix[matrixOffset + 10];
  final m11 = matrix[matrixOffset + 11];
  final m12 = matrix[matrixOffset + 12];
  final m13 = matrix[matrixOffset + 13];
  final m14 = matrix[matrixOffset + 14];
  final m15 = matrix[matrixOffset + 15];
  for (var i = 0; i < 16; i++) {
    if (!matrix[matrixOffset + i].isFinite) {
      return MatrixDecompositionIssue.nonFinite;
    }
  }
  if (m3.abs() > 1e-9 ||
      m7.abs() > 1e-9 ||
      m11.abs() > 1e-9 ||
      (m15 - 1).abs() > 1e-9) {
    return MatrixDecompositionIssue.notAffine;
  }

  // Basis columns: rotated and scaled images of x, y and z.
  final len0 = math.sqrt(m0 * m0 + m1 * m1 + m2 * m2);
  final len1 = math.sqrt(m4 * m4 + m5 * m5 + m6 * m6);
  final len2 = math.sqrt(m8 * m8 + m9 * m9 + m10 * m10);
  if (len0 <= _zeroLengthTolerance ||
      len1 <= _zeroLengthTolerance ||
      len2 <= _zeroLengthTolerance) {
    return MatrixDecompositionIssue.singular;
  }
  // det(columns) via scalar triple product of the unscaled axes.
  final u0x = m0 / len0;
  final u0y = m1 / len0;
  final u0z = m2 / len0;
  final u1x = m4 / len1;
  final u1y = m5 / len1;
  final u1z = m6 / len1;
  final u2x = m8 / len2;
  final u2y = m9 / len2;
  final u2z = m10 / len2;
  final detUnit =
      u0x * (u1y * u2z - u1z * u2y) -
      u0y * (u1x * u2z - u1z * u2x) +
      u0z * (u1x * u2y - u1y * u2x);
  if (!detUnit.isFinite || detUnit.abs() <= 1e-12) {
    return MatrixDecompositionIssue.singular;
  }

  // Orthogonality is independent of scale; check shear before flipping signs.
  final dot01 = u0x * u1x + u0y * u1y + u0z * u1z;
  final dot02 = u0x * u2x + u0y * u2y + u0z * u2z;
  final dot12 = u1x * u2x + u1y * u2y + u1z * u2z;
  final maxDot = math.max(dot01.abs(), math.max(dot02.abs(), dot12.abs()));
  if (maxDot > shearTolerance) {
    return MatrixDecompositionIssue.shear;
  }

  // Handedness: a negative determinant is represented by a negative sx.
  double sx = len0;
  var r0x = u0x;
  var r0y = u0y;
  var r0z = u0z;
  if (detUnit < 0) {
    sx = -sx;
    r0x = -r0x;
    r0y = -r0y;
    r0z = -r0z;
  }
  final sy = len1;
  final sz = len2;
  final r1x = u1x;
  final r1y = u1y;
  final r1z = u1z;
  final r2x = u2x;
  final r2y = u2y;
  final r2z = u2z;

  // Rotation from the orthonormal basis columns (Shepperd's method).
  final trace = r0x + r1y + r2z;
  double qx;
  double qy;
  double qz;
  double qw;
  if (trace > 0) {
    final s = math.sqrt(trace + 1) * 2;
    qw = 0.25 * s;
    qx = (r1z - r2y) / s;
    qy = (r2x - r0z) / s;
    qz = (r0y - r1x) / s;
  } else if (r0x >= r1y && r0x >= r2z) {
    final s = math.sqrt(math.max(0, 1 + r0x - r1y - r2z)) * 2;
    if (s == 0) return MatrixDecompositionIssue.singular;
    qw = (r1z - r2y) / s;
    qx = 0.25 * s;
    qy = (r1x + r0y) / s;
    qz = (r2x + r0z) / s;
  } else if (r1y >= r2z) {
    final s = math.sqrt(math.max(0, 1 + r1y - r0x - r2z)) * 2;
    if (s == 0) return MatrixDecompositionIssue.singular;
    qw = (r2x - r0z) / s;
    qx = (r1x + r0y) / s;
    qy = 0.25 * s;
    qz = (r2y + r1z) / s;
  } else {
    final s = math.sqrt(math.max(0, 1 + r2z - r0x - r1y)) * 2;
    if (s == 0) return MatrixDecompositionIssue.singular;
    qw = (r0y - r1x) / s;
    qx = (r2x + r0z) / s;
    qy = (r2y + r1z) / s;
    qz = 0.25 * s;
  }
  final qLen = math.sqrt(qx * qx + qy * qy + qz * qz + qw * qw);
  if (!qLen.isFinite || qLen <= _zeroLengthTolerance) {
    return MatrixDecompositionIssue.singular;
  }
  final qInv = 1.0 / qLen;
  out[outOffset] = m12;
  out[outOffset + 1] = m13;
  out[outOffset + 2] = m14;
  out[outOffset + 3] = qx * qInv;
  out[outOffset + 4] = qy * qInv;
  out[outOffset + 5] = qz * qInv;
  out[outOffset + 6] = qw * qInv;
  out[outOffset + 7] = sx;
  out[outOffset + 8] = sy;
  out[outOffset + 9] = sz;
  return MatrixDecompositionIssue.none;
}

/// Extracts the normalized rotation quaternion from a column-major 4x4.
///
/// Per-axis scale is removed first; negative determinant is represented as a
/// negative `sx` component by [decomposeTrsMatrixInto]. Throws [ArgumentError]
/// for non-finite, non-affine, singular or sheared matrices.
List<double> matrix4ToQuat(List<double> m) {
  final out = Float64List(10);
  final issue = decomposeTrsMatrixInto(m, 0, out, 0);
  if (issue != MatrixDecompositionIssue.none) {
    throw ArgumentError.value(m, 'm', 'cannot extract rotation: ${issue.name}');
  }
  return Float64List(4)
    ..[0] = out[3]
    ..[1] = out[4]
    ..[2] = out[5]
    ..[3] = out[6];
}
