part of '../core/lifecycle.dart';

class PhysicalBody {
  PhysicalBody(
    this.joint,
    this.position, {
    this.mass = 1,
    this.radius = .06,
    this.velocity = V3.zero,
  }) {
    if (mass <= 0 || radius < 0) throw ArgumentError('invalid mass or radius');
  }
  final int joint;
  final double mass, radius;
  V3 position, velocity;
  V3? drive;
  double stiffness = 0;
  bool pinned = false, contact = false;
}

typedef BoneLink = ({int a, int b, double length});
typedef BendLimit = ({int a, int b, int c, double minAngle, double maxAngle});

abstract interface class PhysicsAdapter {
  Map<int, PhysicalBody> get bodies;
  void add(PhysicalBody body);
  void connect(BoneLink link);
  void limit(BendLimit limit);
  void impulse(int joint, V3 impulse);
  void advance(double dt);
  void clear();
}

/// Position-based particle ragdoll. Angular constraints are distance bounds
/// across a triangle of fixed-length links via the law of cosines.
class PlanePhysics implements PhysicsAdapter {
  PlanePhysics({
    this.floor = 0,
    this.gravity = 9.81,
    this.iterations = 32,
    this.step = 1 / 120,
  }) {
    if (step <= 0 || iterations <= 0) {
      throw ArgumentError('invalid physics settings');
    }
  }
  final double floor, gravity, step;
  final int iterations;
  double _remainder = 0;
  @override
  final Map<int, PhysicalBody> bodies = {};
  final _links = <BoneLink>[],
      _limits = <({int a, int b, double low, double high})>[];
  List<BoneLink> get links => List.unmodifiable(_links);
  @override
  void add(PhysicalBody body) {
    if (bodies.containsKey(body.joint)) throw ArgumentError('duplicate body');
    bodies[body.joint] = body;
  }

  @override
  void connect(BoneLink link) {
    if (!bodies.containsKey(link.a) ||
        !bodies.containsKey(link.b) ||
        link.length <= 1e-8) {
      throw ArgumentError('invalid connection');
    }
    _links.add(link);
  }

  @override
  void limit(BendLimit limit) {
    double distance(int a, int b) => _links
        .firstWhere((e) => e.a == a && e.b == b || e.a == b && e.b == a)
        .length;
    final u = distance(limit.a, limit.b), v = distance(limit.b, limit.c);
    double across(double angle) =>
        sqrt(max(0.0, u * u + v * v - 2 * u * v * cos(angle)));
    if (limit.minAngle < 0 ||
        limit.maxAngle > pi ||
        limit.maxAngle < limit.minAngle) {
      throw ArgumentError('invalid angular range');
    }
    _limits.add((
      a: limit.a,
      b: limit.c,
      low: across(limit.minAngle),
      high: across(limit.maxAngle),
    ));
  }

  @override
  void impulse(int joint, V3 impulse) {
    final b = bodies[joint]!;
    b.velocity = b.velocity + impulse * (1 / b.mass);
  }

  @override
  void clear() {
    bodies.clear();
    _links.clear();
    _limits.clear();
    _remainder = 0;
  }

  @override
  void advance(double dt) {
    _stepTime(dt);
    _remainder += dt;
    while (_remainder + 1e-10 >= step) {
      _integrate(step);
      _remainder -= step;
    }
  }

  void _fit(int a, int b, double low, double high) {
    final u = bodies[a]!, v = bodies[b]!, d = v.position - u.position;
    final n = d.length,
        l = u.pinned ? 0.0 : 1 / u.mass,
        r = v.pinned ? 0.0 : 1 / v.mass;
    if (l + r == 0 || n >= low && n <= high) return;
    final c = d.unit(V3.right) * ((n - n.clamp(low, high)) / (l + r));
    u.position = u.position + c * l;
    v.position = v.position - c * r;
  }

