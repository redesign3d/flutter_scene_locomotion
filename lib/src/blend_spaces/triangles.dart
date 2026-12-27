part of '../core/lifecycle.dart';

typedef _Pt = ({double x, double y, String key});
typedef BlendTriangle = (int, int, int);
double _area(_Pt a, _Pt b, _Pt c) =>
    (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
double _angle(double a) => (a + pi) % (2 * pi) - pi;

/// Deterministic incremental Delaunay mesh. Coordinates are translated and
/// uniformly scaled before orientation and in-circle predicates.
class BlendMesh {
  BlendMesh(Map<String, List<double>> points, {this.heading = false}) {
    if (points.isEmpty) _bad('points', 'empty');
    final raw = <_Pt>[];
    final seen = <(double, double)>{};
    for (final e in points.entries) {
      if (e.value.length != 2) _bad(e.key, 'expected two axes');
      final x = _num(e.value[0], e.key), y = _num(e.value[1], e.key);
      if (!seen.add((x, heading ? _angle(y) : y))) {
        _bad(e.key, 'duplicate sample');
      }
      if (heading && x == 0) {
        if (_idle != null) _bad(e.key, 'one idle required');
        _idle = e.key;
      }
      for (int j = heading ? -1 : 0; j <= (heading ? 1 : 0); j++) {
        raw.add((x: x, y: heading ? _angle(y) + 2 * pi * j : y, key: e.key));
      }
    }
    raw.sort((a, b) => a.x == b.x ? a.y.compareTo(b.y) : a.x.compareTo(b.x));
    _x = raw.first.x;
    _y = raw.map((e) => e.y).reduce(min);
    _scale = max(raw.last.x - _x, raw.map((e) => e.y).reduce(max) - _y);
    if (_scale == 0) _scale = 1;
    if (!_scale.isFinite) _bad('points', 'coordinate span overflow');
    for (final p in raw) {
      _v.add((x: (p.x - _x) / _scale, y: (p.y - _y) / _scale, key: p.key));
    }
    _build();
  }
  final bool heading;
  String? _idle;
  late double _x, _y, _scale;
  final _v = <_Pt>[];
  final _tris = <BlendTriangle>[];
  final _adj = <(int, int), int>{};
  final _hull = <(int, int)>[];
  List<BlendTriangle> get triangles => List.unmodifiable(_tris);
  List<String> get vertices => List.unmodifiable(_v.map((p) => p.key));
  Iterable<(int, int)> _edges(BlendTriangle t) sync* {
    yield (t.$1, t.$2);
    yield (t.$2, t.$3);
    yield (t.$3, t.$1);
  }

  void _build() {
    final n = _v.length;
    _v.addAll([
      (x: -64.0, y: -64.0, key: ''),
      (x: 65.0, y: -64.0, key: ''),
      (x: 0.0, y: 65.0, key: ''),
    ]);
    _tris.add((n, n + 1, n + 2));
    for (int i = 0; i < n; i++) {
      final p = _v[i], edges = <(int, int)>{};
      _tris.removeWhere((t) {
        final a = _v[t.$1], b = _v[t.$2], c = _v[t.$3];
        double term(_Pt u, _Pt v, _Pt w) =>
            ((u.x - p.x) * (u.x - p.x) + (u.y - p.y) * (u.y - p.y)) *
            _area(p, v, w);
        final det = term(a, b, c) + term(b, c, a) + term(c, a, b);
        if (det < 0) return false;
        for (final e in _edges(t)) {
          if (!edges.remove((e.$2, e.$1))) edges.add(e);
        }
        return true;
      });
      for (final e in edges) {
        if (_area(_v[e.$1], _v[e.$2], p) > 1e-14) _tris.add((e.$1, e.$2, i));
      }
    }
    _v.length = n;
    _tris.removeWhere((t) => t.$1 >= n || t.$2 >= n || t.$3 >= n);
    for (int i = 0; i < _tris.length; i++) {
      for (final e in _edges(_tris[i])) {
        _adj[e] = i;
      }
    }
    _hull.addAll(_adj.keys.where((e) => !_adj.containsKey((e.$2, e.$1))));
    if (_tris.isEmpty) {
      for (int i = 1; i < n; i++) {
        _hull.add((i - 1, i));
      }
    }
  }

  Map<String, double> weights(double x, double y, {List<int>? cursor}) {
    _num(x, 'x');
    _num(y, 'y');
    if (heading && x == 0 && _idle != null) return {_idle!: 1};
    if (_v.length == 1) return {_v.first.key: 1};
    final p = (
      x: (x - _x) / _scale,
      y: ((heading ? _angle(y) : y) - _y) / _scale,
      key: '',
    );
    final out = <String, double>{};
    void add(int k, double w) {
      if (w > 1e-12) out[_v[k].key] = (out[_v[k].key] ?? 0) + w;
    }

    int i = cursor?.first ?? 0;
    if (i < 0 || i >= _tris.length) i = 0;
    for (var j = 0; j < _tris.length; j++) {
      final t = _tris[i], a = _v[t.$1], b = _v[t.$2], c = _v[t.$3];
      final sum = _area(a, b, c),
          u = _area(b, c, p) / sum,
          v = _area(c, a, p) / sum,
          w = 1 - u - v;
      if (min(u, min(v, w)) >= -1e-10) {
        cursor?[0] = i;
        add(t.$1, u);
        add(t.$2, v);
        add(t.$3, w);
        return _normalize(out);
      }
      final next =
          _adj[u < 0
              ? (t.$3, t.$2)
              : v < 0
              ? (t.$1, t.$3)
              : (t.$2, t.$1)];
      if (next == null) break;
      i = next;
    }
    double best = double.infinity;
    for (final e in _hull) {
      final a = _v[e.$1], b = _v[e.$2], dx = b.x - a.x, dy = b.y - a.y;
      final d = dx * dx + dy * dy;
      final t = d == 0
          ? 0.0
          : (((p.x - a.x) * dx + (p.y - a.y) * dy) / d).clamp(0.0, 1.0);
      final xx = p.x - a.x - dx * t,
          yy = p.y - a.y - dy * t,
          dist = xx * xx + yy * yy;
      if (dist < best) {
        best = dist;
        out.clear();
        add(e.$1, 1 - t);
        add(e.$2, t);
      }
    }
    return _normalize(out);
  }
}

Map<String, double> _normalize(Map<String, double> w) {
  final sum = w.values.fold<double>(0, (s, v) => s + v);
  if (sum > 0) w.updateAll((k, v) => v / sum);
  w.removeWhere((k, v) => v <= 0);
  return w;
}

double _lerp(double a, double b, double t) => a + (b - a) * t;
double _mapAxis(List mapping, double x) {
  if (mapping.isEmpty) return x;
  if (x <= mapping.first[0]) return (mapping.first[1] as num).toDouble();
  for (var i = 1; i < mapping.length; i++) {
    final a = mapping[i - 1], b = mapping[i];
    if (x <= b[0]) {
      return _lerp(
        a[1].toDouble(),
        b[1].toDouble(),
        (x - a[0]) / (b[0] - a[0]),
      );
    }
  }
  return mapping.last[1].toDouble();
}

Map<String, double> _line(
  List<MapEntry<String, double>> a,
  double x,
  bool wrap,
) {
  final l = a.first, r = a.last;
  if (a.length == 1) return {l.key: 1};
  if (wrap) x = l.value + (x - l.value) % (r.value - l.value);
  if (x <= l.value) return {l.key: 1};
  if (x >= r.value) return {r.key: 1};
  int lo = 0, hi = a.length - 1;
  while (hi - lo > 1) {
    final mid = (lo + hi) ~/ 2;
    if (x >= a[mid].value) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  final t = (x - a[lo].value) / (a[hi].value - a[lo].value);
  return {a[lo].key: 1 - t, if (t > 0) a[hi].key: t};
}
