// Portable production paths for AOT and the browser. No dart:ui or test imports.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/src/animation/byte_source.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_library.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/core/lifecycle.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_clip_codec.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_manifest.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

typedef Row = Map<String, Object?>;

const seed = 52701;
const counts = [5, 50, 500, 5000];
const activeCounts = [1, 3, 8];

/// The first two chains have non-degenerate hip, knee and foot geometry.
SkeletonDefinition makeRig(int count) {
  final joints = <SkeletonJointInput>[];
  for (int j = 0; j < count; j++) {
    final parent = switch (j) {
      0 => null,
      1 || 4 || 7 => 0,
      2 || 3 || 5 || 6 => j - 1,
      _ => 7,
    };
    joints.add(
      SkeletonJointInput(
        id: 'j$j',
        name: 'j$j',
        parentId: parent == null ? null : 'j$parent',
        path: parent == null ? 'j0' : '${joints[parent].path}/j$j',
        restTranslation: switch (j) {
          1 => [-.15, .88, 0],
          4 => [.15, .88, 0],
          2 || 5 => [0, -.45, -.02],
          3 || 6 => [0, -.45, .02],
          0 => [0, 0, 0],
          _ => [0, .01 * j + 1, 0],
        },
        restRotation: const [0, 0, 0, 1],
        restScale: const [1, 1, 1],
      ),
    );
  }
  return SkeletonDefinition.build(joints: joints);
}

MotionClip motion(SkeletonDefinition rig, int id) {
  final random = Random(seed + id);
  final times = Float64List.fromList([0, .5, 1]);
  final tracks = <MotionTrack>[];
  // Five dense motion sources cover all active players. The rest are real
  // sparse tracks. Never fill a manifest with aliases to one file.
  final size = id < 5 ? rig.jointCount : 1;
  for (int j = 0; j < size; j++) {
    final angle = (random.nextDouble() - .5) * .24;
    tracks.add(
      MotionTrack(
        jointIndex: j,
        channel: MotionChannel.rotation,
        interpolation: MotionInterpolation.linear,
        times: times,
        values: Float64List.fromList([
          0,
          0,
          0,
          1,
          sin(angle),
          0,
          0,
          cos(angle),
          0,
          0,
          0,
          1,
        ]),
      ),
    );
  }
  return MotionClip(
    id: 'c$id',
    skeletonFingerprint: rig.fingerprint,
    duration: 1,
    tracks: tracks,
  );
}

class Corpus {
  Corpus(this.rig, int maxCount) {
    final used = <String>{};
    for (int i = 0; i < maxCount; i++) {
      final clip = motion(rig, i);
      final bytes = MotionClipCodec.encode(clip);
      final hash = MotionClipCodec.inspect(bytes)['contentId'] as String;
      if (!used.add(hash)) throw StateError('duplicate payload $i');
      final path = '${clip.id}.mcl';
      source.add(path, bytes);
      entries.add(
        MotionClipEntry(
          id: clip.id,
          path: path,
          contentId: hash,
          byteLength: bytes.length,
          duration: 1,
        ),
      );
    }
  }
  final entries = <MotionClipEntry>[];
  final SkeletonDefinition rig;
  final source = MemoryMotionByteSource();

  Future<LibraryCase> open(int count) async {
    final path = 'catalog-$count.json';
    final bytes = Uint8List.fromList(
      utf8.encode(
        MotionManifest(
          skeletonFingerprint: rig.fingerprint,
          clips: entries.take(count).toList(),
        ).toJsonString(),
      ),
    );
    source.add(path, bytes);
    final sw = Stopwatch()..start();
    final library = await MotionLibrary.open(
      skeleton: rig,
      source: source,
      manifestPath: path,
    );
    final parse = sw.elapsedMicroseconds;
    sw.reset();
    await library.preload([for (int i = 0; i < 5; i++) 'c$i']);
    return LibraryCase(this, count, library, {
      'parseUs': parse,
      'coldLoadUs': sw.elapsedMicroseconds,
      'manifestBytes': bytes.length,
      'payloadBytes': entries
          .take(count)
          .fold<int>(0, (n, e) => n + e.byteLength),
      'residentBytes': library.stats.residentBytes,
      'peakResidentBytes': library.stats.peakResidentBytes,
      'peakReadBytes': library.stats.peakInFlightBytes,
      'decoderScratchBudgetBytes': library.stats.peakDecoderScratchBytes,
    });
  }
}

class LibraryCase {
  LibraryCase(this.corpus, this.count, this.library, this.measurements);
  final Corpus corpus;
  final int count;
  final MotionLibrary library;
  final Row measurements;
  void close() {
    final stats = library.stats;
    if (stats.reads != 5 ||
        stats.pinnedClipCount != 0 ||
        stats.pendingRequestCount != 0 ||
        stats.residentClipCount != 5) {
      throw StateError('unexpected cache activity or leaked leases');
    }
    measurements['payloadReads'] = stats.reads;
    measurements['pinsAfterDispose'] = stats.pinnedClipCount;
    library.dispose();
  }
}

/// Pose-copy boundary for CPU measurements. No GPU is involved.
class Sink implements PoseBinding {
  Sink(SkeletonDefinition rig) : pose = PoseBuffer(rig);
  final PoseBuffer pose;
  int commits = 0;
  @override
  SkeletonDefinition get skeleton => pose.skeleton;
  @override
  bool isAttached = true;
  @override
  void detach() => isAttached = false;
  @override
  void commitPose(PoseBuffer input) {
    pose.copyFrom(input);
    commits++;
  }
}

