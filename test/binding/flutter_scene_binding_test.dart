import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'package:vector_math/vector_math.dart';

import '../../tool/fixtures/glb_writer.dart';
import 'binding_fixture.dart';

List<String> diagnosticCodes(SceneLocomotionException error) => <String>[
  for (final diagnostic in error.diagnostics) diagnostic.code,
];

Matcher throwsBindingCode(String code) => throwsA(
  isA<SceneLocomotionException>().having(
    diagnosticCodes,
    'diagnostic codes',
    contains(code),
  ),
);

double _quatDot(List<double> a, List<double> b) =>
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];

void expectRotationEquivalent(
  List<double> actual,
  List<double> expected, {
  double tolerance = 1e-6,
}) {
  final dot = _quatDot(actual, expected).abs();
  final lengths =
      math.sqrt(_quatDot(actual, actual)) *
      math.sqrt(_quatDot(expected, expected));
  final cosine = lengths == 0 ? 0.0 : (dot / lengths).clamp(0.0, 1.0);
  final angle = 2 * math.acos(cosine);
  expect(angle, lessThanOrEqualTo(tolerance), reason: 'rotation angle delta');
}

void expectNodeTrs(
  Node node, {
  required List<double> translation,
  required List<double> rotation,
  required List<double> scale,
  double tolerance = 1e-5,
  bool exactRotationSign = false,
}) {
  final actualT = nodeTranslation(node);
  final actualQ = nodeRotation(node);
  final actualS = nodeScale(node);
  for (var i = 0; i < 3; i++) {
    expect(actualT[i], closeTo(translation[i], tolerance));
    expect(actualS[i], closeTo(scale[i], tolerance));
  }
  if (exactRotationSign) {
    for (var i = 0; i < 4; i++) {
      expect(actualQ[i], closeTo(rotation[i], tolerance));
    }
  } else {
    expectRotationEquivalent(actualQ, rotation, tolerance: tolerance);
  }
}

Matcher closeMatrix(List<double> expected, {double tolerance = 1e-5}) {
  return predicate<List<double>>((actual) {
    if (actual.length != expected.length) return false;
    for (var i = 0; i < expected.length; i++) {
      if ((actual[i] - expected[i]).abs() > tolerance) return false;
    }
    return true;
  }, 'matrix close to $expected');
}

List<double> matrixStorage(Node node) =>
    List<double>.of(node.globalTransform.storage);

