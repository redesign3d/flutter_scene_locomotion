part of '../core/lifecycle.dart';

class _Node {
  _Node(this.spec, this.i);
  final PoseNode spec;
  final int i;
  String get id => spec.id;
  String get type => spec.type;
  GraphData get d => spec.data;
  final refs = <String, _Node>{};
  final consumers = <_Node>[];
  late int slot, last;
  BlendMesh? mesh;
  List<MapEntry<String, double>>? line;
  _Machine? machine;
  ExtensionFactory? factory;
  double start = 0, length = 0;
  final scalars = <String, double Function(_Inputs)>{};
  final rates = <String, double>{};
}

class _Plan {
  _Plan(
    this.g,
    this.rig,
    AnimationParameters args,
    Iterable<MotionClip> takes,
    this.library,
    GraphRegistry registry,
    int limit,
  ) : registry = GraphRegistry(
        nodes: Map.unmodifiable(registry.nodes),
        predicates: Map.unmodifiable(registry.predicates),
        easing: Map.unmodifiable(registry.easing),
        migrations: Map.unmodifiable(registry.migrations),
      ) {
    if (g.nodes.length > 8192 || g.inputs.length > 4096) {
      _bad(g.id, 'excessive graph');
    }
    if (library != null) rig.requireCompatible(library!.skeleton);
    params = List.unmodifiable(
      g.inputs.toList()..sort((a, b) => a.key.compareTo(b.key)),
    );
    for (final s in params) {
      if (s.kind == ParameterKind.trigger && s.initial != false) {
        _bad(s.key, 'trigger must default to false');
      }
      indices[s.key] = defaults.length;
      s.check(s.initial);
      final value = s.check(
        args.values.containsKey(s.key) ? args.values[s.key] : s.initial,
      );
      if (s.kind == ParameterKind.trigger && value != false) {
        _bad(s.key, 'trigger cannot be initially armed');
      }
      defaults.add(value);
    }
    for (final c in takes) {
      if (clips.containsKey(c.id) || library?.contains(c.id) == true) {
        _bad(c.id, 'duplicate take');
      }
      validateMotionClip(c, skeleton: rig);
      final bytes = MotionClipCodec.encode(c);
      clips[c.id] = MotionClipCodec.decode(bytes, skeleton: rig);
      hashes[c.id] = motionSha256Hex(bytes);
    }
    for (final e in g.masks.entries) {
      masks[e.key] = BoneMask.resolve(rig, e.value);
    }
    for (final group in g.groups) {
      if (groups.containsKey(group.id)) _bad(group.id, 'duplicate sync group');
      groups[group.id] = group.data;
    }
    for (final m in g.actions) {
      if (actions.containsKey(m.id)) _bad(m.id, 'duplicate montage');
      actions[m.id] = _Asset(this, m);
    }
    final specs = <String, PoseNode>{};
    for (final s in g.nodes) {
      if (specs.containsKey(s.id)) _bad(s.id, 'duplicate node');
      specs[_id(s.id, 'nodes')] = s;
    }
    if (specs.length > 8192 || params.length > 4096) {
      _bad(g.id, 'excessive graph');
    }
    final stack = <String>[];
    _Node visit(String id) {
      if (stack.contains(id)) _bad(id, 'cycle ${[...stack, id].join(" -> ")}');
      if (stack.length > 256) _bad(id, 'pose path too deep');
      if (byId.containsKey(id)) return byId[id]!;
      final s = specs[id] ?? _bad(id, 'missing pose from $stack');
      stack.add(id);
      final refs = <String, _Node>{};
      for (final ref in _refs(s)) {
        refs[ref] = visit(ref);
      }
      stack.removeLast();
      final n = _Node(s, order.length)..last = order.length;
      n.refs.addAll(refs);
      for (final dep in refs.values) {
        dep.last = n.i;
        dep.consumers.add(n);
      }
      _compile(n);
      order.add(n);
      return byId[id] = n;
    }

    if (g.output != null) visit(g.output!);
    if (order.length != specs.length) {
      _bad(
        'output',
        'unreachable ${specs.keys.toSet().difference(byId.keys.toSet())}',
      );
    }
    final ends = <int>[];
    for (final n in order) {
      int k = ends.indexWhere((v) => v < n.i);
      if (k < 0) {
        k = ends.length;
        ends.add(n.last);
      } else {
        ends[k] = n.last;
      }
      n.slot = k;
    }
    count = ends.length;
    // Include the four presentation poses, composition scratch, and worst-case
    // retained history. Each PoseBuffer also owns its decomposition scratch.
    // Charge one extra full pose per history node for the three compact
    // transaction copies (3 * 81 bytes/joint, no decomposition scratch).
    final history = order.fold<int>(
      0,
      (sum, n) =>
          sum +
          (n.machine != null || n.type == 'motionMatch'
              ? 7
              : n.type == 'slot'
              ? 4
              : 0),
    );
    if ((count + 8 + history) * (rig.jointCount * 384 + 640) + extensionBytes >
        limit) {
      _bad(g.id, 'scratch budget exceeded');
    }
    for (final a in actions.values) {
      if (!slots.containsKey(a.def.slot)) {
        _bad(a.def.id, 'unbound slot ${a.def.slot}');
      }
    }
    for (final n in order) {
      if (n.type == 'clip' && n.d['sync'] != null) {
        final s = groups[n.d['sync']] ?? _bad(n.id, 'unknown sync group');
        if (s['distance'] == true) _positive(n.d['stride'], n.id);
      }
    }
    for (final e in groups.entries) {
      _validateSync(this, e.key, e.value);
    }
    fingerprint = _digest(_encodeGraph(g, export: false));
    catalog = _digest(hashes);
  }
  final AnimationGraph g;
  final SkeletonDefinition rig;
  final MotionLibrary? library;
  final GraphRegistry registry;
  late final List<Parameter> params;
  late final int count;
  late final String fingerprint, catalog;
  int extensionBytes = 0;
  final defaults = <dynamic>[];
  final indices = <String, int>{};
  final byId = <String, _Node>{}, slots = <String, _Node>{};
  final order = <_Node>[];
  final clips = <String, MotionClip>{};
  final masks = <String, BoneMask>{};
  final groups = <String, GraphData>{};
  final actions = <String, _Asset>{};
  final hashes = <String, String>{};
  int param(String k) => indices[k] ?? _bad('parameters.$k', 'undeclared');
  int numeric(String k) {
    final i = param(k);
    if (defaults[i] is! num) _bad(k, 'expected numeric input');
    return i;
  }

