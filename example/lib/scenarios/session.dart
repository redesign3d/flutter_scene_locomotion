import 'dart:math';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

import '../input/character_input.dart';
import 'actions.dart';
import 'gameplay.dart';
import 'showcase.dart';
import 'stage.dart';

enum Course {
  tour('Guided run'),
  play('Free movement'),
  changes('Direction changes'),
  slope('Ramp'),
  platform('Platform'),
  door('Interaction'),
  blend('Blend lab'),
  clips('Clip library');

  const Course(this.title);
  final String title;
}

class Session {
  Session(this.show) {
    stage = Stage(show.scene, world);
    arena = Playground(player, world)
      ..beforePose = beforePose
      ..animatedPose = observePose;
    // Events are delivered after collision and the hand solve. In the blend
    // lab the authored event is the only contact signal.
    workshop.canActivate = () =>
        lab ||
        (arena.free &&
            arena.handle != null &&
            arena.interaction?.results.lastOrNull?.outcome == WarpOutcome.reached);
    quality = CharacterQuality(
      rig,
      reduceAt: 7,
      hideAt: 20,
      requiredJoints: [
        for (final name in ['LeftFoot', 'RightFoot', 'RightHand', 'Spine'])
          JointHandle.of(rig, name),
      ],
    );
    reset(Course.tour);
  }

  final Showcase show;
  Workshop get workshop => show.workshop;
  AnimationInstance get player => workshop.instance;
  SkeletonDefinition get rig => player.graph.skeleton;
  final devices = CharacterDevices();
  final orbit = Orbit();
  final world = practiceWorld();
  final forecast = practiceWorld();
  late final history = TrajectoryHistory(show.database.schema, capacity: 16);
  void observePose(MotorFrame frame, PoseBuffer pose) {
    if (!useSearch || !arena.free) {
      history.clear();
      return;
    }
    // Record the graph output before terrain corrections at the bake frequency.
    if (tick % 4 != 0 && history.length > 0) return;
    final weights = player.contacts;
    final bits =
        ((weights['left'] ?? 0) > .5 ? 1 : 0) |
        ((weights['right'] ?? 0) > .5 ? 2 : 0);
    history.observe(
      time,
      frame.actor,
      pose,
      velocity: frame.velocity,
      contacts: bits,
      attachment: frame.collision.floor?.id,
    );
  }

  late final Playground arena;
  late final Stage stage;
  late final CharacterQuality quality;
  late final inspectionPose = PoseBuffer(rig);
  late Course course;
  late Placement socket;
  bool useSearch = true, autoBlend = true, crouched = false, source = false;
  bool get lab => course == Course.blend || course == Course.clips;
  String clip = 'walk';
  int tick = 0, jumpTicks = -1;
  double speed = 1.5, heading = 0, aim = 0, pitch = 0, warpDistance = .65;
  double get time => tick * Playground.dt;
  bool cut = true;
  List<PathSample> trajectory = const [];
  CharacterInput input = const CharacterInput();
  bool get recording => player.debugger != null;
  void debug(bool enabled) {
    if (enabled == recording) return;
    if (enabled) {
      AnimationDebugger(player, capacity: 360, seed: 42);
    } else {
      player.debugger!.dispose();
      source = false;
    }
  }

  void spawn(Placement p) {
    arena.teleport(p);
    history.clear();
    trajectory = const [];
    cut = true;
    workshop.action = null;
    workshop.footTime = -1;
    workshop.last = '';
    workshop.location = null;
    workshop.movement.restore(MovementInputs().checkpoint());
    socket = target;
  }

  Placement get target =>
      arena.actor * Placement(V3(-.25, 1.43, -warpDistance));

  void reset(Course next) {
    course = next;
    tick = 0;
    jumpTicks = -1;
    speed = 1.5;
    heading = aim = pitch = 0;
    warpDistance = .65;
    useSearch = true;
    autoBlend = true;
    crouched = false;
    arena.ikEnabled = arena.strideEnabled = arena.warpOwnsRoot = true;
    arena.effects.marks.clear();
    arena.effects.ripples.clear();
    workshop.activations = 0;
    workshop.handTicks = 0;
    workshop.activationTick = -1;
    workshop.targetBlocked = false;
    devices.reset();
    Stage.animate(world, 0);
    spawn(switch (next) {
      Course.platform => Stage.support(0),
      Course.slope => Placement(const V3(-7, .27, -1), Rotation.heading(pi)),
      _ => const Placement(),
    });
    orbit
      ..yaw = lab ? pi + .52 : arena.actor.rotation.heading
      ..tilt = .22
      ..radius = Orbit.defaultRadius;
    devices.yaw = orbit.yaw;
    orbit.follow(arena.actor.position, 0, cut: true);
  }

  void reach() {
    socket = target;
    arena.door(socket);
  }

  void fall() {
    if (arena.free && arena.motor.collision.grounded) {
      arena.fall(const V3(0, .15, 5.5));
    }
  }

  void recover() {
    if (arena.physics.mode == PhysicalMode.resting) {
      arena.physics.beginRecovery(world, arena.actor, arena.motor.hull(false));
    }
  }

