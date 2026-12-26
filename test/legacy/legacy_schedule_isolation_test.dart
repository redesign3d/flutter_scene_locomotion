import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

import 'legacy_harness.dart';

List<LegacyInput> _expandInputs(List<LegacyStage> stages) => [
  for (final stage in stages)
    for (var local = 0; local < stage.ticks; local++) stage.inputAt(local),
];

LegacyInput _scriptInput(int tick) {
  if (tick <= 60) return const LegacyInput(0, 0, null);
  if (tick <= 180) return const LegacyInput(walkSpeed, 0, null);
  if (tick <= 240) return const LegacyInput(runSpeed, 0, null);
  if (tick <= 264) {
    return LegacyInput(0, (tick - 240) / 24, null);
  }
  if (tick <= 324) {
    return LegacyInput(2.0, 0, (tick - 264) / 59);
  }
  if (tick <= 384) return const LegacyInput(0.5, 0, null);
  return const LegacyInput(0, 0, null);
}

Future<List<Map<String, Object?>>> _runRenderSchedule(int renderHz) async {
  final model = await loadCpuModel();
  final mixer = createMixer(model);
  final inputs = _expandInputs(mainStages);
  final intervalTicks = 120 ~/ renderHz;
  expect(120 % renderHz, 0);
  final records = <Map<String, Object?>>[];
  mixer.apply();
  records.add(captureSample(model, mixer, tick: 0, time: 0, stage: 'render'));
  var tick = 0;
  for (final input in inputs) {
    tick++;
    mixer.advance(
      simulationDt,
      speed: input.speed,
      anticipation: input.anticipation,
      flight: input.flight,
    );
    if (tick % intervalTicks == 0 || tick == inputs.length) {
      mixer.apply();
      records.add(
        captureSample(
          model,
          mixer,
          tick: tick,
          time: tick * simulationDt,
          stage: 'render',
        ),
      );
    }
  }
  return records;
}

Map<String, Object?> _asMap(Object? value) =>
    (value as Map).cast<String, Object?>();

double _num(Object? value) => (value as num).toDouble();

bool _closeList(
  List<Object?> expected,
  List<Object?> actual,
  double tolerance,
) {
  if (expected.length != actual.length) return false;
  for (var i = 0; i < expected.length; i++) {
    if ((_num(expected[i]) - _num(actual[i])).abs() > tolerance) return false;
  }
  return true;
}

bool _closeRotation(
  List<Object?> expected,
  List<Object?> actual,
  double tolerance,
) {
  var direct = 0.0;
  var negated = 0.0;
  for (var i = 0; i < 4; i++) {
    direct = math.max(direct, (_num(expected[i]) - _num(actual[i])).abs());
    negated = math.max(negated, (_num(expected[i]) + _num(actual[i])).abs());
  }
  return math.min(direct, negated) <= tolerance;
}

