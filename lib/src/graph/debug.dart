part of '../core/lifecycle.dart';

/// Immutable view of one completed simulation step. Scrubbing only copies
/// poses and never restores, advances or dispatches events from the live actor.
final class InspectionFrame {
  InspectionFrame._(
    this.step,
    GraphData data,
    this._source,
    PoseBuffer pose,
    List<double> heat,
  ) : data = _freeze(data),
      heat = List.unmodifiable(heat),
      _finalPose = PoseBuffer(pose.skeleton)..copyFrom(pose);
  final int step;
  final GraphData data;
  final List<double> heat;
  final PoseBuffer _source, _finalPose;

  /// Use [source] to inspect the animation before host corrections.
  void copyPose(PoseBuffer out, {bool source = false}) =>
      out.copyFrom(source ? _source : _finalPose);
}

/// Opt-in recorder. Attaching a second recorder to the same actor is an error.
/// Capacity bounds retained simulation steps, including source and final poses.
/// Detached recorders keep their frames until [clear] or garbage collection.
final class AnimationDebugger {
  AnimationDebugger(this.instance, {this.capacity = 240, this.seed = 0}) {
    instance._idle('debugger');
    if (instance.debugger != null) {
      throw StateError('Debugger already attached');
    }
    if (capacity <= 0 || capacity > 65536) {
      throw RangeError.range(capacity, 1, 65536);
    }
    _ring = List.filled(capacity, null);
    _plan = instance.graph._plan;
    instance._r.recorder = this;
  }

  final AnimationInstance instance;
  final int capacity, seed;
  late _Plan _plan;
  late final List<InspectionFrame?> _ring;
  int _head = 0, _length = 0;
  bool _enabled = false;
  final _misses = <String>{};
  final _guards = <GraphData>[],
      _intervals = <GraphData>[],
      _commands = <GraphData>[],
      _anchors = <GraphData>[];
  final _host = <String, dynamic>{};
  GraphData? _input;
  PoseBuffer? _source;
  bool _suppress = false;
  int _samplePhase = 0;
  int get length => _length;
  List<String> get waitingFor => List.unmodifiable(_misses);

  /// Index zero is the oldest retained frame.
  InspectionFrame operator [](int index) {
    if (index < 0 || index >= _length) throw RangeError.index(index, this);
    return _ring[(_head - _length + index) % capacity]!;
  }

  /// Record a small replayable collision, physics or external input result.
  /// Supply only public scalar data, labels and vectors.
  void host(String key, Object? value) {
    if (!_enabled && !(instance.quality?.settings.diagnostics ?? true)) return;
    validateMotionJsonValue(value, fieldPath: 'host');
    _host[_id(key, 'host')] = _copy(value);
  }

  /// Record measured solver residuals in metres.
  void solver(String name, SolveResult result) {
    host(name, {
      'residual': result.error,
      'limited': result.limited,
      'iterations': result.iterations,
    });
  }

  void _command(GraphData entry) {
    if (instance.quality?.settings.diagnostics ?? true) _commands.add(entry);
  }

  void _begin(double dt, double distance) {
    _enabled = instance.quality?.settings.diagnostics ?? true;
    if (!_enabled) {
      _discard();
      return;
    }
    if (_length > 0 && this[_length - 1].step != instance.stepCount) {
      final pending = [..._commands], outcomes = {..._host};
      clear();
      _commands.addAll(pending);
      _host.addAll(outcomes);
    }
    _retry();
    // resolve advances the policy before the debugger receives the frame.
    _samplePhase = instance.quality?._phase ?? 0;
    final i = instance._r.input;
    _input = {
      'dt': dt,
      'distance': distance,
      'writes': {
        for (final e in i.pending.entries) i.p.params[e.key].key: e.value,
      },
      'held': {for (final e in i.held.entries) i.p.params[e.key].key: e.value},
      'actions': _commands,
      if (instance._r.matchers.isNotEmpty) 'queries': instance.matchInputs(),
    };
  }