  void beforePose(MotorFrame frame) {
    player.set('aimYaw', aim);
    player.set('aimPitch', pitch);
    if ((useSearch || recording) && arena.free) {
      // A detached world advances moving supports during the forecast.
      if (tick % 8 == 0 || trajectory.isEmpty) {
        Stage.animate(forecast, time);
        trajectory = TrajectoryPredictor.predict(
          arena.motor,
          input,
          world: forecast,
          advanceWorld: (dt, snapshot) => Stage.animate(forecast, time + dt),
        );
      }
    } else {
      trajectory = const [];
    }
    player.matchIntent(
      'search',
      localVelocity: frame.local,
      heading: frame.headingError,
      path: trajectory,
      history: history,
      exclude: frame.local.flat.length > .55 ? const {'idle'} : null,
      enabled:
          useSearch &&
          frame.collision.grounded &&
          !frame.crouched &&
          arena.free &&
          arena.interaction?.active == null,
    );
    player.debugger?.host('trajectory', [
      for (final s in trajectory) s.position.xyz,
    ]);
    player.debugger?.host('clock', time);
    player.debugger?.host('prop', [
      ...socket.position.xyz,
      ...socket.rotation.xyzw,
      workshop.activations,
      arena.handle != null || course == Course.door,
    ]);
  }

  CharacterInput tour() {
    switch (tick) {
      case 530:
        workshop.play('carry');
      case 600:
        workshop.play('hit');
      case 625:
        workshop.play('wave');
      case 730:
        spawn(Stage.support(time));
      case 804:
        spawn(const Placement());
      case 823:
        reach();
      case 990:
        fall();
    }
    if (tick > 1140) recover();
    return CharacterInput(
      move: tick >= 60 && tick < 510 || tick >= 1460
          ? V3.forward
          : tick >= 530 && tick < 630
          ? V3.right
          : V3.zero,
      sprint: tick >= 215 && tick < 510,
      jump: tick >= 263 && tick < 300,
      aim: tick >= 520 && tick < 730,
    );
  }

  // The same fixed command stream can be played through either grounded node.
  CharacterInput changes() {
    final t = tick % 960;
    final move = switch (t) {
      < 60 || >= 875 => V3.zero,
      < 210 => V3.forward,
      < 460 => V3.forward.turn(1.05 * sin((t - 210) * 2 * pi / 250)),
      < 575 => V3.right,
      < 700 => -V3.right,
      < 790 => -V3.forward,
      _ => V3.forward,
    };
    return CharacterInput(
      move: move,
      frame: MoveFrame.world,
      aim: t >= 460 && t < 700,
    );
  }

  void step() {
    if (course == Course.changes && tick > 0 && tick % 960 == 0) {
      spawn(const Placement());
    }
    if (course == Course.tour && tick == 1560) reset(course);
    if (arena.actor.position.y < -3) reset(course);
    player.quality?.observe(
      distance: orbit.radius,
      dt: Playground.dt,
      cameraCut: cut,
    );
    Stage.animate(world, time);
    player.set('preview', course == Course.clips ? clip : 'graph');
    if (lab) {
      // Never replace the authored path while reviewing individual takes.
      player.matchIntent(
        'search',
        localVelocity: V3.zero,
        heading: 0,
        enabled: false,
      );
      if (course == Course.blend && autoBlend) {
        workshop.script(tick % 1200);
      } else {
        final airborne = jumpTicks >= 28 && jumpTicks < 116;
        workshop.step(
          speed,
          heading,
          aim: aim,
          pitch: pitch,
          crouch: crouched,
          jump: jumpTicks == 0,
          grounded: !airborne,
          vertical: airborne ? 3.6 - (jumpTicks - 28) * 9.81 / 120 : 0,
        );
        if (jumpTicks >= 0 && ++jumpTicks >= 120) jumpTicks = -1;
      }
    } else {
      input = course == Course.tour
          ? tour()
          : course == Course.changes
          ? changes()
          : devices.read();
      arena.advance(input);
    }
    tick++;
  }

  /// Frame inspection changes only the presentation buffer and camera.
  /// The graph, contact consumer, physical body and future clock are untouched.
  Placement present(double dt, {InspectionFrame? frame}) {
    final host = frame?.data['host'] as Map?;
    Placement saved(List raw) => Placement(
      V3.read(List<num>.from(raw.take(3))),
      Rotation.read(List<double>.from(raw.skip(3).take(4))),
    );
    final shown = host?['actor'] != null ? saved(host!['actor']) : arena.actor;
    final prop = host?['prop'] as List?;
    stage.sync(
      prop == null ? socket : saved(prop),
      prop == null ? workshop.activations : prop[7] as int,
      showSwitch: prop == null
          ? arena.handle != null || course == Course.door
          : prop[8] as bool,
      at: host?['clock'] as double?,
    );
    orbit.follow(shown.position, dt, cut: cut || frame != null);
    cut = false;
    place(show.model, shown);
    show.model.visible =
        frame != null || player.quality?.tier != QualityTier.offscreen;
    stage.keepActorInView(orbit.camera.position, shown.position);
    if (frame != null) {
      frame.copyPose(inspectionPose, source: source);
      player.binding!.commitPose(inspectionPose);
    } else {
      player.apply();
    }
    return shown;
  }

  void dispose() {
    player.debugger?.dispose();
    workshop.canActivate = null;
    workshop.detach();
    arena.dispose();
    show.scene.dispose();
  }
}
