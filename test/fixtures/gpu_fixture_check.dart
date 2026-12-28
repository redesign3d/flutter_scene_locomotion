import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

import 'glb_inspection.dart';

/// Explicitly-invoked GPU fixture check (not discovered by plain
/// `flutter test` because the filename does not end in `_test.dart`):
///
///   fvm flutter test --no-pub --enable-impeller --enable-flutter-gpu \
///     test/fixtures/gpu_fixture_check.dart
///
/// This verifies the SL-001 fixture through Flutter Scene's real GPU upload
/// path: `Node.fromGlbBytes` creates two `SkinnedGeometry` primitives and a
/// `Skin`, `Skin.getJointsTexture` creates a real Impeller joint texture, the
/// rest joint matrices reproduce the non-skeletal parent transform, and a
/// production `LocomotionMixer` walk pose deforms the bound skin. Pixel-level
/// projected-landmark comparison at 1280x720 remains SL-008.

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

List<double> _matStorage(List<double> matrix) => List<double>.from(matrix);

List<double> _multiply(List<double> a, List<double> b) {
  final out = List<double>.filled(16, 0);
  for (var col = 0; col < 4; col++) {
    for (var row = 0; row < 4; row++) {
      var sum = 0.0;
      for (var k = 0; k < 4; k++) {
        sum += a[k * 4 + row] * b[col * 4 + k];
      }
      out[col * 4 + row] = sum;
    }
  }
  return out;
}

List<double> _transformPoint(List<double> m, List<double> v) => [
  m[0] * v[0] + m[4] * v[1] + m[8] * v[2] + m[12],
  m[1] * v[0] + m[5] * v[1] + m[9] * v[2] + m[13],
  m[2] * v[0] + m[6] * v[1] + m[10] * v[2] + m[14],
];

