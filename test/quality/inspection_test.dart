import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import '../graph/actions_test.dart' show slots;
import '../library/library_test_support.dart';

GraphData roundTrip(AnimationDebugger debug, {bool corrections = false}) =>
    jsonDecode(jsonEncode(debug.exportJson(includeCorrections: corrections)));

void save(String file, GraphData data) {
  Directory('build/quality').createSync(recursive: true);
  File('build/quality/$file.json').writeAsStringSync(jsonEncode(data));
}

CompiledGraph makePlan() {
  final rig = buildLibrarySkeleton();
  return AnimationGraph(
    id: 'inspect',
    inputs: [
      Parameter('value', ParameterKind.scalar, 0.0, min: 0, max: 1),
      Parameter('go', ParameterKind.boolean, false),
      Parameter('stop', ParameterKind.trigger, false),
    ],
    nodes: [
      Clip('base', 'base'),
      Clip('move', 'move'),
      BlendSpace1D('blend', 'value', {'base': 0, 'move': 1}),
      StateMachine(
        'machine',
        'idle',
        {'idle': 'base', 'moving': 'blend', 'stop': 'move'},
        [
          Transition(
            'interrupt',
            'moving',
            'stop',
            when: {'trigger': 'stop'},
            priority: 4,
            fade: .1,
          ),
          Transition(
            'start',
            'idle',
            'moving',
            when: {
              'eq': ['go', true],
            },
            fade: .5,
          ),
          Transition(
            'other',
            'idle',
            'stop',
            when: {'trigger': 'stop'},
            priority: 3,
          ),
        ],
      ),
    ],
    output: 'machine',
  ).compile(
    skeleton: rig,
    clips: [
      buildLibraryClip(rig, 'base'),
      buildLibraryClip(rig, 'move', targetY: 3),
    ],
  );
}

