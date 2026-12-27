part of '../core/lifecycle.dart';

class MotionEvent {
  MotionEvent._(
    this.instanceId,
    this.tick,
    this.at,
    this.node,
    this.clip,
    this.id,
    this.kind,
    this.phase,
    this.direction,
    this.cycle,
    this.priority,
    this.bone,
    this.action,
    this.reason,
    GraphData data,
    this.transform,
  ) : payload = _freeze(data);
  final String instanceId, node, id, kind;
  final String? clip, bone, reason;
  final int tick, cycle, direction, priority;
  final int? action;
  final double at, phase;
  final Map<String, dynamic> payload;
  final List<double>? transform;
  GraphData toJson() => {
    'instance': instanceId,
    'tick': tick,
    'time': at,
    'node': node,
    'clip': clip,
    'id': id,
    'kind': kind,
    'phase': phase,
    'direction': direction,
    'cycle': cycle,
    'priority': priority,
    'bone': bone,
    'action': action,
    'reason': reason,
    'payload': payload,
    'transform': transform,
  };
}

typedef MotionListener = void Function(MotionEvent event);
void _validateEvents(
  dynamic raw,
  double length,
  String path,
  SkeletonDefinition rig,
) {
  final ids = <String>{};
  for (final item in _list(raw, path)) {
    final e = _map(item, path);
    _fields(
      e,
      'id time end normalized bone priority payload authority threshold',
      path,
    );
    final id = _id(e['id'], path);
    if (!ids.add(id)) _bad(path, 'duplicate event $id');
    final limit = e['normalized'] == true ? 1.0 : length;
    for (final k in ['time', 'end']) {
      if (k == 'end' && e[k] == null) continue;
      if (_positive(e[k], path, zero: true) > limit) {
        _bad(path, '$id outside track');
      }
    }
    if (e['end'] == e['time']) _bad(path, 'empty window $id');
    if (e['bone'] != null) _joint(rig, e['bone']);
    _map(e['payload'] ?? {}, path);
    if ((e['priority'] ?? 0) is! int ||
        _positive(e['threshold'] ?? 0, path, zero: true) > 1) {
      _bad(path, 'invalid event priority or threshold');
    }
  }
}

class _Events {
  final queue = <GraphData>[], windows = <String, GraphData>{};
  final seen = <String>{};
  final _hits = <GraphData>[];
  int watermark = 0;
  void close(String key, String reason, double at) {
    final e = windows.remove(key);
    if (e != null) queue.add({...e, 'kind': 'end', 'reason': reason, 'at': at});
  }

  void cancel(String node, double at, {int? action, String reason = 'exit'}) {
    for (final e in windows.entries.toList()) {
      if (e.value['node'] == node &&
          (action == null || e.value['action'] == action)) {
        close(e.key, reason, at);
      }
    }
  }

  void scan({
    required String node,
    required String clip,
    required double from,
    required double to,
    required double at,
    required double dt,
    required double length,
    required bool loop,
    required Iterable events,
    required double Function(String?) weight,
    int? action,
    String? authority,
  }) {
    if (from == to || (events is List && events.isEmpty)) return;
    final forward = to > from;
    final hits = _hits..clear();
    for (final raw in events) {
      final e = raw is GraphData ? raw : _map(raw, node);
      final bone = e['bone'] as String?;
      final w = weight(bone);
      if (w <= 0 || w < (e['threshold'] ?? 0)) continue;
      final factor = e['normalized'] == true ? length : 1.0;
      void hit(double t, String kind) {
        final lo = loop ? ((min(from, to) - t) / length - 1e-10).ceil() : 0;
        final hi = loop ? ((max(from, to) - t) / length + 1e-10).floor() : 0;
        if (hi - lo > 10000) _bad(node, 'event crossing limit');
        for (int cycle = lo; cycle <= hi; cycle++) {
          final x = t + cycle * length;
          if (forward
              ? (x <= from + 1e-10 || x > to + 1e-10)
              : (x >= from - 1e-10 || x < to - 1e-10)) {
            continue;
          }
          final time = at + dt * ((x - from) / (to - from)).clamp(0, 1);
          final owner = e['authority'] ?? authority ?? '$node/$action';
          if (!seen.add(
            '$owner/${e["id"]}/$bone/$kind/${(time * 1e9).round()}',
          )) {
            continue;
          }
          hits.add({
            ...e,
            'key': '$node/$action/$clip/${e["id"]}',
            'node': node,
            'clip': clip,
            'action': action,
            'kind': kind,
            'cycle': cycle,
            'at': time,
            'phase': t / length,
            'direction': forward ? 1 : -1,
          });
        }
      }

      hit(
        _num(e['time'], node) * factor,
        e['end'] == null
            ? 'point'
            : forward
            ? 'begin'
            : 'end',
      );
      if (e['end'] != null) {
        hit(_num(e['end'], node) * factor, forward ? 'end' : 'begin');
      }
    }
    if (hits.isEmpty) return;
    hits.sort(_eventOrder);
    for (final h in hits) {
      final key = h['key'] as String;
      if (h['kind'] == 'begin') windows[key] = h;
      if (h['kind'] == 'end' && windows.remove(key) == null) continue;
      queue.add(h);
    }
    hits.clear();
  }