double _distance(List<double> a, List<double> b) {
  var sum = 0.0;
  for (var i = 0; i < 3; i++) {
    final delta = a[i] - b[i];
    sum += delta * delta;
  }
  return math.sqrt(sum);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'GPU path binds tiny_character mesh and skin under transformed parent',
    () async {
      FlutterScene.ensureInitialized();
      const fixturePath = 'test/fixtures/assets/tiny_character.glb';
      final bytes = File(fixturePath).readAsBytesSync();
      final root = await Node.fromGlbBytes(bytes);

      final characterRoot = _resolvePath(root, 'CharacterRoot');
      expect(characterRoot, isNotNull);
      expect(characterRoot!.position.x, closeTo(1.5, 1e-6));
      expect(characterRoot.position.y, closeTo(0.25, 1e-6));
      expect(characterRoot.position.z, closeTo(-2.0, 1e-6));
      expect(characterRoot.scale.x, closeTo(0.75, 1e-6));
      expect(characterRoot.scale.y, closeTo(0.75, 1e-6));
      expect(characterRoot.scale.z, closeTo(0.75, 1e-6));
      final yaw = characterRoot.rotation;
      final halfYaw = 30 * math.pi / 180 / 2;
      expect(yaw.x, closeTo(0, 1e-6));
      expect(yaw.y, closeTo(math.sin(halfYaw), 1e-6));
      expect(yaw.z, closeTo(0, 1e-6));
      expect(yaw.w, closeTo(math.cos(halfYaw), 1e-6));

      // The CPU-only counterpart loads through the same public importer and
      // must preserve the identical transformed ancestor TRS.
      final cpuRoot = await Node.fromGlbBytes(
        File('test/fixtures/assets/tiny_character_cpu.glb').readAsBytesSync(),
      );
      final cpuCharacterRoot = _resolvePath(cpuRoot, 'CharacterRoot');
      expect(cpuCharacterRoot, isNotNull);
      expect(
        cpuCharacterRoot!.position.x,
        closeTo(characterRoot.position.x, 1e-6),
      );
      expect(
        cpuCharacterRoot.position.y,
        closeTo(characterRoot.position.y, 1e-6),
      );
      expect(
        cpuCharacterRoot.position.z,
        closeTo(characterRoot.position.z, 1e-6),
      );
      expect(cpuCharacterRoot.scale.x, closeTo(characterRoot.scale.x, 1e-6));
      expect(cpuCharacterRoot.scale.y, closeTo(characterRoot.scale.y, 1e-6));
      expect(cpuCharacterRoot.scale.z, closeTo(characterRoot.scale.z, 1e-6));
      final cpuYaw = cpuCharacterRoot.rotation;
      expect(cpuYaw.x, closeTo(yaw.x, 1e-6));
      expect(cpuYaw.y, closeTo(yaw.y, 1e-6));
      expect(cpuYaw.z, closeTo(yaw.z, 1e-6));
      expect(cpuYaw.w, closeTo(yaw.w, 1e-6));

      final meshNode = _resolvePath(
        root,
        'CharacterRoot/RigPivot/TinyCharacterMesh',
      );
      expect(meshNode, isNotNull);
      expect(meshNode!.mesh, isNotNull);
      expect(meshNode.mesh!.primitives.length, 2);
      expect(meshNode.mesh!.primitives[0].geometry, isA<SkinnedGeometry>());
      expect(meshNode.mesh!.primitives[1].geometry, isA<SkinnedGeometry>());
      expect(meshNode.mesh!.primitives[0].geometry.localBounds, isNotNull);
      expect(meshNode.mesh!.primitives[1].geometry.localBounds, isNotNull);
      expect(
        meshNode.mesh!.primitives[0].material,
        isA<PhysicallyBasedMaterial>(),
      );
      expect(
        meshNode.mesh!.primitives[1].material,
        isA<PhysicallyBasedMaterial>(),
      );
      expect(
        (meshNode.mesh!.primitives[0].material as PhysicallyBasedMaterial).name,
        'Body',
      );
      expect(
        (meshNode.mesh!.primitives[1].material as PhysicallyBasedMaterial).name,
        'Accent',
      );

      final skin = meshNode.skin;
      expect(skin, isNotNull);
      expect(skin!.joints.length, 14);
      expect(skin.joints.every((joint) => joint != null), isTrue);
      expect(skin.joints.map((joint) => joint!.name).toList(), [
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
      expect(skin.inverseBindMatrices.length, 14);
      expect(skin.getTextureWidth(), 8);
      final texture = skin.getJointsTexture();
      expect(texture, isNotNull);

      // At rest, every joint matrix resolves to the non-skeletal parent's
      // world transform, so the skinned mesh renders under CharacterRoot.
      final parentWorld = _matStorage(characterRoot.globalTransform.storage);
      for (var i = 0; i < skin.joints.length; i++) {
        final joint = skin.joints[i]!;
        final jointMatrix = _multiply(
          _matStorage(joint.globalTransform.storage),
          _matStorage(skin.inverseBindMatrices[i].storage),
        );
        for (var c = 0; c < 16; c++) {
          expect(
            jointMatrix[c],
            closeTo(parentWorld[c], 1e-4),
            reason: 'rest joint matrix $i component $c',
          );
        }
      }

      // Drive a real Walk pose through the production mixer and verify a
      // bound vertex deforms using the GPU-loaded skin joint nodes and inverse
      // binds.
      final mixer = LocomotionMixer(
        root,
        idle: 'Idle',
        walk: (name: 'Walk', strideMetres: 1.77, stanceFraction: 0.55),
        run: (name: 'Run', strideMetres: 2.79, stanceFraction: 0.28),
        jump: 'Jump',
        takeoffSeconds: 0.25,
        touchdownSeconds: 1.0,
      );
      final glb = readGlb(bytes);
      final meshes = glbMaps(glb.json['meshes']);
      final primitive = glbMaps(meshes.single['primitives']).first;
      final attributes = glbMap(primitive['attributes']);
      final positions = readFloatAccessor(glb, attributes['POSITION'] as int);
      final joints = readUint8Accessor(glb, attributes['JOINTS_0'] as int);
      final weights = readFloatAccessor(glb, attributes['WEIGHTS_0'] as int);

      // Pick a vertex with meaningful weight on LeftLowerLeg (joint index 9),
      // which Walk animates significantly.
      var vertexIndex = 0;
      var bestWeight = 0.0;
      for (var vertex = 0; vertex < positions.length ~/ 3; vertex++) {
        for (var slot = 0; slot < 4; slot++) {
          if (joints[vertex * 4 + slot] == 9 &&
              weights[vertex * 4 + slot] > bestWeight) {
            bestWeight = weights[vertex * 4 + slot];
            vertexIndex = vertex;
          }
        }
      }
      expect(bestWeight, greaterThan(0.0));
      final localVertex = [
        positions[vertexIndex * 3],
        positions[vertexIndex * 3 + 1],
        positions[vertexIndex * 3 + 2],
      ];
      final restWorld = _transformPoint(parentWorld, localVertex);
      List<double> skinnedWorld() {
        final result = [0.0, 0.0, 0.0];
        for (var slot = 0; slot < 4; slot++) {
          final weight = weights[vertexIndex * 4 + slot];
          if (weight == 0) continue;
          final jointIndex = joints[vertexIndex * 4 + slot];
          final joint = skin.joints[jointIndex]!;
          final jointMatrix = _multiply(
            _matStorage(joint.globalTransform.storage),
            _matStorage(skin.inverseBindMatrices[jointIndex].storage),
          );
          final skinned = _transformPoint(jointMatrix, localVertex);
          for (var axis = 0; axis < 3; axis++) {
            result[axis] += weight * skinned[axis];
          }
        }
        return result;
      }

      final restSkinned = skinnedWorld();
      expect(_distance(restSkinned, restWorld), lessThan(1e-4));
      mixer.reset();
      mixer.apply();
      for (var tick = 0; tick < 30; tick++) {
        mixer.advance(1 / 120, speed: 1.5);
      }
      mixer.apply();
      final posedWorld = skinnedWorld();
      expect(posedWorld.every((value) => value.isFinite), isTrue);
      expect(
        _distance(posedWorld, restWorld),
        greaterThan(0.01),
        reason: 'walk pose must deform the skinned vertex',
      );
    },
  );
}
