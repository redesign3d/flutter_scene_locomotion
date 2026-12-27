import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../animation/motion_clip.dart';
import '../animation/motion_library.dart';
import '../animation/pose_math.dart';
import '../serialization/motion_hash.dart';
import '../serialization/motion_clip_codec.dart';
import '../serialization/motion_json.dart';
import '../animation/pose_buffer.dart';
import '../skeleton/skeleton_definition.dart';
import 'diagnostics.dart';

part '../controllers/quality.dart';
part '../graph/debug.dart';
part '../graph/parameters.dart';
part '../graph/nodes.dart';
part '../graph/compiler.dart';
part '../graph/instance.dart';
part '../graph/poses.dart';
part '../blend_spaces/triangles.dart';
part '../animation/sync.dart';
part '../events/events.dart';
part '../montage/player.dart';
part '../skeleton/bone_mask.dart';
part '../state_machine/machine.dart';
part '../serialization/graph.dart';
part '../controllers/locomotion_graph.dart';

part '../ik/spatial.dart';
part '../ik/constraints.dart';
part '../skeleton/humanoid.dart';
part '../retargeting/remap.dart';
part '../root_motion/authority.dart';
part '../controllers/world.dart';
part '../controllers/character.dart';
part '../motion_warping/stride.dart';
part '../ik/foot_placement.dart';
part '../motion_warping/target.dart';
part '../physics/physical_animation.dart';
part '../motion_matching/trajectory.dart';
part '../motion_matching/database.dart';
part '../motion_matching/search.dart';
part '../graph/nodes/motion_matching.dart';

const String _lifecycleStage = 'lifecycle';
const String _graphStage = 'graph';

/// Lifecycle state of an [AnimationInstance].
enum LifecycleState { created, bound, disposed }

/// Rendering boundary consumed by [AnimationInstance].
///
/// The binding owns the target model and its restore policy; the instance
/// borrows the binding and never retains transforms. [commitPose] receives an
/// instance-owned [PoseBuffer] for the duration of the call only: copy or
/// apply it synchronously and do not retain the reference. [detach] restores
/// the target model and releases exclusive ownership of its joints.
abstract interface class PoseBinding {
  SkeletonDefinition get skeleton;
  bool get isAttached;
  void commitPose(PoseBuffer pose);
  void detach();
}

/// Named parameter values supplied when a graph is compiled.
///
/// The map is copied and unmodifiable; later descriptor typing lives in the
/// graph parameter layer. Values are validated against the graph's declared
/// parameter schema at compile time.
final class AnimationParameters {
  AnimationParameters([Map<String, Object?> values = const <String, Object?>{}])
    : values = Map<String, Object?>.unmodifiable(values);

  /// An empty parameter set.
  static final AnimationParameters empty = AnimationParameters();

  final Map<String, Object?> values;

  Object? operator [](String name) => values[name];

  bool get isEmpty => values.isEmpty;
}

/// Immutable graph definition compiled against a rig and parameter schema.
///
/// Omit the output for the original clock-only lifecycle API.
final class AnimationGraph {
  AnimationGraph({
    required this.id,
    List<String> parameterSchema = const <String>[],
    this.skeletonFingerprint,
    this.output,
    List<Parameter> inputs = const [],
    List<PoseNode> nodes = const [],
    List<SyncGroup> groups = const [],
    Map<String, Object> masks = const {},
    List<Montage> actions = const [],
  }) : inputs = List.unmodifiable(
         inputs.map((e) => Parameter.fromJson(e.toJson())),
       ),
       nodes = List.unmodifiable(nodes),
       groups = List.unmodifiable(groups),
       masks = _freeze(masks),
       actions = List.unmodifiable(actions),
       parameterSchema = List<String>.unmodifiable([
         ...parameterSchema,
         ...inputs.map((e) => e.key),
       ]);

  final String? output;
  final List<Parameter> inputs;
  final List<PoseNode> nodes;
  final List<SyncGroup> groups;
  final GraphData masks;
  final List<Montage> actions;
  factory AnimationGraph.fromJson(
    GraphData source, {
    GraphRegistry registry = const GraphRegistry(),
  }) => _decodeGraph(source, registry);
  GraphData toJson() => _encodeGraph(this);
  String encode() => canonicalMotionJsonEncode(toJson());

