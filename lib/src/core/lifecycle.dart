import '../animation/pose_buffer.dart';
import '../skeleton/skeleton_definition.dart';
import 'diagnostics.dart';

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
/// Node definitions, state machines and condition evaluation are added by
/// SL-017 and later; this entry point fixes the typed compile boundary.
final class AnimationGraph {
  AnimationGraph({
    required this.id,
    List<String> parameterSchema = const <String>[],
    this.skeletonFingerprint,
  }) : parameterSchema = List<String>.unmodifiable(parameterSchema);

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
  });

  final AnimationGraph graph;
  final SkeletonDefinition skeleton;
  final AnimationParameters parameters;

  String get graphId => graph.id;
  String get skeletonFingerprint => skeleton.fingerprint;

  /// Creates an instance owning its own clocks, pose buffer and binding slot.
  AnimationInstance createInstance({PoseBinding? binding}) =>
      AnimationInstance(this, binding: binding);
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

/// Runtime instance of a [CompiledGraph] bound to at most one [PoseBinding].
///
/// The instance owns its simulation clock, step counter, output [PoseBuffer]
/// and lifecycle state. The [PoseBinding] is borrowed: [dispose] releases it
/// by detaching while attached, and double disposal is a no-op.
final class AnimationInstance {
  AnimationInstance(CompiledGraph graph, {PoseBinding? binding})
    : _graph = graph {
    _pose = PoseBuffer(graph.skeleton);
    if (binding != null) {
      _validateBinding(binding);
      _binding = binding;
    }
  }

  final CompiledGraph _graph;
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

  /// Advances the simulation clock once by [dt] seconds.
  ///
  /// [dt] must be finite and positive. A paused instance validates [dt] but
  /// does not advance. Throws [SceneLocomotionException] after disposal.
  void step(double dt) {
    _ensureAlive('step');
    if (!dt.isFinite || dt <= 0) {
      throw SceneLocomotionException(<Diagnostic>[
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
    if (_paused) return;
    _elapsedSeconds += dt;
    _stepCount += 1;
  }

  /// Moves the simulation clock to [seconds] without simulating skipped time.
  ///
  /// Does not change [stepCount] and works while paused. Throws after
  /// disposal.
  void seek(double seconds) {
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
    _elapsedSeconds = seconds;
  }

  /// Restores the initial simulation state while keeping the binding.
  ///
  /// Clears elapsed time, step count and pause; resets the output pose to the
  /// runtime rest reference. The next [commit] writes the rest pose.
  void reset() {
    _ensureAlive('reset');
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
  bool commit() {
    _ensureAlive('commit');
    final current = _binding;
    if (current == null) return false;
    if (!current.isAttached) {
      _binding = null;
      return false;
    }
    current.commitPose(_pose);
    return true;
  }

  /// Alias of [commit] for callers that commit once per presented frame.
  bool apply() => commit();

  /// Disposes this instance. Safe to call more than once.
  ///
  /// An attached borrowed binding is detached so its model is restored and no
  /// later call can write stale transforms. The binding object itself remains
  /// caller-owned.
  void dispose() {
    if (_disposed) return;
    final current = _binding;
    _binding = null;
    _disposed = true;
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
