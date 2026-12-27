part of '../core/lifecycle.dart';

/// Local metres, metres per second, radians clockwise from -Z. Positive time
/// lies ahead of the observed actor, negative time behind it.
class PathSample {
  const PathSample(this.seconds, this.position, this.velocity, this.heading);
  final double seconds, heading;
  final V3 position, velocity;
  PathSample interpolate(PathSample b, double t) {
    if (t == seconds) return this;
    final a = (t - seconds) / (b.seconds - seconds);
    return PathSample(
      t,
      position.mix(b.position, a),
      velocity.mix(b.velocity, a),
      _angle(heading + _angle(b.heading - heading) * a),
    );
  }

  static PathSample? at(List<PathSample> path, double t) {
    for (int i = 0; i < path.length; i++) {
      final next = path[i];
      if ((next.seconds - t).abs() < 1e-8) return next;
      if (next.seconds > t) {
        return i == 0 ? null : path[i - 1].interpolate(next, t);
      }
    }
    return null;
  }
}

/// Speculative motor steps use only the collision world's read-only queries.
/// Supply an isolated predicted world for dynamic obstacles and supports.
abstract final class TrajectoryPredictor {
  static List<PathSample> predict(
    CharacterController motor,
    CharacterInput input, {
    List<double> offsets = const [.2, .4, .6],
    double step = 1 / 120,
    CollisionWorld? world,
    void Function(double seconds, CollisionWorld snapshot)? advanceWorld,
  }) {
    if (step < 1e-5 ||
        step > .1 ||
        !step.isFinite ||
        advanceWorld != null &&
            (world == null || identical(world, motor.world))) {
      throw ArgumentError('invalid prediction step or mutable live world');
    }
    final base = motor.actor, h = base.rotation.heading;
    final sim =
        CharacterController(
            world ?? motor.world,
            settings: motor.settings,
            start: base,
          )
          ..velocity = motor.velocity
          ..collision = motor.collision
          .._pressed = motor._pressed
          .._grace = motor._grace
          .._queued = motor._queued
          .._launchIn = motor._launchIn
          .._turnSign = motor._turnSign;
    double t = 0, last = 0;
    var right = PathSample(0, V3.zero, motor.velocity.turn(-h), 0),
        left = right;
    final out = <PathSample>[];
    for (final offset in offsets) {
      if (!(offset > last && offset <= 10)) {
        throw ArgumentError('expected increasing positive offsets');
      }
      while (t < offset - 1e-10) {
        t += step;
        advanceWorld?.call(t, sim.world);
        final prev = sim.actor.position, f = sim.step(step, input);
        left = right;
        right = PathSample(
          t,
          (f.actor.position - base.position).turn(-h),
          ((f.actor.position - prev) * (1 / step)).turn(-h),
          _angle(f.actor.rotation.heading - h),
        );
      }
      out.add(left.interpolate(right, offset));
      last = offset;
    }
    return out;
  }
}

class _Observation {
  _Observation(
    this.root,
    this.joints,
    this.speeds,
    this.turn,
    this.phase,
    this.contact,
    this.solved,
  );
  final PathSample root;
  final List<V3> joints;
  final List<V3>? speeds;
  final double? turn, phase;
  final int? contact, solved;
  GraphData json() => {
    't': root.seconds,
    'p': root.position.xyz,
    'v': root.velocity.xyz,
    'a': root.heading,
    'j': [for (final v in joints) v.xyz],
    'd': speeds?.map((e) => e.xyz).toList(),
    'w': turn,
    'phase': phase,
    'contact': contact,
    'solved': solved,
  };
}

/// Fixed ring of observed, collision-resolved movement. Supply the pre-IK
/// animation pose and keep post-solve support bits out of the search vector.
class TrajectoryHistory {
  TrajectoryHistory(this.schema, {this.capacity = 96, this.maximumGap = .25}) {
    if (capacity < 2 ||
        capacity > 65536 ||
        !maximumGap.isFinite ||
        maximumGap <= 0) {
      throw ArgumentError('history bounds');
    }
    _ring = List.filled(capacity, null);
  }
  final FeatureSchema schema;
  final int capacity;
  final double maximumGap;
  late final List<_Observation?> _ring;
  int _head = 0, _size = 0;
  String? _attachment;
  String? _rig;
  int get length => _size;
  int? get solvedContacts => _size == 0 ? null : _fromEnd(0).solved;
  _Observation _fromEnd(int i) {
    RangeError.checkValidIndex(i, _ring, 'index', _size);
    return _ring[(_head - 1 - i) % capacity]!;
  }