  final String id;

  /// Declared parameter names; copied and unmodifiable. Values outside this
  /// set are rejected by [compile].
  final List<String> parameterSchema;

  /// Optional rig fingerprint the graph is authored for.
  final String? skeletonFingerprint;

  /// Validates this graph against [skeleton] and [parameters] and returns a
  /// reusable [CompiledGraph]. One compiled graph may serve many instances.
  CompiledGraph compile({
    required SkeletonDefinition skeleton,
    AnimationParameters? parameters,
    Iterable<MotionClip> clips = const [],
    MotionLibrary? library,
    GraphRegistry registry = const GraphRegistry(),
    int maxBytes = 64 * 1024 * 1024,
  }) {
    _validateGraphDefinition();
    if (skeletonFingerprint != null &&
        skeletonFingerprint != skeleton.fingerprint) {
      _throwGraph(
        'skeleton_mismatch',
        'Graph "$id" targets skeleton "$skeletonFingerprint" but was '
            'compiled against "${skeleton.fingerprint}".',
        resourceId: id,
        fieldPath: 'skeletonFingerprint',
        remediation:
            'Compile against the matching rig or retarget the clips to '
            '"${skeleton.fingerprint}".',
      );
    }
    final resolved = parameters ?? AnimationParameters.empty;
    final declared = parameterSchema.toSet();
    for (final entry in resolved.values.entries) {
      if (!declared.contains(entry.key)) {
        _throwGraph(
          'unknown_parameter',
          'Parameter "${entry.key}" is not declared by graph "$id".',
          resourceId: id,
          fieldPath: 'parameters.${entry.key}',
          remediation:
              'Declare "${entry.key}" in parameterSchema or remove the value.',
        );
      }
      final value = entry.value;
      if (value is num && !value.isFinite) {
        _throwGraph(
          'non_finite_parameter',
          'Parameter "${entry.key}" is not finite: $value.',
          resourceId: id,
          fieldPath: 'parameters.${entry.key}',
          remediation: 'Supply a finite numeric value.',
        );
      }
    }
    return CompiledGraph._(
      graph: this,
      skeleton: skeleton,
      parameters: resolved,
      plan: _Plan(this, skeleton, resolved, clips, library, registry, maxBytes),
    );
  }

  void _validateGraphDefinition() {
    if (id.trim().isEmpty) {
      _throwGraph(
        'invalid_graph_id',
        'AnimationGraph requires a non-empty id.',
        fieldPath: 'id',
        remediation: 'Assign a stable non-empty graph id.',
      );
    }
    final seen = <String>{};
    for (var index = 0; index < parameterSchema.length; index++) {
      final name = parameterSchema[index];
      if (name.trim().isEmpty) {
        _throwGraph(
          'invalid_parameter_schema',
          'Parameter name at index $index is empty.',
          resourceId: id,
          fieldPath: 'parameterSchema[$index]',
          remediation: 'Give every parameter a non-empty name.',
        );
      }
      if (!seen.add(name)) {
        _throwGraph(
          'invalid_parameter_schema',
          'Duplicate parameter name "$name".',
          resourceId: id,
          fieldPath: 'parameterSchema[$index]',
          remediation: 'Declare each parameter name once.',
        );
      }
    }
  }
}

Never _throwGraph(
  String code,
  String message, {
  String? resourceId,
  String? fieldPath,
  String? remediation,
}) {
  throw SceneLocomotionException(<Diagnostic>[
    Diagnostic(
      stage: _graphStage,
      code: code,
      severity: DiagnosticSeverity.error,
      message: message,
      resourceId: resourceId,
      fieldPath: fieldPath,
      remediation: remediation,
    ),
  ], message: message);
}

/// Immutable graph compiled against one rig and parameter set.
final class CompiledGraph {
  CompiledGraph._({
    required this.graph,
    required this.skeleton,
    required this.parameters,
    required _Plan plan,
  }) : _plan = plan;

