import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'physics.dart';

/// An example user constraint with scoped access to one authored joint.
class ShoulderLean implements PoseConstraint {
  const ShoulderLean(this.spine);
  final JointHandle spine;
  @override
  void apply(ConstraintContext c) {
    final local = c.read(spine, space: TargetSpace.local);
    c.rotate(
      spine,
      local.rotation *
          Rotation.axis(V3.forward, c.target.position.x.clamp(-.18, .18)),
      space: TargetSpace.local,
    );
  }
}

class SurfaceConsumer {
  final marks = <GraphData>[], ripples = <GraphData>[];
  void onEvent(MotionEvent e) {
    if (e.kind != 'contact') return;
    final row = {'tick': e.tick, 'id': e.id, ...e.payload};
    marks.add(row);
    if (e.payload['material'] == 'water') ripples.add(row);
  }
}

ReferenceWorld practiceWorld() => ReferenceWorld([
  Solid('floor', const V3(-12, -1, -18), const V3(12, 0, 8), material: 'water'),
  Solid('step', const V3(-4, 0, -6), const V3(5, .12, -4)),
  Solid('wall', const V3(-4, 0, -7.2), const V3(5, 2, -7.18)),
  Solid(
    'platform',
    const V3(-2, -.28, -2),
    const V3(2, 0, 2),
    transform: const Placement(V3(6, .2, 0)),
  ),
  Solid(
    'slope',
    const V3(-2, -1, -2),
    const V3(2, .52, 2),
    slope: .25,
    transform: const Placement(V3(-7, 0, 0)),
  ),
  Solid(
    'roof',
    const V3(-2, 1.35, -2),
    const V3(2, 2, 2),
    transform: const Placement(V3(0, 0, 5)),
  ),
]);

HumanoidSkeleton workshopProfile(SkeletonDefinition rig) =>
    HumanoidSkeleton.resolve(
      rig,
      RigFamily.custom,
      overrides: {
        'hips': 'Hips',
        'spine0': 'Spine',
        'spine1': 'Chest',
        'head': 'Head',
        for (final side in ['Left', 'Right'])
          for (final part in [
            'UpperLeg',
            'LowerLeg',
            'Foot',
            'UpperArm',
            'LowerArm',
            'Hand',
          ])
            if (rig.joints.any((j) => j.name == '$side$part'))
              '${side.toLowerCase()}$part': '$side$part',
      },
    );

/// The recorded host and built-in motor both enter through [advance]. All
/// gameplay effects observe the graph's solved contact events.
class Playground {
  Playground(this.instance, this.world)
    : motor = CharacterController(world),
      rig = workshopProfile(instance.graph.skeleton),
      physics = buildPhysics(instance.graph.skeleton) {
    for (final side in ['left', 'right']) {
      final p = PoseBuffer(rig.rig);
      final h = p.frame(rig['${side}Foot']).position.y;
      soles[side] = Sole(
        heel: V3(0, -h, .035),
        toe: V3(0, -h, -.12),
        capture: .35,
      );
    }
    feet = FootPlacement(rig, world, soles: soles);
    final spine = JointHandle.of(rig.rig, 'Spine');
    procedural = ProceduralPose(rig.rig, [
      ConstraintPass(
        'lean',
        ShoulderLean(spine),
        target: 'lean',
        writes: [spine],
      ),
    ]);
    detach = instance.listen(effects.onEvent);
  }
  static const dt = 1 / 120;
  final AnimationInstance instance;
  final CollisionWorld world;
  final CharacterController motor;
  final HumanoidSkeleton rig;
  final PhysicalAnimation physics;
  final effects = SurfaceConsumer();
  final soles = <String, Sole>{};
  final inputs = MovementInputs();
  bool ikEnabled = true, strideEnabled = true, warpOwnsRoot = true;

  /// The host can submit trajectory intent after collision, before evaluation.
  void Function(MotorFrame frame)? beforePose;
  void Function(MotorFrame frame, PoseBuffer pose)? animatedPose;
  final stride = StrideWarp(stride: 1.77, duration: 1.18);
  late final ProceduralPose procedural;
  late final FootPlacement feet;
  late final void Function() detach;
  Placement actor = const Placement(), previousActor = const Placement();
  late PoseBuffer last = PoseBuffer(rig.rig), previous = PoseBuffer(rig.rig);
  List<FootState> contacts = [];
  MotionWarp? interaction;
  ActionHandle? _interactionAction;
  Placement? handle;
  double _reachDuration = 0;
  bool get free => !physics.ownsRoot;
  void teleport(Placement p) {
    motor.reset(p);
    actor = previousActor = p;
    physics.reset();
    procedural.reset();
    feet.reset();
    stride.reset();
    _clearInteraction();
    instance.reset();
    instance.quality?.teleport();
    inputs.restore(MovementInputs().checkpoint());
    last.resetToReference();
    previous.resetToReference();
    contacts = [];
  }

