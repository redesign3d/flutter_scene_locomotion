import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

import '../../tool/fixtures/sha256.dart';

/// Shared deterministic harness for the SL-001 legacy baseline.
///
/// Every sample comes from the production `LocomotionMixer` bound to a model
/// loaded from `test/fixtures/assets/tiny_character_cpu.glb` through Flutter
/// Scene's public `Node.fromGlbBytes` API. The committed baseline trace is
/// recorded by `tool/fixtures/record_legacy_baseline.dart`.

const double simulationDt = 1 / 120;
const int defaultSampleStride = 5;
const String cpuFixturePath = 'test/fixtures/assets/tiny_character_cpu.glb';
const String fullFixturePath = 'test/fixtures/assets/tiny_character.glb';
const String zeroDurationFixturePath =
    'test/fixtures/malformed/zero_duration_clips.glb';
const String baselineTracePath = 'test/fixtures/baseline/legacy_trace.json';
const String libraryPath = 'lib/flutter_scene_locomotion.dart';

const double walkSpeed = 1.5;
const double runSpeed = 4.0;
const double takeoffSeconds = 0.25;
const double touchdownSeconds = 1.0;
const Gait defaultWalk = (
  name: 'Walk',
  strideMetres: 1.77,
  stanceFraction: 0.55,
);
const Gait defaultRun = (name: 'Run', strideMetres: 2.79, stanceFraction: 0.28);

const List<String> jointOrder = [
  'Hips',
  'Spine',
  'Chest',
  'Head',
  'LeftUpperArm',
  'LeftLowerArm',
  'RightUpperArm',
  'RightLowerArm',
  'LeftUpperLeg',
  'LeftLowerLeg',
  'LeftFoot',
  'RightUpperLeg',
  'RightLowerLeg',
  'RightFoot',
];

const List<String> worldProbeJoints = [
  'Hips',
  'Spine',
  'Chest',
  'Head',
  'LeftLowerArm',
  'RightLowerArm',
  'LeftFoot',
  'RightFoot',
];

final class LegacyInput {
  const LegacyInput(this.speed, this.anticipation, this.flight);
  final double speed;
  final double anticipation;
  final double? flight;
}

final class LegacyStage {
  const LegacyStage({
    required this.name,
    required this.ticks,
    required this.speed,
    required this.mode,
  });
  final String name;
  final int ticks;
  final double speed;

  /// `constant`, `anticipationRamp` or `flightRamp`.
  final String mode;

  LegacyInput inputAt(int localTick) {
    switch (mode) {
      case 'anticipationRamp':
        return LegacyInput(speed, (localTick + 1) / ticks, null);
      case 'flightRamp':
        final flight = ticks == 1 ? 1.0 : localTick / (ticks - 1);
        return LegacyInput(speed, 0, flight);
      case 'constant':
      default:
        return LegacyInput(speed, 0, null);
    }
  }

  Map<String, Object?> toJson() => {
    'name': name,
    'ticks': ticks,
    'speed': speed,
    'mode': mode,
  };
}

const List<LegacyStage> mainStages = [
  LegacyStage(name: 'rest', ticks: 60, speed: 0, mode: 'constant'),
  LegacyStage(name: 'walk', ticks: 180, speed: walkSpeed, mode: 'constant'),
  LegacyStage(name: 'sprint', ticks: 180, speed: runSpeed, mode: 'constant'),
  LegacyStage(name: 'windup', ticks: 24, speed: 0, mode: 'anticipationRamp'),
  LegacyStage(name: 'flight', ticks: 60, speed: 2.0, mode: 'flightRamp'),
  LegacyStage(name: 'landing', ticks: 60, speed: 0.5, mode: 'constant'),
  LegacyStage(name: 'stop', ticks: 48, speed: 0, mode: 'constant'),
];

const List<LegacyStage> ledgeDropStages = [
  LegacyStage(name: 'rest', ticks: 30, speed: 0, mode: 'constant'),
  LegacyStage(name: 'dropFlight', ticks: 60, speed: 0, mode: 'flightRamp'),
  LegacyStage(name: 'landing', ticks: 60, speed: 0, mode: 'constant'),
  LegacyStage(name: 'stop', ticks: 24, speed: 0, mode: 'constant'),
];

