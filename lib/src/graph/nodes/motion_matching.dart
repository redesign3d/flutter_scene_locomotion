part of '../../core/lifecycle.dart';

/// Database-independent graph definition. Attach a [PoseDatabase] to each
/// instance that needs search. The authored fallback is always a graph edge.
class MotionMatch extends PoseNode {
  MotionMatch(
    String id, {
    required String fallback,
    double interval = .10,
    double horizon = .6,
    double hold = .2,
    double threshold = .15,
    double cooldown = .2,
    double reward = .3,
    double inertia = .15,
    bool root = true,
    List<String> tags = const [],
    List<String> exclude = const [],
    List<String>? subsets,
    Map<String, double> weights = const {},
  }) : super(id, 'motionMatch', {
         'fallback': fallback,
         'interval': interval,
         'horizon': horizon,
         'hold': hold,
         'threshold': threshold,
         'cooldown': cooldown,
         'reward': reward,
         'inertia': inertia,
         'root': root,
         'tags': tags,
         'exclude': exclude,
         'subsets': subsets,
         'weights': weights,
       });
}

RootMotionDelta _mirrorRoot(RootMotionDelta d, bool flip) =>
    flip ? RootMotionDelta(x: -d.x, y: d.y, z: d.z, yaw: -d.yaw) : d;
String _flipSide(String side) => switch (side) {
  'left' => 'right',
  'right' => 'left',
  'Left' => 'Right',
  'Right' => 'Left',
  'L' => 'R',
  'R' => 'L',
  _ => side,
};

extension MotionMatching on AnimationInstance {
  _State _matchNode(String id) {
    _idle('matching');
    final n = _r.p.byId[id];
    if (n == null || n.type != 'motionMatch') {
      _bad(id, 'expected a MotionMatch node');
    }
    return _r.state(n);
  }

  /// Validate revisions up front, without decoding library entries.
  void attachDatabase(String id, PoseDatabase? database) {
    final s = _matchNode(id), plan = _r.p;
    if (database != null) {
      if (database.rig != plan.rig.fingerprint) {
        _bad(id, 'database skeleton mismatch');
      }
      for (final e in database.revisions.entries) {
        final clip = plan.clips[e.key];
        final content = clip == null
            ? plan.library?.entryFor(e.key)?.contentId
            : _clipContent(clip);
        if (content != e.value) _bad(e.key, 'stale or absent motion');
      }
    }
    _r.events.cancel(id, _r.now, reason: 'database');
    s.data.clear();
    s.trajectory = null;
    s.invalidateHistory();
    s.decay = null;
    if (database == null) {
      _r.matchers.remove(id);
      return;
    }
    _r.matchers[id] = PoseSearch(database);
    quality?._includeFeatures(database.schema);
    s.data['database'] = database.fingerprint;
  }

  /// Supply observed history and a planned or predicted path before stepping.
  /// If no history is available only the explicitly supplied terms are used.
  void matchIntent(
    String id, {
    required V3 localVelocity,
    double heading = 0,
    double? phase,
    bool enabled = true,
    List<PathSample>? path,
    TrajectoryHistory? history,
    int? contacts,
    Set<String>? tags,
    Set<String>? exclude,
    Set<String>? subsets,
    int? requireContacts,
    bool teleport = false,
    bool locked = false,
  }) {
    final state = _matchNode(id), search = _r.matchers[id];
    if (search == null) return;
    final n = _r.p.byId[id]!, s = search.database.schema;
    if (teleport) history?.clear();
    if (history != null && history.schema.signature != s.signature) {
      _bad(id, 'history schema mismatch');
    }
    final horizon = _positive(n.d['horizon'], id);
    final future =
        path ??
        [
          for (final t in s.offsets)
            if (t > 0)
              PathSample(
                t,
                localVelocity * t,
                localVelocity,
                heading * min(1.0, t / horizon),
              ),
        ];
    final f = history != null && history.length > 0
        ? history.query(future)
        : s.describe(
            [PathSample(0, V3.zero, localVelocity, 0), ...future],
            phase: phase,
            contacts: contacts,
          );
    for (int i = 0; i < s.offsets.length; i++) {
      if (s.offsets[i] > horizon + 1e-8) {
        f.values.fillRange(8 + 8 * i, 16 + 8 * i, double.nan);
      }
    }
    state.trajectory = history;
    state.data.remove('recordedHistory');
    state.data['intent'] = {
      'values': [for (final x in f.values) x.isNaN ? null : x],
      'enabled': enabled,
      'teleport': teleport,
      'locked': locked,
      'v': localVelocity.xyz,
      'angle': heading,
      'goal': future.isEmpty ? null : future.last.position.xyz,
      'tags': tags?.toList()?..sort(),
      'exclude': exclude?.toList()?..sort(),
      'subsets': subsets?.toList()?..sort(),
      'contacts': requireContacts,
    };
  }

