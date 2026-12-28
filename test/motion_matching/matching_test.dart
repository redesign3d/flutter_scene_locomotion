import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import '../library/library_test_support.dart';

final rig = buildLibrarySkeleton();
MotionClip take(
  String id, {
  V3 v = V3.zero,
  double yaw = 0,
  bool accelerate = false,
}) {
  final times = [for (int i = 0; i <= 30; i++) i / 30];
  return MotionClip(
    id: id,
    duration: 1,
    skeletonFingerprint: rig.fingerprint,
    tracks: buildLibraryClip(rig, id).tracks,
    rootTrack: RootMotionTrack(
      jointIndex: 0,
      times: Float64List.fromList(times),
      translations: Float64List.fromList([
        for (final t in times) ...(v * (accelerate ? t * t : t)).xyz,
      ]),
      rotations: Float64List.fromList([
        for (final t in times) ...Rotation.heading(t * yaw).xyzw,
      ]),
    ),
    markers: const [MotionMarker(id: 'step', time: .1)],
    contactWindows: const [
      ContactWindow(
        id: 'plant',
        side: 'left',
        startTime: 0,
        endTime: .5,
        loaded: true,
      ),
      ContactWindow(
        id: 'plant2',
        side: 'right',
        startTime: .5,
        endTime: 1,
        loaded: true,
      ),
    ],
  );
}

void evidence(String name, Object data) {
  Directory('build/fg').createSync(recursive: true);
  File('build/fg/$name.json').writeAsStringSync(jsonEncode(data));
}

