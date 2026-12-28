import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'package:vector_math/vector_math.dart';

import '../test/binding/binding_fixture.dart';
import 'binding_support.dart';

const String _artifactDir = 'docs/verification/artifacts/SL-008';
const double _landmarkTolerancePixels = 2.0;
const double _actorSeparationMetres = 2.2;

final class _Instance {
  _Instance({
    required this.label,
    required this.actor,
    required this.model,
    required this.binding,
  });

  final String label;
  final Node actor;
  Node model;
  final FlutterSceneBinding binding;
}

List<double> _trs(Node node) => nodeTrs(node);

String _digest(List<double> trs) {
  final buffer = StringBuffer();
  for (final value in trs) {
    buffer.write((value * 1e6).round().toRadixString(16));
    buffer.write(',');
  }
  return buffer.toString();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Flutter Scene GPU binding and skinning verification', (
    tester,
  ) async {
    Directory(_artifactDir).createSync(recursive: true);
    FlutterScene.ensureInitialized();
    final scene = Scene();
    await tester.runAsync(Scene.initializeStaticResources);
    expect(Scene.isReadyToRender, isTrue);

    final bytes = File(gpuFixturePath).readAsBytesSync();
    final glb = parseFixtureGlb(bytes);
    final rootA = (await tester.runAsync(() => Node.fromGlbBytes(bytes)))!;
    final skeleton = buildFixtureSkeleton(rootA);

    // Embedded animation takes via the public conversion adapter.
    final embeddedClips = EmbeddedAnimationAdapter.convertAll(
      modelRoot: rootA,
      skeleton: skeleton,
    );
    final walkClip = embeddedClips.firstWhere((clip) => clip.id == 'Walk');
    final samplerA = ClipSampler(walkClip, skeleton: skeleton);
    final samplerB = ClipSampler(walkClip, skeleton: skeleton);

    final actorA = Node(name: 'ActorA');
    final actorB = Node(name: 'ActorB');
    final actorAPlacement = Vector3(-1.5, -0.25, 2.0);
    final localX = Vector3(math.cos(math.pi / 6), 0, -math.sin(math.pi / 6));
    final actorBPlacement = actorAPlacement + localX * _actorSeparationMetres;
    final ap = actorA.position;
    ap.setFrom(actorAPlacement);
    actorA.position = ap;
    final bp = actorB.position;
    bp.setFrom(actorBPlacement);
    actorB.position = bp;

    actorA.add(rootA);
    final bindingA = FlutterSceneBinding.bind(
      modelRoot: rootA,
      skeleton: skeleton,
      scene: scene,
    );
    final rootB = rootA.clone();
    final bindingB = bindingA.clone(rootB, scene: scene);
    actorB.add(rootB);
    scene.add(actorA);
    scene.add(actorB);

    final modelACenter = Vector3(0, 0, 0);
    final modelBCenter =
        actorBPlacement -
        actorAPlacement +
        Vector3(1.5, 0.25, -2.0) +
        Vector3(-1.5, -0.25, 2.0);
    final midpoint = (modelACenter + Vector3(1.905, 0, -1.1)) * 0.5;
    final cameraTarget = Vector3(midpoint.x, 0.8, midpoint.z);
    final camera = PerspectiveCamera(
      fovRadiansY: 45 * math.pi / 180,
      position: cameraTarget + Vector3(2.1, 0.35, 3.64),
      target: cameraTarget,
    );
    expect(modelBCenter.x, closeTo(1.905, 1e-3));

    final meshNodeA = findNodeByPath(
      rootA,
      'CharacterRoot/RigPivot/TinyCharacterMesh',
    );
    final characterRootA = findNodeByPath(rootA, 'CharacterRoot');
    final rigPivotA = findNodeByPath(rootA, 'CharacterRoot/RigPivot');
    final meshPrimitivesBefore = List<MeshPrimitive>.of(
      meshNodeA.mesh!.primitives,
    );
    final materialIdsBefore = <Material>[
      for (final primitive in meshNodeA.mesh!.primitives) primitive.material,
    ];
    final materialTypesBefore = <String>[
      for (final primitive in meshNodeA.mesh!.primitives)
        primitive.material.runtimeType.toString(),
    ];
    final skinJointsBefore = List<Node?>.of(meshNodeA.skin!.joints);
    final skinIbmsBefore = <List<double>>[
      for (final matrix in meshNodeA.skin!.inverseBindMatrices)
        List<double>.of(matrix.storage),
    ];
    final placementBefore = <String, List<double>>{
      'root': _trs(rootA),
      'CharacterRoot': _trs(characterRootA),
      'CharacterRoot/RigPivot': _trs(rigPivotA),
      'CharacterRoot/RigPivot/TinyCharacterMesh': _trs(meshNodeA),
    };
    final actorPlacementBefore = <String, List<double>>{
      'ActorA': _trs(actorA),
      'ActorB': _trs(actorB),
    };

    final evidence = <String, Object?>{
      'fixture': <String, Object?>{
        'path': gpuFixturePath,
        'byteLength': bytes.length,
        'primitives': <Object?>[
          for (final primitive in glb.primitives)
            <String, Object?>{
              'material': primitive.materialName,
              'vertices': primitive.vertexCount,
            },
        ],
        'inverseBindMatrices': glb.inverseBindMatrices.length,
      },
      'environment': <String, Object?>{
        'os': Platform.operatingSystem,
        'osVersion': Platform.operatingSystemVersion,
        'dartVersion': Platform.version,
      },
      'skeleton': <String, Object?>{
        'fingerprint': skeleton.fingerprint,
        'joints': skeleton.jointCount,
        'palettes': skeleton.skinPalettes.length,
      },
      'embeddedClips': <Object?>[
        for (final clip in embeddedClips)
          <String, Object?>{
            'id': clip.id,
            'duration': clip.duration,
            'tracks': clip.tracks.length,
            'keyCount': clip.metadata['keyCount'],
            'refinedKeys': clip.metadata['refinedKeys'],
          },
      ],
      'renderPath': <String, Object?>{
        'meshPrimitives': meshNodeA.mesh!.primitives.length,
        'materials': <String>[
          for (var i = 0; i < meshNodeA.mesh!.primitives.length; i++)
            '${meshNodeA.mesh!.primitives[i].material.runtimeType}'
                '(${i == 0 ? 'Body' : 'Accent'})',
        ],
        'geometry': <String>[
          for (final primitive in meshNodeA.mesh!.primitives)
            primitive.geometry.runtimeType.toString(),
        ],
        'skinJoints': meshNodeA.skin!.joints.length,
        'skeletonPaletteEntries': skeleton.skinPalettes.isEmpty
            ? 0
            : skeleton.skinPalettes.first.jointIndices.length,
        'camera': <String, Object?>{
          'fovDegrees': 45,
          'position': <double>[
            camera.position.x,
            camera.position.y,
            camera.position.z,
          ],
          'target': <String, double>{
            'x': cameraTarget.x,
            'y': cameraTarget.y,
            'z': cameraTarget.z,
          },
          'viewport': <int>[kFrameWidth, kFrameHeight],
        },
      },
      'characterRootTrs': <String, List<double>>{
        for (final entry in placementBefore.entries) entry.key: entry.value,
      },
      'states': <Object?>[],
      'lifecycle': <Object?>[],
    };

    var tick = 0;
    var lastRgba = Uint8List(0);

    Future<Uint8List> capture(String artifactName) async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      scene.render(
        camera,
        canvas,
        viewport: ui.Rect.fromLTWH(
          0,
          0,
          kFrameWidth.toDouble(),
          kFrameHeight.toDouble(),
        ),
        pixelRatio: 1.0,
      );
      final picture = recorder.endRecording();
      final image = await picture.toImage(kFrameWidth, kFrameHeight);
      final raw = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final rgba = Uint8List.fromList(
        raw!.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes),
      );
      await tester.runAsync(() async {
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        if (png != null) {
          File('$_artifactDir/$artifactName.png').writeAsBytesSync(
            png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
          );
        }
      });
      image.dispose();
      lastRgba = rgba;
      return rgba;
    }

    void checkPreservedModel(
      Node model,
      Map<String, List<double>> before,
      String stage,
    ) {
      for (final entry in before.entries) {
        final node = entry.key == 'root'
            ? model
            : findNodeByPath(model, entry.key);
        final actual = _trs(node);
        for (var i = 0; i < 10; i++) {
          expect(
            actual[i],
            closeTo(entry.value[i], 1e-6),
            reason: '$stage placement ${entry.key}[$i] preserved',
          );
        }
      }
    }

    void checkPreservedSkin() {
      expect(meshNodeA.mesh!.primitives.length, 2);
      for (var i = 0; i < 2; i++) {
        expect(meshNodeA.mesh!.primitives[i], same(meshPrimitivesBefore[i]));
        expect(
          meshNodeA.mesh!.primitives[i].material,
          same(materialIdsBefore[i]),
        );
        expect(
          meshNodeA.mesh!.primitives[i].material.runtimeType.toString(),
          materialTypesBefore[i],
        );
      }
      expect(meshNodeA.skin!.joints.length, skinJointsBefore.length);
      for (var i = 0; i < skinJointsBefore.length; i++) {
        expect(meshNodeA.skin!.joints[i], same(skinJointsBefore[i]));
      }
      for (var i = 0; i < skinIbmsBefore.length; i++) {
        final actual = meshNodeA.skin!.inverseBindMatrices[i].storage;
        for (var k = 0; k < 16; k++) {
          expect(actual[k], closeTo(skinIbmsBefore[i][k], 1e-9));
        }
      }
      // Skeleton palette mirrors the fixture skin data.
      final palette = skeleton.skinPalettes.single;
      expect(palette.jointIndices.length, skinJointsBefore.length);
      for (var i = 0; i < palette.inverseBindMatrices.length; i++) {
        for (var k = 0; k < 16; k++) {
          expect(
            palette.inverseBindMatrices[i][k],
            closeTo(skinIbmsBefore[i][k], 1e-5),
          );
        }
      }
    }

    void recordLandmarks({
      required String state,
      required String artifact,
      required List<_Instance> instances,
      required Map<String, String> descriptions,
    }) {
      final components = findAccentComponents(lastRgba);
      final input = <InstanceBoxes>[];
      for (final instance in instances) {
        final boxes = computeAccentBoxes(
          modelRoot: instance.model,
          skeleton: skeleton,
          glb: glb,
        );
        input.add(
          InstanceBoxes(
            label: instance.label,
            boxes: <ProjectedBox>[
              for (final box in boxes) projectBox(box, camera, skeleton),
            ],
          ),
        );
      }
      final landmarks = measureLandmarks(
        instances: input,
        renderedComponents: components,
        skeleton: skeleton,
        tolerancePixels: _landmarkTolerancePixels,
      );
      final maxDelta = landmarks
          .map((landmark) => landmark.maxDelta)
          .reduce(math.max);
      final stateJson = <String, Object?>{
        'state': state,
        'description': descriptions,
        'artifact': '$_artifactDir/$artifact.png',
        'tick': tick,
        'renderedAccentComponents': components.length,
        'landmarks': <Object?>[
          for (final landmark in landmarks) landmark.toJson(),
        ],
        'maxDeltaPixels': maxDelta,
        'tolerancePixels': _landmarkTolerancePixels,
        'pass': landmarks.every((landmark) => landmark.pass),
        'commitLog': <String, Object?>{
          for (final instance in instances)
            instance.label: <String, Object?>{
              'commitCount': instance.binding.commitCount,
              'presentedCommitCount': instance.binding.presentedCommitCount,
              'hiddenWindowCount': instance.binding.hiddenWindowCount,
              'conflictWindowCount': instance.binding.conflictWindowCount,
              'log': <Object?>[
                for (final record in instance.binding.commitLog)
                  record.toJson(),
              ],
            },
        },
      };
      (evidence['states']! as List).add(stateJson);
      for (final landmark in landmarks) {
        expect(
          landmark.maxDelta,
          lessThanOrEqualTo(_landmarkTolerancePixels),
          reason:
              '$state ${landmark.instanceLabel} joints ${landmark.jointIds} '
              'expected=(${landmark.expectedLeft.toStringAsFixed(2)},'
              '${landmark.expectedTop.toStringAsFixed(2)},'
              '${landmark.expectedRight.toStringAsFixed(2)},'
              '${landmark.expectedBottom.toStringAsFixed(2)}) '
              'rendered=(${landmark.rendered.left.toStringAsFixed(2)},'
              '${landmark.rendered.top.toStringAsFixed(2)},'
              '${landmark.rendered.right.toStringAsFixed(2)},'
              '${landmark.rendered.bottom.toStringAsFixed(2)})',
        );
      }
      expect(
        landmarks.every((landmark) => landmark.pass),
        isTrue,
        reason: '$state landmarks within 2 px',
      );
    }

    void recordLifecycle(String event, Map<String, Object?> details) {
      (evidence['lifecycle']! as List).add(<String, Object?>{
        'event': event,
        'tick': tick,
        ...details,
      });
    }

    void expectPresentedThisFrame(String label, FlutterSceneBinding binding) {
      expect(binding.commitLog, isNotEmpty);
      final record = binding.commitLog.last;
      expect(record.frame, tick, reason: '$label frame index');
      expect(record.commitsInWindow, 1, reason: '$label one final commit');
      expect(record.visible, isTrue, reason: '$label visible');
      expect(record.mounted, isTrue, reason: '$label mounted');
      expect(
        binding.presentedCommitCount,
        binding.commitLog.length,
        reason: '$label presented count matches log',
      );
    }

    // ---------------------------------------------------------------- frame 0
    // Rest pose on both instances.
    final restPose = PoseBuffer(skeleton);
    bindingA.commitPose(restPose);
    bindingB.commitPose(restPose);
    final worldBeforeTick = <String, List<double>>{
      for (final spec in fixtureJointSpecs())
        spec.path: _trs(findNodeByPath(rootA, spec.path)),
    };
    await capture('01_rest_pose');
    expectPresentedThisFrame('A', bindingA);
    expectPresentedThisFrame('B', bindingB);
    expect(bindingA.commitLog.length, 1);
    expect(bindingB.commitLog.length, 1);
    // The scene tick after the commit did not overwrite the committed pose.
    for (final spec in fixtureJointSpecs()) {
      final actual = _trs(findNodeByPath(rootA, spec.path));
      for (var i = 0; i < 10; i++) {
        expect(actual[i], closeTo(worldBeforeTick[spec.path]![i], 1e-6));
      }
    }
    recordLandmarks(
      state: 'rest_pose',
      artifact: '01_rest_pose',
      instances: <_Instance>[
        _Instance(label: 'A', actor: actorA, model: rootA, binding: bindingA),
        _Instance(label: 'B', actor: actorB, model: rootB, binding: bindingB),
      ],
      descriptions: <String, String>{
        'A': 'rest reference pose, actor yaw 0',
        'B': 'rest reference pose, actor yaw 0, cloned tree',
      },
    );
    checkPreservedModel(rootA, placementBefore, 'frame0');
    checkPreservedSkin();
    for (final entry in actorPlacementBefore.entries) {
      final node = entry.key == 'ActorA' ? actorA : actorB;
      final actual = _trs(node);
      for (var i = 0; i < 10; i++) {
        expect(actual[i], closeTo(entry.value[i], 1e-6), reason: entry.key);
      }
    }
    tick += 1;

    // ---------------------------------------------------------------- frame 1
    // Bent limbs: independently posed instances.
    Quaternion restQuaternion(int runtime) {
      final rest = skeleton[runtime].restRotation;
      return Quaternion(rest[0], rest[1], rest[2], rest[3]);
    }

    Quaternion composeDelta(int runtime, Quaternion delta) =>
        delta * restQuaternion(runtime);

    final bentA = PoseBuffer(skeleton);
    void setRot(PoseBuffer pose, String id, Quaternion q) {
      final runtime = skeleton.indexOfId(id)!;
      pose.setRotation(runtime, q.x, q.y, q.z, q.w);
    }

    setRot(
      bentA,
      'LeftUpperArm',
      composeDelta(
        skeleton.indexOfId('LeftUpperArm')!,
        Quaternion.axisAngle(Vector3(1, 0, 0), -70 * math.pi / 180),
      ),
    );
    setRot(
      bentA,
      'LeftLowerArm',
      Quaternion.axisAngle(Vector3(0, 0, 1), -40 * math.pi / 180),
    );
    setRot(
      bentA,
      'Head',
      Quaternion.axisAngle(Vector3(0, 1, 0), 20 * math.pi / 180),
    );
    final bentB = PoseBuffer(skeleton);
    setRot(
      bentB,
      'RightUpperArm',
      composeDelta(
        skeleton.indexOfId('RightUpperArm')!,
        Quaternion.axisAngle(Vector3(1, 0, 0), -70 * math.pi / 180),
      ),
    );
    setRot(
      bentB,
      'RightLowerArm',
      Quaternion.axisAngle(Vector3(0, 0, 1), 40 * math.pi / 180),
    );
    final hipsIndex = skeleton.indexOfId('Hips')!;
    bentB.setTranslation(hipsIndex, 0.0, 1.06, 0.0);
    bindingA.commitPose(bentA);
    bindingB.commitPose(bentB);
    await capture('02_bent_limb');
    expectPresentedThisFrame('A', bindingA);
    expectPresentedThisFrame('B', bindingB);
    expect(bindingA.commitLog.length, 2);
    expect(bindingB.commitLog.length, 2);
    final bentALeftArm = nodeRotation(
      findNodeByPath(
        rootA,
        'CharacterRoot/RigPivot/Hips/Spine/Chest/LeftUpperArm',
      ),
    );
    final bendBLowerArm = nodeRotation(
      findNodeByPath(
        rootB,
        'CharacterRoot/RigPivot/Hips/Spine/Chest/LeftUpperArm',
      ),
    );
    expect(_digest(bentALeftArm), isNot(_digest(bendBLowerArm)));
    recordLandmarks(
      state: 'bent_limb',
      artifact: '02_bent_limb',
      instances: <_Instance>[
        _Instance(label: 'A', actor: actorA, model: rootA, binding: bindingA),
        _Instance(label: 'B', actor: actorB, model: rootB, binding: bindingB),
      ],
      descriptions: <String, String>{
        'A': 'left arm bent forward at shoulder and elbow, head yaw 20 deg',
        'B': 'right arm bent forward at shoulder and elbow, hips raised',
      },
    );
    checkPreservedModel(rootA, placementBefore, 'frame1');
    checkPreservedSkin();
    for (final entry in actorPlacementBefore.entries) {
      final node = entry.key == 'ActorA' ? actorA : actorB;
      final actual = _trs(node);
      for (var i = 0; i < 10; i++) {
        expect(actual[i], closeTo(entry.value[i], 1e-6), reason: entry.key);
      }
    }
    tick += 1;

    // ---------------------------------------------------------------- frame 2
    // Nonzero actor yaw with two instances sharing one converted MotionClip
    // through independent samplers/cursors.
    final yawActorA = Quaternion.axisAngle(
      Vector3(0, 1, 0),
      20 * math.pi / 180,
    );
    final actorRot = actorA.rotation;
    actorRot.setValues(yawActorA.x, yawActorA.y, yawActorA.z, yawActorA.w);
    actorA.rotation = actorRot;
    samplerA.reset();
    samplerB.reset();
    for (var i = 0; i < 15; i++) {
      samplerA.advance(1 / 120);
    }
    for (var i = 0; i < 27; i++) {
      samplerB.advance(1 / 120);
    }
    expect(samplerA.localTime, closeTo(0.125, 1e-9));
    expect(samplerB.localTime, closeTo(0.225, 1e-9));
    final poseA = PoseBuffer(skeleton);
    final poseB = PoseBuffer(skeleton);
    samplerA.sampleInto(poseA);
    samplerB.sampleInto(poseB);
    bindingA.commitPose(poseA);
    bindingB.commitPose(poseB);
    await capture('03_actor_yaw_shared_clip');
    expectPresentedThisFrame('A', bindingA);
    expectPresentedThisFrame('B', bindingB);
    expect(bindingA.commitLog.length, 3);
    expect(bindingB.commitLog.length, 3);
    // Poses differ even though both instances share the same MotionClip and
    // the same SkeletonDefinition.
    final poseAJoint = nodeRotation(
      findNodeByPath(
        rootA,
        'CharacterRoot/RigPivot/Hips/LeftUpperLeg/LeftLowerLeg',
      ),
    );
    final poseBJoint = nodeRotation(
      findNodeByPath(
        rootB,
        'CharacterRoot/RigPivot/Hips/LeftUpperLeg/LeftLowerLeg',
      ),
    );
    expect(_digest(poseAJoint), isNot(_digest(poseBJoint)));
    recordLandmarks(
      state: 'actor_yaw_shared_clip',
      artifact: '03_actor_yaw_shared_clip',
      instances: <_Instance>[
        _Instance(label: 'A', actor: actorA, model: rootA, binding: bindingA),
        _Instance(label: 'B', actor: actorB, model: rootB, binding: bindingB),
      ],
      descriptions: <String, String>{
        'A': 'actor yaw +20 deg, shared Walk clip sampled at 0.125 s',
        'B': 'actor yaw 0, shared Walk clip sampled at 0.225 s (own cursor)',
      },
    );
    checkPreservedModel(rootA, placementBefore, 'frame2');
    checkPreservedSkin();
    tick += 1;

    // ---------------------------------------------------------------- frame 3
    // Hidden instance: transforms still commit, no presented commit logged.
    actorB.visible = false;
    samplerA.reset();
    samplerB.reset();
    for (var i = 0; i < 18; i++) {
      samplerA.advance(1 / 120);
    }
    for (var i = 0; i < 30; i++) {
      samplerB.advance(1 / 120);
    }
    samplerA.sampleInto(poseA);
    samplerB.sampleInto(poseB);
    final hiddenBJoint = findNodeByPath(rootB, 'CharacterRoot/RigPivot/Hips');
    final hiddenBTrsBefore = _trs(hiddenBJoint);
    final hiddenBLogBefore = bindingB.commitLog.length;
    final hiddenBPresentedBefore = bindingB.presentedCommitCount;
    bindingA.commitPose(poseA);
    bindingB.commitPose(poseB);
    await capture('04_hidden_b');
    expectPresentedThisFrame('A', bindingA);
    expect(bindingB.commitLog.length, hiddenBLogBefore);
    expect(bindingB.presentedCommitCount, hiddenBPresentedBefore);
    expect(bindingB.hiddenWindowCount, 1);
    expect(bindingB.commitCount, 4);
    expect(_digest(_trs(hiddenBJoint)), isNot(_digest(hiddenBTrsBefore)));
    // Only instance A is rendered while B is hidden.
    final hiddenComponents = findAccentComponents(lastRgba);
    expect(hiddenComponents.length, 4);
    recordLandmarks(
      state: 'hidden_b',
      artifact: '04_hidden_b',
      instances: <_Instance>[
        _Instance(label: 'A', actor: actorA, model: rootA, binding: bindingA),
      ],
      descriptions: <String, String>{
        'A': 'visible, Walk clip advanced to 0.15 s, actor yaw +20 deg',
        'B': 'hidden (actor.visible=false): commit applied, no presented log',
      },
    );
    recordLifecycle('hidden_commit', <String, Object?>{
      'instance': 'B',
      'commitCount': bindingB.commitCount,
      'presentedCommitCount': bindingB.presentedCommitCount,
      'hiddenWindowCount': bindingB.hiddenWindowCount,
      'logEntries': bindingB.commitLog.length,
    });
    actorB.visible = true;
    tick += 1;

    // ---------------------------------------------------------------- frame 4
    // A subsequent scene tick/render without a graph step cannot overwrite
    // or double-advance the committed graph state.
    final tickJoints = <String>[
      for (final spec in fixtureJointSpecs()) spec.path,
      'CharacterRoot/RigPivot/Hips/Spine',
    ];
    final jointSnapshotA = <String, List<double>>{
      for (final spec in fixtureJointSpecs())
        'A:${spec.path}': _trs(findNodeByPath(rootA, spec.path)),
      for (final spec in fixtureJointSpecs())
        'B:${spec.path}': _trs(findNodeByPath(rootB, spec.path)),
    };
    final samplerATime = samplerA.localTime;
    final samplerBTime = samplerB.localTime;
    final samplerALoops = samplerA.loopCount;
    final samplerBLoops = samplerB.loopCount;
    final commitCountA = bindingA.commitCount;
    final commitCountB = bindingB.commitCount;
    final logLengthA = bindingA.commitLog.length;
    final logLengthB = bindingB.commitLog.length;
    expect(tickJoints, isNotEmpty);
    scene.update(1 / 60);
    await capture('05_tick_without_commit');
    expect(samplerA.localTime, samplerATime);
    expect(samplerB.localTime, samplerBTime);
    expect(samplerA.loopCount, samplerALoops);
    expect(samplerB.loopCount, samplerBLoops);
    expect(bindingA.commitCount, commitCountA);
    expect(bindingB.commitCount, commitCountB);
    expect(bindingA.commitLog.length, logLengthA);
    expect(bindingB.commitLog.length, logLengthB);
    for (final spec in fixtureJointSpecs()) {
      final actualA = _trs(findNodeByPath(rootA, spec.path));
      final expectA = jointSnapshotA['A:${spec.path}']!;
      final actualB = _trs(findNodeByPath(rootB, spec.path));
      final expectB = jointSnapshotA['B:${spec.path}']!;
      for (var i = 0; i < 10; i++) {
        expect(actualA[i], closeTo(expectA[i], 1e-6));
        expect(actualB[i], closeTo(expectB[i], 1e-6));
      }
    }
    // The rendered state still matches the CPU reference (nothing moved).
    recordLandmarks(
      state: 'tick_without_commit',
      artifact: '05_tick_without_commit',
      instances: <_Instance>[
        _Instance(label: 'A', actor: actorA, model: rootA, binding: bindingA),
        _Instance(label: 'B', actor: actorB, model: rootB, binding: bindingB),
      ],
      descriptions: <String, String>{
        'A': 'unchanged after scene.update(1/60) and render',
        'B': 'unchanged after scene.update(1/60) and render',
      },
    );
    (evidence['tickIsolation'] = <String, Object?>{
      'samplerATime': samplerA.localTime,
      'samplerBTime': samplerB.localTime,
      'bindingACommitCount': bindingA.commitCount,
      'bindingBCommitCount': bindingB.commitCount,
      'bindingALogEntries': bindingA.commitLog.length,
      'bindingBLogEntries': bindingB.commitLog.length,
      'jointsCompared': fixtureJointSpecs().length * 2,
    });
    recordLifecycle('tick_without_commit', <String, Object?>{
      'samplerATime': samplerA.localTime,
      'samplerBTime': samplerB.localTime,
    });
    tick += 1;

    // ---------------------------------------------------------------- frame 5
    // Rebind after a model swap: old nodes cannot be written; new tree renders.
    final oldRootAJointsBefore = <String, List<double>>{
      for (final spec in fixtureJointSpecs())
        spec.path: _trs(findNodeByPath(rootA, spec.path)),
    };
    final newRootA = (await tester.runAsync(() => Node.fromGlbBytes(bytes)))!;
    actorA.remove(rootA);
    actorA.add(newRootA);
    bindingA.rebind(newRootA);
    expect(bindingA.modelRoot, same(newRootA));
    expect(bindingA.rebindCount, 1);
    samplerA.reset();
    samplerB.reset();
    for (var i = 0; i < 21; i++) {
      samplerA.advance(1 / 120);
    }
    for (var i = 0; i < 29; i++) {
      samplerB.advance(1 / 120);
    }
    samplerA.sampleInto(poseA);
    samplerB.sampleInto(poseB);
    bindingA.commitPose(poseA);
    bindingB.commitPose(poseB);
    await capture('06_rebind_model_swap');
    expectPresentedThisFrame('A', bindingA);
    expectPresentedThisFrame('B', bindingB);
    expect(
      bindingA.commitLog.length,
      5,
      reason: 'A frames ${bindingA.commitLog.map((r) => r.frame).toList()}',
    );
    expect(
      bindingB.commitLog.length,
      4,
      reason: 'B frames ${bindingB.commitLog.map((r) => r.frame).toList()}',
    );
    for (final spec in fixtureJointSpecs()) {
      final actual = _trs(findNodeByPath(rootA, spec.path));
      final before = oldRootAJointsBefore[spec.path]!;
      for (var i = 0; i < 10; i++) {
        expect(
          actual[i],
          closeTo(before[i], 1e-6),
          reason: 'stale old node ${spec.path} untouched after rebind',
        );
      }
    }
    recordLandmarks(
      state: 'rebind_model_swap',
      artifact: '06_rebind_model_swap',
      instances: <_Instance>[
        _Instance(
          label: 'A',
          actor: actorA,
          model: newRootA,
          binding: bindingA,
        ),
        _Instance(label: 'B', actor: actorB, model: rootB, binding: bindingB),
      ],
      descriptions: <String, String>{
        'A': 'fresh model load swapped in via rebind, shared Walk 0.175 s',
        'B': 'original clone, shared Walk sampled at 0.2417 s',
      },
    );
    recordLifecycle('rebind', <String, Object?>{
      'modelSwapped': true,
      'rebindCount': bindingA.rebindCount,
      'oldRootNodesPreserved': fixtureJointSpecs().length,
      'modelFingerprint': bindingA.modelFingerprint,
    });
    // New model keeps its own placement, mesh, material and skin data.
    final newMesh = findNodeByPath(
      newRootA,
      'CharacterRoot/RigPivot/TinyCharacterMesh',
    );
    expect(newMesh.mesh!.primitives.length, 2);
    expect(newMesh.skin!.joints.length, 14);
    final newCharacterRoot = findNodeByPath(newRootA, 'CharacterRoot');
    for (var i = 0; i < 10; i++) {
      expect(
        nodeTrs(newCharacterRoot)[i],
        closeTo(placementBefore['CharacterRoot']![i], 1e-6),
      );
    }
    tick += 1;

    // ---------------------------------------------------------------- frame 6
    // Detached instance: restores originals, stops writing and stops logging.
    bindingA.detach();
    expect(bindingA.isAttached, isFalse);
    final detachedThrows = <String>[];
    try {
      bindingA.commitPose(poseA);
    } on SceneLocomotionException catch (error) {
      detachedThrows.addAll(error.diagnostics.map((d) => d.code));
    }
    expect(detachedThrows, contains('binding.detached'));
    final newRootRest = findNodeByPath(newRootA, 'CharacterRoot/RigPivot/Hips');
    expect(nodeTrs(newRootRest)[1], closeTo(1.0, 1e-5));
    final detachedLogBefore = bindingA.commitLog.length;
    final detachedPresentedBefore = bindingA.presentedCommitCount;
    samplerB.reset();
    for (var i = 0; i < 25; i++) {
      samplerB.advance(1 / 120);
    }
    samplerB.sampleInto(poseB);
    bindingB.commitPose(poseB);
    await capture('07_detached_a');
    expect(bindingA.commitLog.length, detachedLogBefore);
    expect(bindingA.presentedCommitCount, detachedPresentedBefore);
    expectPresentedThisFrame('B', bindingB);
    expect(bindingB.commitLog.length, 5);
    recordLandmarks(
      state: 'detached_a',
      artifact: '07_detached_a',
      instances: <_Instance>[
        _Instance(
          label: 'A',
          actor: actorA,
          model: newRootA,
          binding: bindingA,
        ),
        _Instance(label: 'B', actor: actorB, model: rootB, binding: bindingB),
      ],
      descriptions: <String, String>{
        'A':
            'detached binding restored rest pose; commit throws binding.detached',
        'B': 'attached, Walk sampled at 0.2083 s',
      },
    );
    recordLifecycle('detach', <String, Object?>{
      'instance': 'A',
      'isAttached': bindingA.isAttached,
      'detachedCommitDiagnostics': detachedThrows,
      'presentedCommitCount': bindingA.presentedCommitCount,
      'hiddenWindowCount': bindingA.hiddenWindowCount,
    });
    tick += 1;

    // --------------------------------------------------------- engine clip gate
    // Overlapping engine clips must be stopped by the host; the binding
    // detects the external write and refuses to mix writers.
    final engineAnimation = rootB.findAnimationByName('Idle')!;
    final engineClip = rootB.createAnimationClip(engineAnimation)..play();
    scene.update(1 / 60);
    final conflictCodes = <String>[];
    try {
      bindingB.commitPose(poseB);
    } on SceneLocomotionException catch (error) {
      conflictCodes.addAll(error.diagnostics.map((d) => d.code));
    }
    expect(conflictCodes, contains('binding.external_transform_write'));
    (evidence['engineClipConflict'] = <String, Object?>{
      'clip': engineAnimation.name,
      'diagnosticCodes': conflictCodes,
      'bindingCommitCount': bindingB.commitCount,
    });
    engineClip.pause();
    rootB.removeAnimationClip(engineClip);
    bindingB.resetToRest();
    bindingB.commitPose(poseB);
    expect(bindingB.isAttached, isTrue);
    recordLifecycle('engine_clip_conflict', <String, Object?>{
      'instance': 'B',
      'clip': engineAnimation.name,
      'diagnosticCodes': conflictCodes,
      'recoveredAfterStoppingClip': true,
    });
    bindingB.detach();
    expect(bindingB.isAttached, isFalse);
    recordLifecycle('detach', <String, Object?>{
      'instance': 'B',
      'isAttached': bindingB.isAttached,
    });

    // Final integrity of unchanged model data.
    checkPreservedModel(rootA, placementBefore, 'final');
    checkPreservedSkin();

    final commitLogJson = <String, Object?>{
      'A': <Object?>[for (final record in bindingA.commitLog) record.toJson()],
      'B': <Object?>[for (final record in bindingB.commitLog) record.toJson()],
    };
    (evidence['commitLogs'] = commitLogJson);
    (evidence['bindingLifecycle'] = <String, Object?>{
      'A': <String, Object?>{
        'commitCount': bindingA.commitCount,
        'presentedCommitCount': bindingA.presentedCommitCount,
        'hiddenWindowCount': bindingA.hiddenWindowCount,
        'unmountedWindowCount': bindingA.unmountedWindowCount,
        'conflictWindowCount': bindingA.conflictWindowCount,
        'restResetCount': bindingA.restResetCount,
        'rebindCount': bindingA.rebindCount,
        'isAttached': bindingA.isAttached,
      },
      'B': <String, Object?>{
        'commitCount': bindingB.commitCount,
        'presentedCommitCount': bindingB.presentedCommitCount,
        'hiddenWindowCount': bindingB.hiddenWindowCount,
        'unmountedWindowCount': bindingB.unmountedWindowCount,
        'conflictWindowCount': bindingB.conflictWindowCount,
        'restResetCount': bindingB.restResetCount,
        'rebindCount': bindingB.rebindCount,
        'isAttached': bindingB.isAttached,
      },
    });
    await tester.runAsync(() async {
      File(
        '$_artifactDir/landmark_report.json',
      ).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(evidence));
    });
    scene.dispose();
  });
}
