import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'legacy_harness.dart';

Map<String, Object?> _deepCopy(Map<String, Object?> value) =>
    (jsonDecode(jsonEncode(value)) as Map).cast<String, Object?>();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SL-001 named regressions', () {
    test('deliberate half-turn fails named regression halfTurn', () async {
      final expected = loadBaselineTrace();
      final actual = await replayLegacyBaseline(halfTurn: true);
      final comparison = compareLegacyReplay(expected, actual);
      expect(comparison.failedChecks, contains('halfTurn'));
      expect(comparison.failedChecks, contains('worldTransforms'));
      expect(
        comparison.failedChecks,
        isNot(contains('localTransforms')),
        reason: 'half-turn on the non-skeletal ancestor leaves locals equal',
      );
      expect(
        comparison.details.any(
          (detail) =>
              detail.contains('half-turn') && detail.startsWith('halfTurn:'),
        ),
        isTrue,
        reason: comparison.details.join('\n'),
      );
    });

    test('double sample fails named regression doubleSample', () async {
      final expected = loadBaselineTrace();

      // Production replay advanced twice per simulation tick drifts phase.
      final doubled = await replayLegacyBaseline(advanceRepeats: 2);
      final doubledComparison = compareLegacyReplay(expected, doubled);
      expect(doubledComparison.failedChecks, contains('doubleSample'));
      expect(doubledComparison.failedChecks, contains('phase'));
      expect(doubledComparison.failedChecks, isNot(contains('halfTurn')));

      // A trace that records the same tick twice is rejected as well.
      final duplicated = _deepCopy(await replayLegacyBaseline());
      final samples = (duplicated['samples'] as List).cast<Object?>();
      samples.insert(
        10,
        _deepCopy((samples[10] as Map).cast<String, Object?>()),
      );
      final duplicatedComparison = compareLegacyReplay(expected, duplicated);
      expect(duplicatedComparison.failedChecks, contains('doubleSample'));
      expect(duplicatedComparison.failedChecks, contains('sampleSequence'));
    });

    test(
      'swapped left/right marker fails named regression swappedLeftRightMarker',
      () async {
        final expected = loadBaselineTrace();
        final mutated = _deepCopy(await replayLegacyBaseline());
        final samples = (mutated['samples'] as List).cast<Object?>();
        var swapped = false;
        for (final raw in samples) {
          final sample = (raw as Map).cast<String, Object?>();
          final left = sample['plantedLeft'] as bool;
          final right = sample['plantedRight'] as bool;
          if (left != right) {
            sample['plantedLeft'] = right;
            sample['plantedRight'] = left;
            swapped = true;
            break;
          }
        }
        expect(
          swapped,
          isTrue,
          reason: 'script must produce asymmetric plants',
        );
        final comparison = compareLegacyReplay(expected, mutated);
        expect(comparison.failedChecks, contains('swappedLeftRightMarker'));
        expect(comparison.failedChecks, contains('planted'));
        expect(comparison.failedChecks, isNot(contains('phase')));
      },
    );

    test('changed landing time fails named regression landingTime', () async {
      final expected = loadBaselineTrace();
      final actual = await replayLegacyBaseline(touchdownOverride: 1.05);
      final comparison = compareLegacyReplay(expected, actual);
      expect(comparison.failedChecks, contains('landingTime'));
      expect(comparison.failedChecks, contains('localTransforms'));
      expect(
        comparison.failedChecks,
        isNot(contains('phase')),
        reason: 'touchdown changes jump sampling, not gait phase',
      );
      expect(
        comparison.details.any(
          (detail) =>
              detail.startsWith('landingTime:') &&
              detail.contains('jump-related stage'),
        ),
        isTrue,
        reason: comparison.details.join('\n'),
      );
    });
  });
}
