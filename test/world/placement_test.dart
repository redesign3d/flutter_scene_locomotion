import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'rigs.dart';

const dt = 1 / 120;
void main() {
  final h = HumanoidSkeleton.resolve(
    specimen(RigFamily.mixamo).rig,
    RigFamily.mixamo,
  );
  final rig = h.rig;
  test(
    '040 pole continuity, unreachable, CCD, scoped dependencies and release',
    () {
      final pose = h.reference(),
          ids = h.limb('right', arm: true),
          ik = TwoBoneIK(ids.first, ids[1], ids.last);
      final parent = Placement(const V3(2, .1, 3), Rotation.heading(1.2), 1.3);
      final start = pose.frame(ids.first).position;
      final errors = <Object>[];
      for (final n in [.22, .50, .619, .62, .9, .61, 0.0]) {
        final target = parent.world(start + V3.right * n);
        final res = ik.solve(
          pose,
          target,
          pole: parent.world(start + V3.up),
          parent: parent,
        );
        expect(
          pose.frame(ids[1]).position.y,
          greaterThanOrEqualTo(start.y - 1e-6),
        );
        expect(res.limited, n > .62);
        expect(res.error, n > .62 ? greaterThan(.2) : lessThan(.002));
        errors.add({'reach': n, 'error': res.error});
      }
      pose.resetToReference();
      final chain = [h['rightShoulder'], ...ids];
      final ccd = ChainIK(
        chain,
        iterations: 96,
        tolerance: .001,
        limits: {chain.first: 1.2},
      );
      final goal = parent.world(start + const V3(.35, .11, -.26));
      final result = ccd.solve(pose, goal, parent: parent);
      expect(result.error, lessThan(.005));
      for (final i in chain) {
        expect((pose.offset(i) - h.reference().offset(i)).length, 0);
      }
      JointHandle handle(int i) => JointHandle.of(rig, rig[i].id);
      final joints = ids.map(handle).toList(), look = handle(h['head']);
      final pass = ConstraintPass(
        'hand',
        HandPlacement(joints[0], joints[1], joints[2], const V3(1, .82, .1)),
        target: 'object',
        writes: joints,
      );
      final face = ConstraintPass(
        'aim',
        LookAt({look: 1}),
        target: 'eyes',
        writes: [look],
      );
      final stage = ProceduralPose(rig, [pass, face]);
      expect(
        () => ProceduralPose(rig, [
          pass,
          ConstraintPass(
            'bad',
            face.constraint,
            target: 'eyes',
            writes: [joints.first],
          ),
        ]),
        throwsArgumentError,
      );
      expect(
        () => ProceduralPose(rig, [
          ConstraintPass(
            'cycle',
            face.constraint,
            target: 'x',
            writes: [look],
            after: ['cycle'],
          ),
        ]),
        throwsArgumentError,
      );
      for (int i = 0; i < 90; i++) {
        pose.resetToReference();
        stage.apply(pose, dt, {
          'eyes': const PoseTarget(
            Placement(V3(1, 1.8, -1)),
            space: TargetSpace.component,
          ),
          'object': PoseTarget(Placement(goal + V3.up * (i * .0001))),
        }, parent: parent);
      }
      expect(
        (pose.frame(ids.last, parent).position - goal).length,
        lessThan(.02),
      );
      expect(pose.orientation(h['head']).angle, greaterThan(.1));
      stage.apply(pose, dt, {}, parent: parent);
      expect(stage.weights['hand'], inExclusiveRange(.7, 1));
      for (int i = 0; i < 90; i++) {
        pose.resetToReference();
        stage.apply(pose, dt, {}, parent: parent);
      }
      expect(stage.weights['hand'], 0);
      expect(stage.diagnostics, hasLength(2));
      evidence('040-constraints', {
        'errors': errors,
        'ccd': result.error,
        'iterations': result.iterations,
      });
    },
  );

  test(
    '041/042 support-relative clearance, rotating platform, edges, stride and solved events',
    () {
      final rows = <Object>[];
      for (final kind in [
        'flat',
        'slope',
        'stairs',
        'ledge',
        'platform',
        'loss',
      ]) {
        final ground = Solid(
          'ground',
          const V3(-5, -2, -5),
          V3(kind == 'ledge' ? 0 : 5, 0, 5),
          slope: kind == 'slope' ? tan(pi / 12) : 0,
        );
        final world = ReferenceWorld([
          ground,
          if (kind == 'stairs')
            Solid('step', const V3(0, 0, -1), const V3(1, .1, 1)),
        ]);
        final solver = FootPlacement(h, world),
            stride = StrideWarp(stride: 1.5, duration: 1);
        final i =
            AnimationGraph(
                  id: 'legs',
                  nodes: [Clip('idle', 'idle')],
                  output: 'idle',
                )
                .compile(
                  skeleton: rig,
                  clips: [
                    MotionClip(
                      id: 'idle',
                      skeletonFingerprint: rig.fingerprint,
                      duration: 1,
                    ),
                  ],
                )
                .createInstance();
        double slip = 0, penetration = 0, rawSlip = 0;
        final initial = <String, V3>{};
        final trace = <Object>[], unreachable = <int>[], excluded = <int>[];
        for (int tick = 0; tick < 120; tick++) {
          if (kind == 'platform') {
            ground.transform = Placement(
              V3(.002 * tick, 0, 0),
              Rotation.heading(tick * .008),
            );
          }
          if (kind == 'loss' && tick == 70) world.solids.clear();
          final actor =
              ground.transform * Placement(V3(0, -.045, -.0008 * tick));
          stride.update(dt, const V3(0, 0, -1.5));
          final p = i.propose(dt)!;
          i.resolve(
            p,
            correct: (pose) {
              pose.resetToReference();
              rawSlip = max(rawSlip, tick * .0008);
              final solved = solver.solve(
                pose,
                actor,
                dt,
                const {'left': 1, 'right': 1},
                grounded: true,
                stride: stride,
              );
              for (final f in solved) {
                final unsupported =
                    (kind == 'ledge' && f.side == 'right') ||
                    (kind == 'loss' && tick >= 70);
                if (unsupported) {
                  expect(f.supported, isFalse);
                  continue;
                }
                if (f.error > .005) unreachable.add(tick);
                if (f.transfer || tick < 20) {
                  excluded.add(tick);
                  continue;
                }
                final point = f.hit!.support.local(f.point);
                final base = initial.putIfAbsent(f.side, () => point);
                slip = max(slip, (point - base).flat.length);
                penetration = max(penetration, f.hit!.position.y - f.point.y);
                if (tick % 10 == 0) {
                  trace.add({'tick': tick, ...f.toJson(), 'local': point.xyz});
                }
              }
              i.placeActor(actor);
              i.publishContacts(solved);
            },
          );
          expect(i.events.where((e) => e.kind == 'contact'), isEmpty);
        }
        expect(initial, isNotEmpty);
        expect(slip, lessThanOrEqualTo(.015));
        expect(penetration, lessThanOrEqualTo(.005));
        expect(slip, lessThan(rawSlip));
        expect(unreachable, isEmpty);
        rows.add({
          'case': kind,
          'slip': slip,
          'rawSlip': rawSlip,
          'penetration': penetration,
          'unreachable': unreachable,
          'transferOrAcquiring': excluded.toSet().toList(),
          'samples': trace,
        });
        i.dispose();
      }
      evidence('041-support', rows);
    },
  );

  test(
    '041/042 cadence and reach, stop, toe-off, double support and contact transform',
    () {
      final ground = ReferenceWorld([
        Solid('floor', const V3(-15, -2, -15), const V3(15, 0, 15)),
      ]);
      final counts = <String, int>{};
      final rows = <Object>[];
      for (final k in [.6, .8, 1.0, 1.2, 1.4]) {
        final stride = StrideWarp(stride: 1.5, duration: 1);
        final f = FootPlacement(h, ground), pose = h.reference();
        double travelled = 0, peakSlip = 0, angle = 0;
        final anchors = <String, V3>{};
        final i =
            AnimationGraph(
                  id: 'gait',
                  nodes: [Clip('step', 'walk')],
                  output: 'step',
                )
                .compile(
                  skeleton: rig,
                  clips: [
                    MotionClip(
                      id: 'walk',
                      skeletonFingerprint: rig.fingerprint,
                      duration: 1,
                    ),
                  ],
                )
                .createInstance();
        final ids = <String>[];
        for (int n = 0; n < 240; n++) {
          final speed = k * 1.5;
          stride.update(dt, V3.forward * speed);
          expect(stride.decision, GaitDecision.play);
          expect(stride.cadence * stride.spatial * 1.5, closeTo(speed, 1e-6));
          travelled += speed * dt;
          final actor = Placement(V3(0, -.1, -travelled));
          final t = i.propose(dt)!;
          i.resolve(
            t,
            correct: (out) {
              out.copyFrom(pose);
              final active = n % 60;
              final feet = f.solve(
                out,
                actor,
                dt,
                {
                  'left': active < 16 ? 1 : 0,
                  'right': active >= 30 && active < 46 ? 1 : 0,
                },
                grounded: n < 200,
                stride: stride,
                teleport: n == 210,
              );
              for (final foot in feet) {
                if (foot.weight == 0) {
                  anchors.remove(foot.side);
                  continue;
                }
                final start = anchors.putIfAbsent(foot.side, () => foot.point);
                if (!foot.transfer) {
                  peakSlip = max(peakSlip, (foot.point - start).flat.length);
                }
                angle = max(
                  angle,
                  out.orientation(h['${foot.side}LowerLeg']).angle,
                );
              }
              i.placeActor(actor);
              i.publishContacts(feet);
            },
          );
          for (final e in i.events.where((e) => e.kind == 'contact')) {
            expect(n, lessThan(200));
            expect(
              (V3.read(e.transform!, 12) -
                      V3.read(List<num>.from(e.payload['point'])))
                  .length,
              lessThan(.01),
            );
            expect(e.id, isNot(ids.lastOrNull));
            ids.add(e.id);
          }
        }
        expect(ids.length, greaterThan(4));
        expect(peakSlip, lessThan(.015));
        expect(travelled, closeTo(3 * k, 1e-7));
        rows.add({
          'ratio': k,
          'metres': travelled,
          'slip': peakSlip,
          'cadence': stride.cadence,
          'reach': stride.spatial,
          'knee': angle,
          'events': ids,
        });
        counts[k.toString()] = ids.length;
        stride.update(dt, const V3(0, 0, -10));
        expect(stride.decision, GaitDecision.switchGait);
        stride.update(dt, V3.zero);
        expect(stride.cadence, 0);
        expect(stride.spatial, 1);
        i.dispose();
      }
      evidence('042-warp', {'counts': counts, 'steps': rows});
    },
  );
}
