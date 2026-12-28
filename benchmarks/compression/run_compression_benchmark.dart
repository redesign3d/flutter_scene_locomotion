/// SL-015 compression benchmark: raw per-clip error table, size and cold/warm
/// sample/decode costs on the same authored reference corpus.
///
/// Run:
/// `fvm dart run benchmarks/compression/run_compression_benchmark.dart`
/// Writes canonical pretty JSON to
/// `docs/verification/artifacts/SL-015/compression_error_table.json` by
/// default (override with `--output <path>`).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip_decode.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/import/compress.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_clip_codec.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_hash.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'corpus.dart';

const String defaultBenchmarkOutput =
    'docs/verification/artifacts/SL-015/compression_error_table.json';

/// Probe times at source key times and between-key midpoints only.
List<double> _interpolationProbeTimes(MotionClip clip) {
  final times = <double>{0.0, clip.duration};
  for (final track in clip.tracks) {
    for (var i = 0; i < track.times.length; i++) {
      times.add(track.times[i]);
      if (i + 1 < track.times.length) {
        times.add((track.times[i] + track.times[i + 1]) * 0.5);
      }
    }
  }
  return times.toList()..sort();
}

Float64List _sampleTimes(double duration, int iterations) {
  final times = Float64List(iterations);
  for (var i = 0; i < iterations; i++) {
    times[i] = duration > 0 ? duration * ((i % 997) / 997) : 0;
  }
  return times;
}

Map<String, Object?> _measureClipSamplerCost({
  required MotionClip clip,
  required SkeletonDefinition skeleton,
  required Float64List times,
  required int coldIterations,
}) {
  final buffer = PoseBuffer(skeleton);
  for (var i = 0; i < 2; i++) {
    ClipSampler(clip, skeleton: skeleton).sampleAt(buffer, times[0]);
  }
  final coldWatch = Stopwatch()..start();
  for (var i = 0; i < coldIterations; i++) {
    ClipSampler(
      clip,
      skeleton: skeleton,
    ).sampleAt(buffer, times[i % times.length]);
  }
  coldWatch.stop();
  final warmSampler = ClipSampler(clip, skeleton: skeleton);
  for (var i = 0; i < 100; i++) {
    warmSampler.sampleAt(buffer, times[i % times.length]);
  }
  final warmWatch = Stopwatch()..start();
  for (final time in times) {
    warmSampler.sampleAt(buffer, time);
  }
  warmWatch.stop();
  return <String, Object?>{
    'coldSampleMicroseconds': coldWatch.elapsedMicroseconds / coldIterations,
    'warmSampleNanosecondsPerSample':
        warmWatch.elapsedMicroseconds * 1000 / times.length,
  };
}

Map<String, Object?> _measureCompressedCost({
  required Uint8List payload,
  required SkeletonDefinition skeleton,
  required Float64List times,
  required int coldIterations,
}) {
  final buffer = PoseBuffer(skeleton);
  for (var i = 0; i < 2; i++) {
    CompressedClipDecoder(
      payload,
      skeleton: skeleton,
    ).sampleInto(buffer, times[0]);
  }
  final coldWatch = Stopwatch()..start();
  for (var i = 0; i < coldIterations; i++) {
    CompressedClipDecoder(
      payload,
      skeleton: skeleton,
    ).sampleInto(buffer, times[i % times.length]);
  }
  coldWatch.stop();
  final fullDecodeWatch = Stopwatch()..start();
  for (var i = 0; i < coldIterations; i++) {
    MotionClipCodec.decode(payload, skeleton: skeleton);
  }
  fullDecodeWatch.stop();
  final warmDecoder = CompressedClipDecoder(payload, skeleton: skeleton);
  for (var i = 0; i < 100; i++) {
    warmDecoder.sampleInto(buffer, times[i % times.length]);
  }
  final warmWatch = Stopwatch()..start();
  for (final time in times) {
    warmDecoder.sampleInto(buffer, time);
  }
  warmWatch.stop();
  return <String, Object?>{
    'coldDecodeSampleMicroseconds':
        coldWatch.elapsedMicroseconds / coldIterations,
    'fullClipDecodeMicroseconds':
        fullDecodeWatch.elapsedMicroseconds / coldIterations,
    'warmSampleNanosecondsPerSample':
        warmWatch.elapsedMicroseconds * 1000 / times.length,
  };
}

