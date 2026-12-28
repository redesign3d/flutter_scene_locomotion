import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import '../../benchmarks/runtime/workload.dart' show makeRig, motion, Sink;

void main() {
  test(
    '051 required branches, root and events survive distance, cut, cull, projected size and reset',
    () {
      final rig = makeRig(65), base = motion(rig, 0);
      final clip = MotionClip(
        id: base.id,
        duration: 1,
        skeletonFingerprint: rig.fingerprint,
        tracks: base.tracks,
        markers: const [MotionMarker(id: 'contact', time: .48, bone: 'j3')],
        rootTrack: RootMotionTrack(
          jointIndex: 0,
          times: Float64List.fromList([0, 1]),
          translations: Float64List.fromList([0, 0, 0, 0, 0, -1]),
          rotations: Float64List.fromList([0, 0, 0, 1, 0, 0, 0, 1]),
        ),
      );
      final g = AnimationGraph(
        id: 'quality',
        nodes: [Clip('p', clip.id)],
        output: 'p',
      ).compile(skeleton: rig, clips: [clip]);
      final a = Sink(rig), b = Sink(rig);
      final control = g.createInstance(binding: a),
          live = g.createInstance(binding: b);
      final q = CharacterQuality(
        rig,
        requiredJoints: [JointHandle.of(rig, 'j6')],
      );
      live.quality = q;
      final rows = <Object>[];
      int tracks = 0, hidden = 0, events = 0;
      double maxAngle = 0;
      for (int i = 0; i < 480; i++) {
        final k = i % 160;
        final x = k < 20
            ? 5.0
            : k < 30
            ? 12 + sin(k) * .8
            : k < 90
            ? 18.0
            : k < 130
            ? 60.0
            : 5.0;
        q.observe(distance: x, dt: 1 / 60);
        if (k < 30) expect(q.tier, QualityTier.full);
        if (k >= 90 && k < 130) expect(q.tier, QualityTier.offscreen);
        control.step(1 / 60);
        live.step(1 / 60);
        expect(live.events.map((e) => e.id), control.events.map((e) => e.id));
        expect(live.lastMotion.z, closeTo(-1 / 60, 1e-10));
        events += live.events.where((e) => e.id == 'contact').length;
        tracks += control.sampledTracks;
        for (final foot in ['j3', 'j6']) {
          final j = rig.resolveName(foot);
          expect(q.isRequired(j), isTrue);
          for (int p = j; p >= 0; p = rig[p].parent) {
            expect(
              live.pose.rotations.sublist(p * 4, p * 4 + 4),
              control.pose.rotations.sublist(p * 4, p * 4 + 4),
            );
          }
        }
        control.commit();
        if (q.tier == QualityTier.offscreen) {
          expect(live.commit(), isFalse);
          hidden++;
        } else {
          expect(live.commit(), isTrue);
          if (k == 130) expect(b.pose.rotations, a.pose.rotations);
          for (int j = 0; j < rig.jointCount; j++) {
            final delta = b.pose.orientation(j).inverse * a.pose.orientation(j);
            maxAngle = max(maxAngle, 2 * acos(delta.w.abs().clamp(0, 1)));
          }
        }
        rows.add([
          i,
          q.tier.name,
          live.sampledJoints,
          q.commits,
          live.lastMotion.z,
          events,
        ]);
      }
      expect(events, 8);
      expect(hidden, 120);
      expect(b.commits, 360);
      expect(q.statistics['switches'], 9);
      expect(q.statistics['tracks'], lessThan(tracks));
      expect(maxAngle, lessThan(.05));
      final evidence = {
        'policy': q.statistics,
        'events': events,
        'maxVisualErrorRad': maxAngle,
        'fullTracks': tracks,
        'rows': rows,
      };
      Directory('build/quality').createSync(recursive: true);
      File('build/quality/tiers.json').writeAsStringSync(jsonEncode(evidence));
      q.observe(projectedSize: 2, dt: .01, cameraCut: true);
      expect(q.tier, QualityTier.offscreen);
      q.teleport();
      q.observe(projectedSize: 500, dt: .01);
      expect(q.tier, QualityTier.full);
      live.quality = null;
      live.step(.1);
      control.step(.1);
      expect(live.pose.rotations, control.pose.rotations);
      live.dispose();
      control.dispose();
    },
  );
}
