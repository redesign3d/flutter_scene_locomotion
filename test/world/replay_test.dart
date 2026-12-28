import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
// The consumer depends on this package. A dependency back creates a cycle.
// ignore: avoid_relative_lib_imports
import '../../example/lib/scenarios/gameplay.dart';
// The consumer depends on this package. A dependency back creates a cycle.
// ignore: avoid_relative_lib_imports
import '../../example/lib/scenarios/physics.dart';
import 'replay.dart';
import 'rigs.dart';

const dt = 1 / 120;
void main() {
  test(
    '044 limb reaction, momentum, two recovery orientations, interruption, clearance and cleanup',
    () {
      final rig = workshopRig(1), p = PoseBuffer(rig), prev = PoseBuffer(rig);
      final physics = buildPhysics(rig),
          backend = physics.backend as PlanePhysics;
      final rows = <Object>[], directions = <String>{};
      final hips = rig.resolveName('Hips'),
          wrist = rig.resolveName('RightHand'),
          arm = rig.resolveName('RightLowerArm');
      final world = ReferenceWorld([
        Solid('floor', const V3(-100, -1, -100), const V3(100, 0, 100)),
      ]);
      physics.seed(
        prev,
        const Placement(),
        p,
        const Placement(),
        dt,
        full: false,
      );
      physics.hit(wrist, const V3(0, 0, -3));
      final before = p.orientation(arm);
      for (int i = 0; i < 15; i++) {
        p.resetToReference();
        physics.apply(
          p,
          Placement(V3(0, 0, -i * .005)),
          dt,
          weights: {wrist: .8, arm: .55},
        );
      }
      expect((before.inverse * p.orientation(arm)).angle, greaterThan(.01));
      expect(physics.ownsRoot, isFalse);
      for (int n = 0; n < 20; n++) {
        final sign = n.isEven ? 1.0 : -1.0;
        var placement = const Placement(V3(0, .3, 0));
        p.resetToReference();
        p.orient(hips, Rotation.axis(V3.right, sign * (1.1 + .01 * n)));
        prev.copyFrom(p);
        final velocity = V3(.035 * n, 0, .2 * sign);
        physics.seed(
          prev,
          Placement(placement.position - velocity * dt),
          p,
          placement,
          dt,
        );
        expect(
          (backend.bodies[hips]!.velocity - velocity).length,
          lessThan(1e-8),
        );
        physics.hit(rig.resolveName('Chest'), V3(0, -.5, sign * .15));
        var count = 0;
        void settle() {
          while (physics.mode == PhysicalMode.falling && count < 1100) {
            p.resetToReference();
            placement = physics.apply(p, placement, dt);
            expect(p.rotations.every((v) => v.isFinite), isTrue);
            count++;
          }
          expect(physics.mode, PhysicalMode.resting, reason: 'fall $n');
        }

        settle();
        final lengths = [
          for (final c in backend.links)
            ((backend.bodies[c.a]!.position - backend.bodies[c.b]!.position)
                            .length /
                        c.length -
                    1)
                .abs(),
        ];
        final penetration = backend.bodies.values
            .map((b) => b.radius - b.position.y)
            .reduce(max);
        expect(lengths.reduce(max), lessThan(.02));
        expect(penetration, lessThan(.01));
        final roof = Solid('roof', const V3(-10, 1, -10), const V3(10, 2, 10));
        world.solids.add(roof);
        expect(physics.beginRecovery(world, placement, const Hull()), isFalse);
        world.solids.remove(roof);
        expect(physics.beginRecovery(world, placement, const Hull()), isTrue);
        directions.add(physics.recovery!);
        rows.add({
          'trial': n,
          'velocity': velocity.xyz,
          'restTick': count,
          'error': lengths.reduce(max),
          'penetration': penetration,
          'clip': physics.recovery,
        });
        final check = placement;
        if (n == 0) {
          for (int i = 0; i < 36; i++) {
            placement = physics.apply(p, placement, dt);
          }
          physics.hit(hips, const V3(.55, 0, 0));
          expect(physics.mode, PhysicalMode.falling);
          count = 0;
          settle();
          expect(physics.beginRecovery(world, placement, const Hull()), isTrue);
        }
        for (int i = 0; i < 180; i++) {
          p.resetToReference();
          placement = physics.apply(p, placement, dt);
        }
        if (n != 0) {
          expect((placement.position - check.position).length, lessThan(.001));
        }
        expect(physics.mode, PhysicalMode.animated);
        expect(backend.bodies, isEmpty);
      }
      physics.dispose();
      expect(directions, {'sit-up', 'push-up'});
      evidence('044-falls', rows);
    },
  );

  test(
    '045 same public graph on two rigs, input replay, host adapter, checkpoint, simulated and rendered clocks',
    () {
      final rows = <Object>[];
      for (final ratio in [1.0, 1.25]) {
        final rig = workshopRig(ratio), plan = compileWorkshop(rig);
        final baseline = <GraphData>[], frames = <MotorFrame>[];
        for (final hz in [30, 60, 144]) {
          final g = Playground(
            plan.createInstance(id: 'game'),
            practiceWorld(),
          );
          final modes = <String>{};
          int tick = 0, display = 0, launches = 0, blocks = 0, air = 0;
          WarpResult? door;
          double maxContactError = 0;
          final emitted = <String>{};
          void Function()? restore;
          while (tick < 1560) {
            display++;
            while (tick < 1560 && (tick + 1) * hz <= display * 120) {
              if (tick == 570) restore = g.checkpoint();
              final frame = playStep(
                g,
                tick,
                external: hz == 144 ? frames[tick] : null,
              );
              if (frame.launched) launches++;
              if (frame.collision.blocked) blocks++;
              if (!frame.collision.grounded && g.free) air++;
              final output = sample(g, tick);
              if (g.physics.ownsRoot) {
                expect(
                  g.instance.events.where(
                    (e) => e.kind == 'contact' || e.clip != null,
                  ),
                  isEmpty,
                );
                expect(g.instance.contacts, isEmpty);
              }
              for (final c in g.contacts.where((e) => e.down)) {
                final frame = g.last.frame(g.rig['${c.side}Foot'], g.actor);
                final sole = g.soles[c.side]!;
                final rendered = frame.world(sole.heel.mix(sole.toe, c.pivot));
                maxContactError = max(
                  maxContactError,
                  (rendered - c.hit!.position).length,
                );
                expect((rendered - c.point).length, lessThan(1e-6));
                expect(emitted.add('$tick-${c.side}'), isTrue);
                expect((c.point - c.hit!.position).length, lessThan(.01));
              }
              modes.add(g.physics.mode.name);
              if (tick == 575) expect(g.instance.activeActions, greaterThan(0));
              if (tick == 920) door = g.interaction!.results.single;
              expect(g.last.rotations.every((x) => x.isFinite), isTrue);
              if (hz == 30) {
                baseline.add(output);
                frames.add(frame);
              } else {
                expect(
                  output,
                  baseline[tick],
                  reason: 'ratio=$ratio hz=$hz tick=$tick',
                );
              }
              if (tick == 659) {
                restore!();
                for (int i = 570; i <= 659; i++) {
                  playStep(g, i, external: hz == 144 ? frames[i] : null);
                  expect(sample(g, i), baseline[i], reason: 'checkpoint $i');
                }
              }
              tick++;
            }
            g.instance.apply();
          }
          expect(
            modes,
            containsAll(['falling', 'resting', 'recovering', 'animated']),
          );
          expect(launches, 1);
          expect(blocks, greaterThan(0));
          expect(air, greaterThan(0));
          expect(door!.outcome, WarpOutcome.reached, reason: '$door');
          expect(g.physics.backend.bodies, isEmpty);
          expect(g.free, isTrue);
          expect(g.effects.ripples, isNotEmpty);
          expect(
            g.effects.marks
                .map((e) => [e['id'], e['tick']].join('.'))
                .toSet()
                .length,
            g.effects.marks.length,
          );
          rows.add({
            'ratio': ratio,
            'graph': plan.graph.id,
            'hz': hz,
            'ticks': tick,
            'renders': display,
            'launches': launches,
            'blocked': blocks,
            'air': air,
            'modes': modes.toList(),
            'maxContactError': maxContactError,
            'doorMetres': door.metres,
            'doorRadians': door.radians,
            'bodies': g.physics.backend.bodies.length,
            'contacts': g.effects.marks,
            'ripples': g.effects.ripples.length,
          });
          g.dispose();
        }
        evidence('045-${ratio.toStringAsFixed(2)}', [
          for (int i = 0; i < 1560; i += 12) baseline[i],
        ]);
      }
      evidence('045-replay', rows);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
