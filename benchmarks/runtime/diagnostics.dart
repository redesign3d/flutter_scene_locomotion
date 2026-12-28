import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_scene_locomotion/src/core/lifecycle.dart';
import 'workload.dart';
import 'trials.dart' show summary;

/// Dedicated AOT instrumentation probe. All ticks hash the resulting pose
/// outside the timed interval. Compare equivalent work and event order.
Future<void> main() async {
  final c = Corpus(makeRig(65), 5);
  final results = <Object>[];
  for (final record in [false, true]) {
    final library = await c.open(5), p = Playback(library, 3);
    final debugger = record ? AnimationDebugger(p.actor, capacity: 90) : null;
    final timer = Stopwatch(), times = Int32List(1200);
    for (int i = -300; i < times.length; i++) {
      timer.reset();
      timer.start();
      p.advance();
      timer.stop();
      if (i >= 0) times[i] = timer.elapsedMicroseconds;
      p.digest();
    }
    results.add({
      ...p.work,
      'recording': record,
      'frames': debugger?.length ?? 0,
      ...summary(times),
    });
    debugger?.dispose();
    p.dispose();
    library.close();
  }
  stdout.writeln(jsonEncode(results));
}
