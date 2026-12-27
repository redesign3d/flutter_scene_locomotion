part of '../core/lifecycle.dart';

enum MoveFrame { camera, actor, world }

enum MovementMode { walk, flying, disabled }

class CharacterInput {
  const CharacterInput({
    this.move = V3.zero,
    this.look = 0,
    this.camera = 0,
    this.frame = MoveFrame.camera,
    this.turn = 0,
    this.jump = false,
    this.sprint = false,
    this.crouch = false,
    this.aim = false,
    this.mode = MovementMode.walk,
  });
  final V3 move;
  final double look, camera, turn;
  final MoveFrame frame;
  final bool jump, sprint, crouch, aim;
  final MovementMode mode;
  V3 direction(double heading) =>
      (mode == MovementMode.flying ? move : move.flat).limit(1).turn(
        switch (frame) {
          MoveFrame.camera => camera,
          MoveFrame.actor => heading,
          MoveFrame.world => 0,
        },
      );
}

class MotorSettings {
  const MotorSettings({
    this.hull = const Hull(),
    this.lowHeight = 1.15,
    this.walk = 1.5,
    this.sprint = 5,
    this.crouch = 1,
    this.acceleration = 12,
    this.braking = 18,
    this.turnRate = 5,
    this.airControl = .24,
    this.gravity = 16,
    this.launch = 5.8,
    this.windup = .08,
    this.buffer = .14,
    this.coyote = .09,
  });
  final Hull hull;
  final double lowHeight,
      walk,
      sprint,
      crouch,
      acceleration,
      braking,
      turnRate,
      airControl,
      gravity,
      launch,
      windup,
      buffer,
      coyote;
}

class MotorFrame {
  const MotorFrame(
    this.actor,
    this.collision,
    this.velocity,
    this.acceleration,
    this.actual, {
    this.impact = 0,
    this.headingError = 0,
    this.crouched = false,
    this.requested = false,
    this.launched = false,
    this.clearance = true,
  });
  final Placement actor;
  final CollisionResult collision;
  final V3 velocity, acceleration;
  final RootMotionDelta actual;
  final double impact, headingError;
  final bool crouched, requested, launched, clearance;
  V3 get local => velocity.turn(-actor.rotation.heading);

  /// An external motor may publish the same actual movement, bypassing integration.
  void publish(
    AnimationInstance graph,
    MovementInputs inputs,
    double dt, {
    bool aiming = false,
  }) {
    inputs.submit(
      graph,
      dt: dt,
      dx: velocity.x * dt,
      dz: velocity.z * dt,
      vertical: velocity.y,
      grounded: collision.grounded,
      aimHeading: aiming ? actor.rotation.heading : null,
      facing: actor.rotation.heading,
      turnRate: actual.yaw / dt,
      crouch: crouched,
      jump: requested,
      clearance: clearance,
    );
  }
}

/// Fixed step motor. Call after pose proposal. Platform motion is excluded from
/// the gait clock. Collision rejects travel immediately and never banks it.
class CharacterController {
  CharacterController(
    this.world, {
    this.settings = const MotorSettings(),
    Placement start = const Placement(),
  }) {
    reset(start);
  }
  final CollisionWorld world;
  final MotorSettings settings;
  late Placement actor;
  late CollisionResult collision;
  V3 velocity = V3.zero;
  double _grace = 0, _queued = 0, _launchIn = -1, _turnSign = 1;
  bool _pressed = false;
  Hull hull(bool low) {
    final h = settings.hull;
    return Hull(
      radius: h.radius * actor.scale,
      height: (low ? settings.lowHeight : h.height) * actor.scale,
      step: h.step * actor.scale,
      snap: h.snap * actor.scale,
      slope: h.slope,
    );
  }

  void reset(Placement start) {
    actor = start;
    velocity = V3.zero;
    _queued = _grace = 0;
    _launchIn = -1;
    _pressed = false;
    _turnSign = 1;
    collision = world.sweep(
      actor.position,
      V3.zero,
      hull(false),
      supported: false,
    );
  }

  void Function() checkpoint() {
    final p = actor,
        v = velocity,
        c = collision,
        g = _grace,
        q = _queued,
        l = _launchIn,
        s = _turnSign,
        j = _pressed;
    return () {
      actor = p;
      velocity = v;
      collision = c;
      _grace = g;
      _queued = q;
      _launchIn = l;
      _turnSign = s;
      _pressed = j;
    };
  }