  final _Plan _plan;
  GraphData describe() => _plan.describe();
  ParameterHandle<T> handle<T>(String key) {
    final i = _plan.param(key);
    if (_plan.defaults[i] is! T) {
      _bad(key, 'expected ${_plan.params[i].kind.name}');
    }
    return ParameterHandle<T>._(_plan.params, i);
  }

  final AnimationGraph graph;
  final SkeletonDefinition skeleton;
  final AnimationParameters parameters;

  String get graphId => graph.id;
  String get skeletonFingerprint => skeleton.fingerprint;

  /// Creates an instance owning its own clocks, pose buffer and binding slot.
  AnimationInstance createInstance({PoseBinding? binding, String? id}) =>
      AnimationInstance(this, binding: binding, id: id);
}

/// Immutable lifecycle snapshot taken from an [AnimationInstance].
final class AnimationSnapshot {
  const AnimationSnapshot({
    required this.graphId,
    required this.skeletonFingerprint,
    required this.state,
    required this.elapsedSeconds,
    required this.stepCount,
    required this.paused,
  });

  final String graphId;
  final String skeletonFingerprint;
  final LifecycleState state;
  final double elapsedSeconds;
  final int stepCount;
  final bool paused;

  Map<String, Object?> toJson() => <String, Object?>{
    'graphId': graphId,
    'skeletonFingerprint': skeletonFingerprint,
    'state': state.name,
    'elapsedSeconds': elapsedSeconds,
    'stepCount': stepCount,
    'paused': paused,
  };
}

/// One proposed movement awaiting collision feedback.
final class MotionProposal {
  MotionProposal._(this.dt, this.distance, this.motion, this._saved);
  final double dt, distance;
  final RootMotionDelta motion;
  final GraphData? _saved;
}

/// Runtime instance of a [CompiledGraph] bound to at most one [PoseBinding].
///
/// The instance owns its simulation clock, step counter, output [PoseBuffer]
/// and lifecycle state. The [PoseBinding] is borrowed: [dispose] releases it
/// by detaching while attached, and double disposal is a no-op.
final class AnimationInstance {
  AnimationInstance(CompiledGraph graph, {PoseBinding? binding, String? id})
    : id = id ?? 'instance-${++_nextId}',
      _graph = graph {
    _r = _Runtime(graph._plan);
    _previous = PoseBuffer(graph.skeleton);
    _display = PoseBuffer(graph.skeleton);
    _candidate = PoseBuffer(graph.skeleton);
    _pose = PoseBuffer(graph.skeleton);
    if (binding != null) {
      _validateBinding(binding);
      _binding = binding;
    }
  }

  CompiledGraph _graph;
  late final PoseBuffer _pose;
  PoseBinding? _binding;
  double _elapsedSeconds = 0;
  int _stepCount = 0;
  bool _paused = false;
  bool _disposed = false;

  CompiledGraph get graph => _graph;
  double get elapsedSeconds => _elapsedSeconds;
  int get stepCount => _stepCount;
  bool get isPaused => _paused;
  bool get isDisposed => _disposed;

  /// Borrowed binding, or `null` when unbound/detached/disposed.
  PoseBinding? get binding => _binding;

  /// Current lifecycle state. A binding that detached itself is reported as
  /// [LifecycleState.created] and is dropped on the next commit or bind.
  LifecycleState get state {
    if (_disposed) return LifecycleState.disposed;
    final current = _binding;
    if (current != null && current.isAttached) return LifecycleState.bound;
    return LifecycleState.created;
  }

  /// Claims [binding] exclusively for this instance.
  ///
  /// A previous attached binding is detached only after [binding] passes
  /// validation, so a rejected rebind leaves the current binding intact.
  void bind(PoseBinding binding) {
    _ensureAlive('bind');
    _validateBinding(binding);
    final current = _binding;
    if (identical(current, binding)) return;
    _binding = binding;
    if (current != null && current.isAttached) {
      current.detach();
    }
  }

