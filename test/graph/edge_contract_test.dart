import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

import 'core_test.dart' show a, graph, invalid, number, steps, record;

void main() {
  test('021/030 overshoot timestamps and reverse seek traversal', () {
    final held = graph([
      Clip(
        'one',
        'a',
        mode: 'hold',
        rate: 2,
        events: [
          {'id': 'point', 'time': .5},
        ],
      ),
    ]).createInstance()..step(2);
    expect(
      held.events.singleWhere((e) => e.kind == 'point').at,
      closeTo(.25, 1e-10),
    );
    expect(
      held.events.singleWhere((e) => e.kind == 'complete').at,
      closeTo(.5, 1e-10),
    );
    final looping = graph([
      Clip(
        'l',
        'a',
        events: [
          {'id': 'first', 'time': .25},
          {'id': 'second', 'time': .75},
        ],
      ),
    ]).createInstance()..step(2);
    looping.seek(.1, replay: true);
    expect(looping.events.map((e) => e.id), [
      'second',
      'first',
      'second',
      'first',
    ]);
    expect(looping.events.map((e) => e.at), [1.75, 1.25, .75, .25]);
    expect(looping.events.every((e) => e.direction == -1), isTrue);
  });

  test(
    '023 queued requests expire during a lock and rapid interruptions stay bounded',
    () {
      final compiled = graph(
        [
          Clip('a', 'a'),
          Clip('b', 'b'),
          Clip('c', 'a'),
          StateMachine(
            'machine',
            'walk',
            {'walk': 'a', 'run': 'b', 'stop': 'c'},
            [
              Transition(
                'run',
                'walk',
                'run',
                when: {'trigger': 'go'},
                fade: .35,
                interrupt: 'locked',
              ),
              Transition(
                'stop',
                'run',
                'stop',
                when: {'trigger': 'halt'},
                queue: .08,
              ),
              Transition(
                'hit',
                '*',
                'walk',
                when: {'trigger': 'hit'},
                force: true,
                priority: 3,
                inertia: const InertialBlend(.1),
              ),
            ],
          ),
        ],
        inputs: [
          for (final k in ['go', 'halt', 'hit'])
            Parameter(k, ParameterKind.trigger, false),
        ],
      );
      final actor = compiled.createInstance()
        ..step(.01)
        ..trigger('go')
        ..step(.01)
        ..trigger('halt')
        ..step(.01);
      for (int j = 0; j < 40; j++) {
        actor.step(.01);
      }
      String state() => actor.inspect()['nodes']['machine']['state'];
      expect(state(), 'run');
      actor.trigger('hit');
      actor.step(.01);
      int peak = 0;
      for (int j = 0; j < 250; j++) {
        actor.trigger('go');
        actor.step(.35 * .35);
        expect(state(), 'run');
        actor.trigger('hit');
        actor.step(.000001);
        expect(state(), 'walk');
        expect(actor.pose.rotations.every((x) => x.isFinite), isTrue);
        final samples = actor.inspect()['samples'] as Map;
        expect(samples.containsKey('b'), isFalse);
        peak = max(peak, samples.length);
        expect(peak, lessThanOrEqualTo(2));
      }
      record('023-pressure', {
        'iterations': 250,
        'peakPlayers': peak,
        'final': actor.inspect(),
      });
    },
  );

  test(
    '025 filtering is time-based and invalid coordinates, rates and axes fail at compile',
    () {
      CompiledGraph compile(PoseNode node) => graph(
        [Clip('low', 'a'), Clip('high', 'b'), node],
        inputs: [number('x')],
      );
      for (final n in [
        BlendSpace1D('line', 'y', {'low': 0, 'high': 1}),
        BlendSpace1D('line', 'x', {'low': 1, 'high': 1}),
        BlendSpace1D('line', 'x', {'low': 0, 'high': 1}, rates: {'low': 0}),
      ]) {
        expect(() => compile(n), invalid);
      }
      final plan = compile(
        BlendSpace1D('line', 'x', {'low': 0, 'high': 1}, filter: .25),
      );
      for (final ticks in [1, 30, 60, 120]) {
        final instance = plan.createInstance()
          ..step(.1)
          ..set('x', 1.0);
        for (int j = 0; j < ticks; j++) {
          instance.step(1 / ticks);
        }
        expect(
          instance.inspect()['nodes']['line']['x'],
          closeTo(1 - exp(-4), 1e-9),
        );
        instance.reset();
        instance.step(.01);
        expect(instance.inspect()['nodes']['line']['x'], 0);
      }
    },
  );

  test('027 independent groups, scale bounds, double support and flight', () {
    for (final support in [.6, .3]) {
      final i = graph(
        [
          Clip('leg', 'feet', sync: 'distance', stride: 2),
          Clip('chest', 'a', sync: 'clock'),
          Blend('all', {'leg': 1, 'chest': 1}),
        ],
        inputs: [number('scale', 1)],
        groups: [
          SyncGroup(
            'distance',
            markers: ['left', 'right'],
            distance: true,
            strideScale: 'scale',
            minScale: .7,
            maxScale: 1.2,
          ),
          SyncGroup('clock', markers: []),
        ],
        clips: [
          a,
          steps('feet', 0, support: support),
        ],
      ).createInstance();
      i.set('scale', .1);
      i.step(.35, distance: 0);
      expect(i.inspect()['groups']['clock']['phase'], closeTo(.35, 1e-9));
      expect(i.inspect()['groups']['distance']['stride'], closeTo(1.4, 1e-9));
      i.step(.1, distance: .07);
      if (support > .5) expect(i.contacts.keys, containsAll(['left', 'right']));
      i.set('scale', 2.0);
      i.step(.1, distance: .84);
      expect(i.inspect()['groups']['distance']['phase'], closeTo(.4, 1e-9));
      if (support < .5) expect(i.contacts, isEmpty);
    }
  });

  test(
    '030/031 muting one diamond edge does not suppress an independent event path',
    () {
      final i = graph([
        Clip(
          'source',
          'a',
          events: [
            {'id': 'hit', 'time': .25, 'bone': 'spine', 'threshold': .49},
          ],
        ),
        Clip('under', 'b'),
        LayeredBlend('layer', 'under', [
          PoseLayer('source', weight: .5, events: false),
        ]),
        Blend('output', {'layer': 1, 'source': 1}),
      ]).createInstance()..step(.3);
      expect(i.events.where((e) => e.id == 'hit'), hasLength(1));
      expect(i.inspect()['samples']['source'], 1);
      expect(i.inspect()['contributions']['source'][1], closeTo(.75, 1e-9));
    },
  );
}