int totalTicks(List<LegacyStage> stages) =>
    stages.fold(0, (sum, stage) => sum + stage.ticks);

final class LegacyModel {
  LegacyModel._(this.root, this._nodes);
  final Node root;
  final Map<String, Node> _nodes;

  Node node(String name) {
    final node = _nodes[name];
    if (node == null) throw StateError('Missing fixture node "$name"');
    return node;
  }

  static LegacyModel fromRoot(Node root) {
    final nodes = <String, Node>{};
    void visit(Node node) {
      nodes.putIfAbsent(node.name, () => node);
      for (final child in node.children) {
        visit(child);
      }
    }

    visit(root);
    return LegacyModel._(root, nodes);
  }
}

Future<LegacyModel> loadCpuModel() async {
  final bytes = File(cpuFixturePath).readAsBytesSync();
  final root = await Node.fromGlbBytes(bytes);
  return LegacyModel.fromRoot(root);
}

LocomotionMixer createMixer(
  LegacyModel model, {
  String idle = 'Idle',
  Gait walk = defaultWalk,
  Gait run = defaultRun,
  String jump = 'Jump',
  double takeoff = takeoffSeconds,
  double touchdown = touchdownSeconds,
  double walkSpeedValue = walkSpeed,
  double runSpeedValue = runSpeed,
}) => LocomotionMixer(
  model.root,
  idle: idle,
  walk: walk,
  run: run,
  jump: jump,
  takeoffSeconds: takeoff,
  touchdownSeconds: touchdown,
  walkSpeed: walkSpeedValue,
  runSpeed: runSpeedValue,
);

/// Applies a deliberate half-turn (180 deg about Y) to the non-skeletal
/// ancestor. Joint local poses stay identical; world transforms rotate by a
/// half-turn.
void applyHalfTurn(LegacyModel model) {
  model.node('CharacterRoot').mutateLocalTransform((transform) {
    transform.rotateY(math.pi);
  });
}

double _round(double value, double step) {
  if (!value.isFinite) return value;
  final rounded = (value / step).roundToDouble() * step;
  return rounded == 0 ? 0 : rounded;
}

List<double> _roundList(List<double> values, double step) => [
  for (final value in values) _round(value, step),
];

Map<String, Object?> _jointSnapshot(Node node) {
  final translation = node.position;
  final rotation = node.rotation;
  final scale = node.scale;
  return {
    't': _roundList([translation.x, translation.y, translation.z], 1e-9),
    'r': _roundList([rotation.x, rotation.y, rotation.z, rotation.w], 1e-9),
    's': _roundList([scale.x, scale.y, scale.z], 1e-9),
  };
}

List<double> _worldSnapshot(Node node) =>
    _roundList(List<double>.from(node.globalTransform.storage), 1e-9);

Map<String, Object?> captureSample(
  LegacyModel model,
  LocomotionMixer mixer, {
  required int? tick,
  required double time,
  required String stage,
}) => {
  'tick': tick,
  'time': _round(time, 1e-9),
  'stage': stage,
  'phase': _round(mixer.phase, 1e-12),
  'plantedLeft': mixer.planted(left: true),
  'plantedRight': mixer.planted(left: false),
  'joints': {
    for (final name in jointOrder) name: _jointSnapshot(model.node(name)),
  },
  'world': {
    for (final name in worldProbeJoints) name: _worldSnapshot(model.node(name)),
  },
};

