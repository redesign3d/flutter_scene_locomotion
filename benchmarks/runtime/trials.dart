import 'dart:math';
import 'dart:typed_data';

import 'workload.dart';

Row summary(Int32List values) {
  values.sort();
  int q(double fraction) => values[(fraction * values.length).ceil() - 1];
  final histogram = <String, int>{};
  for (final v in values) {
    histogram['$v'] = (histogram['$v'] ?? 0) + 1;
  }
  return {
    'n': values.length,
    'p50': q(.5),
    'p95': q(.95),
    'p99': q(.99),
    'max': values.last,
    'usHistogram': histogram,
  };
}

/// Rotate the first case per frame. Never blend in sleeps or pose checksums.
/// The measured workload uses identical 60 Hz simulation and sample counts
/// on both targets, even when the OS oversleeps a deadline.
Future<Row> profile({bool bounded = false}) async {
  final corpus = <Corpus>[];
  for (final joints in [65, 120]) {
    corpus.add(Corpus(makeRig(joints), counts.last));
  }
  final trials = <Row>[];
  final random = Random(seed);
  final warm = bounded ? 12 : 300;
  final measured = bounded ? 120 : 3600;
  for (int trial = 0; trial < (bounded ? 1 : 3); trial++) {
    final libraries = <LibraryCase>[], cases = <Playback>[];
    for (final c in corpus) {
      for (final n in counts) {
        final data = await c.open(n);
        libraries.add(data);
        for (final a in activeCounts) {
          cases.add(Playback(data, a));
        }
      }
    }
    final times = [for (final _ in cases) Int32List(measured)];
    final timer = Stopwatch();
    Future<int> phase(int frames, bool record) async {
      final clock = Stopwatch()..start();
      for (int f = 0; f < frames; f++) {
        final start = random.nextInt(cases.length);
        for (int j = 0; j < cases.length; j++) {
          final i = (j + start) % cases.length;
          final p = cases[i];
          timer.reset();
          timer.start();
          p.advance();
          timer.stop();
          if (record) times[i][f] = timer.elapsedMicroseconds;
          p.digest();
        }
        if (!bounded) {
          final left = ((f + 1) * 1e6 / 60).ceil() - clock.elapsedMicroseconds;
          if (left > 0) {
            await Future<void>.delayed(
              Duration(milliseconds: (left / 1000).ceil()),
            );
          }
        }
      }
      return clock.elapsedMicroseconds;
    }

    final warmUs = await phase(warm, false);
    final elapsedUs = await phase(measured, true);
    checkParity(cases);
    for (final p in cases) {
      p.dispose();
    }
    for (final c in libraries) {
      c.close();
    }
    trials.add({
      'warmupUs': warmUs,
      'elapsedUs': elapsedUs,
      'catalogs': {
        for (final c in libraries)
          '${c.corpus.rig.jointCount}/${c.count}': c.measurements,
      },
      'cases': {
        for (int j = 0; j < cases.length; j++)
          cases[j].key: {...cases[j].work, ...summary(times[j])},
      },
    });
  }
  return {
    'seed': seed,
    'hz': 60,
    'warmupFrames': warm,
    'measuredFrames': measured,
    'trials': trials,
  };
}