  void restoreHistory(String id, TrajectoryHistory history) {
    final s = _matchNode(id);
    final saved = s.trajectory?.save() ?? s.data['recordedHistory'];
    if (saved == null) {
      history.clear();
    } else {
      history.restore(_map(saved, id));
    }
  }

  GraphData matchStatus(String id) {
    final s = _matchNode(id).data;
    if (s['active'] != true) {
      return {'reason': 'inactive', 'switches': s['switches'] ?? 0};
    }
    return _freeze(s['match'] ?? <String, dynamic>{});
  }

  GraphData matchInputs() => {
    for (final id in _r.matchers.keys)
      if (_r.state(_r.p.byId[id]!).data['intent'] != null)
        id: _copy(_r.state(_r.p.byId[id]!).data['intent']),
  };
  void restoreMatchInputs(GraphData input) {
    for (final e in input.entries) {
      final search = _r.matchers[e.key];
      if (search == null ||
          _list(e.value['values'], e.key).length !=
              search.database.schema.width) {
        _bad(e.key, 'incompatible query');
      }
      _matchNode(e.key).data['intent'] = _copy(e.value);
    }
  }
}

extension _MotionEvaluation on _Runtime {
  GraphData _reflectMarker(_Node n, GraphData marker) {
    final String? bone = marker['bone'];
    final mirror = matchers[n.id]!.database.schema.mirror;
    final other = bone == null ? null : mirror[boneIndex(bone)];
    return {
      ...marker,
      'id': _flipSide(marker['id']),
      'bone': other == null ? bone : p.rig[other].id,
    };
  }

  void _selectMatch(_Node n) {
    final s = state(n), m = s.data, d = n.d, search = matchers[n.id];
    final GraphData? intent = m['intent'];
    void fallback(String reason) {
      if (m.remove('playing') != null) {
        events.cancel(n.id, now, reason: reason);
        m['transition'] = true;
      }
      m.remove('pending');
      m['match'] = {'reason': reason, 'switches': m['switches'] ?? 0};
    }

    if (search != null) m['database'] = search.database.fingerprint;
    if (search == null || intent == null) {
      fallback(search == null ? 'unavailable' : 'no intent');
      return;
    }
    if (intent['teleport'] == true) {
      intent['teleport'] = false;
      events.cancel(n.id, now, reason: 'teleport');
      s.invalidateHistory();
      s.decay = null;
      m
        ..clear()
        ..addAll({'intent': intent, 'database': search.database.fingerprint});
    }
    if (intent['enabled'] != true) {
      fallback('disabled');
      return;
    }
    final String? clip = m['playing'];
    final bool flip = m['flip'] ?? false;
    final double t = m['local'] ?? 0.0;
    final current = clip == null ? null : search.at(clip, t, mirrored: flip);
    final db = search.database;
    final active = current == null ? null : db.candidates[current];
    final expiring =
        active != null &&
        !db._takes[active._source].loop &&
        current ==
            db._takes[active._source].first +
                db._takes[active._source].count -
                1;
    final v = V3.read(List<num>.from(intent['v']));
    final key = jsonEncode([
      intent['tags'],
      intent['exclude'],
      intent['subsets'],
      intent['contacts'],
    ]);
    final goal = intent['goal'], oldGoal = m['goal'];
    final change =
        (goal == null) != (oldGoal == null) ||
        goal != null &&
            (V3.read(List<num>.from(goal)) - V3.read(List<num>.from(oldGoal)))
                    .length >
                .15 ||
        m['basis'] == null ||
        key != m['key'] ||
        (V3.read(List<num>.from(m['basis'])) - v).length > .25 ||
        _angle(intent['angle'] - m['angle']).abs() > .25;
    final elapsed = now - (m['switched'] as double? ?? -1000.0);
    if (active != null && (intent['locked'] == true || !active.canExit)) return;
    if (m['active'] == true &&
        active != null &&
        !expiring &&
        !change &&
        m['pending'] == null &&
        now + 1e-9 < (m['nextQuery'] ?? 0)) {
      return;
    }
    m.addAll({
      'nextQuery': now + d['interval'],
      'basis': intent['v'],
      'goal': goal,
      'angle': intent['angle'],
      'key': key,
    });
    final f = PoseFeatures._(
      db.schema.signature,
      Float64List.fromList([
        for (final x in _list(intent['values'], n.id))
          x == null ? double.nan : _num(x, n.id),
      ]),
    );
    if (f.values.length != db.schema.width) _bad(n.id, 'bad query length');
    final recent = m['previousClip'];
    final result = search.find(
      f,
      k: 4,
      filter: MatchFilter(
        continuing: expiring ? null : current,
        reward: d['reward'],
        weights: Map<String, double>.from(d['weights']),
        tags: Set<String>.from(intent['tags'] ?? d['tags']),
        contacts: intent['contacts'],
        exclude: Set<String>.from(intent['exclude'] ?? d['exclude']),
        subsets: (intent['subsets'] ?? d['subsets']) == null
            ? null
            : Set<String>.from(intent['subsets'] ?? d['subsets']),
        recent: {
          if (recent != null && elapsed < d['cooldown']) recent as String,
        },
      ),
    );
    final best = result.best;
    if (best == null) {
      fallback('no match');
      m['match']['rejected'] = result.rejected;
      return;
    }
    final winner = best.pose, keep = result.continuation;
    final same = winner.clip == clip && winner.mirrored == flip;
    final allow =
        keep == null ||
        elapsed >= d['hold'] &&
            best.cost + d['threshold'] < keep.cost &&
            !(elapsed < d['cooldown'] && winner.clip == recent);
    String reason = keep != null && best.row == current
        ? 'continuation'
        : allow
        ? 'lower cost'
        : 'hysteresis';
    m.remove('pending');
    if (allow &&
        (!same ||
            active == null ||
            expiring ||
            change && best.row != current)) {
      final id = winner.clip;
      bool ready = false;
      if (loading[id]?.failure != null) {
        loading.remove(id)?.cancel();
        reason = 'load failed';
      } else {
        try {
          take(id);
          ready = true;
        } on _Pending {
          m['pending'] = id;
          reason = 'loading';
        }
      }
      if (ready) {
        events.cancel(n.id, now, reason: 'match');
        m.addAll({
          'playing': id,
          'local': winner.time,
          'clock': winner.time,
          'flip': winner.mirrored,
          'previousClip': clip,
          'switched': now,
          'transition': true,
          'complete': false,
          'switches': (m['switches'] ?? 0) + 1,
        });
        reason = clip == null
            ? 'entry'
            : expiring
            ? 'expiring'
            : change
            ? 'intent'
            : 'lower cost';
      } else if (active == null || expiring) {
        m.remove('playing');
      }
    } else if (same) {
      reason = 'continuation';
    }
    m['match'] = {
      'reason': reason,
      'clip': m['playing'],
      'time': m['local'],
      'switches': m['switches'] ?? 0,
      'cost': reason == 'continuation' || reason == 'hysteresis'
          ? keep?.cost
          : best.cost,
      'visited': result.visited,
      'pruned': result.pruned,
      'rejected': result.rejected,
      'candidates': [for (final e in result.hits) e.toJson()],
    };
  }

