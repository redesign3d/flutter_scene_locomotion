part of '../core/lifecycle.dart';

void _validateSync(_Plan p, String id, GraphData g) {
  _fields(
    g,
    'markers distance hysteresis priorities followers strideScale minScale maxScale',
    id,
  );
  final markers = _list(g['markers'], id);
  if (markers.toSet().length != markers.length) _bad(id, 'duplicate marker');
  if (g['strideScale'] != null) p.numeric(g['strideScale']);
  if (_positive(g['minScale'], id) > _positive(g['maxScale'], id)) {
    _bad(id, 'stride bounds');
  }
  _positive(g['hysteresis'], id, zero: true);
  final members = p.order.where((n) => n.type == 'clip' && n.d['sync'] == id);
  if (!members.any((n) => !g['followers'].contains(n.id))) {
    _bad(id, 'no leader');
  }
  for (final n in members) {
    final c = p.clips[n.d['clip']];
    if (c != null) _anchors(n, c, markers);
  }
}

List<double> _anchors(_Node n, MotionClip c, List keys) {
  final out = <double>[];
  for (final k in keys) {
    final hits = c.markers.where(
      (m) => m.id == k && m.time >= n.start && m.time < n.start + n.length,
    );
    if (hits.length != 1) return [];
    double t = (hits.single.time - n.start) / n.length;
    if (out.isNotEmpty && t < out.last) t++;
    if (out.isNotEmpty && (t <= out.last || t >= out.first + 1)) {
      _bad(n.id, 'incompatible marker order $keys');
    }
    out.add(t);
  }
  return out;
}

// The shared coordinate is the unwrapped ordinal of the current marker
// plus a fraction of its interval. Convert through the leader for timing.
double _mapPhase(List<double> a, double x, {bool inverse = false}) {
  if (a.isEmpty) return x;
  if (inverse) {
    final cycle = (x - a.first).floor(), local = x - cycle;
    for (int k = 0; k < a.length; k++) {
      final end = k + 1 == a.length ? 1 + a.first : a[k + 1];
      if (local <= end) {
        return cycle + (k + (local - a[k]) / (end - a[k])) / a.length;
      }
    }
    return cycle + 1.0;
  }
  final t = (x % 1) * a.length, k = min(a.length - 1, t.floor());
  return x.floor() +
      _lerp(a[k], k == a.length - 1 ? 1 + a.first : a[k + 1], t - k);
}

extension _Synchronize on _Runtime {
  void synchronize(double dt, double travel) {
    final sets = <String, List<_Node>>{};
    for (final n in p.order) {
      if (n.type == 'clip' && weights[n.i] > 0 && n.d['sync'] != null) {
        (sets[n.d['sync']] ??= []).add(n);
      }
    }
    for (final e in sets.entries) {
      final g = p.groups[e.key]!, m = groups[e.key] ??= <String, dynamic>{};
      final nodes = e.value;
      int priority(_Node n) => g['priorities'][n.id] ?? 0;
      final candidates =
          nodes.where((n) => !g['followers'].contains(n.id)).toList()
            ..sort((a, b) {
              final c = priority(b).compareTo(priority(a));
              if (c != 0) return c;
              final d = weights[b.i].compareTo(weights[a.i]);
              return d == 0 ? a.id.compareTo(b.id) : d;
            });
      if (candidates.isEmpty) _bad(e.key, 'all active members are followers');
      var leader = candidates.first;
      final old = p.byId[m['leader']];
      if (old != null &&
          candidates.contains(old) &&
          priority(old) == priority(leader) &&
          weights[leader.i] - weights[old.i] <= g['hysteresis']) {
        leader = old;
      }
      double total = 0, period = 0, stride = 0;
      for (final n in nodes) {
        final s = state(n), w = weights[n.i];
        final a = s.anchors ??= _anchors(n, take(n.d['clip']), g['markers']);
        if (a.isEmpty && g['markers'].isNotEmpty) {
          warnings.add('${n.id}: normalized phase fallback');
        }
        total += w;
        final rate = playRate(n).abs();
        period += w * n.length / max(rate, 1e-10);
        stride += w * _num(n.d['stride'] ?? 0, n.id) / max(1e-10, rate);
      }
      final master = state(leader).anchors!;
      final double prev =
          m['phase'] ?? _mapPhase(master, phase(leader), inverse: true);
      final double scale = g['strideScale'] == null
          ? 1.0
          : _num(
              input.snapshot[g['strideScale']],
              e.key,
            ).clamp(_num(g['minScale'], e.key), _num(g['maxScale'], e.key));
      final inc =
          playRate(leader).sign *
          (g['distance']
              ? travel * total / (stride * scale)
              : dt * total / period);
      final next = _mapPhase(
        master,
        _mapPhase(master, prev) + inc,
        inverse: true,
      );
      m.addAll({
        'leader': leader.id,
        'phase': next,
        'stride': stride * scale / total,
        'period': period / total,
      });
      for (final n in nodes) {
        final a = state(n).anchors!;
        moveClip(
          n,
          _mapPhase(a, prev) * n.length,
          _mapPhase(a, next) * n.length,
          dt,
          leader: n == leader,
        );
      }
    }
  }
}