  void clear() {
    _head = _size = 0;
    _ring.fillRange(0, capacity, null);
    _attachment = _rig = null;
  }

  void observe(
    double seconds,
    Placement actor,
    PoseBuffer pose, {
    V3? velocity,
    double? phase,
    int? contacts,
    int? solved,
    String? attachment,
    bool teleport = false,
  }) {
    if (!seconds.isFinite) {
      clear();
      throw ArgumentError('invalid timestamp');
    }
    final prev = _size > 0 ? _fromEnd(0) : null;
    final dt = seconds - (prev?.root.seconds ?? seconds);
    if (teleport ||
        dt <= 0 ||
        dt > maximumGap ||
        attachment != _attachment ||
        _rig != pose.skeleton.fingerprint) {
      clear();
    }
    final before = _size == 0 ? null : prev;
    final h = actor.rotation.heading;
    final j = [for (final i in schema.joints) pose.frame(i).position];
    final v =
        velocity ??
        (before == null
            ? V3.zero
            : (actor.position - before.root.position) * (1 / dt));
    _attachment = attachment;
    _rig = pose.skeleton.fingerprint;
    _add(
      _Observation(
        PathSample(seconds, actor.position, v, h),
        j,
        before == null
            ? null
            : [
                for (int i = 0; i < j.length; i++)
                  (j[i] - before.joints[i]) * (1 / dt),
              ],
        before == null ? null : _angle(h - before.root.heading) / dt,
        phase,
        contacts,
        solved,
      ),
    );
  }

  void _add(_Observation o) {
    _ring[_head] = o;
    _head = (_head + 1) % capacity;
    _size = min(_size + 1, capacity);
  }

  List<PathSample> trajectory([List<PathSample> future = const []]) {
    final now = _fromEnd(0).root;
    final path = <PathSample>[];
    for (int i = _size - 1; i >= 0; i--) {
      final f = _fromEnd(i).root;
      path.add(
        PathSample(
          f.seconds - now.seconds,
          (f.position - now.position).turn(-now.heading),
          f.velocity.turn(-now.heading),
          _angle(f.heading - now.heading),
        ),
      );
    }
    return path..addAll(future);
  }

  PoseFeatures query(List<PathSample> future) {
    final a = _fromEnd(0);
    return schema.describe(
      trajectory(future),
      angularVelocity: a.turn,
      joints: a.joints,
      speeds: a.speeds,
      phase: a.phase,
      contacts: a.contact,
    );
  }

  GraphData save() => {
    'rig': _rig,
    'schema': schema.signature,
    'attachment': _attachment,
    'frames': [for (int i = _size - 1; i >= 0; i--) _fromEnd(i).json()],
  };
  void restore(GraphData state) {
    final frames = _list(state['frames'], 'history');
    if (state['schema'] != schema.signature || frames.length > capacity) {
      _bad('history', 'incompatible');
    }
    List<V3> vecs(dynamic a) => [
      for (final v in _list(a, 'history.joint')) V3.read(List<num>.from(v)),
    ];
    final values = <_Observation>[];
    for (final f in frames) {
      final t = _num(f['t'], 'time'),
          j = vecs(f['j']),
          d = f['d'] == null ? null : vecs(f['d']);
      if (j.length != schema.joints.length ||
          d != null && j.length != d.length ||
          values.isNotEmpty && values.last.root.seconds >= t) {
        _bad('history', 'invalid sample');
      }
      values.add(
        _Observation(
          PathSample(
            t,
            V3.read(List<num>.from(f['p'])),
            V3.read(List<num>.from(f['v'])),
            _num(f['a'], 'heading'),
          ),
          j,
          d,
          f['w'],
          f['phase'],
          f['contact'],
          f['solved'],
        ),
      );
    }
    clear();
    _attachment = state['attachment'];
    _rig = state['rig'];
    for (final a in values) {
      _add(a);
    }
  }
}
