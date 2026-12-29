/// Runnable from the repository with flutter test test/consumer/recipes_test.dart.
/// These consumers need no renderer, engine fork or global character catalog.
library;

import 'dart:math';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

AnimationInstance playOne(
  SkeletonDefinition rig,
  MotionClip take, {
  PoseBinding? binding,
}) {
  final graph = AnimationGraph(
    id: 'single',
    nodes: [Clip('play', take.id)],
    output: 'play',
  );
  return graph
      .compile(skeleton: rig, clips: [take])
      .createInstance(binding: binding);
}

/// A prop can use exactly the same state and trigger machinery as an actor.
/// Application-specific conditions are registered by versioned name so a
/// serialized graph does not need to include executable code.
AnimationInstance gate(
  SkeletonDefinition rig,
  MotionClip closed,
  MotionClip opening,
) {
  final authored = AnimationGraph(
    id: 'gate',
    inputs: [
      Parameter('key', ParameterKind.boolean, false),
      Parameter('distance', ParameterKind.scalar, 5.0, min: 0, max: 100),
    ],
    nodes: [
      Clip('shut', closed.id, mode: 'hold'),
      Clip('swing', opening.id, mode: 'hold'),
      StateMachine(
        'gate',
        'closed',
        {'closed': 'shut', 'open': 'swing'},
        [
          Transition(
            'unlatch',
            'closed',
            'open',
            when: {'predicate': 'nearWithKey@1'},
            fade: .08,
          ),
          Transition(
            'latch',
            'open',
            'closed',
            when: {
              'gt': ['distance', 2.5],
            },
            fade: .12,
          ),
        ],
      ),
    ],
    output: 'gate',
  );
  final registry = GraphRegistry(
    predicates: {
      'nearWithKey@1': (values) =>
          values['key'] == true && (values['distance'] as num) < 2,
    },
  );
  return AnimationGraph.fromJson(authored.toJson())
      .compile(skeleton: rig, clips: [closed, opening], registry: registry)
      .createInstance();
}

/// A procedural tail with no humanoid mapping. This extension owns its clock
/// and authors only the requested rotations. Untouched joints keep their rest pose.
class TailWave extends PoseExtension {
  TailWave(this.chain);
  final List<int> chain;
  double phase = 0;
  @override
  void update(double dt, ParameterSnapshot inputs) {
    phase = (phase + dt * 2 * pi) % (2 * pi);
  }

  @override
  void evaluate(List<PoseView> sources, PoseBuffer output) {
    for (int i = 0; i < chain.length; i++) {
      final j = chain[i];
      output.orient(
        j,
        output.orientation(j) * Rotation.axis(V3.up, .2 * sin(phase - i * .6)),
      );
    }
  }

  @override
  GraphData save() => {'phase': phase};
  @override
  void restore(GraphData state) {
    phase = (state['phase'] as num).toDouble();
  }

  @override
  void reset() {
    phase = 0;
  }
}

AnimationInstance tail(SkeletonDefinition rig, List<String> links) {
  final registry = GraphRegistry(
    nodes: {
      'wave@1': ExtensionFactory(
        inputs: 0,
        fields: {'chain'},
        validate: (config, skeleton) {
          int? last;
          for (final name in config['chain']) {
            final j = skeleton.resolveName(name);
            if (last != null && skeleton[j].parent != last) {
              throw ArgumentError('Expected consecutive links');
            }
            last = j;
          }
          if (last == null) throw ArgumentError('An empty chain cannot bend');
        },
        create: (config, skeleton) => TailWave([
          for (final name in config['chain']) skeleton.resolveName(name),
        ]),
      ),
    },
  );
  return AnimationGraph(
    id: 'tail',
    nodes: [
      PoseNode('out', 'wave@1', {
        'inputs': [],
        'config': {'chain': links},
      }),
    ],
    output: 'out',
  ).compile(skeleton: rig, registry: registry).createInstance();
}

AnimationInstance layeredSearch(
  SkeletonDefinition rig,
  MotionClip idle,
  List<PoseSource> moves,
  MotionClip gesture,
  String upperBody,
) {
  final plan = AnimationGraph(
    id: 'actor',
    masks: {
      'upper': {'subtree': upperBody},
    },
    nodes: [
      Clip('rest', idle.id),
      MotionMatch('search', fallback: 'rest'),
      AnimationSlot('hands', 'search', mask: 'upper'),
    ],
    actions: [
      Montage(
        'use',
        'hands',
        entry: 'use',
        tracks: {'main': gesture.id},
        sections: {
          'use': {'track': 'main'},
        },
      ),
    ],
    output: 'hands',
  );
  return plan
      .compile(
        skeleton: rig,
        clips: [idle, gesture, ...moves.map((m) => m.clip)],
      )
      .createInstance()
    ..attachDatabase('search', PoseDatabase.bake(rig, moves));
}

/// Detach this listener before spawning a replacement actor.
void Function() routeFootsteps(
  AnimationInstance actor,
  void Function(String material, V3 position) play,
) {
  return actor.listen((event) {
    if (event.kind != 'contact') return;
    final xyz = event.payload['point'];
    if (xyz is List) {
      play(
        event.payload['material'] ?? 'default',
        V3.read(List<num>.from(xyz)),
      );
    }
  });
}

/// The same matching graph when candidates arrive asynchronously from a
/// versioned [MotionLibrary] manifest. The fallback remains an authored clip,
/// so a pending first candidate never publishes a rest pose.
AnimationInstance streamedSearch(
  SkeletonDefinition rig,
  MotionClip fallback,
  List<PoseSource> moves,
  MotionLibrary library,
) {
  return streamedDatabaseSearch(
    rig,
    fallback,
    PoseDatabase.bake(rig, moves),
    library,
  );
}

/// Use a decoded database in applications so opening a graph requires only
/// the manifest and the fallback. The selected clips load on demand.
AnimationInstance streamedDatabaseSearch(
  SkeletonDefinition rig,
  MotionClip fallback,
  PoseDatabase database,
  MotionLibrary library,
) {
  final plan = AnimationGraph(
    id: 'streamed',
    nodes: [
      Clip('fallback', fallback.id),
      MotionMatch(
        'search',
        fallback: 'fallback',
        hold: 0,
        threshold: 0,
        cooldown: 0,
        reward: 0,
      ),
    ],
    output: 'search',
  );
  final player = plan
      .compile(skeleton: rig, clips: [fallback], library: library)
      .createInstance();
  try {
    player.attachDatabase('search', database);
    return player;
  } catch (_) {
    player.dispose();
    rethrow;
  }
}