AnimationGraph graph() => AnimationGraph(
  id: 'demo',
  nodes: [
    Clip('idle', 'idle'),
    MotionMatch('mm', fallback: 'idle'),
  ],
  output: 'mm',
);
void main() {
  test(
    '046 actual and predicted under four headings, braking, turning, obstruction and history reset',
    () {
      final trace = <Object>[];
      final vectors = <List<double>>[];
      for (int mode = 0; mode < 3; mode++) {
        for (int k = 0; k < 4; k++) {
          final h = k * pi / 2, base = V3(k * 2.0, 0, 2.0 - k);
          final world = ReferenceWorld([
            Solid('floor', const V3(-30, -1, -30), const V3(30, 0, 30)),
          ]);
          final a = CharacterController(
            world,
            start: Placement(base, Rotation.heading(h)),
          )..velocity = V3.forward.turn(h) * 1.5;
          final input = CharacterInput(
            frame: MoveFrame.actor,
            move: mode == 2 ? V3.zero : V3.forward,
            turn: mode == 1 ? .8 : 0,
          );
          final forecast = TrajectoryPredictor.predict(a, input);
          expect(a.actor.position, same(base));
          final before = a.actor;
          final history = TrajectoryHistory(
            FeatureSchema(joints: [0]),
            capacity: 60,
          );
          final p = PoseBuffer(rig);
          for (int i = 1; i <= 72; i++) {
            final f = a.step(1 / 120, input);
            history.observe(
              i / 120,
              f.actor,
              p,
              velocity: f.velocity,
              contacts: 1,
              solved: 2,
            );
            if (i % 24 == 0) {
              final point = forecast[i ~/ 24 - 1];
              final actual = (f.actor.position - before.position).turn(-h);
              final error = (point.position - actual).length;
              final angle = atan2(
                sin(f.actor.rotation.heading - h - point.heading),
                cos(f.actor.rotation.heading - h - point.heading),
              ).abs();
              expect(error, lessThan(.01));
              expect(angle, lessThan(pi / 180));
              trace.add([
                mode,
                k,
                i,
                point.position.xyz,
                actual.xyz,
                error,
                angle,
              ]);
            }
          }
          final values = history
              .query(TrajectoryPredictor.predict(a, input))
              .values;
          expect(values.every((x) => x.isFinite || x.isNaN), isTrue);
          if (k == 0) {
            vectors.add(values);
          } else {
            for (int i = 0; i < values.length; i++) {
              if (values[i].isNaN) {
                expect(vectors[mode][i].isNaN, isTrue);
              } else {
                expect(values[i], closeTo(vectors[mode][i], 1e-6));
              }
            }
          }
          expect(history.length, 60);
          expect(history.solvedContacts, 2);
          expect(history.query([]).contacts, 1);
          history.observe(
            .61,
            const Placement(V3(10, 0, 0)),
            p,
            teleport: true,
          );
          expect(history.length, 1);
          expect(history.query([]).values[8].isNaN, isTrue);
          expect(history.query([]).values[0], 0);
          history.observe(.62, const Placement(), p, attachment: 'car');
          expect(history.length, 1);
          history.observe(.1, const Placement(), p);
          expect(history.length, 1);
        }
      }
      final blocked = CharacterController(
        ReferenceWorld([
          Solid('floor', const V3(-4, -1, -4), const V3(4, 0, 4)),
          Solid('wall', const V3(-1, 0, -.52), const V3(1, 2, -.48)),
        ]),
      );
      final end = TrajectoryPredictor.predict(
        blocked,
        const CharacterInput(move: V3.forward),
      ).last;
      expect(end.position.z, inInclusiveRange(-.21, -.16));
      expect(blocked.actor.position.length, 0);
      evidence('trajectory', {'samples': trace, 'blocked': end.position.xyz});
    },
  );
  test(
    '047 shared descriptors, mirrored sides, clip windows, derivatives, schema and CLI recipe',
    () {
      final straight = take('walk', v: V3.right),
          schema = FeatureSchema(joints: [0], mirror: {0: 0});
      final db = PoseDatabase.bake(rig, [
        PoseSource(straight, mirrored: true),
      ], schema: schema);
      final same = PoseDatabase.decode(
        db.encode(),
        skeleton: rig,
        expected: schema,
        revisions: db.revisions,
      );
      expect(same.encode(), db.encode());
      expect(same.candidates, hasLength(60));
      final history = TrajectoryHistory(schema),
          pose = PoseBuffer(rig),
          sampler = ClipSampler(straight);
      for (int j = 0; j <= 27; j++) {
        final t = j / 30;
        sampler.sampleAt(pose, t);
        history.observe(
          t,
          Placement(V3(t, 0, 0)),
          pose,
          phase: t,
          contacts: j < 15 ? 1 : 2,
        );
      }
      final live = history.query([
        for (final t in [.2, .4, .6]) PathSample(t, V3.right * t, V3.right, 0),
      ]);
      final baked = db.features(27);
      for (int k = 0; k < schema.width; k++) {
        expect(
          baked.values[k],
          closeTo(live.values[k], 1e-5),
          reason: 'feature $k',
        );
      }
      expect(baked.values[48], closeTo(.6, 1e-6));
      expect(db.features(57).values[0], closeTo(-1, 1e-6));
      expect(db.features(57).contacts, 1);
      final turn = take('turn', yaw: -pi / 2),
          acc = take('accelerate', v: V3.right, accelerate: true);
      final other = PoseDatabase.bake(rig, [
        PoseSource(turn),
        PoseSource(acc),
        PoseSource(take('still')),
      ]);
      expect(other.features(15).values[0], closeTo(29 / 30, 1e-5));
      expect(other.features(59).values[0], closeTo(0, 1e-5));
      expect(other.features(60).values[3], closeTo(-pi / 2, 1e-5));
      expect(other.features(60).values[54], closeTo(sin(-.6 * pi / 2), 1e-5));
      expect(
        () => PoseDatabase.bake(rig, [PoseSource(turn, loop: false)]),
        throwsA(isA<SceneLocomotionException>()),
      );
      final limited = PoseDatabase.bake(rig, [
        PoseSource(
          turn,
          loop: false,
          before: turn,
          after: turn,
          entries: [(start: .3, end: .5)],
          exits: [(start: .55, end: .7)],
        ),
      ]);
      expect(limited.candidates.where((a) => a.canEnter), hasLength(6));
      final q = PoseSearch(limited);
      expect(
        q.find(limited.features(1)).best!.pose.time,
        inInclusiveRange(.3, .49999),
      );
      expect(
        q
            .find(
              limited.features(1),
              filter: const MatchFilter(continuing: 12),
            )
            .best!
            .row,
        12,
      );
      expect(
        () => PoseDatabase.bake(rig, [
          PoseSource(turn, asymmetric: true, mirrored: true),
        ], schema: schema),
        throwsA(anything),
      );
      expect(
        () => PoseDatabase.decode(db.encode(), revisions: {'walk': 'bad'}),
        throwsA(anything),
      );
      expect(
        () => PoseDatabase.decode(db.encode(), expected: FeatureSchema(hz: 60)),
        throwsA(anything),
      );
      expect(() => FeatureSchema(offsets: [.4, 0]), throwsA(anything));
      final bad = db.encode();
      bad[25] ^= 1;
      expect(() => PoseDatabase.decode(bad), throwsA(anything));
      evidence('rig', rig.toJson());
      evidence('recipe', {
        'rig': 'rig.json',
        'sources': [
          {'file': 'walk.motion', 'mirror': true},
        ],
        'schema': schema.toJson(),
      });
      File(
        'build/fg/walk.motion',
      ).writeAsBytesSync(MotionClipCodec.encode(straight));
      evidence('database', {
        'inventory': db.inspect(),
        'bytes': db.encode().length,
        'live': live.values,
        'baked': baked.values,
      });
    },
  );
  test(
    '048/049 future and phase change choices, constant intent, filters, replay, fallback and root authority',
    () {
      final clips = [
        take('idle'),
        take('left', v: -V3.right),
        take('right', v: V3.right),
      ];
      final db = PoseDatabase.bake(rig, [
        for (final c in clips.skip(1)) PoseSource(c, tags: {c.id}),
      ]);
      final compiled = AnimationGraph.fromJson(
        graph().toJson(),
      ).compile(skeleton: rig, clips: clips);
      final actor = compiled.createInstance();
      actor.step(.01);
      expect(actor.matchStatus('mm')['reason'], 'unavailable');
      actor.attachDatabase('mm', db);
      List<PathSample> path(double x) => [
        for (final t in [.2, .4, .6])
          PathSample(t, V3(x * t, 0, 0), V3(x, 0, 0), 0),
      ];
      for (final x in [-1.0, 1.0]) {
        for (final phase in [.2, .7]) {
          actor.matchIntent(
            'mm',
            localVelocity: V3.zero,
            path: path(x),
            phase: phase,
            teleport: true,
          );
          actor.step(.01);
          final info = actor.matchStatus('mm');
          expect(info['clip'], x < 0 ? 'left' : 'right');
          expect(info['time'], closeTo(phase + .01, .001));
          expect(actor.events.where((e) => e.id == 'step'), isEmpty);
          expect(actor.lastMotion.x, closeTo(x * .01, 1e-5));
        }
      }
      actor.reset();
      final d = AnimationDebugger(actor, capacity: 700);
      final data = <Object>[];
      for (int i = 0; i < 600; i++) {
        actor.matchIntent('mm', localVelocity: V3.right);
        actor.step(1 / 60);
        final m = actor.matchStatus('mm');
        expect(m['switches'], 1);
        if (i % 30 == 0) data.add([i, m]);
      }
      final trace = AnimationTrace.fromJson(
        jsonDecode(jsonEncode(d.exportJson())),
      );
      expect(
        trace.verify(compiled, configure: (a) => a.attachDatabase('mm', db)),
        isNull,
      );
      d.dispose();
      actor.matchIntent('mm', localVelocity: -V3.right, locked: true);
      actor.step(1 / 60);
      expect(actor.matchStatus('mm')['clip'], 'right');
      actor.matchIntent('mm', localVelocity: -V3.right);
      actor.step(1 / 60);
      expect(actor.matchStatus('mm')['clip'], 'left');
      final snapshot = jsonDecode(jsonEncode(actor.checkpoint()));
      actor.step(.02);
      final expected = actor.pose.translations[1];
      actor.restore(snapshot);
      actor.step(.02);
      expect(actor.pose.translations[1], closeTo(expected, 1e-8));
      actor.matchIntent('mm', localVelocity: V3.right, tags: {'absent'});
      actor.step(.01);
      expect(actor.matchStatus('mm')['reason'], 'no match');
      expect(actor.pose.translations[1], isPositive);
      evidence('matches', data);
      actor.dispose();
    },
  );
  test(
    '049 only the winning payload loads, stale asynchronous results cannot usurp a newer intent',
    () async {
      final f = LibraryFixture.build(ids: ['left', 'right']),
          source = ControlledByteSource(f.files);
      final lib = await MotionLibrary.open(
        skeleton: f.skeleton,
        source: source,
        manifestPath: f.manifestPath,
      );
      final db = PoseDatabase.bake(f.skeleton, [
        for (final c in f.clips)
          PoseSource(c.clip, velocity: c.id == 'left' ? -V3.right : V3.right),
      ]);
      final actor =
          graph()
              .compile(
                skeleton: f.skeleton,
                clips: [buildLibraryClip(f.skeleton, 'idle')],
                library: lib,
              )
              .createInstance()
            ..attachDatabase('mm', db);
      source.hold = true;
      actor.matchIntent('mm', localVelocity: -V3.right);
      actor.step(.02);
      expect(actor.matchStatus('mm')['reason'], 'loading');
      await Future<void>.delayed(Duration.zero);
      expect(source.pending, hasLength(1));
      final old = source.takePendingAt(0);
      actor.matchIntent('mm', localVelocity: V3.right);
      actor.step(.02);
      await Future<void>.delayed(Duration.zero);
      final fresh = source.takePendingAt(0);
      source.completePending(fresh);
      source.completePending(old);
      await Future<void>.delayed(Duration.zero);
      actor.step(.02);
      expect(actor.matchStatus('mm')['clip'], 'right');
      actor.dispose();
      lib.dispose();
    },
  );
}