  void _integrate(double dt) {
    final old = <int, V3>{};
    for (final b in bodies.values) {
      old[b.joint] = b.position;
      if (b.pinned) {
        b.position = b.drive!;
        continue;
      }
      var force = -V3.up * gravity;
      if (b.drive != null && b.stiffness > 0) {
        force =
            force +
            (b.drive! - b.position) * b.stiffness -
            b.velocity * (1.6 * sqrt(b.stiffness));
      }
      b.velocity = (b.velocity + force * dt) * exp(-1.35 * dt);
      b.position = b.position + b.velocity * dt;
    }
    for (int i = 0; i < iterations; i++) {
      for (final e in _limits) {
        _fit(e.a, e.b, e.low, e.high);
      }
      for (final e in _links) {
        _fit(e.a, e.b, e.length, e.length);
      }
      for (final b in bodies.values) {
        if (!b.pinned && b.position.y < floor + b.radius) {
          b.position = b.position.withY(floor + b.radius);
        }
      }
    }
    for (final b in bodies.values) {
      b.contact = b.position.y <= floor + b.radius + 1e-5;
      b.velocity = (b.position - old[b.joint]!) * (1 / dt);
      if (b.contact) b.velocity = b.velocity.flat * max(0.0, 1 - 22 * dt);
      if (b.velocity.length < .0005) b.velocity = V3.zero;
    }
  }
}

enum PhysicalMode { animated, partial, falling, resting, recovering }

/// Visibility and drive weights are distinct. A full takeover continues from
/// the last two finalized poses. The graph remains live during recovery.
class PhysicalAnimation {
  PhysicalAnimation(
    this.rig,
    this.backend, {
    required this.pelvis,
    required this.head,
    required this.left,
    required this.right,
    required this.faceUpClip,
    required this.faceDownClip,
    required Iterable<int> joints,
    this.masses = const {},
    this.radii = const {},
    this.limits = const [],
    this.sleepSpeed = .09,
    this.sleepTime = .25,
  }) : joints = List.unmodifiable(joints.toSet().toList()..sort()) {
    if (!this.joints.toSet().containsAll([pelvis, head, left, right]) ||
        [faceUpClip, faceDownClip].any(
          (c) => c.skeletonFingerprint != rig.fingerprint || c.duration <= 0,
        )) {
      throw ArgumentError('missing body landmarks or recovery clip');
    }
  }
  final SkeletonDefinition rig;
  final PhysicsAdapter backend;
  final int pelvis, head, left, right;
  final List<int> joints;
  final Map<int, double> masses, radii;
  final List<BendLimit> limits;
  final MotionClip faceUpClip, faceDownClip;
  final double sleepSpeed, sleepTime;
  PhysicalMode mode = PhysicalMode.animated;
  final _parents = <int, int>{};
  final _links = <BoneLink>[];
  Map<int, double> _partialWeights = const {};
  double? _partialRemaining;
  Map<int, double> get partialWeights => Map.unmodifiable(_partialWeights);
  double _quiet = 0, _time = 0;
  bool _closed = false;
  bool get ownsRoot =>
      mode == PhysicalMode.falling ||
      mode == PhysicalMode.resting ||
      mode == PhysicalMode.recovering;
  bool get allowsSteps => !ownsRoot;
  bool get faceUp {
    final b = backend.bodies;
    final across = b[right]!.position - b[left]!.position,
        axis = b[head]!.position - b[pelvis]!.position;
    return axis.cross(across).y >= 0;
  }

  ClipSampler? _recovery;
  InertialDecay? _entry, _exit;
  PoseBuffer? _last, _previous;
  String? get recovery => _recovery?.clip.id;
  void _validatePartial(Map<int, double> weights, double? duration) {
    if (duration != null && (!duration.isFinite || duration <= 0)) {
      throw ArgumentError.value(duration, 'partialDuration');
    }
    for (final entry in weights.entries) {
      final w = entry.value;
      if (!joints.contains(entry.key) || !w.isFinite || w < 0 || w > 1) {
        throw ArgumentError.value(entry, 'weights');
      }
    }
  }

