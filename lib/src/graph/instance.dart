part of '../core/lifecycle.dart';

class _State {
  GraphData data = {};
  TrajectoryHistory? trajectory;
  Map<String, double> links = {};
  List<double>? anchors;
  PoseExtension? ext;
  final cursor = [0];
  PoseBuffer? last, previous, held;
  _RollbackPose? savedLast, savedPrevious, savedHeld;
  InertialDecay? decay;
  double interval = 0;
  void invalidateHistory() {
    previous = null;
    last = null;
    interval = 0;
  }

  void remember(SkeletonDefinition rig, PoseBuffer out, double dt) {
    if (dt > 0) {
      final reuse = previous;
      previous = last;
      last = reuse;
      interval = dt;
    }
    (last ??= PoseBuffer(rig)).copyFrom(out);
  }
}

class _Pending implements Exception {}

class _Runtime {
  _Runtime(this.p)
    : input = _Inputs(p),
      pool = List.generate(p.count, (_) => PoseBuffer(p.rig)),
      states = List.generate(p.order.length, (_) => _State()),
      weights = Float64List(p.order.length),
      rates = Float64List(p.order.length),
      roots = Float64List(p.order.length * 3),
      rest = PoseBuffer(p.rig),
      aux = PoseBuffer(p.rig),
      reference = PoseBuffer(p.rig),
      layers = _Layers(p.rig.jointCount) {
    for (final n in p.order) {
      state(n).ext = n.factory?.create(
        n.d['config'] ?? <String, dynamic>{},
        p.rig,
      );
    }
    input.snapshot = ParameterSnapshot._(p, input.values);
  }
  final _Plan p;
  CharacterQuality? quality;
  AnimationDebugger? recorder;
  int sampledTracks = 0, sampledJoints = 0;
  final _Inputs input;
  final matchers = <String, PoseSearch>{};
  final List<PoseBuffer> pool;
  final PoseBuffer rest, aux, reference;
  final _Layers layers;
  final List<_State> states;
  final Float64List weights, rates, roots;
  final events = _Events();
  late final actions = _Actions(this);
  final warnings = <String>{};
  final groups = <String, GraphData>{}, crossed = <String, Set<String>>{};
  final contacts = <String, double>{}, curves = <String, double>{};
  final samples = <String, int>{};
  final _bones = <String, int>{};
  int _composed = 0, _eventVisits = 0, _lookups = 0;

  int boneIndex(String bone) => _bones.putIfAbsent(bone, () {
    _lookups++;
    return _joint(p.rig, bone);
  });
  final samplers = <String, ClipSampler>{};
  // Reuse a player's cursor while its immutable clip is resident. Weak keys
  // let the library evict the clip without an inactive player pinning it.
  final _cursors = Expando<Map<String, ClipSampler>>();
  final leases = <String, MotionClipLease>{};
  final loading = <String, PlaybackLoad>{};
  final used = <String>{};
  final _influences = <(int, int, bool), double>{};
  final boundaries = <_Node>{};
  final suppressPrepare = <_Node>{};
  bool closed = false;
  double now = 0;
  RootMotionDelta proposal = const RootMotionDelta();
  _State state(_Node n) => states[n.i];
  PoseBuffer pose(_Node n) => pool[n.slot];
  List<_Weighted> sources(_Node n) => [
    for (final e in state(n).links.entries)
      if (e.value > 0) (pose(n.refs[e.key]!), e.value),
  ];
  void signal(
    String node,
    String id,
    String kind, {
    String? reason,
    int? action,
    double offset = 0,
  }) {
    events.queue.add({
      'node': node,
      'id': id,
      'kind': kind,
      'at': now + offset,
      'action': action,
      'reason': reason,
    });
  }

  MotionClip take(String id) {
    final direct = p.clips[id];
    if (direct != null) return direct;
    used.add(id);
    final lib = p.library!;
    final request = loading[id];
    if (request != null && request.pending) throw _Pending();
    final lease =
        leases[id] ?? loading.remove(id)?.take() ?? lib.tryAcquireResident(id);
    if (lease != null) {
      leases[id] = lease;
      return lease.clip;
    }
    loading[id] = PlaybackLoad(lib, id);
    throw _Pending();
  }

  void sweep() {
    for (final k in loading.keys.toList()) {
      if (!used.contains(k)) loading.remove(k)!.cancel();
    }
    for (final k in leases.keys.toList()) {
      if (!used.contains(k)) leases.remove(k)!.release();
    }
    samplers.removeWhere(
      (k, v) =>
          !p.clips.containsKey(v.clip.id) &&
          !leases.values.any((l) => identical(l.clip, v.clip)),
    );
  }

