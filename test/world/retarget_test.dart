import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'package:flutter_scene_locomotion/src/import/bvh_parser.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';

import 'rigs.dart';

void main() {
  test('036 anatomical topology, metadata, optional chains, ambiguities', () {
    final rows = <String, Object>{};
    for (final f in RigFamily.values.take(5)) {
      final model = specimen(f);
      final h = HumanoidSkeleton.resolve(
        model.rig,
        f,
        overrides: f == RigFamily.vrm ? vrmPaths() : {},
        effectors: const {'tip': ('leftHand', V3(-.09, 0, 0))},
      );
      final p = h.reference();
      expect(h.limb('left'), hasLength(3));
      expect(h.limb('right', arm: true), hasLength(3));
      expect(h.landmark('tip', p).position.x, lessThan(0));
      expect(h.landmark('rightFoot', p).position.x, greaterThan(0));
      expect(h.landmark('head', p).position.y, greaterThan(1.7));
      expect(h.warnings, isEmpty);
      rows[f.name] = h.report();
    }
    final model = specimen(RigFamily.mixamo)
      ..add('clone', null, V3.zero, display: 'LeftArm');
    expect(
      () => HumanoidSkeleton.resolve(model.rig, RigFamily.mixamo),
      throwsArgumentError,
    );
    expect(
      HumanoidSkeleton.resolve(
        model.rig,
        RigFamily.mixamo,
        overrides: {'leftUpperArm': 'LeftArm'},
      ).confidence['hips'],
      .98,
    );
    expect(
      () => HumanoidSkeleton.resolve(
        model.rig,
        RigFamily.mixamo,
        overrides: {
          'leftUpperArm': 'LeftArm',
          'leftHand': 'RightHand',
          'rightHand': 'LeftHand',
        },
      ),
      throwsArgumentError,
    );
    final missing = HumanoidSkeleton.resolve(
      specimen(RigFamily.ue5, omit: true).rig,
      RigFamily.ue5,
    );
    expect(missing.warnings, hasLength(4));
    final b = Bones()
      ..add('pelvis', null, V3.zero)
      ..add('toe', 'pelvis', V3.forward);
    final partial = HumanoidSkeleton.resolve(
      b.rig,
      RigFamily.custom,
      overrides: {'hips': 'pelvis', 'leftFoot': 'toe'},
    );
    expect(() => partial.limb('left'), throwsArgumentError);
    final tail = HumanoidSkeleton.resolve(
      b.rig,
      RigFamily.generic,
      chains: {
        'tail': ['pelvis', 'toe'],
      },
    );
    final retarget = SkeletonRetargeter(tail, tail);
    final source = tail.reference()..orient(0, Rotation.heading(1));
    final out = tail.reference();
    retarget.apply(source, out);
    expect(out.orientation(0).heading, closeTo(1, 1e-8));
    evidence('036-profiles', rows);
  });

  test(
    '037 BVH T pose to UE5 A pose, five motions, rig cache, masks, anchors, policies',
    () {
      // Compose a genuine BVH hierarchy from the authored Mixamo layout.
      final b = specimen(RigFamily.mixamo), names = <String>[];
      String joint(SkeletonJointInput j) {
        names.add(j.id);
        final children = b.inputs.where((x) => x.parentId == j.id);
        return '''${j.parentId == null ? 'ROOT' : 'JOINT'} ${j.id}
{
 OFFSET ${j.restTranslation.join(' ')}
 CHANNELS ${j.parentId == null ? '6 Xposition Yposition Zposition' : '3'} Zrotation Xrotation Yrotation
 ${children.isEmpty ? 'End Site { OFFSET 0 0.02 0 }' : children.map(joint).join('\n')}
}''';
      }

      final hierarchy = joint(b.inputs.first), rows = <Object>[];
      for (final action in ['walk', 'run', 'turn', 'reach', 'jump']) {
        String frame(int tick) {
          final u = tick / 60, phase = sin(u * pi * 2);
          return [
            0,
            .96 + (action == 'jump' ? 0.36 * sin(pi * u) : 0),
            0,
            for (final n in names) ...[
              0,
              n.contains('UpLeg')
                  ? (n.startsWith('Left') ? 1 : -1) *
                        phase *
                        (action == 'run' ? 51 : 21)
                  : n == 'RightArm' && action == 'reach'
                  ? phase * 45
                  : 0,
              n == 'Hips' && action == 'turn'
                  ? u * 135
                  : n == 'Spine'
                  ? phase * 15
                  : 0,
            ],
          ].join(' ');
        }

        final asset = BvhImporter.parse(
          '''HIERARCHY
$hierarchy
MOTION
Frames: 61
Frame Time: 0.016666666666666666
${List.generate(61, frame).join('\n')}
''',
          options: const BvhImportOptions(
            sourceId: 'actions',
            basis: SourceBasis(
              rightAxis: '+X',
              upAxis: '+Y',
              forwardAxis: '-Z',
              rightHanded: true,
              unitScaleMetres: 1,
            ),
          ),
        );
        final rig = SkeletonDefinition.build(
          joints: [
            for (final j in asset.skeleton.joints)
              SkeletonJointInput(
                id: j.id,
                name: j.name,
                path: j.path,
                parentId: j.parentId,
                restTranslation: j.restTranslation,
                restRotation: j.restRotation,
                restScale: j.restScale,
              ),
          ],
        );
        final src = HumanoidSkeleton.resolve(rig, RigFamily.mixamo),
            dst = HumanoidSkeleton.resolve(
              specimen(RigFamily.ue5, size: 1.26).rig,
              RigFamily.ue5,
              calibration: const {
                'leftUpperArm': Rotation.identity,
                'rightUpperArm': Rotation.identity,
              },
            );
        final tracks =
            [
              for (final tr in asset.takes.first.tracks)
                MotionTrack(
                  jointIndex: rig.indexOfId(tr.jointId)!,
                  channel: tr.channel,
                  interpolation: tr.interpolation,
                  times: Float64List.fromList(tr.times),
                  values: Float64List.fromList(tr.values),
                ),
            ]..sort(
              (a, b) => a.jointIndex == b.jointIndex
                  ? a.channel.index - b.channel.index
                  : a.jointIndex - b.jointIndex,
            );
        final clip = MotionClip(
          id: action,
          duration: asset.takes.first.duration,
          skeletonFingerprint: rig.fingerprint,
          tracks: tracks,
          markers: [
            MotionMarker(
              id: 'contact',
              time: .25,
              side: 'left',
              bone: rig[src['leftFoot']].id,
            ),
          ],
          rootTrack: RootMotionTrack(
            jointIndex: src['hips'],
            times: Float64List.fromList([0, 1]),
            translations: Float64List.fromList([0, 0, 0, 0, 0, -1]),
            rotations: Float64List.fromList([0, 0, 0, 1, 0, 0, 0, 1]),
          ),
        );
        final cache = <String, SkeletonRetargeter>{};
        for (final mode in TravelPolicy.values) {
          SkeletonRetargeter create() => SkeletonRetargeter(
            src,
            dst,
            cache: cache,
            travel: mode,
            weights: {'rightLowerArmTwist': .5, 'spine0': .3},
          );
          final mapper = create();
          expect(create(), same(mapper));
          expect(mapper.chainScales['leftFoot'], closeTo(1.26, 1e-7));
          final mask = mapper.mask(
            BoneMask.resolve(rig, rig[src['leftUpperArm']].id),
          );
          expect(mask.weights[dst['leftHand']], 1);
          final rest = dst.reference();
          Map<String, V3> anchors(double time) => time < .4 || time > .6
              ? {}
              : {
                  'leftFoot':
                      rest.frame(dst['leftFoot']).position +
                      const V3(0, .1, .07),
                  'rightHand':
                      rest.frame(dst['rightHand']).position +
                      const V3(-.22, 0, -.07),
                };
          final baked = mapper.bake(
            clip,
            anchors: action == 'reach' ? anchors : null,
          );
          expect(
            baked.rootTrack!.translations.last,
            closeTo(mode == TravelPolicy.proportional ? -1.26 : -1, 1e-7),
          );
          expect(baked.markers.single.bone, 'foot_l');
          final a = ClipSampler(clip),
              c = ClipSampler(baked),
              x = PoseBuffer(rig),
              y = dst.reference(),
              z = dst.reference();
          double error = 0, angle = 0, anchor = 0, length = 0;
          for (var i = 0; i <= 120; i++) {
            final time = i / 120;
            a.sampleAt(x, time);
            c.sampleAt(z, time);
            final result = mapper.apply(
              x,
              y,
              anchors: action == 'reach' ? anchors(time) : {},
            );
            for (final e in result.entries) {
              final side = e.key.startsWith('left') ? 'left' : 'right';
              final ids = dst.limb(side, arm: side == 'right');
              expect(
                e.value.error,
                lessThan(.02),
                reason:
                    '${e.key} ${e.value} time=$time hips=${y.frame(dst["hips"]).position.xyz} root=${y.frame(ids.first).position.xyz} goal=${anchors(time)[e.key]!.xyz}',
              );
            }
            for (final v in result.values) {
              anchor = max(anchor, v.error);
            }
            for (final j in dst.rig.joints) {
              final p = y.frame(j.index), q = z.frame(j.index);
              error = max(error, (p.position - q.position).length);
              angle = max(angle, (p.rotation.inverse * q.rotation).angle);
              if (j.index != dst['hips']) {
                length = max(
                  length,
                  (y.offset(j.index) - rest.offset(j.index)).length,
                );
              }
            }
            expect(y.orientation(dst.rig.resolveName('sword')).angle, 0);
          }
          expect(error, lessThan(.002));
          expect(angle, lessThan(pi / 360));
          expect(length, lessThan(1e-6));
          expect(anchor, lessThan(.02));
          expect(
            mapper
                .apply(
                  x,
                  y,
                  anchors: {'leftFoot': const V3(0, 8, 2)},
                )['leftFoot']!
                .limited,
            isTrue,
          );
          rows.add({
            'clip': action,
            'policy': mode.name,
            'position': error,
            'angle': angle,
            'anchor': anchor,
            'length': length,
          });
        }
      }
      evidence('037-remap', rows);
    },
  );
}