  void _playMatch(_Node n, double dt, PoseBuffer out) {
    final s = state(n), m = s.data;
    final String? clip = m['playing'];
    if (clip == null) {
      out.copyFrom(pose(n.refs[n.d['fallback']]!));
    } else {
      final db = matchers[n.id]!.database, boolFlip = m['flip'] == true;
      final source = db._byId[clip]![boolFlip]!, c = take(clip);
      final double start = m['clock'];
      moveClip(
        n,
        start,
        start + dt * (weights[n.i] > 0 ? rates[n.i] / weights[n.i] : 1.0),
        dt,
        selected: c,
        repeat: source.loop,
        mirror: boolFlip,
      );
      final double t = m['local'];
      final player = sample(n.id, clip, t, boolFlip ? aux : out);
      if (boolFlip) {
        for (int i = 0; i < out.jointCount; i++) {
          final j = db.schema.mirror[i] ?? i,
              q = aux.orientation(j),
              v = aux.offset(j);
          out.move(i, _reflect(v));
          out.orient(i, Rotation(q.x, -q.y, -q.z, q.w));
          out.setScale(
            i,
            aux.scales[j * 3],
            aux.scales[j * 3 + 1],
            aux.scales[j * 3 + 2],
          );
          out.authoredChannels[i] = aux.authoredChannels[j];
        }
      }
      for (final curve in c.curves) {
        curves[curve.id] =
            (curves[curve.id] ?? 0) +
            player.sampleCurve(curve, t) * weights[n.i];
      }
      m['match']['time'] = t;
    }
    if (m.remove('transition') == true) {
      final duration = _num(n.d['inertia'], n.id);
      s.decay = s.last == null || duration == 0
          ? null
          : InertialDecay(
              PoseBuffer(p.rig)..copyFrom(s.last!),
              s.previous == null
                  ? null
                  : (PoseBuffer(p.rig)..copyFrom(s.previous!)),
              s.interval,
              duration,
            );
      m['blendTime'] = 0.0;
    }
    if (s.decay != null) {
      s.decay!.apply(out, m['blendTime']);
      m['blendTime'] += dt;
      if (m['blendTime'] >= s.decay!.duration) s.decay = null;
    }
    s.remember(p.rig, out, dt);
  }
}