  void dispose() {
    if (closed) return;
    closed = true;
    for (final s in states) {
      s.ext?.dispose();
    }
    for (final h in actions.live.values.toList()) {
      actions.status(h, ActionStatus.cancelled);
    }
    used.clear();
    sweep();
    samplers.clear();
  }

  ClipSampler sample(String player, String clip, double time, PoseBuffer out) {
    final c = take(clip);
    var sampler = samplers[player];
    if (sampler == null || !identical(sampler.clip, c)) {
      final cursors = _cursors[c] ??= <String, ClipSampler>{};
      samplers[player] = sampler = cursors[player] ??= ClipSampler(
        c,
        skeleton: p.rig,
      );
    }
    final q = quality;
    if (q == null) {
      sampler.sampleAt(out, time);
    } else {
      q._sample(sampler, out, time);
    }
    sampledTracks += sampler.sampledTracks;
    sampledJoints += sampler.sampledJoints;
    samples[player] = (samples[player] ?? 0) + 1;
    return sampler;
  }

  double phase(_Node n) {
    final t = state(n).data['clock'];
    if (t == null) return _num(n.d['phase'] ?? 0, n.id);
    return t / n.length;
  }

  double playRate(_Node n) =>
      n.scalars['rate']!(input) *
      (weights[n.i] > 0 ? rates[n.i] / weights[n.i] : 1);
  void rewind(_Node n, double phase) {
    final s = state(n);
    if (n.type == 'clip') {
      s.data.remove('done');
      s.data.addAll({'clock': phase * n.length, 'complete': false});
      events.cancel(n.id, now, reason: 'restart');
    }
    if (n.type == 'machine') {
      s.data.clear();
      s.invalidateHistory();
      s.held = null;
      s.decay = null;
    }
  }

  // A shared pose can be muted through one consumer and audible through
  // another. Apply filters to each incoming edge, then sum its paths.
  // Cache a DAG result per queried effector, separate from pose diagnostics.
  double influence(_Node n, String? bone) =>
      _contribution(n, bone == null ? -1 : boneIndex(bone), true);

  double _contribution(_Node n, int joint, bool event) {
    if (weights[n.i] <= 0) return 0;
    if (n == p.order.last) return 1;
    final key = (n.i, joint, event);
    final cached = _influences[key];
    if (cached != null) return cached;
    if (event) _eventVisits++;
    double sum = 0;
    for (final parent in n.consumers) {
      final s = state(parent);
      double w = s.links[n.id] ?? 0;
      if (w <= 0 || weights[parent.i] <= 0) continue;
      if (event &&
          parent.machine != null &&
          parent.machine!.states[s.data['state']] != n.id) {
        continue;
      }
      if (parent.type == 'layers') {
        w = parent.d['base'] == n.id ? 1 : 0;
        int i = 0;
        for (final l in parent.d['layers']) {
          final factor = parent.scalars['${i++}']!(input).clamp(0.0, 1.0);
          if (!s.links.containsKey(l['input'])) continue;
          final mask = p.masks[l['mask']];
          final amount =
              factor * (joint < 0 ? 1.0 : mask?.weights[joint] ?? 1.0);
          if (joint >= 0 && l['reference'] == null) w *= 1 - amount;
          if (l['input'] == n.id && (!event || l['events'] != false)) {
            w += amount;
          }
        }
      } else if (parent.type == 'slot' &&
          joint >= 0 &&
          parent.d['additive'] != true) {
        final h = actions.active[parent.id];
        if (h != null) {
          w *= 1 - h.weight * (actions.mask(h)?.weights[joint] ?? 1);
        }
      }
      if (w > 0) sum += w * _contribution(parent, joint, event);
    }
    return _influences[key] = sum;
  }

