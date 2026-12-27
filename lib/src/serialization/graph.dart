part of '../core/lifecycle.dart';

String _digest(Object data) =>
    motionSha256Hex(utf8.encode(canonicalMotionJsonEncode(data)));
GraphData _encodeGraph(AnimationGraph g, {bool export = true}) {
  dynamic visit(dynamic v, String path) {
    if (v is Function) {
      if (export) _bad(path, 'use a named predicate to export');
      return 'dart/${identityHashCode(v)}';
    }
    if (v is List) {
      return [for (int i = 0; i < v.length; i++) visit(v[i], '$path[$i]')];
    }
    if (v is Map) {
      return {
        for (final e in v.entries)
          e.key as String: visit(e.value, '$path.${e.key}'),
      };
    }
    return v;
  }

  final nodes = g.nodes.toList()..sort((a, b) => a.id.compareTo(b.id));
  return {
    'version': 1,
    'id': g.id,
    'rig': g.skeletonFingerprint,
    'output': g.output,
    'parameters': (g.inputs.map((e) => e.toJson()).toList()
      ..sort((a, b) => a['key'].compareTo(b['key']))),
    'names':
        (g.parameterSchema
            .where((k) => !g.inputs.any((p) => p.key == k))
            .toList()
          ..sort()),
    'nodes': [for (final n in nodes) visit(n.toJson(), 'nodes.${n.id}')],
    'groups': {for (final group in g.groups) group.id: group.data},
    'masks': g.masks,
    'actions': [
      for (final a
          in (g.actions.toList()..sort((a, b) => a.id.compareTo(b.id))))
        visit(a.toJson(), 'actions.${a.id}'),
    ],
  };
}

AnimationGraph _decodeGraph(GraphData json, GraphRegistry registry) {
  var m = json;
  if (m['version'] == 0 && registry.migrations.containsKey(0)) {
    m = registry.migrations[0]!(_copy(m));
  }
  if (m['version'] != 1) _bad('version', 'unsupported graph version');
  _fields(
    m,
    'version id rig output parameters names nodes groups masks actions',
    'graph',
  );
  final nodes = _list(m['nodes'], 'nodes');
  if (nodes.length > 8192) _bad('nodes', 'limit');
  final groups = <SyncGroup>[];
  for (final e in _map(m['groups'] ?? {}, 'groups').entries) {
    final d = _map(e.value, e.key);
    _fields(
      d,
      'markers distance hysteresis priorities followers strideScale minScale maxScale',
      e.key,
    );
    groups.add(
      SyncGroup(
        e.key,
        markers: List<String>.from(d['markers']),
        distance: d['distance'] ?? false,
        hysteresis: _num(d['hysteresis'] ?? .1, e.key),
        priorities: Map<String, int>.from(d['priorities'] ?? {}),
        followers: List<String>.from(d['followers'] ?? []),
        strideScale: d['strideScale'],
        minScale: _num(d['minScale'] ?? .5, e.key),
        maxScale: _num(d['maxScale'] ?? 1.5, e.key),
      ),
    );
  }
  return AnimationGraph(
    id: _id(m['id'], 'id'),
    skeletonFingerprint: m['rig'],
    output: m['output'],
    parameterSchema: List<String>.from(m['names'] ?? []),
    inputs: [
      for (final s in m['parameters'] ?? [])
        Parameter.fromJson(_map(s, 'parameters')),
    ],
    nodes: [for (final n in nodes) PoseNode.fromJson(_map(n, 'nodes'))],
    groups: groups,
    masks: Map<String, Object>.from(m['masks'] ?? {}),
    actions: [
      for (final a in m['actions'] ?? []) Montage.fromJson(_map(a, 'actions')),
    ],
  );
}

// An instance has at most one unresolved proposal. Preserve the mutable
// history in reusable typed storage for its lifetime, without flattening
// every joint twice into the public JSON checkpoint format each tick.
final class _RollbackPose {
  _RollbackPose(int count)
    : translations = Float64List(3 * count),
      rotations = Float64List(4 * count),
      scales = Float64List(3 * count),
      channels = Uint8List(count);

  final Float64List translations, rotations, scales;
  final Uint8List channels;

