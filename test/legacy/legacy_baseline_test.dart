import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/fixtures/sha256.dart';
import 'legacy_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SL-001 legacy baseline', () {
    test('committed baseline trace describes the frozen scenario', () {
      final trace = loadBaselineTrace();
      expect(trace['schemaVersion'], 1);
      expect(trace['story'], 'SL-001');

      final recorded = _asMap(trace['recordedAgainst']);
      expect(recorded['fixture'], cpuFixturePath);
      expect(
        recorded['fixtureSha256'],
        sha256Hex(File(cpuFixturePath).readAsBytesSync()),
      );
      expect((recorded['librarySha256'] as String).length, 64);

      final stages = _asMap(trace['environment']);
      expect(stages['simulationRateHz'], 120);
      expect(stages['sampleStrideTicks'], defaultSampleStride);

      final stageList = (trace['stages'] as List).cast<Map<String, Object?>>();
      expect(stageList.map((stage) => stage['name']).toList(), [
        'rest',
        'walk',
        'sprint',
        'windup',
        'flight',
        'landing',
        'stop',
      ]);
      expect(stageList.map((stage) => stage['mode']).toList(), [
        'constant',
        'constant',
        'constant',
        'anticipationRamp',
        'flightRamp',
        'constant',
        'constant',
      ]);

      final ledge = _asMap(trace['ledgeDrop']);
      final ledgeStages = (ledge['stages'] as List)
          .cast<Map<String, Object?>>();
      expect(ledgeStages.map((stage) => stage['name']).toList(), [
        'rest',
        'dropFlight',
        'landing',
        'stop',
      ]);
      expect(
        ledgeStages.any((stage) => stage['mode'] == 'anticipationRamp'),
        isFalse,
        reason: 'ledge drop must not have a windup',
      );
      expect(ledgeStages.map((stage) => stage['mode']), contains('flightRamp'));

      final samples = (trace['samples'] as List).cast<Map<String, Object?>>();
      expect(samples.first['tick'], 0);
      expect(samples.first['stage'], 'initial');
      expect(samples.first['phase'], 0.0);
      expect(samples.first['plantedLeft'], isTrue);
      expect(samples.first['plantedRight'], isTrue);
      final tickSet = samples.map((sample) => sample['tick']).toSet();
      final total = totalTicks(mainStages);
      expect(tickSet, contains(total));
      // Windup, flight and landing boundaries are captured.
      var cumulative = 0;
      for (final stage in mainStages) {
        cumulative += stage.ticks;
        expect(
          tickSet,
          contains(cumulative),
          reason: 'stage ${stage.name} end tick should be sampled',
        );
      }

      final flightSamples = samples.where(
        (sample) => sample['stage'] == 'flight',
      );
      expect(flightSamples, isNotEmpty);
      expect(
        flightSamples.every(
          (sample) =>
              sample['plantedLeft'] == false && sample['plantedRight'] == false,
        ),
        isTrue,
      );

      final reset = _asMap(trace['resetSample']);
      expect(reset['phase'], 0.0);
      expect(reset['plantedLeft'], isTrue);
      expect(reset['plantedRight'], isTrue);
      final initialJoints = _asMap(samples.first['joints']);
      final resetJoints = _asMap(reset['joints']);
      for (final joint in jointOrder) {
        expect(
          _asMap(resetJoints[joint])['t'],
          _asMap(initialJoints[joint])['t'],
          reason: '$joint translation returns to rest after reset',
        );
        expect(
          _asMap(resetJoints[joint])['r'],
          _asMap(initialJoints[joint])['r'],
          reason: '$joint rotation returns to rest after reset',
        );
        expect(
          _asMap(resetJoints[joint])['s'],
          _asMap(initialJoints[joint])['s'],
          reason: '$joint scale returns to rest after reset',
        );
      }
    });

    test(
      'production mixer replay matches the committed baseline trace',
      () async {
        final expected = loadBaselineTrace();
        final actual = await replayLegacyBaseline();
        final comparison = compareLegacyReplay(expected, actual);
        expect(
          comparison.passed,
          isTrue,
          reason: comparison.details.join('\n'),
        );
      },
    );

    test(
      'baseline captures finite poses and distinct rest/walk/sprint/air states',
      () async {
        final trace = loadBaselineTrace();
        final samples = (trace['samples'] as List).cast<Map<String, Object?>>();
        Map<String, Object?> sampleAtStage(String stage) =>
            samples.firstWhere((sample) => sample['stage'] == stage);

        final rest = sampleAtStage('rest');
        final walk = sampleAtStage('walk');
        final sprint = sampleAtStage('sprint');
        final windup = sampleAtStage('windup');
        final flight = sampleAtStage('flight');
        final landing = sampleAtStage('landing');
        final stop = sampleAtStage('stop');

        for (final sample in samples) {
          expect(_finite(sample['phase'] as num), isTrue);
          expect((sample['phase'] as num).toDouble(), inInclusiveRange(0, 1));
          final joints = _asMap(sample['joints']);
          for (final joint in jointOrder) {
            final entry = _asMap(joints[joint]);
            for (final key in ['t', 'r', 's']) {
              for (final value in (entry[key] as List).cast<num>()) {
                expect(value.isFinite, isTrue, reason: '$joint.$key finite');
              }
            }
          }
        }

        Map<String, Object?> jointState(
          Map<String, Object?> sample,
          String joint,
        ) => _asMap(_asMap(sample['joints'])[joint]);

        // The walk/sprint and jump stages produce different skeletal poses.
        expect(
          jointState(walk, 'LeftUpperLeg'),
          isNot(equals(jointState(rest, 'LeftUpperLeg'))),
        );
        expect(
          jointState(sprint, 'LeftUpperLeg'),
          isNot(equals(jointState(walk, 'LeftUpperLeg'))),
        );
        expect(
          jointState(windup, 'Hips'),
          isNot(equals(jointState(rest, 'Hips'))),
        );
        expect(
          jointState(flight, 'Hips'),
          isNot(equals(jointState(rest, 'Hips'))),
        );
        expect(
          jointState(landing, 'LeftLowerLeg'),
          isNot(equals(jointState(rest, 'LeftLowerLeg'))),
        );
        expect(
          jointState(stop, 'Hips'),
          isNot(equals(jointState(rest, 'Hips'))),
        );
        expect((rest['phase'] as num).toDouble(), 0.0);
        expect((walk['phase'] as num).toDouble(), greaterThan(0));
        expect(
          (sprint['phase'] as num).toDouble(),
          isNot(equals(walk['phase'])),
        );
        expect(flight['plantedLeft'], isFalse);
        expect(flight['plantedRight'], isFalse);
        expect(landing['plantedRight'], isTrue);
      },
    );

    test('baseline error cases cover every contract validation family', () {
      final trace = loadBaselineTrace();
      final errorCases = (trace['errorCases'] as List)
          .cast<Map<String, Object?>>();
      final byId = {for (final entry in errorCases) entry['id']: entry};
      for (final entry in errorCases) {
        expect(
          entry['threw'],
          isTrue,
          reason: 'baseline case ${entry['id']} must throw',
        );
        expect(entry['type'], isNotNull);
        expect(entry['message'], isNotNull);
      }
      expect(
        byId.keys,
        containsAll([
          'missing_idle',
          'missing_walk',
          'missing_run',
          'missing_jump',
          'duplicate_clip_walk_idle',
          'duplicate_clip_run_walk',
          'duplicate_clip_jump_idle',
          'zero_duration_clip',
          'nonfinite_dt_nan',
          'nonfinite_dt_infinity',
          'nonfinite_speed_nan',
          'nonfinite_speed_infinity',
          'nonfinite_anticipation_nan',
          'nonfinite_flight_nan',
          'negative_speed',
          'zero_dt',
          'negative_dt',
          'invalid_gait_walk_stride_zero',
          'invalid_gait_walk_stride_negative',
          'invalid_gait_walk_stride_nan',
          'invalid_gait_walk_stance_zero',
          'invalid_gait_walk_stance_one',
          'invalid_gait_walk_stance_gt_one',
          'invalid_gait_walk_stance_nan',
          'invalid_gait_run_stride_nan',
          'invalid_gait_run_stance_zero',
          'invalid_speeds_walk_zero',
          'invalid_speeds_run_equal_walk',
          'invalid_speeds_run_less_than_walk',
          'invalid_speeds_walk_nan',
          'invalid_speeds_run_infinite',
          'invalid_jump_takeoff_zero',
          'invalid_jump_takeoff_negative',
          'invalid_jump_takeoff_nan',
          'invalid_jump_touchdown_equal_takeoff',
          'invalid_jump_touchdown_less_takeoff',
          'invalid_jump_touchdown_at_duration',
          'invalid_jump_touchdown_past_duration',
          'invalid_jump_touchdown_nan',
        ]),
      );
    });
  });
}

bool _finite(num value) => value.isFinite;

Map<String, Object?> _asMap(Object? value) =>
    (value as Map).cast<String, Object?>();
