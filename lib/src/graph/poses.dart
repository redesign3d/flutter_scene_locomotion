part of '../core/lifecycle.dart';

typedef _Weighted = (PoseBuffer, double);
void _mix(PoseBuffer out, List<_Weighted> sources, {bool full = false}) {
  if (sources.length == 1 && sources.first.$2 > 0) {
    out.copyFrom(sources.first.$1);
    return;
  }
  out.resetToReference();
  for (int j = 0; j < out.jointCount; j++) {
    final t = j * 3, r = j * 4;
    double tx = 0,
        ty = 0,
        tz = 0,
        sx = 0,
        sy = 0,
        sz = 0,
        x = 0,
        y = 0,
        z = 0,
        w = 0,
        tw = 0,
        sw = 0;
    Float64List? ref;
    for (int i = 0; i < sources.length; i++) {
      final (p, a) = sources[i];
      if (a <= 0) continue;
      final m = full ? 7 : p.authoredChannels[j];
      if (m & 1 != 0) {
        tx += a * p.translations[t];
        ty += a * p.translations[t + 1];
        tz += a * p.translations[t + 2];
        tw += a;
      }
      if (m & 4 != 0) {
        sx += a * p.scales[t];
        sy += a * p.scales[t + 1];
        sz += a * p.scales[t + 2];
        sw += a;
      }
      if (m & 2 != 0) {
        final q = p.rotations;
        ref ??= q;
        final h =
            (q[r] * ref[r] +
                    q[r + 1] * ref[r + 1] +
                    q[r + 2] * ref[r + 2] +
                    q[r + 3] * ref[r + 3]) <
                0
            ? -a
            : a;
        x += q[r] * h;
        y += q[r + 1] * h;
        z += q[r + 2] * h;
        w += q[r + 3] * h;
      }
    }
    if (tw > 0) out.setTranslation(j, tx / tw, ty / tw, tz / tw);
    if (sw > 0) out.setScale(j, sx / sw, sy / sw, sz / sw);
    if (ref != null) {
      final d = sqrt(x * x + y * y + z * z + w * w);
      if (d > 0) out.setRotation(j, x / d, y / d, z / d, w / d);
    }
  }
}

GraphData _pack(PoseBuffer p) => {
  't': p.translations.toList(),
  'r': p.rotations.toList(),
  's': p.scales.toList(),
  'a': p.authoredChannels.toList(),
};
PoseBuffer _unpack(SkeletonDefinition rig, dynamic m) {
  final p = PoseBuffer(rig);
  for (final a in {
    't': p.translations,
    'r': p.rotations,
    's': p.scales,
  }.entries) {
    final l = _list(m[a.key], 'pose.${a.key}');
    if (l.length != a.value.length) _bad('pose', 'invalid size');
    for (int i = 0; i < l.length; i++) {
      a.value[i] = _num(l[i], 'pose');
    }
  }
  if (m['a'].length != rig.jointCount) _bad('pose', 'channel count');
  for (int i = 0; i < rig.jointCount; i++) {
    final k = i * 4, q = p.rotations;
    double norm = 0;
    for (var j = k; j < k + 4; j++) {
      norm += q[j] * q[j];
    }
    final bits = m['a'][i];
    if ((norm - 1).abs() > 1e-5 || bits is! int || bits < 0 || bits > 7) {
      _bad('pose', 'invalid quaternion or channels');
    }
    p.authoredChannels[i] = bits;
  }
  return p;
}

void _worldQ(PoseBuffer p, Float64List out) {
  for (final j in p.skeleton.joints) {
    final r = j.index * 4;
    if (j.parent < 0) {
      out.setRange(r, r + 4, p.rotations, r);
    } else {
      quatMultiplyInto(out, 4 * j.parent, p.rotations, r, out, r);
    }
  }
}