  _RollbackPose capture(PoseBuffer value) {
    translations.setAll(0, value.translations);
    rotations.setAll(0, value.rotations);
    scales.setAll(0, value.scales);
    channels.setAll(0, value.authoredChannels);
    return this;
  }

  PoseBuffer restore(SkeletonDefinition rig, PoseBuffer? reuse) {
    final result = reuse ?? PoseBuffer(rig);
    result.translations.setAll(0, translations);
    result.rotations.setAll(0, rotations);
    result.scales.setAll(0, scales);
    result.authoredChannels.setAll(0, channels);
    return result;
  }
}

extension _RuntimeSave on _Runtime {
  // Local rollback also preserves the identity of issued handles. Serialized
  // checkpoints never include object references.
  GraphData save({bool transaction = false}) => {
    if (transaction) 'handles': {...actions.live},
    ...(_copy({
          'now': now,
          'inputs': input.save(),
          'groups': groups,
          'actions': actions.save(),
          'contacts': contacts,
          'curves': curves,
          'events': events.windows,
          'watermark': events.watermark,
          'crossed': {for (final e in crossed.entries) e.key: e.value.toList()},
          'states': {for (final n in p.order) n.id: _stateSave(n, transaction)},
        })
        as GraphData),
  };
  GraphData _stateSave(_Node n, bool transaction) {
    final s = state(n);
    return {
      'type': n.type,
      // Keep ring contents out of the hot rollback and trace paths.
      // Host observation is read-only during graph evaluation.
      'data': !transaction && s.trajectory != null
          ? {...s.data, 'recordedHistory': s.trajectory!.save()}
          : s.data,
      'links': s.links,
      'interval': s.interval,
      'weight': weights[n.i],
      if (s.ext != null) 'ext': s.ext!.save(),
      if (s.last != null)
        'last': transaction
            ? (s.savedLast ??= _RollbackPose(p.rig.jointCount)).capture(s.last!)
            : _pack(s.last!),
      if (s.previous != null)
        'previous': transaction
            ? (s.savedPrevious ??= _RollbackPose(
                p.rig.jointCount,
              )).capture(s.previous!)
            : _pack(s.previous!),
      if (s.held != null)
        'held': transaction
            ? (s.savedHeld ??= _RollbackPose(p.rig.jointCount)).capture(s.held!)
            : _pack(s.held!),
      if (s.decay != null) 'decay': s.decay!.save(),
    };
  }

