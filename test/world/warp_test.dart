import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'rigs.dart';

void main() {
  test(
    '043 doors, moving handle, obstruction, loss, priority, vault and cancellation',
    () {
      final rig = HumanoidSkeleton.resolve(
        specimen(RigFamily.mixamo).rig,
        RigFamily.mixamo,
      );
      final pose = rig.reference(), rows = <Object>[];
      for (final kind in [
        'door',
        'moving',
        'blocked',
        'lost',
        'cancel',
        'vault',
        'snapshot',
        'late',
      ]) {
        for (final offset in [-.5, .05, .38]) {
          final scale = offset > 0 ? 1.24 : 1.0;
          var actor = Placement(
            V3(offset, 0, .05),
            Rotation.heading(offset),
            scale,
          );
          final socket = kind == 'vault'
              ? const Placement()
              : const Placement(V3(.51, 1.49, -.27));
          final target =
              Placement(
                V3(0, kind == 'vault' ? 1 : 0, -.8),
                Rotation.heading(.14),
                scale,
              ) *
              socket;
          final warp = MotionWarp([
            WarpWindow(
              'main',
              .1,
              .9,
              effector: kind == 'vault' ? null : 'rightHand',
              y: kind == 'vault',
              socket: socket,
              priority: 1,
              snapshot: kind == 'snapshot',
            ),
            WarpWindow('other', .1, .9),
          ]);
          final world = ReferenceWorld([
            if (kind == 'blocked')
              Solid('door', const V3(-2, -1, -.48), const V3(2, 2, -.46)),
          ]);
          final path = <Object>[];
          const step = RootMotionDelta(z: -.005);
          for (int i = 0; i < 100; i++) {
            final time = i / 100;
            if (i == 50 && kind == 'cancel') warp.cancel();
            final handle = Placement(
              target.position +
                  V3.right *
                      (kind == 'moving' || kind == 'snapshot' ? time * .08 : 0),
              target.rotation,
              scale,
            );
            final delta = warp.propose(
              actor,
              step,
              step.repeat(max(0, 89 - i)),
              time,
              (i + 1) / 100,
              {
                if ((kind != 'lost' || i < 50) && (kind != 'late' || i >= 35))
                  'main': handle,
              },
            );
            if (i < 10 || i >= 90) expect(delta, same(step));
            final next = delta.place(actor);
            final result = world.sweep(
              actor.position,
              next.position - actor.position,
              const Hull(radius: .08),
              supported: false,
            );
            actor = Placement(result.position, next.rotation, scale);
            pose.resetToReference();
            warp.resolve(
              actor,
              obstructed: result.blocked,
              pose: pose,
              rig: rig,
            );
            if (i % 10 == 0) path.add(actor.position.xyz);
          }
          final r = warp.results.first;
          expect(warp.active, isNull);
          final outcome = switch (kind) {
            'lost' || 'cancel' => WarpOutcome.cancelled,
            'blocked' => WarpOutcome.obstructed,
            _ => WarpOutcome.reached,
          };
          expect(r.outcome, outcome, reason: '$kind $offset $r');
          if (outcome == WarpOutcome.reached) {
            expect(r.metres, lessThan(.02));
            expect(r.radians, lessThan(pi / 90));
          }
          if (kind == 'blocked') expect(actor.position.z, greaterThan(-.41));
          rows.add({
            'case': kind,
            'offset': offset,
            'scale': scale,
            'result': r.outcome.name,
            'metres': r.metres.isFinite ? r.metres : null,
            'angle': r.radians,
            'accepted': path,
          });
        }
      }
      final limited = MotionWarp([WarpWindow('far', 0, 1, maxTranslation: .1)]);
      final proposal = limited.propose(
        const Placement(),
        const RootMotionDelta(),
        const RootMotionDelta(),
        0,
        1,
        {'far': const Placement(V3(2, 0, 0))},
      );
      expect(
        limited.resolve(proposal.place(const Placement()))!.outcome,
        WarpOutcome.limited,
      );
      evidence('043-targets', rows);
    },
  );
}
