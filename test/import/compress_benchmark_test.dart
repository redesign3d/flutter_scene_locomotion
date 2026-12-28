import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_hash.dart';

import '../../benchmarks/compression/run_compression_benchmark.dart';

Map<String, Object?> _row(
  Map<String, Object?> benchmark,
  String clipId,
  String profile,
) => (benchmark['rows']! as List).cast<Map<String, Object?>>().firstWhere(
  (row) => row['clipId'] == clipId && row['profile'] == profile,
);

void main() {
  test('benchmark artifact covers the corpus, profiles, costs and budgets', () {
    final benchmark = buildCompressionBenchmark(
      warmIterations: 100,
      coldIterations: 4,
    );
    expect(benchmark['schemaVersion'], 1);
    expect(benchmark['story'], 'SL-015');
    expect(benchmark['allBudgetsPassed'], isTrue);
    final rows = (benchmark['rows']! as List).cast<Map<String, Object?>>();
    expect(rows.length, 10);
    expect(
      rows.map((row) => '${row['clipId']}:${row['profile']}').toList(),
      <String>[
        'redundant_linear:boundedLoss',
        'redundant_linear:lossless',
        'high_frequency:boundedLoss',
        'high_frequency:lossless',
        'high_frequency:boundedLoss-tight',
        'walk_loop:boundedLoss',
        'walk_loop:lossless',
        'scale_motion:boundedLoss',
        'scale_motion:lossless',
        'scale_motion:boundedLoss-scale-tight',
      ],
    );
    for (final row in rows) {
      final acceptance = (row['acceptance']! as Map).cast<String, bool>();
      expect(
        acceptance['allBudgetsPassed'],
        isTrue,
        reason: '${row['clipId']}:${row['profile']}',
      );
      expect(acceptance['effectorWithin3mm'], isTrue);
      expect(acceptance['otherWithin5mm'], isTrue);
      expect(acceptance['angularWithin0_5deg'], isTrue);
      expect(acceptance['scaleWithin0_001'], isTrue);
      expect(acceptance['rootWithin1mmPerCycle'], isTrue);
      expect(acceptance['markerSequenceExact'], isTrue);
      expect(acceptance['contactBoundsExact'], isTrue);
      expect(acceptance['loopEndpointsExact'], isTrue);
      expect((row['worstWorldErrorMetres']! as num).isFinite, isTrue);
      expect((row['rmsErrorMetres']! as num).isFinite, isTrue);
      expect((row['peakErrorMetres']! as num).isFinite, isTrue);
      expect(
        row['outputBytes']! as int,
        lessThan(row['originalBytes']! as int),
      );
      final costs = (row['costs']! as Map).cast<String, Object?>();
      expect((costs['coldDecodeSampleMicroseconds']! as num) >= 0, isTrue);
      expect((costs['fullClipDecodeMicroseconds']! as num) >= 0, isTrue);
      expect((costs['warmSampleNanosecondsPerSample']! as num) >= 0, isTrue);
      expect(
        (costs['originalWarmSampleNanosecondsPerSample']! as num) > 0,
        isTrue,
      );
      expect(costs['warmSampleSpeedup'], isA<num>());
      final interpolation = (row['betweenKeyInterpolation']! as Map)
          .cast<String, Object?>();
      expect(interpolation['probeCount']! as int, greaterThan(10));
      expect(
        (interpolation['worstEffectorErrorMetres']! as num) <= 0.003,
        isTrue,
      );
      expect((interpolation['worstOtherErrorMetres']! as num) <= 0.005, isTrue);
      expect(
        (interpolation['worstAngularErrorDegrees']! as num) <= 0.5,
        isTrue,
      );
      expect((interpolation['worstScaleError']! as num) <= 0.001, isTrue);
      final slowMotion = (row['slowMotion']! as Map).cast<String, Object?>();
      expect((slowMotion['worstScaleError']! as num) <= 0.001, isTrue);
      expect(slowMotion['samplesPerSecond'], 480);
      expect(
        slowMotion['probeCount']! as int,
        greaterThan(interpolation['probeCount']! as int),
      );
      expect((slowMotion['worstEffectorErrorMetres']! as num) <= 0.003, isTrue);
      expect((slowMotion['worstOtherErrorMetres']! as num) <= 0.005, isTrue);
      expect((slowMotion['worstAngularErrorDegrees']! as num) <= 0.5, isTrue);
      expect(
        (slowMotion['worstRootCycleErrorMetres']! as num) <= 0.001,
        isTrue,
      );
      expect(row['tracks'], isA<List<Object?>>());
    }

    final redundant = _row(benchmark, 'redundant_linear', 'boundedLoss');
    expect(
      (redundant['interiorKeysRemovedFraction']! as num),
      greaterThanOrEqualTo(0.8),
    );
    expect(
      (redundant['sizeReductionFraction']! as num),
      greaterThanOrEqualTo(0.8),
    );
    expect(redundant['retainedKeyCount'], 9);

    final highFrequency = _row(benchmark, 'high_frequency', 'boundedLoss');
    final highTracks = (highFrequency['tracks']! as List)
        .cast<Map<String, Object?>>();
    final rotations = highTracks
        .where((track) => track['channel'] == 'rotation')
        .toList();
    expect(rotations, hasLength(11));
    for (final track in rotations) {
      expect(track['retainedKeys'], track['originalKeys']);
      expect(track['precisionBits']! as int, greaterThanOrEqualTo(32));
      expect(track['storage'], anyOf(<String>['u32', 'f64']));
    }
    final tight = _row(benchmark, 'high_frequency', 'boundedLoss-tight');
    expect(tight['bodyF64TrackCount'], 12);
    expect(tight['bodyQuantizedTrackCount'], 0);
    expect(tight['worstAngularErrorDegrees'], 0.0);

    final walk = _row(benchmark, 'walk_loop', 'boundedLoss');
    expect(walk['acceptance'], containsPair('markerSequenceExact', true));
    expect(walk['acceptance'], containsPair('loopEndpointsExact', true));
    expect((walk['worstRootErrorMetres']! as num), lessThanOrEqualTo(0.001));

    final scale = _row(benchmark, 'scale_motion', 'boundedLoss');
    final scaleTracks = (scale['tracks']! as List).cast<Map<String, Object?>>();
    expect(scaleTracks, hasLength(4));
    for (final track in scaleTracks) {
      expect(track['channel'], 'scale');
      expect(track['originalKeys'], 61);
      expect(track['storage'], 'u16');
      expect(track['precisionBits'], 16);
      expect(track['retainedKeys']! as int, inInclusiveRange(2, 60));
    }
    expect((scale['worstScaleError']! as num) > 0, isTrue);
    expect((scale['worstScaleError']! as num) <= 0.001, isTrue);
    expect((scale['interiorKeysRemovedFraction']! as num) > 0, isTrue);
    final scaleTight = _row(
      benchmark,
      'scale_motion',
      'boundedLoss-scale-tight',
    );
    final scaleTightTracks = (scaleTight['tracks']! as List)
        .cast<Map<String, Object?>>();
    expect(scaleTightTracks, hasLength(4));
    for (final track in scaleTightTracks) {
      expect(track['storage'], 'u32');
      expect(track['precisionBits'], 32);
      expect(track['retainedKeys'], 61);
    }
    expect((scaleTight['worstScaleError']! as num) > 0, isTrue);
    expect((scaleTight['worstScaleError']! as num) <= 1e-9, isTrue);
    expect(scaleTight['bodyF64TrackCount'], 0);
    expect(scaleTight['bodyQuantizedTrackCount'], 4);
  });

  test('benchmark CLI writes the JSON artifact and reports its hash', () async {
    final temp = Directory.systemTemp.createTempSync('sl015_bench_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final output = '${temp.path}/nested/error_table.json';
    final out = StringBuffer();
    final code = await runCompressionBenchmark(<String>[
      '--output',
      output,
      '--warm',
      '80',
      '--cold',
      '3',
    ], out: out);
    expect(code, 0);
    final file = File(output);
    expect(file.existsSync(), isTrue);
    final bytes = file.readAsBytesSync();
    final text = utf8.decode(bytes);
    final decoded = (jsonDecode(text) as Map).cast<String, Object?>();
    expect(decoded['story'], 'SL-015');
    expect(decoded['allBudgetsPassed'], isTrue);
    expect((decoded['rows']! as List).length, 10);
    expect(out.toString(), contains(motionSha256Hex(bytes)));
    expect(out.toString(), contains('budgets=true'));
    final bad = await runCompressionBenchmark(<String>[
      '--warm',
      'nope',
    ], out: StringBuffer());
    expect(bad, 2);
  });
}
