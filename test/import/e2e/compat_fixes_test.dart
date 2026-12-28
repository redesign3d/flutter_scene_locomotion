import 'dart:convert';
import 'dart:typed_data' show Float64List;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

import '../../../tool/fixtures/glb_writer.dart';
import 'support/e2e_support.dart';

void main() {
  test(
    'F1: arbitrary non-axis quaternion skeleton.json round-trips without fingerprint drift',
    () {
      // Values observed from a Blender/FBX normalized rest quaternion at the
      // unit-rounding boundary (norm^2 = 1.0000000000000004).
      const boundaryRotation = <double>[
        0.7071067811865476,
        8.59573316137024e-9,
        8.595734049548675e-9,
        0.7071067811865476,
      ];
      final definition = SkeletonDefinition.build(
        joints: const <SkeletonJointInput>[
          SkeletonJointInput(
            id: 'hips',
            name: 'Hips',
            path: 'Hips',
            restTranslation: <double>[0, 1, 0],
            restRotation: <double>[0, 0, 0, 1],
            restScale: <double>[1, 1, 1],
          ),
          SkeletonJointInput(
            id: 'leftFoot',
            name: 'LeftFoot',
            path: 'Hips/LeftFoot',
            parentId: 'hips',
            restTranslation: <double>[0, -0.5, 0],
            restRotation: boundaryRotation,
            restScale: <double>[1, 1, 1],
          ),
        ],
      );
      // Real JSON text round-trip (canonical sorted JSON like skeleton.json).
      final text = jsonEncode(definition.toJson());
      final first = SkeletonDefinition.fromJson(
        jsonDecode(text) as Map<String, Object?>,
      );
      expect(first.fingerprint, definition.fingerprint);
      expect(first.joints[1].restRotation, boundaryRotation);
      final second = SkeletonDefinition.fromJson(
        jsonDecode(jsonEncode(first.toJson())) as Map<String, Object?>,
      );
      expect(second.fingerprint, definition.fingerprint);
      expect(second.joints[1].restRotation, boundaryRotation);
      // The JSON text is stable across repeated round-trips.
      expect(jsonEncode(second.toJson()), text);
    },
  );

  test(
    'F2: FlutterSceneBinding accepts float32 node rest TRS for double-precision rest values',
    () async {
      // 0.15 / 0.09 are not exactly representable in float32; the scene node
      // reads back as 0.15000000596046448 (delta ~6e-9 from the skeleton's
      // 0.15), which must stay within the direct-binding rest tolerance.
      final builder = GlbBuilder();
      final glb = builder.build(<String, Object?>{
        'asset': <String, Object?>{'version': '2.0'},
        'scene': 0,
        'scenes': <Object?>[
          <String, Object?>{
            'nodes': <int>[0],
          },
        ],
        'nodes': <Object?>[
          <String, Object?>{
            'name': 'Hips',
            'translation': <double>[0, 0.15, 0],
            'children': <int>[1],
          },
          <String, Object?>{
            'name': 'Spine',
            'translation': <double>[0, 0.09, 0],
          },
        ],
      });
      final model = await Node.fromGlbBytes(glb);
      final hipsNode = model.children.firstWhere((node) => node.name == 'Hips');
      final float32HipsY = hipsNode.position.y;
      expect(float32HipsY, closeTo(0.15, 1e-4));
      expect(
        (float32HipsY - 0.15).abs(),
        greaterThan(1e-9),
        reason: 'fixture must exercise float32 rounding drift',
      );
      final definition = SkeletonDefinition.build(
        joints: const <SkeletonJointInput>[
          SkeletonJointInput(
            id: 'hips',
            name: 'Hips',
            path: 'Hips',
            restTranslation: <double>[0, 0.15, 0],
            restRotation: <double>[0, 0, 0, 1],
            restScale: <double>[1, 1, 1],
          ),
          SkeletonJointInput(
            id: 'spine',
            name: 'Spine',
            path: 'Hips/Spine',
            parentId: 'hips',
            restTranslation: <double>[0, 0.09, 0],
            restRotation: <double>[0, 0, 0, 1],
            restScale: <double>[1, 1, 1],
          ),
        ],
      );
      final binding = FlutterSceneBinding.bind(
        modelRoot: model,
        skeleton: definition,
      );
      expect(binding.modelRoot.children, isNotEmpty);
      final clip = MotionClip(
        id: 'nudge',
        skeletonFingerprint: definition.fingerprint,
        duration: 1.0,
        tracks: <MotionTrack>[
          MotionTrack(
            jointIndex: 1,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: Float64List.fromList(<double>[0, 1]),
            values: Float64List.fromList(<double>[0, 0.09, 0, 0, 0.19, 0]),
          ),
        ],
      );
      final pose = sampleClip(clip, definition, 0.5);
      binding.commitPose(pose);
      final spineNode = binding.nodeForJoint(1)!;
      expect(spineNode.position.y, closeTo(0.14, 1e-5));
      binding.resetToRest();
    },
  );
}