class _Layers {
  _Layers(int count)
    : world = Float64List(4 * count),
      other = Float64List(4 * count),
      base = Float64List(4 * count);
  final Float64List world, other, base;
  final temp = Float64List(4),
      q = Float64List(4),
      identity = Float64List.fromList([0, 0, 0, 1]);
  void apply(
    PoseBuffer out,
    PoseBuffer layer,
    double weight,
    BoneMask? mask, {
    bool component = false,
    PoseBuffer? reference,
    bool delta = false,
  }) {
    if (weight == 0) return;
    if (component) {
      _worldQ(out, world);
      _worldQ(layer, other);
      if (reference != null) _worldQ(reference, base);
    }
    final additive = reference != null || delta;
    for (final j in out.skeleton.joints) {
      final i = j.index,
          t = i * 3,
          r = i * 4,
          a = (mask?.weights[i] ?? 1) * weight,
          m = layer.authoredChannels[i];
      if (a > 0 && m != 0) {
        out.authoredChannels[i] |= m;
        for (var k = t; k < t + 3; k++) {
          if (m & 1 != 0) {
            final v = layer.translations[k], b = out.translations[k];
            out.translations[k] = additive
                ? b + (v - (reference?.translations[k] ?? 0)) * a
                : _lerp(b, v, a);
          }
          if (m & 4 != 0) {
            final s = reference?.scales[k] ?? 1;
            if (s.abs() < 1e-10) {
              _bad('reference.scale[$i]', 'singular reference');
            }
            final v = layer.scales[k], b = out.scales[k];
            out.scales[k] = additive ? b * _lerp(1, v / s, a) : _lerp(b, v, a);
          }
        }
        if (m & 2 != 0) {
          final from = component ? world : out.rotations,
              to = component ? other : layer.rotations;
          if (additive) {
            if (reference != null) {
              quatConjugateInto(
                component ? base : reference.rotations,
                r,
                temp,
                0,
              );
              quatMultiplyInto(to, r, temp, 0, q, 0);
            } else {
              q.setRange(0, 4, to, r);
            }
            quatSlerpInto(identity, 0, q, 0, a, temp, 0);
            quatMultiplyInto(temp, 0, from, r, q, 0);
          } else {
            quatSlerpInto(from, r, to, r, a, q, 0);
          }
          if (component && j.parent >= 0) {
            quatConjugateInto(world, 4 * j.parent, temp, 0);
            quatMultiplyInto(temp, 0, q, 0, out.rotations, r);
          } else {
            out.rotations.setRange(r, r + 4, q);
          }
          quatNormalizeInto(out.rotations, r, out.rotations, r);
        }
      }
      if (component) {
        if (j.parent < 0) {
          world.setRange(r, r + 4, out.rotations, r);
        } else {
          quatMultiplyInto(world, j.parent * 4, out.rotations, r, world, r);
        }
      }
    }
  }
}

void _rotationLog(List<double> a, List<double> b, int k, Float64List v, int t) {
  final ax = a[k],
      ay = a[k + 1],
      az = a[k + 2],
      aw = a[k + 3],
      bx = b[k],
      by = b[k + 1],
      bz = b[k + 2],
      bw = b[k + 3];
  final x = ax * bw - aw * bx - ay * bz + az * by,
      y = ay * bw - aw * by - az * bx + ax * bz,
      z = az * bw - aw * bz - ax * by + ay * bx,
      w = aw * bw + ax * bx + ay * by + az * bz;
  final len = sqrt(x * x + y * y + z * z),
      f = len < 1e-12 ? 2.0 : 2 * atan2(len, w.abs()) / len;
  final scale = w < 0 ? -f : f;
  v[t] = x * scale;
  v[t + 1] = y * scale;
  v[t + 2] = z * scale;
}

