import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

import 'rigs.dart';

const dt = 1 / 120;
void main() {
  test('038 rotating loops, reverse, heading, ownership, stale feedback', () {
    final rig = specimen(RigFamily.mixamo).rig;
    final clip = MotionClip(
      id: 'turn',
      skeletonFingerprint: rig.fingerprint,
      duration: 1,
      rootTrack: RootMotionTrack(
        jointIndex: 0,
        times: Float64List.fromList([0, 1]),
        translations: Float64List.fromList([0, 0, 0, 0, .2, -1]),
        rotations: Float64List.fromList([
          0,
          0,
          0,
          1,
          ...Rotation.heading(pi / 5).xyzw,
        ]),
      ),
    );
    final rows = <Object>[];
    for (final n in [-10, 10, 7, 1]) {
      for (int j = 0; j < 4; j++) {
        final start = Placement(V3.zero, Rotation.heading(j * pi / 2));
        final result = clip.movement(0, n.toDouble()).place(start);
        var pos = V3.zero;
        for (int k = 0; k < n.abs(); k++) {
          final heading = j * pi / 2 + (n > 0 ? k : -1 - k) * pi / 5;
          pos = pos + V3(sin(heading), .2, -cos(heading)) * n.sign.toDouble();
        }
        final error = (result.position - pos).length;
        expect(error, lessThan(1e-6));
        expect(
          (result.rotation.inverse * Rotation.heading(j * pi / 2 + n * pi / 5))
              .angle,
          lessThan(1e-6),
        );
        rows.add({
          'cycles': n,
          'start': j,
          'expected': pos.xyz,
          'actual': result.position.xyz,
          'error': error,
        });
      }
    }
    const extracted = RootAuthority(horizontal: MotionOwner.extracted);
    final returned = extracted.extracted(clip.movement(0, 1));
    expect(returned.z, closeTo(-1, 1e-8));
    expect(returned.y, 0);
    expect(extracted.select(returned, const RootMotionDelta()).horizontal, 0);
    final graph = AnimationGraph(
      id: 'turn',
      nodes: [
        Clip('base', 'turn'),
        AnimationSlot('body', 'base', root: true, axes: ['yaw']),
      ],
      output: 'body',
      actions: [
        Montage(
          'slot',
          'body',
          entry: 'first',
          tracks: {'main': 'turn'},
          sections: {
            'first': {'track': 'main'},
          },
        ),
      ],
    );
    final i = graph.compile(skeleton: rig, clips: [clip]).createInstance();
    final token = i.propose(.2)!;
    i.reject(token);
    expect(i.stepCount, 0);
    expect(() => i.resolve(token), throwsStateError);
    i.playMontage('slot', blendIn: 0);
    final first = i.propose(.25)!;
    expect(first.motion.z, closeTo(-.25, 1e-7));
    expect(first.motion.yaw, closeTo(pi / 20, 1e-7));
    i.resolve(first, actual: first.motion * .5);
    expect(i.lastMotion.z, closeTo(-.125, 1e-7));
    expect(() => i.resolve(first), throwsStateError);
    expect(
      const RootAuthority()
          .select(first.motion, const RootMotionDelta())
          .horizontal,
      0,
    );
    i.dispose();
    evidence('038-roots', rows);
  });

  test(
    '039 headings, diagonal, coyote, jump hold, low ceiling, sweep, slide, support and slope',
    () {
      final floor = Solid(
        'ground',
        const V3(-10, -1, -10),
        const V3(10, 0, 10),
      );
      final world = ReferenceWorld([floor]), c = CharacterController(world);
      final rows = <String, Object>{};
      for (int i = 0; i < 4; i++) {
        for (final forward in [true, false]) {
          c.reset(const Placement());
          final move = forward ? V3.forward : V3.right;
          for (int n = 0; n < 40; n++) {
            c.step(
              dt,
              CharacterInput(move: move, camera: i * pi / 2, aim: true),
            );
          }
          expect(
            (c.velocity - move.turn(i * pi / 2) * 1.5).length,
            lessThan(1e-6),
          );
          expect(c.actor.rotation.heading, closeTo(0, 1e-6));
        }
      }
      for (int n = 0; n < 80; n++) {
        c.step(dt, const CharacterInput(move: V3(1, 0, -1)));
      }
      expect(c.velocity.length, closeTo(1.5, 1e-7));
      c.reset(const Placement());
      final keys = <int>[];
      for (int i = 0; i < 360; i++) {
        if (c.step(dt, const CharacterInput(jump: true)).launched) keys.add(i);
      }
      expect(keys, hasLength(1));
      rows['launchTicks'] = keys;
      final wall = Solid('wall', const V3(-4, 0, -1), const V3(4, 4, -.997));
      world.solids.add(wall);
      final slide = world.sweep(V3.zero, const V3(1, 0, -20), const Hull());
      expect(slide.blocked, isTrue);
      expect(slide.position.z, closeTo(-.717, 1e-5));
      expect(slide.position.x, closeTo(1, 1e-5));
      for (int i = 0; i < 120; i++) {
        c.step(dt, const CharacterInput(move: V3.forward, sprint: true));
      }
      expect(c.velocity.length, lessThan(.0001));
      final blocked = c.step(
        dt,
        const CharacterInput(),
        motion: const RootMotionDelta(z: -20),
        authority: const RootAuthority(horizontal: MotionOwner.controller),
      );
      expect(blocked.collision.blocked, isTrue);
      expect(blocked.actual.horizontal, lessThan(1e-6));
      rows['wall'] = blocked.actor.position.xyz;
      world.solids.remove(wall);
      for (final h in [.18, .45]) {
        final step = Solid('step', const V3(-1, 0, -1), V3(1, h, -.5));
        world.solids.add(step);
        final result = world.sweep(V3.zero, const V3(0, 0, -.8), const Hull());
        expect(result.blocked, h > .26);
        expect(result.position.y, h > .26 ? 0 : h);
        rows['step$h'] = result.position.xyz;
        world.solids.remove(step);
      }
      final ceiling = Solid(
        'ceiling',
        const V3(-2, 1.3, -2),
        const V3(2, 2, 2),
      );
      world.solids.add(ceiling);
      c.reset(const Placement());
      final low = c.step(dt, const CharacterInput(jump: true));
      expect(low.crouched, isTrue);
      expect(low.requested, isFalse);
      world.solids.remove(ceiling);
      world.solids.add(Solid('roof', const V3(-2, 2.1, -2), const V3(2, 3, 2)));
      c.reset(const Placement());
      var hit = false;
      for (int i = 0; i < 60; i++) {
        hit |= c.step(dt, CharacterInput(jump: i == 0)).collision.ceiling;
      }
      expect(hit, isTrue);
      world.solids.removeLast();
      final steep = Solid(
        'slope',
        const V3(-2, -3, -1),
        const V3(2, 0, 1),
        slope: 2,
      );
      world.solids.add(steep);
      expect(
        world.sweep(V3.zero, const V3(0, 0, .2), const Hull()).blocked,
        isTrue,
      );
      world.solids.remove(steep);
      c.reset(const Placement());
      world.solids.clear();
      for (int i = 0; i < 5; i++) {
        c.step(dt, const CharacterInput());
      }
      expect(c.velocity.y, lessThan(0));
      expect(c.step(dt, const CharacterInput(jump: true)).requested, isTrue);
      world.solids.add(floor);
      c.reset(const Placement());
      floor.transform = const Placement(V3(.25, 0, .2));
      final moved = c.step(dt, const CharacterInput());
      expect(moved.actor.position.x, closeTo(.25, 1e-6));
      expect(moved.actual.horizontal, 0);
      rows['platform'] = moved.actor.position.xyz;
      final rewind = c.checkpoint();
      final before = c.step(dt, const CharacterInput(move: V3.right));
      rewind();
      expect(
        c.step(dt, const CharacterInput(move: V3.right)).actor.position.xyz,
        before.actor.position.xyz,
      );
      evidence('039-collision', rows);
    },
  );
}