  void _retry() {
    _guards.clear();
    _intervals.clear();
    _anchors.clear();
  }

  void _guard(
    String node,
    String id,
    String from,
    String outcome, {
    bool queued = false,
    String? interrupted,
  }) {
    if (_enabled) {
      _guards.add({
        'node': node,
        'id': id,
        'from': from,
        'outcome': outcome,
        'queued': queued,
        'interrupted': ?interrupted,
      });
    }
  }

  void _interval(
    String node,
    String clip,
    double from,
    double to,
    bool leader,
  ) {
    if (_enabled) {
      _intervals.add({
        'node': node,
        'clip': clip,
        'from': from,
        'to': to,
        'leader': leader,
      });
    }
  }

  void _anchor(FootState foot) {
    if (_enabled) _anchors.add({...foot.toJson(), 'joint': foot.joint});
  }

  void _miss() {
    if (_enabled) _misses.addAll(instance._r.loading.keys);
  }

  void _beforeHost(PoseBuffer pose, bool suppress) {
    if (!_enabled) return;
    _source = PoseBuffer(pose.skeleton)..copyFrom(pose);
    _suppress = suppress;
  }

  void _finish() {
    if (!_enabled) return;
    final a = instance, r = a._r;
    final d = r.trace();
    final heat = List.filled(_plan.rig.jointCount, 0.0);
    for (final n in _plan.order) {
      if (r.weights[n.i] <= 0) continue;
      final c = r.samplers[n.id]?.clip;
      if (c == null) continue;
      for (final track in c.tracks) {
        final j = track.jointIndex;
        heat[j] = max(
          heat[j],
          r._contribution(n, j, false).clamp(0, 1).toDouble(),
        );
      }
    }
    for (final e in r.actions.active.entries) {
      final h = e.value;
      final m = r.actions.mask(h);
      for (final t
          in r.samplers['slot/${e.key}']?.clip.tracks ??
              const <MotionTrack>[]) {
        final j = t.jointIndex;
        heat[j] = max(heat[j], h.weight * (m?.weights[j] ?? 1));
      }
    }
    for (int j = 0; j < heat.length; j++) {
      if (a._pose.authoredChannels[j] != 0 && heat[j] == 0) heat[j] = 1;
    }
    final sampleIndices = <String, dynamic>{};
    for (final n in _plan.order) {
      if (r.weights[n.i] <= 0 || n.line == null && n.mesh == null) continue;
      final names = n.mesh?.vertices ?? n.line!.map((e) => e.key).toList();
      sampleIndices[n.id] = [
        for (final e in r.state(n).links.entries)
          if (e.value > 0) names.indexOf(e.key),
      ];
    }
    d.addAll({
      'step': a.stepCount,
      'schedule': _input,
      'inputs': a.parameters.toJson(),
      'actor': a._actor,
      'host': _host,
      'suppress': _suppress,
      'guards': _guards,
      'intervals': _intervals,
      'anchors': _anchors,
      'pending': List.filled({..._misses, ...r.loading.keys}.length, 'pending'),
      'events': [for (final e in a.events) e.toJson()],
      'samplesByIndex': sampleIndices,
      'paths': {
        for (final n in _plan.order)
          if (n.machine != null && r.weights[n.i] > 0)
            n.id: n.machine!.paths[r.state(n).data['state']],
      },
      'weights': {
        for (final n in _plan.order)
          if (r.weights[n.i] > 0) n.id: r.weights[n.i],
      },
      'roots': {
        for (final n in _plan.order)
          if (r.weights[n.i] > 0) n.id: r.roots.sublist(n.i * 3, n.i * 3 + 3),
      },
      'masks': {for (final e in _plan.masks.entries) e.key: e.value.weights},
      'slots': {for (final e in r.actions.active.entries) e.key: e.value._m},
      'actual': a.lastMotion.toJson(),
      'proposal': r.proposal.toJson(),
      'quality': a.quality == null
          ? null
          : {...a.quality!.statistics, 'phase': _samplePhase},
      'work': {
        'sampledTracks': a.sampledTracks,
        'sampledJoints': a.sampledJoints,
        'pool': a.poseBufferCount,
        'events': a.events.length,
        'guards': _guards.length,
        'intervals': _intervals.length,
      },
    });
    final frame = InspectionFrame._(a.stepCount, d, _source!, a._pose, heat);
    _ring[_head] = frame;
    _head = (_head + 1) % capacity;
    if (_length < capacity) _length++;
    _discard();
  }

