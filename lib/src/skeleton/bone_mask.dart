part of '../core/lifecycle.dart';

int _joint(SkeletonDefinition rig, String key) {
  final j = rig.indexOfPath(key) ?? rig.indexOfId(key);
  if (j != null) return j;
  final tagged = rig.joints.where((j) => j.tags.contains(key)).toList();
  if (tagged.length == 1) return tagged.single.index;
  return rig.resolveName(key);
}

class BoneMask {
  BoneMask._(this.fingerprint, List<double> w) : weights = List.unmodifiable(w);
  final String fingerprint;
  final List<double> weights;
  factory BoneMask.resolve(SkeletonDefinition rig, Object spec) {
    final w = List.filled(rig.jointCount, 0.0);
    BoneMask finish() => BoneMask._(rig.fingerprint, w);
    if (spec is String) spec = {'subtree': spec};
    final m = _map(spec, 'mask');
    _fields(
      m,
      'fingerprint weights subtree depth feather gradient chain invert union intersect exclude',
      'mask',
    );
    if (m['fingerprint'] != null && m['fingerprint'] != rig.fingerprint) {
      _bad('mask', 'incompatible skeleton');
    }
    double unit(dynamic v) {
      final d = _num(v, 'mask');
      if (d < 0 || d > 1) _bad('mask', 'weight outside [0,1]');
      return d;
    }

    if (m.containsKey('subtree')) {
      final depth = m['depth'] ?? rig.jointCount, feather = m['feather'] ?? 0;
      if (depth is! int || feather is! int || depth < 0 || feather < 0) {
        _bad('mask', 'invalid depth');
      }
      final gradient = _list(
        m['gradient'] ?? [],
        'gradient',
      ).map(unit).toList();
      void visit(int i, int n) {
        w[i] = gradient.isEmpty
            ? min(1.0, (n + 1) / (feather + 1))
            : gradient[min(n, gradient.length - 1)];
        if (n < depth) {
          for (final child in rig[i].children) {
            visit(child, n + 1);
          }
        }
      }

      visit(_joint(rig, m['subtree']), 0);
    }
    for (final k in m['chain'] ?? []) {
      w[_joint(rig, k)] = 1;
    }
    for (final e in _map(m['weights'] ?? {}, 'mask').entries) {
      w[_joint(rig, e.key)] = unit(e.value);
    }
    for (final op in ['union', 'intersect', 'exclude']) {
      if (m[op] == null) continue;
      final operands = _list(m[op], op);
      if (operands.isEmpty) _bad(op, 'empty');
      w.setAll(0, BoneMask.resolve(rig, operands.first).weights);
      for (final child in operands.skip(1)) {
        final b = BoneMask.resolve(rig, child).weights;
        for (var j = 0; j < w.length; j++) {
          w[j] = switch (op) {
            'union' => max(w[j], b[j]),
            'intersect' => min(w[j], b[j]),
            _ => w[j] * (1 - b[j]),
          };
        }
      }
    }
    if (m['invert'] == true) {
      for (var i = 0; i < w.length; i++) {
        w[i] = 1 - w[i];
      }
    }
    return finish();
  }
}