  void fall(V3 impulse) {
    physics.seed(previous, previousActor, last, actor, dt);
    physics.hit(rig['spine1'], impulse);
    feet.reset();
    stride.reset();
    _clearInteraction();
  }

  void _clearInteraction() {
    _interactionAction?.cancel();
    interaction?.cancel();
    interaction = null;
    _interactionAction = null;
    handle = null;
    _reachDuration = 0;
  }

  void cancelReach() => _clearInteraction();

  double get _handPhase {
    final montage = instance.graph.graph.actions.singleWhere((a) => a.id == 'interact');
    final events = montage.sections['reach']['events'] as List;
    final hand = events.singleWhere((e) => e['id'] == 'hand');
    final time = hand['time'];
    if (hand['normalized'] != true || time is! num || !(time > 0 && time <= 1)) {
      throw StateError('Expected one normalized hand marker in interact/reach');
    }
    return time.toDouble();
  }

  void door(Placement target) {
    if (!free) return;
    _clearInteraction();
    handle = target;
    _interactionAction = instance.playMontage(
      'interact',
      exclusive: true,
      priority: 10,
    );
    // The hand marker is normalized to the first, single-loop section.
    // Imported takes can have a different duration from the authored one.
    _reachDuration = _interactionAction!.remaining;
    interaction = MotionWarp([
      WarpWindow(
        'door',
        0,
        _reachDuration * _handPhase,
        section: 'reach',
        maxTranslation: 1.2,
        socket: const Placement(V3(-.27, 1.38, -.29)),
        effector: rig.roles.containsKey('rightHand') ? 'rightHand' : null,
      ),
    ]);
  }

  void Function() checkpoint() {
    if (!free || (_interactionAction != null && interaction!.results.isEmpty)) {
      throw StateError(
        'checkpoint requires an animation-owned locomotion or action step',
      );
    }
    final graph = instance.checkpoint(),
        motion = inputs.checkpoint(),
        rewind = motor.checkpoint(),
        locks = feet.checkpoint(),
        gait = stride.checkpoint(),
        body = physics.checkpoint();
    final p = actor,
        q = previousActor,
        a = PoseBuffer(rig.rig)..copyFrom(last),
        b = PoseBuffer(rig.rig)..copyFrom(previous);
    final marks = effects.marks.length, ripples = effects.ripples.length;
    final savedContacts = List<FootState>.of(contacts);
    final restorePose = procedural.checkpoint();
    return () {
      _clearInteraction();
      instance.restore(graph);
      contacts = List.of(savedContacts);
      inputs.restore(motion);
      rewind();
      locks();
      gait();
      restorePose();
      actor = p;
      previousActor = q;
      last.copyFrom(a);
      previous.copyFrom(b);
      effects.marks.length = marks;
      effects.ripples.length = ripples;
      body();
    };
  }

