part of '../core/lifecycle.dart';

/// Every solver reports the actual remaining distance, including clamping.
typedef SolveResult = ({double error, bool limited, int iterations});

final class TwoBoneIK {
  const TwoBoneIK(this.upper, this.lower, this.end);
  final int upper, lower, end;

  /// World-space construction for hosts which already own skinned node
  /// transforms. The same geometry drives the joint-buffer solver below.
  static ({V3 middle, V3 end, bool limited}) geometry(
    V3 a,
    V3 b,
    V3 c,
    V3 target, {
    required V3 pole,
    V3? fallbackBend,
    double margin = 0,
  }) {
    final u = (b - a).length, v = (c - b).length;
    if (min(u, v) < 1e-8) throw ArgumentError('degenerate chain');
    if (!margin.isFinite || margin < 0 || margin >= min(u, v)) {
      throw ArgumentError.value(margin);
    }
    final d = target - a, dir = d.unit((c - a).unit((b - a).unit()));
    final reach = d.length
        .clamp(max(1e-8, (u - v).abs() + margin), u + v - margin)
        .toDouble();
    final perpendicular = dir.cross(dir.x.abs() < .8 ? V3.right : V3.up).unit();
    final fallback =
        fallbackBend?.projectPlane(dir).unit(perpendicular) ?? perpendicular;
    final tangent = (pole - a)
        .projectPlane(dir)
        .unit((b - a).projectPlane(dir).unit(fallback));
    final axis = (u * u - v * v + reach * reach) / (2 * reach);
    final elbow =
        a + dir * axis + tangent * sqrt(max(0.0, u * u - axis * axis));

    return (
      middle: elbow,
      end: a + dir * reach,
      limited: (d.length - reach).abs() > 1e-7,
    );
  }

  SolveResult solve(
    PoseBuffer pose,
    V3 target, {
    required V3 pole,
    Placement parent = const Placement(),
    Rotation? orientation,
    double weight = 1,
  }) {
    if (pose.skeleton.joints[lower].parent != upper ||
        pose.skeleton.joints[end].parent != lower ||
        weight < 0 ||
        weight > 1) {
      throw ArgumentError('expected a contiguous chain and normalized weight');
    }
    final a = pose.frame(upper, parent).position,
        b = pose.frame(lower, parent).position,
        c = pose.frame(end, parent).position;
    final solved = geometry(a, b, c, target, pole: pole);
    final qa = pose.orientation(upper), qb = pose.orientation(lower);
    pose.orientWorld(
      upper,
      Rotation.between(b - a, solved.middle - a) *
          pose.frame(upper, parent).rotation,
      parent,
    );
    final mid = pose.frame(lower, parent), tip = pose.frame(end, parent);
    pose.orientWorld(
      lower,
      Rotation.between(tip.position - mid.position, solved.end - mid.position) *
          mid.rotation,
      parent,
    );
    if (weight < 1) {
      pose.orient(upper, qa.mix(pose.orientation(upper), weight));
      pose.orient(lower, qb.mix(pose.orientation(lower), weight));
    }
    if (orientation != null) {
      pose.orientWorld(
        end,
        pose.frame(end, parent).rotation.mix(orientation, weight),
        parent,
      );
    }
    return (
      error: (pose.frame(end, parent).position - target).length,
      limited: solved.limited,
      iterations: 1,
    );
  }
}

/// Cyclic coordinate descent with per-joint rest-relative cone limits.
final class ChainIK {
  ChainIK(
    List<int> joints, {
    this.iterations = 32,
    this.tolerance = .001,
    Map<int, double> limits = const {},
  }) : joints = List.unmodifiable(joints),
       limits = Map.unmodifiable(limits) {
    if (joints.length < 2 ||
        tolerance <= 0 ||
        iterations <= 0 ||
        limits.values.any((a) => a < 0 || a > pi)) {
      throw ArgumentError('invalid chain');
    }
  }
  final List<int> joints;
  final Map<int, double> limits;
  final int iterations;
  final double tolerance;
  SolveResult solve(
    PoseBuffer pose,
    V3 goal, {
    Placement parent = const Placement(),
    V3? pole,
  }) {
    for (var i = 1; i < joints.length; i++) {
      if (pose.skeleton.joints[joints[i]].parent != joints[i - 1]) {
        throw ArgumentError('disconnected chain');
      }
    }
    final tip = joints.last;
    V3 end() => pose.frame(tip, parent).position;
    final start = pose.frame(joints.first, parent).position;
    final reach = joints
        .skip(1)
        .fold(
          0.0,
          (a, i) =>
              a +
              (pose.frame(i, parent).position -
                      pose.parentOf(i, parent).position)
                  .length,
        );
    void rotate(int i, Rotation delta) {
      pose.orientWorld(i, delta * pose.frame(i, parent).rotation, parent);
      final rest = Rotation.read(pose.skeleton.joints[i].restRotation);
      pose.orient(
        i,
        rest * (rest.inverse * pose.orientation(i)).limit(limits[i] ?? pi),
      );
    }

    if ((end() - goal).length > tolerance &&
        (end() - start).length > reach - 1e-6 &&
        (goal - start).length < reach) {
      final dir = (end() - start).unit();
      final normal = dir
          .cross((pole ?? (start + V3.up)) - start)
          .unit(dir.cross(V3.right).unit(V3.forward));
      rotate(joints[joints.length ~/ 2], Rotation.axis(normal, .32));
    }
    var n = 0;
    while (n < iterations && (end() - goal).length > tolerance) {
      for (final i in joints.reversed.skip(1)) {
        final origin = pose.frame(i, parent).position;
        rotate(i, Rotation.between(end() - origin, goal - origin));
      }
      n++;
    }
    final error = (end() - goal).length;
    return (error: error, limited: error > tolerance, iterations: n);
  }
}

