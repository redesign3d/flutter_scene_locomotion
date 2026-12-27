part of '../core/lifecycle.dart';

/// Named sections reference reusable tracks. Ranges and offsets use seconds.
class Montage {
  Montage(
    this.id,
    this.slot, {
    required this.entry,
    required Map<String, String> tracks,
    required Map<String, Map<String, dynamic>> sections,
    this.blendIn = .12,
    this.blendOut = .12,
    this.easing = 'smooth',
    this.inherit = true,
  }) : tracks = Map.unmodifiable(tracks),
       sections = _freeze(sections);
  final String id, slot, entry, easing;
  final double blendIn, blendOut;
  final bool inherit;
  final Map<String, String> tracks;
  final GraphData sections;
  GraphData toJson() => {
    'id': id,
    'slot': slot,
    'entry': entry,
    'tracks': tracks,
    'sections': sections,
    'blendIn': blendIn,
    'blendOut': blendOut,
    'easing': easing,
    'inherit': inherit,
  };
  factory Montage.fromJson(GraphData d) {
    _fields(
      d,
      'id slot entry tracks sections blendIn blendOut easing inherit',
      'montage',
    );
    return Montage(
      d['id'],
      d['slot'],
      entry: d['entry'],
      tracks: Map<String, String>.from(d['tracks']),
      sections: {
        for (final e in _map(d['sections'], 'sections').entries)
          e.key: _map(e.value, e.key),
      },
      blendIn: _num(d['blendIn'] ?? .12, 'blendIn'),
      blendOut: _num(d['blendOut'] ?? .12, 'blendOut'),
      easing: d['easing'] ?? 'smooth',
      inherit: d['inherit'] ?? true,
    );
  }
}

class _Section {
  _Section(
    this.d,
    this.clip,
    this.start,
    this.length,
    this.rate,
    this.loops,
    this.guard,
  );
  final GraphData d;
  final String clip;
  final double start, length, rate;
  final int loops;
  final _Guard guard;
}

class _Asset {
  _Asset(_Plan p, this.def) {
    final k = _id(def.id, 'montage');
    _positive(def.blendIn, k, zero: true);
    _positive(def.blendOut, k, zero: true);
    p.ease(def.easing, 0);
    _id(def.entry, '$k.entry');
    if (!def.sections.containsKey(def.entry)) _bad(k, 'no entry section');
    for (final track in def.tracks.entries) {
      _id(track.key, '$k.tracks');
      p.duration(_id(track.value, '$k.tracks.${track.key}'));
    }
    for (final e in def.sections.entries) {
      _id(e.key, '$k.sections');
      final path = '$k.${e.key}', d = _map(e.value, path);
      _fields(
        d,
        'track start end offset rate loops next release when alternative events suppress',
        path,
      );
      final clip = def.tracks[d['track']] ?? _bad(path, 'missing track');
      final start =
          _positive(d['start'] ?? 0, path, zero: true) +
          _positive(d['offset'] ?? 0, path, zero: true);
      final end = _num(d['end'] ?? p.duration(clip), path),
          loops = d['loops'] ?? 1;
      if (end <= start ||
          end > p.duration(clip) ||
          loops is! int ||
          loops < 1) {
        _bad(path, 'invalid section range or loop count');
      }
      for (final key in ['next', 'release', 'alternative']) {
        if (d[key] != null && !def.sections.containsKey(d[key])) {
          _bad(path, 'unknown $key target');
        }
      }
      _validateEvents(d['events'] ?? [], end - start, path, p.rig);
      sections[e.key] = _Section(
        d,
        clip,
        start,
        end - start,
        _positive(d['rate'] ?? 1, path),
        loops,
        _guard(p, d['when'], path),
      );
    }
  }
  final Montage def;
  final sections = <String, _Section>{};
}

enum ActionStatus {
  requested,
  queued,
  playing,
  paused,
  blendingOut,
  completed,
  rejected,
  cancelled,
  interrupted,
}

