part of '../core/lifecycle.dart';

/// Penalties are nonnegative. Only continuation may lower a cost.
class MatchFilter {
  const MatchFilter({
    this.tags = const {},
    this.exclude = const {},
    this.subsets,
    this.contacts,
    this.recent = const {},
    this.continuing,
    this.weights = const {},
    this.discontinuity = .3,
    this.recency = .2,
    this.contactPenalty = 1,
    this.reward = .2,
    this.minimumCoverage = .1,
  });
  final Set<String> tags, exclude, recent;
  final Set<String>? subsets;
  final int? contacts, continuing;
  final Map<String, double> weights;
  final double discontinuity, recency, contactPenalty, reward, minimumCoverage;
}

class PoseHit {
  PoseHit._(this.row, this.pose, this.cost, this.components);
  final int row;
  final PoseCandidate pose;
  final double cost;
  final Map<String, double> components;
  GraphData toJson() => {
    'clip': pose.clip,
    'time': pose.time,
    'mirrored': pose.mirrored,
    'cost': cost,
    'terms': components,
    'row': row,
  };
}

class MatchResult {
  MatchResult._(
    this.hits,
    this.visited,
    this.pruned,
    this.rejected,
    this.coverage,
    this.continuation,
  );
  final List<PoseHit> hits;
  final int visited, pruned;
  final double coverage;
  final Map<String, int> rejected;
  final PoseHit? continuation;
  PoseHit? get best => hits.firstOrNull;
}

/// Reusable, synchronous search workspace. Blocks bound all nonnegative
/// terms by the distance to their feature box. Only a block containing the
/// continuing frame can earn its negative reward. Equality is never pruned.
class PoseSearch {
  PoseSearch(this.database, {this.blockSize = 32}) {
    if (blockSize < 1 || blockSize > 4096) throw ArgumentError('blockSize');
    final n = database.candidates.length, w = database.schema.width;
    _query = Float64List(w);
    _weight = Float64List(w);
    _active = Uint32List(w);
    _lower = Float32List(((n + blockSize - 1) ~/ blockSize) * w)
      ..fillRange(0, ((n + blockSize - 1) ~/ blockSize) * w, double.infinity);
    _upper = Float32List(_lower.length)
      ..fillRange(0, _lower.length, double.negativeInfinity);
    for (int r = 0; r < n; r++) {
      final b = r ~/ blockSize * w;
      for (int k = 0; k < w; k++) {
        final v = database._data[r * w + k];
        if (v < _lower[b + k]) _lower[b + k] = v;
        if (v > _upper[b + k]) _upper[b + k] = v;
      }
    }
  }
  final PoseDatabase database;
  final int blockSize;
  late final Float32List _lower, _upper;
  late final Float64List _query, _weight;
  late final Uint32List _active;
  final _top = Int32List(128), _cost = Float64List(128);
  late final _legal = Uint8List(database._takes.length);
  int get indexBytes =>
      _lower.lengthInBytes * 2 +
      _active.lengthInBytes +
      _query.lengthInBytes * 2 +
      _top.lengthInBytes +
      _cost.lengthInBytes +
      _legal.lengthInBytes;
  int? at(String clip, double time, {bool mirrored = false}) {
    final t = database._byId[clip]?[mirrored];
    if (t == null ||
        !time.isFinite ||
        !t.loop && (time < 0 || time >= t.duration)) {
      return null;
    }
    final seconds = t.loop ? time % t.duration : time;
    final frame =
        ((seconds - database.candidates[t.first].time) * database.schema.hz +
                1e-8)
            .floor();
    // Modulo can land an ulp below a whole cycle after repeated dt additions.
    if (t.loop && frame == t.count && t.duration - seconds < 1e-8) {
      return t.first;
    }
    if (frame < 0 || frame >= t.count) return null;
    return t.first + frame;
  }

