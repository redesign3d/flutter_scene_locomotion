import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/import/fbx_bridge.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_hash.dart';

import 'fbx_test_support.dart';

List<String> expectedCanonicalOrder(Map<String, Object?> boneParents) {
  final children = <String, List<String>>{};
  final roots = <String>[];
  for (final entry in boneParents.entries) {
    final parent = entry.value as String?;
    if (parent == null) {
      roots.add(entry.key);
    } else {
      children.putIfAbsent(parent, () => <String>[]).add(entry.key);
    }
  }
  roots.sort();
  for (final list in children.values) {
    list.sort();
  }
  final ordered = <String>[];
  void visit(String name) {
    ordered.add(name);
    for (final child in children[name] ?? const <String>[]) {
      visit(child);
    }
  }

  for (final root in roots) {
    visit(root);
  }
  return ordered;
}

Map<String, String?> expectedParentById(Map<String, Object?> boneParents) {
  return <String, String?>{
    for (final entry in boneParents.entries) entry.key: entry.value as String?,
  };
}

List<double> matFromTrs(List<double> t, List<double> q, List<double> s) {
  final x = q[0], y = q[1], z = q[2], w = q[3];
  final r = <List<double>>[
    <double>[1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
    <double>[2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
    <double>[2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)],
  ];
  return <double>[
    r[0][0] * s[0],
    r[1][0] * s[0],
    r[2][0] * s[0],
    0,
    r[0][1] * s[1],
    r[1][1] * s[1],
    r[2][1] * s[1],
    0,
    r[0][2] * s[2],
    r[1][2] * s[2],
    r[2][2] * s[2],
    0,
    t[0],
    t[1],
    t[2],
    1,
  ];
}

List<double> matMul(List<double> a, List<double> b) {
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

const List<double> identityMat = <double>[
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

double maxBindIdentityError(SourceSkeleton skeleton) {
  final world = <String, List<double>>{};
  var worst = 0.0;
  for (final joint in skeleton.joints) {
    final local = matFromTrs(
      joint.restTranslation,
      joint.restRotation,
      joint.restScale,
    );
    final parent = joint.parentId == null ? null : world[joint.parentId!];
    world[joint.id] = parent == null ? local : matMul(parent, local);
  }
  for (final skin in skeleton.skins) {
    for (var i = 0; i < skin.jointIds.length; i++) {
      final product = matMul(
        world[skin.jointIds[i]]!,
        skin.inverseBindMatrices[i],
      );
      for (var component = 0; component < 16; component++) {
        final delta = (product[component] - identityMat[component]).abs();
        if (delta > worst) worst = delta;
      }
    }
  }
  return worst;
}

double positionDelta(List<double> a, List<double> b) {
  final dx = a[0] - b[0];
  final dy = a[1] - b[1];
  final dz = a[2] - b[2];
  return math.sqrt(dx * dx + dy * dy + dz * dz);
}

void main() {
  final executable = blender42Path;

  setUpAll(() {
    requireBlenderBinary(executable);
  });

  group('SL-010 skinned FBX character import', () {
    late SourceAsset skinned;

    setUpAll(() async {
      skinned = await BlenderFbxImporter.importFile(
        path: fixturePath('skinned_character.fbx'),
        id: 'hero',
        executable: executable,
        includeCharacter: true,
      );
    });

    test('builds canonical skeleton, skin bind data and embedded take', () {
      final fixture = fixtureEntry('skinned_character');
      expect(skinned.format, SourceFormat.fbx);
      expect(skinned.sourcePath, fixturePath('skinned_character.fbx'));
      expect(skinned.basis.rightAxis, '+X');
      expect(skinned.basis.upAxis, '+Z');
      expect(skinned.basis.forwardAxis, '+Y');
      expect(skinned.basis.rightHanded, isTrue);
      expect(skinned.basis.unitScaleMetres, 1.0);
      expect(skinned.characterGlbName, 'hero.glb');
      expect(skinned.characterGlbBytes, isNotNull);

      final boneParents = (fixture['boneParents']! as Map)
          .cast<String, Object?>();
      final expectedOrder = expectedCanonicalOrder(boneParents);
      final skeleton = skinned.skeleton;
      expect(skeleton.name, 'MixamoRig');
      expect(skeleton.joints, hasLength(14));
      expect(skeleton.joints.map((joint) => joint.id).toList(), expectedOrder);
      expect(
        skeleton.joints.map((joint) => joint.id).toSet(),
        (fixture['canonicalJointNames']! as List).cast<String>().toSet(),
      );
      final parents = expectedParentById(boneParents);
      var previous = <String>{};
      for (final joint in skeleton.joints) {
        expect(previous.contains(joint.id), isFalse);
        expect(joint.parentId, parents[joint.id]);
        if (joint.parentId != null) {
          expect(previous, contains(joint.parentId));
          final parent = skeleton.byId(joint.parentId!)!;
          expect(joint.path, '${parent.path}/${joint.id}');
        } else {
          expect(joint.path, joint.id);
        }
        expect(joint.isSkinJoint, isTrue);
        expect(joint.tags, isEmpty);
        expect(joint.metadata['rawName'], 'mixamorig:${joint.id}');
        expect(joint.metadata['namespace'], 'mixamorig');
        expect(joint.metadata['overrideApplied'], isFalse);
        expect(joint.restTranslation, hasLength(3));
        expect(joint.restRotation, hasLength(4));
        expect(joint.restScale, hasLength(3));
        for (final value in <double>[
          ...joint.restTranslation,
          ...joint.restRotation,
          ...joint.restScale,
        ]) {
          expect(value.isFinite, isTrue);
        }
        final norm = joint.restRotation.fold<double>(
          0,
          (sum, value) => sum + value * value,
        );
        expect(norm, closeTo(1.0, 1e-9));
        previous.add(joint.id);
      }
      expect(skeleton.metadata['profile'], 'mixamo');
      expect(skeleton.metadata['namespace'], 'mixamorig');
      expect(skeleton.metadata['namespacePrefixes'], <String>['mixamorig']);
      expect(skeleton.metadata['armature'], 'MixamoRig');
      expect(skeleton.metadata['skinned'], isTrue);
      expect(skeleton.metadata['rigMeshes'], <String>['Body']);
      expect(skeleton.metadata['unitScaleMetres'], 1.0);

      expect(skeleton.skins, hasLength(1));
      final skin = skeleton.skins.single;
      expect(skin.name, 'Body');
      expect(skin.jointIds, expectedOrder);
      expect(skin.inverseBindMatrices, hasLength(14));
      for (final matrix in skin.inverseBindMatrices) {
        expect(matrix, hasLength(16));
        expect(matrix.every((value) => value.isFinite), isTrue);
      }
      expect(
        maxBindIdentityError(skeleton),
        lessThan(1e-4),
        reason:
            'rest world matrices multiplied by inverse bind matrices yield identity',
      );

      final take = skinned.takes.single;
      expect(skinned.takes, hasLength(1));
      expect(take.id, 'SkinnedWave');
      expect(take.name, 'SkinnedWave');
      expect(take.duration, 1.0);
      expect(take.sourceFps, 30.0);
      expect(take.frameCount, 31);
      expect(take.sourceSkeleton, isNull);
      expect(take.events, isEmpty);
      expect(take.tracks, hasLength(14 * 3));
      final channelsByJoint = <String, Set<MotionChannel>>{};
      for (final track in take.tracks) {
        expect(track.times, hasLength(31));
        expect(track.interpolation, MotionInterpolation.linear);
        expect(track.metadata, isEmpty);
        final components = track.channel == MotionChannel.rotation ? 4 : 3;
        expect(track.values, hasLength(31 * components));
        expect(track.values.every((value) => value.isFinite), isTrue);
        for (var i = 0; i < track.times.length; i++) {
          expect(track.times[i], closeTo(i / 30.0, 1e-12));
          if (i > 0) {
            expect(track.times[i], greaterThan(track.times[i - 1]));
          }
        }
        expect(track.times.first, 0.0);
        expect(track.times.last, take.duration);
        channelsByJoint
            .putIfAbsent(track.jointId, () => <MotionChannel>{})
            .add(track.channel);
      }
      expect(channelsByJoint.keys.toSet(), expectedOrder.toSet());
      for (final channels in channelsByJoint.values) {
        expect(channels, <MotionChannel>{
          MotionChannel.translation,
          MotionChannel.rotation,
          MotionChannel.scale,
        });
      }
      expect(take.metadata['action'], 'MixamoRig|MixamoRig|SkinnedWave');
      expect(take.metadata['takeName'], 'SkinnedWave');
      expect(take.metadata['profile'], 'mixamo');
      expect(take.metadata['namespace'], 'mixamorig');
      expect(take.metadata['embedded'], isTrue);
      expect(take.metadata['fps'], 30.0);
      expect(take.metadata['fpsBase'], 1.0);
      expect(take.metadata['frameStart'], 0);
      expect(take.metadata['frameEnd'], 30);
      expect(take.metadata['frameCount'], 31);

      expect(skinned.metadata['profile'], 'mixamo');
      expect(skinned.metadata['namespace'], 'mixamorig');
      expect(skinned.metadata['blenderVersion'], '4.2.2');
      expect(skinned.metadata['bridgeVersion'], 1);
      final enumerate = (skinned.metadata['enumerate']! as Map)
          .cast<String, Object?>();
      final rigs = (enumerate['rigs']! as List).cast<Map<String, Object?>>();
      expect(rigs, hasLength(1));
      expect(rigs.single['name'], 'MixamoRig');
      expect(rigs.single['boneCount'], 14);
      expect(rigs.single['meshes'], <String>['Body']);
      expect(rigs.single['skinned'], isTrue);
      final rigActions = (rigs.single['actions']! as List)
          .cast<Map<String, Object?>>();
      expect(rigActions, hasLength(1));
      expect(rigActions.single['name'], 'SkinnedWave');
      expect(rigActions.single['rawName'], 'MixamoRig|MixamoRig|SkinnedWave');
      expect(rigActions.single['embedded'], isTrue);
      expect(rigActions.single['frameCount'], 31);
      final actions = (enumerate['actions']! as List)
          .cast<Map<String, Object?>>();
      expect(actions.single['valid'], isTrue);
      expect(actions.single['fcurveCount'], greaterThan(0));
    });

    test(
      'exports character GLB once with weights, materials, bind data and nonanimated bones',
      () {
        final bytes = skinned.characterGlbBytes!;
        final glb = parseGlb(bytes);
        expect(glb.meshes, hasLength(1));
        expect(
          glb.materials.map((material) => material['name']).toList(),
          <String>['BodyMat', 'AccentMat'],
        );
        expect(glb.skins, hasLength(1));
        final skin = glb.skins.single;
        final jointIndices = (skin['joints']! as List).cast<int>();
        expect(jointIndices, hasLength(14));
        expect(skin['inverseBindMatrices'], isA<int>());
        expect(glb.animations, isEmpty);
        final jointNames = jointIndices
            .map((index) => glb.nodes[index]['name'] as String)
            .toList();
        final fixture = fixtureEntry('skinned_character');
        for (final rawName
            in (fixture['authoredJointNames']! as List).cast<String>()) {
          expect(jointNames, contains(rawName));
        }
        for (final nonAnimated
            in (fixture['nonAnimatedBones']! as List).cast<String>()) {
          expect(jointNames, contains(nonAnimated));
        }
        final mesh = glb.meshes.single;
        final primitives = (mesh['primitives']! as List)
            .cast<Map<String, Object?>>();
        expect(primitives, hasLength(2));
        final usedMaterials = primitives
            .map((primitive) => primitive['material'] as int)
            .toSet();
        expect(usedMaterials, <int>{0, 1});

        var multiWeightVertices = 0;
        for (final primitive in primitives) {
          final attributes = (primitive['attributes']! as Map)
              .cast<String, Object?>();
          for (final required in <String>[
            'POSITION',
            'NORMAL',
            'JOINTS_0',
            'WEIGHTS_0',
          ]) {
            expect(attributes, contains(required));
          }
          final weightsAccessor = attributes['WEIGHTS_0']! as int;
          final jointsAccessor = attributes['JOINTS_0']! as int;
          final weights = glb.readFloatAccessor(weightsAccessor);
          final joints = glb.readIntegerAccessor(jointsAccessor);
          expect(weights.length, joints.length);
          expect(weights.length % 4, 0);
          final vertexCount = weights.length ~/ 4;
          expect(vertexCount, greaterThan(0));
          for (var vertex = 0; vertex < vertexCount; vertex++) {
            var sum = 0.0;
            var active = 0;
            for (var component = 0; component < 4; component++) {
              final weight = weights[vertex * 4 + component];
              final joint = joints[vertex * 4 + component];
              expect(weight.isFinite, isTrue);
              expect(weight, greaterThanOrEqualTo(0.0));
              expect(joint, inInclusiveRange(0, jointNames.length - 1));
              sum += weight;
              if (weight > 0.01) active++;
            }
            expect(sum, closeTo(1.0, 1e-4));
            if (active >= 2) multiWeightVertices++;
          }
        }
        expect(
          multiWeightVertices,
          greaterThan(0),
          reason: 'original Hips/Spine blend weights survive export',
        );
      },
    );

    test(
      'exported character.glb world rest and IBMs match SourceAsset skeleton before basis conversion',
      () {
        final bytes = skinned.characterGlbBytes!;
        final glb = parseGlb(bytes);
        final skeleton = skinned.skeleton;
        final sourceWorld = <String, List<double>>{};
        for (final joint in skeleton.joints) {
          final local = matFromTrs(
            joint.restTranslation,
            joint.restRotation,
            joint.restScale,
          );
          final parent = joint.parentId == null
              ? null
              : sourceWorld[joint.parentId!];
          sourceWorld[joint.id] = parent == null
              ? local
              : matMul(parent, local);
        }
        final converter = BasisConverter(skinned.basis);
        final basisMatrix = mat4FromBasisConverter(converter);
        final skin = glb.skins.single;
        final jointNodes = (skin['joints']! as List).cast<int>();
        expect(jointNodes, hasLength(skeleton.joints.length));
        final inverseBinds = glbSkinInverseBindMatrices(glb, 0);
        expect(inverseBinds, hasLength(jointNodes.length));
        final rawToId = <String, String>{
          for (final joint in skeleton.joints)
            joint.metadata['rawName']! as String: joint.id,
        };
        final meshNode = glbMeshNodeForSkin(glb, 0);
        expect(meshNode, isNotNull);
        final meshWorld = glbNodeWorldMatrix(glb, meshNode!);
        var maxMatrixDelta = 0.0;
        var maxPositionDelta = 0.0;
        var maxRotationDelta = 0.0;
        var maxScaleDelta = 0.0;
        var maxBindError = 0.0;
        for (var index = 0; index < jointNodes.length; index++) {
          final node = glb.nodes[jointNodes[index]];
          final rawName = node['name']! as String;
          final jointId = rawToId[rawName];
          expect(
            jointId,
            isNotNull,
            reason: 'GLB joint $rawName maps by rawName',
          );
          final glbWorld = glbNodeWorldMatrix(glb, jointNodes[index]);
          final expectedWorld = matMul(basisMatrix, sourceWorld[jointId!]!);
          maxMatrixDelta = math.max(
            maxMatrixDelta,
            mat4MaxAbsDifference(glbWorld, expectedWorld),
          );
          maxPositionDelta = math.max(
            maxPositionDelta,
            positionDelta(
              matrixTranslation(glbWorld),
              matrixTranslation(expectedWorld),
            ),
          );
          maxRotationDelta = math.max(
            maxRotationDelta,
            quatAngleDegrees(
              quatFromColumnMajorMatrix(glbWorld),
              quatFromColumnMajorMatrix(expectedWorld),
            ),
          );
          final glbScale = matrixScale(glbWorld);
          final expectedScale = matrixScale(expectedWorld);
          for (var component = 0; component < 3; component++) {
            maxScaleDelta = math.max(
              maxScaleDelta,
              (glbScale[component] - expectedScale[component]).abs(),
            );
          }
          final bindProduct = matMul(glbWorld, inverseBinds[index]);
          maxBindError = math.max(
            maxBindError,
            mat4MaxAbsDifference(bindProduct, meshWorld),
          );
        }
        expect(maxMatrixDelta, lessThan(1e-4));
        expect(maxPositionDelta, lessThan(1e-4));
        expect(maxRotationDelta, lessThan(0.05));
        expect(maxScaleDelta, lessThan(1e-4));
        expect(maxBindError, lessThan(1e-4));
        writeArtifact('character_glb_rest.json', <String, Object?>{
          'schemaVersion': 1,
          'fixtureId': 'skinned_character',
          'fixtureSha256': sha256OfFile(fixturePath('skinned_character.fbx')),
          'sourceBasis': skinned.basis.toJson(),
          'glbBytes': bytes.length,
          'glbSha256': motionSha256Hex(bytes),
          'skinPaletteCount': glb.skins.length,
          'jointsCompared': jointNodes.length,
          'meshNode': glb.nodes[meshNode]['name'],
          'maxJointWorldMatrixElementDelta': maxMatrixDelta,
          'maxJointPositionDeltaMetres': maxPositionDelta,
          'maxJointRotationErrorDegrees': maxRotationDelta,
          'maxJointScaleDelta': maxScaleDelta,
          'maxBindProductError': maxBindError,
          'conversion':
              ('glb world = source-basis-to-glTF basis conversion * SourceAsset '
              'source-basis rest world (before SL-012 normalization)'),
          'notes':
              ('GLB node-hierarchy world rest and skin inverse bind matrices are '
              'consistent with the SourceAsset source-basis skeleton rest pose '
              '(world matrices match before basis conversion). Local joint '
              'frames may be rest-corrected when SL-012 derives the canonical '
              'target skeleton from the exported character GLB. FBX-to-GLB '
              'binding/render end-to-end validation is outside SL-010 scope and '
              'owned by SL-016.'),
        });
      },
    );

    test(
      'embedded action inclusion, exclusion and explicit selection',
      () async {
        final logLines = <String>[];
        final characterOnly = await BlenderFbxImporter.importFile(
          path: fixturePath('skinned_character.fbx'),
          id: 'character_only',
          executable: executable,
          includeCharacter: true,
          includeEmbeddedActions: false,
          onLog: logLines.add,
        );
        expect(logLines, isNotEmpty);
        expect(logLines.join('\n'), contains('Blender'));
        expect(characterOnly.takes, isEmpty);
        expect(characterOnly.characterGlbBytes, isNotNull);
        expect(characterOnly.skeleton.joints, hasLength(14));

        final animationOnly = await BlenderFbxImporter.importFile(
          path: fixturePath('skinned_character.fbx'),
          id: 'animation_only',
          executable: executable,
          includeCharacter: false,
        );
        expect(animationOnly.takes, hasLength(1));
        expect(animationOnly.characterGlbBytes, isNull);
        expect(animationOnly.characterGlbName, isNull);

        final excluded = await captureDiagnostic(
          () => BlenderFbxImporter.importFile(
            path: fixturePath('skinned_character.fbx'),
            id: 'explicit_embedded',
            executable: executable,
            includeEmbeddedActions: false,
            takeNames: <String>['SkinnedWave'],
          ),
          'fbx.take_excluded',
          containsText: 'SkinnedWave',
        );
        expect(
          excluded.message,
          contains(fixturePath('skinned_character.fbx')),
        );
        expect(excluded.remediation, contains('includeEmbeddedActions'));
      },
    );
  });

  group('SL-010 animation-only FBX and Mixamo namespaces', () {
    late SourceAsset plain;
    late SourceAsset fractional;

    setUpAll(() async {
      plain = await BlenderFbxImporter.importFile(
        path: fixturePath('take_plain_30fps.fbx'),
        id: 'plain',
        executable: executable,
      );
      fractional = await BlenderFbxImporter.importFile(
        path: fixturePath('take_fractional_fps.fbx'),
        id: 'fractional',
        executable: executable,
      );
    });

    test('extracts zero-mesh takes with reference skeletons and timing', () {
      expect(plain.format, SourceFormat.fbx);
      expect(plain.characterGlbBytes, isNull);
      expect(plain.characterGlbName, isNull);
      expect(plain.skeleton.skins, isEmpty);
      expect(plain.skeleton.joints, hasLength(14));
      expect(
        plain.skeleton.joints.every((joint) => !joint.isSkinJoint),
        isTrue,
      );
      final plainTake = plain.takes.single;
      expect(plainTake.id, 'PlainMarch');
      expect(plainTake.name, 'PlainMarch');
      expect(plainTake.duration, 1.5);
      expect(plainTake.sourceFps, 30.0);
      expect(plainTake.frameCount, 46);
      expect(plainTake.sourceSkeleton, isNotNull);
      expect(
        plainTake.sourceSkeleton!.joints.map((joint) => joint.id).toList(),
        plain.skeleton.joints.map((joint) => joint.id).toList(),
      );
      expect(plainTake.tracks, hasLength(42));
      expect(plainTake.events, isEmpty);
      expect(plainTake.metadata['embedded'], isFalse);
      expect(plainTake.metadata['action'], 'PlainRig|PlainRig|PlainMarch');
      final plainTimes = plainTake.tracks.first.times;
      expect(plainTimes, hasLength(46));
      expect(plainTimes.first, 0.0);
      expect(plainTimes.last, 1.5);
      expect(plainTimes[1], closeTo(1 / 30, 1e-12));
      for (final joint in plain.skeleton.joints) {
        expect(joint.metadata['rawName'], joint.id);
        expect(joint.metadata['namespace'], isNull);
      }
      expect(plain.metadata['namespace'], isNull);

      expect(fractional.characterGlbBytes, isNull);
      expect(fractional.skeleton.skins, isEmpty);
      expect(fractional.skeleton.joints, hasLength(14));
      final fractionalTake = fractional.takes.single;
      expect(fractionalTake.id, 'FractionalSprint');
      expect(fractionalTake.name, 'FractionalSprint');
      expect(fractionalTake.frameCount, 49);
      expect(
        fractionalTake.sourceFps,
        isNot(fractionalTake.sourceFps.roundToDouble()),
      );
      expect(fractionalTake.sourceFps, closeTo(30 / 1.001, 1e-5));
      final expectedDuration = 48 / fractionalTake.sourceFps;
      expect(fractionalTake.duration, closeTo(expectedDuration, 1e-9));
      expect(fractionalTake.duration, closeTo(48 / (30 / 1.001), 1e-4));
      expect(fractionalTake.metadata['frameStart'], 0);
      expect(fractionalTake.metadata['frameEnd'], 48);
      expect(fractionalTake.metadata['frameCount'], 49);
      expect(fractionalTake.metadata['embedded'], isFalse);
      expect(
        fractionalTake.metadata['action'],
        'FractionalRig|FractionalRig|FractionalSprint',
      );
      expect(fractionalTake.sourceSkeleton, isNotNull);
      expect(fractionalTake.tracks, hasLength(42));
      final fractionalTimes = fractionalTake.tracks.first.times;
      expect(fractionalTimes, hasLength(49));
      expect(fractionalTimes.first, 0.0);
      expect(fractionalTimes[1], closeTo(1 / fractionalTake.sourceFps, 1e-12));
      expect(fractionalTimes.last, closeTo(fractionalTake.duration, 1e-12));
      for (var i = 1; i < fractionalTimes.length; i++) {
        expect(fractionalTimes[i], greaterThan(fractionalTimes[i - 1]));
      }
      expect(fractional.metadata['namespace'], 'mixamorig1');
      expect(fractional.skeleton.metadata['namespacePrefixes'], <String>[
        'mixamorig1',
      ]);
      for (final joint in fractional.skeleton.joints) {
        expect(joint.metadata['rawName'], 'mixamorig1:${joint.id}');
        expect(joint.metadata['namespace'], 'mixamorig1');
      }
      // Same canonical skeleton names as the unprefixed and skinned sources.
      expect(
        fractional.skeleton.joints.map((joint) => joint.id).toList(),
        plain.skeleton.joints.map((joint) => joint.id).toList(),
      );
      expect(
        plain.skeleton.joints.map((joint) => joint.id).toSet(),
        (fixtureEntry('take_plain_30fps')['canonicalJointNames']! as List)
            .cast<String>()
            .toSet(),
      );
      expect(
        fractional.skeleton.joints.map((joint) => joint.id).toSet(),
        (fixtureEntry('take_fractional_fps')['canonicalJointNames']! as List)
            .cast<String>()
            .toSet(),
      );
    });

    test(
      'profiles handle namespaced and unprefixed rigs consistently',
      () async {
        final skinned = await BlenderFbxImporter.importFile(
          path: fixturePath('skinned_character.fbx'),
          id: 'namespace_default',
          executable: executable,
        );
        final skinnedRaw = await BlenderFbxImporter.importFile(
          path: fixturePath('skinned_character.fbx'),
          id: 'namespace_raw',
          executable: executable,
          profile: 'raw',
        );
        final skinnedIds = skinned.skeleton.joints
            .map((joint) => joint.id)
            .toList();
        expect(
          skinnedIds,
          plain.skeleton.joints.map((joint) => joint.id).toList(),
        );
        final rawIds = skinnedRaw.skeleton.joints
            .map((joint) => joint.id)
            .toList();
        expect(rawIds, hasLength(14));
        expect(rawIds, contains('mixamorig:Hips'));
        expect(rawIds, isNot(contains('Hips')));
        expect(
          rawIds.toSet(),
          (fixtureEntry('skinned_character')['authoredJointNames']! as List)
              .cast<String>()
              .toSet(),
        );
        expect(skinnedRaw.metadata['namespace'], isNull);
        expect(skinnedRaw.skeleton.metadata['namespacePrefixes'], isEmpty);
        final rawById = <String, SourceJoint>{
          for (final joint in skinnedRaw.skeleton.joints) joint.id: joint,
        };
        for (final joint in skinned.skeleton.joints) {
          final rawJoint = rawById[joint.metadata['rawName'] as String]!;
          expect(rawJoint.metadata['rawName'], joint.metadata['rawName']);
          expect(rawJoint.restTranslation, joint.restTranslation);
          expect(rawJoint.restRotation, joint.restRotation);
          expect(rawJoint.restScale, joint.restScale);
          expect(rawJoint.path, joint.metadata['rawPath']);
          expect(rawJoint.metadata['namespace'], isNull);
        }
        // Raw profile tracks use raw joint ids.
        final rawTake = skinnedRaw.takes.single;
        expect(
          rawTake.tracks.map((track) => track.jointId).toSet(),
          rawIds.toSet(),
        );

        final skinnedGeneric = await BlenderFbxImporter.importFile(
          path: fixturePath('skinned_character.fbx'),
          id: 'namespace_generic',
          executable: executable,
          profile: 'generic',
        );
        final genericIds = skinnedGeneric.skeleton.joints
            .map((joint) => joint.id)
            .toList();
        expect(genericIds, rawIds);
        expect(skinnedGeneric.skeleton.metadata['profile'], 'generic');
        expect(skinnedGeneric.takes.single.metadata['profile'], 'generic');
        expect(skinnedGeneric.metadata['profile'], 'generic');
        expect(skinnedGeneric.metadata['namespace'], isNull);
        expect(skinnedGeneric.skeleton.metadata['namespacePrefixes'], isEmpty);
        final plainGeneric = await BlenderFbxImporter.importFile(
          path: fixturePath('take_plain_30fps.fbx'),
          id: 'plain_generic',
          executable: executable,
          profile: 'generic',
        );
        expect(
          plainGeneric.skeleton.joints.map((joint) => joint.id).toList(),
          plain.skeleton.joints.map((joint) => joint.id).toList(),
        );
        expect(plainGeneric.skeleton.metadata['profile'], 'generic');
        final collisionGeneric = await BlenderFbxImporter.importFile(
          path: fixturePath('namespace_collision.fbx'),
          id: 'collision_generic',
          executable: executable,
          profile: 'generic',
        );
        expect(
          collisionGeneric.skeleton.joints.map((joint) => joint.id).toList(),
          <String>['Hips', 'mixamorig:Hips'],
        );
        expect(collisionGeneric.takes.single.metadata['profile'], 'generic');
        final collisionGenericOverride = await BlenderFbxImporter.importFile(
          path: fixturePath('namespace_collision.fbx'),
          id: 'collision_generic_override',
          executable: executable,
          profile: 'generic',
          sourceRigOverrides: const <String, String>{
            'mixamorig:Hips': 'MixamoHips',
          },
        );
        expect(
          collisionGenericOverride.skeleton.joints
              .map((joint) => joint.id)
              .toList(),
          <String>['Hips', 'MixamoHips'],
        );

        final unknownProfile = await captureDiagnostic(
          () => BlenderFbxImporter.importFile(
            path: fixturePath('skinned_character.fbx'),
            id: 'bad_profile',
            executable: executable,
            profile: 'bogus',
          ),
          'fbx.unknown_profile',
          containsText: fixturePath('skinned_character.fbx'),
        );
        expect(unknownProfile.remediation, contains('mixamo'));
        expect(unknownProfile.remediation, contains('generic'));
        expect(unknownProfile.remediation, contains('raw'));
      },
    );

    test(
      'non-identity FBX PreRotation/PostRotation metadata changes evaluated pose',
      () async {
        final base = await BlenderFbxImporter.importFile(
          path: fixturePath('prepost_base.fbx'),
          id: 'prepost_base',
          executable: executable,
        );
        final rotated = await BlenderFbxImporter.importFile(
          path: fixturePath('prepost_rotation.fbx'),
          id: 'prepost_rotation',
          executable: executable,
        );
        expect(base.skeleton.joints.map((joint) => joint.id).toList(), <String>[
          'Root',
          'Mid',
          'Tip',
        ]);
        expect(
          rotated.skeleton.joints.map((joint) => joint.id).toList(),
          <String>['Root', 'Mid', 'Tip'],
        );
        final baseById = <String, SourceJoint>{
          for (final joint in base.skeleton.joints) joint.id: joint,
        };
        final rotatedById = <String, SourceJoint>{
          for (final joint in rotated.skeleton.joints) joint.id: joint,
        };
        expect(
          quatAngleDegrees(
            baseById['Root']!.restRotation,
            rotatedById['Root']!.restRotation,
          ),
          lessThan(0.01),
        );
        expect(
          quatAngleDegrees(
            baseById['Tip']!.restRotation,
            rotatedById['Tip']!.restRotation,
          ),
          lessThan(0.01),
        );
        final restMidRotationDegrees = quatAngleDegrees(
          baseById['Mid']!.restRotation,
          rotatedById['Mid']!.restRotation,
        );
        expect(restMidRotationDegrees, greaterThan(30.0));
        final rotationProperties = readFbxModelProperties(
          fixturePath('prepost_rotation.fbx'),
        );
        final midProperties = rotationProperties['Mid']!;
        expect(midProperties['RotationActive'], isTrue);
        expect(midProperties['PreRotation'], <double>[0, 0, 30]);
        expect(midProperties['PostRotation'], <double>[0, 0, -20]);
        expect(midProperties['RotationPivot'], <double>[0, 0, 0]);
        final baseTake = base.takes.single;
        final rotatedTake = rotated.takes.single;
        expect(rotatedTake.id, 'PrePostTake');
        expect(rotatedTake.frameCount, 11);
        expect(rotatedTake.sourceFps, 30.0);
        expect(rotatedTake.duration, closeTo(10 / 30, 1e-12));
        final times = rotatedTake.tracks.first.times;
        var maxMidWorldRotationDelta = 0.0;
        var maxTipWorldPositionDelta = 0.0;
        var maxTipWorldRotationDelta = 0.0;
        var maxRootWorldDelta = 0.0;
        for (final frame in <int>[0, 1, 5, 9, 10]) {
          final baseWorld = evaluateTakeWorldRuntime(
            asset: base,
            take: baseTake,
            time: times[frame],
          );
          final rotatedWorld = evaluateTakeWorldRuntime(
            asset: rotated,
            take: rotatedTake,
            time: times[frame],
          );
          maxRootWorldDelta = math.max(
            maxRootWorldDelta,
            positionDelta(
              baseWorld['Root']!.position,
              rotatedWorld['Root']!.position,
            ),
          );
          maxMidWorldRotationDelta = math.max(
            maxMidWorldRotationDelta,
            quatAngleDegrees(
              baseWorld['Mid']!.rotation,
              rotatedWorld['Mid']!.rotation,
            ),
          );
          maxTipWorldPositionDelta = math.max(
            maxTipWorldPositionDelta,
            positionDelta(
              baseWorld['Tip']!.position,
              rotatedWorld['Tip']!.position,
            ),
          );
          maxTipWorldRotationDelta = math.max(
            maxTipWorldRotationDelta,
            quatAngleDegrees(
              baseWorld['Tip']!.rotation,
              rotatedWorld['Tip']!.rotation,
            ),
          );
        }
        expect(maxRootWorldDelta, lessThan(1e-5));
        expect(maxMidWorldRotationDelta, greaterThan(40.0));
        expect(maxMidWorldRotationDelta, lessThan(60.0));
        expect(maxTipWorldPositionDelta, greaterThan(0.2));
        expect(maxTipWorldRotationDelta, greaterThan(40.0));
        expect(maxTipWorldRotationDelta, lessThan(60.0));
        writeArtifact('prepost_rotation_report.json', <String, Object?>{
          'schemaVersion': 1,
          'fixtureControl': 'prepost_base.fbx',
          'fixtureControlSha256': sha256OfFile(fixturePath('prepost_base.fbx')),
          'fixturePrePost': 'prepost_rotation.fbx',
          'fixturePrePostSha256': sha256OfFile(
            fixturePath('prepost_rotation.fbx'),
          ),
          'metadata': midProperties,
          'framesCompared': <int>[0, 1, 5, 9, 10],
          'frameCount': rotatedTake.frameCount,
          'fps': rotatedTake.sourceFps,
          'restMidRotationDeltaDegrees': restMidRotationDegrees,
          'maxRootWorldPositionDeltaMetres': maxRootWorldDelta,
          'maxMidWorldRotationDeltaDegrees': maxMidWorldRotationDelta,
          'maxTipWorldPositionDeltaMetres': maxTipWorldPositionDelta,
          'maxTipWorldRotationDeltaDegrees': maxTipWorldRotationDelta,
        });
      },
    );

    test(
      'object-level animated armature transform is evaluated through the dependency graph',
      () async {
        final asset = await BlenderFbxImporter.importFile(
          path: fixturePath('object_animated.fbx'),
          id: 'object_animated',
          executable: executable,
        );
        expect(
          asset.skeleton.joints.map((joint) => joint.id).toList(),
          <String>['Root', 'Mid', 'Tip'],
        );
        final take = asset.takes.single;
        expect(take.id, 'ObjectAndBoneTake');
        expect(take.frameCount, 13);
        expect(take.sourceFps, 24.0);
        expect(take.duration, closeTo(12 / 24, 1e-12));
        final enumerate = (asset.metadata['enumerate']! as Map)
            .cast<String, Object?>();
        final actions = (enumerate['actions']! as List)
            .cast<Map<String, Object?>>();
        expect(
          actions.single['rawName'],
          'ObjectAnimRig|ObjectAnimRig|ObjectAndBoneTake',
        );
        expect(actions.single['objectLevel'], isTrue);
        expect(actions.single['valid'], isTrue);
        final times = take.tracks.first.times;
        final start = evaluateTakeWorldRuntime(
          asset: asset,
          take: take,
          time: times[0],
        );
        final peak = evaluateTakeWorldRuntime(
          asset: asset,
          take: take,
          time: times[6],
        );
        final end = evaluateTakeWorldRuntime(
          asset: asset,
          take: take,
          time: times[12],
        );
        // Source object translation peak (0.4, 0.2, 0.05) m maps to runtime
        // (0.4, 0.05, -0.2) m by the +X/+Z/+Y -> +X/+Y/-Z basis conversion.
        expect(peak['Root']!.position[0], closeTo(0.4, 1e-4));
        expect(peak['Root']!.position[1], closeTo(0.05, 1e-4));
        expect(peak['Root']!.position[2], closeTo(-0.2, 1e-4));
        expect(start['Root']!.position[0], closeTo(0.0, 1e-5));
        expect(end['Root']!.position[0], closeTo(0.0, 1e-5));
        final objectRotationDelta = quatAngleDegrees(
          start['Root']!.rotation,
          peak['Root']!.rotation,
        );
        expect(
          objectRotationDelta,
          closeTo(0.35 * 180 / math.pi, 0.5),
          reason: 'object-level Z rotation at peak frame',
        );
        final midPeakRotationDeltaDegrees = quatAngleDegrees(
          start['Mid']!.rotation,
          peak['Mid']!.rotation,
        );
        final tipPeakRotationDeltaDegrees = quatAngleDegrees(
          start['Tip']!.rotation,
          peak['Tip']!.rotation,
        );
        expect(midPeakRotationDeltaDegrees, greaterThan(5.0));
        expect(tipPeakRotationDeltaDegrees, greaterThan(5.0));
        final bridgeSource = File(
          '$repositoryRoot/tool/blender/fbx_bridge.py',
        ).readAsStringSync();
        expect(bridgeSource, contains('evaluated_depsgraph_get'));
        expect(bridgeSource, contains('evaluated_get'));
        expect(bridgeSource, contains('pose_bone.matrix'));
        writeArtifact('object_animation_report.json', <String, Object?>{
          'schemaVersion': 1,
          'fixture': 'object_animated.fbx',
          'fixtureSha256': sha256OfFile(fixturePath('object_animated.fbx')),
          'takeId': take.id,
          'rawActionName': actions.single['rawName'],
          'actionObjectLevel': actions.single['objectLevel'],
          'frameCount': take.frameCount,
          'fps': take.sourceFps,
          'durationSeconds': take.duration,
          'framesCompared': <int>[0, 6, 12],
          'startRootPositionRuntimeMetres': start['Root']!.position,
          'peakRootPositionRuntimeMetres': peak['Root']!.position,
          'endRootPositionRuntimeMetres': end['Root']!.position,
          'objectRotationPeakDegrees': objectRotationDelta,
          'midPeakRotationDeltaDegrees': midPeakRotationDeltaDegrees,
          'tipPeakRotationDeltaDegrees': tipPeakRotationDeltaDegrees,
          'evaluatedDepsgraphSourceAssertions': <String>[
            'evaluated_depsgraph_get',
            'evaluated_get',
            'pose_bone.matrix',
          ],
        });
      },
    );

    test('animation-only source fails includeCharacter cleanly', () async {
      final diagnostic = await captureDiagnostic(
        () => BlenderFbxImporter.importFile(
          path: fixturePath('take_plain_30fps.fbx'),
          id: 'no_mesh',
          executable: executable,
          includeCharacter: true,
        ),
        'fbx.missing_character_mesh',
        containsText: fixturePath('take_plain_30fps.fbx'),
      );
      expect(diagnostic.resourceId, fixturePath('take_plain_30fps.fbx'));
      expect(diagnostic.fieldPath, 'includeCharacter');
      expect(diagnostic.remediation, contains('includeCharacter=false'));
    });
  });

  group('SL-010 rig/action enumeration and selection failures', () {
    test(
      'multi-take FBX selects by take name, raw action name and order',
      () async {
        final fixture = fixtureEntry('multi_take');
        final allTakes = await BlenderFbxImporter.importFile(
          path: fixturePath('multi_take.fbx'),
          id: 'multi',
          executable: executable,
        );
        expect(allTakes.skeleton.joints, hasLength(3));
        expect(
          allTakes.skeleton.joints.map((joint) => joint.id).toList(),
          <String>['Root', 'Mid', 'Tip'],
        );
        expect(allTakes.skeleton.skins, isEmpty);
        expect(allTakes.takes.map((take) => take.id).toList(), <String>[
          'MultiOne',
          'MultiTwo',
        ]);
        final one = allTakes.takes[0];
        final two = allTakes.takes[1];
        expect(one.frameCount, 16);
        expect(one.duration, 0.6);
        expect(one.sourceFps, 25.0);
        expect(two.frameCount, 26);
        expect(two.duration, 1.0);
        expect(two.sourceFps, 25.0);
        expect(one.tracks, hasLength(3 * 3));
        expect(two.tracks, hasLength(3 * 3));
        expect(one.sourceSkeleton, isNotNull);
        expect(one.sourceSkeleton!.joints, hasLength(3));
        expect(one.metadata['embedded'], isFalse);
        expect(
          (fixture['actions']! as List)
              .map((entry) => ((entry as Map)['name']) as String)
              .toList(),
          <String>['MultiOne', 'MultiTwo'],
        );

        final selected = await BlenderFbxImporter.importFile(
          path: fixturePath('multi_take.fbx'),
          id: 'multi_selected',
          executable: executable,
          takeNames: <String>['MultiTwo'],
        );
        expect(selected.takes.map((take) => take.id).toList(), <String>[
          'MultiTwo',
        ]);
        expect(selected.takes.single.frameCount, 26);

        final ordered = await BlenderFbxImporter.importFile(
          path: fixturePath('multi_take.fbx'),
          id: 'multi_ordered',
          executable: executable,
          takeNames: <String>['MultiTwo', 'MultiOne'],
        );
        expect(ordered.takes.map((take) => take.id).toList(), <String>[
          'MultiTwo',
          'MultiOne',
        ]);

        final byRaw = await BlenderFbxImporter.importFile(
          path: fixturePath('multi_take.fbx'),
          id: 'multi_raw',
          executable: executable,
          takeNames: <String>['MultiRig|MultiRig|MultiOne'],
        );
        expect(byRaw.takes.single.id, 'MultiOne');
        expect(byRaw.takes.single.frameCount, 16);

        final missing = await captureDiagnostic(
          () => BlenderFbxImporter.importFile(
            path: fixturePath('multi_take.fbx'),
            id: 'multi_missing',
            executable: executable,
            takeNames: <String>['NoSuchTake'],
          ),
          'fbx.take_not_found',
          containsText: fixturePath('multi_take.fbx'),
        );
        expect(missing.message, contains('NoSuchTake'));
        expect(missing.message, contains('MultiOne'));
        expect(missing.message, contains('MultiTwo'));
        expect(missing.fieldPath, 'takeNames');
      },
    );

    test(
      'ambiguous armatures require armature override and enumerate rigs',
      () async {
        final ambiguous = await captureDiagnostic(
          () => BlenderFbxImporter.importFile(
            path: fixturePath('ambiguous_rigs.fbx'),
            id: 'ambiguous',
            executable: executable,
          ),
          'fbx.ambiguous_armature',
          containsText: fixturePath('ambiguous_rigs.fbx'),
        );
        expect(ambiguous.message, contains('RigA'));
        expect(ambiguous.message, contains('RigB'));
        expect(ambiguous.remediation, contains('sourceRigOverrides'));
        expect(ambiguous.fieldPath, 'sourceRigOverrides');

        final rigB = await BlenderFbxImporter.importFile(
          path: fixturePath('ambiguous_rigs.fbx'),
          id: 'rig_b',
          executable: executable,
          sourceRigOverrides: const <String, String>{'armature': 'RigB'},
        );
        expect(rigB.skeleton.name, 'RigB');
        expect(rigB.skeleton.joints.map((joint) => joint.id).toList(), <String>[
          'RootB',
          'MidB',
          'TipB',
        ]);
        expect(rigB.skeleton.skins, isEmpty);
        expect(rigB.takes.single.id, 'TakeB');
        expect(rigB.takes.single.frameCount, 13);
        expect(rigB.takes.single.duration, 0.4);
        expect(rigB.takes.single.sourceSkeleton, isNotNull);
        expect(rigB.characterGlbBytes, isNull);

        final rigA = await BlenderFbxImporter.importFile(
          path: fixturePath('ambiguous_rigs.fbx'),
          id: 'rig_a',
          executable: executable,
          sourceRigOverrides: const <String, String>{'armature': 'RigA'},
          includeCharacter: true,
        );
        expect(rigA.skeleton.name, 'RigA');
        expect(rigA.skeleton.joints.map((joint) => joint.id).toList(), <String>[
          'RootA',
          'ChildA',
        ]);
        expect(rigA.skeleton.skins, hasLength(1));
        expect(rigA.skeleton.skins.single.name, 'RigABody');
        expect(rigA.skeleton.skins.single.jointIds, <String>[
          'RootA',
          'ChildA',
        ]);
        expect(rigA.takes.single.id, 'TakeA');
        expect(rigA.takes.single.frameCount, 11);
        expect(rigA.characterGlbBytes, isNotNull);
        final glb = parseGlb(rigA.characterGlbBytes!);
        expect(glb.skins, hasLength(1));
        expect((glb.skins.single['joints']! as List), hasLength(2));
        final enumerate = (rigA.metadata['enumerate']! as Map)
            .cast<String, Object?>();
        final rigs = (enumerate['rigs']! as List).cast<Map<String, Object?>>();
        expect(rigs, hasLength(2));
        final enumeratedByName = <String, Map<String, Object?>>{
          for (final rig in rigs) rig['name']! as String: rig,
        };
        expect(enumeratedByName['RigA']!['boneCount'], 2);
        expect(enumeratedByName['RigA']!['meshes'], <String>['RigABody']);
        expect(enumeratedByName['RigA']!['skinned'], isTrue);
        expect(
          (enumeratedByName['RigA']!['actions']! as List)
              .map((entry) => ((entry as Map)['name']) as String)
              .toList(),
          <String>['TakeA'],
        );
        expect(enumeratedByName['RigB']!['boneCount'], 3);
        expect(enumeratedByName['RigB']!['meshes'], isEmpty);
        expect(enumeratedByName['RigB']!['skinned'], isFalse);
        expect(
          (enumeratedByName['RigB']!['actions']! as List)
              .map((entry) => ((entry as Map)['name']) as String)
              .toList(),
          <String>['TakeB'],
        );

        final notFound = await captureDiagnostic(
          () => BlenderFbxImporter.importFile(
            path: fixturePath('ambiguous_rigs.fbx'),
            id: 'rig_missing',
            executable: executable,
            sourceRigOverrides: const <String, String>{'armature': 'RigZ'},
          ),
          'fbx.armature_not_found',
          containsText: fixturePath('ambiguous_rigs.fbx'),
        );
        expect(notFound.message, contains('RigZ'));
        expect(notFound.message, contains('RigA'));
        expect(notFound.message, contains('RigB'));
        expect(notFound.remediation, contains('armature'));

        final invalidAction = await captureDiagnostic(
          () => BlenderFbxImporter.importFile(
            path: fixturePath('ambiguous_rigs.fbx'),
            id: 'invalid_action',
            executable: executable,
            sourceRigOverrides: const <String, String>{'armature': 'RigB'},
            takeNames: <String>['TakeA'],
          ),
          'fbx.invalid_action',
          containsText: fixturePath('ambiguous_rigs.fbx'),
        );
        expect(invalidAction.message, contains('TakeA'));
        expect(invalidAction.message, contains('RigA'));
        expect(invalidAction.message, contains('RigB'));
        expect(invalidAction.fieldPath, 'takeNames');
      },
    );

    test('ambiguous takes require exact raw action names', () async {
      final fixture = fixtureEntry('ambiguous_takes');
      final expected = (fixture['expected']! as Map).cast<String, Object?>();
      final rawNames = (expected['rawActionNames']! as List).cast<String>();
      final ambiguous = await captureDiagnostic(
        () => BlenderFbxImporter.importFile(
          path: fixturePath('ambiguous_takes.fbx'),
          id: 'ambiguous_take',
          executable: executable,
        ),
        'fbx.ambiguous_take',
        containsText: fixturePath('ambiguous_takes.fbx'),
      );
      expect(ambiguous.message, contains('DupTake'));
      for (final rawName in rawNames) {
        expect(ambiguous.message, contains(rawName));
      }
      expect(ambiguous.remediation, contains('raw action name'));
      expect(ambiguous.fieldPath, 'takeNames');

      final byDerived = await captureDiagnostic(
        () => BlenderFbxImporter.importFile(
          path: fixturePath('ambiguous_takes.fbx'),
          id: 'ambiguous_derived',
          executable: executable,
          takeNames: <String>['DupTake'],
        ),
        'fbx.ambiguous_take',
        containsText: fixturePath('ambiguous_takes.fbx'),
      );
      expect(byDerived.message, contains('DupTake'));

      final frameCounts = (expected['frameCountsByRawName']! as Map)
          .cast<String, int>();
      for (final rawName in rawNames) {
        final selected = await BlenderFbxImporter.importFile(
          path: fixturePath('ambiguous_takes.fbx'),
          id: 'selected_$rawName',
          executable: executable,
          takeNames: <String>[rawName],
        );
        expect(selected.takes, hasLength(1));
        expect(selected.takes.single.id, 'DupTake');
        expect(selected.takes.single.metadata['action'], rawName);
        expect(selected.takes.single.frameCount, frameCounts[rawName]);
        expect(selected.skeleton.joints, hasLength(2));
      }
    });

    test(
      'namespace collisions and overrides resolve canonical joint names',
      () async {
        final collision = await captureDiagnostic(
          () => BlenderFbxImporter.importFile(
            path: fixturePath('namespace_collision.fbx'),
            id: 'collision',
            executable: executable,
          ),
          'fbx.namespace_collision',
          containsText: fixturePath('namespace_collision.fbx'),
        );
        expect(collision.message, contains('Hips'));
        expect(collision.message, contains('mixamorig:Hips'));
        expect(collision.remediation, contains('sourceRigOverrides'));
        expect(collision.fieldPath, 'sourceRigOverrides');

        final raw = await BlenderFbxImporter.importFile(
          path: fixturePath('namespace_collision.fbx'),
          id: 'collision_raw',
          executable: executable,
          profile: 'raw',
        );
        expect(raw.skeleton.joints.map((joint) => joint.id).toList(), <String>[
          'Hips',
          'mixamorig:Hips',
        ]);
        expect(raw.takes.single.id, 'CollisionTake');
        expect(raw.takes.single.frameCount, 7);

        final overridden = await BlenderFbxImporter.importFile(
          path: fixturePath('namespace_collision.fbx'),
          id: 'collision_override',
          executable: executable,
          sourceRigOverrides: const <String, String>{
            'mixamorig:Hips': 'MixamoHips',
          },
        );
        expect(
          overridden.skeleton.joints.map((joint) => joint.id).toList(),
          <String>['Hips', 'MixamoHips'],
        );
        final renamed = overridden.skeleton.byId('MixamoHips')!;
        expect(renamed.metadata['rawName'], 'mixamorig:Hips');
        expect(renamed.metadata['overrideApplied'], isTrue);
        expect(renamed.metadata['namespace'], 'mixamorig');
        expect(renamed.path, 'MixamoHips');
        final untouched = overridden.skeleton.byId('Hips')!;
        expect(untouched.metadata['rawName'], 'Hips');
        expect(untouched.metadata['overrideApplied'], isFalse);

        final badKey = await captureDiagnostic(
          () => BlenderFbxImporter.importFile(
            path: fixturePath('namespace_collision.fbx'),
            id: 'bad_override_key',
            executable: executable,
            sourceRigOverrides: const <String, String>{'Ghost': 'X'},
          ),
          'fbx.invalid_override',
          containsText: fixturePath('namespace_collision.fbx'),
        );
        expect(badKey.message, contains('Ghost'));
        expect(badKey.message, contains('Hips'));

        final badValue = await captureDiagnostic(
          () => BlenderFbxImporter.importFile(
            path: fixturePath('namespace_collision.fbx'),
            id: 'bad_override_value',
            executable: executable,
            sourceRigOverrides: const <String, String>{
              'mixamorig:Hips': 'bad/name',
            },
          ),
          'fbx.invalid_override',
          containsText: fixturePath('namespace_collision.fbx'),
        );
        expect(badValue.message, contains('mixamorig:Hips'));

        // Explicit override on a non-colliding rig renames id, path and tracks.
        final renamedRig = await BlenderFbxImporter.importFile(
          path: fixturePath('skinned_character.fbx'),
          id: 'renamed_rig',
          executable: executable,
          sourceRigOverrides: const <String, String>{
            'mixamorig:Hips': 'Pelvis',
          },
        );
        final pelvis = renamedRig.skeleton.byId('Pelvis')!;
        expect(pelvis.parentId, isNull);
        expect(pelvis.path, 'Pelvis');
        final spine = renamedRig.skeleton.byId('Spine')!;
        expect(spine.parentId, 'Pelvis');
        expect(spine.path, 'Pelvis/Spine');
        expect(renamedRig.skeleton.byId('Hips'), isNull);
        expect(
          renamedRig.takes.single.tracks.map((track) => track.jointId).toSet(),
          renamedRig.skeleton.joints.map((joint) => joint.id).toSet(),
        );
      },
    );

    test(
      'missing source, malformed FBX and armature-less FBX fail cleanly',
      () async {
        const missingPath = '/tmp/flutter_scene_locomotion_missing_source.fbx';
        final missing = await captureDiagnostic(
          () => BlenderFbxImporter.importFile(
            path: missingPath,
            id: 'missing',
            executable: executable,
          ),
          'fbx.source_missing',
          containsText: missingPath,
        );
        expect(missing.resourceId, missingPath);
        expect(missing.fieldPath, 'path');

        final malformedPath = fixturePath('malformed.fbx');
        final malformed = await captureDiagnostic(
          () => BlenderFbxImporter.importFile(
            path: malformedPath,
            id: 'malformed',
            executable: executable,
          ),
          'fbx.import_failed',
          containsText: malformedPath,
        );
        expect(malformed.resourceId, malformedPath);
        expect(malformed.message, contains('Blender failed to import FBX'));

        final noArmaturePath = fixturePath('no_armature.fbx');
        final noArmature = await captureDiagnostic(
          () => BlenderFbxImporter.importFile(
            path: noArmaturePath,
            id: 'no_armature',
            executable: executable,
          ),
          'fbx.no_armature',
          containsText: noArmaturePath,
        );
        expect(noArmature.resourceId, noArmaturePath);
      },
    );
  });

  group('SL-010 acceptance and version matrix', () {
    test(
      'one skinned FBX plus two unskinned FBXs yields one character and all motions',
      () async {
        final skinned = await BlenderFbxImporter.importFile(
          path: fixturePath('skinned_character.fbx'),
          id: 'hero',
          executable: executable,
          includeCharacter: true,
        );
        final plain = await BlenderFbxImporter.importFile(
          path: fixturePath('take_plain_30fps.fbx'),
          id: 'plain',
          executable: executable,
        );
        final fractional = await BlenderFbxImporter.importFile(
          path: fixturePath('take_fractional_fps.fbx'),
          id: 'fractional',
          executable: executable,
        );
        final takes = <SourceTake>[
          ...skinned.takes,
          ...plain.takes,
          ...fractional.takes,
        ];
        expect(takes.map((take) => take.id).toList(), <String>[
          'SkinnedWave',
          'PlainMarch',
          'FractionalSprint',
        ]);
        expect(takes.map((take) => take.frameCount).toList(), <int>[
          31,
          46,
          49,
        ]);
        expect(takes.map((take) => take.duration).toSet(), hasLength(3));
        expect(plain.takes.single.duration, 1.0 + 0.5);
        expect(
          fractional.takes.single.sourceFps,
          isNot(skinned.takes.single.sourceFps),
        );
        expect(skinned.characterGlbBytes, isNotNull);
        expect(plain.characterGlbBytes, isNull);
        expect(fractional.characterGlbBytes, isNull);
        expect(skinned.skeleton.skins, hasLength(1));
        expect(plain.skeleton.skins, isEmpty);
        expect(fractional.skeleton.skins, isEmpty);
        // All three source rigs canonically agree on joint ids/paths.
        final skinnedPaths = skinned.skeleton.joints
            .map((joint) => joint.path)
            .toList();
        expect(
          plain.skeleton.joints.map((joint) => joint.path).toList(),
          skinnedPaths,
        );
        expect(
          fractional.skeleton.joints.map((joint) => joint.path).toList(),
          skinnedPaths,
        );
        final glb = parseGlb(skinned.characterGlbBytes!);
        expect(glb.meshes, isNotEmpty);
        expect(glb.skins.single['joints'], hasLength(14));
      },
    );

    test('Blender 4.2.2 LTS and 5.3.0 produce identical source assets', () async {
      requireBlenderBinary(blender42Path);
      requireBlenderBinary(blender53Path);
      final info42 = await BlenderFbxImporter.probe(executable: blender42Path);
      final info53 = await BlenderFbxImporter.probe(executable: blender53Path);
      expect(info42.supported, isTrue);
      expect(info53.supported, isTrue);

      final versions = <({String executable, String version})>[
        (executable: blender42Path, version: info42.version),
        (executable: blender53Path, version: info53.version),
      ];
      final results = <String, List<SourceAsset>>{};
      for (final entry in versions) {
        final assets = <SourceAsset>[
          await BlenderFbxImporter.importFile(
            path: fixturePath('skinned_character.fbx'),
            id: 'matrix_skinned',
            executable: entry.executable,
            includeCharacter: true,
          ),
          await BlenderFbxImporter.importFile(
            path: fixturePath('take_plain_30fps.fbx'),
            id: 'matrix_plain',
            executable: entry.executable,
          ),
          await BlenderFbxImporter.importFile(
            path: fixturePath('take_fractional_fps.fbx'),
            id: 'matrix_fractional',
            executable: entry.executable,
          ),
          await BlenderFbxImporter.importFile(
            path: fixturePath('prepost_rotation.fbx'),
            id: 'matrix_prepost',
            executable: entry.executable,
          ),
          await BlenderFbxImporter.importFile(
            path: fixturePath('object_animated.fbx'),
            id: 'matrix_object_animated',
            executable: entry.executable,
          ),
        ];
        results[entry.version] = assets;
      }
      final reference42 = results['4.2.2']!;
      final reference53 = results['5.3.0']!;
      final versionSummaries = <Map<String, Object?>>[];
      for (final entry in versions) {
        final assets = results[entry.version]!;
        expect(assets[0].metadata['blenderVersion'], entry.version);
        versionSummaries.add(<String, Object?>{
          'version': entry.version,
          'executable': entry.executable,
          'skinnedGlbBytes': assets[0].characterGlbBytes!.length,
          'skinnedGlbSha256': motionSha256Hex(assets[0].characterGlbBytes!),
          'skeletonJoints': assets[0].skeleton.joints.length,
          'takes': <Map<String, Object?>>[
            for (final asset in assets)
              for (final take in asset.takes)
                <String, Object?>{
                  'id': take.id,
                  'frameCount': take.frameCount,
                  'sourceFps': take.sourceFps,
                  'duration': take.duration,
                  'tracks': take.tracks.length,
                },
          ],
        });
      }
      double maxTranslationDelta = 0;
      double maxRotationDelta = 0;
      for (var assetIndex = 0; assetIndex < reference42.length; assetIndex++) {
        final left = reference42[assetIndex];
        final right = reference53[assetIndex];
        expect(
          right.skeleton.joints.map((joint) => joint.id).toList(),
          left.skeleton.joints.map((joint) => joint.id).toList(),
        );
        expect(
          right.skeleton.joints.map((joint) => joint.path).toList(),
          left.skeleton.joints.map((joint) => joint.path).toList(),
        );
        expect(right.skeleton.skins, hasLength(left.skeleton.skins.length));
        for (
          var jointIndex = 0;
          jointIndex < left.skeleton.joints.length;
          jointIndex++
        ) {
          final leftJoint = left.skeleton.joints[jointIndex];
          final rightJoint = right.skeleton.joints[jointIndex];
          for (var component = 0; component < 3; component++) {
            final delta =
                (leftJoint.restTranslation[component] -
                        rightJoint.restTranslation[component])
                    .abs();
            if (delta > maxTranslationDelta) maxTranslationDelta = delta;
          }
        }
        expect(right.takes, hasLength(left.takes.length));
        for (var takeIndex = 0; takeIndex < left.takes.length; takeIndex++) {
          final leftTake = left.takes[takeIndex];
          final rightTake = right.takes[takeIndex];
          expect(rightTake.id, leftTake.id);
          expect(rightTake.frameCount, leftTake.frameCount);
          expect(rightTake.duration, closeTo(leftTake.duration, 1e-12));
          expect(rightTake.sourceFps, closeTo(leftTake.sourceFps, 1e-12));
          final leftTracks = <String, SourceTrack>{
            for (final track in leftTake.tracks)
              '${track.jointId}|${track.channel.name}': track,
          };
          for (final rightTrack in rightTake.tracks) {
            final leftTrack =
                leftTracks['${rightTrack.jointId}|${rightTrack.channel.name}']!;
            expect(rightTrack.times.length, leftTrack.times.length);
            expect(rightTrack.values.length, leftTrack.values.length);
            for (var i = 0; i < leftTrack.values.length; i++) {
              final delta = (rightTrack.values[i] - leftTrack.values[i]).abs();
              if (rightTrack.channel == MotionChannel.rotation) {
                if (delta > maxRotationDelta) maxRotationDelta = delta;
              } else if (delta > maxTranslationDelta) {
                maxTranslationDelta = delta;
              }
            }
          }
        }
      }
      expect(maxTranslationDelta, lessThan(1e-6));
      expect(maxRotationDelta, lessThan(1e-6));
      final glb42 = parseGlb(reference42[0].characterGlbBytes!);
      final glb53 = parseGlb(reference53[0].characterGlbBytes!);
      expect(glb53.meshes, hasLength(glb42.meshes.length));
      expect(
        glb53.materials.map((material) => material['name']).toList(),
        glb42.materials.map((material) => material['name']).toList(),
      );
      expect(
        glb53.skins.single['joints'].toString().length,
        glb42.skins.single['joints'].toString().length,
      );
      writeArtifact('bridge_matrix.json', <String, Object?>{
        'schemaVersion': 1,
        'testedVersions': BlenderFbxImporter.testedBlenderVersions,
        'supportedRange': '4.2.0 <= version < 6.0.0',
        'versions': versionSummaries,
        'crossVersionComparison': <String, Object?>{
          'maxRestTranslationDeltaMetres': maxTranslationDelta,
          'maxSampleValueDelta': maxRotationDelta,
          'jointIdsIdentical': true,
          'frameCountsIdentical': true,
          'fpsAndDurationIdentical': true,
          'glbMaterialAndSkinNamesIdentical': true,
        },
      });
    });

    test('Blender-specific code is isolated from the runtime barrel', () {
      final barrel = File(
        '$repositoryRoot/lib/flutter_scene_locomotion.dart',
      ).readAsStringSync();
      expect(barrel, isNot(contains('fbx')));
      expect(barrel, isNot(contains('src/import')));
      final dartBridge = File(
        '$repositoryRoot/lib/src/import/fbx_bridge.dart',
      ).readAsStringSync();
      expect(dartBridge, contains("'tool/blender/fbx_bridge.py'"));
      expect(dartBridge, isNot(contains('import bpy')));
      expect(dartBridge, isNot(contains('bpy.ops')));
      expect(dartBridge, contains("'--factory-startup'"));
      expect(dartBridge, contains("'--disable-autoexec'"));
      expect(dartBridge, contains("'--python-exit-code'"));
      expect(dartBridge, contains('runInShell: false'));
      expect(
        File('$repositoryRoot/tool/blender/fbx_bridge.py').existsSync(),
        isTrue,
      );
      final offenders = <String>[];
      for (final entity in Directory(
        '$repositoryRoot/lib',
      ).listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final relative = entity.path
            .substring(repositoryRoot.length + 1)
            .replaceAll('\\', '/');
        if (relative.startsWith('lib/src/import/')) continue;
        if (entity.readAsStringSync().contains('fbx_bridge')) {
          offenders.add(relative);
        }
      }
      expect(offenders, isEmpty);
    });
  });
}
