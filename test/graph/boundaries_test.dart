import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

import 'core_test.dart' show a, b, rig, graph, invalid, record;
import '../library/library_test_support.dart';

void main() {
  test(
    '022 gate split includes exact endpoint, marker gate and reverse playback',
    () {
      final rows = <Object>[];
      for (final reverse in [false, true]) {
        for (final useMarker in [false, true]) {
          final g = graph([
            Clip(
              'source',
              'a',
              phase: reverse ? 1 : 0,
              rate: reverse ? -1 : 1,
              events: [
                {'id': 'cue', 'time': .5},
              ],
            ),
            Clip('target', 'b'),
            StateMachine(
              'm',
              'a',
              {'a': 'source', 'b': 'target'},
              [
                Transition(
                  'switch',
                  'a',
                  'b',
                  exit: useMarker ? null : .5,
                  when: useMarker ? {'marker': 'cue'} : null,
                ),
              ],
            ),
          ]);
          final i = g.createInstance()..step(.5);
          expect(i.inspect()['nodes']['m']['state'], 'b');
          expect(
            i.events.where((e) => e.kind == 'enter' && e.id == 'b').single.at,
            .5,
          );
          expect(i.pose.translations[1], 0);
          final j = g.createInstance()..step(.75);
          expect(j.pose.translations[1], closeTo(.75, 1e-8));
          rows.add(i.events.map((e) => e.toJson()).toList());
        }
      }
      record('022-boundary', rows);
    },
  );

  test(
    '019 host resolves extracted root once, corrects effector, failed callback rolls back',
    () {
      final moving = MotionClip(
        id: 'moving',
        skeletonFingerprint: rig.fingerprint,
        duration: 1,
        tracks: a.tracks,
        rootTrack: RootMotionTrack(
          jointIndex: 0,
          times: Float64List.fromList([0, 1]),
          translations: Float64List.fromList([0, 0, 0, 2, 0, 0]),
          rotations: Float64List.fromList([0, 0, 0, 1, 0, 0, 0, 1]),
        ),
      );
      final i = graph(
        [
          Clip(
            'play',
            'moving',
            events: [
              {'id': 'tap', 'time': .2, 'bone': 'spine'},
            ],
          ),
        ],
        clips: [moving],
      ).createInstance();
      final p = i.propose(1.25)!;
      expect(p.motion.x, closeTo(2.5, 1e-8));
      i.resolve(
        p,
        actual: const RootMotionDelta(x: .3),
        correct: (pose) => pose.setTranslation(1, 0, 4, 0),
      );
      expect(i.events, hasLength(2));
      expect(i.events.first.transform![13], closeTo(4.25, 1e-8));
      expect(i.lastMotion.x, .3);
      final c = i.checkpoint();
      expect(
        () => i.step(.2, collide: (_) => throw StateError('blocked')),
        throwsStateError,
      );
      expect(i.checkpoint(), c);
      expect(
        () => i.step(.2, correct: (_) => throw StateError('correction failed')),
        throwsStateError,
      );
      expect(i.checkpoint(), c);
    },
  );

  test(
    '020 migration, structural corruption and compatible edit preserve live state',
    () {
      final g = graph(
        [
          Clip('idle', 'a'),
          Clip('move', 'b'),
          StateMachine(
            'fsm',
            'idle',
            {'idle': 'idle', 'move': 'move'},
            [Transition('go', 'idle', 'move', minTime: .1, fade: .4)],
          ),
        ],
        clips: [a, b],
      );
      final restored = AnimationGraph.fromJson(
        {...g.graph.toJson(), 'version': 0},
        registry: GraphRegistry(
          migrations: {
            0: (m) => {...m, 'version': 1},
          },
        ),
      );
      expect(restored.encode(), g.graph.encode());
      final i = g.createInstance()..step(.2);
      final original = i.checkpoint();
      final invalidState = jsonDecode(jsonEncode(original));
      invalidState['runtime']['states']['fsm']['data']['age'] = 'broken';
      expect(() => i.restore(invalidState), invalid);
      expect(i.checkpoint(), original);
      expect(
        () =>
            AnimationGraph.fromJson({...restored.toJson(), 'unexpected': true}),
        invalid,
      );
      final edited = restored.toJson();
      final nodes = List<dynamic>.from(edited['nodes']);
      final clip = nodes.firstWhere((n) => n['id'] == 'move');
      clip['rate'] = .5;
      final next = AnimationGraph.fromJson(
        edited,
      ).compile(skeleton: rig, clips: [a, b]);
      i.replaceGraph(next);
      expect(i.stepCount, 1);
      i.step(.1);
      expect(i.inspect()['nodes']['move']['clock'], closeTo(.15, 1e-10));
    },
  );

  test(
    '007/034 incumbent and pending handles survive delayed publication and cancellation',
    () async {
      final fixture = LibraryFixture.build(ids: ['Idle', 'Wave', 'Hit']);
      final lib = await MotionLibrary.open(
        skeleton: fixture.skeleton,
        source: MemoryMotionByteSource(fixture.files),
        manifestPath: fixture.manifestPath,
        options: const MotionLibraryOptions(deferPublication: true),
      );
      final i = AnimationGraph(
        id: 'test',
        nodes: [Clip('idle', 'Idle'), AnimationSlot('arms', 'idle')],
        output: 'arms',
        actions: [
          for (final k in ['Wave', 'Hit'])
            Montage(
              k,
              'arms',
              entry: 'start',
              tracks: {'main': k},
              sections: {
                'start': {'track': 'main'},
              },
            ),
        ],
      ).compile(skeleton: fixture.skeleton, library: lib).createInstance();
      final original = i.playMontage('Wave');
      for (int k = 0; k < 8 && i.stepCount < 1; k++) {
        i.step(.1);
        await Future<void>.delayed(Duration.zero);
      }
      expect(original.status, ActionStatus.playing);
      final pending = i.playMontage('Hit', priority: 2);
      i.step(.1);
      expect(i.stepCount, 1);
      expect(original.status, ActionStatus.playing);
      expect(i.action(original.id), same(original));
      pending.cancel();
      await Future<void>.delayed(Duration.zero);
      i.step(.1);
      expect(pending.status, ActionStatus.cancelled);
      expect(original.status, ActionStatus.playing);
      expect(i.stepCount, 2);
      i.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(lib.stats.pinnedClipCount, 0);
      lib.dispose();
    },
  );
}