  void load(GraphData m, {bool rollback = false}) {
    if (!rollback) {
      _fields(
        m,
        'now inputs groups actions contacts curves events watermark crossed states',
        'checkpoint.runtime',
      );
      for (final e in _map(m['groups'], 'groups').entries) {
        if (!p.groups.containsKey(e.key) ||
            p.byId[e.value['leader']]?.d['sync'] != e.key) {
          _bad(e.key, 'invalid group or leader');
        }
        _num(e.value['phase'], e.key);
      }
      for (final w in _map(m['events'], 'events').values) {
        if (!p.byId.containsKey(w['node']) || w['kind'] != 'begin') {
          _bad('checkpoint.events', 'invalid window');
        }
        if (w['bone'] != null) _joint(p.rig, w['bone']);
      }
      if (m['watermark'] is! int || m['watermark'] < 0) {
        _bad('watermark', 'invalid event cursor');
      }
    }
    now = _positive(m['now'], 'checkpoint.time', zero: true);
    input.load(m['inputs']);
    groups
      ..clear()
      ..addAll(_map(m['groups'], 'groups').cast<String, GraphData>());
    contacts
      ..clear()
      ..addAll(Map<String, double>.from(m['contacts']));
    curves
      ..clear()
      ..addAll(Map<String, double>.from(m['curves']));
    crossed
      ..clear()
      ..addAll({
        for (final e in _map(m['crossed'], 'crossed').entries)
          e.key: Set<String>.from(e.value),
      });
    if (rollback) actions.live.addAll(m['handles']);
    actions.load(m['actions'], reuse: rollback);
    _influences.clear();
    events.queue.clear();
    events.seen.clear();
    events.watermark = m['watermark'];
    events.windows
      ..clear()
      ..addAll(_map(m['events'], 'events').cast<String, GraphData>());
    final states = _map(m['states'], 'states');
    if (states.length != p.order.length) {
      _bad('checkpoint', 'node count mismatch');
    }
    for (final n in p.order) {
      final a = _map(states[n.id], n.id), s = state(n);
      if (n.type != a['type']) _bad(n.id, 'incompatible node');
      s.data = _map(a['data'], n.id);
      s.links = Map<String, double>.from(a['links']);
      if (n.type == 'motionMatch' && s.data['database'] != null) {
        final db = matchers[n.id]?.database;
        if (db == null ||
            s.data['database'] != db.fingerprint ||
            s.data['playing'] != null &&
                db._byId[s.data['playing']]?[s.data['flip']] == null) {
          _bad(n.id, 'incompatible database');
        }
      }
      if (!rollback) {
        _fields(
          a,
          'type data links interval weight ext last previous held decay',
          n.id,
        );
        for (final v in s.links.values) {
          _positive(v, n.id, zero: true);
        }
        for (final key in [
          'clock',
          'elapsed',
          'time',
          'age',
          'phase',
          'local',
          'x',
          'y',
          'fade',
        ]) {
          if (s.data.containsKey(key)) _num(s.data[key], 'nodes.${n.id}.$key');
        }
        if (n.machine != null && s.data['state'] != null) {
          for (final key in ['time', 'age']) {
            _positive(s.data[key], n.id, zero: true);
          }
          for (final item in _map(s.data['history'], n.id).entries) {
            if (!n.machine!.paths[item.value]!.contains(item.key)) {
              _bad(n.id, 'invalid history');
            }
          }
          if (s.data['edge'] != null &&
              !n.machine!.states.containsKey(s.data['from'])) {
            _bad(n.id, 'unknown outgoing state');
          }
        }
      }
      if (s.links.keys.any((id) => !n.refs.containsKey(id))) {
        _bad(n.id, 'invalid edge');
      }
      s.interval = _positive(a['interval'], n.id, zero: true);
      weights[n.i] = _positive(a['weight'], n.id, zero: true);
      if (n.machine != null &&
          s.data['state'] != null &&
          (!n.machine!.states.containsKey(s.data['state']) ||
              (s.data['edge'] != null &&
                  !n.machine!.edges.containsKey(s.data['edge'])))) {
        _bad(n.id, 'invalid state');
      }
      if (n.type == 'clip' && s.data['clock'] != null) {
        _num(s.data['clock'], n.id);
      }
      PoseBuffer? read(String key, PoseBuffer? reuse) {
        final value = a[key];
        if (value == null) return null;
        if (rollback && value is _RollbackPose) {
          return value.restore(p.rig, reuse);
        }
        return _unpack(p.rig, value);
      }

      s.last = read('last', s.last);
      s.previous = read('previous', s.previous);
      s.held = read('held', s.held);
      s.ext?.restore(a['ext']);
      s.decay = null;
      if (a['decay'] != null) {
        final d = a['decay'];
        final decay = n.type == 'motionMatch'
            ? InertialDecay(
                _unpack(p.rig, d['source']),
                d['previous'] == null ? null : _unpack(p.rig, d['previous']),
                d['interval'],
                _num(n.d['inertia'], n.id),
              )
            : n.machine!.decay(
                n.machine!.edges[s.data['edge']]!,
                _unpack(p.rig, d['source']),
                d['previous'] == null ? null : _unpack(p.rig, d['previous']),
                d['interval'],
              );
        decay._velocityReady = d['ready'];
        if (d['start'] != null) decay._start = _unpack(p.rig, d['start']);
        decay.velocity.setAll(0, List<double>.from(d['velocity']));
        decay.offset.setAll(0, List<double>.from(d['offset']));
        s.decay = decay;
      }
    }
  }

  void pinRestored() {
    for (final n in p.order) {
      if (weights[n.i] <= 0) continue;
      if (n.type == 'clip') take(n.d['clip']);
      if (n.type == 'motionMatch' && state(n).data['playing'] != null) {
        take(state(n).data['playing']);
      }
      if (n.type == 'layers') {
        for (final l in n.d['layers']) {
          if (![null, 'rest', 'delta'].contains(l['reference'])) {
            take(l['reference']);
          }
        }
      }
    }
    for (final h in actions.active.values) {
      take(h._section.clip);
    }
  }
}