  /// Detaches and releases the current binding, restoring its model.
  void detach() {
    _ensureAlive('detach');
    final current = _binding;
    _binding = null;
    if (current != null && current.isAttached) {
      current.detach();
    }
  }

  static int _nextId = 0;
  final String id;
  late _Runtime _r;
  late final PoseBuffer _previous, _display, _candidate;
  final _listeners = <MotionListener>{};
  List<MotionEvent> _lastEvents = const [];
  double _backlog = 0, _period = 1 / 120;
  bool _dispatch = false;
  MotionProposal? _pending;
  List<double>? _actor;
  RootMotionDelta lastMotion = const RootMotionDelta();

  /// Work performed by the last graph evaluation. A joint is counted once per
  /// sample, even when translation, rotation and scale are all authored.
  int get sampledTracks => _r.sampledTracks;
  int get sampledJoints => _r.sampledJoints;

  /// Compiled liveness-recycled graph pool, excluding instance history.
  int get poseBufferCount => _r.pool.length;

  /// Optional per-actor quality policy. Null preserves normal evaluation.
  CharacterQuality? get quality => _r.quality;
  set quality(CharacterQuality? value) {
    _idle('quality');
    if (identical(value, quality)) return;
    value?._bind(this);
    quality?._owner = null;
    _r.quality = value;
  }

  /// Inspection is opt-in. No recorder is attached at construction.
  AnimationDebugger? get debugger => _r.recorder;
  int get activeActions => _r.actions.active.length;
  ActionHandle? action(int id) => _r.actions.live[id];
  List<MotionEvent> get events => _lastEvents;
  ParameterSnapshot get parameters => _r.input.snapshot;
  PoseView get pose => PoseView(_pose);
  double get backlog => _backlog;
  double get alpha => (_backlog / _period).clamp(0, 1);
  bool get waiting => _r.loading.values.any((load) => load.pending);
  Map<String, dynamic> inspect() => _r.trace();
  Map<String, double> get contacts => Map.unmodifiable(_r.contacts);
  bool planted(String side, {double threshold = .5}) =>
      (_r.contacts[side] ?? 0) >= threshold;

  void set(String key, Object value) {
    _ensureAlive('set');
    if (_pending != null) {
      throw StateError('resolve motion before setting inputs');
    }
    _r.input.write(_graph._plan.param(key), value);
  }

  void write<T>(ParameterHandle<T> h, T value) {
    _ensureAlive('write');
    if (_pending != null || !identical(h._schema, _graph._plan.params)) {
      _bad(h.key, 'pending motion or foreign handle');
    }
    _r.input.write(h.index, value);
  }

  void trigger(String key) {
    if (_graph._plan.params[_graph._plan.param(key)].kind !=
        ParameterKind.trigger) {
      _bad(key, 'expected trigger');
    }
    set(key, false);
    set(key, true);
  }

  void setActorMatrix(List<double>? value) {
    _ensureAlive('setActorMatrix');
    if (value != null &&
        (value.length != 16 || value.any((v) => !v.isFinite))) {
      _bad('actor', 'expected column-major 4x4 matrix');
    }
    _actor = value == null ? null : List.unmodifiable(value);
  }

  void Function() listen(MotionListener listener) {
    _ensureAlive('listen');
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }

  ActionHandle playMontage(
    String name, {
    int priority = 0,
    double rate = 1,
    bool interruptible = true,
    bool exclusive = false,
    double queue = 0,
    String? mask,
    double? blendIn,
    double? blendOut,
  }) {
    _ensureAlive('playMontage');
    if (_pending != null) throw StateError('motion pending');
    return _r.actions.request(
      name,
      priority: priority,
      rate: rate,
      interruptible: interruptible,
      exclusive: exclusive,
      queue: queue,
      mask: mask,
      blendIn: blendIn,
      blendOut: blendOut,
    );
  }

  void _idle(String op) {
    _ensureAlive(op);
    if (_pending != null || _dispatch) {
      throw StateError('$op during step or dispatch');
    }
  }