  void seed(
    PoseBuffer previous,
    Placement previousActor,
    PoseBuffer current,
    Placement actor,
    double dt, {
    bool full = true,
    Map<int, double> weights = const {},
    double? partialDuration,
  }) {
    if (_closed) throw StateError('disposed');
    _stepTime(dt);
    _validatePartial(weights, partialDuration);
    reset();
    _interval = dt;
    for (final i in joints) {
      final p = current.frame(i, actor).position,
          q = previous.frame(i, previousActor).position;
      backend.add(
        PhysicalBody(
          i,
          p,
          velocity: (p - q) * (1 / dt),
          mass: masses[i] ?? 1,
          radius: (radii[i] ?? .055) * actor.scale,
        ),
      );
    }
    for (final i in joints) {
      int parent = rig.joints[i].parent;
      while (parent >= 0 && !backend.bodies.containsKey(parent)) {
        parent = rig.joints[parent].parent;
      }
      if (parent < 0) continue;
      _parents[i] = parent;
      final link = (
        a: parent,
        b: i,
        length: (backend.bodies[parent]!.position - backend.bodies[i]!.position)
            .length,
      );
      backend.connect(link);
      _links.add(link);
    }
    for (final limit in limits) {
      backend.limit(limit);
    }
    mode = full ? PhysicalMode.falling : PhysicalMode.partial;
    if (!full) {
      _partialWeights = Map.of(weights);
      _partialRemaining = partialDuration;
    }
    _last = PoseBuffer(rig)..copyFrom(current);
    _previous = PoseBuffer(rig)..copyFrom(previous);
  }

  Map<int, double> _defaultPartialWeights(int joint) {
    final map = <int, double>{};
    int? current = joint;
    var weight = .8, depth = 0;
    while (current != null &&
        backend.bodies.containsKey(current) &&
        depth < 3) {
      map[current] = max(map[current] ?? 0, weight);
      current = _parents[current];
      weight *= .65;
      depth++;
    }
    final childWeight = (map[joint] ?? 0) * .7;
    for (final e in _parents.entries) {
      if (e.value == joint && backend.bodies.containsKey(e.key)) {
        map[e.key] = max(map[e.key] ?? 0, childWeight);
      }
    }
    return map;
  }

  void hit(
    int joint,
    V3 impulse, {
    Map<int, double> weights = const {},
    double? partialDuration,
  }) {
    if (_closed) throw StateError('disposed');
    if (!backend.bodies.containsKey(joint)) {
      throw ArgumentError.value(joint, 'joint', 'No active physical body');
    }
    _validatePartial(weights, partialDuration);
    if (mode == PhysicalMode.recovering) {
      final last = _last!, prev = _previous!, p = _recoveryActor!;
      seed(prev, p, last, p, _interval);
    }
    if (mode == PhysicalMode.partial) {
      if (weights.isNotEmpty) {
        _partialWeights = Map.of(weights);
      } else if (_partialWeights.isEmpty) {
        _partialWeights = _defaultPartialWeights(joint);
      }
      if (partialDuration != null) {
        _partialRemaining = partialDuration;
      }
    }
    if (mode == PhysicalMode.resting) mode = PhysicalMode.falling;
    _quiet = 0;
    backend.impulse(joint, impulse);
  }

  Placement? _recoveryActor;
  double _interval = 1 / 120;
  bool beginRecovery(CollisionWorld world, Placement actor, Hull capsule) {
    if (mode != PhysicalMode.resting) return false;
    final hips = backend.bodies[pelvis]!.position;
    final support = world.probe(hips + V3.up * .12, capsule.height);
    if (support == null ||
        !support.valid ||
        support.normal.y < cos(capsule.slope) ||
        !world.clear(support.position, capsule)) {
      return false;
    }
    _recovery = ClipSampler(faceUp ? faceUpClip : faceDownClip);
    _time = 0;
    _recoveryActor = Placement(support.position, actor.rotation, actor.scale);
    _entry = InertialDecay(
      _last!,
      _previous,
      _interval,
      min(.32, _recovery!.clip.duration * .5),
    );
    mode = PhysicalMode.recovering;
    return true;
  }

