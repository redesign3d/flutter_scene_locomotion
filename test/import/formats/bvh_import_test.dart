import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/import/bvh_parser.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';

import 'support/format_support.dart';

const SourceBasis _fixtureBasis = SourceBasis(
  rightAxis: '+X',
  upAxis: '+Y',
  forwardAxis: '-Z',
  rightHanded: true,
  unitScaleMetres: 1,
);

String _describeDiagnostics(SceneLocomotionException error) => error.diagnostics
    .map((diagnostic) => '${diagnostic.code}:${diagnostic.message}')
    .join(' | ');

Future<SceneLocomotionException> _captureError(
  Future<Object?> Function() action, {
  required String code,
}) async {
  try {
    await action();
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

SourceTrack _track(SourceAsset asset, String jointId, MotionChannel channel) {
  return asset.takes.single.tracks.firstWhere(
    (track) => track.jointId == jointId && track.channel == channel,
  );
}

void _expectWorldClose(
  Map<String, WorldJoint> world,
  Map<String, List<double>> expected, {
  double tolerance = 1e-10,
}) {
  for (final entry in expected.entries) {
    final actual = world[entry.key];
    expect(actual, isNotNull, reason: 'missing joint ${entry.key}');
    expectCloseList(
      actual!.position,
      entry.value,
      tolerance,
      reason: 'world position ${entry.key}',
    );
  }
}

void main() {
  group('SL-011 BVH decode', () {
    test('known hierarchy, offsets, channels, end site and frame timing', () {
      final asset = BvhImporter.parse(
        fixtureText('bvh_known.bvh'),
        options: const BvhImportOptions(
          radianChannels: true,
          sourceId: 'known',
          basis: _fixtureBasis,
        ),
      );
      expect(asset.format, SourceFormat.bvh);
      expect(asset.basis.rightAxis, '+X');
      expect(asset.basis.upAxis, '+Y');
      expect(asset.basis.forwardAxis, '-Z');
      expect(asset.basis.rightHanded, isTrue);
      expect(asset.basis.unitScaleMetres, 1.0);
      expect(asset.characterGlbBytes, isNull);
      expect(asset.characterGlbName, isNull);
      expect(asset.metadata['characterGlbReason'], 'bvh_has_no_mesh');
      expect(asset.metadata['format'], 'bvh');
      expect(asset.metadata['basisDeclared'], isTrue);
      expect(asset.metadata['frameTime'], 0.5);
      expect(asset.metadata['sourceFps'], 2.0);
      expect(asset.metadata['frameCount'], 3);
      expect(asset.metadata['declaredFrames'], 3);
      expect(asset.metadata['channelCount'], 9);
      expect(asset.metadata['endSiteCount'], 1);

      final joints = asset.skeleton.joints;
      expect(joints.length, 3);
      expect(joints.map((joint) => joint.id), <String>[
        'bvh_0',
        'bvh_1',
        'bvh_2',
      ]);
      expect(joints.map((joint) => joint.name), <String>[
        'Hips',
        'Spine',
        'End Site',
      ]);
      expect(joints.map((joint) => joint.path), <String>[
        'Hips',
        'Hips/Spine',
        'Hips/Spine/End Site',
      ]);
      expect(joints.map((joint) => joint.parentId), <String?>[
        null,
        'bvh_0',
        'bvh_1',
      ]);
      expect(joints.map((joint) => joint.isSkinJoint), <bool>[
        true,
        true,
        false,
      ]);
      expect(joints[2].tags, containsAll(<String>['bvh', 'bvh.end_site']));
      expect(joints.map((joint) => joint.restTranslation), <List<double>>[
        <double>[0, 0, 0],
        <double>[0, 1, 0],
        <double>[0, 0.5, 0],
      ]);
      for (final joint in joints) {
        expect(joint.restRotation, orderedEquals(<double>[0, 0, 0, 1]));
        expect(joint.restScale, orderedEquals(<double>[1, 1, 1]));
      }
      expect(joints[0].metadata['channels'], <String>[
        'Xposition',
        'Yposition',
        'Zposition',
        'Zrotation',
        'Xrotation',
        'Yrotation',
      ]);
      expect(joints[0].metadata['positionOrder'], <String>[
        'Xposition',
        'Yposition',
        'Zposition',
      ]);
      expect(joints[0].metadata['rotationOrder'], <String>[
        'Zrotation',
        'Xrotation',
        'Yrotation',
      ]);
      expect(joints[1].metadata['channels'], isA<List>());
      expect(joints[2].metadata['endSite'], isTrue);
      expect(joints[2].metadata['offset'], orderedEquals(<double>[0, 0.5, 0]));
      expect(asset.skeleton.skins, isEmpty);

      final take = asset.takes.single;
      expect(take.id, 'known');
      expect(take.name, 'known');
      expect(take.duration, 1.0);
      expect(take.sourceFps, 2.0);
      expect(take.frameCount, 3);
      expect(take.events, isEmpty);
      expect(take.sourceSkeleton, isNull);
      expect(take.metadata['frameTime'], 0.5);
      expect(take.metadata['declaredFrames'], 3);
      expect(take.metadata['sourceFrameCount'], 3);
      expect(take.metadata['removeReferencePose'], isFalse);
      expect(take.metadata['hasReferencePose'], isFalse);
      expect(take.tracks.length, 3);
      expect(
        take.tracks.map((track) => '${track.jointId}:${track.channel.name}'),
        <String>['bvh_0:translation', 'bvh_0:rotation', 'bvh_1:rotation'],
      );
      for (final track in take.tracks) {
        expect(track.interpolation, MotionInterpolation.linear);
        expect(track.times, orderedEquals(<double>[0, 0.5, 1.0]));
      }

      final sin45 = math.sin(math.pi / 4);
      final cos45 = math.cos(math.pi / 4);
      final hipsTranslation = _track(asset, 'bvh_0', MotionChannel.translation);
      expectCloseList(hipsTranslation.values, <double>[
        0,
        0,
        0,
        1,
        0,
        0,
        0,
        2,
        0,
      ], 1e-12);
      final hipsRotation = _track(asset, 'bvh_0', MotionChannel.rotation);
      expectCloseList(
        hipsRotation.values,
        <double>[0, 0, 0, 1, 0, 0, sin45, cos45, 0, sin45, 0, cos45],
        1e-12,
        reason: 'Hips ZXY rotations',
      );
      expect(hipsRotation.metadata['eulerOrder'], 'ZXY');
      expect(hipsRotation.metadata['channelOrder'], <String>[
        'Zrotation',
        'Xrotation',
        'Yrotation',
      ]);
      final spineRotation = _track(asset, 'bvh_1', MotionChannel.rotation);
      expectCloseList(
        spineRotation.values,
        <double>[0, 0, 0, 1, sin45, 0, 0, cos45, 0, 0, 0, 1],
        1e-12,
        reason: 'Spine ZXY rotations',
      );
      expect(spineRotation.metadata['eulerOrder'], 'ZXY');
      expect(spineRotation.metadata['sourceFps'], 2.0);

      // Independent FK against known coordinates from the fixture manifest.
      final expectedHips = <List<double>>[
        <double>[0, 0, 0],
        <double>[1, 0, 0],
        <double>[0, 2, 0],
      ];
      final expectedSpine = <List<double>>[
        <double>[0, 1, 0],
        <double>[0, 0, 0],
        <double>[0, 3, 0],
      ];
      final expectedEnd = <List<double>>[
        <double>[0, 1.5, 0],
        <double>[0, 0, 0.5],
        <double>[0, 3.5, 0],
      ];
      final definition = skeletonDefinitionFromSource(asset.skeleton);
      final clip = buildMotionClip(take, asset.skeleton, definition);
      for (var frame = 0; frame < 3; frame++) {
        final time = frame * 0.5;
        final oracleWorld = worldFromSourceTracks(
          asset.skeleton,
          take.tracks,
          time,
        );
        _expectWorldClose(oracleWorld, <String, List<double>>{
          'bvh_0': expectedHips[frame],
          'bvh_1': expectedSpine[frame],
          'bvh_2': expectedEnd[frame],
        }, tolerance: 1e-10);
        // Trace through the production runtime sampler.
        final pose = sampleProductionClip(clip, definition, time);
        final runtimeWorld = worldFromPoseBuffer(pose, definition);
        _expectWorldClose(runtimeWorld, <String, List<double>>{
          'bvh_0': expectedHips[frame],
          'bvh_1': expectedSpine[frame],
          'bvh_2': expectedEnd[frame],
        }, tolerance: 1e-9);
        expect(
          quatAngle(
            runtimeWorld['bvh_2']!.rotation,
            oracleWorld['bvh_2']!.rotation,
          ),
          lessThan(1e-9),
        );
      }
    });

    test(
      'two BVH encodings in ZXY and XYZ rotation orders match after conversion',
      () {
        final zxy = BvhImporter.parse(
          fixtureText('bvh_order_zxy.bvh'),
          options: const BvhImportOptions(
            radianChannels: true,
            sourceId: 'order_zxy',
            basis: _fixtureBasis,
          ),
        );
        final xyz = BvhImporter.parse(
          fixtureText('bvh_order_xyz.bvh'),
          options: const BvhImportOptions(
            radianChannels: true,
            sourceId: 'order_xyz',
            basis: _fixtureBasis,
          ),
        );

        for (final asset in <SourceAsset>[zxy, xyz]) {
          expect(asset.skeleton.joints.map((joint) => joint.path), <String>[
            'Hips',
            'Hips/Spine',
            'Hips/Spine/End Site',
          ]);
          expect(
            asset.skeleton.joints.map((joint) => joint.restTranslation),
            <List<double>>[
              <double>[0, 0, 0],
              <double>[0, 1, 0],
              <double>[0, 0.5, 0],
            ],
          );
          final take = asset.takes.single;
          expect(take.sourceFps, 4.0);
          expect(take.frameCount, 4);
          expect(take.duration, 0.75);
          expect(take.tracks.length, 3);
          for (final track in take.tracks) {
            expect(track.times, orderedEquals(<double>[0, 0.25, 0.5, 0.75]));
          }
        }

        final zxyHipsRot = _track(zxy, 'bvh_0', MotionChannel.rotation);
        final xyzHipsRot = _track(xyz, 'bvh_0', MotionChannel.rotation);
        expect(zxyHipsRot.metadata['eulerOrder'], 'ZXY');
        expect(xyzHipsRot.metadata['eulerOrder'], 'XYZ');
        expect(zxyHipsRot.metadata['channelOrder'], <String>[
          'Zrotation',
          'Xrotation',
          'Yrotation',
        ]);
        expect(xyzHipsRot.metadata['channelOrder'], <String>[
          'Xrotation',
          'Yrotation',
          'Zrotation',
        ]);
        expect(
          _track(zxy, 'bvh_1', MotionChannel.rotation).metadata['eulerOrder'],
          'ZXY',
        );
        expect(
          _track(xyz, 'bvh_1', MotionChannel.rotation).metadata['eulerOrder'],
          'XYZ',
        );
        expect(
          _track(zxy, 'bvh_0', MotionChannel.translation).values,
          orderedEquals(_track(xyz, 'bvh_0', MotionChannel.translation).values),
        );

        // Independent reference quaternions from the authored ZXY angles.
        final hipsAngles = <List<double>>[
          <double>[0.35, -0.2, 0.15],
          <double>[-0.4, 0.5, -0.25],
          <double>[0.6, 0.1, 0.45],
          <double>[-0.15, -0.55, 0.3],
        ];
        final spineAngles = <List<double>>[
          <double>[0.15, 0.25, -0.1],
          <double>[-0.2, 0.35, 0.2],
          <double>[0.3, -0.15, 0.25],
          <double>[-0.1, 0.4, -0.3],
        ];
        List<double> targetQuat(List<double> zxy) => quatFromEulerOrder(
          'ZXY',
          <String, double>{'Z': zxy[0], 'X': zxy[1], 'Y': zxy[2]},
        );

        for (var frame = 0; frame < 4; frame++) {
          final time = frame * 0.25;
          final hipsExpected = targetQuat(hipsAngles[frame]);
          final spineExpected = targetQuat(spineAngles[frame]);
          for (final pair in <({String order, SourceAsset asset})>[
            (order: 'ZXY', asset: zxy),
            (order: 'XYZ', asset: xyz),
          ]) {
            final hips = evaluateSourceTrack(
              _track(pair.asset, 'bvh_0', MotionChannel.rotation),
              time,
            );
            final spine = evaluateSourceTrack(
              _track(pair.asset, 'bvh_1', MotionChannel.rotation),
              time,
            );
            expect(
              quatAngle(hips, hipsExpected),
              lessThan(1e-9),
              reason: 'hips ${pair.order} frame $frame',
            );
            expect(
              quatAngle(spine, spineExpected),
              lessThan(1e-9),
              reason: 'spine ${pair.order} frame $frame',
            );
          }
          final zxyWorld = worldFromSourceTracks(
            zxy.skeleton,
            zxy.takes.single.tracks,
            time,
          );
          final xyzWorld = worldFromSourceTracks(
            xyz.skeleton,
            xyz.takes.single.tracks,
            time,
          );
          for (final joint in <String>['bvh_0', 'bvh_1', 'bvh_2']) {
            expectCloseList(
              xyzWorld[joint]!.position,
              zxyWorld[joint]!.position,
              1e-9,
              reason: 'world $joint frame $frame',
            );
            expect(
              quatAngle(xyzWorld[joint]!.rotation, zxyWorld[joint]!.rotation),
              lessThan(1e-9),
              reason: 'world rotation $joint frame $frame',
            );
          }
        }

        // Runtime sampler equivalence on both encodings (keys and midpoints).
        final zxyDef = skeletonDefinitionFromSource(zxy.skeleton);
        final xyzDef = skeletonDefinitionFromSource(xyz.skeleton);
        final zxyClip = buildMotionClip(zxy.takes.single, zxy.skeleton, zxyDef);
        final xyzClip = buildMotionClip(xyz.takes.single, xyz.skeleton, xyzDef);
        for (final time in <double>[0, 0.125, 0.25, 0.375, 0.5, 0.625, 0.75]) {
          final zxyPose = sampleProductionClip(zxyClip, zxyDef, time);
          final xyzPose = sampleProductionClip(xyzClip, xyzDef, time);
          final zxyW = worldFromPoseBuffer(zxyPose, zxyDef);
          final xyzW = worldFromPoseBuffer(xyzPose, xyzDef);
          expectCloseList(
            xyzW['bvh_2']!.position,
            zxyW['bvh_2']!.position,
            1e-9,
            reason: 'runtime end site at $time',
          );
        }
      },
    );

    test('reference/T-pose removal is explicit and rebases remaining frames', () {
      // Inline fixture whose frame 0 is a non-identity calibration pose.
      const calibration = '''HIERARCHY
ROOT Root
{
  OFFSET 0 0 0
  CHANNELS 6 Xposition Yposition Zposition Zrotation Xrotation Yrotation
  JOINT Child
  {
    OFFSET 0 1 0
    CHANNELS 3 Zrotation Xrotation Yrotation
    End Site
    {
      OFFSET 0 0.5 0
    }
  }
}
MOTION
Frames: 3
Frame Time: 0.25
5 6 7 0 0 0 0 0 0
5.5 6 7 0 0 0 0.5 0 0
6 6 7 0 0 0 1.0 0 0
''';
      final kept = BvhImporter.parse(
        calibration,
        options: const BvhImportOptions(
          radianChannels: true,
          sourceId: 'calibration',
          basis: _fixtureBasis,
          metadata: <String, Object?>{'takeName': 'Calibration'},
        ),
      );
      expect(kept.takes.single.id, 'Calibration');
      expect(kept.takes.single.name, 'Calibration');
      expect(kept.takes.single.frameCount, 3);
      expect(kept.takes.single.duration, 0.5);
      expect(kept.skeleton.joints[0].restTranslation, <double>[0, 0, 0]);
      expect(kept.skeleton.joints[0].restRotation, <double>[0, 0, 0, 1]);
      expect(_track(kept, 'bvh_0', MotionChannel.translation).values, <double>[
        5,
        6,
        7,
        5.5,
        6,
        7,
        6,
        6,
        7,
      ]);

      final removed = BvhImporter.parse(
        calibration,
        options: const BvhImportOptions(
          radianChannels: true,
          sourceId: 'calibration',
          basis: _fixtureBasis,
          removeReferencePose: true,
        ),
      );
      expect(removed.takes.single.frameCount, 2);
      expect(removed.takes.single.duration, 0.25);
      expect(removed.takes.single.sourceFps, 4.0);
      expect(removed.takes.single.metadata['removeReferencePose'], isTrue);
      expect(removed.takes.single.metadata['hasReferencePose'], isTrue);
      expect(removed.takes.single.metadata['declaredFrames'], 3);
      expect(removed.takes.single.metadata['sourceFrameCount'], 3);
      // Frame 0 calibration pose becomes rest; remaining frames rebase to 0.
      expect(removed.skeleton.joints[0].restTranslation, <double>[5, 6, 7]);
      expect(removed.skeleton.joints[0].restRotation, <double>[0, 0, 0, 1]);
      expect(removed.skeleton.joints[1].restTranslation, <double>[0, 1, 0]);
      expect(removed.skeleton.joints[2].restTranslation, <double>[0, 0.5, 0]);
      final translation = _track(removed, 'bvh_0', MotionChannel.translation);
      expect(translation.times, orderedEquals(<double>[0, 0.25]));
      expect(translation.values, orderedEquals(<double>[5.5, 6, 7, 6, 6, 7]));
      final childRotation = _track(removed, 'bvh_1', MotionChannel.rotation);
      expect(childRotation.times, orderedEquals(<double>[0, 0.25]));
      final sinFirst = math.sin(0.5 / 2);
      final cosFirst = math.cos(0.5 / 2);
      final sinSecond = math.sin(1.0 / 2);
      final cosSecond = math.cos(1.0 / 2);
      expectCloseList(childRotation.values, <double>[
        0,
        0,
        sinFirst,
        cosFirst,
        0,
        0,
        sinSecond,
        cosSecond,
      ], 1e-12);

      // Known fixture: removing its frame-0 T-pose matches original frames 1-2.
      final removedKnown = BvhImporter.parse(
        fixtureText('bvh_known.bvh'),
        options: const BvhImportOptions(
          radianChannels: true,
          sourceId: 'known',
          basis: _fixtureBasis,
          removeReferencePose: true,
        ),
      );
      expect(removedKnown.takes.single.frameCount, 2);
      expect(removedKnown.takes.single.duration, 0.5);
      expect(
        _track(removedKnown, 'bvh_0', MotionChannel.translation).values,
        orderedEquals(<double>[1, 0, 0, 0, 2, 0]),
      );
      final worldAt0 = worldFromSourceTracks(
        removedKnown.skeleton,
        removedKnown.takes.single.tracks,
        0,
      );
      _expectWorldClose(worldAt0, <String, List<double>>{
        'bvh_0': <double>[1, 0, 0],
        'bvh_1': <double>[0, 0, 0],
        'bvh_2': <double>[0, 0, 0.5],
      });
      final worldAtLast = worldFromSourceTracks(
        removedKnown.skeleton,
        removedKnown.takes.single.tracks,
        0.5,
      );
      _expectWorldClose(worldAtLast, <String, List<double>>{
        'bvh_0': <double>[0, 2, 0],
        'bvh_1': <double>[0, 3, 0],
        'bvh_2': <double>[0, 3.5, 0],
      });
    });

    test(
      'single frame and non-root position channels are valid boundaries',
      () {
        const singleFrame = '''HIERARCHY
ROOT Root
{
  OFFSET 0 0 0
  CHANNELS 3 Xposition Yposition Zposition
  End Site
  {
    OFFSET 0 1 0
  }
}
MOTION
Frames: 1
Frame Time: 0.1
1 2 3
''';
        final single = BvhImporter.parse(
          singleFrame,
          options: const BvhImportOptions(
            radianChannels: true,
            sourceId: 'single',
            basis: _fixtureBasis,
          ),
        );
        expect(single.takes.single.frameCount, 1);
        expect(single.takes.single.duration, 0);
        expect(single.takes.single.sourceFps, 10);
        final translation = _track(single, 'bvh_0', MotionChannel.translation);
        expect(translation.times, orderedEquals(<double>[0]));
        expect(translation.values, orderedEquals(<double>[1, 2, 3]));
        final definition = skeletonDefinitionFromSource(single.skeleton);
        final clip = buildMotionClip(
          single.takes.single,
          single.skeleton,
          definition,
        );
        final pose = sampleProductionClip(clip, definition, 5.0);
        final world = worldFromPoseBuffer(pose, definition);
        _expectWorldClose(world, <String, List<double>>{
          'bvh_0': <double>[1, 2, 3],
          'bvh_1': <double>[1, 3, 3],
        }, tolerance: 1e-12);

        const jointPosition = '''HIERARCHY
ROOT Root
{
  OFFSET 0 0 0
  CHANNELS 3 Xrotation Yrotation Zrotation
  JOINT Child
  {
    OFFSET 0 1 0
    CHANNELS 3 Xposition Yposition Zposition
    End Site
    {
      OFFSET 0 0.5 0
    }
  }
}
MOTION
Frames: 1
Frame Time: 0.1
0 0 0 0.25 0.5 0.75
''';
        final child = BvhImporter.parse(
          jointPosition,
          options: const BvhImportOptions(
            radianChannels: true,
            sourceId: 'childPos',
            basis: _fixtureBasis,
          ),
        );
        expect(
          child.takes.single.tracks
              .map((track) => '${track.jointId}:${track.channel.name}')
              .toList(),
          <String>['bvh_0:rotation', 'bvh_1:translation'],
        );
        final childWorld = worldFromSourceTracks(
          child.skeleton,
          child.takes.single.tracks,
          0,
        );
        _expectWorldClose(childWorld, <String, List<double>>{
          'bvh_0': <double>[0, 0, 0],
          'bvh_1': <double>[0.25, 0.5, 0.75],
          'bvh_2': <double>[0.25, 1.0, 0.75],
        }, tolerance: 1e-12);
      },
    );

    test('take naming, selection and options metadata', () {
      final named = BvhImporter.parse(
        fixtureText('bvh_known.bvh'),
        options: const BvhImportOptions(
          radianChannels: true,
          sourceId: 'clip_source',
          basis: _fixtureBasis,
          metadata: <String, Object?>{'takeName': 'Walk', 'custom': 'value'},
          takeNames: <String>['Walk'],
        ),
      );
      expect(named.takes.single.id, 'Walk');
      expect(named.takes.single.name, 'Walk');
      expect(named.takes.single.metadata['sourceMetadata'], <String, Object?>{
        'takeName': 'Walk',
        'custom': 'value',
      });
      expect(named.metadata['sourceMetadata'], <String, Object?>{
        'takeName': 'Walk',
        'custom': 'value',
      });

      final defaultName = BvhImporter.parse(
        fixtureText('bvh_known.bvh'),
        options: const BvhImportOptions(
          radianChannels: true,
          sourceId: 'clip_source',
          basis: _fixtureBasis,
        ),
      );
      expect(defaultName.takes.single.id, 'clip_source');
      expect(defaultName.takes.single.name, 'clip_source');
      expect(
        defaultName.takes.single.metadata.containsKey('sourceMetadata'),
        isFalse,
      );
    });
  });

  group('SL-011 BVH failure matrix', () {
    test('missing basis is a structured diagnostic', () async {
      final error = await _captureError(
        () async => BvhImporter.parse(
          fixtureText('bvh_known.bvh'),
          options: const BvhImportOptions(
            radianChannels: true,
            sourceId: 'bad',
          ),
        ),
        code: 'bvh.missing_basis',
      );
      expect(error.diagnostics.single.fieldPath, 'basis');
      expect(error.diagnostics.single.resourceId, 'bad');
      expect(
        error.diagnostics.single.message,
        contains('BvhImportOptions.basis'),
      );
      expect(error.diagnostics.single.remediation, contains('unitScaleMetres'));

      final invalidBasis = await _captureError(
        () async => BvhImporter.parse(
          fixtureText('bvh_known.bvh'),
          options: const BvhImportOptions(
            radianChannels: true,
            sourceId: 'bad',
            basis: SourceBasis(
              rightAxis: '+X',
              upAxis: '+Y',
              forwardAxis: '+Z',
              rightHanded: true,
              unitScaleMetres: 1,
            ),
          ),
        ),
        code: 'source.invalid_basis',
      );
      expect(invalidBasis.diagnostics.single.fieldPath, 'basis');
    });

    test(
      'malformed hierarchy, unsupported channel and motion headers',
      () async {
        Future<SceneLocomotionException> parseFixture(
          String name,
          String code,
        ) {
          return _captureError(
            () async => BvhImporter.parse(
              fixtureText(name),
              options: const BvhImportOptions(
                radianChannels: true,
                sourceId: 'bad',
                basis: _fixtureBasis,
              ),
            ),
            code: code,
          );
        }

        final malformed = await parseFixture(
          'bvh_malformed_hierarchy.bvh',
          'bvh.malformed_hierarchy',
        );
        expect(malformed.diagnostics.single.message, contains('BOGUS'));

        final unsupported = await parseFixture(
          'bvh_unsupported_channel.bvh',
          'bvh.unsupported_channel',
        );
        expect(unsupported.diagnostics.single.message, contains('Wrotation'));
        expect(unsupported.diagnostics.single.nodeId, 'Hips');

        final shortFrame = await parseFixture(
          'bvh_short_frame.bvh',
          'bvh.short_frame',
        );
        expect(shortFrame.diagnostics.single.fieldPath, 'MOTION.frames[1]');
        expect(shortFrame.diagnostics.single.message, contains('5 values'));
        expect(shortFrame.diagnostics.single.message, contains('expected 6'));

        final frameCount = await parseFixture(
          'bvh_frame_count_mismatch.bvh',
          'bvh.invalid_frame_count',
        );
        expect(frameCount.diagnostics.single.fieldPath, 'MOTION.Frames');
        expect(frameCount.diagnostics.single.message, contains('declares 3'));
        expect(
          frameCount.diagnostics.single.message,
          contains('1 frame lines'),
        );

        final missingMotion = await parseFixture(
          'bvh_missing_motion.bvh',
          'bvh.missing_motion',
        );
        expect(missingMotion.diagnostics.single.fieldPath, 'MOTION');

        final invalidTime = await parseFixture(
          'bvh_invalid_frame_time.bvh',
          'bvh.invalid_frame_time',
        );
        expect(invalidTime.diagnostics.single.fieldPath, 'MOTION.FrameTime');
        expect(
          invalidTime.diagnostics.single.message,
          contains('positive finite'),
        );

        final empty = await _captureError(
          () async => BvhImporter.parse(
            '',
            options: const BvhImportOptions(
              radianChannels: true,
              sourceId: 'bad',
              basis: _fixtureBasis,
            ),
          ),
          code: 'bvh.missing_motion',
        );
        expect(empty.diagnostics.single.fieldPath, 'MOTION');

        final badFramesLine = await _captureError(
          () async => BvhImporter.parse(
            '''HIERARCHY
ROOT Hips
{
  OFFSET 0 0 0
  CHANNELS 3 Xposition Yposition Zposition
}
MOTION
NotFrames
Frame Time: 0.1
''',
            options: const BvhImportOptions(
              radianChannels: true,
              sourceId: 'bad',
              basis: _fixtureBasis,
            ),
          ),
          code: 'bvh.malformed_motion',
        );
        expect(badFramesLine.diagnostics.single.fieldPath, 'MOTION.Frames');
      },
    );

    test('nonexistent take is rejected with available take list', () async {
      final error = await _captureError(
        () async => BvhImporter.parse(
          fixtureText('bvh_known.bvh'),
          options: const BvhImportOptions(
            radianChannels: true,
            sourceId: 'bad',
            basis: _fixtureBasis,
            takeNames: <String>['MissingTake'],
          ),
        ),
        code: 'bvh.nonexistent_take',
      );
      expect(error.diagnostics.single.fieldPath, 'takeNames');
      expect(error.diagnostics.single.message, contains('MissingTake'));
      expect(error.diagnostics.single.message, contains('bad'));
    });
  });
}