  MatchResult find(
    PoseFeatures features, {
    int k = 1,
    MatchFilter filter = const MatchFilter(),
    bool exhaustive = false,
  }) {
    final db = database,
        s = db.schema,
        rows = db.candidates,
        w = s.width,
        f = filter;
    if (features.signature != s.signature ||
        k < 1 ||
        k > _top.length ||
        f.weights.keys.any((name) => !FeatureSchema.groups.contains(name)) ||
        [
          f.discontinuity,
          f.recency,
          f.contactPenalty,
          f.reward,
          f.minimumCoverage,
          ...f.weights.values,
        ].any((v) => v < 0 || !v.isFinite) ||
        f.minimumCoverage > 1 ||
        f.contacts != null && (f.contacts! < 0 || f.contacts! > 3) ||
        f.continuing != null &&
            (f.continuing! < 0 || f.continuing! >= rows.length)) {
      _bad('search', 'invalid constraints');
    }
    int m = 0, len = 0, visited = 0, pruned = 0;
    double possible = 0, covered = 0;
    for (int i = 0; i < w; i++) {
      final name = FeatureSchema.groups[s.group(i)];
      final a = f.weights[name] ?? s.weights[name] ?? 1.0;
      if (a == 0) continue;
      possible += a;
      final v = features.values[i];
      if (v.isNaN) continue;
      _query[i] = (v - db.mean[i]) / db.deviation[i];
      if (!_query[i].isFinite) _bad('features', 'nonfinite');
      _weight[i] = a;
      _active[m++] = i;
      covered += a;
    }
    final coverage = possible > 0 ? covered / possible : 1.0;
    if (coverage < f.minimumCoverage || m == 0 && possible > 0) {
      return MatchResult._(
        const [],
        0,
        0,
        {'coverage': rows.length},
        coverage,
        null,
      );
    }
    for (int i = 0; i < db._takes.length; i++) {
      final t = db._takes[i];
      _legal[i] = f.subsets != null && !f.subsets!.contains(t.subset)
          ? 1
          : !t.tags.containsAll(f.tags) || f.exclude.any(t.tags.contains)
          ? 2
          : 0;
    }
    final reject = <String, int>{};
    void skip(String reason) {
      reject[reason] = (reject[reason] ?? 0) + 1;
    }

    final wanted = features.contacts;
    double extras(int r, [Map<String, double>? costs]) {
      final row = rows[r], cont = r == f.continuing;
      final a = wanted != null && row.contacts != wanted
          ? f.contactPenalty
          : 0.0;
      final b = f.continuing != null && !cont ? f.discontinuity : 0.0;
      final c = !cont && f.recent.contains(row.clip) ? f.recency : 0.0;
      final d = cont ? -f.reward : 0.0;
      if (costs != null) {
        costs.addAll({
          'contactMismatch': a,
          'switch': b,
          'recent': c,
          'continuation': d,
        });
      }
      return a + b + c + d;
    }

    double score(int r, [Map<String, double>? parts]) {
      double cost = 0;
      for (int h = 0; h < m; h++) {
        final i = _active[h],
            a = db._data[r * w + i] - _query[i],
            term = a * a * _weight[i];
        cost += term;
        if (parts != null) {
          final name = FeatureSchema.groups[s.group(i)];
          parts[name] = (parts[name] ?? 0) + term;
        }
      }
      return cost + extras(r, parts);
    }

    PoseHit hit(int r) {
      final parts = <String, double>{}, v = score(r, parts);
      return PoseHit._(r, rows[r], v, Map.unmodifiable(parts));
    }

    bool precedes(int r, int other) {
      final a = rows[r], b = rows[other], c = a.clip.compareTo(b.clip);
      return c < 0 ||
          c == 0 &&
              (a.time < b.time ||
                  a.time == b.time && !a.mirrored && b.mirrored);
    }

    int? valid;
    for (int base = 0; base < rows.length; base += blockSize) {
      final end = min(base + blockSize, rows.length);
      final current = f.continuing;
      // Always evaluate continuation for the switch threshold, even if it
      // would miss top k. Thus every prunable block has zero reward.
      if (!exhaustive &&
          len == k &&
          (current == null || current < base || current >= end)) {
        final start = base ~/ blockSize * w;
        double bound = 0;
        for (int j = 0; j < m; j++) {
          final i = _active[j], v = _query[i];
          final diff = v < _lower[start + i]
              ? _lower[start + i] - v
              : v > _upper[start + i]
              ? v - _upper[start + i]
              : 0.0;
          bound += diff * diff * _weight[i];
          if (bound > _cost[k - 1]) break;
        }
        if (bound > _cost[k - 1]) {
          pruned += end - base;
          continue;
        }
      }
      for (int r = base; r < end; r++) {
        visited++;
        final row = rows[r], l = _legal[row._source];
        if (l != 0) {
          skip(l == 1 ? 'subset' : 'tags');
          continue;
        }
        if (!row.canEnter && r != current) {
          skip('entry');
          continue;
        }
        if (f.contacts != null && row.contacts != f.contacts) {
          skip('contacts');
          continue;
        }
        if (current != null && r != current && !rows[current].canExit) {
          skip('exit');
          continue;
        }
        if (r == current) valid = r;
        final cost = score(r);
        int j = len;
        while (j > 0 &&
            (cost < _cost[j - 1] ||
                cost == _cost[j - 1] && precedes(r, _top[j - 1]))) {
          if (j < k) {
            _top[j] = _top[j - 1];
            _cost[j] = _cost[j - 1];
          }
          j--;
        }
        if (j < k) {
          _top[j] = r;
          _cost[j] = cost;
          if (len < k) len++;
        }
      }
    }
    return MatchResult._(
      List.unmodifiable([for (int j = 0; j < len; j++) hit(_top[j])]),
      visited,
      pruned,
      Map.unmodifiable(reject),
      coverage,
      valid == null ? null : hit(valid),
    );
  }
}