enum TargetSpace { local, component, world }

enum TargetRemoval { release, hold, clear }

class PoseTarget {
  const PoseTarget(
    this.value, {
    this.space = TargetSpace.world,
    this.relativeTo,
  });
  final Placement value;
  final TargetSpace space;
  final int? relativeTo;
}

final class JointHandle {
  JointHandle._(this.index, this._rig);
  final int index;
  final String _rig;
  factory JointHandle.of(SkeletonDefinition rig, String id) =>
      JointHandle._(_joint(rig, id), rig.fingerprint);
}

/// Constraint callbacks only receive a scoped joint interface, never a scene binding.
abstract interface class PoseConstraint {
  void apply(ConstraintContext context);
}

final class ConstraintContext {
  ConstraintContext._(
    this._pose,
    this._previous,
    this._previousParent,
    this.parent,
    this.dt,
    this.target,
    this.weight,
    this._access,
    this._writes,
  );
  final PoseBuffer _pose;
  final PoseBuffer? _previous;
  final Placement? _previousParent;
  final Placement parent;
  final double dt, weight;
  final Placement target;
  final Set<int> _access, _writes;
  bool _active = true;
  SolveResult? _result;
  int _check(JointHandle j, [bool write = false]) {
    if (!_active ||
        j._rig != _pose.skeleton.fingerprint ||
        !(write ? _writes : _access).contains(j.index)) {
      throw StateError('undeclared or expired joint access');
    }
    return j.index;
  }

  Placement read(
    JointHandle j, {
    TargetSpace space = TargetSpace.world,
    bool previous = false,
  }) {
    final p = previous ? (_previous ?? _pose) : _pose;
    final i = _check(j);
    return switch (space) {
      TargetSpace.world => p.frame(
        i,
        previous ? (_previousParent ?? parent) : parent,
      ),
      TargetSpace.component => p.frame(i),
      TargetSpace.local => p.localFrame(i),
    };
  }

  void rotate(
    JointHandle joint,
    Rotation q, {
    TargetSpace space = TargetSpace.world,
  }) {
    final i = _check(joint, true), before = _pose.orientation(i);
    if (space == TargetSpace.local) {
      _pose.orient(i, q);
    } else {
      _pose.orientWorld(
        i,
        q,
        space == TargetSpace.world ? parent : const Placement(),
      );
    }
    _pose.orient(i, before.mix(_pose.orientation(i), weight));
  }
}

class LookAt implements PoseConstraint {
  LookAt(
    Map<JointHandle, double> shares, {
    this.axis = V3.forward,
    this.limit = pi / 2,
  }) : shares = Map.unmodifiable(shares) {
    if (shares.isEmpty ||
        shares.values.any((v) => v < 0) ||
        (shares.values.reduce((a, b) => a + b) - 1).abs() > .00001) {
      throw ArgumentError('invalid aim shares');
    }
  }
  final Map<JointHandle, double> shares;
  final V3 axis;
  final double limit;
  @override
  void apply(ConstraintContext c) {
    final tip = c.read(shares.keys.last);
    final turn = Rotation.between(
      tip.rotation.rotate(axis),
      c.target.position - tip.position,
    ).limit(limit);
    for (final e in shares.entries) {
      c.rotate(e.key, turn.scaled(e.value) * c.read(e.key).rotation);
    }
  }
}

class HandPlacement implements PoseConstraint {
  const HandPlacement(this.a, this.b, this.hand, this.pole);
  final JointHandle a, b, hand;
  final V3 pole;
  @override
  void apply(ConstraintContext c) {
    final result =
        TwoBoneIK(
          c._check(a, true),
          c._check(b, true),
          c._check(hand, true),
        ).solve(
          c._pose,
          c.target.position,
          pole: c.parent.world(pole),
          parent: c.parent,
          orientation: c.target.rotation,
          weight: c.weight,
        );
    c._result = result;
  }
}