Future<Map<String, Object?>> runStagedScenario({
  required LegacyModel model,
  required LocomotionMixer mixer,
  required List<LegacyStage> stages,
  int advanceRepeats = 1,
  int sampleStride = defaultSampleStride,
}) async {
  final samples = <Map<String, Object?>>[];
  mixer.apply();
  samples.add(captureSample(model, mixer, tick: 0, time: 0, stage: 'initial'));
  final total = totalTicks(stages);
  var tick = 0;
  for (final stage in stages) {
    for (var local = 0; local < stage.ticks; local++) {
      tick++;
      final input = stage.inputAt(local);
      for (var repeat = 0; repeat < advanceRepeats; repeat++) {
        mixer.advance(
          simulationDt,
          speed: input.speed,
          anticipation: input.anticipation,
          flight: input.flight,
        );
      }
      final isBoundary = local == stage.ticks - 1 || tick == total;
      if (tick % sampleStride == 0 || isBoundary) {
        mixer.apply();
        samples.add(
          captureSample(
            model,
            mixer,
            tick: tick,
            time: tick * simulationDt,
            stage: stage.name,
          ),
        );
      }
    }
  }
  mixer.reset();
  mixer.apply();
  final resetSample = captureSample(
    model,
    mixer,
    tick: null,
    time: total * simulationDt,
    stage: 'reset',
  );
  return {'samples': samples, 'resetSample': resetSample};
}

Map<String, Object?> _captureError(
  String id,
  String input,
  void Function() action,
) {
  try {
    action();
    return {
      'id': id,
      'input': input,
      'threw': false,
      'type': null,
      'message': null,
    };
  } catch (error) {
    return {
      'id': id,
      'input': input,
      'threw': true,
      'type': error.runtimeType.toString(),
      'message': error.toString(),
    };
  }
}

Gait _walkWith({double? stride, double? stance}) => (
  name: 'Walk',
  strideMetres: stride ?? defaultWalk.strideMetres,
  stanceFraction: stance ?? defaultWalk.stanceFraction,
);

Gait _runWith({double? stride, double? stance}) => (
  name: 'Run',
  strideMetres: stride ?? defaultRun.strideMetres,
  stanceFraction: stance ?? defaultRun.stanceFraction,
);

