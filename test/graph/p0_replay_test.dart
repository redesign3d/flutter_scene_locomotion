import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

import '../api/support.dart' show RecordingBinding;
import '../library/library_test_support.dart';

// The consumer depends on this package. A dev dependency back would form a cycle.
// ignore: avoid_relative_lib_imports
import '../../example/lib/scenarios/actions.dart';

const double _dt = 1 / 120;

void _record(String id, Object data) {
  final dir = Directory('build/graph-evidence')..createSync(recursive: true);
  File('${dir.path}/$id.json').writeAsStringSync(jsonEncode(data));
}

Map<String, double> _weights(AnimationInstance i, String node) => {
  for (final entry in ((i.inspect()['nodes'][node]['weights']) as Map).entries)
    entry.key as String: (entry.value as num).toDouble(),
};

String _state(AnimationInstance i) =>
    i.inspect()['nodes']['motion']['state'] as String;

void _submit(
  AnimationInstance instance,
  MovementInputs input, {
  required double speed,
  required double heading,
  double aim = 0,
  double pitch = 0,
  bool crouch = false,
  bool jump = false,
  bool grounded = true,
  bool clearance = true,
  double vertical = 0,
}) {
  input.submit(
    instance,
    dt: _dt,
    dx: sin(heading) * speed * _dt,
    dz: -cos(heading) * speed * _dt,
    aimHeading: aim,
    crouch: crouch,
    jump: jump,
    grounded: grounded,
    clearance: clearance,
    vertical: vertical,
  );
  instance.set('aimYaw', aim);
  instance.set('aimPitch', pitch);
  instance.step(_dt, distance: speed * _dt);
}

double _maxRotationStep(
  List<double> rotations,
  List<double> previous,
  int jointCount,
) {
  double worst = 0;
  for (int joint = 0; joint < jointCount; joint++) {
    double dot = 0;
    final k = joint * 4;
    for (int q = 0; q < 4; q++) {
      dot += rotations[k + q] * previous[k + q];
    }
    worst = max(worst, 2 * acos(dot.abs().clamp(0, 1).toDouble()));
  }
  return worst;
}

