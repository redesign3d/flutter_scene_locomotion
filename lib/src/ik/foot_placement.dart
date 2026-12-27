part of '../core/lifecycle.dart';

class Sole {
  const Sole({
    this.heel = const V3(0, -.08, .04),
    this.toe = const V3(0, -.08, -.16),
    this.probe = .45,
    this.reach = .8,
    this.slope = pi / 4,
    this.capture = .22,
    this.swing = .025,
    this.tilt = .55,
  });
  final V3 heel, toe;
  final double probe, reach, slope, capture, swing, tilt;
}

final class FootState {
  FootState._(
    this.side,
    this.joint,
    this.point,
    this.hit,
    this.weight,
    this.error,
    this.impact,
    this.down,
    this.transfer,
    this.pivot,
  );
  final String side, joint;
  final V3 point;
  final SurfaceHit? hit;
  final double weight, error, impact, pivot;
  final bool down, transfer;
  bool get supported => hit != null && weight > 0;
  GraphData toJson() => {
    'side': side,
    'point': point.xyz,
    'normal': hit?.normal.xyz,
    'support': hit?.id,
    'material': hit?.material,
    'weight': weight,
    'residual': error,
    'impactSpeed': impact,
    'down': down,
    'transfer': transfer,
    'toe': pivot,
  };
}

class _Lock {
  Placement? local;
  String? id;
  double weight = 0, pivot = 0;
  V3? previous;
  bool loaded = false;
  _Lock copy() => _Lock()
    ..local = local
    ..id = id
    ..weight = weight
    ..pivot = pivot
    ..previous = previous
    ..loaded = loaded;
  void drop() {
    local = null;
    id = null;
    weight = 0;
  }
}

typedef _Plant = ({
  String side,
  SurfaceHit? hit,
  V3 goal,
  V3 offset,
  Rotation rotation,
  double speed,
  bool acquire,
  bool transfer,
});

/// Heel-to-toe support locks. Supply stance weights from the resolved sync
/// group, and call once, after collision and before event delivery.
class FootPlacement {
  FootPlacement(
    this.rig,
    this.ground, {
    this.soles = const {},
    this.pelvisRange = .28,
    this.pelvisSpeed = 1.6,
    this.response = 38,
  }) {
    for (final side in _sides) {
      rig.limb(side);
    }
  }
  final HumanoidSkeleton rig;
  final GroundQuery ground;
  final Map<String, Sole> soles;
  final double pelvisRange, pelvisSpeed, response;
  final _locks = <String, _Lock>{for (final side in _sides) side: _Lock()};
  double _height = 0;
  bool _first = true;
  double get pelvisOffset => _height;
  void reset() {
    _height = 0;
    _first = true;
    for (final side in _sides) {
      _locks[side] = _Lock();
    }
  }

  void Function() checkpoint() {
    final locks = _locks.map((k, v) => MapEntry(k, v.copy())),
        h = _height,
        first = _first;
    return () {
      _height = h;
      _first = first;
      for (final e in locks.entries) {
        _locks[e.key] = e.value.copy();
      }
    };
  }