Future<List<Map<String, Object?>>> collectLegacyErrorCases() async {
  final model = await loadCpuModel();
  final zeroDurationBytes = File(zeroDurationFixturePath).readAsBytesSync();
  final zeroDurationRoot = await Node.fromGlbBytes(zeroDurationBytes);
  final zeroDurationModel = LegacyModel.fromRoot(zeroDurationRoot);
  final mixer = createMixer(model);
  final cases = <Map<String, Object?>>[
    _captureError(
      'missing_idle',
      "idle: 'MissingIdle'",
      () => createMixer(model, idle: 'MissingIdle'),
    ),
    _captureError(
      'missing_walk',
      "walk.name: 'MissingWalk'",
      () => createMixer(
        model,
        walk: (name: 'MissingWalk', strideMetres: 1.77, stanceFraction: 0.55),
      ),
    ),
    _captureError(
      'missing_run',
      "run.name: 'MissingRun'",
      () => createMixer(
        model,
        run: (name: 'MissingRun', strideMetres: 2.79, stanceFraction: 0.28),
      ),
    ),
    _captureError(
      'missing_jump',
      "jump: 'MissingJump'",
      () => createMixer(model, jump: 'MissingJump'),
    ),
    _captureError(
      'duplicate_clip_walk_idle',
      "idle: 'Idle', walk.name: 'Idle'",
      () => createMixer(
        model,
        walk: (name: 'Idle', strideMetres: 1.77, stanceFraction: 0.55),
      ),
    ),
    _captureError(
      'duplicate_clip_run_walk',
      "walk.name: 'Walk', run.name: 'Walk'",
      () => createMixer(
        model,
        run: (name: 'Walk', strideMetres: 2.79, stanceFraction: 0.28),
      ),
    ),
    _captureError(
      'duplicate_clip_jump_idle',
      "idle: 'Idle', jump: 'Idle'",
      () => createMixer(model, jump: 'Idle'),
    ),
    _captureError(
      'zero_duration_clip',
      'fixture zero_duration_clips.glb (Idle endTime 0)',
      () => createMixer(zeroDurationModel),
    ),
    _captureError(
      'nonfinite_dt_nan',
      'advance(double.nan, speed: 0)',
      () => mixer.advance(double.nan, speed: 0),
    ),
    _captureError(
      'nonfinite_dt_infinity',
      'advance(double.infinity, speed: 0)',
      () => mixer.advance(double.infinity, speed: 0),
    ),
    _captureError(
      'nonfinite_speed_nan',
      'advance(dt, speed: double.nan)',
      () => mixer.advance(simulationDt, speed: double.nan),
    ),
    _captureError(
      'nonfinite_speed_infinity',
      'advance(dt, speed: double.infinity)',
      () => mixer.advance(simulationDt, speed: double.infinity),
    ),
    _captureError(
      'nonfinite_anticipation_nan',
      'advance(dt, speed: 0, anticipation: double.nan)',
      () => mixer.advance(simulationDt, speed: 0, anticipation: double.nan),
    ),
    _captureError(
      'nonfinite_flight_nan',
      'advance(dt, speed: 0, flight: double.nan)',
      () => mixer.advance(simulationDt, speed: 0, flight: double.nan),
    ),
    _captureError(
      'negative_speed',
      'advance(dt, speed: -0.1)',
      () => mixer.advance(simulationDt, speed: -0.1),
    ),
    _captureError(
      'zero_dt',
      'advance(0, speed: 0)',
      () => mixer.advance(0, speed: 0),
    ),
    _captureError(
      'negative_dt',
      'advance(-dt, speed: 0)',
      () => mixer.advance(-simulationDt, speed: 0),
    ),
    _captureError(
      'invalid_gait_walk_stride_zero',
      'walk.strideMetres: 0',
      () => createMixer(model, walk: _walkWith(stride: 0)),
    ),
    _captureError(
      'invalid_gait_walk_stride_negative',
      'walk.strideMetres: -1.77',
      () => createMixer(model, walk: _walkWith(stride: -1.77)),
    ),
    _captureError(
      'invalid_gait_walk_stride_nan',
      'walk.strideMetres: double.nan',
      () => createMixer(model, walk: _walkWith(stride: double.nan)),
    ),
    _captureError(
      'invalid_gait_walk_stance_zero',
      'walk.stanceFraction: 0',
      () => createMixer(model, walk: _walkWith(stance: 0)),
    ),
    _captureError(
      'invalid_gait_walk_stance_one',
      'walk.stanceFraction: 1',
      () => createMixer(model, walk: _walkWith(stance: 1)),
    ),
    _captureError(
      'invalid_gait_walk_stance_gt_one',
      'walk.stanceFraction: 1.2',
      () => createMixer(model, walk: _walkWith(stance: 1.2)),
    ),
    _captureError(
      'invalid_gait_walk_stance_nan',
      'walk.stanceFraction: double.nan',
      () => createMixer(model, walk: _walkWith(stance: double.nan)),
    ),
    _captureError(
      'invalid_gait_run_stride_nan',
      'run.strideMetres: double.nan',
      () => createMixer(model, run: _runWith(stride: double.nan)),
    ),
    _captureError(
      'invalid_gait_run_stance_zero',
      'run.stanceFraction: 0',
      () => createMixer(model, run: _runWith(stance: 0)),
    ),
    _captureError(
      'invalid_speeds_walk_zero',
      'walkSpeed: 0',
      () => createMixer(model, walkSpeedValue: 0),
    ),
    _captureError(
      'invalid_speeds_run_equal_walk',
      'runSpeed == walkSpeed',
      () => createMixer(model, runSpeedValue: walkSpeed),
    ),
    _captureError(
      'invalid_speeds_run_less_than_walk',
      'runSpeed < walkSpeed',
      () => createMixer(model, runSpeedValue: 1.0),
    ),
    _captureError(
      'invalid_speeds_walk_nan',
      'walkSpeed: double.nan',
      () => createMixer(model, walkSpeedValue: double.nan),
    ),
    _captureError(
      'invalid_speeds_run_infinite',
      'runSpeed: double.infinity',
      () => createMixer(model, runSpeedValue: double.infinity),
    ),
    _captureError(
      'invalid_jump_takeoff_zero',
      'takeoffSeconds: 0',
      () => createMixer(model, takeoff: 0),
    ),
    _captureError(
      'invalid_jump_takeoff_negative',
      'takeoffSeconds: -0.1',
      () => createMixer(model, takeoff: -0.1),
    ),
    _captureError(
      'invalid_jump_takeoff_nan',
      'takeoffSeconds: double.nan',
      () => createMixer(model, takeoff: double.nan),
    ),
    _captureError(
      'invalid_jump_touchdown_equal_takeoff',
      'touchdownSeconds == takeoffSeconds',
      () => createMixer(model, touchdown: takeoffSeconds),
    ),
    _captureError(
      'invalid_jump_touchdown_less_takeoff',
      'touchdownSeconds < takeoffSeconds',
      () => createMixer(model, touchdown: 0.2),
    ),
    _captureError(
      'invalid_jump_touchdown_at_duration',
      'touchdownSeconds == jump duration (1.5)',
      () => createMixer(model, touchdown: 1.5),
    ),
    _captureError(
      'invalid_jump_touchdown_past_duration',
      'touchdownSeconds > jump duration',
      () => createMixer(model, touchdown: 2.0),
    ),
    _captureError(
      'invalid_jump_touchdown_nan',
      'touchdownSeconds: double.nan',
      () => createMixer(model, touchdown: double.nan),
    ),
  ];
  return cases;
}

