import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/import/fbx_bridge.dart';

import 'fbx_test_support.dart';

final List<Map<String, Object?>> _takeReports = <Map<String, Object?>>[];

List<double> _toDoubleList(Object? value) {
  return (value! as List)
      .map((entry) => (entry as num).toDouble())
      .toList(growable: false);
}

double _positionDistance(List<double> a, List<double> b) {
  final dx = a[0] - b[0];
  final dy = a[1] - b[1];
  final dz = a[2] - b[2];
  return math.sqrt(dx * dx + dy * dy + dz * dz);
}

Future<void> _verifyTakeAgainstReference({
  required String fixtureId,
  required String fileName,
  required String executable,
  required String expectedBlenderVersion,
  bool requireTwentyInterior = true,
}) async {
  final fixture = fixtureEntry(fixtureId);
  final actions = (fixture['actions']! as List).cast<Map<String, Object?>>();
  expect(actions, hasLength(1));
  final actionName = actions.single['name']! as String;
  final landmarks = (fixture['landmarks']! as Map).cast<String, Object?>();
  final endpoints = (landmarks['endpoints']! as List).cast<int>();
  final extrema = (landmarks['extrema']! as List).cast<int>();
  final interior = (landmarks['interior']! as List).cast<int>();
  if (requireTwentyInterior) {
    expect(interior.length, greaterThanOrEqualTo(20));
  } else {
    expect(interior, isNotEmpty);
  }

  final asset = await BlenderFbxImporter.importFile(
    path: fixturePath(fileName),
    id: fixtureId,
    executable: executable,
  );
  expect(asset.metadata['blenderVersion'], expectedBlenderVersion);
  expect(asset.takes, hasLength(1));
  final take = asset.takes.single;
  expect(take.id, actionName);
  expect(take.frameCount, fixture['frameCount']);
  expect(
    take.duration,
    closeTo((fixture['duration']! as num).toDouble(), 1e-4),
  );
  final trackTimes = take.tracks.first.times;
  expect(trackTimes, hasLength(take.frameCount));
  expect(endpoints, <int>[0, take.frameCount - 1]);
  for (final frame in <int>[...endpoints, ...extrema, ...interior]) {
    expect(frame, inInclusiveRange(0, take.frameCount - 1));
  }
  final rawAction = take.metadata['action']! as String;
  final reference = await runReferenceEvaluation(
    executable: executable,
    sourcePath: fixturePath(fileName),
    armatureName: asset.skeleton.name,
    rawActionName: rawAction,
    times: trackTimes,
  );
  expect(reference['blenderVersion'], expectedBlenderVersion);
  final samples = (reference['samples']! as List).cast<Map<String, Object?>>();
  expect(samples, hasLength(trackTimes.length));

  final converter = BasisConverter(asset.basis);
  final rawToCanonical = <String, String>{
    for (final joint in asset.skeleton.joints)
      joint.metadata['rawName']! as String: joint.id,
  };
  expect(rawToCanonical.keys.toSet(), hasLength(asset.skeleton.joints.length));

  final rows = <Map<String, Object?>>[];
  var maxPosition = 0.0;
  var maxRotation = 0.0;
  var worstPositionFrame = -1;
  String? worstPositionJoint;
  var worstRotationFrame = -1;
  String? worstRotationJoint;

  for (var index = 0; index < trackTimes.length; index++) {
    final world = evaluateTakeWorldRuntime(
      asset: asset,
      take: take,
      time: trackTimes[index],
    );
    final referenceJoints = (samples[index]['joints']! as Map)
        .cast<String, Object?>();
    expect(
      referenceJoints.keys.toSet(),
      rawToCanonical.keys.toSet(),
      reason: 'reference joint names match source rig bones',
    );
    var rowMaxPosition = 0.0;
    var rowMaxRotation = 0.0;
    String? rowWorstPositionJoint;
    String? rowWorstRotationJoint;
    for (final entry in referenceJoints.entries) {
      final jointId = rawToCanonical[entry.key]!;
      final referenceJoint = (entry.value as Map).cast<String, Object?>();
      final referencePosition = converter.vector(
        _toDoubleList(referenceJoint['translation']),
      );
      final referenceRotation = converter.quaternion(
        _toDoubleList(referenceJoint['rotation']),
      );
      final sourceTransform = world[jointId]!;
      final positionError = _positionDistance(
        sourceTransform.position,
        referencePosition,
      );
      final rotationError = quatAngleDegrees(
        sourceTransform.rotation,
        referenceRotation,
      );
      expect(positionError.isFinite, isTrue);
      expect(rotationError.isFinite, isTrue);
      expect(
        positionError,
        lessThanOrEqualTo(0.002),
        reason:
            '$fixtureId frame $index joint $jointId position error '
            '$positionError m exceeds 2 mm budget',
      );
      expect(
        rotationError,
        lessThanOrEqualTo(0.5),
        reason:
            '$fixtureId frame $index joint $jointId rotation error '
            '$rotationError deg exceeds 0.5 deg budget',
      );
      if (positionError > rowMaxPosition) {
        rowMaxPosition = positionError;
        rowWorstPositionJoint = jointId;
      }
      if (rotationError > rowMaxRotation) {
        rowMaxRotation = rotationError;
        rowWorstRotationJoint = jointId;
      }
    }
    final kind = endpoints.contains(index)
        ? 'endpoint'
        : extrema.contains(index)
        ? 'extreme'
        : 'interior';
    rows.add(<String, Object?>{
      'frame': index,
      'time': trackTimes[index],
      'kind': kind,
      'maxPositionErrorMetres': rowMaxPosition,
      'maxRotationErrorDegrees': rowMaxRotation,
      'worstPositionJoint': rowWorstPositionJoint,
      'worstRotationJoint': rowWorstRotationJoint,
    });
    if (rowMaxPosition > maxPosition) {
      maxPosition = rowMaxPosition;
      worstPositionFrame = index;
      worstPositionJoint = rowWorstPositionJoint;
    }
    if (rowMaxRotation > maxRotation) {
      maxRotation = rowMaxRotation;
      worstRotationFrame = index;
      worstRotationJoint = rowWorstRotationJoint;
    }
  }

  expect(maxPosition, lessThanOrEqualTo(0.002));
  expect(maxRotation, lessThanOrEqualTo(0.5));
  expect(rows.where((row) => row['kind'] == 'endpoint'), hasLength(2));
  expect(rows.where((row) => row['kind'] == 'extreme').length, extrema.length);
  final interiorRowCount = rows
      .where((row) => row['kind'] == 'interior')
      .length;
  if (requireTwentyInterior) {
    expect(interiorRowCount, greaterThanOrEqualTo(20));
  }
  final interiorRows = rows.where((row) => row['kind'] == 'interior').toList();
  final landmarkSelection = <Map<String, Object?>>[
    ...rows.where((row) => row['kind'] != 'interior'),
    ...requireTwentyInterior ? interiorRows.take(20) : interiorRows,
  ];
  expect(
    landmarkSelection.length,
    greaterThanOrEqualTo(requireTwentyInterior ? 23 : 3),
  );

  _takeReports.add(<String, Object?>{
    'fixtureId': fixtureId,
    'fixtureFile': fileName,
    'fixtureSha256': fixture['sha256'],
    'takeId': take.id,
    'rawActionName': rawAction,
    'blenderVersion': expectedBlenderVersion,
    'blenderExecutable': executable,
    'sourceFps': take.sourceFps,
    'frameCount': take.frameCount,
    'durationSeconds': take.duration,
    'skeletonJoints': asset.skeleton.joints.length,
    'sampledTimes': trackTimes.length,
    'endpoints': endpoints,
    'extrema': extrema,
    'interiorFramesTested': interior.length,
    'maxPositionErrorMetres': maxPosition,
    'maxRotationErrorDegrees': maxRotation,
    'worstPositionFrame': worstPositionFrame,
    'worstPositionJoint': worstPositionJoint,
    'worstRotationFrame': worstRotationFrame,
    'worstRotationJoint': worstRotationJoint,
    'rows': rows,
    'landmarkSummaryRows': landmarkSelection,
  });
}