void _expectSameCapture(
  Map<String, Object?> expected,
  Map<String, Object?> actual, {
  required String reason,
  double tolerance = 1e-12,
}) {
  expect(actual['phase'], expected['phase'], reason: '$reason: phase');
  expect(
    actual['plantedLeft'],
    expected['plantedLeft'],
    reason: '$reason: left',
  );
  expect(
    actual['plantedRight'],
    expected['plantedRight'],
    reason: '$reason: right',
  );
  final expectedJoints = _asMap(expected['joints']);
  final actualJoints = _asMap(actual['joints']);
  for (final joint in jointOrder) {
    final e = _asMap(expectedJoints[joint]);
    final a = _asMap(actualJoints[joint]);
    expect(
      _closeList(e['t'] as List, a['t'] as List, tolerance),
      isTrue,
      reason: '$reason: $joint translation',
    );
    expect(
      _closeRotation(e['r'] as List, a['r'] as List, tolerance),
      isTrue,
      reason: '$reason: $joint rotation',
    );
    expect(
      _closeList(e['s'] as List, a['s'] as List, tolerance),
      isTrue,
      reason: '$reason: $joint scale',
    );
  }
  final expectedWorld = _asMap(expected['world']);
  final actualWorld = _asMap(actual['world']);
  for (final joint in worldProbeJoints) {
    expect(
      _closeList(
        expectedWorld[joint] as List,
        actualWorld[joint] as List,
        tolerance,
      ),
      isTrue,
      reason: '$reason: $joint world matrix',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SL-001 render schedule and isolation invariants', () {
    test('30 Hz and 60 Hz render schedules with identical fixed inputs produce '
        'identical phase, plant flags and final transforms', () async {
      final schedule30 = await _runRenderSchedule(30);
      final schedule60 = await _runRenderSchedule(60);
      final scenarioTicks = totalTicks(mainStages);
      expect(schedule30.length, scenarioTicks ~/ 4 + 1);
      expect(schedule60.length, scenarioTicks ~/ 2 + 1);
      final byTick60 = {
        for (final record in schedule60) record['tick'] as int: record,
      };
      for (final record30 in schedule30) {
        final tick = record30['tick'] as int;
        final record60 = byTick60[tick];
        expect(
          record60,
          isNotNull,
          reason: '60 Hz schedule must include every 30 Hz render tick $tick',
        );
        _expectSameCapture(
          record30,
          record60!,
          reason: 'tick $tick (30 Hz vs 60 Hz)',
        );
      }
      final final30 = schedule30.last;
      final final60 = schedule60.last;
      expect(final30['tick'], scenarioTicks);
      expect(final60['tick'], scenarioTicks);
      _expectSameCapture(final30, final60, reason: 'final skeletal transforms');
    });

    test(
      'two mixers on distinct models leave each other clocks and transforms untouched',
      () async {
        const aTicks = 360;
        const bTicks = 180;

        final soloAModel = await loadCpuModel();
        final soloAMixer = createMixer(soloAModel);
        soloAMixer.apply();
        for (var tick = 1; tick <= aTicks; tick++) {
          final input = _scriptInput(tick);
          soloAMixer.advance(
            simulationDt,
            speed: input.speed,
            anticipation: input.anticipation,
            flight: input.flight,
          );
          soloAMixer.apply();
        }
        final soloAFinal = captureSample(
          soloAModel,
          soloAMixer,
          tick: aTicks,
          time: aTicks * simulationDt,
          stage: 'soloA',
        );

        final soloBModel = await loadCpuModel();
        final soloBMixer = createMixer(soloBModel);
        soloBMixer.apply();
        for (var tick = 1; tick <= bTicks; tick++) {
          final input = _scriptInput(tick);
          soloBMixer.advance(
            simulationDt,
            speed: input.speed,
            anticipation: input.anticipation,
            flight: input.flight,
          );
          soloBMixer.apply();
        }
        final soloBFinal = captureSample(
          soloBModel,
          soloBMixer,
          tick: bTicks,
          time: bTicks * simulationDt,
          stage: 'soloB',
        );

        final aModel = await loadCpuModel();
        final bModel = await loadCpuModel();
        expect(identical(aModel.root, bModel.root), isFalse);
        final aMixer = createMixer(aModel);
        final bMixer = createMixer(bModel);
        aMixer.apply();
        bMixer.apply();
        final bInitial = captureSample(
          bModel,
          bMixer,
          tick: 0,
          time: 0,
          stage: 'initial',
        );

        Map<String, Object?>? bAfterFinish;
        for (var tick = 1; tick <= aTicks; tick++) {
          final input = _scriptInput(tick);
          aMixer.advance(
            simulationDt,
            speed: input.speed,
            anticipation: input.anticipation,
            flight: input.flight,
          );
          aMixer.apply();
          if (tick <= bTicks) {
            bMixer.advance(
              simulationDt,
              speed: input.speed,
              anticipation: input.anticipation,
              flight: input.flight,
            );
            bMixer.apply();
          }
          if (tick == bTicks) {
            bAfterFinish = captureSample(
              bModel,
              bMixer,
              tick: bTicks,
              time: bTicks * simulationDt,
              stage: 'bFinished',
            );
          }
        }
        final aFinal = captureSample(
          aModel,
          aMixer,
          tick: aTicks,
          time: aTicks * simulationDt,
          stage: 'interleavedA',
        );
        final bFinal = captureSample(
          bModel,
          bMixer,
          tick: bTicks,
          time: bTicks * simulationDt,
          stage: 'interleavedB',
        );

        _expectSameCapture(
          soloAFinal,
          aFinal,
          reason: 'mixer A unaffected by mixer B',
        );
        _expectSameCapture(
          soloBFinal,
          bFinal,
          reason: 'mixer B unaffected by mixer A',
        );
        expect(bAfterFinish, isNotNull);
        // After B finished, A runs 180 more steps; B's state and transforms
        // must stay untouched.
        _expectSameCapture(
          bAfterFinish!,
          bFinal,
          reason: 'B untouched while A steps alone',
        );
        expect(bFinal['phase'], bAfterFinish['phase']);
        expect(
          bInitial['joints'],
          isNot(equals(bAfterFinish['joints'])),
          reason: 'mixer B did animate its own model independently',
        );
        expect(
          aFinal['joints'],
          isNot(equals(bInitial['joints'])),
          reason: 'mixer A did animate its own model',
        );
      },
    );

    test(
      'clean checkout runs without external checkouts or private app deps',
      () {
        const forbidden =
            'light'
            'veil';
        const hostPathMarker =
            '/us'
            'ers/';
        final pubspec = File('pubspec.yaml').readAsStringSync().toLowerCase();
        expect(pubspec, isNot(contains(forbidden)));
        expect(
          RegExp(r'^\s*(path|git):', multiLine: true).hasMatch(pubspec),
          isFalse,
          reason: 'no path/git dependency may point at another checkout',
        );

        for (final root in ['tool/fixtures', 'test/legacy', 'test/fixtures']) {
          final directory = Directory(root);
          expect(directory.existsSync(), isTrue, reason: root);
          for (final entity in directory.listSync(recursive: true)) {
            if (entity is! File) continue;
            final relative = entity.path.replaceAll('\\', '/');
            if (!relative.endsWith('.dart') &&
                !relative.endsWith('.json') &&
                !relative.endsWith('.glb')) {
              continue;
            }
            if (relative.endsWith('.glb')) {
              final bytes = entity.readAsBytesSync();
              final text = String.fromCharCodes(bytes);
              expect(
                text.toLowerCase().contains(forbidden),
                isFalse,
                reason: 'fixture $relative mentions the private app',
              );
              continue;
            }
            final content = entity.readAsStringSync().toLowerCase();
            expect(
              content,
              isNot(contains(forbidden)),
              reason: '$relative mentions the private app',
            );
            expect(
              content,
              isNot(contains(hostPathMarker)),
              reason: '$relative contains an absolute host path',
            );
          }
        }
      },
    );
  });
}
