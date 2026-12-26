import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixture_manifest_test.dart' show loadManifest, manifestEntry;
import 'glb_inspection.dart';

Future<Node> _loadGlbAsync(String path) async {
  final bytes = File(path).readAsBytesSync();
  return Node.fromGlbBytes(bytes);
}

Node? _resolvePath(Node sceneRoot, String path) {
  final segments = path.split('/');
  Node? current;
  for (final child in sceneRoot.children) {
    if (child.name == segments.first) {
      current = child;
      break;
    }
  }
  if (current == null) return null;
  for (final segment in segments.skip(1)) {
    Node? next;
    for (final child in current!.children) {
      if (child.name == segment) {
        next = child;
        break;
      }
    }
    if (next == null) return null;
    current = next;
  }
  return current;
}

List<String> _scenePaths(Node root) {
  final paths = <String>[];
  void visit(Node node, String prefix) {
    final path = prefix.isEmpty ? node.name : '$prefix/${node.name}';
    paths.add(path);
    for (final child in node.children) {
      visit(child, path);
    }
  }

  for (final child in root.children) {
    visit(child, '');
  }
  return paths;
}

void _expectCloseList(List<double> actual, List<double> expected, double tol) {
  expect(actual.length, expected.length);
  for (var i = 0; i < actual.length; i++) {
    expect(actual[i], closeTo(expected[i], tol), reason: 'component $i');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SL-001 CPU fixture loading', () {
    test(
      'CPU-only fixtures load through public Flutter Scene Node API',
      () async {
        final manifest = loadManifest();
        final runtimeEntries = (manifest['fixtures'] as List)
            .cast<Map<String, Object?>>()
            .where((entry) => entry['kind'] == 'runtime_asset')
            .toList();
        final cpuEntries = runtimeEntries
            .where((entry) => entry['id'] != 'tiny_character')
            .toList();
        expect(cpuEntries.length, 7);
        for (final entry in cpuEntries) {
          final id = entry['id'] as String;
          final root = await _loadGlbAsync(entry['path'] as String);
          expect(root.children, isNotEmpty, reason: '$id root children');
          final expectedAnimations = (entry['animations'] as List)
              .cast<Map<String, Object?>>();
          final animations = root.parsedAnimations;
          expect(
            animations.map((animation) => animation.name).toList(),
            expectedAnimations.map((animation) => animation['name']).toList(),
            reason: '$id animation names',
          );
          for (var i = 0; i < expectedAnimations.length; i++) {
            expect(
              animations[i].endTime,
              closeTo(
                (expectedAnimations[i]['duration'] as num).toDouble(),
                1e-4,
              ),
              reason: '$id ${animations[i].name} duration',
            );
            expect(animations[i].channels, isNotEmpty, reason: '$id channels');
            expect(
              animations[i].channels.length,
              (expectedAnimations[i]['channels'] as List).length,
              reason: '$id ${animations[i].name} channel count',
            );
          }
          final expectedJoints = (entry['expectedJoints'] as List)
              .cast<Map<String, Object?>>();
          for (final joint in expectedJoints) {
            final node = _resolvePath(root, joint['path'] as String);
            expect(
              node,
              isNotNull,
              reason: '$id path ${joint['path']} exists in loaded hierarchy',
            );
            expect(node!.name, joint['name'], reason: '$id ${joint['path']}');
          }
          // Every loaded node in CPU fixtures must be free of mesh uploads.
          void assertNoUploads(Node node) {
            expect(node.mesh, isNull, reason: '$id node ${node.name} mesh');
            expect(node.skin, isNull, reason: '$id node ${node.name} skin');
            for (final child in node.children) {
              assertNoUploads(child);
            }
          }

          assertNoUploads(root);
        }
      },
    );

    test(
      'tiny_character_cpu preserves hierarchy, rest transforms and negative quaternion sign',
      () async {
        final root = await _loadGlbAsync(
          manifestEntry('tiny_character_cpu')['path'] as String,
        );
        final characterRoot = _resolvePath(root, 'CharacterRoot')!;
        expect(characterRoot.position.x, closeTo(1.5, 1e-6));
        expect(characterRoot.position.y, closeTo(0.25, 1e-6));
        expect(characterRoot.position.z, closeTo(-2.0, 1e-6));
        expect(characterRoot.scale.x, closeTo(0.75, 1e-6));
        expect(characterRoot.scale.y, closeTo(0.75, 1e-6));
        expect(characterRoot.scale.z, closeTo(0.75, 1e-6));
        final yaw = characterRoot.rotation;
        _expectCloseList(
          [yaw.x, yaw.y, yaw.z, yaw.w],
          [0, math.sin(math.pi / 12), 0, math.cos(math.pi / 12)],
          1e-6,
        );

        final paths = _scenePaths(root);
        expect(paths, contains('CharacterRoot/RigPivot/Hips'));
        expect(paths, contains('CharacterRoot/RigPivot/Hips/Spine'));
        expect(paths, contains('CharacterRoot/RigPivot/Hips/Spine/Chest/Head'));
        expect(
          paths,
          contains(
            'CharacterRoot/RigPivot/Hips/Spine/Chest/LeftUpperArm/LeftLowerArm',
          ),
        );
        expect(
          paths,
          contains(
            'CharacterRoot/RigPivot/Hips/LeftUpperLeg/LeftLowerLeg/LeftFoot',
          ),
        );
        expect(paths, contains('CharacterRoot/RigPivot/TinyCharacterMesh'));

        // RightUpperArm rest rotation is authored as the negative-sign
        // equivalent of Rz(+75 degrees).
        final rightUpperArm = _resolvePath(
          root,
          'CharacterRoot/RigPivot/Hips/Spine/Chest/RightUpperArm',
        )!;
        final rotation = rightUpperArm.rotation;
        final half = 75 * math.pi / 180 / 2;
        _expectCloseList(
          [rotation.x, rotation.y, rotation.z, rotation.w],
          [0, 0, -math.sin(half), -math.cos(half)],
          1e-5,
        );
        final animationNames = root.parsedAnimations
            .map((animation) => animation.name)
            .toList();
        expect(animationNames, ['Idle', 'Walk', 'Run', 'Jump']);
      },
    );

    test(
      'tiny_character.glb encodes weighted two-material mesh, skin and transformed ancestor',
      () {
        final entry = manifestEntry('tiny_character');
        expect(entry['id'], 'tiny_character');
        final glb = readGlb(File(entry['path'] as String).readAsBytesSync());
        final json = glb.json;
        final nodes = glbMaps(json['nodes']);
        final materials = glbMaps(json['materials']);
        expect(materials.map((material) => material['name']).toList(), [
          'Body',
          'Accent',
        ]);
        expect(
          materials.every(
            (material) => material['pbrMetallicRoughness'] != null,
          ),
          isTrue,
        );

        final meshes = glbMaps(json['meshes']);
        expect(meshes.length, 1);
        final primitives = glbMaps(meshes.single['primitives']);
        expect(primitives.length, 2);
        expect(primitives.map((primitive) => primitive['material']).toList(), [
          0,
          1,
        ]);

        final skins = glbMaps(json['skins']);
        expect(skins.length, 1);
        final skin = skins.single;
        final jointIndices = (skin['joints'] as List).cast<int>();
        expect(jointIndices.length, 14);
        final jointNames = jointIndices
            .map((index) => nodes[index]['name'])
            .toList();
        expect(jointNames, [
          'Hips',
          'Spine',
          'Chest',
          'Head',
          'LeftUpperArm',
          'LeftLowerArm',
          'RightUpperArm',
          'RightLowerArm',
          'LeftUpperLeg',
          'LeftLowerLeg',
          'LeftFoot',
          'RightUpperLeg',
          'RightLowerLeg',
          'RightFoot',
        ]);
        final inverseBindAccessor = glbMap(
          glbMaps(json['accessors'])[skin['inverseBindMatrices'] as int],
        );
        expect(inverseBindAccessor['type'], 'MAT4');
        expect(inverseBindAccessor['count'], 14);
        final inverseBind = readFloatAccessor(
          glb,
          skin['inverseBindMatrices'] as int,
        );
        expect(inverseBind.length, 14 * 16);
        expect(inverseBind.every((value) => value.isFinite), isTrue);
        expect(skin['skeleton'], jointIndices.first);

        final nodeNamed = <String, Map<String, Object?>>{
          for (final node in nodes) node['name'] as String: node,
        };
        final characterRoot = nodeNamed['CharacterRoot']!;
        expect(characterRoot['translation'], [1.5, 0.25, -2.0]);
        expect(characterRoot['scale'], [0.75, 0.75, 0.75]);
        final meshNode = nodeNamed['TinyCharacterMesh']!;
        expect(meshNode['mesh'], 0);
        expect(meshNode['skin'], 0);
        // Mesh node and skeleton share the transformed non-skeletal ancestor.
        final characterIndex = nodes.indexWhere(
          (node) => node['name'] == 'CharacterRoot',
        );
        final rigPivotIndex = nodes.indexWhere(
          (node) => node['name'] == 'RigPivot',
        );
        expect(
          (characterRoot['children'] as List).map((value) => value as int),
          contains(rigPivotIndex),
        );
        final rigPivotChildren = (nodes[rigPivotIndex]['children'] as List)
            .cast<int>();
        expect(
          rigPivotChildren,
          contains(meshNodeIdentity(nodes, 'TinyCharacterMesh')),
        );
        expect(rigPivotChildren, contains(jointIndices.first));
        expect(characterIndex, isNot(-1));

        final expectedVertices = [
          (glbMap(entry['mesh'])['bodyPrimitiveVertices'] as num).toInt(),
          (glbMap(entry['mesh'])['accentPrimitiveVertices'] as num).toInt(),
        ];
        expect(expectedVertices, [192, 96]);
        var blendedVertices = 0;
        for (
          var primitiveIndex = 0;
          primitiveIndex < primitives.length;
          primitiveIndex++
        ) {
          final primitive = primitives[primitiveIndex];
          final attributes = glbMap(primitive['attributes']);
          expect(
            attributes.keys,
            containsAll(['POSITION', 'NORMAL', 'JOINTS_0', 'WEIGHTS_0']),
          );
          final positions = readFloatAccessor(
            glb,
            attributes['POSITION'] as int,
          );
          final normals = readFloatAccessor(glb, attributes['NORMAL'] as int);
          final joints = readUint8Accessor(glb, attributes['JOINTS_0'] as int);
          final weights = readFloatAccessor(
            glb,
            attributes['WEIGHTS_0'] as int,
          );
          final vertexCount = positions.length ~/ 3;
          expect(vertexCount, expectedVertices[primitiveIndex]);
          expect(normals.length, vertexCount * 3);
          expect(joints.length, vertexCount * 4);
          expect(weights.length, vertexCount * 4);
          expect(positions.every((value) => value.isFinite), isTrue);
          final minPosition = glbMap(
            glbMaps(json['accessors'])[attributes['POSITION'] as int],
          );
          expect(minPosition['min'], isA<List>());
          expect(minPosition['max'], isA<List>());
          for (var vertex = 0; vertex < vertexCount; vertex++) {
            var sum = 0.0;
            var nonzero = 0;
            for (var slot = 0; slot < 4; slot++) {
              final weight = weights[vertex * 4 + slot];
              expect(weight, greaterThanOrEqualTo(0));
              expect(weight, lessThanOrEqualTo(1.0001));
              if (weight > 1e-6) nonzero++;
              sum += weight;
              expect(joints[vertex * 4 + slot], lessThan(jointIndices.length));
            }
            expect(
              sum,
              closeTo(1.0, 1e-5),
              reason: 'weight sum at vertex $vertex',
            );
            if (nonzero > 1) blendedVertices++;
          }
          final indices = readUint16Accessor(glb, primitive['indices'] as int);
          expect(indices.length % 3, 0);
          expect(indices.every((index) => index < vertexCount), isTrue);
          expect(
            indices.length,
            (primitiveIndex == 0
                    ? (glbMap(entry['mesh'])['bodyPrimitiveTriangles'] as num)
                          .toInt()
                    : (glbMap(entry['mesh'])['accentPrimitiveTriangles'] as num)
                          .toInt()) *
                3,
          );
        }
        expect(
          blendedVertices,
          greaterThan(0),
          reason: 'mesh must contain vertices weighted to more than one joint',
        );

        final animations = glbMaps(json['animations']);
        expect(animations.map((animation) => animation['name']).toList(), [
          'Idle',
          'Walk',
          'Run',
          'Jump',
        ]);
        final interpolationsByClip = {
          for (final animation in animations)
            animation['name'] as String: {
              for (final sampler in glbMaps(animation['samplers']))
                sampler['interpolation'] as String,
            },
        };
        expect(interpolationsByClip['Idle'], {'LINEAR'});
        expect(
          interpolationsByClip['Walk'],
          containsAll(['CUBICSPLINE', 'LINEAR']),
        );
        expect(interpolationsByClip['Run'], {'LINEAR'});
        expect(interpolationsByClip['Jump'], {'LINEAR'});
        for (final animation in animations) {
          for (final sampler in glbMaps(animation['samplers'])) {
            final times = readFloatAccessor(glb, sampler['input'] as int);
            expect(times.first, 0.0);
            for (var i = 1; i < times.length; i++) {
              expect(times[i], greaterThan(times[i - 1]));
            }
            final outputs = readFloatAccessor(glb, sampler['output'] as int);
            expect(outputs.every((value) => value.isFinite), isTrue);
          }
        }
      },
    );

    test(
      'tiny_character_cpu retains the full hierarchy and tracks without uploads',
      () {
        final full = readGlb(
          File(
            manifestEntry('tiny_character')['path'] as String,
          ).readAsBytesSync(),
        );
        final cpu = readGlb(
          File(
            manifestEntry('tiny_character_cpu')['path'] as String,
          ).readAsBytesSync(),
        );
        expect(cpu.json['meshes'], isNull);
        expect(cpu.json['materials'], isNull);
        expect(cpu.json['skins'], isNull);
        final fullNodes = glbMaps(full.json['nodes']);
        final cpuNodes = glbMaps(cpu.json['nodes']);
        expect(cpuNodes.length, fullNodes.length);
        for (var i = 0; i < fullNodes.length; i++) {
          for (final key in [
            'name',
            'translation',
            'rotation',
            'scale',
            'children',
          ]) {
            expect(
              cpuNodes[i][key],
              fullNodes[i][key],
              reason: 'node ${fullNodes[i]['name']} field $key',
            );
          }
          expect(cpuNodes[i]['mesh'], isNull);
          expect(cpuNodes[i]['skin'], isNull);
        }
        final fullAnimations = glbMaps(full.json['animations']);
        final cpuAnimations = glbMaps(cpu.json['animations']);
        expect(cpuAnimations.length, fullAnimations.length);
        for (var a = 0; a < fullAnimations.length; a++) {
          final fullAnimation = fullAnimations[a];
          final cpuAnimation = cpuAnimations[a];
          expect(cpuAnimation['name'], fullAnimation['name']);
          final fullChannels = glbMaps(fullAnimation['channels']);
          final cpuChannels = glbMaps(cpuAnimation['channels']);
          expect(cpuChannels.length, fullChannels.length);
          for (var c = 0; c < fullChannels.length; c++) {
            expect(cpuChannels[c]['target'], fullChannels[c]['target']);
            expect(cpuChannels[c]['sampler'], fullChannels[c]['sampler']);
          }
          final fullSamplers = glbMaps(fullAnimation['samplers']);
          final cpuSamplers = glbMaps(cpuAnimation['samplers']);
          expect(cpuSamplers.length, fullSamplers.length);
          for (var s = 0; s < fullSamplers.length; s++) {
            expect(
              cpuSamplers[s]['interpolation'],
              fullSamplers[s]['interpolation'],
            );
            final fullTimes = readFloatAccessor(
              full,
              fullSamplers[s]['input'] as int,
            );
            final cpuTimes = readFloatAccessor(
              cpu,
              cpuSamplers[s]['input'] as int,
            );
            expect(cpuTimes, fullTimes);
            final fullOutput = readFloatAccessor(
              full,
              fullSamplers[s]['output'] as int,
            );
            final cpuOutput = readFloatAccessor(
              cpu,
              cpuSamplers[s]['output'] as int,
            );
            expect(cpuOutput, fullOutput);
          }
        }
      },
    );

    test(
      'negative quaternion fixture has equivalent sign-paired rest rotations',
      () async {
        final glb = readGlb(
          File(
            manifestEntry('negative_quaternion')['path'] as String,
          ).readAsBytesSync(),
        );
        final nodes = glbMaps(glb.json['nodes']);
        final nodeByName = {
          for (final node in nodes) node['name'] as String: node,
        };
        expect(nodeByName['NegIdentity']!['rotation'], [0, 0, 0, -1]);
        expect(nodeByName['PosIdentity']!['rotation'], [0, 0, 0, 1]);
        final negQuarter = (nodeByName['NegQuarter']!['rotation'] as List)
            .cast<num>()
            .map((value) => value.toDouble())
            .toList();
        final posQuarter = (nodeByName['PosQuarter']!['rotation'] as List)
            .cast<num>()
            .map((value) => value.toDouble())
            .toList();
        for (var i = 0; i < 4; i++) {
          expect(negQuarter[i], closeTo(-posQuarter[i], 1e-6));
        }
        final root = await _loadGlbAsync(
          manifestEntry('negative_quaternion')['path'] as String,
        );
        final negQuarterNode = _resolvePath(root, 'Base/NegQuarter')!;
        final posQuarterNode = _resolvePath(root, 'Base/PosQuarter')!;
        // q and -q produce the same rotation matrix.
        final negMatrix = negQuarterNode.localTransform.storage;
        final posMatrix = posQuarterNode.localTransform.storage;
        for (var col = 0; col < 3; col++) {
          for (var row = 0; row < 3; row++) {
            expect(
              negMatrix[col * 4 + row],
              closeTo(posMatrix[col * 4 + row], 1e-6),
              reason: 'rotation cell col $col row $row',
            );
          }
        }
      },
    );

    test(
      'malformed GLB fixtures fail through Flutter Scene public import API',
      () async {
        for (final id in [
          'bad_magic',
          'truncated_header',
          'invalid_json_chunk',
          'out_of_range_node',
        ]) {
          final path = manifestEntry(id)['path'] as String;
          await expectLater(
            Node.fromGlbBytes(File(path).readAsBytesSync()),
            throwsA(anything),
            reason: id,
          );
        }
        final zeroRoot = await _loadGlbAsync(
          manifestEntry('zero_duration_clips')['path'] as String,
        );
        expect(
          zeroRoot.parsedAnimations.map((animation) => animation.name).toList(),
          ['Idle', 'Walk', 'Run', 'Jump'],
        );
        expect(
          zeroRoot.parsedAnimations.every(
            (animation) => animation.endTime == 0,
          ),
          isTrue,
        );
      },
    );
  });
}

int meshNodeIdentity(List<Map<String, Object?>> nodes, String name) =>
    nodes.indexWhere((node) => node['name'] == name);
