import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

// The consumer depends on this package. A dev dependency back would form a cycle.
// ignore: avoid_relative_lib_imports
import '../../example/lib/scenarios/actions.dart';
import 'core_test.dart' show record;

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
  final data = makeGraph();
  final plan = AnimationGraph.fromJson(
    jsonDecode(data.encode()),
  ).compile(skeleton: rig, clips: clips);
  test('028 start and stop follow a custom speed threshold', () {
    final recipe = LocomotionGraph.build(
      takes: {for (final k in roles) k: k},
      speeds: speeds,
      strides: strides,
      moveThreshold: .75,
    );
    final i = AnimationGraph.fromJson(
      jsonDecode(recipe.encode()),
    ).compile(skeleton: rig, clips: clips).createInstance();
    final input = MovementInputs();
    final states = <String>[];
    i.listen((e) {
      if (e.kind == 'enter') states.add(e.id);
    });
    void tick(double speed) {
      input.submit(
        i,
        dt: 1 / 120,
        dx: 0,
        dz: -speed / 120,
        vertical: 0,
        grounded: true,
        leftNext: true,
      );
      i.step(1 / 120);
    }

    tick(.3);
    tick(.75);
    expect(states, isNot(contains('startLeft')));
    for (int j = 0; j < 240; j++) {
      tick(.9);
    }
    tick(.75);
    expect(states, containsAllInOrder(['startLeft', 'move', 'stopLeft']));
    i.dispose();
  });

  test(
    '022/024/026/028 support, steering and interruption in the data graph',
    () {
      final i = plan.createInstance(), w = Workshop(i);
      final states = <String>[], trace = <Object>[];
      int impulses = 0;
      i.listen((e) {
        if (e.kind == 'enter') states.add(e.id);
        if (e.id == 'launch') impulses++;
      });
      String state() => i.inspect()['nodes']['motion']['state'];
      void run(
        int count,
        double speed,
        double heading, {
        bool strafe = false,
        bool crouch = false,
        bool jump = false,
        bool support = true,
        double dy = 0,
      }) {
        for (int j = 0; j < count; j++) {
          w.step(
            speed,
            heading,
            strafe: strafe,
            crouch: crouch,
            jump: jump,
            grounded: support,
            vertical: dy,
          );
        }
        trace.add({
          'tick': i.stepCount,
          'speed': speed,
          'heading': heading,
          'support': support,
          'state': state(),
          'impulses': impulses,
          'samples': i.inspect()['samples'],
        });
      }

      run(120, .15, 0);
      expect(i.inspect()['samples'], contains('walk'));
      run(120, 0, 0);
      expect(state(), 'move');
      run(150, 1, pi / 2, crouch: true, strafe: true);
      expect(i.inspect()['samples'], contains('crouch.right'));
      run(120, 8, pi / 4, strafe: true);
      expect(i.inspect()['samples'], contains('sprint.rightForward'));
      run(30, 8, pi / 4, strafe: true, jump: true);
      run(14, 8, pi / 4, strafe: true, support: false, dy: 4);
      expect(impulses, 1);
      // Early support before a normal descent should preempt the airborne chain.
      for (int j = 0; j < 90 && state() != 'land'; j++) {
        w.step(8, pi / 4, vertical: 1);
      }
      expect(state(), 'land');
      run(1, 8, pi / 4, strafe: true, support: false, dy: -3);
      expect(state(), 'fall');
      run(50, 8, pi / 4, strafe: true, support: false, dy: -3);
      run(18, 8, pi / 4, strafe: true);
      expect(state(), 'move');
      run(1, 8, -pi / 2);
      expect(state(), 'pivotLeft');
      run(110, 8, -pi / 2);
      run(1, 8, pi / 2);
      expect(state(), startsWith('reverse'));
      run(110, 8, pi / 2);
      run(1, 0, pi / 2);
      expect(state(), startsWith('stop'));
      i.teleport();
      final fresh = plan.createInstance();
      i.step(1 / 120);
      fresh.step(1 / 120);
      expect(i.pose.rotations, fresh.pose.rotations);
      expect(i.pose.translations, fresh.pose.translations);
      fresh.dispose();
      i.dispose();
      final player = plan.createInstance(), host = Workshop(player);
      double maxDelta = 0;
      for (final speed in [1.5, 3.0, 5.0, 8.0]) {
        for (int j = -120; j <= 360; j++) {
          final h = max(j, 0) * pi / 180;
          final before = List<double>.from(player.pose.rotations);
          host.step(speed, h);
          if (j < 0) continue;
          final snapshot = player.inspect();
          final Map samples = snapshot['samples'];
          expect(samples.values, everyElement(1));
          final Map weights = snapshot['nodes']['aimGraph']['weights'];
          double right = 0;
          weights.forEach((id, v) {
            if (id == 'idle') return;
            final parts = id.split('.');
            right +=
                speeds[parts[0]]! *
                sin(LocomotionGraph.directions.indexOf(parts[1]) * pi / 4) *
                v;
          });
          if (sin(h).abs() > .2) expect(right * sin(h), greaterThan(0));
          for (int k = 0; k < before.length; k += 4) {
            double dot = 0;
            for (int q = 0; q < 4; q++) {
              dot += before[k + q] * player.pose.rotations[k + q];
            }
            maxDelta = max(maxDelta, 2 * acos(dot.abs().clamp(0, 1)));
          }
        }
      }
      expect(maxDelta, lessThan(.4));
      record('028-support', {
        'states': states,
        'segments': trace,
        'maxStepRadians': maxDelta,
      });
      player.dispose();
    },
  );

  test('028 scripted action sequence with actual support and permissions', () {
    final i = plan.createInstance(), w = Workshop(i);
    final rows = <Object>[], states = <String>{};
    int impulses = 0;
    i.listen((e) {
      if (e.kind == 'enter') states.add(e.id);
      if (e.id == 'launch') impulses++;
      if (e.kind != 'update') rows.add(e.toJson());
    });
    for (int j = 0; j < 1200; j++) {
      w.script(j);
      if (j == 420) expect(w.activations, 0);
    }
    expect(impulses, 1);
    expect(w.activations, 1);
    expect(
      states,
      containsAll([
        'anticipate',
        'takeoffMoving',
        'rise',
        'apex',
        'fall',
        'land',
      ]),
    );
    record('028', {'states': states.toList(), 'timeline': rows});
  });
  test(
    '028 R1 speed ramp, R2 full circle, R3 held request, ledge and ceiling',
    () {
      final i = plan.createInstance(), w = Workshop(i);
      final states = <String>[], samples = <Object>[];
      int impulses = 0;
      i.listen((e) {
        if (e.kind == 'enter') states.add(e.id);
        if (e.id == 'launch') impulses++;
      });
      for (int j = 0; j < 240; j++) {
        w.step(0, 0, strafe: false);
      }
      for (int j = 0; j < 720; j++) {
        final speed = 8 * (1 - (360 - j).abs() / 360);
        w.step(speed, 0, strafe: false);
        if (j % 30 == 0) {
          samples.add(i.inspect()['nodes']['speedGraph']['weights']);
        }
      }
      for (int j = 0; j < 600; j++) {
        final h = j * pi / 150;
        w.step(3, h);
        expect(i.parameters['localRight'], closeTo(sin(h) * 3, 1e-8));
        expect(i.parameters['localForward'], closeTo(cos(h) * 3, 1e-8));
      }
      for (int j = 0; j < 240; j++) {
        w.step(
          0,
          0,
          strafe: false,
          jump: true,
          grounded: j < 28 || j >= 115,
          vertical: j < 28 ? 0 : 4 - (j - 28) * .1,
        );
      }
      expect(impulses, 1);
      expect(states, contains('takeoff'));
      for (int j = 0; j < 80; j++) {
        w.step(0, 0, grounded: false, vertical: -7);
      }
      w.step(0, 0);
      expect(states.last, 'heavyLand');
      for (int j = 0; j < 120; j++) {
        w.movement.submit(
          i,
          dt: 1 / 120,
          dx: 0,
          dz: 0,
          vertical: 0,
          grounded: true,
          clearance: false,
          jump: true,
        );
        i.step(1 / 120);
      }
      expect(impulses, 1);
      record('028-inputs', {'states': states, 'sweep': samples});
    },
  );

  test(
    '035 restore application state through the action loop, then replay into jump and landing',
    () {
      final w = Workshop(plan.createInstance()),
          v = Workshop(plan.createInstance());
      for (int j = 0; j < 620; j++) {
        w.script(j);
      }
      expect(w.action!.section, 'hold');
      v.restore(jsonDecode(jsonEncode(w.checkpoint())));
      expect(v.activations, 1);
      for (int j = 620; j < 1150; j++) {
        w.script(j);
        v.script(j);
        expect(w.instance.pose.translations, v.instance.pose.translations);
        expect(w.instance.pose.rotations, v.instance.pose.rotations);
        expect(
          w.instance.events.map((e) => (e.id, e.tick, e.kind)),
          v.instance.events.map((e) => (e.id, e.tick, e.kind)),
        );
        expect(v.action!.status, w.action!.status);
        expect(v.activations, w.activations);
      }
    },
  );

  test(
    '028 designer adds a sixth forward position and swimming by editing data',
    () {
      final m = jsonDecode(data.encode());
      final nodes = m['nodes'] as List;
      dynamic node(String id) => nodes.singleWhere((e) => e['id'] == id);
      nodes.add({...node('run'), 'id': 'cruise', 'clip': 'cruise'});
      node('speedGraph')['points']['cruise'] = 6.4;
      nodes.add({'id': 'swim', 'type': 'clip', 'clip': 'swim'});
      nodes.add({
        'id': 'water',
        'type': 'select',
        'key': 'movementMode',
        'cases': {'swim': 'swim'},
        'fallback': 'body',
      });
      m['output'] = 'water';
      final source = clips.firstWhere((e) => e.id == 'run');
      // Synthetic clip data stands in for two additional catalog entries.
      MotionClip take(String id) => MotionClip(
        id: id,
        duration: source.duration,
        skeletonFingerprint: rig.fingerprint,
        tracks: source.tracks,
        markers: source.markers,
      );
      final instance = AnimationGraph.fromJson(m)
          .compile(
            skeleton: rig,
            clips: [...clips, take('cruise'), take('swim')],
          )
          .createInstance();
      instance.set('speed', 6.4);
      instance.step(.01);
      expect(instance.inspect()['samples']['cruise'], 1);
      instance.set('movementMode', 'swim');
      instance.step(.1);
      expect(instance.inspect()['samples'], {'swim': 1});
    },
  );

  test(
    '028 impact classification stays latched and turn direction is stable',
    () {
      final i = plan.createInstance(), host = MovementInputs();
      final entries = <String>[];
      int landings = 0;
      i.listen((e) {
        if (e.kind == 'enter') entries.add(e.id);
        if (e.id == 'landing') landings++;
      });
      void tick({
        double speed = 0,
        double heading = 0,
        bool grounded = true,
        bool? left,
      }) {
        const dt = 1 / 120;
        host.submit(
          i,
          dt: dt,
          dx: sin(heading) * speed * dt,
          dz: -cos(heading) * speed * dt,
          vertical: grounded ? 0 : -7,
          grounded: grounded,
          facing: heading,
          leftNext: left,
        );
        i.step(dt, distance: dt * speed);
      }

      tick();
      tick(speed: 1, left: false);
      for (int j = 0; j < 90; j++) {
        tick(speed: 1);
      }
      tick(left: false);
      for (int j = 0; j < 90; j++) {
        tick();
      }
      tick(heading: -1);
      for (int j = 0; j < 90; j++) {
        tick(heading: -1);
      }
      tick(heading: -1, speed: 2, left: true);
      for (int j = 0; j < 90; j++) {
        tick(heading: -1, speed: 2);
      }
      tick(heading: pi - 1, speed: 2);
      for (int j = 0; j < 35; j++) {
        tick(grounded: false);
      }
      for (int j = 0; j < 100; j++) {
        tick();
      }
      expect(
        entries,
        containsAll([
          'startRight',
          'stopRight',
          'turnLeft',
          'startLeft',
          'reverseLeft',
          'fall',
          'heavyLand',
        ]),
      );
      expect(landings, 1);
      expect(entries, isNot(contains('land')));
      record('028-turns', entries);
    },
  );
  test(
    '031/032/034/035 live lower body survives gesture replacement and reaction fade',
    () {
      final rows = <Object>[];
      for (final speed in [0.0, 1.5, 5.0]) {
        final reference = Workshop(plan.createInstance()),
            layered = Workshop(plan.createInstance());
        final contacts = <String>[], baseline = <String>[];
        void track(Workshop actor, List<String> log) {
          actor.instance.listen((e) {
            if (e.kind == 'point' && ['left', 'right'].contains(e.id)) {
              log.add('${e.tick} ${e.id}');
            }
          });
        }

        track(reference, baseline);
        track(layered, contacts);
        final moved = <String>{};
        for (int tick = 0; tick < 430; tick++) {
          if (tick == 70) layered.play('wave');
          if (tick == 92) layered.play('nod');
          if (tick == 100) layered.play('hit');
          if (tick == 112) layered.instance.playMontage('carry', priority: 4);
          if (tick == 140) layered.instance.playMontage('wave', priority: 5);
          for (final actor in [reference, layered]) {
            actor.step(speed, .32, aim: .4, pitch: .2);
          }
          final a = reference.instance, b = layered.instance;
          expect(
            b.pose.translations,
            a.pose.translations,
            reason: 'speed $speed, tick $tick',
          );
          expect(b.contacts, a.contacts);
          expect(b.lastMotion.toJson(), a.lastMotion.toJson());
          for (final joint in rig.joints) {
            final k = 4 * joint.index;
            final expected = a.pose.rotations.sublist(k, k + 4);
            final actual = b.pose.rotations.sublist(k, k + 4);
            if (!joint.path.contains('/Spine') || tick >= 400) {
              expect(
                actual,
                expected,
                reason: 'speed $speed, tick $tick, ${joint.id}',
              );
            } else if (List.generate(
              4,
              (j) => (expected[j] - actual[j]).abs(),
            ).any((x) => x > 1e-4)) {
              moved.add(joint.id);
            }
          }
        }
        expect(contacts, baseline);
        if (speed > 0) expect(contacts, isNotEmpty);
        expect(
          moved,
          containsAll(['Head', 'Spine', 'RightUpperArm', 'RightLowerArm']),
        );
        expect(layered.instance.activeActions, 0);
        rows.add({
          'speed': speed,
          'altered': moved.toList(),
          'ticks': 430,
          'contacts': contacts,
          'baseline': baseline,
        });
        layered.instance.dispose();
        reference.instance.dispose();
      }
      record('031-035-isolation', rows);
    },
  );
}