/// Builds the replay content (samples, reset, ledge drop and error cases).
/// Optional mutations exist only for the named regression tests.
Future<Map<String, Object?>> replayLegacyBaseline({
  int advanceRepeats = 1,
  double? touchdownOverride,
  bool halfTurn = false,
  bool includeLedge = true,
  bool includeErrors = true,
}) async {
  final model = await loadCpuModel();
  if (halfTurn) applyHalfTurn(model);
  final mixer = createMixer(
    model,
    touchdown: touchdownOverride ?? touchdownSeconds,
  );
  final main = await runStagedScenario(
    model: model,
    mixer: mixer,
    stages: mainStages,
    advanceRepeats: advanceRepeats,
  );
  final trace = <String, Object?>{
    'stages': [for (final stage in mainStages) stage.toJson()],
    'samples': main['samples'],
    'resetSample': main['resetSample'],
  };
  if (includeLedge) {
    final ledgeModel = await loadCpuModel();
    final ledgeMixer = createMixer(ledgeModel);
    final ledge = await runStagedScenario(
      model: ledgeModel,
      mixer: ledgeMixer,
      stages: ledgeDropStages,
    );
    trace['ledgeDrop'] = {
      'stages': [for (final stage in ledgeDropStages) stage.toJson()],
      'samples': ledge['samples'],
      'resetSample': ledge['resetSample'],
    };
  }
  if (includeErrors) {
    trace['errorCases'] = await collectLegacyErrorCases();
  }
  return trace;
}

Future<Map<String, Object?>> buildBaselineTrace() async {
  final content = await replayLegacyBaseline();
  final fixtureBytes = File(cpuFixturePath).readAsBytesSync();
  String gitHead = 'unknown';
  try {
    final result = Process.runSync('git', ['rev-parse', 'HEAD']);
    if (result.exitCode == 0) {
      gitHead = (result.stdout as String).trim();
    }
  } catch (_) {
    gitHead = 'unknown';
  }
  return {
    'schemaVersion': 1,
    'story': 'SL-001',
    'description':
        'Pre-refactor baseline trace for LocomotionMixer recorded from the '
        'production public API against test/fixtures/assets/'
        'tiny_character_cpu.glb.',
    'recordedAgainst': {
      'library': libraryPath,
      'librarySha256': _sha256File(libraryPath),
      'fixture': cpuFixturePath,
      'fixtureSha256': _sha256Hex(fixtureBytes),
      'gitHead': gitHead,
    },
    'environment': {
      'simulationRateHz': 120,
      'simulationDt': simulationDt,
      'sampleStrideTicks': defaultSampleStride,
      'renderRateHzAtSampleStride': 120 / defaultSampleStride,
      'mixer': {
        'idle': 'Idle',
        'walk': {
          'name': defaultWalk.name,
          'strideMetres': defaultWalk.strideMetres,
          'stanceFraction': defaultWalk.stanceFraction,
        },
        'run': {
          'name': defaultRun.name,
          'strideMetres': defaultRun.strideMetres,
          'stanceFraction': defaultRun.stanceFraction,
        },
        'jump': 'Jump',
        'takeoffSeconds': takeoffSeconds,
        'touchdownSeconds': touchdownSeconds,
        'walkSpeed': walkSpeed,
        'runSpeed': runSpeed,
      },
      'tolerance': {'phase': 1e-11, 'transforms': 5e-9},
    },
    'jointOrder': jointOrder,
    'worldProbeJoints': worldProbeJoints,
    ...content,
  };
}