class ActionHandle {
  ActionHandle._(this._owner, this._m);
  final _Actions _owner;
  final GraphData _m;
  int get id => _m['id'];
  String get name => _m['name'];
  int get priority => _m['priority'];
  String get section => _m['section'];
  ActionStatus get status => ActionStatus.values.byName(_m['status']);
  bool get finished => status.index >= ActionStatus.completed.index;
  double get weight => _m['weight'];
  _Section get _section => _owner.r.p.actions[name]!.sections[section]!;
  double get progress => _m['time'] / _section.length;
  double get remaining =>
      (_section.length * (_section.loops - _m['loop']) - _m['time']) /
      (_section.rate * _m['rate']);
  void _command(String k, [dynamic v = true]) {
    if (finished || !identical(_owner.live[id], this)) return;
    if (v is String && !_owner.r.p.actions[name]!.sections.containsKey(v)) {
      _bad(name, 'unknown section $v');
    }
    _owner.r.recorder?._command({'op': k, 'id': id, 'value': v});
    _m[k] = v;
  }

  void pause() => _command('pause');
  void resume() => _command('pause', false);
  void stop() => _command('stop');
  void cancel() => _command('cancel');
  void release() => _command('release');
  void jumpTo(String section) => _command('jump', section);
  void setNextSection(String section) => _command('next', section);
}

class _Actions {
  _Actions(this.r);
  final _Runtime r;
  int next = 0;
  final live = <int, ActionHandle>{}, active = <String, ActionHandle>{};
  ActionHandle request(
    String name, {
    int priority = 0,
    double rate = 1,
    bool interruptible = true,
    bool exclusive = false,
    double queue = 0,
    String? mask,
    double? blendIn,
    double? blendOut,
  }) {
    final a = r.p.actions[name]?.def ?? _bad(name, 'unknown montage');
    r.p.mask(mask);
    _positive(rate, name);
    _positive(queue, name, zero: true);
    final state = <String, dynamic>{
      'id': ++next,
      'name': name,
      'priority': priority,
      'rate': rate,
      'interruptible': interruptible,
      'exclusive': exclusive,
      'mask': mask,
      'expires': r.now + queue,
      'in': _positive(blendIn ?? a.blendIn, name, zero: true),
      'out': _positive(blendOut ?? a.blendOut, name, zero: true),
      'section': a.entry,
      'status': 'requested',
      'time': 0.0,
      'age': 0.0,
      'loop': 0,
      'weight': 0.0,
    };
    r.recorder?._command({
      'op': 'play',
      'id': next,
      'name': name,
      'priority': priority,
      'rate': rate,
      'interruptible': interruptible,
      'exclusive': exclusive,
      'queue': queue,
      'mask': mask,
      'in': blendIn,
      'out': blendOut,
    });
    return live[next] = ActionHandle._(this, state);
  }

  String slot(ActionHandle h) => r.p.actions[h.name]!.def.slot;
  String group(ActionHandle h) => r.p.slots[slot(h)]!.d['group'] ?? slot(h);
  void status(ActionHandle h, ActionStatus s, {double offset = 0}) {
    if (h.finished) return;
    h._m['status'] = s.name;
    r.signal(slot(h), h.name, s.name, action: h.id, offset: offset);
    if (h.finished) {
      r.events.cancel(slot(h), r.now + offset, action: h.id, reason: s.name);
      live.remove(h.id);
      active.removeWhere((k, v) => identical(v, h));
    }
  }

  void resolve() {
    final sorted = live.values.toList()
      ..sort(
        (a, b) => a.priority == b.priority
            ? a.id.compareTo(b.id)
            : b.priority.compareTo(a.priority),
      );
    for (final h in sorted) {
      if (h._m['cancel'] == true) status(h, ActionStatus.cancelled);
    }
    for (final h in sorted) {
      if (h.finished) continue;
      final m = h._m;
      if (h.status == ActionStatus.requested ||
          h.status == ActionStatus.queued) {
        final conflicts = active.values
            .where(
              (b) =>
                  group(h) == group(b) || m['exclusive'] || b._m['exclusive'],
            )
            .toList();
        if ((h.status == ActionStatus.queued &&
                m['expires'] <= r.now + 1e-10) ||
            conflicts.any(
              (b) => b.priority >= h.priority || !b._m['interruptible'],
            )) {
          if (m['expires'] > r.now + 1e-10) {
            m['status'] = 'queued';
          } else {
            status(h, ActionStatus.rejected);
          }
          continue;
        }
        // Acquire the chosen track before retiring an incumbent. The next
        // simulation tick retries an outstanding load with the old pose.
        final clip = h._section.clip;
        if (r.loading[clip]?.failure case final Object failure) {
          r.loading.remove(clip);
          r.warnings.add('Rejected ${h.name}: $failure');
          status(h, ActionStatus.rejected);
          continue;
        }
        r.take(clip);
        for (final b in conflicts) {
          status(b, ActionStatus.interrupted);
        }
        active[slot(h)] = h;
        final state = r.state(r.p.slots[slot(h)]!);
        state.held = conflicts.isEmpty || state.last == null
            ? null
            : (PoseBuffer(r.p.rig)..copyFrom(state.last!));
        status(h, ActionStatus.playing);
      }
      if (m['stop'] == true && h.status != ActionStatus.blendingOut) {
        r.events.cancel(slot(h), r.now, action: h.id, reason: 'stop');
        fade(h, 0);
      }
      if (h.status == ActionStatus.blendingOut) continue;
      if (m['pause'] != null) m['status'] = m['pause'] ? 'paused' : 'playing';
      if (m['jump'] != null) {
        change(h, m.remove('jump'), 0);
      }
    }
  }