  Placement apply(
    PoseBuffer pose,
    Placement actor,
    double dt, {
    Map<int, double> weights = const {},
    Map<int, double> drive = const {},
  }) {
    if (_closed) throw StateError('disposed');
    _stepTime(dt);
    _interval = dt;
    if (mode == PhysicalMode.animated) {
      if (_exit != null) {
        _exit!.apply(pose, _time);
        _time += dt;
        if (_time >= _exit!.duration) _exit = null;
      }
      return actor;
    }
    if (mode == PhysicalMode.recovering) {
      final sampler = _recovery!;
      // Recovery owns the full pose while it is active; graph or montage
      // motion resumes only after the graph takes ownership back.
      pose.resetToReference();
      sampler.sampleAt(pose, min(_time, sampler.clip.duration));
      _entry!.apply(pose, _time);
      _time += dt;
      _remember(pose);
      final result = _recoveryActor!;
      if (_time > sampler.clip.duration + dt * .5) {
        _exit = InertialDecay(_last!, _previous, dt, .22);
        _time = 0;
        backend.clear();
        _links.clear();
        _parents.clear();
        mode = PhysicalMode.animated;
        _recovery = null;
        _entry = null;
      }
      return result;
    }
    final full = ownsRoot, bodies = backend.bodies;
    final effective = full
        ? const <int, double>{}
        : weights.isNotEmpty
        ? weights
        : _partialWeights;
    for (final b in bodies.values) {
      final w = full ? 1.0 : (effective[b.joint] ?? 0).clamp(0.0, 1.0);
      b.pinned = !full && w <= 0;
      b.drive = pose.frame(b.joint, actor).position;
      b.stiffness = drive[b.joint] ?? (full ? 0 : 85 * w);
    }
    backend.advance(dt);
    if (full) {
      // Preserve unmapped joints too. The graph may be sampling a montage.
      pose.copyFrom(_last!);
      final p = bodies[pelvis]!.position;
      final floor = backend is PlanePhysics
          ? (backend as PlanePhysics).floor
          : actor.position.y;
      actor = Placement(p.withY(floor), actor.rotation, actor.scale);
      pose.moveWorld(pelvis, p, actor);
      if (bodies.values.any((b) => b.contact) &&
          bodies.values.every((b) => b.velocity.length < sleepSpeed)) {
        _quiet += dt;
        if (_quiet >= sleepTime) mode = PhysicalMode.resting;
      } else {
        _quiet = 0;
      }
    }
    for (final i in joints) {
      final children = _parents.entries
          .where((e) => e.value == i)
          .map((e) => e.key);
      if (children.isEmpty) {
        if (full && _last != null) pose.orient(i, _last!.orientation(i));
        continue;
      }
      final f = pose.frame(i, actor);
      var turn = Rotation.identity;
      double sum = 0;
      for (final j in children) {
        final amount = full ? 1.0 : (effective[j] ?? 0).clamp(0.0, 1.0);
        if (amount == 0) continue;
        final axis = pose.frame(j, actor).position - f.position;
        final goal = bodies[j]!.position - bodies[i]!.position;
        final align = Rotation.between(axis, goal);
        sum += amount;
        turn = turn.mix(align, amount / sum);
      }
      if (sum > 0) {
        pose.orientWorld(i, turn.scaled(min(1.0, sum)) * f.rotation, actor);
      }
    }
    _remember(pose);
    final remaining = _partialRemaining;
    if (!full && remaining != null) {
      _partialRemaining = remaining - dt;
      if (remaining <= dt + 1e-9) releasePartial();
    }
    return actor;
  }

  void _remember(PoseBuffer p) {
    _previous!.copyFrom(_last!);
    _last!.copyFrom(p);
  }

  void releasePartial({bool blend = true}) {
    if (mode != PhysicalMode.partial) return;
    if (blend && _last != null && _previous != null) {
      _exit = InertialDecay(_last!, _previous, _interval, .18);
      _time = 0;
    }
    backend.clear();
    _links.clear();
    _parents.clear();
    _partialWeights = const {};
    _partialRemaining = null;
    mode = PhysicalMode.animated;
  }

