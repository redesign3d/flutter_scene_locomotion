import 'dart:convert';
import 'dart:io';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

void evidence(String id, Object data) {
  final dir = Directory('build/world-evidence')..createSync(recursive: true);
  File('${dir.path}/$id.json').writeAsStringSync(jsonEncode(data));
}

class Bones {
  final paths = <String, String>{};
  final inputs = <SkeletonJointInput>[];
  void add(
    String name,
    String? parent,
    V3 p, {
    Rotation r = Rotation.identity,
    String? display,
  }) {
    final path = paths[name] = parent == null ? name : '${paths[parent]}/$name';
    inputs.add(
      SkeletonJointInput(
        id: name,
        name: display ?? name,
        path: path,
        parentId: parent,
        restTranslation: p.xyz,
        restRotation: r.xyzw,
        restScale: const [1, 1, 1],
      ),
    );
  }

  SkeletonDefinition get rig => SkeletonDefinition.build(joints: inputs);
}

/// Independently authored metric rigs. Branching twist helpers on UE,
/// intervening half segments on Rigify, opaque node indices for VRM.
Bones specimen(RigFamily family, {double size = 1, bool omit = false}) {
  final ue = family == RigFamily.ue4 || family == RigFamily.ue5,
      quinn = family == RigFamily.ue5;
  final def = family == RigFamily.rigify, vrm = family == RigFamily.vrm;
  final b = Bones();
  final hips = ue
      ? 'pelvis'
      : def
      ? 'DEF-spine'
      : vrm
      ? 'j0'
      : 'Hips';
  if (ue) b.add('root', null, V3.zero);
  b.add(
    hips,
    ue ? 'root' : null,
    V3(0, .96 * size, 0),
    display: family == RigFamily.mixamo ? 'mixamorig:Hips' : null,
  );
  final segments = ue
      ? [for (int i = 1; i <= (quinn ? 5 : 3); i++) 'spine_0$i']
      : def
      ? ['DEF-spine.001', 'DEF-spine.002', 'DEF-spine.003']
      : vrm
      ? ['j1', 'j2']
      : ['Spine', 'Spine1', 'Spine2'];
  var top = hips;
  for (final name in segments) {
    b.add(name, top, V3(0, .53 / segments.length, 0));
    top = name;
  }
  var neck = top;
  for (final name
      in ue
          ? ['neck_01', if (quinn) 'neck_02', 'head']
          : def
          ? ['DEF-spine.004', 'DEF-spine.005', 'DEF-spine.006']
          : vrm
          ? ['j3', 'j4']
          : ['Neck', 'Head']) {
    b.add(name, neck, const V3(0, .15, 0));
    neck = name;
  }
  for (final l in [true, false]) {
    final s = l ? 'l' : 'r', side = l ? 'Left' : 'Right', k = l ? -1.0 : 1.0;
    final ids = ue
        ? [
            for (final p in [
              'thigh',
              'calf',
              'foot',
              'ball',
              'clavicle',
              'upperarm',
              'lowerarm',
              'hand',
            ])
              '${p}_$s',
          ]
        : def
        ? [
            for (final p in [
              'thigh',
              'shin',
              'foot',
              'toe',
              'shoulder',
              'upper_arm',
              'forearm',
              'hand',
            ])
              'DEF-$p.${s.toUpperCase()}',
          ]
        : vrm
        ? [for (int i = 0; i < 8; i++) 'j${i + (l ? 5 : 13)}']
        : [
            for (final p in [
              'UpLeg',
              'Leg',
              'Foot',
              'ToeBase',
              'Shoulder',
              'Arm',
              'ForeArm',
              'Hand',
            ])
              '$side$p',
          ];
    b.add(ids[0], hips, V3(k * .10, 0, 0));
    String half(int i, V3 span) {
      if (!def) return ids[i];
      final name = '${ids[i]}.001';
      b.add(name, ids[i], span * .5);
      return name;
    }

    final leg = V3(0, -.44 * size, 0),
        arm = V3(k * .31, 0, 0),
        m = def ? 0.5 : 1.0;
    b.add(ids[1], half(0, leg), leg * m);
    b.add(ids[2], half(1, leg), leg * m);
    b.add(ids[3], ids[2], const V3(0, -.06, -.13));
    b.add(ids[4], top, V3(k * .09, 0, 0));
    b.add(
      ids[5],
      ids[4],
      V3(k * .12, 0, 0),
      r: ue ? Rotation.axis(V3.forward, .62 * k) : Rotation.identity,
    );
    b.add(ids[6], half(5, arm), arm * m);
    b.add(ids[7], half(6, arm), arm * m);
    if (ue && !omit) {
      for (final i in [0, 1, 5, 6]) {
        final base = ids[i].split('_').first;
        b.add('${base}_twist_01_$s', ids[i], (i < 2 ? leg : arm) * .54);
        if (quinn) {
          b.add('${base}_twist_02_$s', ids[i], (i < 2 ? leg : arm) * .8);
        }
      }
      b.add('ik_foot_$s', 'root', V3(k * .1, .08, 0));
    }
  }
  if (ue) b.add('sword', 'hand_r', const V3(.1, 0, 0));
  return b;
}

Map<String, String> vrmPaths() {
  final names = [
    'hips',
    'spine',
    'chest',
    'neck',
    'head',
    for (final s in ['left', 'right'])
      for (final n in [
        'UpperLeg',
        'LowerLeg',
        'Foot',
        'Toes',
        'Shoulder',
        'UpperArm',
        'LowerArm',
        'Hand',
      ])
        '$s$n',
  ];
  return vrmBones(
    {
      'humanoid': {
        'humanBones': {
          for (final (i, n) in names.indexed) n: {'node': i},
        },
      },
    },
    {for (int i = 0; i < names.length; i++) i: 'j$i'},
  );
}