/// Cubic Hermite offset in local translation, quaternion-log and scale space.
/// Estimate incoming velocity from the first two destination samples.
class InertialDecay {
  InertialDecay(
    this.source,
    this.previous,
    this.interval,
    this.duration, {
    this.mask,
    this.maxVelocity = 50,
    this.durations = const {},
  }) : offset = Float64List(source.jointCount * 9),
       velocity = Float64List(source.jointCount * 9) {
    if (previous != null) source.skeleton.requireCompatible(previous!.skeleton);
    if (mask != null && mask!.fingerprint != source.skeleton.fingerprint) {
      _bad('inertia', 'foreign mask');
    }
    _positive(interval, 'interval', zero: true);
    _positive(duration, 'duration', zero: true);
    _positive(maxVelocity, 'maxVelocity');
    for (final entry in durations.entries) {
      if (entry.key < 0 || entry.key >= source.jointCount) {
        _bad('inertia.durations', 'invalid joint index');
      }
      _positive(entry.value, 'inertia.durations', zero: true);
    }
  }
  final PoseBuffer source;
  final PoseBuffer? previous;
  final double interval, duration, maxVelocity;
  final BoneMask? mask;
  final Map<int, double> durations;
  final Float64List offset, velocity;
  final _q = Float64List(4), _temp = Float64List(3);
  PoseBuffer? _start;
  bool _velocityReady = false;
  void apply(PoseBuffer dest, double elapsed) {
    _positive(elapsed, 'elapsed', zero: true);
    if (!identical(source.skeleton, dest.skeleton)) {
      source.skeleton.requireCompatible(dest.skeleton);
    }
    final first = _start == null;
    _start ??= PoseBuffer(dest.skeleton)..copyFrom(dest);
    final initial = _start!;
    for (int i = 0; i < dest.jointCount; i++) {
      final span = durations[i] ?? duration;
      if (elapsed >= span) continue;
      final r = i * 4, t = i * 3, b = i * 9;
      if (first) {
        _rotationLog(source.rotations, initial.rotations, r, offset, b + 3);
        for (int j = 0; j < 3; j++) {
          offset[b + j] =
              source.translations[t + j] - initial.translations[t + j];
          offset[b + 6 + j] = source.scales[t + j] - initial.scales[t + j];
        }
      }
      if (!_velocityReady && elapsed > 0 && previous != null && interval > 0) {
        _rotationLog(source.rotations, previous!.rotations, r, velocity, b + 3);
        _rotationLog(dest.rotations, initial.rotations, r, _temp, 0);
        _angularDerivative(b + 3, elapsed);
        for (int j = 0; j < 3; j++) {
          velocity[b + j] =
              (source.translations[t + j] - previous!.translations[t + j]) /
                  interval -
              (dest.translations[t + j] - initial.translations[t + j]) /
                  elapsed;
          velocity[b + 6 + j] =
              (source.scales[t + j] - previous!.scales[t + j]) / interval -
              (dest.scales[t + j] - initial.scales[t + j]) / elapsed;
        }
      }
      final u = elapsed / span,
          a = (1 - u) * (1 - u) * (mask?.weights[i] ?? 1.0);
      double value(int index) =>
          a *
          ((1 + 2 * u) * offset[index] +
              elapsed * velocity[index].clamp(-maxVelocity, maxVelocity));
      for (int j = 0; j < 3; j++) {
        dest.translations[t + j] += value(b + j);
        dest.scales[t + j] += value(b + 6 + j);
      }
      final x = value(b + 3),
          y = value(b + 4),
          z = value(b + 5),
          theta = sqrt(x * x + y * y + z * z),
          f = theta < 1e-12 ? 0.5 : sin(theta * .5) / theta;
      _q[0] = x * f;
      _q[1] = y * f;
      _q[2] = z * f;
      _q[3] = cos(theta * .5);
      quatMultiplyInto(_q, 0, dest.rotations, r, dest.rotations, r);
      dest.authoredChannels[i] |= source.authoredChannels[i];
    }
    if (elapsed > 0) _velocityReady = true;
  }

  // For Q = exp(phi) * D, differentiate log(S * inverse(D)) at entry.
  // J_left^-1(phi) * wS - J_right^-1(phi) * wD is essential when the
  // incoming and outgoing rotations do not commute. Half angles remain
  // well conditioned near pi and the series avoids cancellation near zero.
  void _angularDerivative(int k, double elapsed) {
    final x = offset[k], y = offset[k + 1], z = offset[k + 2];
    final sx = velocity[k] / interval,
        sy = velocity[k + 1] / interval,
        sz = velocity[k + 2] / interval;
    final dx = _temp[0] / elapsed,
        dy = _temp[1] / elapsed,
        dz = _temp[2] / elapsed;
    final vx = sx - dx, vy = sy - dy, vz = sz - dz;
    final dot = x * vx + y * vy + z * vz;
    final square = x * x + y * y + z * z, half = .5 * sqrt(square);
    final coefficient = square < 1e-6
        ? 1 / 12 + square / 720
        : (1 - half / tan(half)) / square;
    velocity[k] =
        vx -
        .5 * (y * (sz + dz) - z * (sy + dy)) +
        coefficient * (x * dot - square * vx);
    velocity[k + 1] =
        vy -
        .5 * (z * (sx + dx) - x * (sz + dz)) +
        coefficient * (y * dot - square * vy);
    velocity[k + 2] =
        vz -
        .5 * (x * (sy + dy) - y * (sx + dx)) +
        coefficient * (z * dot - square * vz);
  }

  GraphData save() => {
    'source': _pack(source),
    'previous': previous == null ? null : _pack(previous!),
    'interval': interval,
    'start': _start == null ? null : _pack(_start!),
    'ready': _velocityReady,
    'offset': offset.toList(),
    'velocity': velocity.toList(),
  };
}