  MotorFrame step(
    double dt,
    CharacterInput input, {
    RootMotionDelta motion = const RootMotionDelta(),
    RootAuthority authority = const RootAuthority(),
  }) {
    _stepTime(dt);
    final cfg = settings,
        free = input.mode == MovementMode.flying,
        enabled = input.mode != MovementMode.disabled;
    final hit = collision.floor;
    if (hit != null) {
      final support = world.support(hit.id);
      if (support != null) {
        final delta = support * hit.support.inverse;
        final translated = delta * actor;
        final follow = world.sweep(
          actor.position,
          translated.position - actor.position,
          hull(input.crouch),
        );
        actor = Placement(follow.position, translated.rotation, actor.scale);
      }
    }
    final start = actor.position, yaw = actor.rotation.heading;
    final low = input.crouch || !world.clear(start, hull(false)),
        shape = hull(low);
    final clear = world.clear(start + V3.up * .12, shape);
    final grounded = collision.grounded;
    _grace = grounded ? cfg.coyote : max(0, _grace - dt);
    _queued = max(0, _queued - dt);
    if (input.jump && !_pressed && enabled && !free) _queued = cfg.buffer + dt;
    _pressed = input.jump;
    if (!enabled || free) {
      _queued = 0;
      _launchIn = -1;
    }
    final request =
        (_grace > 0 || grounded) &&
        _queued > 0 &&
        _launchIn < 0 &&
        clear &&
        !low;
    if (request) {
      _launchIn = cfg.windup;
      _queued = 0;
    }
    var launched = false;
    if (_launchIn >= 0) {
      _launchIn -= dt;
      if (_launchIn <= 1e-10) {
        launched = clear && !low;
        _launchIn = -1;
        _grace = 0;
      }
    }
    final wish = enabled ? input.direction(yaw) : V3.zero;
    final target =
        wish *
        (low
            ? cfg.crouch
            : input.sprint
            ? cfg.sprint
            : cfg.walk);
    final before = velocity;
    final slowing =
        target.length < velocity.flat.length || target.dot(velocity) < 0;
    final dv = (target - velocity).flat.limit(
      (slowing ? cfg.braking : cfg.acceleration) *
          dt *
          (grounded || free ? 1 : cfg.airControl),
    );
    final vy = free
        ? target.y
        : launched
        ? cfg.launch
        : (grounded ? 0 : velocity.y) - cfg.gravity * dt;
    final v = (velocity + dv).withY(vy);
    final facing = input.aim
        ? input.look
        : input.turn != 0
        ? yaw + input.turn * dt
        : v.flat.length > .02
        ? v.heading
        : yaw;
    var diff = _angle(facing - yaw);
    if ((diff.abs() - pi).abs() < 1e-7) diff = _turnSign * pi;
    if (diff.abs() > .001) _turnSign = diff.sign;
    final local = v.turn(-yaw) * dt;
    final move = authority.select(
      motion * actor.scale,
      RootMotionDelta(
        x: local.x,
        y: local.y,
        z: local.z,
        yaw: diff.clamp(-cfg.turnRate * dt, cfg.turnRate * dt),
      ),
    );
    final angle = authority.yaw == MotionOwner.controller
        ? motion.yaw
        : move.yaw;
    collision = world.sweep(
      start,
      move.translation.turn(yaw),
      shape,
      supported: grounded && !free && !launched,
    );
    final actual = collision.position - start;
    final travel = actual.turn(-yaw);
    final impact = !grounded && collision.grounded ? max(0.0, -vy) : 0.0;
    velocity = (actual * (1 / dt)).withY(
      collision.grounded || collision.ceiling ? 0 : actual.y / dt,
    );
    actor = Placement(
      collision.position,
      Rotation.heading(yaw + angle),
      actor.scale,
    );
    return MotorFrame(
      actor,
      collision,
      velocity,
      (velocity - before) * (1 / dt),
      RootMotionDelta(x: travel.x, y: travel.y, z: travel.z, yaw: angle),
      impact: impact,
      headingError: _angle(diff - angle),
      crouched: low,
      requested: request,
      launched: launched,
      clearance: clear,
    );
  }
}