  void _deliver({bool reverse = false, bool capture = false}) {
    _lastEvents = _r.events.flush(
      id,
      _stepCount,
      _r.now,
      _pose,
      _actor,
      boneIndex: _r.boneIndex,
      reverse: reverse,
    );
    if (capture) debugger?._finish();
    _dispatch = true;
    try {
      for (final e in _lastEvents) {
        for (final f in _listeners.toList()) {
          if (_listeners.contains(f)) f(e);
        }
      }
    } finally {
      _dispatch = false;
    }
  }

  void _checkDelta(double dt) {
    if (!dt.isFinite || dt <= 0) {
      throw SceneLocomotionException([
        Diagnostic(
          stage: _lifecycleStage,
          code: 'invalid_step_delta',
          severity: DiagnosticSeverity.error,
          message: 'Simulation step must be finite and positive, got $dt.',
          resourceId: _graph.graphId,
          fieldPath: 'dt',
          remediation: 'Pass a finite dt > 0 in seconds.',
        ),
      ], message: 'Invalid simulation step $dt');
    }
  }

  /// Submit exactly once. Null means paused or waiting on a lease.
  MotionProposal? propose(double dt, {double distance = 0}) =>
      _propose(dt, distance, true);
  MotionProposal? _propose(double dt, double distance, bool predictive) {
    _idle('propose');
    _checkDelta(dt);
    if (_paused) return null;
    _num(distance, 'distance');
    final p = _graph._plan;
    p.library?.publishPending();
    quality?._begin();
    debugger?._begin(dt, distance);
    final saved =
        predictive ||
            (p.library != null &&
                _r.leases.length < p.hashes.length - p.clips.length)
        ? _r.save(transaction: true)
        : null;
    try {
      _r.run(dt, distance, _candidate);
      return _pending = MotionProposal._(dt, distance, _r.proposal, saved);
    } on _Pending {
      quality?.teleport();
      debugger?._miss();
      _r.load(saved!, rollback: true);
      return null;
    } catch (error) {
      if (saved != null) _r.load(saved, rollback: true);
      rethrow;
    }
  }

  void resolve(
    MotionProposal proposal, {
    RootMotionDelta? actual,
    void Function(PoseBuffer)? correct,
    bool suppressAuthoredEvents = false,
  }) {
    _ensureAlive('resolve');
    if (!identical(proposal, _pending)) {
      throw StateError('stale or foreign proposal');
    }
    final delta = actual ?? proposal.motion;
    for (final x in delta.toJson().values) {
      _num(x, 'actual');
    }
    try {
      if (actual != null &&
          proposal.distance != actual.horizontal &&
          _graph._plan.groups.values.any((g) => g['distance'] == true)) {
        _r.load(proposal._saved!, rollback: true);
        debugger?._retry();
        _r.run(proposal.dt, actual.horizontal, _candidate);
      }
      if (suppressAuthoredEvents) {
        _r.events.queue.removeWhere((e) => e['clip'] != null);
        _r.events.windows.removeWhere((_, e) => e['clip'] != null);
        _r.contacts.clear();
      }
      debugger?._beforeHost(_candidate, suppressAuthoredEvents);
      correct?.call(_candidate);
      _previous.copyFrom(_stepCount == 0 ? _candidate : _pose);
      _pose.copyFrom(_candidate);
      lastMotion = delta;
      _elapsedSeconds = _r.now;
      _stepCount++;
      _r.sweep();
    } catch (_) {
      if (proposal._saved != null) _r.load(proposal._saved, rollback: true);
      rethrow;
    } finally {
      _pending = null;
    }
    quality?._finish();
    _deliver(capture: true);
  }

  void step(
    double dt, {
    double distance = 0,
    RootMotionDelta Function(RootMotionDelta)? collide,
    void Function(PoseBuffer)? correct,
  }) {
    _idle('step');
    _checkDelta(dt);
    final token = _propose(dt, distance, collide != null || correct != null);
    if (token != null) {
      try {
        resolve(token, actual: collide?.call(token.motion), correct: correct);
      } catch (_) {
        if (identical(_pending, token)) {
          if (token._saved != null) _r.load(token._saved, rollback: true);
          _pending = null;
        }
        rethrow;
      }
    }
  }

