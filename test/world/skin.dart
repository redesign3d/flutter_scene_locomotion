import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import '../../tool/fixtures/glb_writer.dart';

/// Build a skinned ellipsoid for each measured segment, including wrists.
/// Positions and inverse binds are rebuilt for each body proportion.
Uint8List skin(SkeletonDefinition rig) {
  final builder = GlbBuilder(), rest = PoseBuffer(rig);
  final vertices = <double>[],
      normals = <double>[],
      weights = <double>[],
      joints = <int>[],
      indices = <int>[];
  void segment(int joint, V3 a, V3 b, double radius) {
    final center = (a + b) * .5,
        delta = b - a,
        half = delta.length * .5 + radius * .55;
    final rot = Rotation.between(V3.up, delta);
    final base = vertices.length ~/ 3;
    for (int row = 0; row <= 10; row++) {
      final t = pi * row / 10;
      for (int n = 0; n < 12; n++) {
        final phi = pi * n / 6,
            v = V3(sin(t) * cos(phi), cos(t), sin(t) * sin(phi));
        vertices.addAll(
          (center + rot.rotate(V3(v.x * radius, v.y * half, v.z * radius))).xyz,
        );
        normals.addAll(
          rot.rotate(V3(v.x / radius, v.y / half, v.z / radius).unit()).xyz,
        );
        joints.addAll([joint, 0, 0, 0]);
        weights.addAll([1, 0, 0, 0]);
        if (row < 10) {
          final i = base + row * 12 + n, k = base + row * 12 + (n + 1) % 12;
          indices.addAll([i, k, i + 12, k, k + 12, i + 12]);
        }
      }
    }
  }

  final binds = <double>[];
  for (final j in rig.joints) {
    final p = rest.frame(j.index), name = j.name;
    final inv = p.inverse;
    for (final axis in [V3.right, V3.up, -V3.forward]) {
      binds.addAll([...inv.rotation.rotate(axis).xyz, 0]);
    }
    binds.addAll([...inv.position.xyz, 1]);
    if (j.parent >= 0) {
      final start = rest.frame(j.parent).position;
      segment(
        j.parent,
        start,
        p.position,
        name.contains('Arm') || name.contains('Hand')
            ? 0.051
            : name.contains('Leg') || name.contains('Foot')
            ? 0.071
            : name == 'Head'
            ? 0.088
            : .13,
      );
    }
    if (name.endsWith('Foot')) {
      segment(
        j.index,
        p.position - V3.up * .053,
        p.position - V3.up * .063 + V3.forward * .14,
        .065,
      );
    }
    if (name == 'Head') {
      segment(
        j.index,
        p.position - V3.up * .07,
        p.position + V3.up * .07,
        .137,
      );
    }
  }
  final count = joints.length ~/ 4;
  return builder.build({
    'asset': {'version': '2.0'},
    'scene': 0,
    'scenes': [
      {
        'nodes': [0, rig.jointCount + 2],
      },
    ],
    'nodes': [
      {
        'name': 'CharacterRoot',
        'children': [1],
      },
      {
        'name': 'RigPivot',
        'children': [for (final root in rig.roots) root + 2],
      },
      for (final j in rig.joints)
        {
          'name': j.name,
          'translation': j.restTranslation,
          'rotation': j.restRotation,
          'scale': j.restScale,
          if (j.children.isNotEmpty)
            'children': [for (final c in j.children) c + 2],
        },
      {'name': 'Actor', 'mesh': 0, 'skin': 0},
    ],
    'materials': [
      {
        'name': 'Teal',
        'doubleSided': true,
        'pbrMetallicRoughness': {
          'baseColorFactor': [.25, .78, .85, 1.0],
          'metallicFactor': 0.0,
          'roughnessFactor': .75,
        },
      },
    ],
    'meshes': [
      {
        'name': 'Body',
        'primitives': [
          {
            'attributes': {
              'POSITION': builder.addFloatAccessor(
                vertices,
                type: 'VEC3',
                count: count,
                min: [
                  for (int j = 0; j < 3; j++)
                    List.generate(
                      count,
                      (k) => vertices[k * 3 + j],
                    ).reduce(min),
                ],
                max: [
                  for (int j = 0; j < 3; j++)
                    List.generate(
                      count,
                      (k) => vertices[k * 3 + j],
                    ).reduce(max),
                ],
              ),
              'NORMAL': builder.addFloatAccessor(
                normals,
                type: 'VEC3',
                count: count,
              ),
              'JOINTS_0': builder.addUint8Vec4(joints),
              'WEIGHTS_0': builder.addFloatAccessor(
                weights,
                type: 'VEC4',
                count: count,
              ),
            },
            'indices': builder.addUint16Indices(indices),
            'material': 0,
          },
        ],
      },
    ],
    'skins': [
      {
        'name': 'Rig',
        'skeleton': 2,
        'joints': [for (final j in rig.joints) j.index + 2],
        'inverseBindMatrices': builder.addMat4Accessor(binds),
      },
    ],
  });
}