  void _discard() {
    _host.clear();
    _misses.clear();
    _commands.clear();
    _retry();
    _source = null;
    _input = null;
    _enabled = false;
  }

  /// No mesh, clip buffers, event payloads, checkpoints or pose arrays are
  /// included. With explicit opt-in, changed host joint outputs are recorded
  /// for replay of otherwise nondeterministic simulation.
  GraphData exportJson({bool includeCorrections = false}) =>
      _publicValue({
            'version': 1,
            'graph': _plan.fingerprint,
            'assets': _plan.catalog,
            'rig': _plan.rig.fingerprint,
            'seed': seed,
            'pending': List.filled(_misses.length, 'pending'),
            'steps': [
              for (int i = 0; i < length; i++)
                _exportFrame(this[i], includeCorrections),
            ],
          })
          as GraphData;

  /// Start a new epoch. Reset, seek and restore also clear the recorder.
  void clear() {
    _plan = instance.graph._plan;
    _ring.fillRange(0, capacity, null);
    _length = _head = 0;
    _discard();
  }

  void dispose() {
    if (identical(instance.debugger, this)) instance._r.recorder = null;
    _discard();
  }
}

final _privatePath = RegExp(
  r'(?:^|\s)(?:[~/\\]|[a-zA-Z]:[\\/]|file:|\.\.?[\\/])|\.(?:fbx|glb|gltf|bvh|mcl|vrm)\b',
  caseSensitive: false,
);
dynamic _publicValue(dynamic v) {
  if (v is String && (_privatePath.hasMatch(v) || v.length > 512)) {
    return '[redacted]';
  }
  if (v is List) return [for (final item in v) _publicValue(item)];
  if (v is Map) {
    return <String, dynamic>{
      for (final e in v.entries)
        _publicValue(e.key) as String: _publicValue(e.value),
    };
  }
  return v;
}

GraphData _exportFrame(InspectionFrame frame, bool corrections) {
  final d = frame.data;
  final before = frame._source, after = frame._finalPose;
  return {
    for (final k in [
      'step',
      'schedule',
      'inputs',
      'actual',
      'actor',
      'suppress',
      'guards',
      'host',
      'anchors',
      'pending',
      'paths',
      'intervals',
      'quality',
      'proposal',
      'slots',
      'groups',
      'samplesByIndex',
      'masks',
      'weights',
      'roots',
      'work',
    ])
      k: d[k],
    'events': [
      for (final e in d['events'])
        {
          for (final k in [
            'node',
            'id',
            'kind',
            'clip',
            'cycle',
            'time',
            'action',
            'reason',
            'bone',
            'transform',
          ])
            k: e[k],
        },
    ],
    'search': {
      for (final e in (d['nodes'] as Map).entries)
        if (e.value['match'] != null) e.key: e.value['match'],
    },
    'source': _digest(_pack(before)),
    'final': _digest(_pack(after)),
    if (corrections)
      'corrections': [
        for (int j = 0; j < before.jointCount; j++)
          if (_differentJoint(before, after, j))
            [
              j,
              after.authoredChannels[j],
              ...after.translations.sublist(j * 3, j * 3 + 3),
              ...after.rotations.sublist(j * 4, j * 4 + 4),
              ...after.scales.sublist(j * 3, j * 3 + 3),
            ],
      ],
  };
}