  void moveClip(
    _Node n,
    double from,
    double to,
    double dt, {
    bool leader = true,
    MotionClip? selected,
    bool mirror = false,
    bool? repeat,
  }) {
    final d = n.d,
        s = state(n).data,
        loop = repeat ?? ((d['mode'] ?? 'loop') == 'loop');
    final c = selected ?? take(d['clip']),
        length = selected?.duration ?? n.length;
    if (!loop) {
      final requested = to - from;
      to = to.clamp(0.0, length);
      from = from.clamp(0.0, length);
      if (requested != 0) dt *= ((to - from) / requested).clamp(0.0, 1.0);
      if (s['complete'] != true && (to != from && (to == 0 || to == length))) {
        s['complete'] = true;
        signal(n.id, c.id, 'complete', offset: dt);
      }
    }
    recorder?._interval(n.id, c.id, from, to, leader);
    final local = loop ? to % length : to;
    s.addAll({
      'clock': to,
      'local': local + n.start,
      'phase': local / length,
      'cycle': loop ? (to / length).floor() : 0,
      'leader': leader,
    });
    if ((roots[n.i * 3] + roots[n.i * 3 + 1] + roots[n.i * 3 + 2]) > 0 &&
        d['root'] != false &&
        (d['sync'] == null || p.groups[d['sync']]!['distance'] == false)) {
      proposal =
          proposal +
          _weightedRoot(
            _mirrorRoot(_rootDelta(c, n.start, length, from, to), mirror),
            roots,
            n.i * 3,
          );
    }
    if (leader &&
        weights[n.i] >= (d['threshold'] ?? 0) &&
        (c.markers.isNotEmpty || (d['events'] as List?)?.isNotEmpty == true)) {
      final start = events.queue.length;
      events.scan(
        node: n.id,
        clip: c.id,
        from: from,
        to: to,
        at: now,
        dt: dt,
        length: length,
        loop: loop,
        authority: d['sync'],
        events: [
          for (final e in _markers(c, n.start, length))
            if (mirror) _reflectMarker(n, e) else e,
          ...?d['events'],
        ],
        weight: (bone) => influence(n, bone),
      );
      for (final h in events.queue.skip(start)) {
        (crossed[n.id] ??= <String>{}).add(h['id']);
      }
    }
    for (final window in c.contactWindows) {
      final double t = local + n.start;
      final active = window.startTime > window.endTime
          ? t >= window.startTime || t < window.endTime
          : t >= window.startTime && t < window.endTime;
      if ((active ||
              (window.endTime > c.duration &&
                  t < window.endTime - c.duration)) &&
          window.loaded) {
        final side = mirror ? _flipSide(window.side) : window.side;
        contacts[side] = min(1.0, (contacts[side] ?? 0.0) + weights[n.i]);
      }
    }
  }

  Map<String, double> links(_Node n, double dt) {
    final d = n.d, s = state(n), m = s.data;
    switch (n.type) {
      case 'motionMatch':
        return m['playing'] == null ? {d['fallback'] as String: 1.0} : {};
      case 'clip':
        return {};
      case 'machine':
        return n.machine!.advance(this, s, dt);
      case 'blend':
        return _normalize({
          for (final e in n.scalars.entries) e.key: max(0, e.value(input)),
        });
      case 'select':
        final key = input.snapshot[d['key']].toString();
        final String id = d['cases'][key] ?? d['fallback'];
        if (m['selected'] != id) {
          m['fade'] = m['selected'] == null
              ? 0.0
              : _num(d['fades']?[key] ?? d['fade'] ?? 0, n.id);
          m['selected'] = id;
          m['elapsed'] = 0.0;
          m['source'] = {...s.links};
        }
        m['elapsed'] += dt;
        final t = m['fade'] == 0
            ? 1.0
            : p.ease(d['easing'], m['elapsed'] / m['fade']);
        final old = m['source'] as Map;
        return _normalize({
          for (final k in n.refs.keys)
            k: (old[k] ?? 0.0) * (1 - t) + (k == id ? t : 0.0),
        });
      case 'space1':
      case 'space2':
        double axis(String key) {
          final x = n.scalars[key]!(input), tau = _num(d['filter'] ?? 0, n.id);
          final double prev = m[key] ?? x;
          final diff = key == 'y' && d['heading'] == true
              ? _angle(x - prev)
              : x - prev;
          m['raw$key'] = x;
          return m[key] = prev + diff * (tau == 0 ? 1.0 : 1 - exp(-dt / tau));
        }
        final x = axis('x');
        if (n.line != null) {
          return _line(
            n.line!,
            _mapAxis(d['mapping'] ?? [], x),
            d['wrap'] ?? false,
          );
        }
        return n.mesh!.weights(x, axis('y'), cursor: s.cursor);
      case 'layers':
        final result = <String, double>{d['base']: 1};
        int i = 0;
        for (final l in d['layers']) {
          final mask = p.masks[l['mask']];
          final a = n.scalars['$i']!(input).clamp(0.0, 1.0);
          final String id = l['input'];
          if (a > 0 && (mask == null || mask.weights.any((v) => v > 0))) {
            result[id] = max(result[id] ?? 0, a);
          }
          i++;
        }
        return result;
      default:
        return {for (final k in n.refs.keys) k: 1.0};
    }
  }

