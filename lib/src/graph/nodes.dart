part of '../core/lifecycle.dart';

/// All pose references are stable node IDs. Reusing an ID shares its clock.
class PoseNode {
  PoseNode(this.id, this.type, [GraphData data = const {}])
    : data = _freeze(data);
  final String id, type;
  final GraphData data;
  GraphData toJson() => {'id': id, 'type': type, ...data};
  factory PoseNode.fromJson(GraphData m) {
    final d = {...m}
      ..remove('id')
      ..remove('type');
    return PoseNode(_id(m['id'], 'nodes.id'), _id(m['type'], 'nodes.type'), d);
  }
}

class Clip extends PoseNode {
  Clip(
    String id,
    String clip, {
    Object rate = 1,
    double start = 0,
    double? end,
    double phase = 0,
    String mode = 'loop',
    String inactive = 'freeze',
    String? sync,
    double? stride,
    List<GraphData> events = const [],
    double threshold = 0,
    bool root = true,
  }) : super(id, 'clip', {
         'clip': clip,
         'rate': rate,
         'start': start,
         'end': end,
         'phase': phase,
         'mode': mode,
         'inactive': inactive,
         'sync': sync,
         'stride': stride,
         'events': events,
         'threshold': threshold,
         'root': root,
       });
}

class Blend extends PoseNode {
  Blend(String id, Map<String, Object> weights)
    : super(id, 'blend', {'weights': weights});
}

class BlendByEnum extends PoseNode {
  BlendByEnum(
    String id,
    String key,
    Map<String, String> cases, {
    String? fallback,
    double fade = 0,
    Map<String, double> fades = const {},
    String easing = 'linear',
  }) : super(id, 'select', {
         'key': key,
         'cases': cases,
         'fallback': fallback,
         'fade': fade,
         'fades': fades,
         'easing': easing,
       });
}

class BlendByBool extends BlendByEnum {
  BlendByBool(
    String id,
    String key,
    String off,
    String on, {
    super.fade,
    super.fades,
    super.easing,
  }) : super(id, key, {'false': off, 'true': on});
}

class BlendSpace1D extends PoseNode {
  BlendSpace1D(
    String id,
    String axis,
    Map<String, double> positions, {
    bool wrap = false,
    double filter = 0,
    Map<String, double> rates = const {},
    List<List<double>> mapping = const [],
  }) : super(id, 'space1', {
         'x': axis,
         'points': positions,
         'wrap': wrap,
         'filter': filter,
         'rates': rates,
         'mapping': mapping,
       });
}

class BlendSpace2D extends PoseNode {
  BlendSpace2D(
    String id,
    String x,
    String y,
    Map<String, List<double>> points, {
    bool heading = false,
    double filter = 0,
    Map<String, double> rates = const {},
  }) : super(id, 'space2', {
         'x': x,
         'y': y,
         'points': points,
         'heading': heading,
         'filter': filter,
         'rates': rates,
       });
}

class SyncGroup {
  SyncGroup(
    this.id, {
    required List<String> markers,
    bool distance = false,
    double hysteresis = .1,
    Map<String, int> priorities = const {},
    List<String> followers = const [],
    String? strideScale,
    double minScale = .5,
    double maxScale = 1.5,
  }) : data = _freeze({
         'markers': markers,
         'distance': distance,
         'hysteresis': hysteresis,
         'priorities': priorities,
         'followers': followers,
         'strideScale': strideScale,
         'minScale': minScale,
         'maxScale': maxScale,
       });
  final String id;
  final GraphData data;
}

class InertialBlend {
  const InertialBlend(
    this.duration, {
    this.mask,
    this.durations = const {},
    this.maxVelocity = 50,
  });
  final double duration, maxVelocity;
  final String? mask;
  final Map<String, double> durations;
  GraphData toJson() => {
    'duration': duration,
    'durations': durations,
    'mask': mask,
    'maxVelocity': maxVelocity,
  };
}

