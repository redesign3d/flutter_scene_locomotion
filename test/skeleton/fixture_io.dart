import 'dart:convert';
import 'dart:io';

import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

final class LoadedFixture {
  const LoadedFixture({
    required this.id,
    required this.json,
    required this.joints,
    required this.palettes,
  });

  final String id;
  final Map<String, Object?> json;
  final List<SkeletonJointInput> joints;
  final List<SkinPaletteInput> palettes;

  SkeletonDefinition build({List<int>? jointOrder}) {
    final ordered = jointOrder == null
        ? joints
        : <SkeletonJointInput>[for (final index in jointOrder) joints[index]];
    return SkeletonDefinition.build(joints: ordered, skinPalettes: palettes);
  }
}

List<double> _toDoubles(Object? value) => <double>[
  for (final entry in (value! as List)) (entry as num).toDouble(),
];

List<List<double>> _toMatrixList(Object? value) => <List<double>>[
  for (final entry in (value! as List)) _toDoubles(entry),
];

LoadedFixture loadFixture(String id) {
  final file = File('test/skeleton/fixtures/$id.input.json');
  final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
  final joints = <SkeletonJointInput>[
    for (final raw in (json['joints']! as List).cast<Map<String, Object?>>())
      SkeletonJointInput(
        id: raw['id']! as String,
        name: raw['name']! as String,
        path: raw['path']! as String,
        parentId: raw['parentId'] as String?,
        restTranslation: _toDoubles(raw['restTranslation']),
        restRotation: _toDoubles(raw['restRotation']),
        restScale: _toDoubles(raw['restScale']),
        tags: <String>[for (final tag in (raw['tags']! as List)) tag as String],
      ),
  ];
  final palettes = <SkinPaletteInput>[
    for (final raw
        in (json['skinPalettes']! as List).cast<Map<String, Object?>>())
      SkinPaletteInput(
        name: raw['name']! as String,
        jointIds: <String>[
          for (final jointId in (raw['jointIds']! as List)) jointId as String,
        ],
        inverseBindMatrices: _toMatrixList(raw['inverseBindMatrices']),
      ),
  ];
  return LoadedFixture(id: id, json: json, joints: joints, palettes: palettes);
}