class RootMotionDelta {
  const RootMotionDelta({this.x = 0, this.y = 0, this.z = 0, this.yaw = 0});
  final double x, y, z, yaw;
  double get horizontal => sqrt(x * x + z * z);
  RootMotionDelta operator +(RootMotionDelta b) =>
      RootMotionDelta(x: x + b.x, y: y + b.y, z: z + b.z, yaw: yaw + b.yaw);
  RootMotionDelta operator *(double k) =>
      RootMotionDelta(x: x * k, y: y * k, z: z * k, yaw: yaw * k);
  RootMotionDelta operator -(RootMotionDelta b) => this + b * (-1);
  GraphData toJson() => {'x': x, 'y': y, 'z': z, 'yaw': yaw};
}

RootMotionDelta _rootSample(RootMotionTrack track, double t) {
  final times = track.times, p = track.translations, q = track.rotations;
  int lo = 0, hi = times.length - 1;
  while (hi - lo > 1) {
    final k = (hi + lo) ~/ 2;
    if (times[k] <= t) {
      lo = k;
    } else {
      hi = k;
    }
  }
  final u = hi == lo
      ? 0.0
      : ((t - times[lo]) / (times[hi] - times[lo])).clamp(0.0, 1.0);
  double axis(int j) => _lerp(p[3 * lo + j], p[3 * hi + j], u);
  final rot = Float64List(4);
  quatSlerpInto(q, lo * 4, q, hi * 4, u, rot, 0);
  return RootMotionDelta(
    x: axis(0),
    y: axis(1),
    z: axis(2),
    yaw: -atan2(
      2 * (rot[3] * rot[1] + rot[0] * rot[2]),
      1 - 2 * (rot[1] * rot[1] + rot[0] * rot[0]),
    ),
  );
}

RootMotionDelta _rootDelta(
  MotionClip c,
  double start,
  double len,
  double a,
  double b,
) {
  final track = c.rootTrack;
  if (track == null || a == b) return const RootMotionDelta();
  RootMotionDelta sub(double from, double end) {
    if (from == end) return const RootMotionDelta();
    if (from > end) return sub(end, from).inverse;
    final origin = _rootSample(track, start + from),
        finish = _rootSample(track, start + end);
    final move = origin.inverse.followedBy(finish);
    var angle = 0.0, prev = origin.yaw;
    int lo = 0, hi = track.times.length;
    while (lo < hi) {
      final k = (lo + hi) ~/ 2;
      if (track.times[k] <= start + from) {
        lo = k + 1;
      } else {
        hi = k;
      }
    }
    for (int i = lo; i < track.times.length; i++) {
      if (track.times[i] >= start + end) break;
      final heading = Rotation.read(track.rotations, i * 4).heading;
      angle += _angle(heading - prev);
      prev = heading;
    }
    return RootMotionDelta(
      x: move.x,
      y: move.y,
      z: move.z,
      yaw: angle + _angle(finish.yaw - prev),
    );
  }

  final loops = (b / len).floor() - (a / len).floor();
  if (loops == 0) return sub(a % len, b % len);
  if (loops < 0) return _rootDelta(c, start, len, b, a).inverse;
  return sub(
    a % len,
    len,
  ).followedBy(sub(0, len).repeat(loops - 1)).followedBy(sub(0, b % len));
}
