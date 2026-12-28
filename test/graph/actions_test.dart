import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

import 'core_test.dart' show a, b, graph, invalid, number, record, rig;

MotionClip local(
  String id, {
  int joint = 1,
  double angle = 0,
  double height = 2,
  bool flip = false,
}) {
  final sign = flip ? -1.0 : 1.0;
  return MotionClip(
    id: id,
    duration: 1,
    skeletonFingerprint: rig.fingerprint,
    tracks: [
      MotionTrack(
        jointIndex: joint,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: Float64List.fromList([0, 1]),
        values: Float64List.fromList([0, height, 0, 0, height, 0]),
      ),
      MotionTrack(
        jointIndex: joint,
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.linear,
        times: Float64List.fromList([0, 1]),
        values: Float64List.fromList([
          for (int i = 0; i < 2; i++) ...<double>[
            0,
            0,
            sign * sin(angle / 2),
            sign * cos(angle / 2),
          ],
        ]),
      ),
    ],
  );
}

AnimationInstance slots() {
  final g = AnimationGraph(
    id: 'actions',
    inputs: [Parameter('alt', ParameterKind.boolean, false)],
    nodes: [
      Clip('base', 'a'),
      AnimationSlot('upper', 'base', mask: 'spine'),
      AnimationSlot('face', 'upper'),
      AnimationSlot('body', 'face'),
    ],
    output: 'body',
    masks: {'spine': 'spine'},
    actions: [
      for (final name in ['wave', 'hit', 'nod'])
        Montage(
          name,
          name == 'nod' ? 'face' : 'upper',
          entry: 'action',
          tracks: {'clip': 'overlay'},
          sections: {
            'action': {
              'track': 'clip',
              'events': [
                {'id': 'point', 'time': .5, 'bone': 'spine'},
                {'id': 'window', 'time': .05, 'end': .95},
              ],
            },
          },
        ),
      Montage(
        'reach',
        'body',
        entry: 'in',
        tracks: {'main': 'b'},
        sections: {
          'in': {
            'track': 'main',
            'end': .2,
            'next': 'repeat',
            'events': [
              {'id': 'hand', 'time': .1, 'bone': 'spine'},
            ],
          },
          'repeat': {
            'track': 'main',
            'end': .1,
            'loops': 3,
            'next': 'out',
            'release': 'out',
            'when': {
              'eq': ['alt', true],
            },
            'alternative': 'alt',
            'events': [
              {'id': 'grip', 'time': .05},
            ],
          },
          'out': {'track': 'main', 'end': .1},
          'alt': {'track': 'main', 'end': .05},
        },
        blendIn: 0,
        blendOut: 0,
      ),
    ],
  );
  return AnimationGraph.fromJson(jsonDecode(g.encode()))
      .compile(skeleton: rig, clips: [a, b, local('overlay')])
      .createInstance(id: 'demo');
}