bool _differentJoint(PoseBuffer a, PoseBuffer b, int j) {
  if (a.authoredChannels[j] != b.authoredChannels[j]) return true;
  for (int k = j * 3; k < j * 3 + 3; k++) {
    if (a.translations[k] != b.translations[k] || a.scales[k] != b.scales[k]) {
      return true;
    }
  }
  for (int k = j * 4; k < j * 4 + 4; k++) {
    if (a.rotations[k] != b.rotations[k]) return true;
  }
  return false;
}

/// First observed difference. Paths include the changed input name when known.
final class TraceDivergence {
  const TraceDivergence(this.step, this.field, this.expected, this.actual);
  final int step;
  final String field;
  final Object? expected, actual;
  @override
  String toString() => 'Step $step, $field expected $expected, got $actual';
}

/// Read-only exported timeline. Breakpoints and selection never touch a
/// running actor. [verify] runs the production graph on a private instance.
final class AnimationTrace {
  AnimationTrace.fromJson(GraphData data) {
    validateMotionJsonValue(data, fieldPath: 'trace');
    if (data['version'] != 1 || data['seed'] is! int) {
      _bad('trace.version', 'unsupported trace');
    }
    _data = _freeze(data);
    final rows = _list(_data['steps'], 'trace.steps');
    if (rows.length > 65536) _bad('trace.steps', 'too many steps');
    int? prior;
    for (final raw in rows) {
      final row = _map(raw, 'trace.step');
      final step = row['step'];
      if (step is! int || step < 1 || prior != null && prior + 1 != step) {
        _bad('step', 'broken sequence');
      }
      final schedule = _map(row['schedule'], 'trace.schedule');
      _positive(schedule['dt'], 'dt');
      _num(schedule['distance'], 'distance');
      _map(schedule['writes'], 'writes');
      _map(row['inputs'], 'inputs');
      _list(row['events'], 'events');
      _list(row['guards'], 'guards');
      if (row['quality'] != null) {
        final policy = _map(row['quality'], 'trace.quality');
        if (policy.containsKey('phase')) {
          final phase = policy['phase'], stride = policy['stride'];
          if (stride is! int ||
              stride < 0 ||
              phase is! int ||
              phase < 0 ||
              phase >= (stride == 0 ? 2 : stride)) {
            _bad('trace.quality.phase', 'invalid sampling phase');
          }
        }
      }
      prior = step;
    }
  }

  late final GraphData _data;
  bool _startsMidQualityStride(dynamic quality) {
    if (quality is! Map) return false;
    final stride = quality['stride'];
    if (quality['tier'] == QualityTier.full.name || stride == 1) return false;
    final fullSample = quality['fullSample'];
    if (fullSample is bool) return !fullSample;
    final phase = quality['phase'];
    if (phase is int) return phase != 0 && quality['cut'] != true;
    return false;
  }

  int get seed => _data['seed'];
  int get length => _data['steps'].length;
  List<String> get waitingFor => List.unmodifiable(_data['pending']);
  GraphData operator [](int index) => _data['steps'][index];

  /// Return the first row index at or beyond [start] matching either breakpoint.
  int? find({int start = 0, String? transition, String? event, int? step}) {
    if (start < 0 || start > length) throw RangeError.range(start, 0, length);
    for (int i = start; i < length; i++) {
      final d = this[i];
      if (step != null && step == d['step']) return i;
      if (transition != null &&
          (d['guards'] as List).any(
            (e) => e['outcome'] == 'won' && e['id'] == transition,
          )) {
        return i;
      }
      if (event != null && (d['events'] as List).any((e) => e['id'] == event)) {
        return i;
      }
    }
    return null;
  }