  void compose(_Node n, double dt) {
    final s = state(n), d = n.d, out = pose(n);
    switch (n.type) {
      case 'motionMatch':
        _playMatch(n, dt, out);
      case 'clip':
        if (d['mode'] == 'once' &&
            s.data['complete'] == true &&
            s.data['done'] == true) {
          out.resetToReference();
          break;
        }
        final double t = s.data['local'];
        final player = sample(n.id, d['clip'], t, out);
        if (s.data['complete'] == true) s.data['done'] = true;
        for (final c in player.clip.curves) {
          curves[c.id] =
              (curves[c.id] ?? 0) + player.sampleCurve(c, t) * weights[n.i];
        }
      case 'machine':
        n.machine!.compose(this, s, out, dt);
      case 'slot':
        actions.compose(n, out, dt);
      case 'layers':
        out.copyFrom(pose(n.refs[d['base']]!));
        int i = 0;
        for (final l in d['layers']) {
          final String id = l['input'];
          final amount =
              n.scalars['${i++}']!(input) *
              (l['curve'] == null ? 1.0 : curves[l['curve']] ?? 0.0);
          if (!s.links.containsKey(id) || amount <= 0) continue;
          final child = n.refs[id]!, source = pose(child), ref = l['reference'];
          PoseBuffer? baseline;
          if (ref == 'rest') {
            baseline = rest;
          } else if (ref != null && ref != 'delta') {
            final c = take(ref);
            sample(
              'ref/${n.id}/$i',
              ref,
              _num(
                l['frame'] ?? (state(child).data['phase'] ?? 0.0) * c.duration,
                n.id,
              ),
              reference,
            );
            baseline = reference;
            for (int j = 0; j < source.jointCount; j++) {
              if (source.authoredChannels[j] & ~reference.authoredChannels[j] !=
                  0) {
                _bad(n.id, 'reference $ref lacks joint $j channel');
              }
            }
          }
          layers.apply(
            out,
            source,
            amount.clamp(0.0, 1.0),
            p.masks[l['mask']],
            component: l['component'] ?? false,
            reference: baseline,
            delta: ref == 'delta',
          );
        }
      default:
        final ext = s.ext;
        if (ext == null) {
          _mix(out, sources(n));
        } else {
          out.resetToReference();
          ext.update(dt, input.snapshot);
          ext.evaluate(
            List.unmodifiable([
              for (final v in n.refs.values) PoseView(pose(v)),
            ]),
            out,
          );
        }
    }
  }

