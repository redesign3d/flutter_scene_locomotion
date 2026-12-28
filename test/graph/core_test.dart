import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

import '../api/support.dart' show RecordingBinding;
import '../library/library_test_support.dart';

final rig = buildLibrarySkeleton();
final a = buildLibraryClip(rig, 'a'),
    b = buildLibraryClip(rig, 'b', targetY: 3);
final invalid = throwsA(isA<SceneLocomotionException>());
void record(String id, Object data) {
  final dir = Directory('build/graph-evidence')..createSync(recursive: true);
  File('${dir.path}/$id.json').writeAsStringSync(jsonEncode(data));
}

Parameter number(String k, [double v = 0]) =>
    Parameter(k, ParameterKind.scalar, v, min: -100, max: 100);
CompiledGraph graph(
  List<PoseNode> nodes, {
  List<Parameter> inputs = const [],
  List<MotionClip>? clips,
  GraphRegistry registry = const GraphRegistry(),
  List<SyncGroup> groups = const [],
}) => AnimationGraph(
  id: 'test',
  inputs: inputs,
  groups: groups,
  nodes: nodes,
  output: nodes.last.id,
).compile(skeleton: rig, clips: clips ?? [a, b], registry: registry);

class Tail extends PoseExtension {
  double time = 0;
  @override
  void update(double dt, ParameterSnapshot inputs) {
    time += dt;
  }

  @override
  void evaluate(List<PoseView> sources, PoseBuffer output) {
    final read = sources.single.translations;
    expect(() => read[0] = 42, throwsUnsupportedError);
    output.setTranslation(0, time, read[1], 0);
  }

  @override
  Map<String, dynamic> save() => {'time': time};
  @override
  void restore(Map<String, dynamic> state) {
    time = state['time'];
  }
}

MotionClip steps(String id, double shift, {double support = .58}) {
  return MotionClip(
    id: id,
    duration: 1,
    skeletonFingerprint: rig.fingerprint,
    tracks: a.tracks,
    markers: [
      for (final t in [0.0, .5])
        MotionMarker(
          id: (t + shift) % 1 == 0 ? 'left' : 'right',
          time: t,
          bone: 'root',
        ),
    ],
    contactWindows: [
      for (final k in ['left', 'right'])
        ContactWindow(
          id: k,
          side: k,
          startTime: ((k == 'left' ? 0 : .5) + shift) % 1,
          endTime: ((k == 'left' ? 0 : .5) + shift) % 1 + support,
          loaded: true,
        ),
    ],
  );
}