  /// Replay fixed input steps against [graph] without listeners or binding.
  /// Supply [checkpoint] immediately preceding the first retained step for a
  /// rolled ring. Preload streamed clips before verification. [beforeStep]
  /// can reapply external query inputs. [correct] can rerun deterministic
  /// constraints given the recorded host values, or export with corrections
  /// enabled to apply the recorded joint changes directly.
  TraceDivergence? verify(
    CompiledGraph graph, {
    GraphData? checkpoint,
    void Function(AnimationInstance actor)? configure,
    int? throughStep,
    void Function(AnimationInstance actor, int step, GraphData host)?
    beforeStep,
    void Function(PoseBuffer pose, int step, GraphData host)? correct,
  }) {
    final p = graph._plan;
    if (_data['graph'] != p.fingerprint ||
        _data['assets'] != p.catalog ||
        _data['rig'] != p.rig.fingerprint) {
      _bad('trace', 'graph, asset or skeleton fingerprint mismatch');
    }
    final actor = graph.createInstance();
    try {
      configure?.call(actor);
      if (checkpoint != null) actor.restore(checkpoint);
      if (length > 0 && this[0]['step'] != actor.stepCount + 1) {
        _bad('trace', 'provide the checkpoint before the first retained step');
      }
      if (length > 0 &&
          (throughStep == null || this[0]['step'] <= throughStep) &&
          _startsMidQualityStride(this[0]['quality'])) {
        final policy = this[0]['quality'] as Map;
        return TraceDivergence(
          this[0]['step'],
          'quality held state (exact replay unavailable)',
          'full sample or preserved held state',
          'starts mid stride at phase ${policy['phase']}',
        );
      }
      final debug = AnimationDebugger(actor, capacity: 1, seed: seed);
      for (int i = 0; i < length; i++) {
        final d = this[i], schedule = d['schedule'];
        final int step = d['step'];
        if (throughStep != null && step > throughStep) break;
        _restorePolicy(actor, d['quality']);
        final inputs = _map(schedule['writes'], 'writes');
        for (final e in inputs.entries) {
          if (p.params[p.param(e.key)].kind == ParameterKind.trigger) {
            actor.trigger(e.key);
          } else {
            actor.set(e.key, e.value);
          }
        }
        for (final e in _map(schedule['held'], 'held').entries) {
          if (e.value == false) actor.set(e.key, false);
        }
        for (final c in schedule['actions']) {
          _replayCommand(actor, c);
        }
        if (schedule['queries'] != null) {
          actor.restoreMatchInputs(schedule['queries']);
        }
        beforeStep?.call(actor, step, d['host']);
        final token = actor.propose(
          schedule['dt'],
          distance: schedule['distance'],
        );
        if (token == null) {
          return TraceDivergence(
            step,
            'pending',
            (d['pending'] as List?)?.length ?? 0,
            debug.waitingFor.length,
          );
        }
        final a = d['actual'];
        actor.setActorMatrix(
          d['actor'] == null ? null : List<double>.from(d['actor']),
        );
        actor.resolve(
          token,
          actual: RootMotionDelta(
            x: a['x'],
            y: a['y'],
            z: a['z'],
            yaw: a['yaw'],
          ),
          suppressAuthoredEvents: d['suppress'],
          correct: (pose) {
            if (correct != null) {
              correct(pose, step, d['host']);
            } else if (d['corrections'] != null) {
              for (final row in d['corrections']) {
                _applyCorrection(pose, row);
              }
            }
            for (final e in d['anchors']) {
              if (e['down'] != true) continue;
              final payload = _copy(e) as GraphData;
              final bone = payload.remove('joint');
              actor._r.events.queue.add({
                'at': actor._r.now,
                'node': 'feet',
                'id': '${e['side']}.down',
                'kind': 'contact',
                'bone': bone,
                'payload': payload,
                'point': e['point'],
              });
            }
          },
        );
        final measured =
            _publicValue(_exportFrame(debug[0], false)) as GraphData;
        for (final field in [
          'inputs',
          'guards',
          'weights',
          'roots',
          'paths',
          'intervals',
          'samplesByIndex',
          'masks',
          'search',
          'slots',
          'proposal',
          'source',
          'events',
          'final',
        ]) {
          final diff = _compare(step, field, d[field], measured[field]);
          if (diff != null) return diff;
        }
      }
      return null;
    } finally {
      actor.dispose();
    }
  }

