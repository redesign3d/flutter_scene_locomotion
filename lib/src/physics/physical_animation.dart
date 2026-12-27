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
  void seed(
    PoseBuffer previous,
    Placement previousActor,
    PoseBuffer current,
    Placement actor,
    double dt, {
    bool full = true,
  }) {
    if (_closed) throw StateError('disposed');
    _stepTime(dt);
    reset();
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
      backend.connect((
        a: parent,
        b: i,
        length: (backend.bodies[parent]!.position - backend.bodies[i]!.position)
            .length,
      ));
    }
    for (final limit in limits) {
      backend.limit(limit);
    }
    mode = full ? PhysicalMode.falling : PhysicalMode.partial;
    _last = PoseBuffer(rig)..copyFrom(current);
    _previous = PoseBuffer(rig)..copyFrom(previous);
  }

  void hit(int joint, V3 impulse) {
    if (mode == PhysicalMode.recovering) {
      final last = _last!, prev = _previous!, p = _recoveryActor!;
      seed(prev, p, last, p, _interval);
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
    _recoveryActor = actor;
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
      sampler.sampleAt(pose, min(_time, sampler.clip.duration));
      _entry!.apply(pose, _time);
      _time += dt;
      _remember(pose);
      final result = _recoveryActor!;
      if (_time > sampler.clip.duration + dt * .5) {
        _exit = InertialDecay(_last!, _previous, dt, .22);
        _time = 0;
        backend.clear();
        mode = PhysicalMode.animated;
        _recovery = null;
        _entry = null;
      }
      return result;
    }
    final full = ownsRoot, bodies = backend.bodies;
    for (final b in bodies.values) {
      b.pinned = !full && (weights[b.joint] ?? 0) == 0;
      b.drive = pose.frame(b.joint, actor).position;
      b.stiffness = drive[b.joint] ?? (full ? 0 : 85);
    }
    backend.advance(dt);
    if (full) {
      // A ragdoll owns mapped local transforms, including twist and leaf
      // rotations. Never let a newly sampled montage bleed into their solve.
      for (final i in joints) {
        final f = _last!.localFrame(i);
        pose.move(i, f.position);
        pose.orient(i, f.rotation);
        pose.setScale(i, f.scale, f.scale, f.scale);
      }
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
        final amount = full ? 1.0 : (weights[j] ?? 0).clamp(0.0, 1.0);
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
    return actor;
  }

  void _remember(PoseBuffer p) {
    _previous!.copyFrom(_last!);
    _last!.copyFrom(p);
  }

  void reset() {
    backend.clear();
    _parents.clear();
    mode = PhysicalMode.animated;
    _exit = _entry = null;
    _last = _previous = null;
    _quiet = _time = 0;
    _recovery = null;
    _recoveryActor = null;
  }

  void dispose() {
    reset();
    _closed = true;
  }
}