  double segment(double requested, double travel) {
    boundaries.clear();
    weights.fillRange(0, weights.length, 0);
    rates.fillRange(0, rates.length, 0);
    roots.fillRange(0, roots.length, 0);
    weights.last = 1;
    rates.last = 1;
    roots.fillRange(roots.length - 3, roots.length, 1);
    _influences.clear();
    contacts.clear();
    curves.clear();
    double dt = requested;
    // Discover active machines before committing fades and filters.
    final saved = <_State, (GraphData, Map<String, double>)>{};
    for (final n in p.order.reversed) {
      if (weights[n.i] <= 0) continue;
      final s = state(n);
      if (n.machine != null) {
        if (!suppressPrepare.contains(n)) n.machine!.prepare(this, s);
        dt = n.machine!.limit(this, s, dt);
        final m = s.data;
        weights[n.machine!.source(m['state']).i] = 1;
        if (m['edge'] != null && s.held == null) {
          weights[n.machine!.source(m['from']).i] = 1;
        }
      } else if (n.refs.isNotEmpty) {
        if (n.type == 'motionMatch') _selectMatch(n);
        if (n.type == 'select' || n.mesh != null || n.line != null) {
          saved[s] = ({...s.data}, s.links);
        }
        final candidates = links(n, requested);
        for (final e in candidates.entries) {
          if (e.value > 0) weights[n.refs[e.key]!.i] = 1;
        }
      }
    }
    for (final e in saved.entries) {
      e.key.data = e.value.$1;
      e.key.links = e.value.$2;
    }
    weights.fillRange(0, weights.length, 0);
    weights.last = 1;
    _influences.clear();
    crossed.clear();
    for (final n in p.order.reversed) {
      final s = state(n);
      if (weights[n.i] <= 0) {
        if (s.data['active'] == true) {
          events.cancel(n.id, now);
          if (n.d['inactive'] == 'reset') s.data.clear();
        }
        s.data['active'] = false;
        if (n.type == 'clip' && n.d['inactive'] == 'advance') {
          s.data['clock'] = phase(n) * n.length + dt * playRate(n);
        }
        continue;
      }
      if (n.machine != null && s.data['state'] == null) {
        if (!suppressPrepare.contains(n)) n.machine!.prepare(this, s);
      }
      s.data['active'] = true;
      s.links = links(n, dt);
      if (n.type == 'slot' && actions.active[n.id] != null) {
        actions.advance(actions.active[n.id]!, dt);
      }
      for (final e in s.links.entries) {
        final child = n.refs[e.key]!, w = e.value;
        if (w <= 0) continue;
        weights[child.i] += weights[n.i] * w;
        rates[child.i] += rates[n.i] * w * (n.rates[e.key] ?? 1);
        if (n.type != 'layers' || n.d['base'] == child.id) {
          final a = actions.active[n.id];
          for (int axis = 0; axis < 3; axis++) {
            final fraction =
                n.type == 'slot' &&
                    n.d['root'] == true &&
                    a != null &&
                    (n.d['axes'] ?? _rootAxes).contains(_rootAxes[axis])
                ? 1 - a.weight
                : 1.0;
            roots[child.i * 3 + axis] += roots[n.i * 3 + axis] * w * fraction;
          }
        }
      }
    }
    synchronize(dt, requested > 0 ? travel * dt / requested : 0);
    for (final n in p.order) {
      if (weights[n.i] <= 0) continue;
      if (n.type == 'clip' &&
          events.windows.isNotEmpty &&
          influence(n, null) <= 0) {
        events.cancel(n.id, now, reason: 'authority');
      }
      if (n.type == 'clip' && n.d['sync'] == null) {
        final t = phase(n) * n.length;
        moveClip(n, t, t + dt * playRate(n), dt);
      }
      _composed++;
      compose(n, dt);
    }
    now += dt;
    return dt;
  }

  void run(double dt, double travel, PoseBuffer output) {
    input.begin();
    proposal = const RootMotionDelta();
    _composed = _eventVisits = _lookups = sampledTracks = sampledJoints = 0;
    samples.clear();
    used.clear();
    actions.resolve();
    double remaining = dt;
    if (p.order.isNotEmpty) {
      int budget = 128;
      do {
        if (--budget < 0) _bad(p.g.id, 'substep limit');
        final before = proposal;
        proposal = const RootMotionDelta();
        final d = segment(remaining, dt > 0 ? travel * remaining / dt : 0);
        proposal = before.followedBy(proposal);
        remaining -= d;
      } while (remaining > 1e-10);
      // A gate exactly on the tick boundary still belongs to this tick.
      // Only a winning rule needs a zero-time re-evaluation.
      var changed = false;
      for (final n in boundaries) {
        if (weights[n.i] > 0) {
          changed = n.machine!.prepare(this, state(n)) || changed;
        }
      }
      if (changed) {
        suppressPrepare.addAll(
          p.order.where((n) => n.machine != null && weights[n.i] > 0),
        );
        try {
          segment(0, 0);
        } finally {
          suppressPrepare.clear();
        }
      }
      output.copyFrom(pose(p.order.last));
    } else {
      now += dt;
    }
    input.end(dt);
  }

  GraphData trace() => {
    'active': [
      for (final n in p.order)
        if (weights[n.i] > 0) n.id,
    ],
    'samples': {...samples},
    'execution': {
      'composedNodes': _composed,
      'eventPathVisits': _eventVisits,
      'jointResolutions': _lookups,
    },
    'groups': _copy(groups),
    'contacts': {...contacts},
    'curves': {...curves},
    'warnings': warnings.toList(),
    'pins': leases.length,
    'watermark': events.watermark,
    'contributions': {
      for (final n in p.order)
        if (weights[n.i] > 0 && n.type == 'clip')
          n.id: [
            for (int j = 0; j < p.rig.jointCount; j++)
              _contribution(n, j, false),
          ],
    },
    'nodes': {
      for (final n in p.order)
        n.id: {
          ...(_copy(state(n).data) as GraphData),
          'weights': {...state(n).links},
        },
    },
  };
}