  double Function(_Inputs) scalar(dynamic v, String path) {
    if (v is String) {
      final k = numeric(v);
      return (i) => (i.values[k] as num).toDouble();
    }
    final d = _num(v, path);
    return (i) => d;
  }

  void mask(dynamic k) {
    if (k != null && !masks.containsKey(k)) _bad('mask', 'unknown $k');
  }

  double duration(String id) {
    if (clips.containsKey(id)) return clips[id]!.duration;
    final e = library?.entryFor(id) ?? _bad('clips.$id', 'missing take');
    hashes[id] = e.contentId;
    return e.duration;
  }

  double ease(String? name, double x) {
    final t = x.clamp(0.0, 1.0);
    if (name == null || name == 'linear') return t;
    if (name == 'smooth') return t * t * (3 - 2 * t);
    final f = registry.easing[name] ?? _bad('easing', 'unknown $name');
    return _num(f(t), name).clamp(0.0, 1.0);
  }

  Iterable<String> _refs(PoseNode s) sync* {
    final d = s.data, k = s.id;
    Iterable<String> names(dynamic a) => _list(a, k).map((v) => _id(v, k));
    switch (s.type) {
      case 'motionMatch':
        yield _id(d['fallback'], k);
      case 'clip':
        break;
      case 'blend':
        yield* (_map(d['weights'], k).keys.toList()..sort());
      case 'select':
        yield* names(
          _map(d['cases'], k).values.cast<String>().toList()..sort(),
        );
        if (d['fallback'] != null) yield _id(d['fallback'], k);
      case 'space1':
      case 'space2':
        yield* (_map(d['points'], k).keys.toList()..sort());
      case 'machine':
        yield* (_map(d['states'], k).values.cast<String>().toList()..sort());
      case 'layers':
        yield _id(d['base'], k);
        for (final l in _list(d['layers'], k)) {
          yield _id(l['input'], k);
        }
      case 'slot':
      case 'cache':
      case 'subgraph':
        yield _id(d['base'], k);
      default:
        yield* names(d['inputs'] ?? []);
    }
  }