bool _markersExact(MotionClip original, MotionClip decoded) {
  if (original.markers.length != decoded.markers.length) return false;
  for (var i = 0; i < original.markers.length; i++) {
    final a = original.markers[i];
    final b = decoded.markers[i];
    if (a.id != b.id ||
        a.time != b.time ||
        a.bone != b.bone ||
        a.side != b.side ||
        a.confidence != b.confidence ||
        a.metadata.toString() != b.metadata.toString()) {
      return false;
    }
  }
  return true;
}

bool _contactsExact(MotionClip original, MotionClip decoded) {
  if (original.contactWindows.length != decoded.contactWindows.length) {
    return false;
  }
  for (var i = 0; i < original.contactWindows.length; i++) {
    final a = original.contactWindows[i];
    final b = decoded.contactWindows[i];
    if (a.id != b.id ||
        a.side != b.side ||
        a.startTime != b.startTime ||
        a.endTime != b.endTime ||
        a.loaded != b.loaded) {
      return false;
    }
  }
  return true;
}

bool _loopEndpointsExact(MotionClip original, MotionClip decoded) {
  if (original.id != 'walk_loop') return true;
  for (final source in original.tracks) {
    MotionTrack? match;
    for (final candidate in decoded.tracks) {
      if (candidate.jointIndex == source.jointIndex &&
          candidate.channel == source.channel) {
        match = candidate;
        break;
      }
    }
    if (match == null) continue;
    if (source.keyCount <= 1 || match.keyCount <= 1) continue;
    if (match.times.first != source.times.first ||
        match.times.last != source.times.last) {
      return false;
    }
    final stride = match.valueStride;
    for (var c = 0; c < stride; c++) {
      if (match.values[(match.keyCount - 1) * stride + c] != match.values[c]) {
        return false;
      }
    }
  }
  return true;
}

Map<String, Object?> _costs(
  Map<String, Object?> compressed,
  Map<String, Object?> original,
) {
  final warmCompressed =
      compressed['warmSampleNanosecondsPerSample']! as double;
  final warmOriginal = original['warmSampleNanosecondsPerSample']! as double;
  return <String, Object?>{
    ...compressed,
    'originalColdSampleMicroseconds': original['coldSampleMicroseconds'],
    'originalWarmSampleNanosecondsPerSample': warmOriginal,
    'warmSampleSpeedup': warmCompressed > 0
        ? warmOriginal / warmCompressed
        : null,
  };
}

