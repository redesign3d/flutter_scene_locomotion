part of '../core/lifecycle.dart';

typedef GraphData = Map<String, dynamic>;
typedef GraphPredicate = bool Function(ParameterSnapshot values);

Never _bad(String path, String message) =>
    _throwGraph('invalid_graph_field', '$path — $message', fieldPath: path);

double _num(dynamic x, String path) {
  if (x is! num || !x.isFinite) _bad(path, 'expected finite number, got $x');
  return x.toDouble();
}

double _positive(dynamic x, String path, {bool zero = false}) {
  final v = _num(x, path);
  if (v < 0 || (!zero && v == 0)) _bad(path, 'invalid duration or scale $v');
  return v;
}

String _id(dynamic x, String path) {
  if (x is! String || x.trim().isEmpty) _bad(path, 'expected stable ID');
  return x;
}

GraphData _map(dynamic x, String path) {
  if (x is! Map || x.keys.any((e) => e is! String)) {
    _bad(path, 'expected object');
  }
  return x.cast<String, dynamic>();
}

List _list(dynamic x, String path) {
  if (x is! List) _bad(path, 'expected list');
  return x;
}

void _fields(GraphData m, String keys, String path) {
  final allow = keys.split(' ').toSet();
  for (final k in m.keys) {
    if (!allow.contains(k)) _bad('$path.$k', 'unknown field');
  }
}

dynamic _freeze(dynamic x) => x is Map
    ? Map<String, dynamic>.unmodifiable({
        for (final e in x.entries) e.key as String: _freeze(e.value),
      })
    : x is List
    ? List<dynamic>.unmodifiable(x.map(_freeze))
    : x;
dynamic _copy(dynamic x) => x is Map
    ? <String, dynamic>{
        for (final e in x.entries) e.key as String: _copy(e.value),
      }
    : x is List
    ? x.map(_copy).toList()
    : x;

enum ParameterKind { scalar, integer, boolean, choice, vector, target, trigger }

final class Parameter {
  Parameter(
    this.key,
    this.kind,
    this.initial, {
    this.min,
    this.max,
    this.clamp = false,
    List<String> choices = const [],
    this.lifetime = 0,
  }) : choices = List.unmodifiable(choices);
  final String key;
  final ParameterKind kind;
  final dynamic initial;
  final num? min, max;
  final bool clamp;
  final double lifetime;
  final List<String> choices;
  GraphData toJson() => {
    'key': key,
    'kind': kind.name,
    'default': initial,
    'min': min,
    'max': max,
    'clamp': clamp,
    'choices': choices,
    'lifetime': lifetime,
  };
  factory Parameter.fromJson(GraphData m) {
    _fields(m, 'key kind default min max clamp choices lifetime', 'parameters');
    return Parameter(
      _id(m['key'], 'parameters.key'),
      ParameterKind.values.firstWhere(
        (e) => e.name == m['kind'],
        orElse: () => _bad('parameters.kind', 'unknown type'),
      ),
      _freeze(m['default']),
      min: m['min'],
      max: m['max'],
      clamp: m['clamp'] ?? false,
      choices: List<String>.from(m['choices'] ?? []),
      lifetime: _positive(m['lifetime'] ?? 0, 'lifetime', zero: true),
    );
  }
  dynamic check(dynamic v) {
    final path = 'parameters.$key';
    Never fail() =>
        _bad(path, 'expected ${kind.name} [$min, $max] $choices, received $v');
    num bound(dynamic x) {
      final n = _num(x, path);
      if (min == null ||
          max == null ||
          !min!.isFinite ||
          !max!.isFinite ||
          min! > max!) {
        fail();
      }
      if (!clamp && (n < min! || n > max!)) fail();
      return n.clamp(min!, max!);
    }

    switch (kind) {
      case ParameterKind.boolean:
      case ParameterKind.trigger:
        return v is bool ? v : fail();
      case ParameterKind.integer:
        return v is int && min is int && max is int ? bound(v).toInt() : fail();
      case ParameterKind.scalar:
        return bound(v).toDouble();
      case ParameterKind.choice:
        return choices.contains(v) && choices.length == choices.toSet().length
            ? v
            : fail();
      case ParameterKind.vector:
        return v is List && v.length == 3
            ? List<double>.unmodifiable(v.map((x) => bound(x).toDouble()))
            : fail();
      case ParameterKind.target:
        if (v is! Map || v['valid'] is! bool) fail();
        _fields(_map(v, path), 'valid position rotation support', path);
        final p = v['position'], q = v['rotation'];
        if (p is! List ||
            p.length != 3 ||
            q is! List ||
            q.length != 4 ||
            (v['support'] != null && v['support'] is! String)) {
          fail();
        }
        final r = q.map((x) => _num(x, path)).toList();
        if ((r.fold<double>(0, (a, b) => a + b * b) - 1).abs() > 1e-5) fail();
        return _freeze({
          ..._map(v, path),
          'position': p.map((x) => bound(x).toDouble()).toList(),
          'rotation': r,
        });
    }
  }
}