void main() {
  setUpAll(() {
    requireBlenderBinary(blender42Path);
    requireBlenderBinary(blender53Path);
  });

  test(
    'skinned FBX matches independent Blender 4.2.2 evaluation at all frames',
    () async {
      await _verifyTakeAgainstReference(
        fixtureId: 'skinned_character',
        fileName: 'skinned_character.fbx',
        executable: blender42Path,
        expectedBlenderVersion: '4.2.2',
      );
    },
  );

  test(
    'plain 30 fps animation-only FBX matches independent Blender evaluation',
    () async {
      await _verifyTakeAgainstReference(
        fixtureId: 'take_plain_30fps',
        fileName: 'take_plain_30fps.fbx',
        executable: blender42Path,
        expectedBlenderVersion: '4.2.2',
      );
    },
  );

  test(
    'fractional FPS animation-only FBX matches independent Blender evaluation',
    () async {
      await _verifyTakeAgainstReference(
        fixtureId: 'take_fractional_fps',
        fileName: 'take_fractional_fps.fbx',
        executable: blender42Path,
        expectedBlenderVersion: '4.2.2',
      );
    },
  );

  test('skinned FBX matches independent Blender 5.3.0 evaluation', () async {
    await _verifyTakeAgainstReference(
      fixtureId: 'skinned_character',
      fileName: 'skinned_character.fbx',
      executable: blender53Path,
      expectedBlenderVersion: '5.3.0',
    );
  });

  test(
    'pre/post-rotation FBX matches independent Blender 4.2.2 evaluation',
    () async {
      await _verifyTakeAgainstReference(
        fixtureId: 'prepost_rotation',
        fileName: 'prepost_rotation.fbx',
        executable: blender42Path,
        expectedBlenderVersion: '4.2.2',
        requireTwentyInterior: false,
      );
    },
  );

  test(
    'object-level animated FBX matches independent Blender 4.2.2 evaluation',
    () async {
      await _verifyTakeAgainstReference(
        fixtureId: 'object_animated',
        fileName: 'object_animated.fbx',
        executable: blender42Path,
        expectedBlenderVersion: '4.2.2',
        requireTwentyInterior: false,
      );
    },
  );

  test('writes landmark report artifact with budgets and measured errors', () {
    expect(_takeReports, hasLength(6));
    var overallMaxPosition = 0.0;
    var overallMaxRotation = 0.0;
    for (final report in _takeReports) {
      final position = report['maxPositionErrorMetres']! as double;
      final rotation = report['maxRotationErrorDegrees']! as double;
      if (position > overallMaxPosition) overallMaxPosition = position;
      if (rotation > overallMaxRotation) overallMaxRotation = rotation;
    }
    expect(overallMaxPosition, lessThanOrEqualTo(0.002));
    expect(overallMaxRotation, lessThanOrEqualTo(0.5));
    writeArtifact('landmark_report.json', <String, Object?>{
      'schemaVersion': 1,
      'budgets': <String, Object?>{
        'maxPositionErrorMetres': 0.002,
        'maxRotationErrorDegrees': 0.5,
      },
      'coordinateConversion': <String, Object?>{
        'sourceBasis': <String, Object?>{
          'rightAxis': '+X',
          'upAxis': '+Z',
          'forwardAxis': '+Y',
          'rightHanded': true,
          'unitScaleMetres': 1.0,
        },
        'runtimeBasis': <String, Object?>{
          'rightAxis': '+X',
          'upAxis': '+Y',
          'forwardAxis': '-Z',
          'rightHanded': true,
          'unitScaleMetres': 1.0,
        },
      },
      'summary': <String, Object?>{
        'maxPositionErrorMetres': overallMaxPosition,
        'maxRotationErrorDegrees': overallMaxRotation,
        'takesCompared': _takeReports.length,
      },
      'takes': _takeReports,
    });
  });
}