  MotorFrame advance(CharacterInput input, {MotorFrame? external}) {
    final owned = physics.ownsRoot;
    MotorFrame idle() => MotorFrame(
      actor,
      owned || external != null ? CollisionResult(actor.position) : motor.collision,
      V3.zero,
      V3.zero,
      const RootMotionDelta(),
    );
    if (instance.isPaused) return idle();
    final warp = interaction;
    final action = _interactionAction;
    if (action != null &&
        (action.finished || action.status == ActionStatus.blendingOut)) {
      warp?.cancel();
      handle = null;
      _interactionAction = null;
    }
    // A requested montage can still be rejected. Wait for actual ownership.
    final active =
        warp != null &&
        warp.results.isEmpty &&
        !owned &&
        action != null &&
        action.status == ActionStatus.playing &&
        action.section == 'reach';
    final placement = actor;
    // A pending graph proposal consumes neither collision travel nor the
    // motion warp's remaining correction. Save both before predicting.
    final rewind = owned || external != null ? null : motor.checkpoint();
    final restoreWarp = active ? warp.checkpoint() : null;
    RootMotionDelta root = const RootMotionDelta();
    if (active) {
      // Acquisition already consumed the first tick. Follow the actual
      // montage clock so contact and the solved warp finish on the same tick.
      final actionTime = action.progress * _reachDuration;
      root = warp.propose(
        actor,
        root,
        const RootMotionDelta(),
        actionTime,
        actionTime + dt,
        {'door': ?handle},
        section: 'reach',
      );
    }
    final frame = owned
        ? MotorFrame(
            actor,
            CollisionResult(actor.position),
            V3.zero,
            V3.zero,
            const RootMotionDelta(),
          )
        : external ??
              motor.step(
                dt,
                input,
                motion: root,
                authority: active && warpOwnsRoot
                    ? const RootAuthority(
                        horizontal: MotionOwner.controller,
                        yaw: MotionOwner.controller,
                      )
                    : const RootAuthority(),
              );
    final savedMotion = inputs.checkpoint();
    final savedGait = stride.checkpoint();
    frame.publish(instance, inputs, dt, aiming: input.aim);
    beforePose?.call(frame);
    final travel = owned ? 0.0 : frame.actual.horizontal;
    if (!strideEnabled) {
      stride.reset();
      instance.set('strideScale', 1.0);
    } else {
      final wish = input.mode == MovementMode.disabled
          ? V3.zero
          : input.direction(frame.actor.rotation.heading).flat;
      final authoredHeading = wish.length < 1e-9
          ? 0.0
          : frame.actor.rotation.inverse.rotate(wish).heading;
      stride.update(
        dt,
        frame.local,
        strafe: input.aim,
        authoredHeading: authoredHeading,
      );
      instance.set(
        'strideScale',
        stride.decision == GaitDecision.play ? stride.spatial : 1.0,
      );
    }
    final token = instance.propose(dt, distance: travel);
    if (token == null) {
      rewind?.call();
      inputs.restore(savedMotion);
      savedGait();
      restoreWarp?.call();
      return idle();
    }
    actor = frame.actor;
    instance.resolve(
      token,
      actual: frame.actual,
      suppressAuthoredEvents: owned,
      correct: (pose) {
        animatedPose?.call(frame, pose);
        if (!owned) {
          // Apply the exit decay before locking the feet. Once the solved
          // point is published no later pass may move the ankle.
          if (physics.mode == PhysicalMode.animated) {
            actor = physics.apply(pose, actor, dt);
          }
          if (strideEnabled) stride.orient(pose, rig, strafe: input.aim);
          procedural.apply(pose, dt, {
            'lean': PoseTarget(Placement(V3(frame.local.x * .04, 0, 0))),
          }, parent: actor);
          if (physics.mode == PhysicalMode.partial) {
            actor = physics.apply(pose, actor, dt);
          }
          final weights = frame.velocity.flat.length < .05
              ? const {'left': 1.0, 'right': 1.0}
              : instance.contacts;
          contacts = !ikEnabled
              ? []
              : feet.solve(
                  pose,
                  actor,
                  dt,
                  weights,
                  grounded: frame.collision.grounded,
                  stride: strideEnabled ? stride : null,
                );
          if (active && action.status != ActionStatus.playing) {
            warp.cancel();
            handle = null;
          } else if (active) {
            warp.resolve(
              actor,
              obstructed: frame.collision.blocked,
              pose: pose,
              rig: rig,
            );
          }
        } else {
          contacts = [];
          actor = physics.apply(pose, actor, dt);
        }
        if (!owned) instance.publishContacts(contacts);
        instance.placeActor(actor);
        instance.debugger?.host('actor', [
          ...actor.position.xyz,
          ...actor.rotation.xyzw,
        ]);
        instance.debugger?.host('ik', [for (final c in contacts) c.toJson()]);
        instance.debugger?.host('collision', {
          'floor': frame.collision.floor?.id,
          'blocked': frame.collision.blocked,
          'ceiling': frame.collision.ceiling,
          'physics': physics.mode.name,
        });
        previous.copyFrom(last);
        last.copyFrom(pose);
      },
    );
    // Only an accepted action starts a reaction. Seed from the two final
    // poses, leaving this tick's published contacts untouched.
    if (!owned &&
        instance.events.any(
          (e) => e.action != null && e.id == 'hit' && e.kind == 'playing',
        )) {
      final joint = rig.roles['rightHand'] ?? rig['spine1'];
      physics.seed(
        previous,
        placement,
        last,
        actor,
        dt,
        full: false,
        partialDuration: .22,
      );
      physics.hit(joint, actor.rotation.rotate(const V3(0, 0, 3)));
    }
    previousActor = placement;
    if (owned && free) {
      motor.reset(actor);
      feet.reset();
      procedural.reset();
      stride.reset();
      _clearInteraction();
    }
    return frame;
  }

  void dispose() {
    detach();
    physics.dispose();
    interaction?.cancel();
    instance.dispose();
  }
}