final class ParameterHandle<T> {
  const ParameterHandle._(this._schema, this.index);
  final List<Parameter> _schema;
  final int index;
  String get key => _schema[index].key;
}

final class ParameterSnapshot {
  ParameterSnapshot._(this._p, List<dynamic> data)
    : _values = List.unmodifiable(data);
  final _Plan _p;
  final List<dynamic> _values;
  dynamic operator [](String key) => _values[_p.param(key)];
  T read<T>(ParameterHandle<T> h) {
    if (!identical(h._schema, _p.params)) _bad(h.key, 'foreign handle');
    return _values[h.index] as T;
  }

  GraphData toJson() => {for (final p in _p.params) p.key: this[p.key]};
}

class _Inputs {
  _Inputs(this.p) : values = [...p.defaults], last = [...p.defaults];
  final _Plan p;
  List<dynamic> values, last;
  final pending = <int, dynamic>{};
  final held = <int, bool>{};
  final ttl = <int, double>{};
  final latched = <String, bool>{};
  final used = <int>{};
  late ParameterSnapshot snapshot;
  void write(int i, dynamic raw) {
    final spec = p.params[i], value = spec.check(raw);
    if (spec.kind == ParameterKind.trigger) {
      if (value && !(held[i] ?? false)) pending[i] = true;
      held[i] = value;
    } else {
      pending[i] = value;
    }
  }

  void begin() {
    last = List.of(values);
    for (final e in pending.entries) {
      values[e.key] = e.value;
      if (p.params[e.key].kind == ParameterKind.trigger) {
        ttl[e.key] = p.params[e.key].lifetime;
      }
    }
    pending.clear();
    used.clear();
    snapshot = ParameterSnapshot._(p, values);
  }

  void end(double dt) {
    for (final k in ttl.keys.toList()) {
      ttl[k] = ttl[k]! - dt;
      if (used.contains(k) || ttl[k]! <= 1e-12) {
        ttl.remove(k);
        values[k] = false;
      }
    }
  }

  GraphData save() => {
    'values': values,
    'last': last,
    'pending': {for (final e in pending.entries) p.params[e.key].key: e.value},
    'held': {for (final e in held.entries) p.params[e.key].key: e.value},
    'ttl': {for (final e in ttl.entries) p.params[e.key].key: e.value},
    'latched': latched,
  };
  void load(GraphData m) {
    List<dynamic> parse(List a) {
      if (a.length != p.params.length) _bad('snapshot.inputs', 'size');
      return [for (var i = 0; i < a.length; i++) p.params[i].check(a[i])];
    }

    values = parse(m['values']);
    last = parse(m['last']);
    pending.clear();
    held.clear();
    ttl.clear();
    latched
      ..clear()
      ..addAll(Map<String, bool>.from(m['latched']));
    for (final e in _map(m['pending'], 'pending').entries) {
      final i = p.param(e.key);
      pending[i] = p.params[i].check(e.value);
    }
    for (final e in _map(m['held'], 'held').entries) {
      held[p.param(e.key)] = e.value;
    }
    for (final e in _map(m['ttl'], 'ttl').entries) {
      ttl[p.param(e.key)] = _positive(e.value, 'ttl', zero: true);
    }
    snapshot = ParameterSnapshot._(p, values);
  }
}