void main() {
  test(
    '050 interrupted graph, immutable ring, deterministic replay and first difference',
    () {
      final graph = makePlan();
      final live = graph.createInstance(id: 'actor'),
          control = graph.createInstance(id: 'actor');
      final d = AnimationDebugger(live, capacity: 4, seed: 123);
      final calls = <String>[];
      live.listen((e) => calls.add(e.id));
      GraphData? first;
      for (int tick = 0; tick < 4; tick++) {
        for (final a in [live, control]) {
          a.set('value', tick * .2);
          if (tick == 1) a.set('go', true);
          if (tick == 2) a.trigger('stop');
          a.step(.03);
        }
        expect(live.checkpoint(), equals(control.checkpoint()));
        if (tick == 0) first = live.checkpoint();
      }
      expect(d[1].data['samplesByIndex']['blend'], [0, 1]);
      expect(d[1].data['weights']['base'], greaterThan(0));
      expect(d[0].data['guards'].first['outcome'], 'false');
      expect(
        (d[2].data['guards'] as List).any((g) => g['interrupted'] == 'start'),
        isTrue,
      );
      expect(() => d[0].data['inputs']['go'] = true, throwsUnsupportedError);
      expect(() => d[0].heat[0] = 0, throwsUnsupportedError);
      final eventsBefore = calls.length;
      final p = PoseBuffer(graph.skeleton);
      d[1].copyPose(p);
      final original = p.translations[1];
      p.setTranslation(0, 0, 9, 0);
      d[1].copyPose(p);
      expect(p.translations[1], original);
      expect(calls, hasLength(eventsBefore));
      final json = roundTrip(d);
      save('interruption', json);
      final trace = AnimationTrace.fromJson(json);
      expect(trace.find(transition: 'start'), 1);
      expect(trace.find(event: 'stop'), 2);
      expect(trace.find(step: 4), 3);
      expect(trace.seed, 123);
      expect(trace.verify(graph), isNull);
      json['steps'][1]['schedule']['writes']['value'] = .8;
      final diff = AnimationTrace.fromJson(json).verify(graph);
      expect(diff?.step, 2);
      expect(diff?.field, 'inputs.value');
      expect(trace.verify(graph), isNull);
      expect(calls, hasLength(eventsBefore));
      // A new step can legitimately finish the interrupted transition.
      // Compare only newly emitted IDs with the same step without a recorder.
      control.step(.03);
      live.step(.03);
      expect(calls.skip(eventsBefore), control.events.map((e) => e.id));
      expect(live.checkpoint(), equals(control.checkpoint()));
      expect(d[0].step, 2);
      expect(() => d[4], throwsRangeError);
      final rolled = AnimationTrace.fromJson(roundTrip(d));
      expect(
        () => rolled.verify(graph),
        throwsA(isA<SceneLocomotionException>()),
      );
      expect(rolled.verify(graph, checkpoint: first), isNull);
      json['assets'] = 'changed';
      expect(
        () => AnimationTrace.fromJson(json).verify(graph),
        throwsA(isA<SceneLocomotionException>()),
      );
      live.reset();
      expect(d.length, 0);
      d.dispose();
      live.step(.1);
      expect(d.length, 0);
      live.dispose();
      control.dispose();
    },
  );

  test(
    '050 slot arbitration, recorded actor correction, redaction, nondestructive playback',
    () {
      final actor = slots();
      final d = AnimationDebugger(actor);
      final high = actor.playMontage('hit', priority: 10, interruptible: false);
      actor.step(.1);
      actor.playMontage('wave', priority: 1);
      final result = TwoBoneIK.geometry(
        V3.zero,
        const V3(1, 0, 0),
        const V3(2, 0, 0),
        const V3(5, 0, 0),
        pole: V3.up,
      );
      d.solver('overreach', (
        error: (result.end - const V3(5, 0, 0)).length,
        limited: result.limited,
        iterations: 1,
      ));
      d.host('private', '/private/fixture/animation.fbx');
      actor.step(
        .1,
        collide: (_) => const RootMotionDelta(x: .01),
        correct: (pose) {
          pose.setTranslation(0, .01, 2, 3);
          actor.placeActor(const Placement(V3(4, 5, 6)));
        },
      );
      high.pause();
      actor.step(.1);
      high.resume();
      actor.step(.1);
      high.cancel();
      actor.step(.1);
      final source = PoseBuffer(actor.graph.skeleton),
          post = PoseBuffer(actor.graph.skeleton);
      d[1].copyPose(source, source: true);
      d[1].copyPose(post);
      expect(source.translations[1], isNot(2));
      expect(post.translations[1], 2);
      final json = roundTrip(d, corrections: true);
      save('actions', json);
      final trace = AnimationTrace.fromJson(json);
      expect(trace[1]['host']['overreach']['limited'], isTrue);
      expect(trace[1]['host']['overreach']['residual'], 3);
      expect(
        (trace[1]['events'] as List).any((e) => e['kind'] == 'rejected'),
        isTrue,
      );
      expect(trace[1]['host']['private'], '[redacted]');
      expect(trace.verify(actor.graph), isNull);
      final safe = roundTrip(d);
      expect(safe['steps'][1].containsKey('corrections'), isFalse);
      expect(AnimationTrace.fromJson(safe).verify(actor.graph)?.step, 2);
      actor.dispose();
    },
  );

  test(
    '050 delayed asset is reported before publication, replay uses warmed clip',
    () async {
      final f = LibraryFixture.build(ids: ['motion']);
      final source = ControlledByteSource(f.files);
      final library = await MotionLibrary.open(
        skeleton: f.skeleton,
        source: source,
        manifestPath: f.manifestPath,
        options: const MotionLibraryOptions(deferPublication: true),
      );
      final graph = AnimationGraph(
        id: 'stream',
        nodes: [Clip('p', 'motion')],
        output: 'p',
      ).compile(skeleton: f.skeleton, library: library);
      final a = graph.createInstance(), d = AnimationDebugger(a);
      source.hold = true;
      a.step(.03);
      expect(d.length, 0);
      expect(AnimationTrace.fromJson(roundTrip(d)).waitingFor, ['motion']);
      await Future<void>.delayed(Duration.zero);
      source.hold = false;
      source.completePending(source.takePendingAt(0));
      await Future<void>.delayed(Duration.zero);
      a.step(.03);
      final json = roundTrip(d);
      save('pending', json);
      final trace = AnimationTrace.fromJson(json);
      expect(trace[0]['pending'], ['motion']);
      expect(trace.verify(graph), isNull);
      a.dispose();
      library.dispose();
    },
  );
}
