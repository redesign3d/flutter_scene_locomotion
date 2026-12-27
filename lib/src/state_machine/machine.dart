part of '../core/lifecycle.dart';

class _Edge {
  _Edge(this.d, this.guard);
  final GraphData d;
  final _Guard guard;
  late final int rank;
  String get id => d['id'];
  int get priority => d['priority'] ?? 0;
  double get baseDuration =>
      _num(d['inertia']?['duration'] ?? d['fade'] ?? 0, id);
  late final double duration = _map(
    d['inertia']?['durations'] ?? {},
    id,
  ).values.fold<double>(baseDuration, (a, b) => max(a, _num(b, id)));
}

class _Machine {
  _Machine(this.p, this.n) {
    final k = n.id, d = n.d;
    states = _map(d['states'], k).cast<String, String>();
    initial = _map(d['initial'] ?? {}, k).cast<String, String>();
    parents = _map(d['parents'] ?? {}, k).cast<String, String>();
    history = _map(d['history'] ?? {}, k).cast<String, String>();
    entry = _id(d['entry'], k);
    final names = {...states.keys, ...initial.keys};
    if (!names.contains(entry) ||
        names.length != states.length + initial.length) {
      _bad(k, 'invalid entry or compound state');
    }
    for (final route in [...parents.keys, ...?d['terminal'], ...?d['resume']]) {
      if (!names.contains(route)) _bad(k, 'unknown state $route');
    }
    for (final name in names) {
      final chain = <String>[];
      String? at = name;
      while (at != null) {
        if (chain.contains(at) || !names.contains(at)) {
          _bad(k, 'recursive or missing parent $chain -> $at');
        }
        chain.add(at);
        at = parents[at];
      }
      paths[name] = chain;
    }
    for (final e in initial.entries) {
      if (parents[e.value] != e.key) _bad(k, 'invalid child ${e.value}');
    }
    for (final e in history.entries) {
      if (!initial.containsKey(e.key) ||
          !['deep', 'shallow'].contains(e.value)) {
        _bad(k, 'invalid history');
      }
    }
    for (final raw in _list(d['edges'], k)) {
      final e = _map(raw, k), id = _id(e['id'], k);
      _fields(
        e,
        'id from to when priority minTime exit remaining offset preserve fade easing interrupt force self cooldown queue inertia',
        k,
      );
      if (edges.containsKey(id) ||
          !names.contains(e['to']) ||
          (e['from'] != '*' && !names.contains(e['from']))) {
        _bad('$k.$id', 'duplicate or unknown route');
      }
      if (e['from'] == e['to'] && e['self'] != true) {
        _bad('$k.$id', 'self entry requires opt-in');
      }
      for (final a in [
        'minTime',
        'exit',
        'remaining',
        'offset',
        'fade',
        'cooldown',
        'queue',
      ]) {
        if (e[a] != null) _positive(e[a], id, zero: true);
      }
      if (![
            'either',
            'locked',
            'source',
            'destination',
          ].contains(e['interrupt'] ?? 'either') ||
          (e['priority'] ?? 0) is! int) {
        _bad(id, 'interrupt policy or priority');
      }
      p.ease(e['easing'], 0);
      if (e['inertia'] != null) {
        final inertia = _map(e['inertia'], id);
        _fields(inertia, 'duration mask durations maxVelocity', id);
        p.mask(inertia['mask']);
        _positive(inertia['duration'], id, zero: true);
        _positive(inertia['maxVelocity'] ?? 50, id);
        for (final a in _map(inertia['durations'] ?? {}, id).entries) {
          _joint(p.rig, a.key);
          _positive(a.value, a.key, zero: true);
        }
      }
      edges[id] = _Edge(e, _guard(p, e['when'], '$k.$id'));
    }
    ranked = edges.values.toList()
      ..sort((a, b) {
        final c = b.priority.compareTo(a.priority);
        if (c != 0) return c;
        final depth =
            (paths[b.d['from']]?.length ?? 0) -
            (paths[a.d['from']]?.length ?? 0);
        return depth == 0 ? a.id.compareTo(b.id) : depth;
      });
    for (int i = 0; i < ranked.length; i++) {
      ranked[i].rank = i;
    }
  }
  final _Plan p;
  final _Node n;
  late final Map<String, String> states, initial, parents, history;
  final paths = <String, List<String>>{};
  final edges = <String, _Edge>{};
  late final List<_Edge> ranked;
  late final String entry;
  String leaf(String key, GraphData m) {
    final h = m['history'] as Map?;
    if (history.containsKey(key) && h?[key] != null) key = h![key];
    while (initial.containsKey(key)) {
      key = initial[key]!;
    }
    return key;
  }

  _Node source(String key) => n.refs[states[key]]!;
  double length(_Node v, _Runtime r) {
    if (v.type != 'clip') return 1;
    final speed = v.scalars['rate']!(r.input).abs();
    return speed == 0 ? double.infinity : v.length / speed;
  }