class Playback {
  Playback(this.data, this.active) {
    final rig = data.corpus.rig;
    final id = rig.sourceToRuntime;
    left = TwoBoneIK(id[1], id[2], id[3]);
    right = TwoBoneIK(id[4], id[5], id[6]);
    sink = Sink(rig);
    final sw = Stopwatch()..start();
    final plan = AnimationGraph(
      id: 'baseline',
      inputs: [Parameter('turn', ParameterKind.boolean, false)],
      nodes: [
        for (int i = 0; i < active; i++)
          Clip(
            'p$i',
            'c${i % 5}',
            phase: i * .037,
            rate: 1 + i * .012,
            events: i == 0
                ? [
                    {'id': 'land', 'time': .37, 'bone': 'j3'},
                  ]
                : const [],
          ),
        Blend('base', {for (int i = 0; i < active; i++) 'p$i': 1 + i}),
        Blend('branch', {'base': 1, 'p0': 1}),
        BlendByBool('select', 'turn', 'base', 'branch', fade: .24),
        AnimationSlot('slot', 'select', mask: 'torso'),
      ],
      masks: {'torso': 'j7'},
      actions: [
        Montage(
          'wave',
          'slot',
          entry: 'start',
          tracks: {'clip': 'c4'},
          sections: {
            'start': {
              'track': 'clip',
              'events': [
                {'id': 'cue', 'time': .32},
              ],
            },
          },
        ),
      ],
      output: 'slot',
    ).compile(skeleton: rig, library: data.library);
    compileUs = sw.elapsedMicroseconds;
    buffers = plan.describe()['buffers'] as int;
    actor = plan.createInstance(binding: sink, id: 'benchmark');
    sw.reset();
    advance();
    firstUs = sw.elapsedMicroseconds;
    final counters = actor.inspect()['samples'] as Map;
    if (counters.length != active || counters.values.any((n) => n != 1)) {
      throw StateError('shared node resampled: $counters');
    }
    if (actor.sampledTracks != rig.jointCount * active ||
        actor.sampledJoints != rig.jointCount * active ||
        actor.poseBufferCount != buffers) {
      throw StateError('unexpected track count or buffer lifetime');
    }
    actor.listen((event) {
      events++;
      for (final unit in event.id.codeUnits) {
        eventHash = (eventHash * 31 + unit) & 0x3fffffff;
      }
      eventHash = (eventHash * 31 + frame) & 0x3fffffff;
    });
  }
  final LibraryCase data;
  final int active;
  late final int buffers, compileUs, firstUs;
  late final Sink sink;
  late final AnimationInstance actor;
  late final TwoBoneIK left, right;
  int frame = 0,
      events = 0,
      eventHash = 0,
      poseHash = 0,
      tracks = 0,
      joints = 0;
  double maxError = 0;
  void _feet(PoseBuffer pose) {
    final l = left.solve(
      pose,
      const V3(-.15, .04, 0),
      pole: const V3(-.15, .45, -1),
    );
    final r = right.solve(
      pose,
      const V3(.15, .04, 0),
      pole: const V3(.15, .45, -1),
    );
    maxError = max(maxError, max(l.error, r.error));
  }

  void advance() {
    frame++;
    // Flip again before the 240ms cross-fade completes, every 2 seconds.
    if (frame % 120 == 15) actor.set('turn', true);
    if (frame % 120 == 21) actor.set('turn', false);
    if (frame % 120 == 30) actor.playMontage('wave');
    actor.step(1 / 60, correct: _feet);
    tracks += actor.sampledTracks;
    joints += actor.sampledJoints;
    if (!actor.commit() || actor.stepCount != frame) {
      throw StateError('missed step');
    }
  }

  void digest() {
    final pose = sink.pose;
    for (final a in [pose.rotations, pose.translations, pose.scales]) {
      for (int i = 0; i < a.length; i++) {
        poseHash = (poseHash * 31 + (a[i] * 1e6).round()) & 0x3fffffff;
      }
    }
  }

  String get key => '${data.corpus.rig.jointCount}/${data.count}/$active';
  Row get work => {
    'joints': sink.pose.jointCount,
    'registered': data.count,
    'active': active,
    'buffers': buffers,
    'compileUs': compileUs,
    'firstFrameUs': firstUs,
    'jointWritesPerCommit': sink.pose.jointCount,
    'fullBaseTracks': active * sink.pose.jointCount,
    'tracks': tracks,
    'sampledJoints': joints,
    'events': events,
    'commits': sink.commits,
    'eventHash': eventHash,
    'poseHash': poseHash,
    'maxFootErrorM': maxError,
  };
  void dispose() {
    if (!maxError.isFinite || maxError > .00001 || sink.commits != frame) {
      throw StateError('incorrect contact or commit: $work');
    }
    actor.dispose();
  }
}

void checkParity(List<Playback> cases) {
  final seen = <String, String>{};
  for (final p in cases) {
    final key = '${p.sink.pose.jointCount}/${p.active}';
    final signature =
        '${p.tracks}/${p.joints}/${p.buffers}/${p.poseHash}/${p.events}/${p.eventHash}/${p.sink.commits}';
    if (seen.putIfAbsent(key, () => signature) != signature) {
      throw StateError('output changed with catalog size: ${p.key}');
    }
  }
}