  void _restorePolicy(AnimationInstance a, dynamic policy) {
    if (policy == null) {
      if (a.quality != null) a.quality = null;
      return;
    }
    final tier = QualityTier.values.byName(policy['tier']);
    final int stride = policy['stride'];
    if (a.quality == null ||
        tier == QualityTier.reduced &&
            a.quality!.reduced.evaluationStride != stride ||
        tier == QualityTier.offscreen &&
            a.quality!.offscreen.evaluationStride != stride) {
      final rig = a.graph.skeleton;
      a.quality = CharacterQuality(
        rig,
        requiredJoints: [
          for (final j in policy['required']) JointHandle._(j, rig.fingerprint),
        ],
        reduced: QualitySettings(
          evaluationStride: tier == QualityTier.reduced ? stride : 3,
        ),
        offscreen: QualitySettings(
          evaluationStride: tier == QualityTier.offscreen ? stride : 0,
        ),
      );
    }
    final q = a.quality!;
    q._tier = tier;
    q._phase = policy['phase'] ?? (policy['fullSample'] ? 0 : 1);
    q._cut = policy['cut'];
  }

  void _replayCommand(AnimationInstance actor, GraphData c) {
    final int id = c['id'];
    if (c['op'] == 'play') {
      final h = actor.playMontage(
        c['name'],
        priority: c['priority'],
        rate: c['rate'],
        interruptible: c['interruptible'],
        exclusive: c['exclusive'],
        queue: c['queue'],
        mask: c['mask'],
        blendIn: c['in'],
        blendOut: c['out'],
      );
      if (h.id != id) _bad('command', 'action order diverged');
      return;
    }
    final h = actor.action(id) ?? _bad('command', 'unknown action');
    switch (c['op']) {
      case 'stop':
        h.stop();
      case 'cancel':
        h.cancel();
      case 'pause':
        if (c['value']) {
          h.pause();
        } else {
          h.resume();
        }
      case 'jump':
        h.jumpTo(c['value']);
      case 'next':
        h.setNextSection(c['value']);
      case 'release':
        h.release();
      default:
        _bad('command', 'unknown operation');
    }
  }

  void _applyCorrection(PoseBuffer p, List row) {
    final int j = row[0];
    final int bits = row[1];
    if (j < 0 ||
        j >= p.jointCount ||
        bits < 0 ||
        bits > 7 ||
        row.length != 12) {
      _bad('corrections', 'invalid joint');
    }
    final q = List<double>.from(row.skip(2));
    final norm = q[3] * q[3] + q[4] * q[4] + q[5] * q[5] + q[6] * q[6];
    if ((norm - 1).abs() > 1e-5) _bad('corrections', 'invalid rotation');
    p.translations.setRange(j * 3, j * 3 + 3, q);
    p.rotations.setRange(j * 4, j * 4 + 4, q, 3);
    p.scales.setRange(j * 3, j * 3 + 3, q, 7);
    p.authoredChannels[j] = bits;
  }

  TraceDivergence? _compare(
    int step,
    String field,
    dynamic expected,
    dynamic actual,
  ) {
    if (expected is Map && actual is Map) {
      for (final key in {...expected.keys, ...actual.keys}) {
        if (!expected.containsKey(key) || !actual.containsKey(key)) {
          return TraceDivergence(
            step,
            '$field.$key',
            expected[key],
            actual[key],
          );
        }
        final diff = _compare(step, '$field.$key', expected[key], actual[key]);
        if (diff != null) return diff;
      }
    } else if (expected is List && actual is List) {
      if (expected.length != actual.length) {
        return TraceDivergence(
          step,
          '$field.length',
          expected.length,
          actual.length,
        );
      }
      for (int i = 0; i < expected.length; i++) {
        final diff = _compare(step, '$field[$i]', expected[i], actual[i]);
        if (diff != null) return diff;
      }
    } else if (expected != actual) {
      return TraceDivergence(step, field, expected, actual);
    }
    return null;
  }
}
