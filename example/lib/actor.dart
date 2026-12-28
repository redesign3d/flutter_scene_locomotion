import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

SkeletonDefinition actorRig(Node root, List<String> paths) {
  final inputs = <SkeletonJointInput>[];
  for (final path in paths) {
    var node = root;
    final parts = path.split('/');
    for (final part in parts) {
      node = node.children.singleWhere((child) => child.name == part);
    }
    final p = node.position, r = node.rotation, s = node.scale;
    final parent = parts[parts.length - 2];
    inputs.add(
      SkeletonJointInput(
        id: parts.last,
        name: parts.last,
        path: path,
        parentId: paths.any((v) => v.endsWith('/$parent')) ? parent : null,
        restTranslation: [p.x, p.y, p.z],
        restRotation: [r.x, r.y, r.z, r.w],
        restScale: [s.x, s.y, s.z],
      ),
    );
  }
  return SkeletonDefinition.build(joints: inputs);
}