  List<FootState> solve(
    PoseBuffer pose,
    Placement actor,
    double dt,
    Map<String, double> stance, {
    required bool grounded,
    StrideWarp? stride,
    Map<String, double> roll = const {},
    bool teleport = false,
  }) {
    _stepTime(dt);
    if (teleport) reset();
    final scale = actor.scale, requests = <_Plant>[];
    double upper = pelvisRange * scale, lower = -upper;
    for (final side in _sides) {
      final data = soles[side] ?? const Sole(),
          state = _locks[side]!,
          leg = rig.limb(side);
      final ankle = pose.frame(leg.last, actor),
          hip = pose.frame(leg.first, actor).position;
      final previous = state.pivot;
      state.pivot +=
          ((roll[side] ?? 0).clamp(0, 1) - state.pivot) *
          _damping(response, dt);
      final offset = data.heel.mix(data.toe, state.pivot);
      final raw = ankle.world(offset),
          speed = state.previous == null
              ? 0.0
              : max(0.0, (state.previous!.y - raw.y) / dt);
      state.previous = raw;
      SurfaceHit? sample(V3 p) {
        final h = ground.probe(
          p + V3.up * (data.probe * scale),
          data.reach * scale,
        );
        return h != null && h.valid && h.normal.y >= cos(data.slope) ? h : null;
      }

      final heel = sample(ankle.world(data.heel)),
          toe = sample(ankle.world(data.toe));
      SurfaceHit? hit = state.pivot > .5 ? toe ?? heel : heel ?? toe;
      if (hit != null && heel?.id == toe?.id) {
        final rise = toe!.position - heel!.position;
        final normal = (heel.normal + toe.normal)
            .unit(V3.up)
            .projectPlane(rise.unit())
            .unit(hit.normal);
        hit = SurfaceHit(
          heel.position.mix(toe.position, state.pivot),
          normal: normal,
          id: hit.id,
          material: hit.material,
          support: hit.support,
        );
      }
      final w = (stance[side] ?? 0).clamp(0.0, 1.0);
      final active =
          grounded &&
          hit != null &&
          w > .1 &&
          (raw.y - hit.position.y).abs() <= data.capture * scale;
      final wasLocked = state.local != null;
      if (!active || state.id != hit.id) state.drop();
      final acquire = active && !state.loaded;
      if (w < .1 || !grounded) state.loaded = false;
      if (active && _first) state.loaded = true;
      final normal = hit?.normal ?? V3.up;
      final tilt = Rotation.between(V3.up, normal).limit(data.tilt);
      var rotation = tilt * ankle.rotation;
      var goal = ankle.position;
      if (stride != null && grounded) {
        final pos = actor.world(
          stride.swing(actor.local(goal), actor.local(hip)),
        );
        goal = goal.mix(pos, 1 - w);
        rotation = Rotation.heading(stride.yaw * (1 - w)) * rotation;
      }
      if (hit != null && grounded) {
        final contact = goal + rotation.rotate(offset * scale);
        final height =
            (hit.position - contact).dot(normal) / max(.01, normal.y);
        goal = goal + V3.up * max(0.0, height + (1 - w) * data.swing * scale);
        if (active) {
          if (state.local == null) {
            final flat = contact + V3.up * height;
            state.local =
                hit.support.inverse *
                Placement(flat - rotation.rotate(offset * scale), rotation);
            state.id = hit.id;
          }
          final lock = hit.support * state.local!;
          state.weight += (w - state.weight) * _damping(response, dt);
          if (state.weight > .995) state.weight = 1;
          goal = goal.mix(lock.position, state.weight);
          rotation = rotation.mix(lock.rotation, state.weight);
          // Lock position is relative to the moving support. Report its actual plane.
          final marker = goal + rotation.rotate(offset * scale);
          final exact = sample(marker);
          if (exact == null || exact.id != hit.id) {
            state.drop();
            hit = null;
            goal = ankle.position;
          } else {
            hit = exact;
          }
        }
      }
      if (!grounded) {
        goal = ankle.position;
        rotation = ankle.rotation;
      }
      if (state.local != null) {
        final knee = pose.frame(leg[1], actor).position;
        final length = (knee - hip).length + (ankle.position - knee).length;
        final horiz = (goal - hip).flat.length;
        final maxY = sqrt(max(0.0, length * length - horiz * horiz));
        upper = min(upper, goal.y + maxY - hip.y - .0001);
        lower = max(lower, goal.y - maxY - hip.y);
      }
      requests.add((
        side: side,
        hit: hit,
        goal: goal,
        offset: offset,
        rotation: rotation,
        speed: speed,
        acquire: acquire,
        transfer:
            wasLocked != (state.local != null) ||
            (state.pivot - previous).abs() > .002 ||
            state.weight < .95,
      ));
    }
    final target = grounded
        ? min(
            upper,
            max(0.0, lower),
          ).clamp(-pelvisRange * scale, pelvisRange * scale)
        : 0.0;
    _height += (target - _height).clamp(-pelvisSpeed * dt, pelvisSpeed * dt);
    final hips = rig['hips'];
    pose.moveWorld(
      hips,
      pose.frame(hips, actor).position + V3.up * _height,
      actor,
    );
    final results = <FootState>[];
    for (final r in requests) {
      final state = _locks[r.side]!, leg = rig.limb(r.side);
      final knee = pose.frame(leg[1], actor).position;
      final pole = knee + actor.rotation.rotate(V3.forward) * (.15 * scale);
      final residual = grounded
          ? solveLimb(
              pose,
              leg,
              r.goal,
              pole: pole,
              parent: actor,
              orientation: r.rotation,
            ).error
          : 0.0;
      final point = pose.frame(leg.last, actor).world(r.offset);
      final missed = residual > .015 * scale;
      if (missed) state.drop();
      // Contact ownership starts on the solved plane, never while the foot is
      // still descending during an acquisition blend.
      final down =
          !_first &&
          r.acquire &&
          state.local != null &&
          !missed &&
          r.hit != null &&
          (point - r.hit!.position).dot(r.hit!.normal).abs() <= .005;
      if (down) state.loaded = true;
      results.add(
        FootState._(
          r.side,
          rig.rig.joints[leg.last].id,
          point,
          r.hit,
          state.weight,
          residual,
          r.speed,
          down,
          r.transfer,
          state.pivot,
        ),
      );
    }
    _first = false;
    return results;
  }
}

extension ContactDelivery on AnimationInstance {
  /// Call from resolve(correct: ...) with the final solved pose, before dispatch.
  void publishContacts(Iterable<FootState> feet) {
    if (_pending == null) {
      throw StateError('contacts require a motion proposal');
    }
    for (final f in feet) {
      debugger?._anchor(f);
      if (!f.down) continue;
      _r.events.queue.add({
        'at': _r.now,
        'node': 'feet',
        'id': '${f.side}.down',
        'kind': 'contact',
        'bone': f.joint,
        'payload': f.toJson(),
        'point': f.point.xyz,
      });
    }
  }

  void placeActor(Placement actor) {
    final m = Float64List(16);
    composeTrsMatrixInto(
      Float64List.fromList(actor.position.xyz),
      0,
      Float64List.fromList(actor.rotation.xyzw),
      0,
      Float64List(3)..fillRange(0, 3, actor.scale),
      0,
      m,
      0,
    );
    setActorMatrix(m);
  }
}