  /// Catch-up retains unconsumed time. Zero delta performs no simulation.
  int update(
    double seconds, {
    double fixed = 1 / 120,
    int budget = 32,
    bool present = true,
    bool interpolate = true,
    void Function(int)? beforeStep,
    RootMotionDelta Function(RootMotionDelta)? collide,
  }) {
    _idle('update');
    _positive(seconds, 'seconds', zero: true);
    _positive(fixed, 'fixed');
    if (budget <= 0) _bad('budget', 'must be positive');
    _period = fixed;
    int count = 0;
    if (!_paused && seconds > 0) {
      _backlog += seconds;
      while (_backlog + 1e-12 >= fixed && count < budget) {
        final before = _stepCount;
        beforeStep?.call(before);
        step(fixed, collide: collide);
        if (before == _stepCount) break;
        _backlog = max(0.0, _backlog - fixed);
        count++;
      }
    }
    if (present) apply(alpha: interpolate ? alpha : 1);
    return count;
  }

  GraphData checkpoint() {
    _idle('checkpoint');
    return _copy({
      'version': 1,
      'graph': _graph._plan.fingerprint,
      'rig': _graph.skeletonFingerprint,
      'library': _graph._plan.catalog,
      'step': _stepCount,
      'backlog': _backlog,
      'period': _period,
      'paused': _paused,
      'pose': _pack(_pose),
      'previous': _pack(_previous),
      'runtime': _r.save(),
      'actor': _actor,
      'motion': lastMotion.toJson(),
    });
  }

  void restore(GraphData data) => _replace(_graph, data, false);
  void replaceGraph(CompiledGraph graph, {bool fullReset = false}) {
    _idle('replaceGraph');
    _graph.skeleton.requireCompatible(graph.skeleton);
    if (fullReset) {
      _graph = graph;
      reset();
      return;
    }
    final old = _graph._plan, next = graph._plan;
    if (old.g.id != next.g.id ||
        _digest(old.params.map((e) => e.toJson()).toList()) !=
            _digest(next.params.map((e) => e.toJson()).toList())) {
      _bad('replacement', 'incompatible graph or parameter layout');
    }
    _replace(graph, checkpoint(), true);
  }

  void _replace(CompiledGraph graph, GraphData data, bool compatible) {
    _idle('restore');
    validateMotionJsonValue(data, fieldPath: 'checkpoint');
    final d = _copy(data) as GraphData;
    _fields(
      d,
      'version graph rig library step backlog period paused pose previous runtime actor motion',
      'snapshot',
    );
    if (d['version'] != 1 ||
        (!compatible && d['graph'] != graph._plan.fingerprint) ||
        d['rig'] != graph.skeletonFingerprint ||
        d['library'] != graph._plan.catalog) {
      _bad('snapshot', 'version or fingerprint mismatch');
    }
    final next = _Runtime(graph._plan);
    try {
      next.matchers.addAll(_r.matchers);
      next.load(d['runtime']);
      next.pinRestored();
      final pose = _unpack(graph.skeleton, d['pose']),
          previous = _unpack(graph.skeleton, d['previous']);
      final int count = d['step'];
      final bool paused = d['paused'];
      if (count < 0) _bad('step', 'negative');
      final backlog = _positive(d['backlog'], 'backlog', zero: true),
          period = _positive(d['period'], 'period');
      final actor = d['actor'] == null ? null : List<double>.from(d['actor']);
      if (actor != null &&
          (actor.length != 16 || actor.any((x) => !x.isFinite))) {
        _bad('actor', 'bad matrix');
      }
      final m = d['motion'];
      final delta = RootMotionDelta(
        x: _num(m['x'], 'x'),
        y: _num(m['y'], 'y'),
        z: _num(m['z'], 'z'),
        yaw: _num(m['yaw'], 'yaw'),
      );
      if (compatible) _closeWindows('replacement');
      _r.dispose();
      next.recorder = debugger;
      next.quality = quality;
      _r = next;
      _graph = graph;
      quality?._bind(this);
      debugger?.clear();
      _pose.copyFrom(pose);
      _previous.copyFrom(previous);
      _lastEvents = const [];
      _elapsedSeconds = next.now;
      _backlog = backlog;
      _period = period;
      _paused = paused;
      _stepCount = count;
      _actor = actor;
      lastMotion = delta;
    } on _Pending {
      next.dispose();
      throw StateError('preload checkpoint clips before restore');
    } catch (_) {
      next.dispose();
      rethrow;
    }
  }

