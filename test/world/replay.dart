import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
// The consumer depends on this package. A dependency back creates a cycle.
// ignore: avoid_relative_lib_imports
import '../../example/lib/scenarios/actions.dart';
// The consumer depends on this package. A dependency back creates a cycle.
// ignore: avoid_relative_lib_imports
import '../../example/lib/scenarios/gameplay.dart';

SkeletonDefinition workshopRig(double length) {
  final bytes = File('test/fixtures/workshop/actor.glb').readAsBytesSync();
  final json = jsonDecode(
    utf8.decode(
      bytes.sublist(
        20,
        20 + ByteData.sublistView(bytes).getUint32(12, Endian.little),
      ),
    ),
  );
  final list = List<String>.from(
    jsonDecode(File('test/fixtures/workshop/joints.json').readAsStringSync()),
  );
  final joints = <SkeletonJointInput>[];
  for (final path in list) {
    final names = path.split('/'), id = names.last;
    final node = json['nodes'].singleWhere((v) => v['name'] == id);
    final p = V3.read(List<num>.from(node['translation']));
    final rest = id.endsWith('Foot') || id.endsWith('LowerLeg')
        ? p * length
        : id == 'Hips'
        ? p + V3.up * (.82 * (length - 1))
        : p;
    joints.add(
      SkeletonJointInput(
        id: id,
        name: id,
        path: path,
        parentId: id == 'Hips' ? null : names[names.length - 2],
        restTranslation: rest.xyz,
        restRotation: List<double>.from(node['rotation']),
        restScale: const [1, 1, 1],
      ),
    );
    if (id.endsWith('LowerArm')) {
      final hand = id.replaceAll('LowerArm', 'Hand');
      joints.add(
        SkeletonJointInput(
          id: hand,
          name: hand,
          path: '$path/$hand',
          parentId: id,
          restTranslation: [id.startsWith('Right') ? -.26 : .26, 0, 0],
          restRotation: const [0, 0, 0, 1],
          restScale: const [1, 1, 1],
        ),
      );
    }
  }
  return SkeletonDefinition.build(joints: joints);
}

CompiledGraph compileWorkshop(SkeletonDefinition rig) =>
    makeGraph().compile(skeleton: rig, clips: workshopTakes(rig));
const fallTick = 990;
CharacterInput control(int tick) {
  return CharacterInput(
    move: tick >= 60 && tick < 510 || tick >= 1460
        ? V3.forward
        : tick >= 530 && tick < 630
        ? V3.right
        : V3.zero,
    sprint: tick >= 215 && tick < 510,
    jump: tick >= 263 && tick < 300,
    aim: tick >= 520 && tick < 730,
  );
}

MotorFrame playStep(Playground game, int tick, {MotorFrame? external}) {
  switch (tick) {
    case 530:
      game.instance.playMontage('carry');
    case 600:
      game.instance.playMontage('hit', priority: 4);
    case 625:
      game.instance.playMontage('wave', priority: 6);
    case 730:
      game.teleport(const Placement(V3(6, .2, 0)));
    case 804:
      game.teleport(const Placement());
    case 823:
      game.door(const Placement(V3(-.25, 1.43, -.65)));
    case fallTick:
      game.fall(const V3(0, .15, 5.5));
    case 991:
      game.instance.playMontage('interact', exclusive: true, priority: 99);
  }
  if (tick >= 730 && tick < 804) {
    final support = (game.world as ReferenceWorld).solids.firstWhere(
      (s) => s.id == 'platform',
    );
    support.transform = Placement(
      V3(6 + (tick - 730) * .003, .2, 0),
      Rotation.heading((tick - 730) * .004),
    );
  }
  if (tick > fallTick + 150 && game.physics.mode == PhysicalMode.resting) {
    game.physics.beginRecovery(game.world, game.actor, game.motor.hull(false));
  }
  return game.advance(control(tick), external: external);
}

GraphData sample(Playground g, int tick) {
  return {
    'tick': tick,
    'position': g.actor.position.xyz,
    'heading': g.actor.rotation.heading,
    'bones': g.instance.pose.rotations.toList(),
    'hips': g.last.offset(g.rig['hips']).xyz,
    'events': g.instance.events.map((e) => e.id).toList(),
    'active': g.instance.activeActions,
    'mode': g.physics.mode.name,
    'contacts': g.contacts.map((f) => f.toJson()).toList(),
  };
}
