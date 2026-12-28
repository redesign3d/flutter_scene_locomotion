import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/import/gltf_parser.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';

import 'support/format_support.dart';

final double _sin15 = math.sin(math.pi / 12);
final double _cos15 = math.cos(math.pi / 12);
final double _sin45 = math.sin(math.pi / 4);
final double _cos45 = math.cos(math.pi / 4);
final double _sin22_5 = math.sin(math.pi / 8);
final double _cos22_5 = math.cos(math.pi / 8);
final double _sin30 = math.sin(math.pi / 6);
final double _cos30 = math.cos(math.pi / 6);
final double _cos20 = math.cos(math.pi / 9);
final double _sin20 = math.sin(math.pi / 9);

Future<SourceAsset> _parseEquivalent(int variant) async {
  switch (variant) {
    case 0:
      return GltfImporter.parseBytes(
        fixtureBytes('equivalent_glb.glb'),
        options: const GltfImportOptions(sourceId: 'equiv'),
      );
    case 1:
      return GltfImporter.parseGltfJson(
        fixtureText('equivalent_external.gltf'),
        options: GltfImportOptions(
          sourceId: 'equiv',
          resolveExternal: (uri) async {
            expect(uri, 'equivalent_external.bin');
            return fixtureBytes('equivalent_external.bin');
          },
        ),
      );
    default:
      return GltfImporter.parseGltfJson(
        fixtureText('equivalent_data_uri.gltf'),
        options: const GltfImportOptions(sourceId: 'equiv'),
      );
  }
}

Map<String, Object?> _dataUriDocument() =>
    (jsonDecode(fixtureText('equivalent_data_uri.gltf')) as Map)
        .cast<String, Object?>();

Map<String, Object?> _walkAnimation(Map<String, Object?> document) =>
    ((document['animations'] as List<Object?>).first as Map)
        .cast<String, Object?>();

List<Object?> _walkChannels(Map<String, Object?> document) =>
    _walkAnimation(document)['channels'] as List<Object?>;

SourceTrack _track(
  SourceAsset asset,
  String takeId,
  String jointId,
  MotionChannel channel,
) {
  final take = asset.takes.firstWhere((entry) => entry.id == takeId);
  return take.tracks.firstWhere(
    (track) => track.jointId == jointId && track.channel == channel,
  );
}

String _describeDiagnostics(SceneLocomotionException error) => error.diagnostics
    .map((diagnostic) => '${diagnostic.code}:${diagnostic.message}')
    .join(' | ');

Future<SceneLocomotionException> _captureError(
  Future<Object?> future, {
  required String code,
}) async {
  try {
    await future;
  } on SceneLocomotionException catch (error) {
    expect(
      error.diagnostics.any((diagnostic) => diagnostic.code == code),
      isTrue,
      reason: 'expected $code, got ${_describeDiagnostics(error)}',
    );
    for (final diagnostic in error.diagnostics) {
      expect(diagnostic.severity, DiagnosticSeverity.error);
      expect(diagnostic.stage, 'import');
      expect(diagnostic.message, isNotEmpty);
    }
    return error;
  }
  fail('Expected SceneLocomotionException with $code');
}

void _expectTracksEqual(SourceTrack actual, SourceTrack expected) {
  expect(actual.jointId, expected.jointId);
  expect(actual.channel, expected.channel);
  expect(actual.interpolation, expected.interpolation);
  expect(actual.times, orderedEquals(expected.times));
  expect(actual.values, orderedEquals(expected.values));
  for (final value in actual.values) {
    expect(value.isFinite, isTrue);
  }
  for (final time in actual.times) {
    expect(time.isFinite, isTrue);
  }
}

void _expectEquivalentAssets(SourceAsset a, SourceAsset b, SourceAsset c) {
  for (final asset in <SourceAsset>[a, b, c]) {
    expect(asset.skeleton.joints.length, 3);
    expect(asset.takes.map((take) => take.id), <String>['Walk', 'CubicTurn']);
  }
  for (var i = 0; i < a.takes.length; i++) {
    final ta = a.takes[i];
    final tb = b.takes[i];
    final tc = c.takes[i];
    expect(ta.id, tb.id);
    expect(ta.id, tc.id);
    expect(ta.name, tb.name);
    expect(ta.name, tc.name);
    expect(ta.duration, tb.duration);
    expect(ta.duration, tc.duration);
    expect(ta.sourceFps, 0);
    expect(ta.frameCount, 0);
    expect(ta.tracks.length, tb.tracks.length);
    expect(ta.tracks.length, tc.tracks.length);
    for (var t = 0; t < ta.tracks.length; t++) {
      _expectTracksEqual(tb.tracks[t], ta.tracks[t]);
      _expectTracksEqual(tc.tracks[t], ta.tracks[t]);
    }
  }
  for (var i = 0; i < a.skeleton.joints.length; i++) {
    final ja = a.skeleton.joints[i];
    final jb = b.skeleton.joints[i];
    final jc = c.skeleton.joints[i];
    expect(ja.id, jb.id);
    expect(ja.id, jc.id);
    expect(ja.path, jb.path);
    expect(ja.path, jc.path);
    expect(ja.restTranslation, orderedEquals(jb.restTranslation));
    expect(ja.restTranslation, orderedEquals(jc.restTranslation));
    expect(ja.restRotation, orderedEquals(jb.restRotation));
    expect(ja.restRotation, orderedEquals(jc.restRotation));
    expect(ja.restScale, orderedEquals(jb.restScale));
    expect(ja.restScale, orderedEquals(jc.restScale));
  }
  expect(a.skeleton.skins.single.jointIds, b.skeleton.skins.single.jointIds);
  expect(a.skeleton.skins.single.jointIds, c.skeleton.skins.single.jointIds);
  expect(
    a.skeleton.skins.single.inverseBindMatrices.length,
    b.skeleton.skins.single.inverseBindMatrices.length,
  );
}