class Transition {
  Transition(
    this.id,
    String from,
    String to, {
    Object? when,
    int priority = 0,
    double minTime = 0,
    double? exit,
    double? remaining,
    double offset = 0,
    bool preserve = false,
    double fade = 0,
    String easing = 'linear',
    String interrupt = 'either',
    bool force = false,
    bool self = false,
    double cooldown = 0,
    double queue = 0,
    InertialBlend? inertia,
  }) : data = _freeze({
         'from': from,
         'to': to,
         'when': when,
         'priority': priority,
         'minTime': minTime,
         'exit': exit,
         'remaining': remaining,
         'offset': offset,
         'preserve': preserve,
         'fade': fade,
         'easing': easing,
         'interrupt': interrupt,
         'force': force,
         'self': self,
         'cooldown': cooldown,
         'queue': queue,
         'inertia': inertia?.toJson(),
       });
  final String id;
  final GraphData data;
  GraphData toJson() => {'id': id, ...data};
}

class StateMachine extends PoseNode {
  /// Compound states use a parent map with one initial child per parent.
  StateMachine(
    String id,
    String entry,
    Map<String, String> states,
    List<Transition> edges, {
    Map<String, String> parents = const {},
    Map<String, String> initial = const {},
    Map<String, String> history = const {},
    List<String> resume = const [],
    List<String> terminal = const [],
  }) : super(id, 'machine', {
         'entry': entry,
         'states': states,
         'edges': (edges.map((e) => e.toJson()).toList()
           ..sort((a, b) => a['id'].compareTo(b['id']))),
         'parents': parents,
         'initial': initial,
         'history': history,
         'resume': resume,
         'terminal': terminal,
       });
}

class PoseLayer {
  PoseLayer(
    String input, {
    String? mask,
    Object weight = 1,
    bool component = false,
    bool events = true,
    String? curve,
  }) : data = _freeze({
         'input': input,
         'mask': mask,
         'weight': weight,
         'component': component,
         'events': events,
         'curve': curve,
       });
  final GraphData data;
}

class AdditiveLayer extends PoseLayer {
  AdditiveLayer(
    super.input, {
    super.mask,
    super.weight,
    super.component,
    super.curve,
    super.events = false,
    this.reference = 'rest',
    this.frame,
  });
  final String reference;
  final double? frame;
  @override
  GraphData get data => {...super.data, 'reference': reference, 'frame': frame};
}

class LayeredBlend extends PoseNode {
  LayeredBlend(String id, String base, List<PoseLayer> layers)
    : super(id, 'layers', {
        'base': base,
        'layers': layers.map((l) => l.data).toList(),
      });
}

class AnimationSlot extends PoseNode {
  AnimationSlot(
    String id,
    String base, {
    String? group,
    String? mask,
    bool root = false,
    List<String>? axes,
    bool additive = false,
  }) : super(id, 'slot', {
         'base': base,
         'group': group ?? id,
         'mask': mask,
         'root': root,
         'axes': ?axes,
         'additive': additive,
       });
}

/// Only read-only arrays cross the extension input boundary.
class PoseView {
  PoseView(PoseBuffer p)
    : translations = p.translations.asUnmodifiableView(),
      rotations = p.rotations.asUnmodifiableView(),
      scales = p.scales.asUnmodifiableView(),
      channels = p.authoredChannels.asUnmodifiableView();
  final Float64List translations, rotations, scales;
  final Uint8List channels;
}

abstract class PoseExtension {
  void update(double dt, ParameterSnapshot inputs) {}
  void evaluate(List<PoseView> sources, PoseBuffer output);
  GraphData save() => {};
  void restore(GraphData state) {}
  void reset() {}
  void dispose() {}
}

class ExtensionFactory {
  const ExtensionFactory({
    required this.inputs,
    required this.fields,
    required this.validate,
    required this.create,
    this.bytes = 0,
  });
  final int inputs, bytes;
  final Set<String> fields;
  final void Function(GraphData, SkeletonDefinition) validate;
  final PoseExtension Function(GraphData, SkeletonDefinition) create;
}

class GraphRegistry {
  const GraphRegistry({
    this.nodes = const {},
    this.predicates = const {},
    this.easing = const {},
    this.migrations = const {},
  });
  final Map<String, ExtensionFactory> nodes;
  final Map<String, GraphPredicate> predicates;
  final Map<String, double Function(double)> easing;
  final Map<int, GraphData Function(GraphData)> migrations;
}