  void _compile(_Node n) {
    final d = n.d, k = 'nodes.${n.id}';
    for (final key in ['root', 'additive', 'heading', 'wrap']) {
      if (d.containsKey(key) && d[key] is! bool) {
        _bad('$k.$key', 'expected boolean');
      }
    }
    void fields(String s) => _fields(d, s, k);
    switch (n.type) {
      case 'motionMatch':
        fields(
          'fallback interval horizon hold threshold cooldown reward inertia tags exclude subsets root weights',
        );
        for (final name in [
          'interval',
          'horizon',
          'hold',
          'threshold',
          'cooldown',
          'reward',
          'inertia',
        ]) {
          _positive(d[name], k, zero: name != 'interval' && name != 'horizon');
        }
        for (final key in ['tags', 'exclude', 'subsets']) {
          if (d[key] != null) {
            for (final v in _list(d[key], k)) {
              _id(v, k);
            }
          }
        }
        for (final e in _map(d['weights'], k).entries) {
          if (!FeatureSchema.groups.contains(e.key)) {
            _bad(k, 'unknown cost term');
          }
          _positive(e.value, k, zero: true);
        }
      case 'clip':
        fields(
          'clip start end phase mode rate inactive sync stride events threshold root',
        );
        final duration = this.duration(_id(d['clip'], k));
        n.start = _positive(d['start'] ?? 0, k, zero: true);
        final end = _num(d['end'] ?? duration, k);
        n.length = end - n.start;
        if (n.length <= 0 ||
            end > duration ||
            !['loop', 'once', 'hold'].contains(d['mode'] ?? 'loop') ||
            ![
              'reset',
              'advance',
              'freeze',
            ].contains(d['inactive'] ?? 'freeze')) {
          _bad(k, 'invalid range or mode');
        }
        if (_positive(d['phase'] ?? 0, k, zero: true) > 1 ||
            _positive(d['threshold'] ?? 0, k, zero: true) > 1) {
          _bad(k, 'invalid phase or threshold');
        }
        n.scalars['rate'] = scalar(d['rate'] ?? 1, k);
        _validateEvents(d['events'] ?? [], n.length, k, rig);
      case 'blend':
        if (n.refs.isEmpty) _bad(k, 'empty blend');
        for (final id in n.refs.keys) {
          n.scalars[id] = scalar(d['weights'][id], k);
        }
        fields('weights');
      case 'select':
        fields('key cases fallback fade fades easing');
        final s = params[param(d['key'])];
        final values = s.kind == ParameterKind.boolean
            ? ['true', 'false']
            : s.choices;
        if (values.isEmpty ||
            values.any((x) => d['cases'][x] == null && d['fallback'] == null)) {
          _bad(k, 'uncovered selector');
        }
        for (final f in [d['fade'] ?? 0, ..._map(d['fades'] ?? {}, k).values]) {
          _positive(f, k, zero: true);
        }
        ease(d['easing'], 0);
      case 'space1':
      case 'space2':
        fields('points x y rates mapping filter wrap heading');
        if (n.refs.isEmpty) _bad(k, 'no samples');
        n.scalars['x'] = scalar(_id(d['x'], k), k);
        _positive(d['filter'] ?? 0, k, zero: true);
        for (final e in _map(d['rates'] ?? {}, k).entries) {
          if (!n.refs.containsKey(e.key)) _bad(k, 'rate outside space');
          n.rates[e.key] = _positive(e.value, k);
        }
        final points = _map(d['points'], k);
        if (n.type == 'space1') {
          n.line =
              points.entries
                  .map((e) => MapEntry(e.key, _num(e.value, k)))
                  .toList()
                ..sort((a, b) => a.value.compareTo(b.value));
          if (n.line!.map((e) => e.value).toSet().length != n.refs.length) {
            _bad(k, 'duplicate positions');
          }
          double prev = double.negativeInfinity;
          for (final pair in d['mapping'] ?? []) {
            if (pair is! List ||
                pair.length != 2 ||
                _num(pair.first, k) <= prev) {
              _bad(k, 'axis must increase');
            }
            prev = _num(pair[0], k);
            _num(pair[1], k);
          }
        } else {
          n.scalars['y'] = scalar(_id(d['y'], k), k);
          n.mesh = BlendMesh({
            for (final e in points.entries)
              e.key: _list(e.value, k).map((x) => _num(x, k)).toList(),
          }, heading: d['heading'] ?? false);
        }
      case 'machine':
        fields('states entry parents initial history resume terminal edges');
        n.machine = _Machine(this, n);
      case 'layers':
        fields('base layers');
        int i = 0;
        for (final l in _list(d['layers'], k)) {
          _fields(
            _map(l, k),
            'input weight mask curve component events reference frame',
            k,
          );
          mask(l['mask']);
          n.scalars['$i'] = scalar(l['weight'] ?? 1, k);
          i++;
          final ref = l['reference'];
          if (ref != null && ref != 'rest' && ref != 'delta') {
            final length = duration(ref);
            if (l['frame'] != null &&
                _positive(l['frame'], k, zero: true) > length) {
              _bad(k, 'bad reference frame');
            }
          }
        }
      case 'slot':
        fields('base mask group root additive axes');
        if (d['axes'] != null &&
            (d['root'] != true ||
                _list(d['axes'], k).any((a) => !_rootAxes.contains(a)))) {
          _bad(k, 'invalid root axes');
        }
        mask(d['mask']);
        _id(d['group'] ?? n.id, k);
        slots[n.id] = n;
      case 'cache':
      case 'subgraph':
        fields('base');
      default:
        fields('inputs config');
        final f = registry.nodes[n.type];
        if (f == null || !RegExp(r'@\d+$').hasMatch(n.type)) {
          _bad(k, 'unknown version ${n.type}');
        }
        final config = _map(d['config'] ?? {}, k);
        _fields(config, f.fields.join(' '), k);
        if (f.inputs != n.refs.length || f.bytes < 0) {
          _bad(k, 'pose ports or budget');
        }
        f.validate(config, rig);
        extensionBytes += f.bytes;
        n.factory = f;
    }
  }

  GraphData describe() => {
    'fingerprint': fingerprint,
    'buffers': count,
    'nodes': [
      for (final n in order)
        {
          'id': n.id,
          'type': n.type,
          'slot': n.slot,
          'first': n.i,
          'last': n.last,
          'inputs': n.refs.keys.toList(),
        },
    ],
  };
}