  void fade(ActionHandle h, double dt) {
    h._m.addAll({'outAge': 0.0, 'startWeight': h.weight});
    status(h, ActionStatus.blendingOut, offset: dt);
    if (h._m['out'] == 0) status(h, ActionStatus.completed, offset: dt);
  }

  void change(ActionHandle h, String to, double dt) {
    r.events.cancel(slot(h), r.now + dt, action: h.id, reason: 'section');
    h._m.addAll({'section': to, 'time': 0.0, 'loop': 0});
    r.signal(slot(h), to, 'section', action: h.id, offset: dt);
  }

  void advance(ActionHandle h, double dt) {
    final m = h._m, a = r.p.actions[h.name]!.def;
    if (h.status == ActionStatus.paused) return;
    double used = 0;
    var pathSoFar = const RootMotionDelta();
    int budget = 1024;
    do {
      if (--budget < 0) _bad(h.name, 'section iteration budget');
      if (h.status == ActionStatus.blendingOut) {
        m['outAge'] += dt - used;
        m['weight'] =
            m['startWeight'] * (1 - r.p.ease(a.easing, m['outAge'] / m['out']));
        if (m['outAge'] + 1e-10 >= m['out']) {
          status(
            h,
            ActionStatus.completed,
            offset:
                used + max(0.0, (m['out'] - m['outAge'] + dt - used) as double),
          );
        }
        break;
      }
      final section = h._section, rate = section.rate * m['rate'];
      final slice = min(dt - used, (section.length - m['time']) / rate);
      final double old = m['time'];
      m['age'] += slice;
      m['time'] = min(section.length, old + slice * rate);
      m['weight'] = m['in'] == 0 ? 1.0 : r.p.ease(a.easing, m['age'] / m['in']);
      final clip = r.take(section.clip);
      r.events.scan(
        node: a.slot,
        clip: clip.id,
        from: old,
        to: m['time'],
        at: r.now + used,
        dt: slice,
        length: section.length,
        loop: false,
        events: [
          ...?section.d['events'],
          if (a.inherit && section.d['suppress'] != true)
            ..._markers(clip, section.start, section.length),
        ],
        action: h.id,
        weight: (bone) =>
            r.influence(r.p.slots[a.slot]!, bone) *
            h.weight *
            maskWeight(h, bone),
      );
      if (r.p.slots[a.slot]!.d['root'] == true) {
        final node = r.p.slots[a.slot]!;
        final axes = node.d['axes'] ?? _rootAxes;
        final path = _rootDelta(
          clip,
          section.start,
          section.length,
          old,
          m['time'],
        );
        final root = _weightedRoot(path, r.roots, node.i * 3) * h.weight;
        pathSoFar = pathSoFar.followedBy(
          RootMotionDelta(
            x: axes.contains('horizontal') ? root.x : 0,
            z: axes.contains('horizontal') ? root.z : 0,
            y: axes.contains('vertical') ? root.y : 0,
            yaw: axes.contains('yaw') ? root.yaw : 0,
          ),
        );
      }
      used += slice;
      if (m['time'] + 1e-10 < section.length) break;
      final release = m['release'] == true;
      if (!release && m['next'] == null && m['loop'] + 1 < section.loops) {
        m['loop']++;
        m['time'] = 0.0;
      } else {
        final tokens = <int>{};
        String? next = m.remove('next');
        if (release) {
          next ??= section.d['release'];
          m.remove('release');
        }
        if (next == null &&
            section.d['when'] != null &&
            section.guard(r.input, (
              time: section.length,
              phase: 1.0,
              remaining: 0.0,
              markers: <String>{},
            ), tokens)) {
          next = section.d['alternative'];
          r.input.used.addAll(tokens);
        }
        next ??= section.d['next'];
        if (next == null) {
          fade(h, used);
        } else {
          change(h, next, used);
        }
      }
    } while (used < dt - 1e-10 && !h.finished);
    r.proposal = r.proposal + pathSoFar;
  }