class ConstraintPass {
  ConstraintPass(
    this.id,
    this.constraint, {
    required this.target,
    required Iterable<JointHandle> writes,
    Iterable<JointHandle> reads = const [],
    Iterable<String> after = const [],
    this.weight = 1,
    this.response = 22,
    this.removal = TargetRemoval.release,
  }) : writes = Set.unmodifiable(writes),
       reads = Set.unmodifiable(reads),
       after = Set.unmodifiable(after);
  final String id, target;
  final Set<JointHandle> writes, reads;
  final Set<String> after;
  final PoseConstraint constraint;
  final double weight, response;
  final TargetRemoval removal;
}

final class ProceduralPose {
  ProceduralPose(this.rig, List<ConstraintPass> passes) {
    final remaining = {for (final p in passes) p.id: p};
    if (remaining.length != passes.length) {
      throw ArgumentError('duplicate pass');
    }
    final done = <String>{},
        lastWriter = <int, String>{},
        ancestors = <String, Set<String>>{};
    while (remaining.isNotEmpty) {
      final ready = remaining.values
          .where((p) => done.containsAll(p.after))
          .firstOrNull;
      if (ready == null) {
        throw ArgumentError('missing or cyclic constraint dependency');
      }
      if (ready.weight < 0 || ready.weight > 1 || ready.response <= 0) {
        throw ArgumentError('invalid gain');
      }
      final deps = {
        ...ready.after,
        for (final id in ready.after) ...ancestors[id]!,
      };
      for (final j in {...ready.reads, ...ready.writes}) {
        if (j._rig != rig.fingerprint) throw ArgumentError('foreign handle');
        final owner = lastWriter[j.index];
        if (owner != null && !deps.contains(owner)) {
          throw ArgumentError('declare $owner before ${ready.id}');
        }
      }
      for (final j in ready.writes) {
        lastWriter[j.index] = ready.id;
      }
      ancestors[ready.id] = deps;
      _order.add(ready);
      done.add(ready.id);
      remaining.remove(ready.id);
    }
  }
  final SkeletonDefinition rig;
  final _order = <ConstraintPass>[];
  final _tracked = <String, Placement>{};
  final weights = <String, double>{};
  final diagnostics = <String, String>{};
  final residuals = <String, SolveResult>{};
  PoseBuffer? _history;
  Placement? _historyParent;
  void Function() checkpoint() {
    final p = _history == null ? null : (PoseBuffer(rig)..copyFrom(_history!)),
        lastParent = _historyParent,
        w = Map.of(weights),
        t = Map.of(_tracked);
    return () {
      reset();
      if (p != null) _history = PoseBuffer(rig)..copyFrom(p);
      _historyParent = lastParent;
      weights.addAll(w);
      _tracked.addAll(t);
    };
  }

  void reset() {
    _history = null;
    _historyParent = null;
    _tracked.clear();
    weights.clear();
    diagnostics.clear();
    residuals.clear();
  }

  void apply(
    PoseBuffer pose,
    double dt,
    Map<String, PoseTarget> targets, {
    Placement parent = const Placement(),
  }) {
    _stepTime(dt);
    if (pose.skeleton.fingerprint != rig.fingerprint) {
      throw ArgumentError('wrong rig');
    }
    diagnostics.clear();
    residuals.clear();
    for (final p in _order) {
      final ref = targets[p.target],
          k = _damping(p.response, dt),
          old = _tracked[p.id];
      var w = weights[p.id] ?? 0.0;
      if (ref == null) {
        diagnostics[p.id] = 'missing target ${p.target}';
        if (old == null) continue;
        if (p.removal == TargetRemoval.clear) w = 0;
        if (p.removal == TargetRemoval.release) w *= 1 - k;
        if (w < .0001) {
          _tracked.remove(p.id);
          weights[p.id] = 0;
          continue;
        }
      } else {
        final t = switch (ref.space) {
          TargetSpace.world => ref.value,
          TargetSpace.component => parent * ref.value,
          TargetSpace.local => pose.frame(ref.relativeTo!, parent) * ref.value,
        };
        _tracked[p.id] = old == null
            ? t
            : Placement(
                old.position.mix(t.position, k),
                old.rotation.mix(t.rotation, k),
                t.scale,
              );
        w += (p.weight - w) * k;
      }
      weights[p.id] = w;
      final c = ConstraintContext._(
        pose,
        _history,
        _historyParent,
        parent,
        dt,
        _tracked[p.id]!,
        w,
        {
          for (final j in [...p.reads, ...p.writes]) j.index,
        },
        {for (final j in p.writes) j.index},
      );
      try {
        p.constraint.apply(c);
        if (c._result != null) residuals[p.id] = c._result!;
      } finally {
        c._active = false;
      }
    }
    _historyParent = parent;
    (_history ??= PoseBuffer(rig)).copyFrom(pose);
  }
}
