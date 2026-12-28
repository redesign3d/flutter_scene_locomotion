import 'dart:convert';
import 'dart:io';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

/// Shared fixture/skeleton helpers for the SL-008 binding tests.
///
/// The skeleton is built from the fixture's real node hierarchy and manifest
/// joint paths with `SkeletonDefinition.build`, the same public entry point a
/// host uses. Tests may import engine production code only; reference
/// calculations stay in tests.

const String cpuFixturePath = 'test/fixtures/assets/tiny_character_cpu.glb';
const String gpuFixturePath = 'test/fixtures/assets/tiny_character.glb';
const String fixtureManifestPath = 'test/fixtures/manifest.json';

final class FixtureJointSpec {
  const FixtureJointSpec({required this.name, required this.path});
  final String name;
  final String path;
}

List<FixtureJointSpec> fixtureJointSpecs({
  String fixtureId = 'tiny_character',
}) {
  final manifest =
      jsonDecode(File(fixtureManifestPath).readAsStringSync())
          as Map<String, Object?>;
  final fixtures = (manifest['fixtures']! as List).cast<Map<String, Object?>>();
  final fixture = fixtures.firstWhere((entry) => entry['id'] == fixtureId);
  final joints = (fixture['expectedJoints']! as List)
      .cast<Map<String, Object?>>();
  return <FixtureJointSpec>[
    for (final joint in joints)
      FixtureJointSpec(
        name: joint['name']! as String,
        path: joint['path']! as String,
      ),
  ];
}

Node findNodeByPath(Node root, String path) {
  var current = root;
  for (final segment in path.split('/')) {
    Node? next;
    for (final child in current.children) {
      if (child.name == segment) {
        next = child;
        break;
      }
    }
    if (next == null) {
      throw StateError('No node at "$path" under "${root.name}"');
    }
    current = next;
  }
  return current;
}

Future<Node> loadFixtureModel({String path = cpuFixturePath}) async {
  final bytes = File(path).readAsBytesSync();
  return Node.fromGlbBytes(bytes);
}

List<double> nodeTranslation(Node node) {
  final p = node.position;
  return <double>[p.x, p.y, p.z];
}

List<double> nodeRotation(Node node) {
  final r = node.rotation;
  return <double>[r.x, r.y, r.z, r.w];
}

List<double> nodeScale(Node node) {
  final s = node.scale;
  return <double>[s.x, s.y, s.z];
}

List<double> nodeTrs(Node node) => <double>[
  ...nodeTranslation(node),
  ...nodeRotation(node),
  ...nodeScale(node),
];

/// Builds the fixture skeleton definition from the loaded model's real nodes.
///
/// Joint order and paths come from the SL-001 fixture manifest; rest TRS is
/// read from the loaded nodes. Skin palettes use the model's own skin joint
/// order and inverse bind matrices when present (full GPU fixture), otherwise
/// a synthetic identity palette over the same joints (CPU fixture has no
/// uploads).
SkeletonDefinition buildFixtureSkeleton(Node root) {
  final specs = fixtureJointSpecs();
  final paths = <String>{for (final spec in specs) spec.path};
  final inputs = <SkeletonJointInput>[];
  for (final spec in specs) {
    final node = findNodeByPath(root, spec.path);
    String? parentId;
    var bestLength = -1;
    for (final other in specs) {
      if (other.path == spec.path) continue;
      if (!spec.path.startsWith('${other.path}/')) continue;
      if (other.path.length > bestLength) {
        bestLength = other.path.length;
        parentId = other.name;
      }
    }
    inputs.add(
      SkeletonJointInput(
        id: spec.name,
        name: spec.name,
        path: spec.path,
        parentId: parentId,
        restTranslation: nodeTranslation(node),
        restRotation: nodeRotation(node),
        restScale: nodeScale(node),
      ),
    );
  }
  // Sanity: every manifest path resolved to an actual node.
  if (paths.isEmpty) throw StateError('Fixture manifest has no joints');

  final palettes = <SkinPaletteInput>[];
  final meshNode = _findSkinnedNode(root);
  if (meshNode != null && meshNode.skin != null) {
    final skin = meshNode.skin!;
    final idByNodePath = <String, String>{};
    for (final spec in specs) {
      idByNodePath[spec.path] = spec.name;
    }
    final jointIds = <String>[];
    for (final joint in skin.joints) {
      if (joint == null) throw StateError('Fixture skin has a null joint');
      final path = Node.getNamePath(root, joint)!.join('/');
      final id = idByNodePath[path];
      if (id == null) {
        throw StateError('Skin joint path "$path" is not in the skeleton');
      }
      jointIds.add(id);
    }
    palettes.add(
      SkinPaletteInput(
        name: 'TinyCharacterSkin',
        jointIds: jointIds,
        inverseBindMatrices: <List<double>>[
          for (final matrix in skin.inverseBindMatrices)
            List<double>.unmodifiable(matrix.storage.take(16)),
        ],
      ),
    );
  } else {
    palettes.add(
      SkinPaletteInput(
        name: 'SyntheticPalette',
        jointIds: <String>[for (final spec in specs) spec.name],
        inverseBindMatrices: <List<double>>[
          for (var i = 0; i < specs.length; i++) identityMatrix16,
        ],
      ),
    );
  }
  return SkeletonDefinition.build(joints: inputs, skinPalettes: palettes);
}

const List<double> identityMatrix16 = <double>[
  1,
  0,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  0,
  1,
];

Node? _findSkinnedNode(Node root) {
  Node? found;
  void visit(Node node) {
    if (found != null) return;
    if (node.skin != null) {
      found = node;
      return;
    }
    for (final child in node.children) {
      visit(child);
    }
  }

  visit(root);
  return found;
}