  void notify(_Runtime r, String key, String kind) => r.signal(n.id, key, kind);
  bool prepare(_Runtime r, _State st) {
    final m = st.data;
    if (m['state'] == null) {
      m.addAll({
        'state': leaf(entry, m),
        'time': 0.0,
        'age': 0.0,
        'history': <String, dynamic>{},
        'cool': <String, dynamic>{},
        'queue': <String, dynamic>{},
      });
      for (final name in paths[m['state']]!.reversed) {
        notify(r, name, 'enter');
      }
    }
    final visited = <String>[];
    bool changed = false;
    while (true) {
      final String current = m['state'];
      if ((n.d['terminal'] ?? []).contains(current)) break;
      final v = source(current), len = length(v, r);
      final double time = m['time'];
      final phase = progress(r, v, time, len);
      final ctx = (
        time: time,
        phase: phase,
        remaining: (1 - phase) * len,
        markers: r.crossed[v.id] ?? <String>{},
      );
      final old = edges[m['edge']];
      final mode = old?.d['interrupt'] ?? 'either';
      _Edge? winner;
      Set<int> tokens = {};
      for (final e in ranked) {
        final d = e.d;
        final from = d['from'];
        final local = from == '*' || paths[current]!.contains(from);
        final outgoing = old != null && paths[m['from']]!.contains(from);
        if (!local && !outgoing) continue;
        // A losing sibling must not become the next winner just because
        // the winning edge is now targeting the current state. Outgoing
        // edges require a better rank during the fade. Destination edges
        // remain independently interruptible.
        if (old != null && from == old.d['from'] && e.rank > old.rank) {
          r.recorder?._guard(n.id, e.id, current, 'rank');
          continue;
        }
        if ((m['cool'][e.id] ?? -1) > r.now ||
            (leaf(d['to'], m) == current && d['self'] != true)) {
          r.recorder?._guard(n.id, e.id, current, 'cooldownOrSelf');
          continue;
        }
        if (time + 1e-10 < (d['minTime'] ?? 0) ||
            (d['exit'] != null && phase + 1e-10 < d['exit']) ||
            (d['remaining'] != null &&
                ctx.remaining > d['remaining'] + 1e-10)) {
          r.recorder?._guard(n.id, e.id, current, 'time');
          continue;
        }
        final used = <int>{};
        final queued = (m['queue'][e.id] ?? -1) >= r.now;
        if (!queued && !e.guard(r.input, ctx, used)) {
          r.recorder?._guard(n.id, e.id, current, 'false');
          continue;
        }
        if (old != null &&
            !(d['force'] == true && e.priority > old.priority) &&
            (mode == 'locked' ||
                (mode == 'source' && !outgoing) ||
                (mode == 'destination' && !local))) {
          r.recorder?._guard(n.id, e.id, current, 'locked', queued: queued);
          if (!queued && (d['queue'] ?? 0) > 0) {
            m['queue'][e.id] = r.now + d['queue'];
          }
          continue;
        }
        r.recorder?._guard(
          n.id,
          e.id,
          current,
          'won',
          queued: queued,
          interrupted: old?.id,
        );
        winner = e;
        tokens = used;
        break;
      }
      if (winner == null) break;
      changed = true;
      visited.add(current);
      if (visited.length > 32) _bad(n.id, 'instant transition cycle $visited');
      final e = winner, d = e.d;
      r.input.used.addAll(tokens);
      m['queue'].remove(e.id);
      m['cool'][e.id] = r.now + (d['cooldown'] ?? 0);
      final path = paths[current]!;
      for (var j = 1; j < path.length; j++) {
        final parent = path[j];
        if (history.containsKey(parent)) {
          m['history'][parent] = history[parent] == 'deep'
              ? current
              : path[j - 1];
        }
      }
      final dest = leaf(d['to'], m), next = paths[dest]!;
      for (final name in path) {
        if (!next.contains(name) || current == dest) notify(r, name, 'exit');
      }
      for (final name in next.reversed) {
        if (!path.contains(name) || current == dest) notify(r, name, 'enter');
      }
      final target = source(dest);
      if (!(n.d['resume'] ?? []).contains(dest)) {
        final start = d['preserve'] == true
            ? phase % 1
            : _num(d['offset'] ?? target.d['phase'] ?? 0, e.id);
        r.rewind(target, start);
      }
      m.addAll({
        'state': dest,
        'from': current,
        'time': 0.0,
        'age': 0.0,
        'winner': e.id,
        'edge': e.duration > 0 ? e.id : null,
      });
      st.decay = null;
      st.held = null;
      if (e.duration == 0) {
        st.invalidateHistory();
        continue;
      }
      if (st.last != null &&
          (old != null || d['inertia'] != null || source(current) == target)) {
        st.held = PoseBuffer(p.rig)..copyFrom(st.last!);
        if (d['inertia'] != null) {
          // remember() recycles the previous pose when the next sample
          // arrives. Decay and checkpoints own a stable copy.
          final prior = st.previous == null
              ? null
              : (PoseBuffer(p.rig)..copyFrom(st.previous!));
          st.decay = decay(e, st.held!, prior, st.interval);
        }
      }
      if (st.decay != null &&
          target.type == 'clip' &&
          target.d['sync'] == null) {
        final phase = r.phase(target);
        final start =
            target.start +
            ((target.d['mode'] ?? 'loop') == 'loop'
                    ? phase % 1
                    : phase.clamp(0, 1)) *
                target.length;
        r.sample('inertial/${n.id}', target.d['clip'], start, r.aux);
        st.decay!.apply(r.aux, 0);
      }
      break;
    }
    return changed;
  }