String _sha256Hex(List<int> bytes) => sha256Hex(bytes);

String _sha256File(String path) => sha256Hex(File(path).readAsBytesSync());

/// Decodes a committed trace file.
Map<String, Object?> loadBaselineTrace() {
  final decoded = jsonDecode(File(baselineTracePath).readAsStringSync());
  return (decoded as Map).cast<String, Object?>();
}

final class LegacyComparison {
  LegacyComparison(this.failedChecks, this.details);
  final Set<String> failedChecks;
  final List<String> details;
  bool get passed => failedChecks.isEmpty;
}

Map<String, Object?> _asMap(Object? value) =>
    (value as Map).cast<String, Object?>();

List<Object?> _asList(Object? value) => (value as List).cast<Object?>();

double _num(Object? value) => (value as num).toDouble();

bool _rotationsEquivalent(
  List<double> expected,
  List<double> actual,
  double tolerance,
) {
  var direct = 0.0;
  var negated = 0.0;
  for (var i = 0; i < 4; i++) {
    direct = math.max(direct, (expected[i] - actual[i]).abs());
    negated = math.max(negated, (expected[i] + actual[i]).abs());
  }
  return math.min(direct, negated) <= tolerance;
}

bool _closeLists(List<double> expected, List<double> actual, double tolerance) {
  if (expected.length != actual.length) return false;
  for (var i = 0; i < expected.length; i++) {
    if (!expected[i].isFinite || !actual[i].isFinite) return false;
    if ((expected[i] - actual[i]).abs() > tolerance) return false;
  }
  return true;
}

bool _isHalfTurnWorld(
  List<double> expected,
  List<double> actual,
  double tolerance,
) {
  // Column-major 4x4. Rotation part of Actual == Ry(pi) * Rotation(expected),
  // i.e. rows 0 and 2 of the 3x3 rotation negated. Translation differs because
  // the half-turn pivots around the non-skeletal ancestor's origin.
  const rowSign = [-1.0, 1.0, -1.0];
  for (var column = 0; column < 3; column++) {
    for (var row = 0; row < 3; row++) {
      final expectedValue = expected[column * 4 + row] * rowSign[row];
      if ((expectedValue - actual[column * 4 + row]).abs() > tolerance) {
        return false;
      }
    }
  }
  return true;
}