  BoneMask? mask(ActionHandle h) =>
      r.p.masks[h._m['mask'] ?? r.p.slots[slot(h)]!.d['mask']];
  double maskWeight(ActionHandle h, String? bone) =>
      bone == null ? 1 : mask(h)?.weights[r.boneIndex(bone)] ?? 1;
  void compose(_Node n, PoseBuffer out, double dt) {
    final s = r.state(n), h = active[n.id];
    out.copyFrom(r.pose(n.refs.values.first));
    if (h != null) {
      final a = h._section;
      r.sample('slot/${n.id}', a.clip, a.start + h._m['time'], r.aux);
      final additive = n.d['additive'] == true;
      final selected = mask(h);
      if (s.held != null &&
          h.status != ActionStatus.blendingOut &&
          h.weight < 1) {
        r.layers.apply(
          out,
          r.aux,
          1,
          mask(h),
          reference: additive ? r.rest : null,
        );
        // Preserve the outgoing result only where the old or new
        // overlay has authored channels. Legs and other unselected bones
        // keep the live base, even during a second interruption.
        final held = s.held!;
        for (int j = 0; j < out.jointCount; j++) {
          if (selected == null || selected.weights[j] > 0) {
            held.authoredChannels[j] |= r.aux.authoredChannels[j];
          }
        }
        r.layers.apply(out, held, 1 - h.weight, null);
      } else {
        s.held = null;
        r.layers.apply(
          out,
          r.aux,
          h.weight,
          mask(h),
          reference: additive ? r.rest : null,
        );
      }
    } else {
      s.held = null;
    }
    s.remember(r.p.rig, out, dt);
    // Keep the full transform, but record only the channels owned by
    // this slot for subsequent replacements. Never change the live pose.
    final channels = s.last!.authoredChannels;
    final selected = h == null ? null : mask(h);
    for (int j = 0; j < out.jointCount; j++) {
      channels[j] =
          s.held?.authoredChannels[j] ??
          (h == null || (selected != null && selected.weights[j] == 0)
              ? 0
              : r.aux.authoredChannels[j]);
    }
  }

  GraphData save() => {
    'next': next,
    'live': [for (final h in live.values) h._m],
  };
  void load(GraphData m, {bool reuse = false}) {
    final previous = {...live};
    live.clear();
    active.clear();
    next = m['next'];
    for (final item in m['live']) {
      final d = _map(item, 'action');
      final h = reuse
          ? previous[d['id']] ?? ActionHandle._(this, d)
          : ActionHandle._(this, d);
      if (!identical(h._m, d)) {
        h._m
          ..clear()
          ..addAll(d);
      }
      r.p.mask(d['mask']);
      _positive(d['rate'], 'action.rate');
      for (final key in ['time', 'age', 'weight', 'in', 'out', 'expires']) {
        _positive(d[key], 'action.$key', zero: true);
      }
      if (h.weight > 1 || h.id <= 0 || d['loop'] is! int || d['loop'] < 0) {
        _bad('action', 'invalid timeline');
      }
      if (r.p.actions[h.name]?.sections[h.section] == null ||
          h.finished ||
          h.id > next ||
          live.containsKey(h.id) ||
          h.progress < 0 ||
          h.progress > 1) {
        _bad('snapshot.actions', 'invalid handle');
      }
      live[h.id] = h;
      if (h.status.index >= ActionStatus.playing.index) {
        if (active.values.any(
          (other) =>
              group(h) == group(other) ||
              d['exclusive'] ||
              other._m['exclusive'],
        )) {
          _bad('action', 'conflicting groups');
        }
        active[slot(h)] = h;
      }
    }
  }
}