  InertialDecay _copyDecay(InertialDecay d) {
    final source = PoseBuffer(rig)..copyFrom(d.source);
    final previous = d.previous == null
        ? null
        : (PoseBuffer(rig)..copyFrom(d.previous!));
    final copy = InertialDecay(
      source,
      previous,
      d.interval,
      d.duration,
      mask: d.mask,
      maxVelocity: d.maxVelocity,
      durations: d.durations,
    );
    copy.offset.setAll(0, d.offset);
    copy.velocity.setAll(0, d.velocity);
    if (d._start != null) {
      copy._start = PoseBuffer(rig)..copyFrom(d._start!);
    }
    copy._velocityReady = d._velocityReady;
    return copy;
  }

  void Function() checkpoint() {
    if (_closed) throw StateError('disposed');
    final savedMode = mode, savedQuiet = _quiet, savedTime = _time;
    final savedInterval = _interval;
    final savedLast = _last == null
        ? null
        : (PoseBuffer(rig)..copyFrom(_last!));
    final savedPrevious = _previous == null
        ? null
        : (PoseBuffer(rig)..copyFrom(_previous!));
    final savedParents = Map<int, int>.of(_parents);
    final savedLinks = List<BoneLink>.of(_links);
    final savedWeights = Map<int, double>.of(_partialWeights);
    final savedRemaining = _partialRemaining;
    final plane = backend is PlanePhysics ? backend as PlanePhysics : null;
    final remainder = plane?._remainder;
    final savedEntry = _entry == null ? null : _copyDecay(_entry!);
    final savedExit = _exit == null ? null : _copyDecay(_exit!);
    final savedRecovery = _recovery?.clip;
    final savedRecoveryActor = _recoveryActor;
    final savedBodies = [
      for (final b in backend.bodies.values)
        (
          joint: b.joint,
          position: b.position,
          velocity: b.velocity,
          mass: b.mass,
          radius: b.radius,
          drive: b.drive,
          stiffness: b.stiffness,
          pinned: b.pinned,
          contact: b.contact,
        ),
    ];
    return () {
      if (_closed) throw StateError('disposed');
      backend.clear();
      if (plane != null && remainder != null) plane._remainder = remainder;
      for (final saved in savedBodies) {
        final b =
            PhysicalBody(
                saved.joint,
                saved.position,
                mass: saved.mass,
                radius: saved.radius,
                velocity: saved.velocity,
              )
              ..drive = saved.drive
              ..stiffness = saved.stiffness
              ..pinned = saved.pinned
              ..contact = saved.contact;
        backend.add(b);
      }
      for (final link in savedLinks) {
        backend.connect(link);
      }
      // An animation-owned checkpoint has no bodies or links to constrain.
      if (savedBodies.isNotEmpty) {
        for (final limit in limits) {
          backend.limit(limit);
        }
      }
      _parents
        ..clear()
        ..addAll(savedParents);
      _links
        ..clear()
        ..addAll(savedLinks);
      _partialWeights = Map.of(savedWeights);
      _partialRemaining = savedRemaining;
      _quiet = savedQuiet;
      _time = savedTime;
      _interval = savedInterval;
      mode = savedMode;
      _last = savedLast == null ? null : (PoseBuffer(rig)..copyFrom(savedLast));
      _previous = savedPrevious == null
          ? null
          : (PoseBuffer(rig)..copyFrom(savedPrevious));
      _entry = savedEntry == null ? null : _copyDecay(savedEntry);
      _exit = savedExit == null ? null : _copyDecay(savedExit);
      _recovery = savedRecovery == null ? null : ClipSampler(savedRecovery);
      _recoveryActor = savedRecoveryActor;
    };
  }

  void reset() {
    backend.clear();
    _parents.clear();
    _links.clear();
    mode = PhysicalMode.animated;
    _exit = _entry = null;
    _last = _previous = null;
    _partialWeights = const {};
    _partialRemaining = null;
    _quiet = _time = 0;
    _recovery = null;
    _recoveryActor = null;
  }

  void dispose() {
    reset();
    _closed = true;
  }
}