Map<String, Object?> _runRow({
  required MotionClip clip,
  required SkeletonDefinition skeleton,
  required String profileLabel,
  required CompressionSettings settings,
  required int warmIterations,
  required int coldIterations,
}) {
  final result = MotionCompressor.compress(
    clip: clip,
    skeleton: skeleton,
    settings: settings,
  );
  final report = result.report;
  final metadata = report.metadata;
  final decoded = MotionClipCodec.decode(result.payload, skeleton: skeleton);
  final betweenKeys = _interpolationProbeTimes(clip);
  final interpolation = evaluateMotionClipErrors(
    original: clip,
    reconstructed: decoded,
    skeleton: skeleton,
    probeTimes: betweenKeys,
  );
  final slowMotion = evaluateMotionClipErrors(
    original: clip,
    reconstructed: decoded,
    skeleton: skeleton,
    samplesPerSecond: 480,
  );
  final times = _sampleTimes(clip.duration, warmIterations);
  final compressedCost = _measureCompressedCost(
    payload: result.payload,
    skeleton: skeleton,
    times: times,
    coldIterations: coldIterations,
  );
  final originalCost = _measureClipSamplerCost(
    clip: clip,
    skeleton: skeleton,
    times: times,
    coldIterations: coldIterations,
  );
  final rows = (metadata['tracks']! as List).cast<Map<String, Object?>>();
  final interiorOriginal = rows.fold<int>(
    0,
    (sum, row) =>
        sum +
        ((row['originalKeys']! as int) > 2
            ? (row['originalKeys']! as int) - 2
            : 0),
  );
  final interiorRetained = rows.fold<int>(
    0,
    (sum, row) =>
        sum +
        ((row['originalKeys']! as int) > 2
            ? ((row['retainedKeys']! as int) > 2
                  ? (row['retainedKeys']! as int) - 2
                  : 0)
            : 0),
  );
  final acceptance = <String, bool>{
    'effectorWithin3mm':
        (metadata['worstEffectorErrorMetres']! as double) <= 0.003,
    'otherWithin5mm': (metadata['worstOtherErrorMetres']! as double) <= 0.005,
    'angularWithin0_5deg':
        (metadata['worstAngularErrorDegrees']! as double) <= 0.5,
    'scaleWithin0_001': (metadata['worstScaleError']! as double) <= 0.001,
    'rootWithin1mmPerCycle':
        (metadata['worstRootErrorMetres']! as double) <= 0.001 &&
        (metadata['worstRootCycleErrorMetres']! as double) <= 0.001 &&
        (metadata['worstRootTrackErrorMetres']! as double) <= 0.001,
    'markerSequenceExact': _markersExact(clip, decoded),
    'contactBoundsExact': _contactsExact(clip, decoded),
    'loopEndpointsExact': _loopEndpointsExact(clip, decoded),
  };
  acceptance['allBudgetsPassed'] = acceptance.values.every((value) => value);
  return <String, Object?>{
    'clipId': clip.id,
    'profile': profileLabel,
    'codec': report.codec,
    'settings': metadata['settings'],
    'originalBytes': report.originalBytes,
    'outputBytes': report.outputBytes,
    'sizeReductionFraction': metadata['sizeReductionFraction'],
    'originalKeyCount': report.originalKeyCount,
    'retainedKeyCount': report.retainedKeyCount,
    'interiorKeysRemovedFraction': interiorOriginal == 0
        ? 0.0
        : (interiorOriginal - interiorRetained) / interiorOriginal,
    'worstWorldErrorMetres': report.worstWorldErrorMetres,
    'peakErrorMetres': report.peakErrorMetres,
    'rmsErrorMetres': report.rmsErrorMetres,
    'worstJoint': report.worstJoint,
    'worstTimeSeconds': report.worstTimeSeconds,
    'worstEffectorErrorMetres': metadata['worstEffectorErrorMetres'],
    'worstOtherErrorMetres': metadata['worstOtherErrorMetres'],
    'worstAngularErrorDegrees': metadata['worstAngularErrorDegrees'],
    'worstScaleError': metadata['worstScaleError'],
    'worstLocalTranslationErrorMetres':
        metadata['worstLocalTranslationErrorMetres'],
    'worstRootErrorMetres': metadata['worstRootErrorMetres'],
    'worstRootCycleErrorMetres': metadata['worstRootCycleErrorMetres'],
    'worstRootTrackErrorMetres': metadata['worstRootTrackErrorMetres'],
    'perJointMaxWorldErrorMetres': metadata['perJointMaxWorldErrorMetres'],
    'probeCount': metadata['probeCount'],
    'bodyQuantizedTrackCount': metadata['bodyQuantizedTrackCount'],
    'bodyF64TrackCount': metadata['bodyF64TrackCount'],
    'tracks': rows,
    'acceptance': acceptance,
    'costs': _costs(compressedCost, originalCost),
    'betweenKeyInterpolation': <String, Object?>{
      'probeCount': betweenKeys.length,
      ...interpolation.toJson(),
    },
    'slowMotion': <String, Object?>{
      'samplesPerSecond': 480,
      'note': '4x sample density (quarter-speed playback comparison)',
      ...slowMotion.toJson(),
    },
  };
}

/// Builds the complete benchmark artifact map (deterministic data except
/// timing measurements).
Map<String, Object?> buildCompressionBenchmark({
  int warmIterations = 3000,
  int coldIterations = 30,
}) {
  final skeleton = buildCompressionSkeleton();
  final corpus = buildCompressionCorpus(skeleton);
  final rows = <Map<String, Object?>>[];
  const bounded = CompressionSettings();
  const lossless = CompressionSettings(profile: CompressionProfile.lossless);
  const tight = CompressionSettings(
    maxWristFootHeadErrorMetres: 1e-9,
    maxOtherErrorMetres: 1e-9,
    maxAngularErrorDegrees: 0,
    maxScaleError: 0,
    maxRootErrorMetresPerCycle: 1e-9,
  );
  const scaleTight = CompressionSettings(maxScaleError: 1e-9);
  for (final clip in corpus) {
    rows.add(
      _runRow(
        clip: clip,
        skeleton: skeleton,
        profileLabel: 'boundedLoss',
        settings: bounded,
        warmIterations: warmIterations,
        coldIterations: coldIterations,
      ),
    );
    rows.add(
      _runRow(
        clip: clip,
        skeleton: skeleton,
        profileLabel: 'lossless',
        settings: lossless,
        warmIterations: warmIterations,
        coldIterations: coldIterations,
      ),
    );
    if (clip.id == 'high_frequency') {
      rows.add(
        _runRow(
          clip: clip,
          skeleton: skeleton,
          profileLabel: 'boundedLoss-tight',
          settings: tight,
          warmIterations: warmIterations,
          coldIterations: coldIterations,
        ),
      );
    }
    if (clip.id == 'scale_motion') {
      rows.add(
        _runRow(
          clip: clip,
          skeleton: skeleton,
          profileLabel: 'boundedLoss-scale-tight',
          settings: scaleTight,
          warmIterations: warmIterations,
          coldIterations: coldIterations,
        ),
      );
    }
  }
  final passed = rows.every(
    (row) => (row['acceptance']! as Map<String, bool>)['allBudgetsPassed']!,
  );
  return <String, Object?>{
    'schemaVersion': 1,
    'story': 'SL-015',
    'fixtureProvenance':
        'benchmarks/compression/corpus.dart — authored synthetic reference '
        'corpus (CC0/redistributable)',
    'environment': <String, Object?>{
      'os': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'dartVersion': Platform.version,
    },
    'cheatSheet': <String, Object?>{
      'worldBudgets': <String, Object?>{
        'wristFootHeadMetres': 0.003,
        'otherMetres': 0.005,
        'angularDegrees': 0.5,
        'scale': 0.001,
        'rootMetresPerCycle': 0.001,
      },
      'warmIterations': warmIterations,
      'coldIterations': coldIterations,
      'costDefinitions': <String, Object?>{
        'originalColdSampleMicroseconds':
            'fresh ClipSampler(clip)+sampleAt average',
        'originalWarmSampleNanosecondsPerSample':
            'retained ClipSampler.sampleAt average over spread times',
        'coldDecodeSampleMicroseconds':
            'fresh CompressedClipDecoder(payload)+sampleInto average',
        'fullClipDecodeMicroseconds': 'MotionClipCodec.decode(payload) average',
        'warmSampleNanosecondsPerSample':
            'retained CompressedClipDecoder.sampleInto average over spread '
            'times',
      },
    },
    'allBudgetsPassed': passed,
    'rows': rows,
  };
}