  void _closeWindows(String reason) {
    if (_r.events.windows.isEmpty) return;
    for (final key in _r.events.windows.keys.toList()) {
      _r.events.close(key, reason, _r.now);
    }
    _deliver();
  }

  void teleport() {
    reset();
    _actor = null;
  }

  /// Moves the simulation clock to [seconds] without simulating skipped time.
  ///
  /// Does not change [stepCount] and works while paused. Throws after
  /// disposal.
  void seek(double seconds, {bool replay = false}) {
    _ensureAlive('seek');
    if (!seconds.isFinite || seconds < 0) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _lifecycleStage,
          code: 'invalid_seek_time',
          severity: DiagnosticSeverity.error,
          message: 'Seek time must be finite and non-negative, got $seconds.',
          resourceId: _graph.graphId,
          fieldPath: 'seconds',
          remediation: 'Seek to a finite time >= 0 in seconds.',
        ),
      ], message: 'Invalid seek time $seconds');
    }
    _idle('seek');
    quality?.teleport();
    debugger?.clear();
    final p = _graph._plan;
    final delta = seconds - _elapsedSeconds;
    _r.events.queue.clear();
    _r.events.seen.clear();
    _r.events.windows.clear();
    _r.crossed.clear();
    _r.groups.clear();
    _r.contacts.clear();
    for (final n in p.order) {
      final s = _r.state(n);
      s.invalidateHistory();
      s.held = null;
      s.decay = null;
      if (n.machine != null) s.data['edge'] = null;
      if (n.type != 'clip') continue;
      final from = _r.phase(n) * n.length,
          to =
              seconds * n.scalars['rate']!(_r.input) +
              _num(n.d['phase'] ?? 0, n.id) * n.length;
      s.data.remove('complete');
      s.data.remove('done');
      if (replay && _r.weights[n.i] > 0) _r.moveClip(n, from, to, delta.abs());
      s.data['clock'] = to;
    }
    // A reverse seek traverses events in descending simulation time.
    // The scanner measures positive elapsed time in traversal order.
    if (replay && delta < 0) {
      for (final event in _r.events.queue) {
        event['at'] = 2 * _elapsedSeconds - event['at'];
      }
    }
    _r.now = _elapsedSeconds = seconds;
    _backlog = 0;
    lastMotion = const RootMotionDelta();
    if (p.order.isNotEmpty) {
      _r.segment(0, 0);
      _pose.copyFrom(_r.pose(p.order.last));
      _previous.copyFrom(_pose);
    }
    if (replay) {
      _deliver(reverse: delta < 0);
    } else {
      _r.events.queue.clear();
      _lastEvents = const [];
    }
  }

  /// Restores the initial simulation state while keeping the binding.
  ///
  /// Clears elapsed time, step count and pause; resets the output pose to the
  /// runtime rest reference. The next [commit] writes the rest pose.
  void reset() {
    _idle('reset');
    _closeWindows('reset');
    for (final s in _r.states) {
      s.ext?.reset();
    }
    _r.dispose();
    final q = quality, d = debugger;
    _r = _Runtime(_graph._plan)
      ..matchers.addAll(_r.matchers)
      ..quality = q
      ..recorder = d;
    q?._bind(this);
    d?.clear();
    _previous.resetToReference();
    _backlog = 0;
    _lastEvents = const [];
    lastMotion = const RootMotionDelta();
    _elapsedSeconds = 0;
    _stepCount = 0;
    _paused = false;
    _pose.resetToReference();
  }

  /// Freezes clock advancement; [step] still validates its delta.
  void pause() {
    _ensureAlive('pause');
    _paused = true;
  }

  /// Resumes clock advancement after [pause].
  void resume() {
    _ensureAlive('resume');
    _paused = false;
  }

  /// Takes an immutable snapshot of lifecycle and clock state.
  ///
  /// Allowed after disposal so callers can inspect the terminal state.
  AnimationSnapshot snapshot() => AnimationSnapshot(
    graphId: _graph.graphId,
    skeletonFingerprint: _graph.skeletonFingerprint,
    state: state,
    elapsedSeconds: _elapsedSeconds,
    stepCount: _stepCount,
    paused: _paused,
  );

  /// Commits the final pose through the attached binding once.
  ///
  /// Returns `false` without writing when unbound or when the binding detached
  /// itself (a lost binding is dropped so no stale model is written). Throws
  /// [SceneLocomotionException] after disposal.
  bool commit({double alpha = 1}) {
    _ensureAlive('commit');
    final current = _binding;
    if (current == null) return false;
    if (!current.isAttached) {
      _binding = null;
      return false;
    }
    final q = quality;
    if (q != null) return q._commit(current, alpha);
    if (alpha == 1) {
      current.commitPose(_pose);
    } else {
      _num(alpha, 'alpha');
      if (alpha < 0 || alpha > 1) _bad('alpha', 'out of range');
      _mix(_display, [(_previous, 1 - alpha), (_pose, alpha)], full: true);
      current.commitPose(_display);
    }
    return true;
  }

  /// Alias of [commit] for callers that commit once per presented frame.
  bool apply({double alpha = 1}) => commit(alpha: alpha);

  /// Disposes this instance. Safe to call more than once.
  ///
  /// An attached borrowed binding is detached so its model is restored and no
  /// later call can write stale transforms. The binding object itself remains
  /// caller-owned.
  void dispose() {
    if (_disposed) return;
    final current = _binding;
    _binding = null;
    debugger?.dispose();
    quality?._owner = null;
    _r.quality = null;
    _disposed = true;
    _r.dispose();
    for (final key in _r.events.windows.keys.toList()) {
      _r.events.close(key, 'dispose', _r.now);
    }
    if (_r.events.queue.isNotEmpty) _deliver();
    _pending = null;
    _listeners.clear();
    if (current != null && current.isAttached) {
      current.detach();
    }
  }

  void _validateBinding(PoseBinding binding) {
    final expected = _graph.skeleton;
    final actual = binding.skeleton;
    if (actual.fingerprint != expected.fingerprint ||
        actual.jointCount != expected.jointCount) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _lifecycleStage,
          code: 'binding_skeleton_mismatch',
          severity: DiagnosticSeverity.error,
          message:
              'Binding skeleton "${actual.fingerprint}" does not match graph '
              'skeleton "${expected.fingerprint}".',
          resourceId: _graph.graphId,
          fieldPath: 'binding.skeleton',
          remediation:
              'Bind a model compiled from the same rig fingerprint or '
              'retarget the graph to the bound skeleton.',
        ),
      ], message: 'Binding skeleton mismatch');
    }
    if (!binding.isAttached) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _lifecycleStage,
          code: 'binding_not_attached',
          severity: DiagnosticSeverity.error,
          message:
              'Binding for skeleton "${expected.fingerprint}" is already '
              'detached.',
          resourceId: _graph.graphId,
          fieldPath: 'binding.isAttached',
          remediation:
              'Attach the binding to a model before binding the instance, or '
              'rebind it to a live model.',
        ),
      ], message: 'Binding is not attached');
    }
  }

  void _ensureAlive(String operation) {
    if (!_disposed) return;
    final message =
        'Cannot $operation a disposed AnimationInstance for graph '
        '"${_graph.graphId}".';
    throw SceneLocomotionException(<Diagnostic>[
      Diagnostic(
        stage: _lifecycleStage,
        code: 'disposed_instance',
        severity: DiagnosticSeverity.error,
        message: message,
        resourceId: _graph.graphId,
        remediation:
            'Create a new AnimationInstance from the compiled graph; dispose '
            'is terminal and idempotent.',
      ),
    ], message: message);
  }
}