LegacyComparison compareLegacyReplay(
  Map<String, Object?> expected,
  Map<String, Object?> actual, {
  double phaseTolerance = 1e-11,
  double transformTolerance = 5e-9,
}) {
  final failed = <String>{};
  final details = <String>[];

  final detailCounts = <String, int>{};
  void fail(String id, String detail) {
    failed.add(id);
    final count = detailCounts[id] ?? 0;
    if (count < 12) {
      details.add('$id: $detail');
      detailCounts[id] = count + 1;
    }
  }

  void compareSamples(
    List<Object?> expectedSamples,
    List<Object?> actualSamples, {
    required String prefix,
  }) {
    final expectedTicks = [
      for (final sample in expectedSamples) _asMap(sample)['tick'],
    ];
    final actualTicks = [
      for (final sample in actualSamples) _asMap(sample)['tick'],
    ];
    String named(String id) => prefix.isEmpty ? id : '$prefix$id';
    if (expectedTicks.length != actualTicks.length) {
      fail(
        named('sampleSequence'),
        'sample count ${expectedTicks.length} != ${actualTicks.length}',
      );
    }
    for (var i = 0; i < actualTicks.length - 1; i++) {
      if (actualTicks[i] != null && actualTicks[i] == actualTicks[i + 1]) {
        fail(named('doubleSample'), 'duplicate sample tick ${actualTicks[i]}');
      }
    }
    var phaseMismatch = false;
    final mismatchStages = <String>{};
    final worldMismatchPairs = <(List<double>, List<double>)>[];
    var localMismatch = false;
    var worldMismatch = false;
    final count = math.min(expectedSamples.length, actualSamples.length);
    for (var i = 0; i < count; i++) {
      final expectedSample = _asMap(expectedSamples[i]);
      final actualSample = _asMap(actualSamples[i]);
      final expectedTick = expectedSample['tick'];
      final actualTick = actualSample['tick'];
      final expectedStage = expectedSample['stage'] as String? ?? '';
      final actualStage = actualSample['stage'] as String? ?? '';
      if (expectedTick != actualTick || expectedStage != actualStage) {
        fail(
          named('sampleSequence'),
          'sample $i tick/stage expected $expectedTick/$expectedStage '
          'actual $actualTick/$actualStage',
        );
      }
      final expectedPhase = _num(expectedSample['phase']);
      final actualPhase = _num(actualSample['phase']);
      if (!actualPhase.isFinite ||
          (expectedPhase - actualPhase).abs() > phaseTolerance) {
        phaseMismatch = true;
        fail(
          named('phase'),
          'sample $i tick $actualTick expected $expectedPhase actual '
          '$actualPhase',
        );
        fail(
          named('doubleSample'),
          'phase drift at tick $actualTick indicates double sampling',
        );
      }
      final expectedLeft = expectedSample['plantedLeft'] as bool;
      final expectedRight = expectedSample['plantedRight'] as bool;
      final actualLeft = actualSample['plantedLeft'] as bool;
      final actualRight = actualSample['plantedRight'] as bool;
      if (expectedLeft != actualLeft || expectedRight != actualRight) {
        fail(
          named('planted'),
          'sample $i tick $actualTick planted expected '
          '$expectedLeft/$expectedRight actual $actualLeft/$actualRight',
        );
        if (expectedLeft != expectedRight &&
            actualLeft == expectedRight &&
            actualRight == expectedLeft) {
          fail(
            named('swappedLeftRightMarker'),
            'sample $i tick $actualTick left/right markers swapped',
          );
        }
      }
      final expectedJoints = _asMap(expectedSample['joints']);
      final actualJoints = _asMap(actualSample['joints']);
      for (final joint in jointOrder) {
        final expectedJoint = _asMap(expectedJoints[joint]);
        final actualJoint = _asMap(actualJoints[joint]);
        final translation = _asList(
          expectedJoint['t'],
        ).map(_num).toList(growable: false);
        final actualTranslation = _asList(
          actualJoint['t'],
        ).map(_num).toList(growable: false);
        final expectedRotation = _asList(
          expectedJoint['r'],
        ).map(_num).toList(growable: false);
        final actualRotation = _asList(
          actualJoint['r'],
        ).map(_num).toList(growable: false);
        final expectedScale = _asList(
          expectedJoint['s'],
        ).map(_num).toList(growable: false);
        final actualScale = _asList(
          actualJoint['s'],
        ).map(_num).toList(growable: false);
        if (!_closeLists(translation, actualTranslation, transformTolerance) ||
            !_rotationsEquivalent(
              expectedRotation,
              actualRotation,
              transformTolerance,
            ) ||
            !_closeLists(expectedScale, actualScale, transformTolerance)) {
          localMismatch = true;
          fail(
            named('localTransforms'),
            'joint $joint differs at tick $actualTick',
          );
        }
      }
      final expectedWorld = _asMap(expectedSample['world']);
      final actualWorld = _asMap(actualSample['world']);
      for (final joint in worldProbeJoints) {
        final expectedMatrix = _asList(
          expectedWorld[joint],
        ).map(_num).toList(growable: false);
        final actualMatrix = _asList(
          actualWorld[joint],
        ).map(_num).toList(growable: false);
        if (!_closeLists(expectedMatrix, actualMatrix, transformTolerance)) {
          worldMismatch = true;
          worldMismatchPairs.add((expectedMatrix, actualMatrix));
          mismatchStages.add(expectedStage);
          fail(
            named('worldTransforms'),
            'joint $joint differs at tick $actualTick stage $expectedStage',
          );
        }
      }
    }
    if (worldMismatch &&
        !localMismatch &&
        worldMismatchPairs.isNotEmpty &&
        worldMismatchPairs.every(
          (pair) => _isHalfTurnWorld(pair.$1, pair.$2, transformTolerance * 10),
        )) {
      fail(
        named('halfTurn'),
        'world transforms differ from baseline by a 180 degree Y half-turn '
        'while local joint transforms match',
      );
    }
    if (!phaseMismatch && (localMismatch || worldMismatch)) {
      final order = [
        for (final sample in expectedSamples)
          _asMap(sample)['stage'] as String? ?? '',
      ];
      final firstOrder = <String>[];
      for (final stage in order) {
        if (!firstOrder.contains(stage)) firstOrder.add(stage);
      }
      String? earliest;
      for (final stage in firstOrder) {
        if (mismatchStages.contains(stage)) {
          earliest = stage;
          break;
        }
      }
      if (earliest != null &&
          const {'flight', 'landing', 'stop', 'reset'}.contains(earliest)) {
        fail(
          named('landingTime'),
          'mismatch starts at jump-related stage "$earliest" while earlier '
          'stages match',
        );
      }
    }
  }

  compareSamples(
    _asList(expected['samples']),
    _asList(actual['samples']),
    prefix: '',
  );
  if (expected['resetSample'] != null && actual['resetSample'] != null) {
    compareSamples(
      [_asMap(expected['resetSample'])],
      [_asMap(actual['resetSample'])],
      prefix: 'reset.',
    );
  }
  final expectedLedge = expected['ledgeDrop'];
  final actualLedge = actual['ledgeDrop'];
  if (expectedLedge != null && actualLedge != null) {
    compareSamples(
      _asList(_asMap(expectedLedge)['samples']),
      _asList(_asMap(actualLedge)['samples']),
      prefix: 'ledge.',
    );
  } else if (expectedLedge != null) {
    fail('ledgeDrop', 'actual trace is missing ledgeDrop samples');
  }
  final expectedErrors = expected['errorCases'];
  final actualErrors = actual['errorCases'];
  if (expectedErrors != null && actualErrors != null) {
    final expectedById = {
      for (final entry in _asList(expectedErrors))
        _asMap(entry)['id'] as String: _asMap(entry),
    };
    final actualById = {
      for (final entry in _asList(actualErrors))
        _asMap(entry)['id'] as String: _asMap(entry),
    };
    if (expectedById.keys.join(',') != actualById.keys.join(',')) {
      fail('errorCases', 'error case IDs differ from baseline');
    }
    for (final id in expectedById.keys) {
      final expectedCase = expectedById[id]!;
      final actualCase = actualById[id];
      if (actualCase == null) {
        fail('errorCases', 'missing error case $id');
        continue;
      }
      if (expectedCase['threw'] != actualCase['threw'] ||
          expectedCase['type'] != actualCase['type'] ||
          expectedCase['message'] != actualCase['message']) {
        fail(
          'errorCases',
          '$id expected ${expectedCase['type']}:${expectedCase['message']} '
              'actual ${actualCase['type']}:${actualCase['message']}',
        );
      }
    }
  } else if (expectedErrors != null) {
    fail('errorCases', 'actual trace is missing errorCases');
  }
  return LegacyComparison(failed, details);
}
