import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/core/lifecycle.dart';
import '../runtime/workload.dart' show makeRig;

typedef Ranked = ({int id, double cost});

/// Independent scorer for the generated corpus. No PoseSearch code, block
/// bounds, take internals, search eligibility or production ranking helpers.
class Reference {
  Reference(this.db) {
    final s = db.schema;
    for (int i = 0; i < db.candidates.length; i++) {
      final values = db.features(i).values;
      matrix.add(
        Float32List.fromList(
          List.generate(
            s.width,
            (k) => (values[k] - db.mean[k]) / db.deviation[k],
          ),
        ),
      );
    }
  }
  final PoseDatabase db;
  final matrix = <Float32List>[];
  List<Ranked> find(PoseFeatures f, MatchFilter filter) {
    final q = List.generate(
      f.values.length,
      (k) => (f.values[k] - db.mean[k]) / db.deviation[k],
    );
    const labels = [
      'velocity',
      'velocity',
      'velocity',
      'angular',
      'phase',
      'phase',
      'contacts',
      'contacts',
    ];
    const offset = [
      'position',
      'position',
      'position',
      'pathVelocity',
      'pathVelocity',
      'pathVelocity',
      'heading',
      'heading',
    ];
    final coeff = List.generate(
      q.length,
      (k) => filter.weights[k < 8 ? labels[k] : offset[(k - 8) % 8]] ?? 1.0,
    );
    final scores = <Ranked>[];
    for (int r = 0; r < matrix.length; r++) {
      final row = db.candidates[r], n = int.parse(row.clip.substring(1));
      final tag = n.isEven ? 'even' : 'odd';
      if (filter.tags.any((e) => e != tag) ||
          filter.exclude.contains(tag) ||
          filter.contacts != null && row.contacts != filter.contacts) {
        continue;
      }
      double sum = 0;
      final data = matrix[r];
      for (int k = 0; k < data.length; k++) {
        if (q[k].isNaN) continue;
        final e = q[k] - data[k];
        sum += coeff[k] * (e * e);
      }
      final cont = filter.continuing == r;
      double other = f.contacts != null && row.contacts != f.contacts
          ? filter.contactPenalty
          : 0;
      if (!cont && filter.continuing != null) other += filter.discontinuity;
      if (!cont && filter.recent.contains(row.clip)) other += filter.recency;
      if (cont) other -= filter.reward;
      final item = (id: r, cost: sum + other);
      if (scores.length < 5 || scores.last.cost > item.cost) {
        scores.add(item);
        // Input rows in this fixture are already ordered by stable ID/time.
        for (
          int p = scores.length - 1;
          p > 0 && scores[p].cost < scores[p - 1].cost;
          p--
        ) {
          scores[p] = scores[p - 1];
          scores[p - 1] = item;
        }
        if (scores.length > 5) scores.removeLast();
      }
    }
    return scores;
  }
}

Map<String, int> stats(List<int> t) {
  t.sort();
  return {
    for (final q in [50, 95, 99, 100])
      'p$q': t[(q * t.length / 100).ceil() - 1],
  };
}

void main(List<String> args) {
  final timer = Stopwatch()..start(), rig = makeRig(65), s = FeatureSchema();
  final db = PoseDatabase.bake(rig, [
    for (int i = 0; i < 100; i++)
      PoseSource(
        MotionClip(
          id: 'c${i.toString().padLeft(3, "0")}',
          duration: 3.4,
          skeletonFingerprint: rig.fingerprint,
          contactWindows: const [
            ContactWindow(
              id: 'plant',
              side: 'left',
              startTime: 0,
              endTime: 1.7,
              loaded: true,
            ),
          ],
        ),
        tags: {i.isEven ? 'even' : 'odd'},
        velocity: V3((i ~/ 2 - 25) / 5, 0, -1.0),
      ),
  ], schema: s);
  final bake = timer.elapsedMicroseconds;
  final binary = db.encode();
  final decoded = PoseDatabase.decode(
    binary,
    skeleton: rig,
    expected: s,
    revisions: db.revisions,
  );
  timer.reset();
  final search = PoseSearch(decoded);
  final index = timer.elapsedMicroseconds;
  final oracle = Reference(decoded), rng = Random(4801);
  final rows = <Object>[], indexed = <int>[], brute = <int>[], scans = <int>[];
  int pruned = 0, flat = 0;
  double error = 0;
  for (int j = 0; j < 1000; j++) {
    final v = V3(10 * rng.nextDouble() - 5, 0, -1);
    final f = s.describe(
      [
        for (final t in s.offsets)
          if (t >= 0 || j.isEven) PathSample(t, v * t, v, 0),
      ],
      phase: j % 4 == 0 ? null : rng.nextDouble(),
      contacts: j % 3 == 0 ? 1 : 0,
    );
    final zero = j % 100 == 0;
    final filter = MatchFilter(
      weights: zero
          ? {for (final g in FeatureSchema.groups) g: 0}
          : {if (j % 7 == 0) 'phase': 0, if (j % 11 == 0) 'heading': 0},
      continuing: j % 5 == 1 ? rng.nextInt(db.candidates.length) : null,
      recent: {'c000'},
      reward: 2.5,
      contacts: j % 9 == 2 ? 1 : null,
      contactPenalty: zero ? 0 : 1,
      recency: zero ? 0 : .2,
      tags: j % 23 == 1
          ? {'missing'}
          : j % 3 == 1
          ? {'even'}
          : {},
      exclude: j % 11 == 2 ? {'odd'} : {},
    );
    timer.reset();
    final a = search.find(f, k: 5, filter: filter);
    indexed.add(timer.elapsedMicroseconds);
    timer.reset();
    final b = search.find(f, k: 5, filter: filter, exhaustive: true);
    scans.add(timer.elapsedMicroseconds);
    timer.reset();
    final c = oracle.find(f, filter);
    brute.add(timer.elapsedMicroseconds);
    if (a.hits.length != c.length || b.hits.length != c.length) {
      throw StateError('length $j');
    }
    for (int k = 0; k < c.length; k++) {
      error = max(error, (a.hits[k].cost - c[k].cost).abs());
      if (a.hits[k].row != c[k].id ||
          b.hits[k].row != c[k].id ||
          error > 1e-8) {
        throw StateError('mismatch $j/$k $error');
      }
    }
    if (zero) {
      flat++;
      if (a.pruned != 0) throw StateError('flat bounds');
    }
    pruned += a.pruned;
    rows.add([
      j,
      a.visited,
      a.pruned,
      indexed.last,
      scans.last,
      brute.last,
      [for (final hit in a.hits) hit.row],
      a.best?.cost,
    ]);
  }
  if (pruned == 0) throw StateError('no pruning');
  stdout.writeln(
    jsonEncode({
      'seed': 4801,
      'candidates': db.candidates.length,
      'queries': rows.length,
      'flat': flat,
      'pruned': pruned,
      'maxError': error,
      'bakeUs': bake,
      'indexUs': index,
      'databaseBytes': binary.length,
      'indexBytes': search.indexBytes,
      'indexedUs': stats(indexed),
      'exhaustiveUs': stats(scans),
      'oracleUs': stats(brute),
      'rows': rows,
    }),
  );
}