void setNodeTrs(Node node, List<double> trs) {
  final p = node.position;
  p.setValues(trs[0], trs[1], trs[2]);
  node.position = p;
  final r = node.rotation;
  r.setValues(trs[3], trs[4], trs[5], trs[6]);
  node.rotation = r;
  final s = node.scale;
  s.setValues(trs[7], trs[8], trs[9]);
  node.scale = s;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'binds fixture joints once, applies poses, preserves rig and parents',
    () async {
      final model = await loadFixtureModel();
      final skeleton = buildFixtureSkeleton(model);
      final specs = fixtureJointSpecs();
      final joints = <Node>[
        for (var runtime = 0; runtime < skeleton.jointCount; runtime++)
          findNodeByPath(model, skeleton[runtime].path),
      ];
      final meshNode = findNodeByPath(
        model,
        'CharacterRoot/RigPivot/TinyCharacterMesh',
      );
      final skin = Skin();
      for (final joint in joints) {
        skin.joints.add(joint);
      }
      for (var i = 0; i < joints.length; i++) {
        skin.inverseBindMatrices.add(Matrix4.identity());
      }
      meshNode.skin = skin;

      final characterRoot = findNodeByPath(model, 'CharacterRoot');
      final rigPivot = findNodeByPath(model, 'CharacterRoot/RigPivot');
      final placementBefore = <String, List<double>>{
        'root': nodeTrs(model),
        'CharacterRoot/RigPivot': nodeTrs(rigPivot),
        'CharacterRoot': nodeTrs(characterRoot),
        'CharacterRoot/RigPivot/TinyCharacterMesh': nodeTrs(meshNode),
      };
      final originalJointTrs = <List<double>>[
        for (final j in joints) nodeTrs(j),
      ];
      final skinJointsBefore = List<Node?>.of(skin.joints);
      final skinIbmsBefore = <List<double>>[
        for (final m in skin.inverseBindMatrices) List<double>.of(m.storage),
      ];

      final binding = FlutterSceneBinding.bind(
        modelRoot: model,
        skeleton: skeleton,
      );
      expect(binding.isAttached, isTrue);
      expect(binding.skeleton, same(skeleton));
      expect(binding.modelRoot, same(model));
      expect(binding.skeletonFingerprint, skeleton.fingerprint);
      expect(binding.commitCount, 0);
      expect(binding.presentedCommitCount, 0);
      expect(binding.commitLog, isEmpty);
      expect(binding.jointScenePaths.length, specs.length);
      for (var runtime = 0; runtime < skeleton.jointCount; runtime++) {
        expect(binding.jointScenePaths[runtime], skeleton[runtime].path);
        expect(
          binding.nodeForJoint(runtime),
          same(findNodeByPath(model, skeleton[runtime].path)),
        );
      }
      expect(binding.nodeForJoint(-1), isNull);
      expect(binding.nodeForJoint(specs.length), isNull);

      // Warm the world-transform cache before committing to prove invalidation.
      final worldBefore = <List<double>>[
        for (final j in joints) matrixStorage(j),
      ];
      final pose = PoseBuffer(skeleton);
      binding.commitPose(pose);
      expect(binding.commitCount, 1);
      for (var runtime = 0; runtime < joints.length; runtime++) {
        expectNodeTrs(
          joints[runtime],
          translation: skeleton[runtime].restTranslation,
          rotation: skeleton[runtime].restRotation,
          scale: skeleton[runtime].restScale,
        );
        // Rest commit is an identity rotation, so world transforms are unchanged.
        expect(
          matrixStorage(joints[runtime]),
          closeMatrix(worldBefore[runtime]),
        );
      }
      for (final entry in placementBefore.entries) {
        final node = entry.key == 'root'
            ? model
            : findNodeByPath(model, entry.key);
        final actual = nodeTrs(node);
        for (var i = 0; i < 10; i++) {
          expect(actual[i], closeTo(entry.value[i], 1e-5), reason: entry.key);
        }
      }
      expect(skin.joints, skinJointsBefore);
      for (var i = 0; i < skinJointsBefore.length; i++) {
        expect(skin.joints[i], same(skinJointsBefore[i]));
      }
      for (var i = 0; i < skin.inverseBindMatrices.length; i++) {
        for (var k = 0; k < 16; k++) {
          expect(
            skin.inverseBindMatrices[i].storage[k],
            closeTo(skinIbmsBefore[i][k], 1e-12),
          );
        }
      }

      // Pose: bent left arm, bent left knee, nonuniform scale, negative-sign
      // quaternion, head yaw, hips translation.
      final hips = skeleton.indexOfId('Hips')!;
      final head = skeleton.indexOfId('Head')!;
      final leftUpperArm = skeleton.indexOfId('LeftUpperArm')!;
      final leftLowerArm = skeleton.indexOfId('LeftLowerArm')!;
      final leftLowerLeg = skeleton.indexOfId('LeftLowerLeg')!;
      final rightUpperArm = skeleton.indexOfId('RightUpperArm')!;
      final pose2 = PoseBuffer(skeleton);
      pose2.setTranslation(hips, 0.1, 1.1, -0.05);
      final headYaw = Quaternion.axisAngle(
        Vector3(0, 1, 0),
        20 * math.pi / 180,
      );
      pose2.setRotation(head, headYaw.x, headYaw.y, headYaw.z, headYaw.w);
      final armBend = Quaternion.axisAngle(
        Vector3(1, 0, 0),
        35 * math.pi / 180,
      );
      pose2.setRotation(
        leftUpperArm,
        armBend.x,
        armBend.y,
        armBend.z,
        armBend.w,
      );
      final elbowBend = Quaternion.axisAngle(
        Vector3(0, 0, 1),
        -50 * math.pi / 180,
      );
      pose2.setJointTRS(
        leftLowerArm,
        0.2,
        0.0,
        0.0,
        -elbowBend.x,
        -elbowBend.y,
        -elbowBend.z,
        -elbowBend.w,
        1.2,
        0.8,
        1.0,
      );
      final kneeBend = Quaternion.axisAngle(
        Vector3(1, 0, 0),
        -40 * math.pi / 180,
      );
      pose2.setRotation(
        leftLowerLeg,
        kneeBend.x,
        kneeBend.y,
        kneeBend.z,
        kneeBend.w,
      );
      // Negative-sign rest rotation of RightUpperArm kept as an equivalent pose.
      final restRight = skeleton[rightUpperArm].restRotation;
      pose2.setRotation(
        rightUpperArm,
        -restRight[0],
        -restRight[1],
        -restRight[2],
        -restRight[3],
      );

      binding.commitPose(pose2);
      expect(binding.commitCount, 2);
      for (var runtime = 0; runtime < joints.length; runtime++) {
        final t = runtime * 3;
        final r = runtime * 4;
        final s = runtime * 3;
        expectNodeTrs(
          joints[runtime],
          translation: <double>[
            pose2.translations[t],
            pose2.translations[t + 1],
            pose2.translations[t + 2],
          ],
          rotation: <double>[
            pose2.rotations[r],
            pose2.rotations[r + 1],
            pose2.rotations[r + 2],
            pose2.rotations[r + 3],
          ],
          scale: <double>[
            pose2.scales[s],
            pose2.scales[s + 1],
            pose2.scales[s + 2],
          ],
        );
      }
      expect(joints[leftLowerArm].scale.x, closeTo(1.2, 1e-5));
      expect(joints[leftLowerArm].scale.y, closeTo(0.8, 1e-5));
      // Non-skeletal parents and unrelated nodes untouched.
      for (final entry in placementBefore.entries) {
        final node = entry.key == 'root'
            ? model
            : findNodeByPath(model, entry.key);
        final actual = nodeTrs(node);
        for (var i = 0; i < 10; i++) {
          expect(actual[i], closeTo(entry.value[i], 1e-5), reason: entry.key);
        }
      }
      // World transform invalidation: a joint's global transform tracks the new
      // local pose including the non-skeletal CharacterRoot/RigPivot parents.
      Matrix4 expectedJointWorld(int runtime) {
        final chain = <int>[];
        for (var joint = runtime; joint >= 0; joint = skeleton[joint].parent) {
          chain.add(joint);
        }
        var world = Matrix4.identity()..setFrom(rigPivot.globalTransform);
        for (final joint in chain.reversed) {
          final local = Matrix4.compose(
            Vector3(
              pose2.translations[joint * 3],
              pose2.translations[joint * 3 + 1],
              pose2.translations[joint * 3 + 2],
            ),
            Quaternion(
              pose2.rotations[joint * 4],
              pose2.rotations[joint * 4 + 1],
              pose2.rotations[joint * 4 + 2],
              pose2.rotations[joint * 4 + 3],
            ),
            Vector3(
              pose2.scales[joint * 3],
              pose2.scales[joint * 3 + 1],
              pose2.scales[joint * 3 + 2],
            ),
          );
          world = world * local;
        }
        return world;
      }

      for (final runtime in <int>[
        hips,
        leftUpperArm,
        leftLowerArm,
        leftLowerLeg,
      ]) {
        expect(
          joints[runtime].globalTransform.storage,
          closeMatrix(expectedJointWorld(runtime).storage, tolerance: 1e-5),
          reason: 'world transform of ${skeleton[runtime].id}',
        );
      }

      // resetToRest restores the exact original local transforms, including the
      // negative-sign rest quaternion.
      binding.resetToRest();
      expect(binding.restResetCount, 1);
      expect(binding.commitCount, 2);
      for (var runtime = 0; runtime < joints.length; runtime++) {
        final original = originalJointTrs[runtime];
        final actual = nodeTrs(joints[runtime]);
        for (var i = 0; i < 10; i++) {
          expect(
            actual[i],
            closeTo(original[i], 1e-5),
            reason: specs[runtime].name,
          );
        }
      }
      final rightRuntime = skeleton.indexOfId('RightUpperArm')!;
      expect(joints[rightRuntime].rotation.w, lessThan(0));
      expect(
        joints[rightRuntime].rotation.w,
        closeTo(originalJointTrs[rightRuntime][6], 1e-5),
      );

      // Detach restores originals, releases ownership and blocks later writes.
      binding.commitPose(pose2);
      expect(binding.commitCount, 3);
      binding.detach();
      expect(binding.isAttached, isFalse);
      expect(
        diagnosticCodesLater(() => binding.commitPose(pose)),
        contains('binding.detached'),
      );
      for (var runtime = 0; runtime < joints.length; runtime++) {
        final original = originalJointTrs[runtime];
        final actual = nodeTrs(joints[runtime]);
        for (var i = 0; i < 10; i++) {
          expect(actual[i], closeTo(original[i], 1e-5));
        }
      }
      expect(
        diagnosticCodesLater(binding.resetToRest),
        contains('binding.detached'),
      );
      expect(
        diagnosticCodesLater(() => binding.rebind(model)),
        contains('binding.detached'),
      );
      expect(
        diagnosticCodesLater(() => binding.clone(model)),
        contains('binding.detached'),
      );
      binding.detach(); // idempotent
      // Ownership released: the same model can be bound again.
      final rebound = FlutterSceneBinding.bind(
        modelRoot: model,
        skeleton: skeleton,
      );
      expect(rebound.isAttached, isTrue);
      rebound.detach();
    },
  );

  test(
    'ownership conflicts, missing/ambiguous joints and rest mismatch',
    () async {
      final model = await loadFixtureModel();
      final skeleton = buildFixtureSkeleton(model);
      final binding = FlutterSceneBinding.bind(
        modelRoot: model,
        skeleton: skeleton,
      );
      final before = <List<double>>[
        for (final spec in fixtureJointSpecs())
          nodeTrs(findNodeByPath(model, spec.path)),
      ];

      expect(
        () => FlutterSceneBinding.bind(modelRoot: model, skeleton: skeleton),
        throwsBindingCode('binding.ownership_conflict'),
      );
      for (var i = 0; i < before.length; i++) {
        final actual = nodeTrs(
          findNodeByPath(model, fixtureJointSpecs()[i].path),
        );
        for (var k = 0; k < 10; k++) {
          expect(actual[k], closeTo(before[i][k], 1e-5));
        }
      }
      final pose = PoseBuffer(skeleton);
      pose.setTranslation(skeleton.indexOfId('Hips')!, 0.2, 1.0, 0.0);
      binding.commitPose(pose);
      expect(binding.commitCount, 1);
      binding.detach();

      // Duplicate display names produce an ambiguous path, never first-match.
      final duplicated = Node(name: 'root');
      final rig = Node(name: 'Rig');
      final armA = Node(name: 'Arm');
      final armB = Node(name: 'Arm');
      final handA = Node(name: 'Hand');
      armA.add(handA);
      duplicated.add(rig);
      rig.add(armA);
      rig.add(armB);
      final ambiguousSkeleton = SkeletonDefinition.build(
        joints: const [
          SkeletonJointInput(
            id: 'Arm',
            name: 'Arm',
            path: 'Rig/Arm',
            restTranslation: [0, 0, 0],
            restRotation: [0, 0, 0, 1],
            restScale: [1, 1, 1],
          ),
        ],
      );
      expect(
        () => FlutterSceneBinding.bind(
          modelRoot: duplicated,
          skeleton: ambiguousSkeleton,
        ),
        throwsBindingCode('binding.ambiguous_joint_path'),
      );

      // Missing joint path.
      final missingSkeleton = SkeletonDefinition.build(
        joints: const [
          SkeletonJointInput(
            id: 'Missing',
            name: 'Missing',
            path: 'Rig/Missing',
            restTranslation: [0, 0, 0],
            restRotation: [0, 0, 0, 1],
            restScale: [1, 1, 1],
          ),
        ],
      );
      expect(
        () => FlutterSceneBinding.bind(
          modelRoot: duplicated,
          skeleton: missingSkeleton,
        ),
        throwsBindingCode('binding.missing_joint'),
      );

      // Two joints resolving to one node via an explicit override.
      final single = Node(name: 'root');
      final singleRig = Node(name: 'Rig');
      final singleArm = Node(name: 'Arm');
      singleRig.add(singleArm);
      single.add(singleRig);
      final duplicateNodeSkeleton = SkeletonDefinition.build(
        joints: const [
          SkeletonJointInput(
            id: 'A',
            name: 'A',
            path: 'Rig/Arm',
            restTranslation: [0, 0, 0],
            restRotation: [0, 0, 0, 1],
            restScale: [1, 1, 1],
          ),
          SkeletonJointInput(
            id: 'B',
            name: 'B',
            path: 'Rig/Other',
            restTranslation: [0, 0, 0],
            restRotation: [0, 0, 0, 1],
            restScale: [1, 1, 1],
          ),
        ],
      );
      expect(
        () => FlutterSceneBinding.bind(
          modelRoot: single,
          skeleton: duplicateNodeSkeleton,
          jointOverrides: const {1: 'Rig/Arm'},
        ),
        throwsBindingCode('binding.duplicate_joint_node'),
      );

      // Rest transform mismatch fails direct binding (suggesting retarget).
      final restTree = Node(name: 'root');
      final restRig = Node(name: 'Rig');
      final restArm = Node(name: 'Arm');
      final restHand = Node(name: 'Hand');
      restRig.add(restArm);
      restArm.add(restHand);
      restTree.add(restRig);
      final mismatchSkeleton = SkeletonDefinition.build(
        joints: const [
          SkeletonJointInput(
            id: 'Arm',
            name: 'Arm',
            path: 'Rig/Arm',
            restTranslation: [0, 0, 0],
            restRotation: [0, 0, 0, 1],
            restScale: [1, 1, 1],
          ),
          SkeletonJointInput(
            id: 'Hand',
            name: 'Hand',
            path: 'Rig/Arm/Hand',
            parentId: 'Arm',
            restTranslation: [0, 0, 0.25],
            restRotation: [0, 0, 0, 1],
            restScale: [1, 1, 1],
          ),
        ],
      );
      expect(
        () => FlutterSceneBinding.bind(
          modelRoot: restTree,
          skeleton: mismatchSkeleton,
        ),
        throwsBindingCode('skeleton.incompatible_rest'),
      );

      // modelRoot is placement and is never controlled as a joint.
      final placementRoot = Node(name: 'JointRoot');
      final childJoint = Node(name: 'Child');
      placementRoot.add(childJoint);
      final rootJointSkeleton = SkeletonDefinition.build(
        joints: const [
          SkeletonJointInput(
            id: 'JointRoot',
            name: 'JointRoot',
            path: 'JointRoot',
            restTranslation: [0, 0, 0],
            restRotation: [0, 0, 0, 1],
            restScale: [1, 1, 1],
          ),
        ],
      );
      expect(
        () => FlutterSceneBinding.bind(
          modelRoot: placementRoot,
          skeleton: rootJointSkeleton,
        ),
        throwsBindingCode('binding.missing_joint'),
      );
      expect(nodeTrs(placementRoot), [0, 0, 0, 0, 0, 0, 1, 1, 1, 1]);
    },
  );

  test('commit validation is atomic and rejects bad poses', () async {
    final model = await loadFixtureModel();
    final skeleton = buildFixtureSkeleton(model);
    final binding = FlutterSceneBinding.bind(
      modelRoot: model,
      skeleton: skeleton,
    );
    final joints = <Node>[
      for (final spec in fixtureJointSpecs()) findNodeByPath(model, spec.path),
    ];
    final rest = <List<double>>[for (final j in joints) nodeTrs(j)];
    final pose = PoseBuffer(skeleton);
    pose.setTranslation(skeleton.indexOfId('Hips')!, 0.25, 1.0, 0.0);

    final otherSkeleton = SkeletonDefinition.build(
      joints: const [
        SkeletonJointInput(
          id: 'Only',
          name: 'Only',
          path: 'Only',
          restTranslation: [0, 0, 0],
          restRotation: [0, 0, 0, 1],
          restScale: [1, 1, 1],
        ),
      ],
    );
    expect(
      () => binding.commitPose(PoseBuffer(otherSkeleton)),
      throwsBindingCode('binding.pose_skeleton_mismatch'),
    );

    final nanPose = PoseBuffer(skeleton);
    nanPose.setTranslation(0, 1, 2, 3);
    nanPose.translations[5 * 3] = double.nan;
    expect(
      () => binding.commitPose(nanPose),
      throwsBindingCode('binding.non_finite_pose'),
    );

    final zeroPose = PoseBuffer(skeleton);
    zeroPose.setTranslation(0, 1, 2, 3);
    zeroPose.rotations.setAll(4 * 4, const [0, 0, 0, 0]);
    expect(
      () => binding.commitPose(zeroPose),
      throwsBindingCode('binding.invalid_rotation'),
    );

    for (var i = 0; i < joints.length; i++) {
      final actual = nodeTrs(joints[i]);
      for (var k = 0; k < 10; k++) {
        expect(
          actual[k],
          closeTo(rest[i][k], 1e-5),
          reason: 'joint $i untouched',
        );
      }
    }
    expect(binding.commitCount, 0);
    binding.commitPose(pose);
    expect(binding.commitCount, 1);
    binding.detach();
  });

  test('external writes are detected before overwriting', () async {
    final model = await loadFixtureModel();
    final skeleton = buildFixtureSkeleton(model);
    final binding = FlutterSceneBinding.bind(
      modelRoot: model,
      skeleton: skeleton,
    );
    final upperArm = skeleton.indexOfId('LeftUpperArm')!;
    final armNode = binding.nodeForJoint(upperArm)!;
    final pose = PoseBuffer(skeleton);
    final bend = Quaternion.axisAngle(Vector3(1, 0, 0), 25 * math.pi / 180);
    pose.setRotation(upperArm, bend.x, bend.y, bend.z, bend.w);
    binding.commitPose(pose);
    final commandBefore = binding.commitCount;

    // Simulate an overlapping engine clip writing the bound nodes.
    final player = AnimationPlayer();
    final walk = model.findAnimationByName('Walk')!;
    final clip = player.createAnimationClip(walk, model);
    clip.seek(0.0);
    player.update(0);
    final externallyWritten = nodeTrs(armNode);
    expect(
      () => binding.commitPose(pose),
      throwsBindingCode('binding.external_transform_write'),
    );
    expect(binding.commitCount, commandBefore);
    final stillExternal = nodeTrs(armNode);
    for (var i = 0; i < 10; i++) {
      expect(stillExternal[i], closeTo(externallyWritten[i], 1e-5));
    }

    // resetToRest restores controlled joints and clears the conflict.
    binding.resetToRest();
    final restValues = nodeTrs(armNode);
    expect(restValues, isNot(externallyWritten));
    binding.commitPose(pose);
    expect(binding.commitCount, commandBefore + 1);

    // Boundary detection without throwing inside the tick.
    final p = armNode.position;
    p.setValues(9.0, 9.0, 9.0);
    armNode.position = p;
    binding.beforeTick(1 / 60);
    expect(binding.conflictWindowCount, 1);
    expect(binding.presentedCommitCount, 0);
    expect(binding.commitLog, isEmpty);
    expect(
      () => binding.commitPose(pose),
      throwsBindingCode('binding.external_transform_write'),
    );
    binding.resetToRest();
    binding.detach();
  });

  test(
    'presented-frame commit logging, hidden and detached behavior',
    () async {
      final model = await loadFixtureModel();
      final skeleton = buildFixtureSkeleton(model);
      final actor = Node(name: 'Actor');
      actor.add(model);
      final binding = FlutterSceneBinding.bind(
        modelRoot: model,
        skeleton: skeleton,
      );
      final pose = PoseBuffer(skeleton);
      final hips = skeleton.indexOfId('Hips')!;

      // One commit, one tick -> one presented record.
      pose.setTranslation(hips, 0.0, 1.01, 0.0);
      binding.commitPose(pose);
      binding.beforeTick(1 / 60);
      expect(binding.commitLog.length, 1);
      expect(binding.presentedCommitCount, 1);
      final record = binding.commitLog.single;
      expect(record.frame, 0);
      expect(record.commitsInWindow, 1);
      expect(record.jointCount, skeleton.jointCount);
      expect(record.visible, isTrue);
      expect(record.mounted, isTrue);
      final digestOne = record.poseDigest;
      expect(digestOne, hasLength(16));

      // Two commits in one window -> one logged record, commitsInWindow == 2,
      // final pose presented.
      pose.setTranslation(hips, 0.0, 1.02, 0.0);
      binding.commitPose(pose);
      pose.setTranslation(hips, 0.0, 1.03, 0.0);
      binding.commitPose(pose);
      binding.beforeTick(1 / 60);
      expect(binding.commitLog.length, 2);
      expect(binding.presentedCommitCount, 2);
      expect(binding.commitLog.last.frame, 1);
      expect(binding.commitLog.last.commitsInWindow, 2);
      expect(binding.commitLog.last.poseDigest, isNot(digestOne));

      // Hidden model: transforms still written, no presented record.
      model.visible = false;
      pose.setTranslation(hips, 0.0, 1.04, 0.0);
      binding.commitPose(pose);
      binding.beforeTick(1 / 60);
      expect(binding.commitLog.length, 2);
      expect(binding.presentedCommitCount, 2);
      expect(binding.hiddenWindowCount, 1);
      expect(binding.nodeForJoint(hips)!.position.y, closeTo(1.04, 1e-5));

      // Hidden ancestor: same suppression.
      model.visible = true;
      actor.visible = false;
      binding.commitPose(pose);
      binding.beforeTick(1 / 60);
      expect(binding.hiddenWindowCount, 2);
      expect(binding.presentedCommitCount, 2);
      actor.visible = true;

      // A tick with no commit logs nothing and still advances the frame index.
      binding.beforeTick(1 / 60);
      expect(binding.commitLog.length, 2);
      pose.setTranslation(hips, 0.0, 1.05, 0.0);
      binding.commitPose(pose);
      binding.beforeTick(1 / 60);
      expect(binding.commitLog.last.frame, 5);
      expect(binding.commitLog.length, 3);

      // Detached: ticks are no-ops and commits throw.
      binding.detach();
      final logLength = binding.commitLog.length;
      binding.beforeTick(1 / 60);
      expect(binding.commitLog.length, logLength);
      expect(
        () => binding.commitPose(pose),
        throwsBindingCode('binding.detached'),
      );
      expect(binding.nodeForJoint(hips)!.position.y, closeTo(1.0, 1e-5));
    },
  );

  test('clone owns its own joint tree and poses independently', () async {
    final model = await loadFixtureModel();
    final skeleton = buildFixtureSkeleton(model);
    final specs = fixtureJointSpecs();
    final meshNode = findNodeByPath(
      model,
      'CharacterRoot/RigPivot/TinyCharacterMesh',
    );
    final skin = Skin();
    for (final spec in specs) {
      skin.joints.add(findNodeByPath(model, spec.path));
    }
    for (var i = 0; i < specs.length; i++) {
      skin.inverseBindMatrices.add(Matrix4.identity());
    }
    meshNode.skin = skin;
    final source = FlutterSceneBinding.bind(
      modelRoot: model,
      skeleton: skeleton,
    );

    // Clone the tree while the source is still at its rest pose; clone now
    // validates the cloned tree against the skeleton rest/fingerprint.
    final clonedRoot = model.clone();
    final clonedMesh = findNodeByPath(
      clonedRoot,
      'CharacterRoot/RigPivot/TinyCharacterMesh',
    );

    final arm = skeleton.indexOfId('LeftUpperArm')!;
    final sourcePose = PoseBuffer(skeleton);
    final bend = Quaternion.axisAngle(Vector3(1, 0, 0), 40 * math.pi / 180);
    sourcePose.setRotation(arm, bend.x, bend.y, bend.z, bend.w);
    source.commitPose(sourcePose);
    final sourceArmBefore = nodeTrs(source.nodeForJoint(arm)!);
    expect(clonedMesh, isNot(same(meshNode)));
    expect(clonedMesh.skin, isNotNull);
    for (final joint in clonedMesh.skin!.joints) {
      expect(joint, isNotNull);
      expect(identical(joint, meshNode), isFalse);
      var inClone = false;
      for (Node? current = joint; current != null; current = current.parent) {
        if (identical(current, clonedRoot)) {
          inClone = true;
          break;
        }
      }
      expect(
        inClone,
        isTrue,
        reason: 'cloned skin joint belongs to clone tree',
      );
    }

    final copy = source.clone(clonedRoot);
    expect(copy.isAttached, isTrue);
    expect(copy.skeleton, same(skeleton));
    expect(copy.modelRoot, same(clonedRoot));
    // Clone starts from the saved rest transforms, not the source pose.
    expectNodeTrs(
      copy.nodeForJoint(arm)!,
      translation: skeleton[arm].restTranslation,
      rotation: skeleton[arm].restRotation,
      scale: skeleton[arm].restScale,
    );
    expect(
      nodeTrs(source.nodeForJoint(arm)!),
      isNot(skeleton[arm].restRotation),
    );
    final sourceAfterClone = nodeTrs(source.nodeForJoint(arm)!);
    for (var i = 0; i < 10; i++) {
      expect(sourceAfterClone[i], closeTo(sourceArmBefore[i], 1e-5));
    }

    // Cloning onto already-owned nodes fails without touching them.
    expect(
      () => source.clone(model),
      throwsBindingCode('binding.ownership_conflict'),
    );

    // Independent commit on the clone moves only the clone's nodes, including
    // the joints referenced by the clone's own skin.
    final clonePose = PoseBuffer(skeleton);
    final otherBend = Quaternion.axisAngle(
      Vector3(0, 0, 1),
      -55 * math.pi / 180,
    );
    clonePose.setRotation(
      arm,
      otherBend.x,
      otherBend.y,
      otherBend.z,
      otherBend.w,
    );
    copy.commitPose(clonePose);
    final cloneArm = copy.nodeForJoint(arm)!;
    expectRotationEquivalent(nodeRotation(cloneArm), <double>[
      otherBend.x,
      otherBend.y,
      otherBend.z,
      otherBend.w,
    ]);
    final clonedSkinArm = clonedMesh.skin!.joints[4]!;
    expect(clonedSkinArm, same(cloneArm));
    // Source tree untouched by the clone commit.
    final sourceAfterCloneCommit = nodeTrs(source.nodeForJoint(arm)!);
    for (var i = 0; i < 10; i++) {
      expect(sourceAfterCloneCommit[i], closeTo(sourceArmBefore[i], 1e-5));
    }
    // Source commit does not move the clone.
    final cloneBeforeSourceCommit = nodeTrs(cloneArm);
    final newSourcePose = PoseBuffer(skeleton);
    newSourcePose.setRotation(arm, 2.0, 0, 0, 0.5);
    source.commitPose(newSourcePose);
    final cloneAfterSourceCommit = nodeTrs(cloneArm);
    for (var i = 0; i < 10; i++) {
      expect(
        cloneAfterSourceCommit[i],
        closeTo(cloneBeforeSourceCommit[i], 1e-5),
      );
    }

    // Detaching one binding does not disturb the other.
    source.detach();
    expect(copy.isAttached, isTrue);
    copy.commitPose(clonePose);
    expect(copy.commitCount, 2);
    copy.detach();
    // Ownership of both trees released after detaching both.
    final rebindSource = FlutterSceneBinding.bind(
      modelRoot: model,
      skeleton: skeleton,
    );
    final rebindClone = FlutterSceneBinding.bind(
      modelRoot: clonedRoot,
      skeleton: skeleton,
    );
    rebindSource.detach();
    rebindClone.detach();
  });

  test('hot rebind by fingerprint swaps nodes without stale writes', () async {
    final modelA = await loadFixtureModel();
    final skeleton = buildFixtureSkeleton(modelA);
    final binding = FlutterSceneBinding.bind(
      modelRoot: modelA,
      skeleton: skeleton,
    );
    final specs = fixtureJointSpecs();
    final originalA = <String, List<double>>{
      for (final spec in specs)
        spec.path: nodeTrs(findNodeByPath(modelA, spec.path)),
    };
    final arm = skeleton.indexOfId('LeftUpperArm')!;
    final pose1 = PoseBuffer(skeleton);
    final bend = Quaternion.axisAngle(Vector3(1, 0, 0), 30 * math.pi / 180);
    pose1.setRotation(arm, bend.x, bend.y, bend.z, bend.w);
    binding.commitPose(pose1);
    final staleA = <List<double>>[
      for (final spec in specs) nodeTrs(findNodeByPath(modelA, spec.path)),
    ];

    final modelB = await loadFixtureModel();
    final meshB = findNodeByPath(
      modelB,
      'CharacterRoot/RigPivot/TinyCharacterMesh',
    );
    final skinB = Skin();
    for (final spec in specs) {
      skinB.joints.add(findNodeByPath(modelB, spec.path));
    }
    for (var i = 0; i < specs.length; i++) {
      skinB.inverseBindMatrices.add(Matrix4.identity());
    }
    meshB.skin = skinB;
    final skinBefore = List<Node?>.of(skinB.joints);
    binding.rebind(modelB);
    expect(binding.modelRoot, same(modelB));
    expect(binding.rebindCount, 1);
    expect(binding.skeletonFingerprint, skeleton.fingerprint);
    expect(binding.modelFingerprint, hasLength(16));
    // Hot rebind reapplies the last committed pose to the new tree.
    for (final spec in specs) {
      final node = findNodeByPath(modelB, spec.path);
      expect(binding.nodeForJoint(skeleton.indexOfId(spec.name)!), same(node));
    }
    expectRotationEquivalent(nodeRotation(binding.nodeForJoint(arm)!), <double>[
      bend.x,
      bend.y,
      bend.z,
      bend.w,
    ]);
    // Old model was not written by rebind.
    for (var i = 0; i < specs.length; i++) {
      final actual = nodeTrs(findNodeByPath(modelA, specs[i].path));
      for (var k = 0; k < 10; k++) {
        expect(actual[k], closeTo(staleA[i][k], 1e-5));
      }
    }
    // Subsequent commits write only the new tree.
    final pose2 = PoseBuffer(skeleton);
    final bend2 = Quaternion.axisAngle(Vector3(0, 0, 1), 45 * math.pi / 180);
    pose2.setRotation(arm, bend2.x, bend2.y, bend2.z, bend2.w);
    binding.commitPose(pose2);
    expectRotationEquivalent(nodeRotation(binding.nodeForJoint(arm)!), <double>[
      bend2.x,
      bend2.y,
      bend2.z,
      bend2.w,
    ]);
    for (var i = 0; i < specs.length; i++) {
      final actual = nodeTrs(findNodeByPath(modelA, specs[i].path));
      for (var k = 0; k < 10; k++) {
        expect(
          actual[k],
          closeTo(staleA[i][k], 1e-5),
          reason: 'stale node ${specs[i].name}',
        );
      }
    }
    expect(skinB.joints, skinBefore);
    for (var i = 0; i < skinB.joints.length; i++) {
      expect(skinB.joints[i], same(skinBefore[i]));
    }

    // Old tree is released from ownership: binding it fails on its posed
    // rest instead of an ownership conflict, and succeeds after restoring the
    // test model's original pose.
    try {
      FlutterSceneBinding.bind(modelRoot: modelA, skeleton: skeleton);
      fail('expected rest mismatch on the still-posed old tree');
    } on SceneLocomotionException catch (error) {
      expect(diagnosticCodes(error), contains('skeleton.incompatible_rest'));
      expect(
        diagnosticCodes(error),
        isNot(contains('binding.ownership_conflict')),
      );
    }
    for (final spec in specs) {
      setNodeTrs(findNodeByPath(modelA, spec.path), originalA[spec.path]!);
    }
    final restartedA = FlutterSceneBinding.bind(
      modelRoot: modelA,
      skeleton: skeleton,
    );
    expect(restartedA.isAttached, isTrue);
    restartedA.detach();

    // Reset then rebind leaves the fresh model at rest.
    final modelC = await loadFixtureModel();
    binding.resetToRest();
    binding.rebind(modelC);
    expect(binding.rebindCount, 2);
    expect(binding.modelRoot, same(modelC));
    expectNodeTrs(
      binding.nodeForJoint(arm)!,
      translation: skeleton[arm].restTranslation,
      rotation: skeleton[arm].restRotation,
      scale: skeleton[arm].restScale,
    );

    // Mismatched rest pose fails the fingerprint check with no partial writes.
    final modelD = await loadFixtureModel();
    final hipsD = findNodeByPath(modelD, 'CharacterRoot/RigPivot/Hips');
    final shifted = hipsD.position;
    shifted.setValues(0.0, 1.35, 0.0);
    hipsD.position = shifted;
    final modelCBefore = <List<double>>[
      for (final spec in specs) nodeTrs(findNodeByPath(modelC, spec.path)),
    ];
    expect(
      () => binding.rebind(modelD),
      throwsBindingCode('binding.rebind_fingerprint_mismatch'),
    );
    expect(binding.modelRoot, same(modelC));
    expect(binding.rebindCount, 2);
    for (var i = 0; i < specs.length; i++) {
      final actual = nodeTrs(findNodeByPath(modelC, specs[i].path));
      for (var k = 0; k < 10; k++) {
        expect(actual[k], closeTo(modelCBefore[i][k], 1e-5));
      }
    }
    // Binding still works on modelC after the rejected rebound.
    binding.commitPose(pose2);
    expect(binding.modelRoot, same(modelC));

    // Missing joint in replacement fails cleanly.
    final modelE = await loadFixtureModel();
    findNodeByPath(modelE, 'CharacterRoot/RigPivot/Hips/Spine').detach();
    expect(
      () => binding.rebind(modelE),
      throwsBindingCode('binding.missing_joint'),
    );
    expect(binding.modelRoot, same(modelC));

    // Ownership conflict on replacement fails cleanly.
    final modelF = await loadFixtureModel();
    final otherBinding = FlutterSceneBinding.bind(
      modelRoot: modelF,
      skeleton: skeleton,
    );
    expect(
      () => binding.rebind(modelF),
      throwsBindingCode('binding.ownership_conflict'),
    );
    expect(binding.modelRoot, same(modelC));
    expect(otherBinding.isAttached, isTrue);
    // Rebind to the identical root is a no-op.
    final rebindBefore = binding.rebindCount;
    binding.rebind(modelC);
    expect(binding.rebindCount, rebindBefore);
    binding.detach();
    otherBinding.detach();
  });

  test('nonuniform and negative scale rest transforms are preserved', () async {
    final root = Node(name: 'root');
    final armature = Node(name: 'Armature');
    root.add(armature);
    final bone = Node(name: 'Bone');
    final child = Node(name: 'Child');
    armature.add(bone);
    bone.add(child);
    final boneScale = bone.scale;
    boneScale.setValues(2.0, 0.5, 1.25);
    bone.scale = boneScale;
    final boneRot = bone.rotation;
    // Negative-sign quaternion for Rz(60 deg).
    boneRot.setValues(0.0, 0.0, -0.5, -0.8660254037844386);
    bone.rotation = boneRot;
    final childPos = child.position;
    childPos.setValues(1.0, 0.0, 0.0);
    child.position = childPos;
    final boneRest = nodeTrs(bone);
    final childRest = nodeTrs(child);

    final skeleton = SkeletonDefinition.build(
      joints: [
        SkeletonJointInput(
          id: 'Bone',
          name: 'Bone',
          path: 'Armature/Bone',
          restTranslation: boneRest.sublist(0, 3),
          restRotation: boneRest.sublist(3, 7),
          restScale: boneRest.sublist(7, 10),
        ),
        SkeletonJointInput(
          id: 'Child',
          name: 'Child',
          path: 'Armature/Bone/Child',
          parentId: 'Bone',
          restTranslation: childRest.sublist(0, 3),
          restRotation: childRest.sublist(3, 7),
          restScale: childRest.sublist(7, 10),
        ),
      ],
    );
    final binding = FlutterSceneBinding.bind(
      modelRoot: root,
      skeleton: skeleton,
    );
    final pose = PoseBuffer(skeleton);
    final childId = skeleton.indexOfId('Child')!;
    final childRot = Quaternion.axisAngle(Vector3(0, 1, 0), 90 * math.pi / 180);
    pose.setJointTRS(
      childId,
      1.0,
      0.0,
      0.0,
      childRot.x,
      childRot.y,
      childRot.z,
      childRot.w,
      0.5,
      2.0,
      1.0,
    );
    binding.commitPose(pose);
    expect(child.scale.x, closeTo(0.5, 1e-5));
    expect(child.scale.y, closeTo(2.0, 1e-5));
    expect(child.scale.z, closeTo(1.0, 1e-5));
    expectRotationEquivalent(nodeRotation(child), <double>[
      childRot.x,
      childRot.y,
      childRot.z,
      childRot.w,
    ]);
    // Independent world composition with nonuniform parent scale.
    final expectedWorld =
        Matrix4.compose(
          Vector3(0, 0, 0),
          Quaternion(0, 0, -0.5, -0.8660254037844386),
          Vector3(2.0, 0.5, 1.25),
        )..multiply(
          Matrix4.compose(
            Vector3(1.0, 0.0, 0.0),
            childRot,
            Vector3(0.5, 2.0, 1.0),
          ),
        );
    expect(
      child.globalTransform.storage,
      closeMatrix(expectedWorld.storage, tolerance: 1e-5),
    );
    binding.resetToRest();
    expect(bone.scale.x, closeTo(2.0, 1e-5));
    expect(bone.scale.y, closeTo(0.5, 1e-5));
    expect(bone.scale.z, closeTo(1.25, 1e-5));
    expect(bone.rotation.z, closeTo(-0.5, 1e-5));
    expect(bone.rotation.w, closeTo(-0.8660253882408142, 1e-5));
    binding.detach();
  });

  test(
    'skeleton and scene parent mismatches fail without claiming ownership',
    () async {
      final root = Node(name: 'root');
      final rig = Node(name: 'Rig');
      root.add(rig);
      final a = Node(name: 'A');
      rig.add(a);
      final b = Node(name: 'B');
      a.add(b);
      final bPos = b.position;
      bPos.setValues(0, 1, 0);
      b.position = bPos;
      final before = <List<double>>[nodeTrs(a), nodeTrs(b)];

      SkeletonDefinition parentSkeleton({required bool bUnderA}) {
        return SkeletonDefinition.build(
          joints: [
            const SkeletonJointInput(
              id: 'A',
              name: 'A',
              path: 'Rig/A',
              restTranslation: [0, 0, 0],
              restRotation: [0, 0, 0, 1],
              restScale: [1, 1, 1],
            ),
            SkeletonJointInput(
              id: 'B',
              name: 'B',
              path: 'Rig/A/B',
              parentId: bUnderA ? 'A' : null,
              restTranslation: const [0, 1, 0],
              restRotation: const [0, 0, 0, 1],
              restScale: const [1, 1, 1],
            ),
          ],
        );
      }

      final good = parentSkeleton(bUnderA: true);
      final bound = FlutterSceneBinding.bind(modelRoot: root, skeleton: good);
      bound.detach();

      // Skeleton parent changed while paths and local rest TRS stay the same.
      final changedSkeletonParent = parentSkeleton(bUnderA: false);
      expect(
        () => FlutterSceneBinding.bind(
          modelRoot: root,
          skeleton: changedSkeletonParent,
        ),
        throwsBindingCode('skeleton.incompatible_parent'),
      );
      for (var k = 0; k < 2; k++) {
        final actual = nodeTrs(k == 0 ? a : b);
        for (var i = 0; i < 10; i++) {
          expect(actual[i], closeTo(before[k][i], 1e-9));
        }
      }
      // No ownership was claimed by the rejected bind.
      final validAgain = FlutterSceneBinding.bind(
        modelRoot: root,
        skeleton: good,
      );
      expect(validAgain.isAttached, isTrue);
      validAgain.detach();

      // Scene-node parent mismatch: the skeleton says B's parent is A while
      // the scene nests B under a non-joint X (nearest controlled joint
      // ancestor is none), with matching paths and local rest TRS.
      final sceneRoot = Node(name: 'root');
      final sceneRig = Node(name: 'Rig');
      sceneRoot.add(sceneRig);
      final sceneA = Node(name: 'A');
      final sceneX = Node(name: 'X');
      sceneRig.add(sceneA);
      sceneRig.add(sceneX);
      final sceneB = Node(name: 'B');
      sceneX.add(sceneB);
      final sceneBPos = sceneB.position;
      sceneBPos.setValues(0, 1, 0);
      sceneB.position = sceneBPos;
      final sceneBefore = <List<double>>[nodeTrs(sceneA), nodeTrs(sceneB)];
      final claimedParentSkeleton = SkeletonDefinition.build(
        joints: const [
          SkeletonJointInput(
            id: 'A',
            name: 'A',
            path: 'Rig/A',
            restTranslation: [0, 0, 0],
            restRotation: [0, 0, 0, 1],
            restScale: [1, 1, 1],
          ),
          SkeletonJointInput(
            id: 'B',
            name: 'B',
            path: 'Rig/X/B',
            parentId: 'A',
            restTranslation: [0, 1, 0],
            restRotation: [0, 0, 0, 1],
            restScale: [1, 1, 1],
          ),
        ],
      );
      expect(
        () => FlutterSceneBinding.bind(
          modelRoot: sceneRoot,
          skeleton: claimedParentSkeleton,
        ),
        throwsBindingCode('skeleton.incompatible_parent'),
      );
      for (var k = 0; k < 2; k++) {
        final actual = nodeTrs(k == 0 ? sceneA : sceneB);
        for (var i = 0; i < 10; i++) {
          expect(actual[i], closeTo(sceneBefore[k][i], 1e-9));
        }
      }
      final sceneSkeleton = SkeletonDefinition.build(
        joints: const [
          SkeletonJointInput(
            id: 'A',
            name: 'A',
            path: 'Rig/A',
            restTranslation: [0, 0, 0],
            restRotation: [0, 0, 0, 1],
            restScale: [1, 1, 1],
          ),
          SkeletonJointInput(
            id: 'B',
            name: 'B',
            path: 'Rig/X/B',
            restTranslation: [0, 1, 0],
            restRotation: [0, 0, 0, 1],
            restScale: [1, 1, 1],
          ),
        ],
      );
      final sceneBound = FlutterSceneBinding.bind(
        modelRoot: sceneRoot,
        skeleton: sceneSkeleton,
      );
      expect(sceneBound.isAttached, isTrue);
      sceneBound.detach();
    },
  );

  test('clone rejects mismatched rest without claiming ownership', () async {
    final root = Node(name: 'root');
    final rig = Node(name: 'Rig');
    root.add(rig);
    final a = Node(name: 'A');
    rig.add(a);
    final b = Node(name: 'B');
    a.add(b);
    final bPos = b.position;
    bPos.setValues(0, 1, 0);
    b.position = bPos;
    final skeleton = SkeletonDefinition.build(
      joints: const [
        SkeletonJointInput(
          id: 'A',
          name: 'A',
          path: 'Rig/A',
          restTranslation: [0, 0, 0],
          restRotation: [0, 0, 0, 1],
          restScale: [1, 1, 1],
        ),
        SkeletonJointInput(
          id: 'B',
          name: 'B',
          path: 'Rig/A/B',
          parentId: 'A',
          restTranslation: [0, 1, 0],
          restRotation: [0, 0, 0, 1],
          restScale: [1, 1, 1],
        ),
      ],
    );
    final source = FlutterSceneBinding.bind(
      modelRoot: root,
      skeleton: skeleton,
    );
    final cloned = root.clone();
    final clonedB = findNodeByPath(cloned, 'Rig/A/B');
    final mismatchedPos = clonedB.position;
    mismatchedPos.setValues(0, 1.5, 0);
    clonedB.position = mismatchedPos;
    final mismatchedBefore = nodeTrs(clonedB);

    expect(
      () => source.clone(cloned),
      throwsA(
        isA<SceneLocomotionException>().having(
          diagnosticCodes,
          'diagnostic codes',
          allOf(
            contains('binding.clone_fingerprint_mismatch'),
            contains('skeleton.incompatible_rest'),
          ),
        ),
      ),
    );
    // The clone tree was not normalized to the source rest and no ownership
    // was claimed.
    final after = nodeTrs(clonedB);
    for (var i = 0; i < 10; i++) {
      expect(after[i], closeTo(mismatchedBefore[i], 1e-9));
    }
    final cloneSkeleton = SkeletonDefinition.build(
      joints: const [
        SkeletonJointInput(
          id: 'A',
          name: 'A',
          path: 'Rig/A',
          restTranslation: [0, 0, 0],
          restRotation: [0, 0, 0, 1],
          restScale: [1, 1, 1],
        ),
        SkeletonJointInput(
          id: 'B',
          name: 'B',
          path: 'Rig/A/B',
          parentId: 'A',
          restTranslation: [0, 1.5, 0],
          restRotation: [0, 0, 0, 1],
          restScale: [1, 1, 1],
        ),
      ],
    );
    final boundClone = FlutterSceneBinding.bind(
      modelRoot: cloned,
      skeleton: cloneSkeleton,
    );
    expect(boundClone.isAttached, isTrue);
    boundClone.detach();
    // Source binding stays attached and usable.
    expect(source.isAttached, isTrue);
    source.commitPose(PoseBuffer(skeleton));
    expect(source.commitCount, 1);
    source.detach();
  });

  test('sign-flipped equivalent quaternion write is not a conflict', () async {
    final model = await loadFixtureModel();
    final skeleton = buildFixtureSkeleton(model);
    final binding = FlutterSceneBinding.bind(
      modelRoot: model,
      skeleton: skeleton,
    );
    final arm = skeleton.indexOfId('LeftUpperArm')!;
    final node = binding.nodeForJoint(arm)!;
    final pose = PoseBuffer(skeleton);
    final bend = Quaternion.axisAngle(Vector3(1, 0, 0), 25 * math.pi / 180);
    pose.setRotation(arm, bend.x, bend.y, bend.z, bend.w);
    binding.commitPose(pose);
    expect(binding.commitCount, 1);

    // Write -q: the same rotation with opposite quaternion sign.
    final q = node.rotation;
    q.setValues(-q.x, -q.y, -q.z, -q.w);
    node.rotation = q;
    binding.commitPose(pose);
    expect(binding.commitCount, 2);

    // A real rotation change is still detected as an external write.
    final r = node.rotation;
    final changed =
        Quaternion.axisAngle(Vector3(0, 0, 1), 15 * math.pi / 180) *
        Quaternion(r.x, r.y, r.z, r.w);
    r.setValues(changed.x, changed.y, changed.z, changed.w);
    node.rotation = r;
    expect(
      () => binding.commitPose(pose),
      throwsBindingCode('binding.external_transform_write'),
    );
    binding.resetToRest();
    binding.detach();
  });

  test(
    'float32-rounded node rest binds, clones, rebinds and resets against double skeleton',
    () async {
      Node buildModel({double hipsX = 0.15}) {
        final root = Node(name: 'root');
        final rig = Node(name: 'Rig');
        root.add(rig);
        final hips = Node(name: 'Hips');
        rig.add(hips);
        final spine = Node(name: 'Spine');
        hips.add(spine);
        void setRest(
          Node node,
          List<double> t,
          List<double> q,
          List<double> s,
        ) {
          final p = node.position;
          p.setValues(t[0], t[1], t[2]);
          node.position = p;
          final r = node.rotation;
          r.setValues(q[0], q[1], q[2], q[3]);
          node.rotation = r;
          final sc = node.scale;
          sc.setValues(s[0], s[1], s[2]);
          node.scale = sc;
        }

        setRest(
          hips,
          [hipsX, 0.3, -0.2],
          [0, math.sin(15 * math.pi / 180), 0, math.cos(15 * math.pi / 180)],
          [0.8, 1.2, 1.0],
        );
        setRest(
          spine,
          [0.25, 0.3, -0.1],
          [
            0,
            0,
            math.sin(22.5 * math.pi / 180),
            math.cos(22.5 * math.pi / 180),
          ],
          [1.1, 0.9, 1.0],
        );
        return root;
      }

      SkeletonDefinition buildSkeleton({bool spineUnderHips = true}) {
        return SkeletonDefinition.build(
          joints: [
            SkeletonJointInput(
              id: 'Hips',
              name: 'Hips',
              path: 'Rig/Hips',
              restTranslation: const [0.15, 0.3, -0.2],
              restRotation: [
                0,
                math.sin(15 * math.pi / 180),
                0,
                math.cos(15 * math.pi / 180),
              ],
              restScale: const [0.8, 1.2, 1.0],
            ),
            SkeletonJointInput(
              id: 'Spine',
              name: 'Spine',
              path: 'Rig/Hips/Spine',
              parentId: spineUnderHips ? 'Hips' : null,
              restTranslation: const [0.25, 0.3, -0.1],
              restRotation: [
                0,
                0,
                math.sin(22.5 * math.pi / 180),
                math.cos(22.5 * math.pi / 180),
              ],
              restScale: const [1.1, 0.9, 1.0],
            ),
          ],
        );
      }

      double quaternionAngle(List<double> a, List<double> b) {
        double norm4(List<double> v) => math.sqrt(
          math.pow(v[0], 2) +
              math.pow(v[1], 2) +
              math.pow(v[2], 2) +
              math.pow(v[3], 2),
        );
        final plus = <double>[for (var i = 0; i < 4; i++) a[i] + b[i]];
        final minus = <double>[for (var i = 0; i < 4; i++) a[i] - b[i]];
        final chord = math.min(norm4(minus), norm4(plus));
        return 2 * math.asin(math.min(1.0, chord / 2));
      }

      double translationDistance(List<double> t, List<double> expected) =>
          math.sqrt(
            math.pow(t[0] - expected[0], 2) +
                math.pow(t[1] - expected[1], 2) +
                math.pow(t[2] - expected[2], 2),
          );

      double maxScaleDelta(List<double> s, List<double> expected) => <double>[
        (s[7] - expected[0]).abs(),
        (s[8] - expected[1]).abs(),
        (s[9] - expected[2]).abs(),
      ].reduce(math.max);

      final skeleton = buildSkeleton();
      final model = buildModel();
      final hipsNode = findNodeByPath(model, 'Rig/Hips');
      final spineNode = findNodeByPath(model, 'Rig/Hips/Spine');
      final originalHips = nodeTrs(hipsNode);
      final originalSpine = nodeTrs(spineNode);
      final hipsIdx = skeleton.indexOfId('Hips')!;
      final spineIdx = skeleton.indexOfId('Spine')!;

      // The engine nodes are float32-backed: their rest readback differs from
      // the double-precision skeleton rest by float32 rounding only.
      final translationDelta = translationDistance(
        originalHips,
        skeleton[hipsIdx].restTranslation,
      );
      expect(translationDelta, greaterThan(0));
      expect(translationDelta, lessThanOrEqualTo(1e-4));
      final rotationAngle = quaternionAngle(
        originalHips.sublist(3, 7),
        skeleton[hipsIdx].restRotation,
      );
      expect(rotationAngle, greaterThan(0));
      expect(rotationAngle, lessThanOrEqualTo(0.05 * math.pi / 180));
      final rotationDegrees = rotationAngle * 180 / math.pi;
      expect(rotationDegrees, greaterThan(0));
      final spineTranslationDelta = translationDistance(
        originalSpine,
        skeleton[spineIdx].restTranslation,
      );
      expect(spineTranslationDelta, greaterThan(0));
      expect(spineTranslationDelta, lessThanOrEqualTo(1e-4));
      final spineScaleDelta = maxScaleDelta(
        originalSpine,
        skeleton[spineIdx].restScale,
      );
      expect(spineScaleDelta, greaterThan(0));
      expect(spineScaleDelta, lessThanOrEqualTo(1e-4));

      // Bind succeeds even though the skeleton fingerprint differs by float32
      // rounding of the node rest readback.
      final binding = FlutterSceneBinding.bind(
        modelRoot: model,
        skeleton: skeleton,
      );
      expect(binding.isAttached, isTrue);
      expect(binding.nodeForJoint(hipsIdx), same(hipsNode));
      expect(binding.nodeForJoint(spineIdx), same(spineNode));
      expect(binding.skeletonFingerprint, skeleton.fingerprint);

      final pose = PoseBuffer(skeleton);
      final moved = PoseBuffer(skeleton);
      moved.setTranslation(hipsIdx, 0.35, 0.9, 0.25);
      moved.setTranslation(spineIdx, 0.25, 0.75, 0.0);
      binding.commitPose(pose);
      binding.commitPose(moved);
      expect(nodeTrs(hipsNode)[0], closeTo(0.35, 1e-5));
      expect(nodeTrs(spineNode)[1], closeTo(0.75, 1e-5));
      binding.resetToRest();
      for (var i = 0; i < 10; i++) {
        expect(nodeTrs(hipsNode)[i], closeTo(originalHips[i], 1e-6));
        expect(nodeTrs(spineNode)[i], closeTo(originalSpine[i], 1e-6));
      }
      binding.detach();

      // Clone validation accepts the same float32-rounded rest.
      final cloneSource = FlutterSceneBinding.bind(
        modelRoot: model,
        skeleton: skeleton,
      );
      final clonedRoot = model.clone();
      final clone = cloneSource.clone(clonedRoot);
      expect(clone.isAttached, isTrue);
      final cloneHips = clone.nodeForJoint(hipsIdx)!;
      for (var i = 0; i < 10; i++) {
        expect(nodeTrs(cloneHips)[i], closeTo(originalHips[i], 1e-6));
      }
      cloneSource.commitPose(PoseBuffer(skeleton));
      clone.commitPose(moved);
      expect(nodeTrs(cloneHips)[0], closeTo(0.35, 1e-5));
      expect(nodeTrs(hipsNode)[0], closeTo(0.15, 1e-5));
      cloneSource.detach();
      clone.detach();

      // Rebind accepts a fresh model with the same float32-rounded rest and
      // reapplies the last committed pose; reset restores the fresh originals.
      final originalForRebind = buildModel();
      final rebindBinding = FlutterSceneBinding.bind(
        modelRoot: originalForRebind,
        skeleton: skeleton,
      );
      final fresh = buildModel();
      final freshHips = findNodeByPath(fresh, 'Rig/Hips');
      rebindBinding.commitPose(moved);
      rebindBinding.rebind(fresh);
      expect(rebindBinding.modelRoot, same(fresh));
      expect(rebindBinding.rebindCount, 1);
      expect(nodeTrs(freshHips)[0], closeTo(0.35, 1e-5));
      rebindBinding.resetToRest();
      for (var i = 0; i < 10; i++) {
        expect(nodeTrs(freshHips)[i], closeTo(originalHips[i], 1e-6));
      }
      rebindBinding.detach();

      // Materially different rest still rejects on bind and rebind.
      final shifted = buildModel(hipsX: 0.1502);
      final rebindTarget = FlutterSceneBinding.bind(
        modelRoot: buildModel(),
        skeleton: skeleton,
      );
      expect(
        () => rebindTarget.rebind(shifted),
        throwsA(
          isA<SceneLocomotionException>().having(
            diagnosticCodes,
            'diagnostic codes',
            allOf(
              contains('binding.rebind_fingerprint_mismatch'),
              contains('skeleton.incompatible_rest'),
            ),
          ),
        ),
      );
      expect(rebindTarget.modelRoot, isNot(same(shifted)));
      rebindTarget.detach();
      expect(
        () => FlutterSceneBinding.bind(modelRoot: shifted, skeleton: skeleton),
        throwsBindingCode('skeleton.incompatible_rest'),
      );

      // Parent topology mismatch still rejects with the float32 rest present.
      final changedParent = buildSkeleton(spineUnderHips: false);
      expect(
        () =>
            FlutterSceneBinding.bind(modelRoot: model, skeleton: changedParent),
        throwsBindingCode('skeleton.incompatible_parent'),
      );

      // None of the rejected binds claimed ownership.
      final stillWorks = FlutterSceneBinding.bind(
        modelRoot: model,
        skeleton: skeleton,
      );
      expect(stillWorks.isAttached, isTrue);
      stillWorks.detach();
    },
  );

  test(
    'GLB-derived wrapper and namespace paths bind through public loader',
    () async {
      final builder = GlbBuilder();
      final bytes = builder.build(<String, Object?>{
        'asset': <String, Object?>{'version': '2.0'},
        'scene': 0,
        'scenes': <Object?>[
          <String, Object?>{
            'nodes': <int>[0],
          },
        ],
        'nodes': <Object?>[
          <String, Object?>{
            'name': 'AssetRoot',
            'translation': <double>[0.5, 0.0, -1.25],
            'children': <int>[1],
          },
          <String, Object?>{
            'name': 'CharacterNamespace',
            'rotation': <double>[0.0, 0.258819, 0.0, 0.965926],
            'scale': <double>[0.75, 0.75, 0.75],
            'children': <int>[2, 5],
          },
          <String, Object?>{
            'name': 'mixamorig:Hips',
            'translation': <double>[0.0, 1.0, 0.0],
            'children': <int>[3],
          },
          <String, Object?>{
            'name': 'mixamorig:Spine',
            'translation': <double>[0.0, 0.25, 0.0],
            'rotation': <double>[0.0, 0.0, 0.258819, 0.965926],
            'children': <int>[4],
          },
          <String, Object?>{
            'name': 'mixamorig:LeftArm',
            'translation': <double>[0.2, 0.0, 0.0],
          },
          <String, Object?>{
            'name': 'PropSocket',
            'translation': <double>[0.0, 1.5, 0.0],
          },
        ],
      });
      final root = await Node.fromGlbBytes(bytes);
      final jointNames = <String>[
        'mixamorig:Hips',
        'mixamorig:Spine',
        'mixamorig:LeftArm',
      ];
      final nodes = <Node>[
        for (final name in jointNames) root.getChildByName(name)!,
      ];
      final paths = <String>[
        for (final node in nodes) Node.getNamePath(root, node)!.join('/'),
      ];
      expect(paths, <String>[
        'AssetRoot/CharacterNamespace/mixamorig:Hips',
        'AssetRoot/CharacterNamespace/mixamorig:Hips/mixamorig:Spine',
        'AssetRoot/CharacterNamespace/mixamorig:Hips/mixamorig:Spine/'
            'mixamorig:LeftArm',
      ]);

      final skeleton = SkeletonDefinition.build(
        joints: <SkeletonJointInput>[
          for (var i = 0; i < jointNames.length; i++)
            SkeletonJointInput(
              id: jointNames[i],
              name: jointNames[i],
              path: paths[i],
              parentId: i == 0 ? null : jointNames[i - 1],
              restTranslation: nodeTrs(nodes[i]).sublist(0, 3),
              restRotation: nodeTrs(nodes[i]).sublist(3, 7),
              restScale: nodeTrs(nodes[i]).sublist(7, 10),
            ),
        ],
      );
      final original = <List<double>>[for (final node in nodes) nodeTrs(node)];
      final wrapper = findNodeByPath(root, 'AssetRoot/CharacterNamespace');
      final wrapperBefore = nodeTrs(wrapper);
      final socket = findNodeByPath(
        root,
        'AssetRoot/CharacterNamespace/PropSocket',
      );
      final socketBefore = nodeTrs(socket);

      final binding = FlutterSceneBinding.bind(
        modelRoot: root,
        skeleton: skeleton,
      );
      expect(binding.isAttached, isTrue);
      expect(binding.jointScenePaths, <int, String>{
        0: paths[0],
        1: paths[1],
        2: paths[2],
      });
      for (var i = 0; i < nodes.length; i++) {
        expect(binding.nodeForJoint(i), same(nodes[i]));
      }

      final spineIdx = skeleton.indexOfId('mixamorig:Spine')!;
      final armIdx = skeleton.indexOfId('mixamorig:LeftArm')!;
      final pose = PoseBuffer(skeleton);
      final spineBend = Quaternion.axisAngle(
        Vector3(0, 1, 0),
        25 * math.pi / 180,
      );
      pose.setRotation(
        spineIdx,
        spineBend.x,
        spineBend.y,
        spineBend.z,
        spineBend.w,
      );
      pose.setTranslation(armIdx, 0.25, 0.1, 0.0);
      binding.commitPose(pose);
      expect(nodeTrs(nodes[2])[0], closeTo(0.25, 1e-5));
      expectRotationEquivalent(nodeRotation(nodes[1]), <double>[
        spineBend.x,
        spineBend.y,
        spineBend.z,
        spineBend.w,
      ]);
      for (var i = 0; i < 10; i++) {
        expect(nodeTrs(wrapper)[i], closeTo(wrapperBefore[i], 1e-9));
        expect(nodeTrs(socket)[i], closeTo(socketBefore[i], 1e-9));
      }
      binding.resetToRest();
      for (var i = 0; i < nodes.length; i++) {
        final actual = nodeTrs(nodes[i]);
        for (var k = 0; k < 10; k++) {
          expect(actual[k], closeTo(original[i][k], 1e-6));
        }
      }
      binding.detach();
    },
  );
}

List<String> diagnosticCodesLater(void Function() action) {
  try {
    action();
  } on SceneLocomotionException catch (error) {
    return diagnosticCodes(error);
  }
  return const <String>[];
}