void main() {
  group('SL-011 glTF/GLB decode', () {
    test(
      'GLB, external glTF with scoped resolver and data URI decode identically',
      () async {
        final requestedUris = <String>[];
        final glb = await GltfImporter.parseBytes(
          fixtureBytes('equivalent_glb.glb'),
          options: const GltfImportOptions(sourceId: 'equiv'),
        );
        final external = await GltfImporter.parseGltfJson(
          fixtureText('equivalent_external.gltf'),
          options: GltfImportOptions(
            sourceId: 'equiv',
            resolveExternal: (uri) async {
              requestedUris.add(uri);
              return fixtureBytes('equivalent_external.bin');
            },
          ),
        );
        final dataUri = await GltfImporter.parseGltfJson(
          fixtureText('equivalent_data_uri.gltf'),
          options: const GltfImportOptions(sourceId: 'equiv'),
        );
        expect(requestedUris, <String>['equivalent_external.bin']);
        expect(glb.format, SourceFormat.glb);
        expect(external.format, SourceFormat.gltf);
        expect(dataUri.format, SourceFormat.gltf);

        for (final asset in <SourceAsset>[glb, external, dataUri]) {
          expect(asset.basis.rightAxis, '+X');
          expect(asset.basis.upAxis, '+Y');
          expect(asset.basis.forwardAxis, '-Z');
          expect(asset.basis.rightHanded, isTrue);
          expect(asset.basis.unitScaleMetres, 1.0);
          expect(asset.basis.facingOffsetRadians, closeTo(math.pi, 1e-12));
          expect(() => asset.basis.validate(), returnsNormally);

          // Parent-first canonical skeleton order with TRS + matrix node.
          expect(asset.skeleton.joints.map((joint) => joint.id), <String>[
            'node_0',
            'node_1',
            'node_2',
          ]);
          expect(asset.skeleton.joints.map((joint) => joint.name), <String>[
            'Root',
            'Hips',
            'Spine',
          ]);
          expect(asset.skeleton.joints.map((joint) => joint.path), <String>[
            'Root',
            'Root/Hips',
            'Root/Hips/Spine',
          ]);
          expect(
            asset.skeleton.joints.map((joint) => joint.parentId),
            <String?>[null, 'node_0', 'node_1'],
          );
          expect(
            asset.skeleton.joints.map((joint) => joint.isSkinJoint),
            <bool>[false, true, true],
          );
          expect(
            asset.skeleton.joints.map((joint) => joint.tags),
            <List<String>>[
              <String>['gltf'],
              <String>['gltf'],
              <String>['gltf'],
            ],
          );
          expect(
            asset.skeleton.joints.map(
              (joint) => joint.metadata['gltfNodeIndex'],
            ),
            <int>[0, 1, 2],
          );

          final root = asset.skeleton.joints[0];
          final hips = asset.skeleton.joints[1];
          final spine = asset.skeleton.joints[2];
          expect(root.restTranslation, orderedEquals(<double>[0, 0, 0]));
          expect(root.restRotation, orderedEquals(<double>[0, 0, 0, 1]));
          expect(root.restScale, orderedEquals(<double>[1, 1, 1]));
          expect(hips.restTranslation, orderedEquals(<double>[0, 1, 0]));
          // Authored negative-sign quaternion is normalized but sign-preserving.
          expectCloseList(
            hips.restRotation,
            <double>[0, -_sin15, 0, -_cos15],
            1e-12,
            reason: 'hips negative-sign rotation',
          );
          expect(hips.restRotation[1], lessThan(0));
          expect(hips.restRotation[3], lessThan(0));
          // Spine node was authored as a column-major matrix (Rz 20°, t=(0,.5,0)).
          expect(spine.restTranslation, orderedEquals(<double>[0, 0.5, 0]));
          expect(spine.restScale, orderedEquals(<double>[1, 1, 1]));
          expectCloseList(
            quatRotateVector(spine.restRotation, <double>[1, 0, 0]),
            <double>[_cos20, _sin20, 0],
            1e-12,
            reason: 'spine matrix rotation',
          );
          expect(
            quatAngle(spine.restRotation, <double>[
              0,
              0,
              math.sin(math.pi / 18),
              math.cos(math.pi / 18),
            ]),
            closeTo(0, 1e-12),
          );

          // Skin palette preserves authored order [Spine, Hips].
          expect(asset.skeleton.skins.length, 1);
          final skin = asset.skeleton.skins.single;
          expect(skin.name, 'CharacterSkin');
          expect(skin.jointIds, <String>['node_2', 'node_1']);
          expect(skin.inverseBindMatrices.length, 2);
          expect(
            skin.inverseBindMatrices[0],
            orderedEquals(<double>[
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
            ]),
          );
          expectCloseList(
            skin.inverseBindMatrices[1],
            <double>[1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, -1, 0, 1],
            1e-7,
            reason: 'Hips IBM',
          );

          final walk = asset.takes[0];
          final cubic = asset.takes[1];
          expect(walk.name, 'Walk');
          expect(walk.duration, 0.5);
          expect(walk.sourceFps, 0);
          expect(walk.frameCount, 0);
          expect(walk.metadata['sourceFps'], 0);
          expect(walk.metadata['frameCount'], 0);
          expect(walk.events, isEmpty);
          expect(walk.sourceSkeleton, isNull);
          expect(walk.tracks.length, 5);
          expect(walk.metadata['channelCount'], 6);
          expect(walk.metadata['trackCount'], 5);

          expect(cubic.name, 'CubicTurn');
          expect(cubic.duration, 1.0);
          expect(cubic.tracks.length, 2);
          expect(cubic.metadata['nonSkeletalChannels'], isEmpty);
        }

        _expectEquivalentAssets(glb, external, dataUri);

        // Walk: shared sampler (Hips + Spine translation), independent arrays
        // for STEP rotation/scale, byteStride + accessor byteOffset, sparse
        // rotation override.
        final hipsTranslation = _track(
          glb,
          'Walk',
          'node_1',
          MotionChannel.translation,
        );
        final spineTranslation = _track(
          glb,
          'Walk',
          'node_2',
          MotionChannel.translation,
        );
        expect(hipsTranslation.interpolation, MotionInterpolation.linear);
        expect(hipsTranslation.metadata['samplerIndex'], 0);
        expect(spineTranslation.metadata['samplerIndex'], 0);
        expect(hipsTranslation.metadata['channelIndex'], 0);
        expect(spineTranslation.metadata['channelIndex'], 1);
        expect(hipsTranslation.times, orderedEquals(<double>[0, 0.25, 0.5]));
        expect(spineTranslation.times, orderedEquals(hipsTranslation.times));
        expect(spineTranslation.values, orderedEquals(hipsTranslation.values));
        expectCloseList(
          hipsTranslation.values,
          <double>[0, 1, 0, 0.1, 1.05, 0.2, 0.2, 1.0, -0.1],
          1e-6,
          reason: 'Walk Hips translation (stride 16, offset 4)',
        );

        final hipsRotation = _track(
          glb,
          'Walk',
          'node_1',
          MotionChannel.rotation,
        );
        expect(hipsRotation.times, orderedEquals(<double>[0, 0.25, 0.5]));
        expectCloseList(
          hipsRotation.values,
          <double>[0, 0, 0, 1, 0, 0, _sin45, _cos45, 0, 0, 0, 1],
          1e-6,
          reason: 'Walk Hips sparse rotation override',
        );

        final spineRotation = _track(
          glb,
          'Walk',
          'node_2',
          MotionChannel.rotation,
        );
        expect(spineRotation.interpolation, MotionInterpolation.step);
        expect(spineRotation.times, orderedEquals(<double>[0, 0.5]));
        expectCloseList(
          spineRotation.values,
          <double>[0, 0, 0, 1, _sin45, 0, 0, _cos45],
          1e-6,
          reason: 'Walk Spine STEP rotation',
        );

        final hipsScale = _track(glb, 'Walk', 'node_1', MotionChannel.scale);
        expect(hipsScale.interpolation, MotionInterpolation.step);
        expect(hipsScale.times, orderedEquals(<double>[0, 0.5]));
        expectCloseList(
          hipsScale.values,
          <double>[1, 1, 1, 1.5, 1, 1],
          1e-7,
          reason: 'Walk Hips STEP scale',
        );

        // CubicTurn: CUBICSPLINE values preserve [in, value, out] layout.
        final cubicTranslation = _track(
          glb,
          'CubicTurn',
          'node_1',
          MotionChannel.translation,
        );
        expect(cubicTranslation.interpolation, MotionInterpolation.cubicSpline);
        expect(cubicTranslation.times, orderedEquals(<double>[0, 0.5, 1.0]));
        expect(cubicTranslation.values.length, 27);
        expectCloseList(
          cubicTranslation.values.sublist(0, 9),
          <double>[0, 0, 0, 0, 1, 0, 0.2, 0, 0],
          1e-6,
          reason: 'cubic key 0 in/value/out',
        );
        expectCloseList(
          cubicTranslation.values.sublist(9, 18),
          <double>[0.1, 0.3, 0, 0.5, 1.25, 0.4, -0.1, 0.2, 0.3],
          1e-6,
          reason: 'cubic key 1',
        );
        expectCloseList(
          cubicTranslation.values.sublist(18, 27),
          <double>[0.2, 0, 0, 1, 1, 0, 0, 0, 0],
          1e-6,
          reason: 'cubic key 2',
        );

        final cubicRotation = _track(
          glb,
          'CubicTurn',
          'node_2',
          MotionChannel.rotation,
        );
        expect(cubicRotation.interpolation, MotionInterpolation.cubicSpline);
        expect(
          cubicRotation.times,
          orderedEquals(<double>[0, 0.25, 0.75, 1.0]),
        );
        expect(
          cubicRotation.times,
          isNot(equals(cubicTranslation.times)),
          reason: 'independent time arrays',
        );
        expect(cubicRotation.values.length, 48);
        expectCloseList(
          cubicRotation.values.sublist(4, 8),
          <double>[0, 0, 0, 1],
          1e-6,
          reason: 'cubic rotation key 0 value normalized',
        );
        // Tangents are preserved verbatim, not normalized.
        expectCloseList(
          cubicRotation.values.sublist(12, 16),
          <double>[0, 0, 0.2, 0],
          1e-6,
          reason: 'cubic rotation key 1 in-tangent',
        );
        expectCloseList(
          cubicRotation.values.sublist(16, 20),
          <double>[0, 0, _sin22_5, _cos22_5],
          1e-6,
          reason: 'cubic rotation key 1 value',
        );
        expectCloseList(
          cubicRotation.values.sublist(20, 24),
          <double>[0, 0.1, 0, 0],
          1e-6,
          reason: 'cubic rotation key 1 out-tangent',
        );

        // Non-skeletal channels reported by name, never silently dropped.
        for (final asset in <SourceAsset>[glb, external, dataUri]) {
          final reported =
              asset.metadata['nonSkeletalChannels'] as List<Object?>;
          expect(reported.length, 1);
          final channel = reported.single as Map<String, Object?>;
          expect(channel['animation'], 'Walk');
          expect(channel['animationIndex'], 0);
          expect(channel['node'], 4);
          expect(channel['nodeName'], 'CameraRig');
          expect(channel['path'], 'translation');
          expect(channel['reason'], 'non_skeletal_node');
          expect(
            (asset.takes
                        .firstWhere((take) => take.id == 'Walk')
                        .metadata['nonSkeletalChannels']
                    as List<Object?>)
                .length,
            1,
          );
          expect(
            asset.takes
                .expand((take) => take.tracks)
                .where((track) => track.jointId == 'node_4'),
            isEmpty,
          );
        }

        // Track data is immutable.
        expect(() => (hipsTranslation.times).add(9), throwsUnsupportedError);
        expect(() => (hipsTranslation.values).add(9), throwsUnsupportedError);
      },
    );

    test(
      'cubic and linear/step evaluations match independent oracle and runtime sampler',
      () async {
        final assets = <SourceAsset>[
          await _parseEquivalent(0),
          await _parseEquivalent(1),
          await _parseEquivalent(2),
        ];
        final probeTimes = <double>[
          0,
          0.125,
          0.25,
          0.375,
          0.5,
          0.625,
          0.75,
          0.875,
          1.0,
        ];
        // Independent expected cubic translation for the fixture keys.
        List<double> expectedCubicTranslation(double t) {
          const values = <List<double>>[
            <double>[0, 1, 0],
            <double>[0.5, 1.25, 0.4],
            <double>[1, 1, 0],
          ];
          const tangentsIn = <List<double>>[
            <double>[0, 0, 0],
            <double>[0.1, 0.3, 0],
            <double>[0.2, 0, 0],
          ];
          const tangentsOut = <List<double>>[
            <double>[0.2, 0, 0],
            <double>[-0.1, 0.2, 0.3],
            <double>[0, 0, 0],
          ];
          const times = <double>[0, 0.5, 1.0];
          if (t >= 1.0) return values[2];
          final i = t < 0.5 ? 0 : 1;
          final dt = times[i + 1] - times[i];
          final u = (t - times[i]) / dt;
          final u2 = u * u;
          final u3 = u2 * u;
          final h00 = 2 * u3 - 3 * u2 + 1;
          final h10 = u3 - 2 * u2 + u;
          final h01 = -2 * u3 + 3 * u2;
          final h11 = u3 - u2;
          return <double>[
            for (var c = 0; c < 3; c++)
              h00 * values[i][c] +
                  h10 * dt * tangentsOut[i][c] +
                  h01 * values[i + 1][c] +
                  h11 * dt * tangentsIn[i + 1][c],
          ];
        }

        // Independent expected cubic rotation (component Hermite + normalize).
        List<double> expectedCubicRotation(double t) {
          final values = <List<double>>[
            quatNormalize(<double>[0, 0, 0, 1]),
            quatNormalize(<double>[0, 0, _sin22_5, _cos22_5]),
            quatNormalize(<double>[0, _sin30, 0, _cos30]),
            quatNormalize(<double>[0, 0, _sin45, _cos45]),
          ];
          const tangentsIn = <List<double>>[
            <double>[0, 0, 0, 0],
            <double>[0, 0, 0.2, 0],
            <double>[0.2, 0, 0, 0],
            <double>[0, 0, 0, 0],
          ];
          const tangentsOut = <List<double>>[
            <double>[0, 0, 0.1, 0],
            <double>[0, 0.1, 0, 0],
            <double>[0, 0, 0.05, 0],
            <double>[0, 0, 0, 0],
          ];
          const times = <double>[0, 0.25, 0.75, 1.0];
          if (t >= 1.0) return values[3];
          var i = 0;
          while (i < 2 && t >= times[i + 1]) {
            i++;
          }
          final dt = times[i + 1] - times[i];
          final u = (t - times[i]) / dt;
          final u2 = u * u;
          final u3 = u2 * u;
          final h00 = 2 * u3 - 3 * u2 + 1;
          final h10 = u3 - 2 * u2 + u;
          final h01 = -2 * u3 + 3 * u2;
          final h11 = u3 - u2;
          return quatNormalize(<double>[
            for (var c = 0; c < 4; c++)
              h00 * values[i][c] +
                  h10 * dt * tangentsOut[i][c] +
                  h01 * values[i + 1][c] +
                  h11 * dt * tangentsIn[i + 1][c],
          ]);
        }

        for (final asset in assets) {
          final translation = _track(
            asset,
            'CubicTurn',
            'node_1',
            MotionChannel.translation,
          );
          final rotation = _track(
            asset,
            'CubicTurn',
            'node_2',
            MotionChannel.rotation,
          );
          final definition = skeletonDefinitionFromSource(asset.skeleton);
          final clip = buildMotionClip(
            asset.takes.firstWhere((take) => take.id == 'CubicTurn'),
            asset.skeleton,
            definition,
          );
          final hipsIndex = definition.indexOfId('node_1')!;
          final spineIndex = definition.indexOfId('node_2')!;

          for (final time in probeTimes) {
            final expectedT = expectedCubicTranslation(time);
            final expectedR = expectedCubicRotation(time);
            final oracleT = evaluateSourceTrack(translation, time);
            final oracleR = evaluateSourceTrack(rotation, time);
            expectCloseList(oracleT, expectedT, 1e-5, reason: 'cubic t=$time');
            expect(
              quatAngle(oracleR, expectedR),
              lessThan(1e-5),
              reason: 'cubic rotation oracle at $time',
            );

            // Trace SourceAsset -> MotionClip -> production ClipSampler.
            final pose = sampleProductionClip(clip, definition, time);
            final sampleT = <double>[
              pose.translations[hipsIndex * 3],
              pose.translations[hipsIndex * 3 + 1],
              pose.translations[hipsIndex * 3 + 2],
            ];
            final sampleR = <double>[
              pose.rotations[spineIndex * 4],
              pose.rotations[spineIndex * 4 + 1],
              pose.rotations[spineIndex * 4 + 2],
              pose.rotations[spineIndex * 4 + 3],
            ];
            expectCloseList(
              sampleT,
              expectedT,
              1e-5,
              reason: 'sampler cubic translation t=$time',
            );
            expect(
              quatAngle(sampleR, expectedR),
              lessThan(1e-5),
              reason: 'sampler cubic rotation t=$time',
            );
          }
        }

        // Walk: linear translation + slerped sparse rotation and STEP hold.
        final top = assets.first;
        final definition = skeletonDefinitionFromSource(top.skeleton);
        final walkClip = buildMotionClip(
          top.takes[0],
          top.skeleton,
          definition,
        );
        final hipsIndex = definition.indexOfId('node_1')!;
        final spineIndex = definition.indexOfId('node_2')!;
        final pose = sampleProductionClip(walkClip, definition, 0.125);
        expectCloseList(
          <double>[
            pose.translations[hipsIndex * 3],
            pose.translations[hipsIndex * 3 + 1],
            pose.translations[hipsIndex * 3 + 2],
          ],
          <double>[0.05, 1.025, 0.1],
          1e-5,
          reason: 'Walk linear translation at 0.125',
        );
        final expectedHalf = quatSlerp(quatIdentity(), <double>[
          0,
          0,
          _sin45,
          _cos45,
        ], 0.5);
        expect(
          quatAngle(<double>[
            pose.rotations[hipsIndex * 4],
            pose.rotations[hipsIndex * 4 + 1],
            pose.rotations[hipsIndex * 4 + 2],
            pose.rotations[hipsIndex * 4 + 3],
          ], expectedHalf),
          lessThan(1e-5),
        );
        // STEP rotation holds identity before the second key.
        expect(
          quatAngle(<double>[
            pose.rotations[spineIndex * 4],
            pose.rotations[spineIndex * 4 + 1],
            pose.rotations[spineIndex * 4 + 2],
            pose.rotations[spineIndex * 4 + 3],
          ], quatIdentity()),
          lessThan(1e-6),
        );
        // At the exact STEP key the second value applies.
        final poseAtKey = sampleProductionClip(walkClip, definition, 0.5);
        expect(
          quatAngle(
            <double>[
              poseAtKey.rotations[spineIndex * 4],
              poseAtKey.rotations[spineIndex * 4 + 1],
              poseAtKey.rotations[spineIndex * 4 + 2],
              poseAtKey.rotations[spineIndex * 4 + 3],
            ],
            <double>[_sin45, 0, 0, _cos45],
          ),
          lessThan(1e-6),
        );
        expectCloseList(
          <double>[
            poseAtKey.scales[hipsIndex * 3],
            poseAtKey.scales[hipsIndex * 3 + 1],
            poseAtKey.scales[hipsIndex * 3 + 2],
          ],
          <double>[1.5, 1, 1],
          1e-6,
        );
      },
    );

    test(
      'skinned GLB bytes are preserved; external/data URI glTF bundle deterministically',
      () async {
        final glbBytes = fixtureBytes('equivalent_glb.glb');
        final glb = await GltfImporter.parseBytes(
          glbBytes,
          options: const GltfImportOptions(sourceId: 'character'),
        );
        expect(glb.characterGlbBytes, isNotNull);
        expect(glb.characterGlbBytes, orderedEquals(glbBytes));
        expect(glb.characterGlbName, 'character.glb');
        expect(glb.metadata['characterGlbSource'], 'preserved_glb');

        final noBytes = await GltfImporter.parseBytes(
          glbBytes,
          options: const GltfImportOptions(
            sourceId: 'character',
            includeCharacterBytes: false,
          ),
        );
        expect(noBytes.characterGlbBytes, isNull);
        expect(noBytes.characterGlbName, isNull);
        expect(
          noBytes.metadata['characterGlbReason'],
          'includeCharacterBytes_false',
        );

        final external = await GltfImporter.parseGltfJson(
          fixtureText('equivalent_external.gltf'),
          options: GltfImportOptions(
            sourceId: 'character',
            resolveExternal: (uri) async =>
                fixtureBytes('equivalent_external.bin'),
          ),
        );
        final dataUri = await GltfImporter.parseGltfJson(
          fixtureText('equivalent_data_uri.gltf'),
          options: const GltfImportOptions(sourceId: 'character'),
        );
        expect(external.characterGlbBytes, isNotNull);
        expect(external.characterGlbName, 'character.glb');
        expect(external.metadata['characterGlbSource'], 'bundled_external');
        expect(dataUri.characterGlbBytes, isNotNull);
        expect(dataUri.metadata['characterGlbSource'], 'bundled_external');
        expect(
          external.characterGlbBytes,
          orderedEquals(dataUri.characterGlbBytes!),
        );
        // Bundled GLB bytes are valid GLB and re-import to equivalent data.
        final reparsed = await GltfImporter.parseBytes(
          external.characterGlbBytes!,
          options: const GltfImportOptions(sourceId: 'character'),
        );
        expect(reparsed.format, SourceFormat.glb);
        expect(
          reparsed.characterGlbBytes,
          orderedEquals(external.characterGlbBytes!),
        );
        expect(
          reparsed.skeleton.joints.map((joint) => joint.path),
          external.skeleton.joints.map((joint) => joint.path),
        );
        expect(reparsed.takes.map((take) => take.id), <String>[
          'Walk',
          'CubicTurn',
        ]);
        _expectTracksEqual(
          reparsed.takes[0].tracks[0],
          external.takes[0].tracks[0],
        );
        _expectTracksEqual(
          reparsed.takes[1].tracks[1],
          external.takes[1].tracks[1],
        );

        // parseBytes accepts a JSON glTF document with a scoped resolver too.
        final jsonBytes = await GltfImporter.parseBytes(
          Uint8List.fromList(
            utf8.encode(fixtureText('equivalent_external.gltf')),
          ),
          options: GltfImportOptions(
            sourceId: 'character',
            resolveExternal: (uri) async =>
                fixtureBytes('equivalent_external.bin'),
          ),
        );
        expect(jsonBytes.format, SourceFormat.gltf);
        expect(jsonBytes.takes.map((take) => take.id), <String>[
          'Walk',
          'CubicTurn',
        ]);
      },
    );

    test('take selection and explicit basis override are scoped', () async {
      final onlyCubic = await GltfImporter.parseBytes(
        fixtureBytes('equivalent_glb.glb'),
        options: const GltfImportOptions(
          sourceId: 'equiv',
          takeNames: <String>['CubicTurn'],
        ),
      );
      expect(onlyCubic.takes.map((take) => take.id), <String>['CubicTurn']);
      expect(onlyCubic.metadata['takeCount'], 1);
      expect(onlyCubic.metadata['nonSkeletalChannels'], isEmpty);
      expect(onlyCubic.takes.single.metadata['nonSkeletalChannels'], isEmpty);

      final onlyWalk = await GltfImporter.parseBytes(
        fixtureBytes('equivalent_glb.glb'),
        options: const GltfImportOptions(
          sourceId: 'equiv',
          takeNames: <String>['Walk'],
        ),
      );
      expect(onlyWalk.takes.map((take) => take.id), <String>['Walk']);
      expect(
        (onlyWalk.metadata['nonSkeletalChannels'] as List<Object?>).length,
        1,
      );

      final both = await GltfImporter.parseBytes(
        fixtureBytes('equivalent_glb.glb'),
        options: const GltfImportOptions(
          sourceId: 'equiv',
          takeNames: <String>['CubicTurn', 'Walk'],
        ),
      );
      expect(both.takes.map((take) => take.id), <String>['CubicTurn', 'Walk']);

      final customBasis = const SourceBasis(
        rightAxis: '+X',
        upAxis: '+Z',
        forwardAxis: '+Y',
        rightHanded: true,
        unitScaleMetres: 0.01,
        facingOffsetRadians: 0.5,
      );
      final custom = await GltfImporter.parseBytes(
        fixtureBytes('equivalent_glb.glb'),
        options: GltfImportOptions(sourceId: 'equiv', basis: customBasis),
      );
      expect(custom.basis.rightAxis, '+X');
      expect(custom.basis.upAxis, '+Z');
      expect(custom.basis.forwardAxis, '+Y');
      expect(custom.basis.unitScaleMetres, 0.01);
      expect(custom.basis.facingOffsetRadians, 0.5);
      expect(
        custom.skeleton.joints[1].restTranslation,
        orderedEquals(<double>[0, 1, 0]),
        reason: 'source values stay in source units/basis',
      );
    });

    test(
      'character bytes report no_mesh/no_skin reasons and external image URIs',
      () async {
        final noMesh = _dataUriDocument()..remove('meshes');
        final noMeshAsset = await GltfImporter.parseGltfJson(
          jsonEncode(noMesh),
          options: const GltfImportOptions(sourceId: 'no_mesh'),
        );
        expect(noMeshAsset.characterGlbBytes, isNull);
        expect(noMeshAsset.characterGlbName, isNull);
        expect(noMeshAsset.metadata['characterGlbSource'], 'none');
        expect(noMeshAsset.metadata['characterGlbReason'], 'no_mesh');
        expect(noMeshAsset.takes.map((take) => take.id), <String>[
          'Walk',
          'CubicTurn',
        ]);

        final noSkin = _dataUriDocument()..remove('skins');
        final noSkinAsset = await GltfImporter.parseGltfJson(
          jsonEncode(noSkin),
          options: const GltfImportOptions(sourceId: 'no_skin'),
        );
        expect(noSkinAsset.characterGlbBytes, isNull);
        expect(noSkinAsset.characterGlbName, isNull);
        expect(noSkinAsset.metadata['characterGlbSource'], 'none');
        expect(noSkinAsset.metadata['characterGlbReason'], 'no_skin');
        expect(noSkinAsset.skeleton.skins, isEmpty);

        final withImages = _dataUriDocument();
        withImages['images'] = <Object?>[
          <String, Object?>{'name': 'BodyTexture', 'uri': 'textures/body.png'},
          <String, Object?>{
            'name': 'InlineTexture',
            'uri': 'data:image/png;base64,AAAA',
          },
          <String, Object?>{'name': 'EmbeddedTexture', 'bufferView': 0},
        ];
        final bundled = await GltfImporter.parseGltfJson(
          jsonEncode(withImages),
          options: const GltfImportOptions(sourceId: 'character'),
        );
        expect(bundled.characterGlbBytes, isNotNull);
        expect(bundled.metadata['characterGlbSource'], 'bundled_external');
        expect(bundled.metadata['characterGlbExternalUris'], <String>[
          'textures/body.png',
        ]);
        final reparsed = await GltfImporter.parseBytes(
          bundled.characterGlbBytes!,
          options: const GltfImportOptions(sourceId: 'reparsed'),
        );
        expect(reparsed.takes.map((take) => take.id), <String>[
          'Walk',
          'CubicTurn',
        ]);
        expect(
          reparsed.characterGlbBytes,
          orderedEquals(bundled.characterGlbBytes!),
        );
        expect(reparsed.metadata['characterGlbSource'], 'preserved_glb');
      },
    );

    test(
      'morph weights, missing target nodes and unsupported paths are reported',
      () async {
        final document = _dataUriDocument();
        final channels = _walkChannels(document);
        final cameraTarget =
            (channels[5] as Map<String, Object?>)['target']
                as Map<String, Object?>;
        cameraTarget['path'] = 'custom';
        channels.add(<String, Object?>{
          'sampler': 0,
          'target': <String, Object?>{'node': 1, 'path': 'weights'},
        });
        channels.add(<String, Object?>{
          'sampler': 0,
          'target': <String, Object?>{'path': 'translation'},
        });
        final asset = await GltfImporter.parseGltfJson(
          jsonEncode(document),
          options: const GltfImportOptions(sourceId: 'variants'),
        );
        final walk = asset.takes.firstWhere((take) => take.id == 'Walk');
        expect(walk.tracks.length, 5);
        final reports = (asset.metadata['nonSkeletalChannels'] as List<Object?>)
            .map((entry) => (entry as Map).cast<String, Object?>())
            .toList();
        expect(reports.length, 3);
        final byReason = <String, Map<String, Object?>>{
          for (final report in reports) report['reason'] as String: report,
        };
        expect(byReason['morph_weights'], isNotNull);
        expect(byReason['morph_weights']!['animation'], 'Walk');
        expect(byReason['morph_weights']!['channelIndex'], 6);
        expect(byReason['morph_weights']!['node'], 1);
        expect(byReason['morph_weights']!['nodeName'], 'Hips');
        expect(byReason['morph_weights']!['path'], 'weights');
        expect(byReason['no_target_node'], isNotNull);
        expect(byReason['no_target_node']!['channelIndex'], 7);
        expect(byReason['no_target_node']!['node'], isNull);
        expect(byReason['no_target_node']!['nodeName'], '<none>');
        expect(byReason['no_target_node']!['path'], 'translation');
        expect(byReason['unsupported_path'], isNotNull);
        expect(byReason['unsupported_path']!['channelIndex'], 5);
        expect(byReason['unsupported_path']!['node'], 4);
        expect(byReason['unsupported_path']!['nodeName'], 'CameraRig');
        expect(byReason['unsupported_path']!['path'], 'custom');
        expect(
          (walk.metadata['nonSkeletalChannels'] as List<Object?>).length,
          3,
        );
        expect(
          walk.tracks
              .where(
                (track) =>
                    track.jointId == 'node_4' || track.jointId == 'node_1',
              )
              .length,
          3,
          reason:
              'Hips keeps translation/rotation/scale; CameraRig has no track',
        );
        expect(
          walk.tracks.where((track) => track.jointId == 'node_4'),
          isEmpty,
        );
      },
    );

    test(
      'duplicate animation names disambiguate ids and reject ambiguous selection',
      () async {
        final document = _dataUriDocument();
        final animations = document['animations'] as List<Object?>;
        (animations[1] as Map<String, Object?>)['name'] = 'Walk';
        final all = await GltfImporter.parseGltfJson(
          jsonEncode(document),
          options: const GltfImportOptions(sourceId: 'duplicate'),
        );
        expect(all.takes.map((take) => take.id), <String>['Walk', 'Walk#1']);
        expect(all.takes.map((take) => take.name), <String>['Walk', 'Walk']);
        expect(all.metadata['takeCount'], 2);

        final selected = await GltfImporter.parseGltfJson(
          jsonEncode(document),
          options: const GltfImportOptions(
            sourceId: 'duplicate',
            takeNames: <String>['Walk#1'],
          ),
        );
        expect(selected.takes.single.id, 'Walk#1');
        expect(selected.takes.single.name, 'Walk');
        expect(selected.takes.single.duration, 1.0);

        final ambiguous = await _captureError(
          GltfImporter.parseGltfJson(
            jsonEncode(document),
            options: const GltfImportOptions(
              sourceId: 'duplicate',
              takeNames: <String>['Walk'],
            ),
          ),
          code: 'gltf.ambiguous_take',
        );
        expect(ambiguous.diagnostics.single.fieldPath, 'takeNames[0]');
        expect(ambiguous.diagnostics.single.message, contains('2 animations'));
        expect(
          ambiguous.diagnostics.single.message,
          contains('unique take id'),
        );
      },
    );
  });

  group('SL-011 glTF/GLB failure matrix', () {
    Future<SceneLocomotionException> parseGlbError(
      String name, {
      required String code,
      GltfImportOptions options = const GltfImportOptions(sourceId: 'bad'),
    }) {
      return _captureError(
        GltfImporter.parseBytes(fixtureBytes(name), options: options),
        code: code,
      );
    }

    test(
      'malformed buffer and truncated containers produce exact codes',
      () async {
        final malformed = await parseGlbError(
          'malformed_buffer.glb',
          code: 'gltf.malformed_buffer',
        );
        final malformedDiagnostic = malformed.diagnostics.first;
        expect(malformedDiagnostic.fieldPath, 'buffers[0].byteLength');
        expect(malformedDiagnostic.message, contains('declares'));
        expect(malformedDiagnostic.resourceId, 'bad');

        final magic = await _captureError(
          GltfImporter.parseBytes(
            Uint8List.fromList(<int>[0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
            options: const GltfImportOptions(sourceId: 'bad'),
          ),
          code: 'gltf.invalid_magic',
        );
        expect(magic.diagnostics.single.fieldPath, 'glb.magic');
        await _captureError(
          GltfImporter.parseBytes(
            Uint8List.fromList(<int>[1, 2, 3]),
            options: const GltfImportOptions(sourceId: 'bad'),
          ),
          code: 'gltf.malformed_glb',
        );
        final glbBytes = fixtureBytes('equivalent_glb.glb');
        final truncated = Uint8List.sublistView(
          glbBytes,
          0,
          glbBytes.length - 24,
        );
        await _captureError(
          GltfImporter.parseBytes(
            truncated,
            options: const GltfImportOptions(sourceId: 'bad'),
          ),
          code: 'gltf.truncated_glb',
        );
        await _captureError(
          GltfImporter.parseGltfJson(
            '{not json',
            options: const GltfImportOptions(sourceId: 'bad'),
          ),
          code: 'gltf.invalid_json',
        );
      },
    );

    test('unknown required extensions are reported by name', () async {
      final error = await parseGlbError(
        'unknown_required_extension.glb',
        code: 'gltf.unsupported_extension',
      );
      expect(error.diagnostics.length, 2);
      expect(error.diagnostics[0].fieldPath, 'extensionsRequired[0]');
      expect(error.diagnostics[1].fieldPath, 'extensionsRequired[1]');
      expect(error.diagnostics[0].message, contains('KHR_animation_pointer'));
      expect(error.diagnostics[1].message, contains('EXT_test_required'));
      expect(error.message, contains('KHR_animation_pointer'));
      expect(error.message, contains('EXT_test_required'));
    });

    test(
      'broken hierarchy, short frames and mixed sample counts are detected',
      () async {
        final broken = await parseGlbError(
          'broken_hierarchy.glb',
          code: 'gltf.broken_hierarchy',
        );
        expect(broken.diagnostics.single.nodeId, 'node_2');
        expect(broken.diagnostics.single.fieldPath, 'nodes[2].children[0]');
        expect(broken.diagnostics.single.message, contains('itself'));

        final shortFrames = await parseGlbError(
          'short_frames.glb',
          code: 'gltf.short_frame',
        );
        expect(
          shortFrames.diagnostics.single.fieldPath,
          'animations[0].samplers[0].output',
        );
        expect(shortFrames.diagnostics.single.message, contains('2 frames'));
        expect(shortFrames.diagnostics.single.message, contains('expected 3'));

        final mixed = await parseGlbError(
          'mixed_sample_counts.glb',
          code: 'gltf.mixed_sample_counts',
        );
        expect(
          mixed.diagnostics.single.fieldPath,
          'animations[0].samplers[0].output',
        );
        expect(
          mixed.diagnostics.single.message,
          contains('expected 2 for 2 keys'),
        );

        final interpolation = await parseGlbError(
          'unsupported_interpolation.glb',
          code: 'gltf.unsupported_interpolation',
        );
        expect(
          interpolation.diagnostics.single.fieldPath,
          'animations[0].samplers[0].interpolation',
        );
        expect(interpolation.diagnostics.single.message, contains('BEZIER'));
      },
    );

    test(
      'nonexistent take, external resolver and selection diagnostics',
      () async {
        final missingTake = await _captureError(
          GltfImporter.parseBytes(
            fixtureBytes('equivalent_glb.glb'),
            options: const GltfImportOptions(
              sourceId: 'bad',
              takeNames: <String>['MissingTake'],
            ),
          ),
          code: 'gltf.nonexistent_take',
        );
        expect(missingTake.diagnostics.single.fieldPath, 'takeNames[0]');
        expect(missingTake.diagnostics.single.message, contains('MissingTake'));
        expect(
          missingTake.diagnostics.single.message,
          contains('Walk, CubicTurn'),
        );

        final duplicateSelection = await _captureError(
          GltfImporter.parseBytes(
            fixtureBytes('equivalent_glb.glb'),
            options: const GltfImportOptions(
              sourceId: 'bad',
              takeNames: <String>['Walk', 'Walk'],
            ),
          ),
          code: 'gltf.duplicate_take_selection',
        );
        expect(duplicateSelection.diagnostics.single.fieldPath, 'takeNames[1]');

        final unavailable = await _captureError(
          GltfImporter.parseGltfJson(
            fixtureText('equivalent_external.gltf'),
            options: const GltfImportOptions(sourceId: 'bad'),
          ),
          code: 'gltf.external_buffer_unavailable',
        );
        expect(unavailable.diagnostics.single.fieldPath, 'buffers[0].uri');
        expect(
          unavailable.diagnostics.single.message,
          contains('equivalent_external.bin'),
        );

        final resolverFailure = await _captureError(
          GltfImporter.parseGltfJson(
            fixtureText('equivalent_external.gltf'),
            options: GltfImportOptions(
              sourceId: 'bad',
              resolveExternal: (uri) async => throw StateError('offline'),
            ),
          ),
          code: 'gltf.external_buffer_error',
        );
        expect(resolverFailure.diagnostics.single.message, contains('offline'));
        expect(
          resolverFailure.diagnostics.single.message,
          contains('equivalent_external.bin'),
        );

        final shortResolved = await _captureError(
          GltfImporter.parseGltfJson(
            fixtureText('equivalent_external.gltf'),
            options: GltfImportOptions(
              sourceId: 'bad',
              resolveExternal: (uri) async => Uint8List(4),
            ),
          ),
          code: 'gltf.malformed_buffer',
        );
        expect(
          shortResolved.diagnostics.single.fieldPath,
          'buffers[0].byteLength',
        );
      },
    );

    test(
      'skeletal unsupported channel and extension list diagnostics are exact',
      () async {
        final skeletalUnsupported = _dataUriDocument();
        _walkChannels(skeletalUnsupported).add(<String, Object?>{
          'sampler': 0,
          'target': <String, Object?>{'node': 1, 'path': 'custom'},
        });
        final unsupportedChannel = await _captureError(
          GltfImporter.parseGltfJson(
            jsonEncode(skeletalUnsupported),
            options: const GltfImportOptions(sourceId: 'bad'),
          ),
          code: 'gltf.unsupported_channel',
        );
        expect(
          unsupportedChannel.diagnostics.single.fieldPath,
          'animations[0].channels[6].target.path',
        );
        expect(unsupportedChannel.diagnostics.single.nodeId, 'node_1');
        expect(unsupportedChannel.diagnostics.single.message, contains('Hips'));
        expect(
          unsupportedChannel.diagnostics.single.message,
          contains('custom'),
        );

        // Used-only unsupported extensions and an empty required list are benign.
        final usedOnly = _dataUriDocument()
          ..['extensionsUsed'] = <String>['KHR_animation_pointer'];
        final usedAsset = await GltfImporter.parseGltfJson(
          jsonEncode(usedOnly),
          options: const GltfImportOptions(sourceId: 'extensions'),
        );
        expect(usedAsset.takes.map((take) => take.id), <String>[
          'Walk',
          'CubicTurn',
        ]);
        final emptyRequired = _dataUriDocument()
          ..['extensionsUsed'] = <String>['KHR_animation_pointer']
          ..['extensionsRequired'] = <String>[];
        final emptyRequiredAsset = await GltfImporter.parseGltfJson(
          jsonEncode(emptyRequired),
          options: const GltfImportOptions(sourceId: 'extensions'),
        );
        expect(emptyRequiredAsset.takes.length, 2);

        final badEntry = _dataUriDocument()
          ..['extensionsRequired'] = <Object?>['KHR_animation_pointer', 7];
        final invalidExtension = await _captureError(
          GltfImporter.parseGltfJson(
            jsonEncode(badEntry),
            options: const GltfImportOptions(sourceId: 'bad'),
          ),
          code: 'gltf.invalid_json',
        );
        expect(
          invalidExtension.diagnostics.single.fieldPath,
          'extensionsRequired[1]',
        );
        expect(
          invalidExtension.diagnostics.single.message,
          contains('must be a string'),
        );

        final nonList = _dataUriDocument()
          ..['extensionsRequired'] = 'KHR_animation_pointer';
        final invalidList = await _captureError(
          GltfImporter.parseGltfJson(
            jsonEncode(nonList),
            options: const GltfImportOptions(sourceId: 'bad'),
          ),
          code: 'gltf.invalid_json',
        );
        expect(
          invalidList.diagnostics.single.fieldPath,
          r'$.extensionsRequired',
        );
        expect(
          invalidList.diagnostics.single.message,
          contains('Expected an array'),
        );
      },
    );
  });
}
