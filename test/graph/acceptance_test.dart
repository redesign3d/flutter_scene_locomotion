import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

import '../library/library_test_support.dart';
import 'core_test.dart'
    show a, b, graph, number, steps, rig, record, invalid, Tail;

void main() {
  test(
    '018 compiled diamond work stays fixed when every joint has a track',
    () {
      final rows = <String, Object>{};
      for (final count in [2, 128]) {
        final skeleton = SkeletonDefinition.build(
          joints: [
            for (int j = 0; j < count; j++)
              SkeletonJointInput(
                id: 'j$j',
                name: 'j$j',
                path: j == 0 ? 'j0' : 'j0/j$j',
                parentId: j == 0 ? null : 'j0',
                restTranslation: [0, 0, 0],
                restRotation: [0, 0, 0, 1],
                restScale: [1, 1, 1],
              ),
          ],
        );
        final clip = MotionClip(
          id: 'tracked',
          skeletonFingerprint: skeleton.fingerprint,
          duration: 1,
          tracks: [
            for (int j = 0; j < count; j++)
              MotionTrack(
                jointIndex: j,
                channel: MotionChannel.translation,
                interpolation: MotionInterpolation.linear,
                times: Float64List.fromList([0, 1]),
                values: Float64List.fromList([0, 0, 0, 0, 1, 0]),
              ),
          ],
        );
        final i = AnimationGraph(
          id: 'dense',
          nodes: [
            Clip(
              'src',
              'tracked',
              events: [
                {'id': 'point', 'time': .02, 'bone': 'j1'},
              ],
            ),
            Blend('left', {'src': 1}),
            Blend('right', {'src': 1}),
            Blend('result', {'left': 1, 'right': 1}),
          ],
          output: 'result',
        ).compile(skeleton: skeleton, clips: [clip]).createInstance();
        i.step(.01);
        final cold = i.inspect()['execution'];
        i.step(.02);
        final warm = i.inspect()['execution'];
        expect(i.events.single.bone, 'j1');
        expect(i.pose.translations[count * 3 - 2], closeTo(.03, 1e-8));
        expect(i.inspect()['samples'], {'src': 1});
        expect(cold, {
          'composedNodes': 4,
          'eventPathVisits': 3,
          'jointResolutions': 1,
        });
        expect(warm, {
          'composedNodes': 4,
          'eventPathVisits': 3,
          'jointResolutions': 0,
        });
        rows['$count'] = {'cold': cold, 'warm': warm};
        i.dispose();
      }
      record('018-execution', rows);
    },
  );

  test(
    '018 ports, versions and inactive slots are decided at compile time',
    () {
      final registry = GraphRegistry(
        nodes: {
          'tail@1': ExtensionFactory(
            inputs: 1,
            fields: {},
            validate: (_, _) {},
            create: (_, _) => Tail(),
          ),
        },
      );
      for (final type in ['tail@1', 'tail@2']) {
        expect(
          () => graph([
            PoseNode('bad', type, {'inputs': []}),
          ], registry: registry),
          invalid,
        );
      }
      final plan = graph([
        Clip('source', 'a'),
        PoseNode('buffer', 'cache', {'base': 'source'}),
        Clip('other', 'b'),
        Blend('mix', {'buffer': 1, 'other': 1}),
      ]);
      final i = plan.createInstance();
      final count = plan.describe()['buffers'] as int;
      expect(count, lessThan(4));
      for (int tick = 1; tick <= 10; tick++) {
        i.step(.05);
        expect(i.pose.translations[1], closeTo(tick * .1, 1e-8));
        expect(i.inspect()['samples'], {'other': 1, 'source': 1});
      }
    },
  );

  test('019 dispose while loading, immediate respawn and quiet seek', () async {
    final f = LibraryFixture.build(ids: ['motion']);
    final source = ControlledByteSource(f.files);
    final library = await MotionLibrary.open(
      skeleton: f.skeleton,
      source: source,
      manifestPath: f.manifestPath,
      options: const MotionLibraryOptions(deferPublication: true),
    );
    final plan = AnimationGraph(
      id: 'late',
      nodes: [
        Clip(
          'p',
          'motion',
          events: [
            {'id': 'hit', 'time': .2},
          ],
        ),
      ],
      output: 'p',
    ).compile(skeleton: f.skeleton, library: library);
    source.hold = true;
    final old = plan.createInstance();
    int stale = 0;
    old.listen((_) {
      stale++;
    });
    old.step(.3);
    await Future<void>.delayed(Duration.zero);
    expect(old.stepCount, 0);
    expect(source.pending, hasLength(1));
    old.dispose();
    final fresh = plan.createInstance();
    fresh.step(.1);
    source.hold = false;
    await Future<void>.delayed(Duration.zero);
    while (source.pending.isNotEmpty) {
      source.completePending(source.takePendingAt(0));
    }
    await Future<void>.delayed(Duration.zero);
    fresh.step(.1);
    expect(fresh.stepCount, 1);
    fresh.pause();
    fresh.step(.3);
    fresh.seek(.3);
    fresh.resume();
    fresh.step(.1);
    expect(fresh.events, isEmpty);
    expect(fresh.contacts, isEmpty);
    expect(stale, 0);
    fresh.dispose();
    expect(library.stats.pinnedClipCount, 0);
    library.dispose();
  });

  test(
    '023/024 gait interruption chain and compound history preserve poses',
    () {
      final nodes = [
        'walk',
        'run',
        'stop',
        'hit',
        'recovery',
        'low',
        'aim',
        'fall',
      ];
      final plan = graph(
        [
          for (final k in nodes)
            Clip(
              k,
              k == 'run' ? 'b' : 'a',
              events: k == 'run'
                  ? [
                      {'id': 'ghost', 'time': .36},
                    ]
                  : [],
            ),
          StateMachine(
            'body',
            'ground',
            {for (final k in nodes) k: k},
            [
              for (final path in [
                ('walk', 'run'),
                ('run', 'stop'),
                ('stop', 'hit'),
                ('hit', 'recovery'),
                ('recovery', 'low'),
                ('low', 'aim'),
                ('ground', 'fall'),
                ('fall', 'ground'),
              ])
                Transition(
                  'to.${path.$2}',
                  path.$1,
                  path.$2,
                  when: {'trigger': path.$2},
                  force: path.$2 == 'fall',
                  priority: path.$2 == 'fall' ? 3 : 1,
                  fade: path.$2 == 'run' ? 1 : .1,
                  inertia: ['stop', 'hit', 'fall'].contains(path.$2)
                      ? const InertialBlend(.15)
                      : null,
                ),
            ],
            parents: {
              'walk': 'ground',
              'run': 'ground',
              'low': 'crouch',
              'aim': 'crouch',
              'crouch': 'ground',
            },
            initial: {'ground': 'walk', 'crouch': 'low'},
            history: {'ground': 'deep'},
          ),
        ],
        inputs: [
          for (final k in [...nodes, 'ground'])
            Parameter(k, ParameterKind.trigger, false),
        ],
      );
      final actor = plan.createInstance();
      final events = <String>[], rows = <Object>[];
      actor.listen((event) {
        if (event.kind != 'update') events.add('${event.kind}.${event.id}');
      });
      actor.step(.2);
      void move(String target, double delta) {
        final before = actor.pose.translations[1];
        actor.trigger(target);
        actor.step(delta);
        final trace = actor.inspect();
        expect(
          trace['nodes']['body']['state'],
          target == 'ground' ? 'aim' : target,
        );
        if (delta < .00001) {
          expect(actor.pose.translations[1], closeTo(before, 1e-5));
        }
        rows.add({
          'target': target,
          'before': before,
          'after': actor.pose.translations[1],
          'samples': trace['samples'],
        });
      }

      move('run', .35);
      move('stop', 1e-7);
      actor.step(.03);
      move('hit', 1e-7);
      actor.step(.04);
      move('recovery', 1e-7);
      actor.step(.2);
      move('low', .15);
      move('aim', .15);
      move('fall', 1e-7);
      actor.step(.18);
      move('ground', .12);
      expect(events, isNot(contains('point.ghost')));
      expect(events.where((e) => e == 'exit.run'), hasLength(1));
      expect(events.sublist(events.indexOf('exit.aim')), [
        'exit.aim',
        'exit.crouch',
        'exit.ground',
        'enter.fall',
        'exit.fall',
        'enter.ground',
        'enter.crouch',
        'enter.aim',
      ]);
      actor.teleport();
      expect(actor.checkpoint()['runtime']['states']['body']['last'], isNull);
      record('023-history', {'moves': rows, 'events': events});
    },
  );

  test(
    '025/026 adjacent weights reproduce affine input on two irregular mesh paths',
    () {
      final plan = graph(
        [
          Clip('a', 'a'),
          Clip('b', 'b'),
          BlendSpace1D('line', 'x', {'a': 0, 'b': 1}),
        ],
        inputs: [number('x')],
      );
      final actor = plan.createInstance();
      final probes = <Object>[];
      for (int tick = 1; tick <= 99; tick++) {
        final x = 1 - tick / 100;
        actor.set('x', x);
        actor.step(.005);
        final trace = actor.inspect();
        expect(trace['nodes']['line']['weights']['b'], closeTo(x, 1e-10));
        for (final k in ['a', 'b']) {
          expect(trace['nodes'][k]['clock'], closeTo(tick * .005, 1e-9));
        }
      }
      final points = <String, List<double>>{
        'a': [0, 0],
        'b': [2, 0],
        'c': [2, 2],
        'd': [0, 2],
        'mid': [.75, 1.15],
      };
      final mesh = BlendMesh(points), cursor = [0];
      for (final entry in points.entries) {
        expect(mesh.weights(entry.value[0], entry.value[1]), {entry.key: 1});
      }
      for (final y in [.65, 1.25]) {
        for (int tick = 0; tick <= 200; tick++) {
          final x = tick * .01;
          final w = mesh.weights(x, y, cursor: cursor);
          expect(w.length, lessThanOrEqualTo(3));
          expect(w.values.every((v) => v >= 0 && v.isFinite), isTrue);
          expect(w.values.reduce((a, b) => a + b), closeTo(1, 1e-9));
          double reconstruct(int axis) =>
              w.entries.fold(0.0, (s, e) => s + points[e.key]![axis] * e.value);
          expect(reconstruct(0), closeTo(x, 1e-9));
          expect(reconstruct(1), closeTo(y, 1e-9));
          if (tick % 10 == 0) probes.add([x, y, w]);
        }
      }
      expect(mesh.weights(3, 1), {'b': .5, 'c': .5});
      record('026-crossings', probes);
    },
  );

  test('027 asymmetric source frames stay aligned after mid-cycle restart', () {
    final actor = graph(
      [
        Clip('one', 'one', sync: 'gait', phase: .25, stride: 1.77),
        Clip('two', 'two', sync: 'gait', stride: 2.79),
        Blend('mix', {'one': 1, 'two': 1}),
      ],
      groups: [
        SyncGroup('gait', markers: ['left', 'right'], distance: true),
      ],
      clips: [steps('one', 0), steps('two', .5)],
    ).createInstance();
    for (int pass = 0; pass < 2; pass++) {
      actor.reset();
      actor.step(.01, distance: 0);
      expect(actor.events, isEmpty);
      final events = <String>[];
      for (int k = 1; k <= 100; k++) {
        actor.step(.01, distance: 2.28 / 100);
        final data = actor.inspect()['nodes'];
        final diff = (data['two']['phase'] - data['one']['phase']) as double;
        expect(diff.abs(), closeTo(.5, 1e-8));
        for (final e in actor.events) {
          events.add('$k ${e.id}');
        }
      }
      expect(events, ['25 right', '75 left']);
    }
  });

  test(
    '030 split endpoints share authority across checkpoint and repeat presentation',
    () {
      final plan = graph([
        for (final id in ['head', 'tail'])
          Clip(
            id,
            'a',
            events: [
              {
                'id': 'loop',
                'time': id == 'head' ? 0.0 : 1.0,
                'authority': 'foot',
              },
            ],
          ),
        Blend('mix', {'head': 1, 'tail': 1}),
      ]);
      final first = plan.createInstance()..step(.8);
      final second = plan.createInstance()..restore(first.checkpoint());
      for (final player in [first, second]) {
        player.step(.2);
        expect(player.events.map((e) => e.id), ['loop']);
        player.pause();
        player.apply();
        player.resume();
        player.step(.05);
        expect(player.events, isEmpty);
      }
    },
  );

  test(
    '033 a section jump integrates only the new interval of a real trajectory',
    () {
      final moving = MotionClip(
        id: 'forward',
        duration: 1,
        skeletonFingerprint: rig.fingerprint,
        tracks: a.tracks,
        rootTrack: RootMotionTrack(
          jointIndex: 0,
          times: Float64List.fromList([0, 1]),
          translations: Float64List.fromList([0, 0, 0, 2, 0, 0]),
          rotations: Float64List.fromList([0, 0, 0, 1, 0, 0, 0, 1]),
        ),
      );
      final actor = AnimationGraph(
        id: 'jump',
        output: 's',
        nodes: [Clip('base', 'b'), AnimationSlot('s', 'base', root: true)],
        actions: [
          Montage(
            'use',
            's',
            entry: 'first',
            tracks: {'main': 'forward'},
            blendIn: 0,
            sections: {
              'first': {
                'track': 'main',
                'end': .4,
                'events': [
                  {'id': 'skip', 'time': .3},
                ],
              },
              'last': {'track': 'main', 'start': .8},
            },
          ),
        ],
      ).compile(skeleton: rig, clips: [b, moving]).createInstance();
      final h = actor.playMontage('use');
      actor.step(.05);
      h.jumpTo('last');
      actor.step(.05);
      expect(actor.events.map((e) => e.id), isNot(contains('skip')));
      expect(actor.lastMotion.x, closeTo(.1, 1e-9));
    },
  );
  test(
    '031/032 feathered partial chains, scale ratios and ordered rotations',
    () {
      final c = sqrt(.5);
      final target = SkeletonDefinition.build(
        joints: [
          for (final name in ['Root', 'Spine', 'Arm', 'Hand', 'Head'])
            SkeletonJointInput(
              id: name,
              name: name,
              path: const {
                'Root': 'Root',
                'Spine': 'Root/Spine',
                'Arm': 'Root/Spine/Arm',
                'Hand': 'Root/Spine/Arm/Hand',
                'Head': 'Root/Spine/Head',
              }[name]!,
              parentId: const {
                'Spine': 'Root',
                'Arm': 'Spine',
                'Hand': 'Arm',
                'Head': 'Spine',
              }[name],
              restTranslation: [0, 1, 0],
              restRotation: name == 'Root' ? [0, 0, c, c] : [0, 0, 0, 1],
              restScale: name == 'Arm' ? [2, 3, 4] : [1, 1, 1],
            ),
        ],
      );
      MotionTrack key(String name, MotionChannel channel, List<double> value) =>
          MotionTrack(
            jointIndex: target.indexOfId(name)!,
            channel: channel,
            interpolation: MotionInterpolation.constant,
            times: Float64List.fromList([0]),
            values: Float64List.fromList(value),
          );
      MotionClip take(String name, List<MotionTrack> tracks) => MotionClip(
        id: name,
        duration: 1,
        skeletonFingerprint: target.fingerprint,
        tracks: tracks
          ..sort(
            (a, b) => a.jointIndex == b.jointIndex
                ? a.channel.index.compareTo(b.channel.index)
                : a.jointIndex.compareTo(b.jointIndex),
          ),
      );
      final clips = [
        take('under', [
          key('Root', MotionChannel.translation, [0, 2, 0]),
        ]),
        for (final sign in [1.0, -1.0])
          take(sign > 0 ? 'x' : 'negative', [
            key('Arm', MotionChannel.rotation, [c * sign, 0, 0, c * sign]),
            key('Arm', MotionChannel.scale, [4, 1.5, 8]),
          ]),
        take('y', [
          key('Arm', MotionChannel.rotation, [0, c, 0, c]),
        ]),
        take('reach', [
          for (final id in ['Spine', 'Arm', 'Hand', 'Head'])
            key(id, MotionChannel.translation, [0, 3, 0]),
        ]),
        take('bend', [
          for (final id in ['Arm', 'Hand'])
            key(id, MotionChannel.translation, [0, 5, 0]),
        ]),
      ];
      AnimationInstance setup(List<PoseLayer> layers) => AnimationGraph(
        id: 'test',
        masks: {
          'upper': {'subtree': 'Spine', 'feather': 1, 'depth': 2},
          'chain': {'subtree': 'Arm', 'feather': 1, 'depth': 0},
          'face': {
            'weights': {'Head': 1},
          },
        },
        nodes: [
          Clip('under', 'under'),
          for (final layer in layers)
            Clip(layer.data['input'], layer.data['input']),
          LayeredBlend('mix', 'under', layers),
        ],
        output: 'mix',
      ).compile(skeleton: target, clips: clips).createInstance()..step(.1);
      final report = <Object>[];
      for (final flip in ['x', 'negative']) {
        final actor = setup([AdditiveLayer(flip), AdditiveLayer('y')]);
        final arm = target.indexOfId('Arm')!;
        final q = actor.pose.rotations.sublist(4 * arm, 4 * arm + 4);
        final scale = actor.pose.scales.sublist(3 * arm, 3 * arm + 3);
        expect(scale, [4, 1.5, 8]);
        // qY * qX = (1,1,-1,1) / 2. A rotated ancestor is preserved.
        for (int j = 0; j < 4; j++) {
          expect(q[j], closeTo(j == 2 ? -.5 : .5, 1e-8));
        }
        expect(actor.pose.rotations[2], closeTo(c, 1e-8));
        report.add({'rotation': q, 'scale': scale});
      }
      for (final reverse in [true, false]) {
        final layers = [
          PoseLayer('reach', mask: 'upper'),
          PoseLayer('bend', mask: 'chain'),
        ];
        final instance = setup(reverse ? layers.reversed.toList() : layers);
        double height(String id) =>
            instance.pose.translations[3 * target.indexOfId(id)! + 1];
        expect(height('Spine'), 2);
        expect(height('Arm'), reverse ? 3 : 4);
        expect(height('Hand'), 3);
        expect(height('Root'), 2);
        report.add(instance.inspect()['contributions']);
      }
      final head = setup([PoseLayer('reach', mask: 'face')]);
      for (final joint in target.joints) {
        expect(
          head.pose.translations[3 * joint.index + 1],
          joint.id == 'Head'
              ? 3
              : joint.id == 'Root'
              ? 2
              : 1,
        );
      }
      expect(
        () => BoneMask.resolve(target, {
          'fingerprint': rig.fingerprint,
          'subtree': 'Root',
        }),
        invalid,
      );
      record('031-032-layers', report);
    },
  );
}