  List<MotionEvent> flush(
    String instance,
    int tick,
    double at,
    PoseBuffer pose,
    List<double>? actor, {
    required int Function(String) boneIndex,
    bool reverse = false,
  }) {
    if (queue.isEmpty && windows.isEmpty) {
      seen.clear();
      return const [];
    }
    for (final w in windows.values) {
      queue.add({...w, 'at': at, 'kind': 'windowUpdate'});
    }
    final sorted = queue.indexed.toList()
      ..sort((a, b) {
        if (reverse && a.$2['at'] != b.$2['at']) {
          return (b.$2['at'] as double).compareTo(a.$2['at']);
        }
        final d = _eventOrder(a.$2, b.$2);
        return d != 0 ? d : a.$1.compareTo(b.$1);
      });
    final output = <MotionEvent>[];
    for (final (_, m) in sorted) {
      final bone = m['bone'] as String?;
      List<double>? world;
      if (bone != null) {
        final path = <int>[];
        for (int j = boneIndex(bone); j >= 0; j = pose.skeleton[j].parent) {
          path.add(j);
        }
        final matrix = Float64List.fromList(
              actor ?? [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1],
            ),
            tmp = Float64List(16);
        for (final j in path.reversed) {
          composeTrsMatrixInto(
            pose.translations,
            3 * j,
            pose.rotations,
            4 * j,
            pose.scales,
            3 * j,
            tmp,
            0,
          );
          multiplyMatrix4Into(matrix, 0, tmp, 0, matrix, 0);
        }
        if (m['point'] != null) {
          matrix.setRange(12, 15, List<double>.from(m['point']));
        }
        world = matrix.asUnmodifiableView();
      }
      output.add(
        MotionEvent._(
          instance,
          tick,
          m['at'],
          m['node'],
          m['clip'],
          m['id'],
          m['kind'],
          m['phase'] ?? 0.0,
          m['direction'] ?? 1,
          m['cycle'] ?? 0,
          m['priority'] ?? 0,
          bone,
          m['action'],
          m['reason'],
          _map(m['payload'] ?? {}, 'payload'),
          world,
        ),
      );
    }
    watermark += output.length;
    queue.clear();
    seen.clear();
    return List.unmodifiable(output);
  }
}

int _eventOrder(GraphData a, GraphData b) {
  final t = (a['at'] as double).compareTo(b['at']);
  if (t != 0) return t;
  final p = ((b['priority'] ?? 0) as int).compareTo(a['priority'] ?? 0);
  if (p != 0) return p;
  // A state path exits leaf-first and enters root-first. Preserve that
  // emission order as a group before sorting simultaneous clip markers.
  final stateA = a['kind'] == 'enter' || a['kind'] == 'exit';
  final stateB = b['kind'] == 'enter' || b['kind'] == 'exit';
  if (stateA || stateB) return stateA == stateB ? 0 : (stateA ? -1 : 1);
  final id = (a['id'] as String).compareTo(b['id']);
  return id != 0 ? id : (a['node'] as String).compareTo(b['node']);
}

Iterable<GraphData> _markers(MotionClip c, double start, double length) sync* {
  for (final m in c.markers) {
    if (m.time >= start && m.time <= start + length) {
      yield {
        'id': m.id,
        'time': m.time - start,
        'bone': m.bone,
        'payload': m.metadata,
      };
    }
  }
}
