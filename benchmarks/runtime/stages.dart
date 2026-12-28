import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/core/lifecycle.dart';
import 'trials.dart' show summary;
import 'workload.dart';

/// Isolated probes, not additive frame timings. Report batches of ten to
/// keep small operations above the native microsecond clock resolution.
void main() {
  final rig = makeRig(65), clips = [for (int i = 0; i < 3; i++) motion(rig, i)];
  final samplers = clips.map((c) => ClipSampler(c, skeleton: rig)).toList();
  final poses = [for (int i = 0; i < 3; i++) PoseBuffer(rig)];
  final dest = PoseBuffer(rig), sink = Sink(rig);
  final profile = HumanoidSkeleton.resolve(
    rig,
    RigFamily.generic,
    overrides: {for (int j = 0; j < 65; j++) 'role$j': 'j$j'},
  );
  final remap = SkeletonRetargeter(profile, profile);
  final indices = rig.sourceToRuntime;
  final a = TwoBoneIK(indices[1], indices[2], indices[3]);
  final b = TwoBoneIK(indices[4], indices[5], indices[6]);
  final plan = AnimationGraph(
    id: 'blend',
    nodes: [
      for (int i = 0; i < 3; i++) Clip('p$i', 'c$i'),
      Blend('mix', {'p0': 1, 'p1': 2, 'p2': 3}),
    ],
    output: 'mix',
  ).compile(skeleton: rig, clips: clips).createInstance();
  final events =
      AnimationGraph(
            id: 'events',
            nodes: [
              Clip(
                'cue',
                'rest',
                events: [
                  for (int j = 0; j < 60; j++) {'id': 'cue$j', 'time': j / 60},
                ],
              ),
            ],
            output: 'cue',
          )
          .compile(
            skeleton: rig,
            clips: [
              MotionClip(
                id: 'rest',
                duration: 1,
                skeletonFingerprint: rig.fingerprint,
              ),
            ],
          )
          .createInstance();
  int cues = 0;
  events.listen((_) => cues++);
  final result = <String, Object>{};
  void bench(String name, void Function(int) run) {
    final times = Int32List(500), timer = Stopwatch();
    for (int j = -50; j < times.length; j++) {
      timer.reset();
      timer.start();
      for (int k = 0; k < 10; k++) {
        run(j * 10 + k);
      }
      timer.stop();
      if (j >= 0) times[j] = timer.elapsedMicroseconds;
    }
    result[name] = summary(times);
  }

  bench('sample3', (i) {
    for (int k = 0; k < 3; k++) {
      samplers[k].sampleAt(poses[k], (i % 60) / 60);
    }
  });
  bench('sampleAndBlendGraph', (_) => plan.step(1 / 60));
  bench('fk', (_) => poses[0].toComponentSpace(dest));
  bench('remap', (_) => remap.apply(poses[0], dest));
  bench('ikPair', (_) {
    dest.copyFrom(poses[0]);
    a.solve(dest, const V3(-.15, .04, 0), pole: const V3(-.15, .45, -1));
    b.solve(dest, const V3(.15, .04, 0), pole: const V3(.15, .45, -1));
  });
  bench('eventGraph', (_) => events.step(1 / 60));
  bench('commitBuffer', (_) => sink.commitPose(dest));
  if (cues == 0 ||
      sink.commits != 5500 ||
      sink.pose.rotations.any((x) => !x.isFinite)) {
    throw StateError('bad stage');
  }
  events.dispose();
  plan.dispose();
  stdout.writeln(
    jsonEncode({'batchSize': 10, 'events': cues, 'stages': result}),
  );
}
