import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/import/bvh_parser.dart';
import 'package:flutter_scene_locomotion/src/import/gltf_parser.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';

import '../../../tool/fixtures/sha256.dart';
import 'support/format_support.dart';

const SourceBasis _bvhBasis = SourceBasis(
  rightAxis: '+X',
  upAxis: '+Y',
  forwardAxis: '-Z',
  rightHanded: true,
  unitScaleMetres: 1,
);

const String _artifactPath =
    'docs/verification/artifacts/SL-011/import_samples.json';

final double _sin15 = math.sin(math.pi / 12);
final double _cos15 = math.cos(math.pi / 12);
final double _sin22_5 = math.sin(math.pi / 8);
final double _cos22_5 = math.cos(math.pi / 8);
final double _sin30 = math.sin(math.pi / 6);
final double _cos30 = math.cos(math.pi / 6);
final double _sin45 = math.sin(math.pi / 4);
final double _cos45 = math.cos(math.pi / 4);

List<double> _expectedCubicTranslation(double t) {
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

List<double> _expectedCubicRotation(double t) {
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

double _maxAbsDiff(List<double> a, List<double> b) {
  var maximum = 0.0;
  for (var i = 0; i < a.length; i++) {
    final diff = (a[i] - b[i]).abs();
    if (diff > maximum) maximum = diff;
  }
  return maximum;
}

double _maxListDiff(List<double> a, List<double> b) => _maxAbsDiff(a, b);

Future<Map<String, Object?>> _captureFailure(
  String id,
  Future<Object?> Function() action,
  String expectedCode,
) async {
  try {
    await action();
  } on SceneLocomotionException catch (error) {
    final match = error.diagnostics.firstWhere(
      (diagnostic) => diagnostic.code == expectedCode,
      orElse: () => throw StateError(
        '$id expected $expectedCode, got '
        '${error.diagnostics.map((d) => d.code).join(', ')}',
      ),
    );
    return <String, Object?>{
      'id': id,
      'expectedCode': expectedCode,
      'observedCode': match.code,
      'stage': match.stage,
      'severity': match.severity.name,
      'resourceId': match.resourceId,
      'fieldPath': match.fieldPath,
      'message': match.message,
      'remediation': match.remediation,
    };
  }
  fail('$id did not throw');
}

void main() {
  test('writes raw SL-011 sample and failure traces', () async {
    final glb = await GltfImporter.parseBytes(
      fixtureBytes('equivalent_glb.glb'),
      options: const GltfImportOptions(sourceId: 'equiv'),
    );
    final external = await GltfImporter.parseGltfJson(
      fixtureText('equivalent_external.gltf'),
      options: GltfImportOptions(
        sourceId: 'equiv',
        resolveExternal: (uri) async => fixtureBytes('equivalent_external.bin'),
      ),
    );
    final dataUri = await GltfImporter.parseGltfJson(
      fixtureText('equivalent_data_uri.gltf'),
      options: const GltfImportOptions(sourceId: 'equiv'),
    );

    // Equivalent GLB / external / data URI track diffs (exact).
    var maxTrackDiff = 0.0;
    for (final other in <SourceAsset>[external, dataUri]) {
      for (var take = 0; take < glb.takes.length; take++) {
        for (var t = 0; t < glb.takes[take].tracks.length; t++) {
          final a = glb.takes[take].tracks[t];
          final b = other.takes[take].tracks[t];
          expect(a.times.length, b.times.length);
          expect(a.values.length, b.values.length);
          maxTrackDiff = math.max(maxTrackDiff, _maxListDiff(a.times, b.times));
          maxTrackDiff = math.max(
            maxTrackDiff,
            _maxListDiff(a.values, b.values),
          );
        }
      }
    }
    expect(maxTrackDiff, 0.0);

    // Cubic oracle and production sampler errors across probe times.
    const probeTimes = <double>[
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
    final cubicSamples = <Map<String, Object?>>[];
    var maxOracleTranslationError = 0.0;
    var maxOracleRotationError = 0.0;
    var maxRuntimeTranslationError = 0.0;
    var maxRuntimeRotationError = 0.0;
    for (final entry in <({String id, SourceAsset asset})>[
      (id: 'glb', asset: glb),
      (id: 'external_gltf', asset: external),
      (id: 'data_uri_gltf', asset: dataUri),
    ]) {
      final asset = entry.asset;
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
      final hips = definition.indexOfId('node_1')!;
      final spine = definition.indexOfId('node_2')!;
      for (final time in probeTimes) {
        final expectedT = _expectedCubicTranslation(time);
        final expectedR = _expectedCubicRotation(time);
        final oracleT = evaluateSourceTrack(translation, time);
        final oracleR = evaluateSourceTrack(rotation, time);
        final oracleTError = _maxListDiff(oracleT, expectedT);
        final oracleRError = quatAngle(oracleR, expectedR);
        maxOracleTranslationError = math.max(
          maxOracleTranslationError,
          oracleTError,
        );
        maxOracleRotationError = math.max(maxOracleRotationError, oracleRError);
        expect(oracleTError, lessThan(1e-5));
        expect(oracleRError, lessThan(1e-5));

        final pose = sampleProductionClip(clip, definition, time);
        final sampleT = <double>[
          pose.translations[hips * 3],
          pose.translations[hips * 3 + 1],
          pose.translations[hips * 3 + 2],
        ];
        final sampleR = <double>[
          pose.rotations[spine * 4],
          pose.rotations[spine * 4 + 1],
          pose.rotations[spine * 4 + 2],
          pose.rotations[spine * 4 + 3],
        ];
        final runtimeTError = _maxListDiff(sampleT, expectedT);
        final runtimeRError = quatAngle(sampleR, expectedR);
        maxRuntimeTranslationError = math.max(
          maxRuntimeTranslationError,
          runtimeTError,
        );
        maxRuntimeRotationError = math.max(
          maxRuntimeRotationError,
          runtimeRError,
        );
        expect(runtimeTError, lessThan(1e-5));
        expect(runtimeRError, lessThan(1e-5));
        cubicSamples.add(<String, Object?>{
          'variant': entry.id,
          'timeSeconds': time,
          'expectedTranslation': expectedT,
          'oracleTranslation': oracleT,
          'runtimeTranslation': sampleT,
          'oracleTranslationError': oracleTError,
          'runtimeTranslationError': runtimeTError,
          'expectedRotation': expectedR,
          'oracleRotation': oracleR,
          'runtimeRotation': sampleR,
          'oracleRotationAngleRadians': oracleRError,
          'runtimeRotationAngleRadians': runtimeRError,
        });
      }
    }

    // Walk sampled runtime values at 0.125 and 0.5.
    final glbDefinition = skeletonDefinitionFromSource(glb.skeleton);
    final walkClip = buildMotionClip(glb.takes[0], glb.skeleton, glbDefinition);
    final walkHips = glbDefinition.indexOfId('node_1')!;
    final walkSpine = glbDefinition.indexOfId('node_2')!;
    final walkPose = sampleProductionClip(walkClip, glbDefinition, 0.125);
    final walkKeyPose = sampleProductionClip(walkClip, glbDefinition, 0.5);

    // BVH known coordinates: oracle vs runtime FK.
    final known = BvhImporter.parse(
      fixtureText('bvh_known.bvh'),
      options: const BvhImportOptions(
        radianChannels: true,
        sourceId: 'known',
        basis: _bvhBasis,
      ),
    );
    final knownDef = skeletonDefinitionFromSource(known.skeleton);
    final knownClip = buildMotionClip(
      known.takes.single,
      known.skeleton,
      knownDef,
    );
    final expectedWorld = <List<double>>[
      <double>[0, 1.5, 0],
      <double>[0, 0, 0.5],
      <double>[0, 3.5, 0],
    ];
    final knownSamples = <Map<String, Object?>>[];
    var maxKnownOracleError = 0.0;
    var maxKnownRuntimeError = 0.0;
    for (var frame = 0; frame < 3; frame++) {
      final time = frame * 0.5;
      final oracleWorld = worldFromSourceTracks(
        known.skeleton,
        known.takes.single.tracks,
        time,
      );
      final runtimeWorld = worldFromPoseBuffer(
        sampleProductionClip(knownClip, knownDef, time),
        knownDef,
      );
      final oracleEnd = oracleWorld['bvh_2']!.position;
      final runtimeEnd = runtimeWorld['bvh_2']!.position;
      final oracleError = _maxListDiff(oracleEnd, expectedWorld[frame]);
      final runtimeError = _maxListDiff(runtimeEnd, expectedWorld[frame]);
      maxKnownOracleError = math.max(maxKnownOracleError, oracleError);
      maxKnownRuntimeError = math.max(maxKnownRuntimeError, runtimeError);
      expect(oracleError, lessThan(1e-10));
      expect(runtimeError, lessThan(1e-9));
      knownSamples.add(<String, Object?>{
        'frame': frame,
        'timeSeconds': time,
        'expectedEndSiteWorld': expectedWorld[frame],
        'oracleEndSiteWorld': oracleEnd,
        'runtimeEndSiteWorld': runtimeEnd,
        'oraclePositionError': oracleError,
        'runtimePositionError': runtimeError,
        'hipsWorld': runtimeWorld['bvh_0']!.position,
        'spineWorld': runtimeWorld['bvh_1']!.position,
      });
    }

    // BVH order equivalence.
    final zxy = BvhImporter.parse(
      fixtureText('bvh_order_zxy.bvh'),
      options: const BvhImportOptions(
        radianChannels: true,
        sourceId: 'zxy',
        basis: _bvhBasis,
      ),
    );
    final xyz = BvhImporter.parse(
      fixtureText('bvh_order_xyz.bvh'),
      options: const BvhImportOptions(
        radianChannels: true,
        sourceId: 'xyz',
        basis: _bvhBasis,
      ),
    );
    final orderSamples = <Map<String, Object?>>[];
    var maxOrderRotationAngle = 0.0;
    var maxOrderPositionError = 0.0;
    final zxyDef = skeletonDefinitionFromSource(zxy.skeleton);
    final xyzDef = skeletonDefinitionFromSource(xyz.skeleton);
    final zxyClip = buildMotionClip(zxy.takes.single, zxy.skeleton, zxyDef);
    final xyzClip = buildMotionClip(xyz.takes.single, xyz.skeleton, xyzDef);
    for (var frame = 0; frame < 4; frame++) {
      final time = frame * 0.25;
      final zxyWorld = worldFromPoseBuffer(
        sampleProductionClip(zxyClip, zxyDef, time),
        zxyDef,
      );
      final xyzWorld = worldFromPoseBuffer(
        sampleProductionClip(xyzClip, xyzDef, time),
        xyzDef,
      );
      final rotationAngle = quatAngle(
        xyzWorld['bvh_2']!.rotation,
        zxyWorld['bvh_2']!.rotation,
      );
      final positionError = _maxListDiff(
        xyzWorld['bvh_2']!.position,
        zxyWorld['bvh_2']!.position,
      );
      maxOrderRotationAngle = math.max(maxOrderRotationAngle, rotationAngle);
      maxOrderPositionError = math.max(maxOrderPositionError, positionError);
      expect(rotationAngle, lessThan(1e-9));
      expect(positionError, lessThan(1e-9));
      orderSamples.add(<String, Object?>{
        'frame': frame,
        'timeSeconds': time,
        'zxyEndSiteWorld': zxyWorld['bvh_2']!.position,
        'xyzEndSiteWorld': xyzWorld['bvh_2']!.position,
        'endSitePositionDelta': positionError,
        'endSiteRotationAngleRadians': rotationAngle,
      });
    }

    // Reference pose removal trace.
    final removed = BvhImporter.parse(
      fixtureText('bvh_known.bvh'),
      options: const BvhImportOptions(
        radianChannels: true,
        sourceId: 'known',
        basis: _bvhBasis,
        removeReferencePose: true,
      ),
    );

    // Failure matrix executed against production code.
    final failures = <Map<String, Object?>>[];
    failures.add(
      await _captureFailure(
        'gltf_malformed_buffer',
        () => GltfImporter.parseBytes(
          fixtureBytes('malformed_buffer.glb'),
          options: const GltfImportOptions(sourceId: 'bad'),
        ),
        'gltf.malformed_buffer',
      ),
    );
    failures.add(
      await _captureFailure(
        'gltf_unknown_required_extension',
        () => GltfImporter.parseBytes(
          fixtureBytes('unknown_required_extension.glb'),
          options: const GltfImportOptions(sourceId: 'bad'),
        ),
        'gltf.unsupported_extension',
      ),
    );
    failures.add(
      await _captureFailure(
        'gltf_broken_hierarchy',
        () => GltfImporter.parseBytes(
          fixtureBytes('broken_hierarchy.glb'),
          options: const GltfImportOptions(sourceId: 'bad'),
        ),
        'gltf.broken_hierarchy',
      ),
    );
    failures.add(
      await _captureFailure(
        'gltf_short_frames',
        () => GltfImporter.parseBytes(
          fixtureBytes('short_frames.glb'),
          options: const GltfImportOptions(sourceId: 'bad'),
        ),
        'gltf.short_frame',
      ),
    );
    failures.add(
      await _captureFailure(
        'gltf_mixed_sample_counts',
        () => GltfImporter.parseBytes(
          fixtureBytes('mixed_sample_counts.glb'),
          options: const GltfImportOptions(sourceId: 'bad'),
        ),
        'gltf.mixed_sample_counts',
      ),
    );
    failures.add(
      await _captureFailure(
        'gltf_unsupported_interpolation',
        () => GltfImporter.parseBytes(
          fixtureBytes('unsupported_interpolation.glb'),
          options: const GltfImportOptions(sourceId: 'bad'),
        ),
        'gltf.unsupported_interpolation',
      ),
    );
    failures.add(
      await _captureFailure(
        'gltf_nonexistent_take',
        () => GltfImporter.parseBytes(
          fixtureBytes('equivalent_glb.glb'),
          options: const GltfImportOptions(
            sourceId: 'bad',
            takeNames: <String>['MissingTake'],
          ),
        ),
        'gltf.nonexistent_take',
      ),
    );
    failures.add(
      await _captureFailure(
        'gltf_external_buffer_unavailable',
        () => GltfImporter.parseGltfJson(
          fixtureText('equivalent_external.gltf'),
          options: const GltfImportOptions(sourceId: 'bad'),
        ),
        'gltf.external_buffer_unavailable',
      ),
    );
    failures.add(
      await _captureFailure(
        'bvh_missing_basis',
        () async => BvhImporter.parse(
          fixtureText('bvh_known.bvh'),
          options: const BvhImportOptions(
            radianChannels: true,
            sourceId: 'bad',
          ),
        ),
        'bvh.missing_basis',
      ),
    );
    for (final entry in <({String id, String file, String code})>[
      (
        id: 'bvh_malformed_hierarchy',
        file: 'bvh_malformed_hierarchy.bvh',
        code: 'bvh.malformed_hierarchy',
      ),
      (
        id: 'bvh_unsupported_channel',
        file: 'bvh_unsupported_channel.bvh',
        code: 'bvh.unsupported_channel',
      ),
      (
        id: 'bvh_short_frame',
        file: 'bvh_short_frame.bvh',
        code: 'bvh.short_frame',
      ),
      (
        id: 'bvh_frame_count_mismatch',
        file: 'bvh_frame_count_mismatch.bvh',
        code: 'bvh.invalid_frame_count',
      ),
      (
        id: 'bvh_missing_motion',
        file: 'bvh_missing_motion.bvh',
        code: 'bvh.missing_motion',
      ),
      (
        id: 'bvh_invalid_frame_time',
        file: 'bvh_invalid_frame_time.bvh',
        code: 'bvh.invalid_frame_time',
      ),
    ]) {
      failures.add(
        await _captureFailure(
          entry.id,
          () async => BvhImporter.parse(
            fixtureText(entry.file),
            options: const BvhImportOptions(
              radianChannels: true,
              sourceId: 'bad',
              basis: _bvhBasis,
            ),
          ),
          entry.code,
        ),
      );
    }
    failures.add(
      await _captureFailure(
        'bvh_nonexistent_take',
        () async => BvhImporter.parse(
          fixtureText('bvh_known.bvh'),
          options: const BvhImportOptions(
            radianChannels: true,
            sourceId: 'bad',
            basis: _bvhBasis,
            takeNames: <String>['MissingTake'],
          ),
        ),
        'bvh.nonexistent_take',
      ),
    );

    final fixtureHashes = <String, String>{
      for (final name in <String>[
        'equivalent_glb.glb',
        'equivalent_external.gltf',
        'equivalent_external.bin',
        'equivalent_data_uri.gltf',
        'malformed_buffer.glb',
        'unknown_required_extension.glb',
        'broken_hierarchy.glb',
        'short_frames.glb',
        'mixed_sample_counts.glb',
        'unsupported_interpolation.glb',
        'bvh_known.bvh',
        'bvh_order_zxy.bvh',
        'bvh_order_xyz.bvh',
        'bvh_malformed_hierarchy.bvh',
        'bvh_unsupported_channel.bvh',
        'bvh_short_frame.bvh',
        'bvh_frame_count_mismatch.bvh',
        'bvh_missing_motion.bvh',
        'bvh_invalid_frame_time.bvh',
      ])
        name: sha256Hex(fixtureBytes(name)),
    };

    final artifact = <String, Object?>{
      'issue': 'SL-011',
      'fixtureHashesSha256': fixtureHashes,
      'gltf': <String, Object?>{
        'maxEquivalentTrackDiff': maxTrackDiff,
        'cubic': <String, Object?>{
          'probeTimesSeconds': probeTimes,
          'maxOracleTranslationError': maxOracleTranslationError,
          'maxOracleRotationAngleRadians': maxOracleRotationError,
          'maxRuntimeTranslationError': maxRuntimeTranslationError,
          'maxRuntimeRotationAngleRadians': maxRuntimeRotationError,
          'samples': cubicSamples,
        },
        'walkRuntime': <String, Object?>{
          'time0125': <String, Object?>{
            'hipsTranslation': <double>[
              walkPose.translations[walkHips * 3],
              walkPose.translations[walkHips * 3 + 1],
              walkPose.translations[walkHips * 3 + 2],
            ],
            'hipsRotation': <double>[
              walkPose.rotations[walkHips * 4],
              walkPose.rotations[walkHips * 4 + 1],
              walkPose.rotations[walkHips * 4 + 2],
              walkPose.rotations[walkHips * 4 + 3],
            ],
            'spineRotation': <double>[
              walkPose.rotations[walkSpine * 4],
              walkPose.rotations[walkSpine * 4 + 1],
              walkPose.rotations[walkSpine * 4 + 2],
              walkPose.rotations[walkSpine * 4 + 3],
            ],
            'hipsScale': <double>[
              walkPose.scales[walkHips * 3],
              walkPose.scales[walkHips * 3 + 1],
              walkPose.scales[walkHips * 3 + 2],
            ],
          },
          'time05': <String, Object?>{
            'hipsTranslation': <double>[
              walkKeyPose.translations[walkHips * 3],
              walkKeyPose.translations[walkHips * 3 + 1],
              walkKeyPose.translations[walkHips * 3 + 2],
            ],
            'spineRotation': <double>[
              walkKeyPose.rotations[walkSpine * 4],
              walkKeyPose.rotations[walkSpine * 4 + 1],
              walkKeyPose.rotations[walkSpine * 4 + 2],
              walkKeyPose.rotations[walkSpine * 4 + 3],
            ],
            'hipsScale': <double>[
              walkKeyPose.scales[walkHips * 3],
              walkKeyPose.scales[walkHips * 3 + 1],
              walkKeyPose.scales[walkHips * 3 + 2],
            ],
          },
        },
        'nonSkeletalChannels': glb.metadata['nonSkeletalChannels'],
        'skinJointPalette': glb.skeleton.skins.single.jointIds,
        'restHipsRotation': glb.skeleton.joints[1].restRotation,
        'restHipsRotationExpected': <double>[0, -_sin15, 0, -_cos15],
        'restSpineTranslation': glb.skeleton.joints[2].restTranslation,
      },
      'bvh': <String, Object?>{
        'knownStrideAndOrder': <String, Object?>{
          'maxOraclePositionError': maxKnownOracleError,
          'maxRuntimePositionError': maxKnownRuntimeError,
          'samples': knownSamples,
        },
        'orderEquivalence': <String, Object?>{
          'maxEndSitePositionDelta': maxOrderPositionError,
          'maxEndSiteRotationAngleRadians': maxOrderRotationAngle,
          'samples': orderSamples,
        },
        'referencePoseRemoval': <String, Object?>{
          'frameCount': removed.takes.single.frameCount,
          'durationSeconds': removed.takes.single.duration,
          'restHipsTranslation': removed.skeleton.joints[0].restTranslation,
          'hipsTranslationTimes': _track(
            removed,
            'known',
            'bvh_0',
            MotionChannel.translation,
          ).times,
          'hipsTranslationValues': _track(
            removed,
            'known',
            'bvh_0',
            MotionChannel.translation,
          ).values,
          'childRotationValues': _track(
            removed,
            'known',
            'bvh_1',
            MotionChannel.rotation,
          ).values,
        },
        'characterGlbBytesNull': removed.characterGlbBytes == null,
        'fps': known.takes.single.sourceFps,
        'frameCount': known.takes.single.frameCount,
      },
      'failureMatrix': failures,
      'artifacts': <String, Object?>{
        'manifest': 'test/import/formats/manifest.json',
        'manifestSha256': sha256Hex(
          File('test/import/formats/manifest.json').readAsBytesSync(),
        ),
      },
    };

    final file = File(_artifactPath);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(artifact)}\n',
      flush: true,
    );
    expect(file.existsSync(), isTrue);
  });
}