typedef _GuardContext = ({
  double time,
  double phase,
  double remaining,
  Set<String> markers,
});
typedef _Guard = bool Function(_Inputs i, _GuardContext c, Set<int> triggers);
_Guard _guard(_Plan p, dynamic raw, String path) {
  if (raw == null || raw is bool) return (i, c, t) => raw ?? true;
  if (raw is GraphPredicate) return (i, c, t) => raw(i.snapshot);
  final g = _map(raw, path);
  if (g.length != 1) _bad(path, 'one condition operator required');
  final op = g.keys.single, v = g[op];
  if (op == 'all' || op == 'any') {
    final list = _list(v, path);
    final children = [
      for (var n = 0; n < list.length; n++) _guard(p, list[n], '$path.$op[$n]'),
    ];
    return (i, c, t) {
      for (final f in children) {
        final selected = <int>{};
        final ok = f(i, c, selected);
        if (ok) t.addAll(selected);
        if (ok == (op == 'any')) return ok;
      }
      return op == 'all';
    };
  }
  if (op == 'not') {
    final f = _guard(p, v, path);
    return (i, c, t) => !f(i, c, <int>{});
  }
  if (op == 'predicate') {
    final f =
        p.registry.predicates[v] ?? _bad(path, 'unregistered predicate $v');
    return (i, c, t) => f(i.snapshot);
  }
  if (op == 'marker') return (i, c, t) => c.markers.contains(v);
  if (['time', 'phase', 'remaining'].contains(op)) {
    final limit = _positive(v, path, zero: true);
    return (i, c, t) => op == 'remaining'
        ? c.remaining <= limit + 1e-10
        : (op == 'time' ? c.time : c.phase) >= limit - 1e-10;
  }
  final args = v is String ? [v] : _list(v, path);
  if (args.isEmpty) _bad(path, 'missing parameter');
  final k = p.param(args[0]), s = p.params[k];
  if (op == 'trigger') {
    if (s.kind != ParameterKind.trigger) _bad(path, 'expected trigger');
    return (i, c, t) =>
        !i.used.contains(k) && i.values[k] && (t.add(k) || t.contains(k));
  }
  if (op == 'rise' || op == 'fall') {
    if (args.length == 2 &&
        (s.kind == ParameterKind.scalar || s.kind == ParameterKind.integer)) {
      final threshold = _num(s.check(args[1]), path);
      return (i, c, t) => op == 'rise'
          ? i.last[k] <= threshold && i.values[k] > threshold
          : i.last[k] > threshold && i.values[k] <= threshold;
    }
    if (args.length != 1 || s.kind != ParameterKind.boolean) {
      _bad(path, 'expected boolean or [number, threshold]');
    }
    return (i, c, t) =>
        i.last[k] != i.values[k] && i.values[k] == (op == 'rise');
  }
  if (op == 'hysteresis' && args.length == 3) {
    final lo = _num(s.check(args[1]), path), hi = _num(s.check(args[2]), path);
    if (lo >= hi) _bad(path, 'expected low < high');
    return (i, c, t) =>
        i.latched[path] = i.values[k] >= ((i.latched[path] ?? false) ? lo : hi);
  }
  if (args.length != 2 || !['eq', 'ne', 'lt', 'le', 'gt', 'ge'].contains(op)) {
    _bad(path, 'invalid comparison $op');
  }
  final value = s.check(args[1]);
  if (op != 'eq' && op != 'ne' && value is! num) {
    _bad(path, 'numeric comparison required');
  }
  return (i, c, t) {
    final a = i.values[k];
    return switch (op) {
      'eq' => a == value,
      'ne' => a != value,
      'lt' => a < value,
      'le' => a <= value,
      'gt' => a > value,
      _ => a >= value,
    };
  };
}