void main() {
  test(
    '017 frozen typed values, explicit expiry, held request and losing guard',
    () {
      final g = graph(
        [
          Clip('one', 'a'),
          Clip('two', 'b'),
          StateMachine(
            'fsm',
            'a',
            {'a': 'one', 'b': 'two'},
            [
              Transition('low', 'a', 'b', when: {'trigger': 'jump'}),
              Transition('high', 'a', 'b', priority: 3, when: {'rise': 'go'}),
              Transition(
                'back',
                'b',
                'a',
                when: {'trigger': 'jump'},
                minTime: .02,
              ),
            ],
          ),
        ],
        inputs: [
          Parameter('jump', ParameterKind.trigger, false, lifetime: .04),
          Parameter('go', ParameterKind.boolean, false),
          number('v'),
          Parameter('style', ParameterKind.choice, 'a', choices: ['a', 'b']),
          Parameter('n', ParameterKind.integer, 0, min: 0, max: 4, clamp: true),
          Parameter('vec', ParameterKind.vector, [0, 0, 0], min: -1, max: 1),
        ],
      );
      final i = g.createInstance();
      final v = g.handle<double>('v');
      expect(() => i.set('v', double.nan), invalid);
      expect(() => i.set('style', 'x'), invalid);
      expect(() => i.set('go', 1), invalid);
      expect(() => g.handle<double>('go'), invalid);
      expect(() => i.set('absent', 0), invalid);
      i.set('jump', true);
      i.set('go', true);
      i.set('n', 9);
      i.listen((e) {
        i.write(v, 1);
        expect(i.parameters.read(v), i.stepCount == 1 ? 0 : 1);
      });
      i.step(.01);
      expect(i.parameters['n'], 4);
      expect(i.inspect()['nodes']['fsm']['winner'], 'high');
      i.pause();
      i.step(.5);
      i.resume();
      i.step(.01);
      i.step(.01);
      expect(i.inspect()['nodes']['fsm']['winner'], 'back');
      i.set('jump', true);
      i.step(.1);
      expect(i.parameters['jump'], false);
      record('017', {'schema': g.graph.toJson(), 'snapshot': i.checkpoint()});
    },
  );

  test(
    '018 cached diamond, two clocks, versioned extension and cycle path',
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
      final nodes = [
        Clip('a', 'a'),
        Clip('b', 'a', rate: 2),
        Blend('c', {'a': 1, 'b': 1}),
        Blend('d', {'a': 1, 'c': 1}),
        PoseNode('out', 'tail@1', {
          'inputs': ['d'],
        }),
      ];
      final g = graph(nodes, registry: registry);
      final i = g.createInstance()..step(.2);
      expect(i.inspect()['samples'], {'a': 1, 'b': 1});
      expect(i.pose.translations[1], closeTo(.25, 1e-10));
      expect(g.describe()['buffers'], lessThan(nodes.length));
      expect(() => graph(nodes), invalid);
      expect(
        () => graph([
          PoseNode('X', 'subgraph', {'base': 'Y'}),
          PoseNode('Y', 'subgraph', {'base': 'X'}),
        ]),
        throwsA(predicate((e) => e.toString().contains('Y -> X -> Y'))),
      );
      expect(() => graph([Clip('a', 'missing')]), invalid);
      record('018', {'compiled': g.describe(), 'trace': i.inspect()});
    },
  );

  test(
    '019 60 seconds, hitch, four presentation clocks and single root resolution',
    () {
      final take = steps('step', 0);
      final g = graph(
        [Clip('c', 'step', rate: 'v')],
        inputs: [number('v', 1)],
        clips: [take],
      );
      final traces = <List<String>>[];
      for (final hz in [30, 60, 120, 0]) {
        final i = g.createInstance(binding: RecordingBinding(rig));
        final log = <String>[];
        i.listen((e) => log.add('${e.tick} ${e.id}'));
        int n = 0, proposals = 0;
        double remaining = 60;
        while (remaining > 1e-10) {
          final dt = min(
            remaining,
            n == 12
                ? 0.25
                : hz == 0
                ? [.013, .01, .025, .005][n % 4]
                : 1 / hz,
          );
          i.update(
            dt,
            present: n % 5 != 0,
            beforeStep: (tick) => i.set('v', tick < 3600 ? 1 : 2),
            collide: (p) {
              proposals++;
              return p;
            },
          );
          if (n % 7 == 0) i.apply();
          remaining -= dt;
          n++;
        }
        i.update(0);
        expect(i.stepCount, 7200);
        expect(proposals, 7200);
        expect(log.length, 180);
        traces.add(log);
        expect(log, traces.first);
        final token = i.propose(.01)!;
        expect(() => i.step(.01), throwsStateError);
        i.resolve(token);
        expect(() => i.resolve(token), throwsStateError);
        i.teleport();
        expect(i.contacts, isEmpty);
        expect(i.stepCount, 0);
        i.dispose();
      }
      record('019', traces);
    },
  );

  test(
    '020/022 canonical data, priority, precise exit and 240-step restore',
    () {
      final g = graph(
        [
          Clip('closed', 'a'),
          Clip('opening', 'b', mode: 'hold'),
          Clip('opened', 'a'),
          Clip('closing', 'b', rate: -1, phase: 1, mode: 'hold'),
          StateMachine(
            'gate',
            'closed',
            {
              'closed': 'closed',
              'opening': 'opening',
              'open': 'opened',
              'closing': 'closing',
            },
            [
              Transition(
                'start',
                'closed',
                'opening',
                when: {
                  'eq': ['open', true],
                },
                fade: .4,
              ),
              Transition('done', 'opening', 'open', exit: .8),
              Transition(
                'close',
                'open',
                'closing',
                when: {
                  'eq': ['open', false],
                },
              ),
              Transition('shut', 'closing', 'closed', minTime: .8),
            ],
          ),
        ],
        inputs: [Parameter('open', ParameterKind.boolean, false)],
      );
      final encoded = g.graph.encode();
      final read = AnimationGraph.fromJson(jsonDecode(encoded));
      expect(read.encode(), encoded);
      final i = g.createInstance(id: 'gate')
        ..step(.05)
        ..set('open', true)
        ..step(.2);
      final j = read
          .compile(skeleton: rig, clips: [a, b])
          .createInstance(id: 'gate');
      final checkpoint = jsonDecode(jsonEncode(i.checkpoint()));
      j.restore(checkpoint);
      final log = <Object>[];
      for (int tick = 0; tick < 240; tick++) {
        if (tick == 121) {
          i.set('open', false);
          j.set('open', false);
        }
        i.step(.01);
        j.step(.01);
        expect(j.pose.translations, i.pose.translations);
        expect(
          j.events.map((e) => e.toJson()),
          i.events.map((e) => e.toJson()),
        );
        if (i.events.any((e) => e.kind == 'enter')) {
          log.add(i.events.map((e) => e.toJson()).toList());
        }
      }
      expect(i.inspect()['nodes']['gate']['state'], 'closed');
      final old = i.checkpoint();
      expect(() => i.restore({...old, 'rig': 'foreign'}), invalid);
      expect(i.checkpoint(), old);
      expect(
        () => AnimationGraph.fromJson({...read.toJson(), 'version': 99}),
        invalid,
      );
      i.replaceGraph(g);
      expect(i.pose.translations, j.pose.translations);
      final k = g.createInstance()
        ..set('open', true)
        ..step(1.05);
      expect(k.inspect()['nodes']['gate']['time'], closeTo(.25, 1e-8));
      expect(
        () => graph([
          Clip('a', 'a'),
          StateMachine(
            'm',
            'a',
            {'a': 'a'},
            [
              Transition(
                'g',
                'a',
                'a',
                when: (ParameterSnapshot s) => false,
                self: true,
              ),
            ],
          ),
        ]).graph.encode(),
        invalid,
      );
      record('020-022', {
        'graph': read.toJson(),
        'checkpoint': checkpoint,
        'log': log,
      });
    },
  );

  test(
    '021 zero weights and sparse channels, selector interruption, one-shot',
    () {
      final sparse = MotionClip(
        id: 'spine',
        skeletonFingerprint: rig.fingerprint,
        duration: 1,
        tracks: [
          MotionTrack(
            jointIndex: 1,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: Float64List.fromList([0, 1]),
            values: Float64List.fromList([0, 1, 0, 0, 3, 0]),
          ),
        ],
      );
      final rows = <Object>[];
      for (final t in [0.0, .25, .5, 1.0]) {
        final i = graph(
          [
            Clip('a', 'a'),
            Clip('b', 'b'),
            Clip('s', 'spine'),
            Blend('mix', {'a': 2 * (1 - t), 'b': 2 * t, 's': .1}),
          ],
          clips: [a, b, sparse],
        ).createInstance()..step(.5);
        expect(i.pose.translations[1], closeTo(.5 + t, 1e-9));
        expect(i.pose.translations[4], 2);
        rows.add(i.inspect());
      }
      final j = graph([
        Clip('a', 'a'),
        Blend('z', {'a': 0}),
      ]).createInstance()..step(.5);
      expect(j.inspect()['samples'], isEmpty);
      final k = graph(
        [
          Clip('a', 'a'),
          Clip('b', 'b', mode: 'once'),
          BlendByBool('s', 'go', 'a', 'b', fade: .4),
        ],
        inputs: [Parameter('go', ParameterKind.boolean, false)],
      ).createInstance();
      int completed = 0;
      k.listen((e) {
        if (e.kind == 'complete') completed++;
      });
      k.step(.2);
      k.set('go', true);
      k.step(.2);
      k.set('go', false);
      k.step(.1);
      k.set('go', true);
      k.step(1);
      k.step(1);
      expect(completed, 1);
      record('021', rows);
    },
  );

  test(
    '023 nested history, rapid interruption, 024 inertial decay endpoint and derivative',
    () {
      final g = graph(
        [
          Clip('a', 'a'),
          Clip('b', 'b'),
          Clip('c', 'a'),
          StateMachine(
            'fsm',
            'ground',
            {'walk': 'a', 'run': 'b', 'fall': 'c'},
            [
              Transition('go', 'walk', 'run', when: {'trigger': 'go'}, fade: 1),
              Transition(
                'drop',
                'ground',
                'fall',
                when: {'trigger': 'drop'},
                priority: 5,
                force: true,
                inertia: const InertialBlend(.2),
              ),
              Transition(
                'back',
                'fall',
                'ground',
                when: {'trigger': 'back'},
                fade: .1,
              ),
            ],
            parents: {'walk': 'ground', 'run': 'ground'},
            initial: {'ground': 'walk'},
            history: {'ground': 'deep'},
          ),
        ],
        inputs: [
          for (final k in ['go', 'drop', 'back'])
            Parameter(k, ParameterKind.trigger, false),
        ],
      );
      final i = g.createInstance()
        ..step(.2)
        ..trigger('go')
        ..step(.35);
      final y = i.pose.translations[1];
      i.trigger('drop');
      i.step(1e-6);
      expect(i.pose.translations[1], closeTo(y, 1e-5));
      // Destination at entry and t+dt are needed for velocity. Neither
      // interrupted source is sampled, including on the capture tick.
      expect(i.inspect()['samples'], {'inertial/fsm': 1, 'c': 1});
      i.step(.01);
      expect(i.inspect()['samples'], {'c': 1});
      i.trigger('back');
      i.step(.1);
      expect(i.inspect()['nodes']['fsm']['state'], 'run');
      final before = PoseBuffer(rig)..setTranslation(0, -.01, 0, 0);
      final start = PoseBuffer(rig)..setTranslation(0, 0, 0, 0);
      final decay = InertialDecay(start, before, .01, .5);
      final out = PoseBuffer(rig);
      final rows = <List<double>>[];
      for (final t in [0.0, .000001, .1, .25, .49, .499999, .5]) {
        out.setTranslation(0, 1, 0, 0);
        decay.apply(out, t);
        rows.add([t, out.translations[0]]);
      }
      expect(rows[1][1] * 1e6, closeTo(1, .01));
      expect((1 - rows[5][1]) * 1e6, closeTo(0, .01));
      expect(rows.last.last, 1);
      record('023-024', {'trace': i.inspect(), 'decay': rows});
    },
  );

  test('025 sweep 026 geometry, seam and degenerate cases', () {
    final nodes = [
      for (int j = 0; j < 5; j++) Clip('k$j', 'a'),
      BlendSpace1D('line', 'x', {
        'k0': 0,
        'k1': 1.5,
        'k2': 3,
        'k3': 5,
        'k4': 8,
      }),
    ];
    final i = graph(nodes, inputs: [number('x')]).createInstance();
    final csv = StringBuffer('x,players,weights\n');
    for (int k = 36; k >= -1; k--) {
      i.set('x', k * .25);
      i.step(.01);
      final m = i.inspect(), w = m['nodes']['line']['weights'];
      if (k == 9) expect(w, {'k1': .5, 'k2': .5});
      expect(m['samples'].length, lessThanOrEqualTo(2));
      csv.writeln(
        '${k * .25},${m["samples"].length},"${jsonEncode(w).replaceAll('"', '""')}"',
      );
    }
    Directory('build/graph-evidence').createSync(recursive: true);
    File('build/graph-evidence/025.csv').writeAsStringSync(csv.toString());
    final mesh = BlendMesh({
      'a': [0, 0],
      'b': [2, 0],
      'c': [0, 2],
    });
    expect(mesh.weights(1, 1), {'b': .5, 'c': .5});
    expect(mesh.weights(2, 2), {'b': .5, 'c': .5});
    for (final w in mesh.weights(2 / 3, 2 / 3).values) {
      expect(w, closeTo(1 / 3, 1e-9));
    }
    expect(
      BlendMesh({
        'a': [0, 0],
        'b': [1, 1],
        'c': [2, 2],
      }).weights(.5, .5),
      {'a': .5, 'b': .5},
    );
    final circle = BlendMesh({
      'idle': [0, 0],
      for (int j = 0; j < 8; j++) 'd$j': [2, j * pi / 4],
      'extra': [1.4, .33],
    }, heading: true);
    final sweep = [
      for (int j = -180; j <= 180; j++) circle.weights(2, j * pi / 180),
    ];
    for (final m in sweep) {
      expect(m.length, lessThanOrEqualTo(3));
      expect(m.values.reduce((a, b) => a + b), closeTo(1, 1e-8));
    }
    expect(circle.weights(1.4, .33), {'extra': 1});
    expect(sweep.first, sweep.last);
    expect(circle.weights(2, 179.9 * pi / 180)['d4'], greaterThan(.99));
    expect(circle.weights(2, -179.9 * pi / 180)['d4'], greaterThan(.99));
    record('026', {
      'mesh': circle.triangles.map((t) => [t.$1, t.$2, t.$3]).toList(),
      'sweep': sweep,
    });
  });

  test('027 marker alignment, hysteresis, blocked motion, 100 cycles', () {
    final i = graph(
      [
        Clip('a', 'walk', sync: 'feet', stride: 1.77),
        Clip('b', 'run', sync: 'feet', stride: 2.79),
        BlendSpace1D('g', 'x', {'a': 0, 'b': 1}),
      ],
      inputs: [number('x')],
      groups: [
        SyncGroup('feet', markers: ['left', 'right'], distance: true),
      ],
      clips: [steps('walk', 0), steps('run', .5, support: .34)],
    ).createInstance();
    final markers = <String>[], rows = <Object>[];
    i.listen((e) {
      if (e.kind == 'point') markers.add(e.id);
    });
    i.step(.1, collide: (_) => const RootMotionDelta());
    expect(i.inspect()['groups']['feet']['phase'], 0);
    for (int j = 0; j < 10000; j++) {
      final x = .5 - .5 * cos(j * pi / 500);
      i.set('x', x);
      i.step(.01, distance: (1.77 * (1 - x) + 2.79 * x) / 100);
      if (j % 25 == 0) {
        rows.add({
          'tick': j,
          'group': i.inspect()['groups']['feet'],
          'support': i.contacts,
        });
      }
    }
    expect(markers, [
      for (int j = 0; j < 100; j++) ...['right', 'left'],
    ]);
    record('027', {'markers': markers, 'samples': rows});
  });

  test(
    '007/019/029 actual 5 and 500-entry libraries, deferred publication, pressure and rebind',
    () async {
      final log = <Object>[];
      for (final size in [5, 500]) {
        final f = LibraryFixture.build(ids: List.generate(size, (j) => 'c$j'));
        final lib = await MotionLibrary.open(
          skeleton: f.skeleton,
          source: MemoryMotionByteSource(f.files),
          manifestPath: f.manifestPath,
          options: MotionLibraryOptions(
            deferPublication: true,
            maxResidentBytes: f.clips.first.bytes.length * 4,
          ),
        );
        final g = AnimationGraph(
          id: 'consumer',
          nodes: [
            for (int j = 0; j < 4; j++) Clip('n$j', 'c$j'),
            Blend('mix', {'n0': 1, 'n1': 1, 'n2': 1}),
            BlendByBool('active', 'go', 'mix', 'n3'),
          ],
          output: 'active',
          inputs: [Parameter('go', ParameterKind.boolean, false)],
        ).compile(skeleton: f.skeleton, library: lib);
        final i = g.createInstance(binding: RecordingBinding(f.skeleton));
        for (int j = 0; j < 8 && i.stepCount == 0; j++) {
          i.step(.2);
          await Future<void>.delayed(Duration.zero);
        }
        expect(i.stepCount, 1);
        expect(lib.stats.reads, 3);
        expect(lib.stats.pinnedClipCount, 3);
        final other = g.createInstance()..step(.4);
        expect(i.inspect()['samples'], {'n0': 1, 'n1': 1, 'n2': 1});
        expect(other.pose.translations[1], closeTo(.4, 1e-8));
        i.set('go', true);
        i.step(.1);
        expect(i.stepCount, 1);
        expect(i.pose.translations[1], closeTo(.2, 1e-8));
        i.set('go', false);
        await Future<void>.delayed(Duration.zero);
        i.step(.1);
        expect(i.inspect()['samples'], {'n0': 1, 'n1': 1, 'n2': 1});
        i.detach();
        i.bind(RecordingBinding(f.skeleton));
        expect(i.commit(), true);
        log.add({
          'count': size,
          'reads': lib.stats.reads,
          'trace': i.inspect(),
        });
        i.dispose();
        other.dispose();
        await Future<void>.delayed(Duration.zero);
        expect(lib.stats.pinnedClipCount, 0);
        lib.dispose();
      }
      record('029', log);
    },
  );
}