void main() {
  final paths = List<String>.from(
    jsonDecode(File('test/fixtures/workshop/joints.json').readAsStringSync()),
  );
  final rig = SkeletonDefinition.build(
    joints: [
      for (final k in paths)
        SkeletonJointInput(
          id: k.split('/').last,
          name: k.split('/').last,
          path: k,
          parentId: paths.contains(k.substring(0, k.lastIndexOf('/')))
              ? k.split('/').reversed.elementAt(1)
              : null,
          restTranslation: [0, .2, 0],
          restRotation: [0, 0, 0, 1],
          restScale: [1, 1, 1],
        ),
    ],
  );
  final clips = workshopTakes(rig);
  final plan = AnimationGraph.fromJson(
    jsonDecode(makeGraph().encode()),
  ).compile(skeleton: rig, clips: clips);
  final other = buildLibrarySkeleton();
  final a = buildLibraryClip(other, 'a'),
      b = buildLibraryClip(other, 'b', targetY: 3);

  test('R1 rest, speed sweep, dwell, markers and continuous stop', () {
    final w = Workshop(plan.createInstance());
    final i = w.instance;
    final feet = <String>[], events = <Object>[], rows = <Object>[];
    final footDetail = <Object>[];
    i.listen((e) {
      if (e.kind == 'point' && ['left', 'right'].contains(e.id)) {
        feet.add(e.id);
        footDetail.add({
          'tick': i.stepCount,
          'id': e.id,
          'clip': e.clip,
          'node': e.node,
          'phase': e.phase,
          'cycle': e.cycle,
        });
      }
      if (e.kind == 'enter' || e.kind == 'exit') {
        events.add({'tick': i.stepCount, 'kind': e.kind, 'id': e.id});
      }
    });
    double maxRotation = 0, maxTranslation = 0;
    void tick(double speed, {double heading = 0}) {
      final previous = List<double>.from(i.pose.translations);
      final previousRot = List<double>.from(i.pose.rotations);
      w.step(speed, heading, strafe: false);
      final stepRotation = _maxRotationStep(
        i.pose.rotations,
        previousRot,
        rig.jointCount,
      );
      if (stepRotation > maxRotation) {
        maxRotation = stepRotation;
      }
      for (int k = 0; k < previous.length; k++) {
        maxTranslation = max(
          maxTranslation,
          (i.pose.translations[k] - previous[k]).abs(),
        );
      }
      expect(i.pose.translations.every((x) => x.isFinite), isTrue);
      expect(i.pose.rotations.every((x) => x.isFinite), isTrue);
    }

    // R1: rest 2 s with no phantom idle steps.
    for (int j = 0; j < 240; j++) {
      tick(0);
    }
    expect(feet, isEmpty);
    expect(_weights(i, 'speedGraph')['idle'], closeTo(1, 1e-9));
    rows.add({
      'tick': i.stepCount,
      'stage': 'rest-2s',
      'weights': _weights(i, 'speedGraph'),
      'feet': feet.length,
    });

    final points = {
      'idle': 0.0,
      'walk': 1.5,
      'jog': 3.0,
      'run': 5.0,
      'sprint': 8.0,
    };
    void checkNeighbors() {
      final node = i.inspect()['nodes']['speedGraph'] as Map;
      final x = (node['x'] as num).toDouble();
      final keys = points.keys.toList()
        ..sort((l, r) => points[l]!.compareTo(points[r]!));
      var lower = keys.first, upper = keys.last;
      for (int k = 0; k + 1 < keys.length; k++) {
        if (x >= points[keys[k]]! && x <= points[keys[k + 1]]!) {
          lower = keys[k];
          upper = keys[k + 1];
          break;
        }
      }
      final weights = _weights(i, 'speedGraph');
      expect(weights.values.reduce((l, r) => l + r), closeTo(1, 1e-8));
      for (final entry in weights.entries) {
        expect(entry.value, inInclusiveRange(0, 1));
        if (entry.value > 1e-6) {
          expect(
            entry.key == lower || entry.key == upper,
            isTrue,
            reason: 'x=$x active=${entry.key} weight=${entry.value}',
          );
        }
      }
    }

    // R1: sweep through 0, 1.5, 3, 5, 8 and back; dwell one full cycle at
    // each gait, plus an intermediate 2.25 point for neighboring weights.
    final stages = <double>[1.5, 2.25, 3, 5, 8, 5, 3, 1.5, 0];
    double current = 0;
    for (final target in stages) {
      for (int k = 1; k <= 60; k++) {
        checkNeighbors();
        tick(current + (target - current) * k / 60);
        checkNeighbors();
      }
      current = target;
      final cycle = target == 0
          ? 1.0
          : switch (target) {
              1.5 => 1.77 / 1.5,
              2.25 => 1.985 / 2.25,
              3.0 => 2.2 / 3.0,
              5.0 => 2.79 / 5.0,
              _ => 3.25 / 8.0,
            };
      final beforeFeet = feet.length;
      final dwell = (cycle * 120).ceil();
      for (int k = 0; k < dwell; k++) {
        tick(target);
        checkNeighbors();
      }
      final weights = _weights(i, 'speedGraph');
      if (target == 0) {
        expect(weights['idle'], closeTo(1, 1e-3));
      } else if (target == 2.25) {
        expect(weights['walk'], closeTo(.5, 2e-2));
        expect(weights['jog'], closeTo(.5, 2e-2));
        expect(weights['idle'] ?? 0, closeTo(0, 2e-2));
      } else {
        final name = points.entries.singleWhere((e) => e.value == target).key;
        expect(weights[name], closeTo(1, 2e-2), reason: '$target $weights');
      }
      // Check each dwell before the return sweep revisits the same speed.
      final steps = feet.sublist(beforeFeet);
      if (target == 0) {
        expect(steps, isEmpty);
      } else {
        expect(steps.toSet(), {'left', 'right'}, reason: 'dwell $target');
        for (int k = 1; k < steps.length; k++) {
          expect(steps[k], isNot(steps[k - 1]), reason: 'dwell $target');
        }
      }
      rows.add({
        'tick': i.stepCount,
        'stage': 'dwell-$target',
        'cycleTicks': dwell,
        'weights': weights,
        'feet': steps,
      });
    }

    // R1: stop settles without phantom steps or discontinuity.
    final stopFeet = feet.length;
    for (int k = 0; k < 120; k++) {
      tick(0);
    }
    expect(feet.length, stopFeet);
    expect(_weights(i, 'speedGraph')['idle'], closeTo(1, 1e-3));
    expect(feet, isNotEmpty);
    expect(feet.toSet(), {'left', 'right'});
    expect(maxRotation, lessThan(.4));
    expect(maxTranslation, lessThan(.25));
    i.dispose();
    _record('028-r1', {
      'ticks': i.stepCount,
      'stages': rows,
      'footEvents': feet,
      'footEventsDetail': footDetail,
      'states': events,
      'maxStepRadians': maxRotation,
      'maxTranslationStepMeters': maxTranslation,
    });
  });

  test('R2 two octant circles, seam reversal and camera independence', () {
    final w = Workshop(plan.createInstance());
    final i = w.instance;
    double maxRotation = 0, maxParamStep = 0, maxWeightStep = 0;
    double lastRight = double.nan, lastForward = double.nan;
    Map<String, double>? lastWeights;
    final rows = <Object>[];
    void tick(double speed, double heading) {
      final previousRot = List<double>.from(i.pose.rotations);
      w.step(speed, heading);
      final stepRotation = _maxRotationStep(
        i.pose.rotations,
        previousRot,
        rig.jointCount,
      );
      if (stepRotation > maxRotation) {
        maxRotation = stepRotation;
      }
      final right = i.parameters['localRight'] as double;
      final forward = i.parameters['localForward'] as double;
      expect(right, closeTo(sin(heading) * speed, 1e-8));
      expect(forward, closeTo(cos(heading) * speed, 1e-8));
      final weights = _weights(i, 'aimGraph');
      expect(weights.values.reduce((l, r) => l + r), closeTo(1, 1e-8));
      final priorWeights = lastWeights;
      if (priorWeights != null) {
        for (final key in {...weights.keys, ...priorWeights.keys}) {
          maxWeightStep = max(
            maxWeightStep,
            ((weights[key] ?? 0) - (priorWeights[key] ?? 0)).abs(),
          );
        }
        maxParamStep = max(
          maxParamStep,
          max((right - lastRight).abs(), (forward - lastForward).abs()),
        );
      }
      double weightedRight = 0;
      weights.forEach((id, weight) {
        if (id == 'idle') return;
        final direction = LocomotionGraph.directions.indexWhere(
          (d) => id.endsWith('.$d'),
        );
        weightedRight += sin(direction * pi / 4) * weight;
      });
      if (sin(heading).abs() > .2) {
        expect(weightedRight * sin(heading), greaterThan(0));
      }
      if (i.stepCount % 30 == 0) {
        rows.add({
          'tick': i.stepCount,
          'heading': heading,
          'localRight': right,
          'localForward': forward,
          'weights': weights,
        });
      }
      lastRight = right;
      lastForward = forward;
      lastWeights = weights;
    }

    // Settle moving forward so startup acceleration is not counted as a seam
    // transient, then circle with a fixed aim heading to the ±π seam.
    for (int j = 0; j < 120; j++) {
      tick(3, 0);
    }
    maxRotation = 0;
    maxParamStep = 0;
    maxWeightStep = 0;
    lastRight = double.nan;
    lastForward = double.nan;
    lastWeights = null;
    const stepDelta = 2 * pi / 600;
    int ticks = 120;
    for (int j = 0; j <= 1500; j++) {
      tick(3, j * stepDelta);
      ticks++;
    }
    expect(1500 * stepDelta, closeTo(5 * pi, 1e-9));
    double h = 5 * pi;
    for (int k = 0; k < 12; k++) {
      h += .012;
      tick(3, h);
      ticks++;
    }
    for (int k = 0; k < 24; k++) {
      h -= .012;
      tick(3, h);
      ticks++;
    }
    for (int k = 0; k < 12; k++) {
      h += .012;
      tick(3, h);
      ticks++;
    }
    expect(maxRotation, lessThan(.4));
    expect(maxParamStep, lessThan(3 * .012 + 1e-6));
    expect(maxWeightStep, lessThan(.16));

    // Rotate the real host camera through four cardinal headings. The host
    // applies the camera in CharacterInput.direction and feeds only actual
    // actor-local movement into the animation engine.
    Map<String, Object?> cameraRun(
      double camera, {
      bool doubleCamera = false,
      bool engineCoupling = false,
    }) {
      final world = ReferenceWorld([
        Solid('floor', const V3(-50, -1, -50), const V3(50, 0, 50)),
      ]);
      final motor = CharacterController(
        world,
        settings: const MotorSettings(walk: 3, acceleration: 20),
      );
      final instance = plan.createInstance(id: 'camera-run');
      final inputs = MovementInputs();
      final events = <Object>[];
      instance.listen((e) {
        if (e.kind != 'update') {
          events.add({'tick': instance.stepCount, ...e.toJson()});
        }
      });
      final feed = <Object>[];
      final rootProposals = <Object>[];
      final rootActual = <Object>[];
      double maxParameterError = 0, rootYawSum = 0;
      final start = motor.actor.position;
      for (int tick = 0; tick < 120; tick++) {
        final input = CharacterInput(
          move: V3.forward,
          camera: camera * (doubleCamera ? 2 : 1),
          look: 0,
          aim: true,
          frame: MoveFrame.camera,
        );
        final frame = motor.step(_dt, input);
        final dx = frame.velocity.x * _dt;
        final dz = frame.velocity.z * _dt;
        final vertical = frame.velocity.y;
        final actual = frame.actual;
        final facing = frame.actor.rotation.heading;
        feed.add({
          'dx': dx,
          'dz': dz,
          'vertical': vertical,
          'grounded': frame.collision.grounded,
          'facing': facing,
          'turnRate': actual.yaw / _dt,
          'crouch': frame.crouched,
          'jump': frame.requested,
          'clearance': frame.clearance,
          'actualX': actual.x,
          'actualY': actual.y,
          'actualZ': actual.z,
          'actualYaw': actual.yaw,
          'distance': actual.horizontal,
        });
        if (engineCoupling) {
          // Sensitivity control: couple the camera into the animation input
          // a second time instead of feeding the host-resolved movement.
          final rotated = V3(dx, 0, dz).turn(camera);
          inputs.submit(
            instance,
            dt: _dt,
            dx: rotated.x,
            dz: rotated.z,
            vertical: vertical,
            grounded: frame.collision.grounded,
            aimHeading: facing,
            facing: facing,
            turnRate: actual.yaw / _dt,
            crouch: frame.crouched,
            jump: frame.requested,
            clearance: frame.clearance,
          );
        } else {
          frame.publish(instance, inputs, _dt, aiming: input.aim);
        }
        final token = instance.propose(_dt, distance: actual.horizontal)!;
        rootProposals.add(token.motion.toJson());
        final right = instance.parameters['localRight'] as double;
        final forward = instance.parameters['localForward'] as double;
        final expectedRight = (cos(facing) * dx + sin(facing) * dz) / _dt;
        final expectedForward = (sin(facing) * dx - cos(facing) * dz) / _dt;
        maxParameterError = max(
          maxParameterError,
          max((right - expectedRight).abs(), (forward - expectedForward).abs()),
        );
        instance.resolve(token, actual: actual);
        rootYawSum += actual.yaw;
        rootActual.add(actual.toJson());
      }
      final displacement = motor.actor.position - start;
      final pose = <double>[
        ...instance.pose.translations,
        ...instance.pose.rotations,
      ];
      instance.dispose();
      return {
        'cameraHeading': camera,
        'movementHeading': atan2(displacement.x, -displacement.z),
        'distance': displacement.flat.length,
        'actorHeading': motor.actor.rotation.heading,
        'rootYawSum': rootYawSum,
        'maxParameterError': maxParameterError,
        'pose': pose,
        'rootProposals': rootProposals,
        'rootActual': rootActual,
        'events': events,
        'feed': feed,
      };
    }

    Map<String, Object?> cameraReference(Map<String, Object?> run) {
      final instance = plan.createInstance(id: 'camera-run');
      final inputs = MovementInputs();
      final events = <Object>[];
      instance.listen((e) {
        if (e.kind != 'update') {
          events.add({'tick': instance.stepCount, ...e.toJson()});
        }
      });
      final rootProposals = <Object>[];
      final rootActual = <Object>[];
      for (final raw in (run['feed'] as List).cast<Map<String, Object?>>()) {
        inputs.submit(
          instance,
          dt: _dt,
          dx: raw['dx'] as double,
          dz: raw['dz'] as double,
          vertical: raw['vertical'] as double,
          grounded: raw['grounded'] as bool,
          aimHeading: raw['facing'] as double,
          facing: raw['facing'] as double,
          turnRate: raw['turnRate'] as double,
          crouch: raw['crouch'] as bool,
          jump: raw['jump'] as bool,
          clearance: raw['clearance'] as bool,
        );
        final token = instance.propose(
          _dt,
          distance: raw['distance'] as double,
        )!;
        rootProposals.add(token.motion.toJson());
        final actual = RootMotionDelta(
          x: raw['actualX'] as double,
          y: raw['actualY'] as double,
          z: raw['actualZ'] as double,
          yaw: raw['actualYaw'] as double,
        );
        instance.resolve(token, actual: actual);
        rootActual.add(actual.toJson());
      }
      final pose = <double>[
        ...instance.pose.translations,
        ...instance.pose.rotations,
      ];
      instance.dispose();
      return {
        'pose': pose,
        'rootProposals': rootProposals,
        'rootActual': rootActual,
        'events': events,
      };
    }

    double numberDifference(List<double> a, List<double> b) {
      expect(a.length, b.length);
      double worst = 0;
      for (int k = 0; k < a.length; k++) {
        worst = max(worst, (a[k] - b[k]).abs());
      }
      return worst;
    }

    List<double> flattenMotions(List<Object?> rows) => [
      for (final row in rows)
        for (final key in ['x', 'y', 'z', 'yaw'])
          ((row as Map)[key] as num).toDouble(),
    ];

    double angleDifference(double a, double b) => atan2(sin(a - b), cos(a - b));

    List<String> cameraIssues(
      Map<String, Object?> run,
      Map<String, Object?> reference,
      double expectedCamera,
    ) {
      final issues = <String>[];
      if (angleDifference(
            run['movementHeading'] as double,
            expectedCamera,
          ).abs() >
          1e-3) {
        issues.add('movement heading ${run['movementHeading']}');
      }
      if ((run['distance'] as double) < 1) issues.add('short movement');
      if ((run['actorHeading'] as double).abs() > 1e-3) {
        issues.add('actor facing ${run['actorHeading']}');
      }
      if ((run['rootYawSum'] as double).abs() > 1e-3) {
        issues.add('root yaw ${run['rootYawSum']}');
      }
      if ((run['maxParameterError'] as double) > 1e-5) {
        issues.add(
          'graph parameters coupled to camera '
          '(${run['maxParameterError']})',
        );
      }
      final poseDifference = numberDifference(
        (run['pose'] as List).cast<double>(),
        (reference['pose'] as List).cast<double>(),
      );
      if (poseDifference > 1e-12) {
        issues.add('pose differs ($poseDifference)');
      }
      final proposalDifference = numberDifference(
        flattenMotions((run['rootProposals'] as List).cast<Object?>()),
        flattenMotions((reference['rootProposals'] as List).cast<Object?>()),
      );
      if (proposalDifference > 1e-12) {
        issues.add('root proposal differs ($proposalDifference)');
      }
      final actualDifference = numberDifference(
        flattenMotions((run['rootActual'] as List).cast<Object?>()),
        flattenMotions((reference['rootActual'] as List).cast<Object?>()),
      );
      if (actualDifference > 1e-12) {
        issues.add('root actual differs ($actualDifference)');
      }
      if (jsonEncode(run['events']) != jsonEncode(reference['events'])) {
        issues.add('events differ');
      }
      return issues;
    }

    final cameraHeadings = [0.0, pi / 2, pi, 3 * pi / 2];
    final cameraResults = <Object>[];
    for (final camera in cameraHeadings) {
      final run = cameraRun(camera);
      final reference = cameraReference(run);
      final issues = cameraIssues(run, reference, camera);
      expect(issues, isEmpty, reason: 'camera $camera');
      cameraResults.add({
        'cameraHeading': camera,
        'movementHeading': run['movementHeading'],
        'distance': run['distance'],
        'actorHeading': run['actorHeading'],
        'rootYawSum': run['rootYawSum'],
        'maxParameterError': run['maxParameterError'],
        'poseDifference': numberDifference(
          (run['pose'] as List).cast<double>(),
          (reference['pose'] as List).cast<double>(),
        ),
        'rootProposalDifference': numberDifference(
          flattenMotions((run['rootProposals'] as List).cast<Object?>()),
          flattenMotions((reference['rootProposals'] as List).cast<Object?>()),
        ),
        'rootActualDifference': numberDifference(
          flattenMotions((run['rootActual'] as List).cast<Object?>()),
          flattenMotions((reference['rootActual'] as List).cast<Object?>()),
        ),
        'events': (run['events'] as List).length,
        'eventsMatch':
            jsonEncode(run['events']) == jsonEncode(reference['events']),
      });
    }
    expect(
      cameraResults
          .map((row) => (row as Map<String, Object?>)['cameraHeading'])
          .toSet(),
      cameraHeadings.toSet(),
    );
    // Sensitivity controls: incorrect camera coupling must fail the same check.
    final doubledCamera = cameraRun(pi / 2, doubleCamera: true);
    final doubledIssues = cameraIssues(
      doubledCamera,
      cameraReference(doubledCamera),
      pi / 2,
    );
    expect(doubledIssues, contains(startsWith('movement heading')));
    final engineCoupled = cameraRun(pi / 2, engineCoupling: true);
    final engineIssues = cameraIssues(
      engineCoupled,
      cameraReference(engineCoupled),
      pi / 2,
    );
    expect(engineIssues, contains(startsWith('graph parameters')));
    expect(engineIssues, contains(startsWith('pose differs')));
    final heading = w.movement.heading;
    i.dispose();
    _record('028-r2', {
      'ticks': ticks,
      'maxStepRadians': maxRotation,
      'maxParameterStep': maxParamStep,
      'maxWeightStep': maxWeightStep,
      'samples': rows,
      'cameraHeadings': cameraHeadings,
      'cameraSamples': cameraResults,
      'cameraSensitivity': {
        'doubledCamera': doubledIssues,
        'engineCoupling': engineIssues,
      },
      'finalHeading': heading,
    });
  });

  test('R3 held jump, ledge drop, blocked headroom and actual contact', () {
    final records = <Object>[];
    List<String> watch(AnimationInstance instance, Map<String, int> counts) {
      final states = <String>[];
      instance.listen((e) {
        if (e.kind == 'enter') states.add(e.id);
        if (e.kind == 'point' && e.id == 'launch') {
          counts['launch'] = (counts['launch'] ?? 0) + 1;
        }
      });
      return states;
    }

    List<Object> jumpRun({required double speed}) {
      final w = Workshop(plan.createInstance());
      final i = w.instance;
      final counts = <String, int>{'launch': 0};
      final states = watch(i, counts);
      var tick = 0;
      Object sample(String stage) => {
        'tick': tick,
        'stage': stage,
        'state': _state(i),
        'speed': i.parameters['speed'],
        'grounded': i.parameters['grounded'],
        'verticalVelocity': i.parameters['verticalVelocity'],
        'launch': counts['launch'],
        'states': List<String>.from(states),
      };
      final trace = <Object>[];
      void step({
        bool jump = false,
        bool grounded = true,
        double vertical = 0,
        bool clearance = true,
      }) {
        _submit(
          i,
          w.movement,
          speed: speed,
          heading: 0,
          jump: jump,
          grounded: grounded,
          vertical: vertical,
          clearance: clearance,
        );
        tick++;
      }

      // Establish grounded motion.
      for (int j = 0; j < 60; j++) {
        step();
      }
      trace.add(sample('before-jump'));
      // Press and hold jump through takeoff, fall, landing and recovery.
      // Ground support ends when the launch event fires.
      for (int j = 0; j < 60 && (counts['launch'] ?? 0) == 0; j++) {
        step(jump: true);
      }
      expect(counts['launch'], 1);
      trace.add(sample('after-takeoff'));
      for (int j = 0; j < 90; j++) {
        step(jump: true, grounded: false, vertical: 4 - j * .1);
        if (counts['launch'] != 1) fail('held jump launched again');
        if (_state(i) == 'land' || _state(i) == 'heavyLand') {
          fail('landing selected before support');
        }
      }
      expect(_state(i), 'fall');
      trace.add(sample('airborne'));
      for (int j = 0; j < 60; j++) {
        step(jump: true);
        if (j == 5) trace.add(sample('landing'));
      }
      expect(counts['launch'], 1);
      expect(
        states,
        containsAll([
          'anticipate',
          speed > 0 ? 'takeoffMoving' : 'takeoff',
          'rise',
          'apex',
          'fall',
          'land',
        ]),
      );
      trace.add(sample('recovered'));
      i.dispose();
      return trace;
    }

    records.add({
      'case': 'rest-held-jump',
      'trace': jumpRun(speed: 0),
      'supportSelectedLanding': true,
    });
    records.add({
      'case': 'sprint-held-jump',
      'trace': jumpRun(speed: 8),
      'supportSelectedLanding': true,
    });

    // Ledge drop: no jump request, and pressing jump while airborne must not
    // launch. Actual support selects landing.
    final drop = Workshop(plan.createInstance());
    final dropCounts = <String, int>{'launch': 0};
    final dropStates = watch(drop.instance, dropCounts);
    var dropTick = 0;
    void dropStep({
      bool jump = false,
      bool grounded = true,
      double vertical = 0,
    }) {
      _submit(
        drop.instance,
        drop.movement,
        speed: 1.5,
        heading: 0,
        jump: jump,
        grounded: grounded,
        vertical: vertical,
      );
      dropTick++;
    }

    for (int j = 0; j < 60; j++) {
      dropStep();
    }
    for (int j = 0; j < 20; j++) {
      dropStep(grounded: false, vertical: -1);
    }
    expect(_state(drop.instance), 'fall');
    for (int j = 0; j < 20; j++) {
      dropStep(jump: true, grounded: false, vertical: -2);
    }
    expect(dropCounts['launch'], 0);
    expect(dropStates, isNot(contains('anticipate')));
    for (int j = 0; j < 40; j++) {
      dropStep();
    }
    expect(dropStates, containsAll(['fall', 'land', 'move']));
    expect(dropCounts['launch'], 0);
    drop.instance.dispose();
    records.add({
      'case': 'ledge-drop',
      'ticks': dropTick,
      'states': dropStates,
      'launch': dropCounts['launch'],
      'airborneJumpIgnored': true,
    });

    // Blocked headroom: a held request expires without launching, and a fresh
    // press still launches once clearance is available.
    final blocked = Workshop(plan.createInstance());
    final blockedCounts = <String, int>{'launch': 0};
    final blockedStates = watch(blocked.instance, blockedCounts);
    var blockedTick = 0;
    void blockedStep({required bool jump, required bool clearance}) {
      _submit(
        blocked.instance,
        blocked.movement,
        speed: 0,
        heading: 0,
        jump: jump,
        grounded: true,
        clearance: clearance,
      );
      blockedTick++;
    }

    for (int j = 0; j < 60; j++) {
      blockedStep(jump: true, clearance: false);
    }
    expect(blockedCounts['launch'], 0);
    expect(_state(blocked.instance), 'move');
    for (int j = 0; j < 60; j++) {
      blockedStep(jump: false, clearance: true);
    }
    expect(blockedCounts['launch'], 0);
    expect(blockedStates, isNot(contains('anticipate')));
    for (int j = 0; j < 45; j++) {
      blockedStep(jump: true, clearance: true);
    }
    expect(blockedCounts['launch'], 1);
    blocked.instance.dispose();
    records.add({
      'case': 'blocked-headroom',
      'ticks': blockedTick,
      'states': blockedStates,
      'blockedLaunch': 0,
      'freshPressLaunch': blockedCounts['launch'],
    });

    _record('028-r3', records);
  });

  test('R7 compatible replacement, invalid replacement, detach and rebind', () {
    AnimationGraph buildGraph({double rate = 1, bool addParameter = false}) =>
        AnimationGraph(
          id: 'p0',
          inputs: [
            Parameter('go', ParameterKind.boolean, false),
            if (addParameter)
              Parameter('extra', ParameterKind.scalar, 0, min: -10, max: 10),
          ],
          nodes: [
            Clip('idle', 'a'),
            Clip('move', 'b', rate: rate),
            StateMachine(
              'fsm',
              'idle',
              {'idle': 'idle', 'move': 'move'},
              [
                Transition(
                  'start',
                  'idle',
                  'move',
                  when: {
                    'eq': ['go', true],
                  },
                ),
              ],
            ),
          ],
          output: 'fsm',
        );

    final plan = buildGraph().compile(skeleton: other, clips: [a, b]);
    final oldBinding = RecordingBinding(other);
    final i = plan.createInstance(binding: oldBinding)
      ..step(.2)
      ..set('go', true);
    for (int j = 0; j < 30; j++) {
      i.step(.01);
    }
    i.apply();
    expect(oldBinding.commitCount, 1);
    final beforeCompatible = i.checkpoint();
    final stateBefore = i.inspect()['nodes']['fsm']['state'];

    // Compatible revision by stable IDs preserves playback and state.
    final next = buildGraph(rate: .5).compile(skeleton: other, clips: [a, b]);
    i.replaceGraph(next);
    expect(i.inspect()['nodes']['fsm']['state'], stateBefore);
    expect(i.parameters['go'], true);
    expect(i.stepCount, 31);
    expect((i.checkpoint()['step'] as int), beforeCompatible['step'] as int);
    final afterCompatible = i.checkpoint();
    final beforeClock = i.inspect()['nodes']['move']['clock'] as double;
    i.step(.1);
    expect(
      i.inspect()['nodes']['move']['clock'],
      closeTo(beforeClock + .05, 1e-8),
    );

    // Incompatible replacement and malformed replacement fail before changing
    // the live instance.
    final incompatible = buildGraph(
      addParameter: true,
    ).compile(skeleton: other, clips: [a, b]);
    expect(
      () => i.replaceGraph(incompatible),
      throwsA(
        predicate(
          (e) =>
              e is SceneLocomotionException &&
              e.diagnostics.any(
                (d) => d.message.contains('incompatible graph'),
              ),
        ),
      ),
    );
    expect(i.checkpoint()['step'], (afterCompatible['step'] as int) + 1);
    expect(i.inspect()['nodes']['fsm']['state'], stateBefore);
    final malformed = buildGraph().toJson();
    ((malformed['nodes'] as List).last as Map).remove('type');
    expect(
      () => AnimationGraph.fromJson(malformed),
      throwsA(isA<SceneLocomotionException>()),
    );
    final missingClip = buildGraph().toJson();
    ((missingClip['nodes'] as List).cast<Map<String, Object?>>().singleWhere(
      (n) => n['id'] == 'move',
    ))['clip'] = 'absent';
    void compileMissingClip() {
      AnimationGraph.fromJson(
        missingClip,
      ).compile(skeleton: other, clips: [a, b]);
    }

    expect(
      compileMissingClip,
      throwsA(predicate((e) => e.toString().contains('absent'))),
    );
    final unchanged = i.checkpoint();
    i.step(.02);
    expect(i.stepCount, (afterCompatible['step'] as int) + 2);
    expect(i.checkpoint()['step'], (unchanged['step'] as int) + 1);

    // Detach stops all writes to the first model; binding a second model
    // resumes commits without touching the detached binding.
    i.detach();
    expect(oldBinding.isAttached, false);
    expect(oldBinding.detachCount, 1);
    final commitsAfterDetach = oldBinding.commitCount;
    i.step(.05);
    i.apply();
    expect(oldBinding.commitCount, commitsAfterDetach);
    final secondBinding = RecordingBinding(other);
    i.bind(secondBinding);
    expect(oldBinding.commitCount, commitsAfterDetach);
    i.step(.05);
    expect(i.apply(), isTrue);
    expect(secondBinding.commitCount, 1);
    expect(oldBinding.commitCount, commitsAfterDetach);
    expect(i.pose.rotations.every((x) => x.isFinite), isTrue);
    i.dispose();
    _record('028-r7', {
      'state': stateBefore,
      'stepAfterCompatible': 31,
      'checkpointStep': beforeCompatible['step'],
      'detachedCommits': commitsAfterDetach,
      'secondBindingCommits': secondBinding.commitCount,
    });
  });
  test('R4 layered actions, slots, full-body authority, cancellation, restore, '
      'blocked target and prop contact', () {
    const total = 960;
    const lower = <String>[
      'Hips',
      'LeftUpperLeg',
      'LeftLowerLeg',
      'LeftFoot',
      'RightUpperLeg',
      'RightLowerLeg',
      'RightFoot',
    ];
    final rows = <Object>[];

    // One run of the action script. Records per-tick lower-body poses,
    // action outcomes, the emitted event log and the prop response.
    Map<String, Object> run({
      required bool Function(int tick) blocked,
      bool actions = true,
      List<List<double>>? trace,
    }) {
      final w = Workshop(plan.createInstance());
      final i = w.instance;
      final tracked = <int, ActionHandle>{};
      final statuses = <int, ActionStatus>{};
      final outcomes = <int, List<String>>{};
      final logs = <Object>[];
      final hand = <int>[];
      i.listen((e) {
        logs.add(e.toJson());
        if (e.id == 'hand' && e.kind == 'point') hand.add(e.tick);
      });
      void play(String name) {
        w.play(name);
        tracked[w.action!.id] = w.action!;
      }

      void poll() {
        for (final entry in tracked.entries) {
          final now = entry.value.status;
          final last = statuses[entry.key];
          if (last != now &&
              <ActionStatus>[
                ActionStatus.completed,
                ActionStatus.cancelled,
                ActionStatus.interrupted,
                ActionStatus.rejected,
              ].contains(now)) {
            (outcomes[entry.key] ??= <String>[]).add(now.name);
          }
          statuses[entry.key] = now;
        }
      }

      for (int tick = 0; tick < total; tick++) {
        w.targetBlocked = blocked(tick);
        if (actions) {
          switch (tick) {
            case 60:
              play('wave');
            case 280:
              play('carry');
            case 315:
              play('hit');
            case 390:
              play('interact');
            case 415:
              w.action?.cancel();
            case 510:
              play('interact');
            case 720:
              w.action?.release();
          }
        }
        final t = tick / 120;
        w.step(
          t < 1
              ? 0
              : t < 2
              ? t - 1
              : t < 6
              ? 1.5
              : t < 8
              ? 5
              : 3,
          2 * pi * t / 4,
          aim: sin(t * 3),
          pitch: .5 * sin(2 * t),
        );
        poll();
        trace?.add([
          for (final name in lower)
            for (final value in [
              ...i.pose.translations.sublist(
                rig.resolveName(name) * 3,
                rig.resolveName(name) * 3 + 3,
              ),
              ...i.pose.rotations.sublist(
                rig.resolveName(name) * 4,
                rig.resolveName(name) * 4 + 4,
              ),
            ])
              value,
        ]);
      }
      i.dispose();
      return {
        'outcomes': {
          for (final entry in outcomes.entries)
            entry.key.toString(): entry.value,
        },
        'logs': logs,
        'hand': hand,
        'activations': w.activations,
        'handTicks': w.handTicks,
        'activationTick': w.activationTick,
      };
    }

    bool never(int tick) => false;
    bool secondBlocked(int tick) => tick >= 505 && tick <= 700;

    final successTrace = <List<double>>[];
    final success = run(blocked: never, trace: successTrace);
    final blocked = run(blocked: secondBlocked);
    expect(success['activations'], 1);
    expect(success['handTicks'], 1);
    expect(success['activationTick'], (success['hand'] as List).single);
    expect(blocked['activations'], 0);
    expect(blocked['handTicks'], 1);
    expect(blocked['activationTick'], -1);

    // The single hand contact belongs to the completed interaction; the
    // early-cancelled reach never emitted one and never opened success.
    final handEvents = (success['logs'] as List)
        .cast<Map>()
        .where((e) => e['id'] == 'hand')
        .toList();
    expect(handEvents, hasLength(1));
    final interactIds = <Object>{};
    for (final e in (success['logs'] as List).cast<Map>()) {
      if (e['id'] == 'interaction' && e['kind'] == 'begin') {
        interactIds.add(e['action']);
      }
    }
    // Each interact request opened and closed its window exactly once, even
    // the one cancelled mid-reach.
    for (final id in interactIds) {
      expect(
        (success['logs'] as List)
            .cast<Map>()
            .where(
              (e) =>
                  e['id'] == 'interaction' &&
                  e['action'] == id &&
                  e['kind'] == 'begin',
            )
            .length,
        1,
      );
      expect(
        (success['logs'] as List)
            .cast<Map>()
            .where(
              (e) =>
                  e['id'] == 'interaction' &&
                  e['action'] == id &&
                  e['kind'] == 'end',
            )
            .length,
        1,
      );
    }
    final allOutcomes = <String>[
      for (final list in (success['outcomes'] as Map).values)
        ...(list as List).cast<String>(),
    ];
    expect(allOutcomes.where((o) => o == 'cancelled'), hasLength(1));
    expect(allOutcomes.where((o) => o == 'completed'), hasLength(3));
    expect(allOutcomes.where((o) => o == 'interrupted'), hasLength(1));
    // One terminal result per action handle.
    for (final list in (success['outcomes'] as Map).values) {
      expect((list as List), hasLength(1));
    }
    // The blocked-target run still completes the action but the prop never
    // responded.
    for (final list in (blocked['outcomes'] as Map).values) {
      expect((list as List), hasLength(1));
    }

    // Checkpoint restoration: snapshot mid-hold of the successful
    // interaction, replay the tail and require identical events, poses,
    // action status and prop response.
    final probe = Workshop(plan.createInstance());
    ActionHandle? probeInteract2;
    void probeStep(int tick) {
      probe.targetBlocked = false;
      final t = tick / 120;
      probe.step(
        t < 1
            ? 0
            : t < 2
            ? t - 1
            : t < 6
            ? 1.5
            : t < 8
            ? 5
            : 3,
        2 * pi * t / 4,
        aim: sin(t * 3),
        pitch: .5 * sin(2 * t),
      );
    }

    for (int tick = 0; tick <= 580; tick++) {
      switch (tick) {
        case 60:
          probe.play('wave');
        case 280:
          probe.play('carry');
        case 315:
          probe.play('hit');
        case 390:
          probe.play('interact');
        case 415:
          probe.action?.cancel();
        case 510:
          probe.play('interact');
          probeInteract2 = probe.action;
      }
      probeStep(tick);
    }
    final saved = probe.checkpoint();
    for (int tick = 581; tick < total; tick++) {
      if (tick == 720) probe.action?.release();
      probeStep(tick);
    }
    final uninterruptedEvents = probe.instance.events
        .map((e) => e.toJson()..remove('instance'))
        .where((e) => (e['tick'] as int) > 580)
        .toList();
    final uninterruptedTranslations = probe.instance.pose.translations.toList();
    final uninterruptedRotations = probe.instance.pose.rotations.toList();
    final uninterruptedStatus = probeInteract2!.status;
    final uninterruptedActivations = probe.activations;

    final restored = Workshop(plan.createInstance());
    restored.restore(jsonDecode(jsonEncode(saved)));
    final restoredInteract2 = restored.instance.action(saved['id'] as int);
    for (int tick = 581; tick < total; tick++) {
      restored.targetBlocked = false;
      if (tick == 720) restored.action?.release();
      final t = tick / 120;
      restored.step(
        t < 1
            ? 0
            : t < 2
            ? t - 1
            : t < 6
            ? 1.5
            : t < 8
            ? 5
            : 3,
        2 * pi * t / 4,
        aim: sin(t * 3),
        pitch: .5 * sin(2 * t),
      );
    }
    expect(
      restored.instance.events
          .map((e) => e.toJson()..remove('instance'))
          .where((e) => (e['tick'] as int) > 580)
          .toList(),
      uninterruptedEvents,
    );
    expect(restored.instance.pose.translations, uninterruptedTranslations);
    expect(restored.instance.pose.rotations, uninterruptedRotations);
    expect(restoredInteract2!.status, uninterruptedStatus);
    expect(restored.activations, uninterruptedActivations);

    // Unmasked gait continuity: the lower body of the action run matches a
    // control run with identical inputs and no actions.
    final controlTrace = <List<double>>[];
    run(blocked: never, actions: false, trace: controlTrace);
    expect(controlTrace, hasLength(successTrace.length));
    var lowerWorst = 0.0;
    final lowerByJoint = <String, double>{};
    for (int tick = 0; tick < total; tick++) {
      for (int j = 0; j < lower.length; j++) {
        var d = 0.0;
        for (int k = 0; k < 7; k++) {
          d = max(
            d,
            (controlTrace[tick][j * 7 + k] - successTrace[tick][j * 7 + k])
                .abs(),
          );
        }
        lowerWorst = max(lowerWorst, d);
        lowerByJoint[lower[j]] = max(lowerByJoint[lower[j]] ?? 0, d);
      }
    }
    expect(lowerWorst, lessThan(1e-9));
    rows.add({
      'run': 'r4',
      'success': success,
      'blocked': blocked,
      'controlLowerWorst': lowerWorst,
      'lowerByJoint': lowerByJoint,
      'restoreEventsEqual': true,
    });
    _record('028-r4', rows);
  });
}