String _usage = '''
Usage: dart run benchmarks/compression/run_compression_benchmark.dart [--output <path>] [--warm <iterations>] [--cold <iterations>]
''';

/// Testable command body. Returns the process exit code.
Future<int> runCompressionBenchmark(
  List<String> args, {
  StringSink? out,
}) async {
  final sink = out ?? stdout;
  var output = defaultBenchmarkOutput;
  var warm = 3000;
  var cold = 30;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '--help' || arg == '-h') {
      sink.write(_usage);
      return 0;
    }
    if ((arg == '--output' || arg == '--warm' || arg == '--cold') &&
        i + 1 < args.length) {
      final value = args[++i];
      if (arg == '--output') {
        output = value;
      } else {
        final parsed = int.tryParse(value);
        if (parsed == null || parsed <= 0) {
          stderr.writeln('error: $arg requires a positive integer');
          return 2;
        }
        if (arg == '--warm') warm = parsed;
        if (arg == '--cold') cold = parsed;
      }
      continue;
    }
    stderr.writeln('error: unknown argument "$arg"');
    stderr.write(_usage);
    return 2;
  }
  final benchmark = buildCompressionBenchmark(
    warmIterations: warm,
    coldIterations: cold,
  );
  final text = '${const JsonEncoder.withIndent('  ').convert(benchmark)}\n';
  final bytes = Uint8List.fromList(utf8.encode(text));
  final file = File(output);
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes, flush: true);
  sink.writeln(
    'Wrote $output (${bytes.length} bytes, sha256 ${motionSha256Hex(bytes)})',
  );
  for (final row in (benchmark['rows']! as List).cast<Map<String, Object?>>()) {
    final costs = (row['costs']! as Map).cast<String, Object?>();
    sink.writeln(
      '${row['clipId']} [${row['profile']}]: '
      '${row['originalBytes']} -> ${row['outputBytes']} bytes '
      '(keys ${row['originalKeyCount']} -> ${row['retainedKeyCount']}), '
      'worst ${(row['worstWorldErrorMetres']! as num).toStringAsExponential(3)} m, '
      'rms ${(row['rmsErrorMetres']! as num).toStringAsExponential(3)} m, '
      'cold ${(costs['coldDecodeSampleMicroseconds']! as num).toStringAsFixed(1)} us, '
      'warm ${(costs['warmSampleNanosecondsPerSample']! as num).toStringAsFixed(0)} ns/sample '
      '(original ${(costs['originalWarmSampleNanosecondsPerSample']! as num).toStringAsFixed(0)} ns/sample) '
      'budgets=${(row['acceptance']! as Map)['allBudgetsPassed']}',
    );
  }
  if (benchmark['allBudgetsPassed'] != true) {
    stderr.writeln('error: one or more acceptance budgets failed');
    return 1;
  }
  return 0;
}

Future<void> main(List<String> args) async {
  exitCode = await runCompressionBenchmark(args);
}