void main() {
  test(
    '030 three loops in either direction, quiet seek and world position',
    () {
      for (final rate in [1.0, -1.0]) {
        final i = graph([
          Clip(
            'c',
            'a',
            rate: rate,
            events: [
              {'id': 'A', 'time': .25, 'bone': 'spine'},
              {'id': 'B', 'time': .75},
              {'id': 'boundary', 'time': 0},
              {'id': 'wrapped', 'time': .9, 'end': .1},
            ],
          ),
        ]).createInstance();
        i.setActorMatrix([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 4, 0, 0, 1]);
        final log = <MotionEvent>[];
        final cancel = i.listen(log.add);
        i.step(3);
        final first = log.where((e) => e.kind == 'point');
        expect(first.map((e) => e.id), [
          for (int j = 0; j < 3; j++) ...[
            if (rate > 0) ...['A', 'B'] else ...['B', 'A'],
            'boundary',
          ],
        ]);
        expect(
          first.firstWhere((e) => e.id == 'A').transform!.sublist(12, 15),
          [4, 1, 0],
        );
        expect(log.where((e) => e.kind == 'begin').length, 3);
        i.pause();
        i.apply();
        final count = log.length;
        i.seek(.5);
        expect(log.length, count);
        i.seek(1.5, replay: true);
        expect(log.length, greaterThan(count));
        cancel();
        record('030-$rate', [for (final e in log) e.toJson()]);
      }
    },
  );

  test('031 feathering, overlap order, rig mismatch, local vs component', () {
    final mask = BoneMask.resolve(rig, {'subtree': 'root', 'feather': 2});
    expect(mask.weights, [1 / 3, 2 / 3]);
    expect(
      BoneMask.resolve(rig, {
        'exclude': ['root', 'spine'],
      }).weights,
      [1, 0],
    );
    expect(() => BoneMask.resolve(rig, {'fingerprint': 'foreign'}), invalid);
    final rows = <Object>[];
    for (final component in [false, true]) {
      for (final k in [0.0, .25, .5, 1.0]) {
        final g = AnimationGraph(
          id: 'layers',
          output: 'mix',
          masks: {'m': 'spine'},
          nodes: [
            Clip('a', 'root'),
            Clip('s', 'upper'),
            LayeredBlend('mix', 'a', [
              PoseLayer('s', weight: k, mask: 'm', component: component),
            ]),
          ],
        );
        final i =
            g
                .compile(
                  skeleton: rig,
                  clips: [
                    local('root', joint: 0, angle: pi / 2),
                    local('upper'),
                  ],
                )
                .createInstance()
              ..step(.25);
        expect(i.pose.translations[4], closeTo(1 + k, 1e-8));
        expect(i.pose.translations[1], 2);
        expect(
          i.pose.rotations[6],
          closeTo(component ? -sin(pi * k / 4) : 0, 1e-6),
        );
        rows.add([component, k, i.pose.translations[4], i.pose.rotations[6]]);
      }
    }
    for (final reverse in [true, false]) {
      final layers = [
        PoseLayer('first', weight: .5),
        PoseLayer('second', weight: .5),
      ];
      final i = graph(
        [
          Clip('base', 'a'),
          Clip('first', 'x'),
          Clip('second', 'y'),
          LayeredBlend(
            'mix',
            'base',
            reverse ? layers.reversed.toList() : layers,
          ),
        ],
        clips: [a, local('x', height: 3), local('y', height: 5)],
      ).createInstance()..step(.25);
      expect(i.pose.translations[4], reverse ? 3 : 3.5);
    }
    record('031', rows);
  });

  test('032 additive reconstruction, separate reference, sign and drift', () {
    final log = <Object>[];
    for (final flip in [false, true]) {
      final i = graph(
        [
          Clip('base', 'a'),
          Clip('upper', 's'),
          LayeredBlend('mix', 'base', [
            AdditiveLayer('upper', reference: 'ref', weight: 'w'),
          ]),
        ],
        inputs: [number('w')],
        clips: [
          a,
          local('s', angle: pi / 2, flip: flip, height: 3),
          local('ref', height: 1),
        ],
      ).createInstance();
      i.step(.1);
      expect(i.pose.translations[4], 1);
      i.set('w', 1);
      i.step(.1);
      for (int j = 0; j < 120; j++) {
        i.step(.1);
      }
      expect(i.pose.translations[4], 3);
      expect(i.pose.rotations[6], closeTo(sqrt(.5), 1e-8));
      log.add(i.pose.rotations.toList());
    }
    record('032', log);
  });

  test('033 branch timing and substep remainder across multiple sections', () {
    final log = <Object>[];
    for (final dt in [1 / 30, 1 / 60, .037, 1.0]) {
      final i = slots()..set('alt', true);
      final h = i.playMontage('reach');
      final events = <MotionEvent>[];
      i.listen(events.add);
      for (var j = 0; j < 100 && !h.finished; j++) {
        i.step(dt);
      }
      expect(h.status, ActionStatus.completed);
      expect(h.section, 'alt');
      expect(events.where((e) => e.kind == 'point').map((e) => e.id), [
        'hand',
        'grip',
        'grip',
        'grip',
      ]);
      expect(
        events.singleWhere((e) => e.kind == 'completed').at,
        closeTo(.55, 1e-8),
      );
      log.add(events.map((e) => e.toJson()).toList());
    }
    final i = slots();
    final h = i.playMontage('reach');
    h.jumpTo('repeat');
    i.step(.05);
    expect(i.events.any((e) => e.id == 'hand'), false);
    h.pause();
    i.step(.5);
    expect(h.progress, .5);
    h.resume();
    h.release();
    i.step(.1);
    expect(h.section, 'out');
    expect(() => h.jumpTo('missing'), invalid);
    record('033', log);
  });

  test(
    '034 arbitration, cancellation, stale handles, callback and queued expiration',
    () {
      final i = slots();
      final log = <MotionEvent>[];
      i.listen(log.add);
      final wave = i.playMontage('wave', priority: 2),
          nod = i.playMontage('nod');
      i.step(.15);
      expect(i.activeActions, 2);
      final reject = i.playMontage('hit'),
          queued = i.playMontage('hit', queue: .12);
      i.step(.05);
      expect(reject.status, ActionStatus.rejected);
      expect(queued.status, ActionStatus.queued);
      final hit = i.playMontage('hit', priority: 4);
      i.step(.1);
      expect(wave.status, ActionStatus.interrupted);
      wave.stop();
      expect(hit.finished, false);
      final body = i.playMontage('reach', priority: 5, exclusive: true);
      i.step(.05);
      expect(hit.status, ActionStatus.interrupted);
      expect(nod.status, ActionStatus.interrupted);
      expect(queued.status, ActionStatus.rejected);
      body.cancel();
      i.step(.1);
      expect(body.status, ActionStatus.cancelled);
      expect(log.where((e) => e.id == 'hand'), isEmpty);
      expect(
        log.where((e) => e.action == wave.id && e.kind == 'end'),
        hasLength(1),
      );
      expect(i.pose.translations[1], closeTo(.45, 1e-8));
      final h = i.playMontage('wave');
      ActionHandle? next;
      i.listen((e) {
        if (e.id == 'point') next = i.playMontage('nod');
      });
      i.step(.51);
      expect(next!.status, ActionStatus.requested);
      i.step(.1);
      expect(next!.status, ActionStatus.playing);
      h.cancel();
      i.step(.1);
      expect(
        log.where((e) => e.action == h.id && e.kind == 'cancelled'),
        hasLength(1),
      );
      i.dispose();
      expect(next!.status, ActionStatus.cancelled);
      record('034', [for (final e in log) e.toJson()]);
    },
  );

  test('035 restore an overlay and an action loop including window state', () {
    for (final name in ['wave', 'reach']) {
      final i = slots(), j = slots();
      final h = i.playMontage(name);
      i.step(.24);
      j.restore(jsonDecode(jsonEncode(i.checkpoint())));
      final copy = j.action(h.id)!;
      final rows = <Object>[];
      for (var tick = 0; tick < 150; tick++) {
        i.step(.01);
        j.step(.01);
        expect(copy.status, h.status);
        expect(copy.section, h.section);
        expect(j.pose.translations, i.pose.translations);
        expect(j.pose.rotations, i.pose.rotations);
        expect(
          j.events.map((e) => e.toJson()),
          i.events.map((e) => e.toJson()),
        );
        if (i.events.isNotEmpty) {
          rows.add(i.events.map((e) => e.toJson()).toList());
        }
      }
      record('035-$name', rows);
    }
  });
  test(
    '017/018/020/022 stable guard priority and equivalent JSON on a reused branch',
    () {
      final log = <Object>[];
      AnimationGraph build(bool reverse) {
        final edges = [
          for (final name in ['z', 'a'])
            Transition(
              name,
              'idle',
              name,
              when: {
                'all': [
                  {
                    'ge': ['x', .5],
                  },
                  {
                    'not': {
                      'eq': ['off', true],
                    },
                  },
                ],
              },
              fade: .1,
            ),
        ];
        final nodes = [
          Clip('idle', 'a'),
          Clip('fast', 'b'),
          Blend('reused', {'idle': 1, 'fast': 1}),
          StateMachine('machine', 'idle', {
            'idle': 'idle',
            'a': 'reused',
            'z': 'fast',
          }, reverse ? edges.reversed.toList() : edges),
        ];
        return AnimationGraph(
          id: 'stable',
          inputs: [number('x'), Parameter('off', ParameterKind.boolean, false)],
          nodes: reverse ? nodes.reversed.toList() : nodes,
          output: 'machine',
        );
      }

      final plans = [
        build(false),
        AnimationGraph.fromJson(jsonDecode(build(true).encode())),
      ];
      for (final plan in plans) {
        final i = plan
            .compile(skeleton: rig, clips: [a, b])
            .createInstance(id: 'object');
        final events = <Object>[];
        i.listen((event) => events.add(event.toJson()));
        i.step(.05);
        i.set('x', .5);
        final trace = <Object>[];
        for (int j = 0; j < 20; j++) {
          i.step(.01);
          final cur = i.inspect();
          expect(cur['nodes']['machine']['winner'], 'a');
          expect(cur['samples']['idle'], 1);
          trace.add({'active': cur['active'], 'y': i.pose.translations[1]});
        }
        expect(i.pose.translations[1], closeTo(.425, 1e-8));
        final invalidEdit = plan.toJson();
        (invalidEdit['nodes'] as List).singleWhere(
          (n) => n['id'] == 'fast',
        )['clip'] = 'absent';
        expect(
          () => i.replaceGraph(
            AnimationGraph.fromJson(
              invalidEdit,
            ).compile(skeleton: rig, clips: [a, b]),
          ),
          throwsA(predicate((e) => e.toString().contains('absent'))),
        );
        i.step(.01);
        expect(i.pose.translations[1], closeTo(.445, 1e-8));
        log.add({'trace': trace, 'events': events});
      }
      expect(log.first, log.last);
      record('017-022-equivalence', log);
    },
  );

  test(
    '021 enum fallback and interruption across equivalent antipodal inputs',
    () {
      final i = graph(
        [
          Clip('one', 'a'),
          Clip('two', 'b'),
          BlendByEnum(
            'select',
            'kind',
            {'a': 'one', 'b': 'two'},
            fallback: 'one',
            fade: .2,
          ),
        ],
        inputs: [
          Parameter(
            'kind',
            ParameterKind.choice,
            'a',
            choices: ['a', 'b', 'c'],
          ),
        ],
      ).createInstance()..step(.1);
      for (final key in ['b', 'c', 'b', 'a', 'b', 'a']) {
        final before = i.pose.translations[1];
        i.set('kind', key);
        i.step(1e-8);
        expect(i.pose.translations[1], closeTo(before, 1e-6));
        i.step(.04);
      }
      final mix = graph(
        [
          Clip('x', 'positive'),
          Clip('y', 'negative'),
          Blend('mix', {'x': 1, 'y': 1}),
        ],
        clips: [
          local('positive', angle: pi / 2),
          local('negative', angle: pi / 2, flip: true),
        ],
      ).createInstance()..step(.3);
      expect(mix.pose.rotations[6].abs(), closeTo(sqrt(.5), 1e-8));
    },
  );

  test(
    '033/034 bad montage routes, missing assets and a forced section jump',
    () {
      CompiledGraph compile(
        String name,
        GraphData spec, {
        String slot = 'slot',
        String asset = 'a',
      }) => AnimationGraph(
        id: 'validation',
        output: 'slot',
        nodes: [Clip('base', 'a'), AnimationSlot('slot', 'base', root: true)],
        actions: [
          Montage(
            'use',
            slot,
            entry: name,
            tracks: {'clip': asset},
            sections: {name: spec},
          ),
        ],
      ).compile(skeleton: rig, clips: [a]);
      for (final section in <GraphData>[
        {'track': 'unknown'},
        {'track': 'clip', 'next': 'nowhere'},
        {'track': 'clip', 'start': .5, 'end': .5, 'next': 'start'},
        {'track': 'clip', 'start': .8, 'end': .3},
        {'track': 'clip', 'loops': 0},
      ]) {
        expect(() => compile('start', section), invalid);
      }
      expect(() => compile('', {'track': 'clip'}), invalid);
      expect(() => compile('start', {'track': 'clip'}, slot: 'ghost'), invalid);
      expect(
        () => compile('start', {'track': 'clip'}, asset: 'absent'),
        invalid,
      );
      final i = slots();
      final h = i.playMontage('reach');
      final events = <String>[];
      i.listen((e) => events.add(e.id));
      i.step(.01);
      h.jumpTo('out');
      i.step(.01);
      expect(h.section, 'out');
      expect(events, isNot(contains('hand')));
      expect(events, isNot(contains('grip')));
      expect(i.lastMotion.horizontal, 0);
    },
  );
}
