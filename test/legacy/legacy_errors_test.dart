import 'package:flutter_test/flutter_test.dart';

import 'legacy_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('legacy validation errors match the committed baseline', () async {
    final baseline = loadBaselineTrace();
    final actualErrors = await collectLegacyErrorCases();
    final comparison = compareLegacyReplay(
      {
        'samples': <Object?>[],
        'resetSample': null,
        'errorCases': baseline['errorCases'],
      },
      {'samples': <Object?>[], 'resetSample': null, 'errorCases': actualErrors},
    );
    expect(comparison.passed, isTrue, reason: comparison.details.join('\n'));
  });

  test(
    'invalid names, duplicate clips and zero durations fail loudly',
    () async {
      final cases = {
        for (final entry in await collectLegacyErrorCases())
          entry['id'] as String: entry,
      };
      for (final id in [
        'missing_idle',
        'missing_walk',
        'missing_run',
        'missing_jump',
      ]) {
        expect(cases[id]!['threw'], isTrue, reason: id);
        expect(cases[id]!['type'], 'StateError', reason: id);
        expect(cases[id]!['message'], contains('Missing or empty animation'));
      }
      for (final id in [
        'duplicate_clip_walk_idle',
        'duplicate_clip_run_walk',
        'duplicate_clip_jump_idle',
      ]) {
        expect(cases[id]!['threw'], isTrue, reason: id);
        expect(cases[id]!['type'], 'ArgumentError', reason: id);
        expect(
          cases[id]!['message'],
          contains('Expected distinct clips and increasing positive speeds'),
        );
      }
      expect(cases['zero_duration_clip']!['threw'], isTrue);
      expect(cases['zero_duration_clip']!['type'], 'StateError');
      expect(
        cases['zero_duration_clip']!['message'],
        contains('Missing or empty animation "Idle"'),
      );
    },
  );

  test(
    'nonfinite values, invalid gait ranges and jump times fail loudly',
    () async {
      final cases = {
        for (final entry in await collectLegacyErrorCases())
          entry['id'] as String: entry,
      };
      for (final id in [
        'nonfinite_dt_nan',
        'nonfinite_dt_infinity',
        'nonfinite_speed_nan',
        'nonfinite_speed_infinity',
        'nonfinite_anticipation_nan',
        'nonfinite_flight_nan',
        'negative_speed',
        'zero_dt',
        'negative_dt',
      ]) {
        expect(cases[id]!['threw'], isTrue, reason: id);
        expect(cases[id]!['type'], 'ArgumentError', reason: id);
        expect(cases[id]!['message'], contains('Invalid locomotion step'));
      }
      for (final id in [
        'invalid_gait_walk_stride_zero',
        'invalid_gait_walk_stride_negative',
        'invalid_gait_walk_stride_nan',
        'invalid_gait_walk_stance_zero',
        'invalid_gait_walk_stance_one',
        'invalid_gait_walk_stance_gt_one',
        'invalid_gait_walk_stance_nan',
        'invalid_gait_run_stride_nan',
        'invalid_gait_run_stance_zero',
      ]) {
        expect(cases[id]!['threw'], isTrue, reason: id);
        expect(cases[id]!['type'], 'ArgumentError', reason: id);
        expect(cases[id]!['message'], startsWith('Invalid argument: Record'));
      }
      for (final id in [
        'invalid_speeds_walk_zero',
        'invalid_speeds_run_equal_walk',
        'invalid_speeds_run_less_than_walk',
        'invalid_speeds_walk_nan',
        'invalid_speeds_run_infinite',
      ]) {
        expect(cases[id]!['threw'], isTrue, reason: id);
        expect(cases[id]!['type'], 'ArgumentError', reason: id);
        expect(
          cases[id]!['message'],
          contains('Expected distinct clips and increasing positive speeds'),
        );
      }
      for (final id in [
        'invalid_jump_takeoff_zero',
        'invalid_jump_takeoff_negative',
        'invalid_jump_takeoff_nan',
        'invalid_jump_touchdown_equal_takeoff',
        'invalid_jump_touchdown_less_takeoff',
        'invalid_jump_touchdown_at_duration',
        'invalid_jump_touchdown_past_duration',
        'invalid_jump_touchdown_nan',
      ]) {
        expect(cases[id]!['threw'], isTrue, reason: id);
        expect(cases[id]!['type'], 'ArgumentError', reason: id);
        expect(
          cases[id]!['message'],
          contains('Jump events must be ordered within the clip'),
        );
      }
    },
  );
}