  InertialDecay decay(
    _Edge e,
    PoseBuffer source,
    PoseBuffer? previous,
    double dt,
  ) {
    final d = e.d['inertia'];
    return InertialDecay(
      source,
      previous,
      dt,
      e.baseDuration,
      mask: p.masks[d['mask']],
      maxVelocity: _num(d['maxVelocity'] ?? 50, n.id),
      durations: {
        for (final x in _map(d['durations'] ?? {}, n.id).entries)
          _joint(p.rig, x.key): _num(x.value, n.id),
      },
    );
  }

  double progress(_Runtime r, _Node v, double time, double length) {
    if (v.type != 'clip') return time / length;
    final phase = r.phase(v);
    return v.scalars['rate']!(r.input) < 0 ? 1 - phase : phase;
  }

  double limit(_Runtime r, _State s, double dt) {
    final m = s.data;
    final String state = m['state'];
    final v = source(state), len = length(v, r);
    final phase = progress(r, v, m['time'], len);
    double result = dt;
    void split(double x) {
      if (x > 1e-10 && (x - result).abs() < 1e-10) r.boundaries.add(n);
      if (x > 1e-10 && x < result) result = x;
    }

    final e = edges[m['edge']];
    if (e != null) split(e.duration - m['age']);
    for (final edge in ranked) {
      final d = edge.d;
      if (d['from'] != '*' && !paths[state]!.contains(d['from'])) continue;
      split(_num(d['minTime'] ?? 0, n.id) - m['time']);
      if (d['exit'] != null) split((d['exit'] - phase) * len);
      void condition(dynamic g) {
        if (g is! Map) return;
        if (g['time'] != null) split(g['time'] - m['time']);
        if (g['remaining'] != null) split((1 - phase) * len - g['remaining']);
        if (g['phase'] != null) split((g['phase'] - phase) * len);
        if (g['marker'] != null &&
            v.type == 'clip' &&
            v.d['sync'] == null &&
            len.isFinite) {
          final c = r.take(v.d['clip']),
              reverse = v.scalars['rate']!(r.input) < 0;
          for (final item in [
            ..._markers(c, v.start, v.length),
            ...?v.d['events'],
          ]) {
            if (item['id'] != g['marker']) continue;
            final t =
                _num(item['time'], n.id) /
                (item['normalized'] == true ? 1 : v.length);
            final x = (reverse ? 1 - t : t) - phase;
            split((v.d['mode'] == 'loop' ? x % 1 : x) * len);
          }
        }
        for (final sub in [...?g['all'], ...?g['any'], g['not']]) {
          condition(sub);
        }
      }

      condition(d['when']);
      if (d['remaining'] != null) split((1 - phase) * len - d['remaining']);
    }
    return result;
  }

  Map<String, double> advance(_Runtime r, _State s, double dt) {
    final m = s.data, v = source(m['state']);
    final e = edges[m['edge']];
    m['time'] += dt;
    m['age'] += dt;
    if (dt > 0) r.signal(n.id, m['state'], 'update', offset: dt);
    if (e == null) return {v.id: 1};
    final w = p.ease(e.d['easing'], m['age'] / e.duration);
    if (s.held != null) return {v.id: 1};
    return {source(m['from']).id: 1 - w, v.id: w};
  }

  void compose(_Runtime r, _State s, PoseBuffer out, double dt) {
    final m = s.data, e = edges[m['edge']];
    if (s.held != null && e != null) {
      final dest = r.pose(source(m['state']));
      if (s.decay != null) {
        out.copyFrom(dest);
        s.decay!.apply(out, m['age']);
      } else {
        final w = p.ease(e.d['easing'], m['age'] / e.duration);
        _mix(out, [(s.held!, 1 - w), (dest, w)], full: true);
      }
    } else {
      _mix(out, r.sources(n), full: true);
    }
    if (e != null && m['age'] + 1e-10 >= e.duration) {
      m['edge'] = null;
      s.held = null;
      s.decay = null;
    }
    s.remember(p.rig, out, dt);
  }
}
