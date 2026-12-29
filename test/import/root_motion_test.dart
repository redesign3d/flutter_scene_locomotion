import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_math.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/import/root_motion.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'root_fixtures.dart';

void _expectRecomposeMatches(
  MotionClip original,
  MotionClip extracted,
  SkeletonDefinition skeleton, {
  required int rootIndex,
  double maxPositionError = 0.002,
  double maxRotationDegrees = 0.5,
}) {
  final rootTrack = extracted.rootTrack;
  expect(rootTrack, isNotNull);
  final sampler = ClipSampler(original, skeleton: skeleton);
  final originalComponent = PoseBuffer(skeleton);
  final extractedLocal = PoseBuffer(skeleton);
  final extractedComponent = PoseBuffer(skeleton);
  final extractedSampler = ClipSampler(extracted, skeleton: skeleton);
  final subtree = <int>{};
  void collect(int joint) {
    subtree.add(joint);
    for (final child in skeleton[joint].children) {
      collect(child);
    }
  }

  collect(rootIndex);
  final samples = <double>[
    for (var i = 0; i <= 60; i++) i * original.duration / 60,
  ];
  var worstPosition = 0.0;
  var worstRotation = 0.0;
  for (final time in samples) {
    sampler.sampleAt(originalComponent, time);
    originalComponent.toComponentSpace(originalComponent);
    extractedSampler.sampleAt(extractedLocal, time);
    extractedLocal.toComponentSpace(extractedComponent);
    final trajectory = sampleRootTrackAt(rootTrack!, time);
    for (var j = 0; j < skeleton.jointCount; j++) {
      final originalPosition = jointWorldPosition(originalComponent, j);
      final originalRotation = jointWorldRotation(originalComponent, j);
      final extractedPosition = jointWorldPosition(extractedComponent, j);
      final extractedRotation = jointWorldRotation(extractedComponent, j);
      late List<double> recomposedPosition;
      late List<double> recomposedRotation;
      if (subtree.contains(j)) {
        recomposedPosition = applyRigid(
          trajectory.translation,
          trajectory.rotation,
          extractedPosition,
        );
        recomposedRotation = List<double>.from(
          quatNormalize(quatMultiply(trajectory.rotation, extractedRotation)),
        );
      } else {
        recomposedPosition = extractedPosition;
        recomposedRotation = extractedRotation;
      }
      final positionError = vec3Distance(recomposedPosition, originalPosition);
      final rotationError = angleDegrees(recomposedRotation, originalRotation);
      if (positionError > worstPosition) worstPosition = positionError;
      if (rotationError > worstRotation) worstRotation = rotationError;
    }
  }
  // ignore: avoid_print
  print(
    'RECOMPOSE worstPosition=${worstPosition.toStringAsExponential(4)} '
    'worstRotationDeg=${worstRotation.toStringAsExponential(4)}',
  );
  expect(worstPosition, lessThanOrEqualTo(maxPositionError));
  expect(worstRotation, lessThanOrEqualTo(maxRotationDegrees));
}

void main() {
  group('RootMotionExtractor declared root and policies', () {
    test(
      'declared root extracts planar travel while retaining sway/bounce',
      () {
        final skeleton = buildRootMotionSkeleton();
        final original = buildStraightWalkClip(skeleton: skeleton);
        final result = RootMotionExtractor.extract(
          clip: original,
          skeleton: skeleton,
        );
        expect(result.rootJointIndex, skeleton.indexOfId('root'));
        expect(result.metadata['policy'], 'inPlace');
        expect(result.metadata['rootJointId'], 'root');
        expect(result.metadata['rootJointSource'], 'declaredRoot');
        expect(result.metadata['authority'], 'host');
        expect(result.metadata['rootTrackSpace'], 'delta');
        expect(result.startTranslation, <double>[0, 0, 0]);
        expect(result.startRotation, <double>[0, 0, 0, 1]);
        expect(result.unwrappedYaw, closeTo(0, 1e-12));
        expect(result.cycleDisplacement[0], closeTo(0, 1e-12));
        expect(result.cycleDisplacement[1], closeTo(0, 1e-12));
        expect(
          result.cycleDisplacement[2],
          closeTo(-straightLoopDistance, 1e-9),
        );
        expect(result.diagnostics, isEmpty);

        final clip = result.clip;
        final rootMotion = clip.metadata['rootMotion'];
        expect(rootMotion, isA<Map>());
        final map = rootMotion! as Map;
        expect(map['policy'], 'inPlace');
        expect(map['cycleDisplacement'], isA<List>());
        expect(
          (map['cycleDisplacement']! as List)[2],
          closeTo(-straightLoopDistance, 1e-9),
        );
        expect(clip.rootTrack, isNotNull);
        final rootTrack = clip.rootTrack!;
        expect(rootTrack.jointIndex, skeleton.indexOfId('root'));
        expect(rootTrack.times.length, 31);
        expect(rootTrack.translations[0], 0);
        expect(rootTrack.translations[1], 0);
        expect(rootTrack.translations[2], 0);
        final last = rootTrack.times.length - 1;
        expect(rootTrack.translations[last * 3], closeTo(0, 1e-12));
        expect(rootTrack.translations[last * 3 + 1], closeTo(0, 1e-12));
        expect(
          rootTrack.translations[last * 3 + 2],
          closeTo(-straightLoopDistance, 1e-9),
        );
        for (var i = 0; i < rootTrack.times.length; i++) {
          final q = <double>[
            rootTrack.rotations[i * 4],
            rootTrack.rotations[i * 4 + 1],
            rootTrack.rotations[i * 4 + 2],
            rootTrack.rotations[i * 4 + 3],
          ];
          expect(q[0], closeTo(0, 1e-12));
          expect(q[1], closeTo(0, 1e-12));
          expect(q[2], closeTo(0, 1e-12));
          expect(q[3].abs(), closeTo(1, 1e-12));
        }

        // Root pose is stripped to the start transform (one root authority).
        final rootIndex = skeleton.indexOfId('root')!;
        for (var i = 0; i <= 30; i++) {
          final component = sampleComponentPose(
            clip,
            skeleton,
            i * clip.duration / 30,
          );
          final rootPosition = jointWorldPosition(component, rootIndex);
          expect(rootPosition[0].abs(), lessThan(1e-9));
          expect(rootPosition[1].abs(), lessThan(1e-9));
          expect(rootPosition[2].abs(), lessThan(1e-9));
        }

        // Hips sway/bounce and spine rotation remain in the pose tracks.
        final hipsIndex = skeleton.indexOfId('hips')!;
        final spineIndex = skeleton.indexOfId('spine')!;
        final originalHips = original.tracks.firstWhere(
          (track) =>
              track.jointIndex == hipsIndex &&
              track.channel == MotionChannel.translation,
        );
        final extractedHips = clip.tracks.firstWhere(
          (track) =>
              track.jointIndex == hipsIndex &&
              track.channel == MotionChannel.translation,
        );
        expect(extractedHips.times, originalHips.times);
        for (var i = 0; i < originalHips.values.length; i++) {
          expect(
            extractedHips.values[i],
            closeTo(originalHips.values[i], 1e-12),
          );
        }
        final extractedSpine = clip.tracks.firstWhere(
          (track) =>
              track.jointIndex == spineIndex &&
              track.channel == MotionChannel.rotation,
        );
        final originalSpine = original.tracks.firstWhere(
          (track) =>
              track.jointIndex == spineIndex &&
              track.channel == MotionChannel.rotation,
        );
        for (var i = 0; i < originalSpine.values.length; i++) {
          expect(
            extractedSpine.values[i],
            closeTo(originalSpine.values[i], 1e-12),
          );
        }

        validateMotionClip(clip, skeleton: skeleton);
        _expectRecomposeMatches(original, clip, skeleton, rootIndex: rootIndex);
      },
    );

    test('preserve keeps authored pose and does not create rootTrack', () {
      final skeleton = buildRootMotionSkeleton();
      final original = buildStraightWalkClip(skeleton: skeleton);
      final result = RootMotionExtractor.extract(
        clip: original,
        skeleton: skeleton,
        options: const RootExtractionOptions(policy: RootMotionPolicy.preserve),
      );
      expect(result.clip.rootTrack, isNull);
      expect(result.metadata['policy'], 'preserve');
      expect(result.metadata['authority'], 'pose');
      expect(result.metadata['rootTrackSpace'], 'none');
      expect(result.cycleDisplacement[2], closeTo(-straightLoopDistance, 1e-9));
      expect(result.clip.tracks, same(original.tracks));
      final originalSample = sampleComponentPose(original, skeleton, 0.4);
      final preservedSample = sampleComponentPose(result.clip, skeleton, 0.4);
      for (var j = 0; j < skeleton.jointCount; j++) {
        expect(
          vec3Distance(
            jointWorldPosition(preservedSample, j),
            jointWorldPosition(originalSample, j),
          ),
          lessThan(1e-12),
        );
      }
      // Original clip is immutable and gains no extraction metadata.
      expect(original.metadata.containsKey('rootMotion'), isFalse);
      expect(original.rootTrack, isNull);
    });

    test('exportedDelta exposes rootTrack as authoritative delta', () {
      final skeleton = buildRootMotionSkeleton();
      final original = buildStraightWalkClip(skeleton: skeleton);
      final result = RootMotionExtractor.extract(
        clip: original,
        skeleton: skeleton,
        options: const RootExtractionOptions(
          policy: RootMotionPolicy.exportedDelta,
        ),
      );
      expect(result.metadata['policy'], 'exportedDelta');
      expect(result.metadata['authority'], 'rootTrack');
      expect(result.clip.rootTrack, isNotNull);
      final track = result.clip.rootTrack!;
      final last = track.times.length - 1;
      expect(
        track.translations[last * 3 + 2],
        closeTo(-straightLoopDistance, 1e-9),
      );
      final rootComponent = sampleComponentPose(result.clip, skeleton, 0.5);
      expect(
        jointWorldPosition(rootComponent, skeleton.indexOfId('root')!)[2].abs(),
        lessThan(1e-9),
      );
      _expectRecomposeMatches(
        original,
        result.clip,
        skeleton,
        rootIndex: skeleton.indexOfId('root')!,
      );
    });
  });

  group('RootMotionExtractor hips fallback and axes', () {
    test('explicit hips fallback keeps lateral weight shift and bounce', () {
      final skeleton = buildHipsFallbackSkeleton();
      final original = buildHipsFallbackWalkClip(skeleton: skeleton);
      final hipsIndex = skeleton.indexOfId('hips')!;
      final result = RootMotionExtractor.extract(
        clip: original,
        skeleton: skeleton,
        options: const RootExtractionOptions(
          hipsJointId: 'hips',
          policy: RootMotionPolicy.exportedDelta,
          extractPlanar: true,
          extractVertical: false,
          extractYaw: false,
          keepLateralWeightShift: true,
        ),
      );
      expect(
        result.diagnostics.map((d) => d.code),
        contains('rootMotion.hips_fallback'),
      );
      expect(result.rootJointIndex, hipsIndex);
      expect(result.metadata['rootJointSource'], 'explicitHipsFallback');
      expect(result.metadata['rootJointId'], 'hips');
      expect(result.startTranslation, <double>[0, 0.95, 0]);
      final rootTrack = result.clip.rootTrack!;
      expect(rootTrack.jointIndex, hipsIndex);
      var maxPlanarX = 0.0;
      var maxVertical = 0.0;
      for (var i = 0; i < rootTrack.times.length; i++) {
        final x = rootTrack.translations[i * 3].abs();
        final y = rootTrack.translations[i * 3 + 1].abs();
        if (x > maxPlanarX) maxPlanarX = x;
        if (y > maxVertical) maxVertical = y;
      }
      expect(maxPlanarX, lessThan(1e-9));
      expect(maxVertical, lessThan(1e-9));
      final last = rootTrack.times.length - 1;
      expect(
        rootTrack.translations[last * 3 + 2],
        closeTo(-straightLoopDistance, 1e-9),
      );
      // Lateral sway and vertical bounce remain in the hips pose.
      final hipsTrack = result.clip.tracks.firstWhere(
        (track) =>
            track.jointIndex == hipsIndex &&
            track.channel == MotionChannel.translation,
      );
      var swayMin = double.infinity;
      var swayMax = -double.infinity;
      var yMin = double.infinity;
      var yMax = -double.infinity;
      for (var k = 0; k < hipsTrack.times.length; k++) {
        final x = hipsTrack.values[k * 3];
        final y = hipsTrack.values[k * 3 + 1];
        final z = hipsTrack.values[k * 3 + 2];
        if (x < swayMin) swayMin = x;
        if (x > swayMax) swayMax = x;
        if (y < yMin) yMin = y;
        if (y > yMax) yMax = y;
        expect(z.abs(), lessThan(1e-9));
      }
      expect(swayMax - swayMin, greaterThan(0.06));
      expect(yMax - yMin, greaterThan(0.04));
      // One root authority: the static armature root stays untouched.
      final armatureIndex = skeleton.indexOfId('armature')!;
      final armatureComponent = sampleComponentPose(result.clip, skeleton, 0.5);
      expect(jointWorldPosition(armatureComponent, armatureIndex), <double>[
        0,
        0,
        0,
      ]);
      expect(
        result.clip.tracks.where((t) => t.jointIndex == armatureIndex),
        isEmpty,
      );
      validateMotionClip(result.clip, skeleton: skeleton);
      _expectRecomposeMatches(
        original,
        result.clip,
        skeleton,
        rootIndex: hipsIndex,
      );
    });

    test('keepLateralWeightShift=false extracts lateral travel', () {
      final skeleton = buildHipsFallbackSkeleton();
      final original = buildHipsFallbackWalkClip(skeleton: skeleton);
      final result = RootMotionExtractor.extract(
        clip: original,
        skeleton: skeleton,
        options: const RootExtractionOptions(
          hipsJointId: 'hips',
          policy: RootMotionPolicy.exportedDelta,
          extractPlanar: true,
          extractVertical: false,
          extractYaw: false,
          keepLateralWeightShift: false,
        ),
      );
      final rootTrack = result.clip.rootTrack!;
      final originalHips = original.tracks.firstWhere(
        (track) =>
            track.jointIndex == skeleton.indexOfId('hips') &&
            track.channel == MotionChannel.translation,
      );
      var maxRootX = 0.0;
      for (var i = 0; i < rootTrack.times.length; i++) {
        final t = rootTrack.times[i];
        final originalFrame = (t * 30).round();
        expect(
          rootTrack.translations[i * 3],
          closeTo(originalHips.values[originalFrame * 3], 1e-9),
        );
        if (rootTrack.translations[i * 3].abs() > maxRootX) {
          maxRootX = rootTrack.translations[i * 3].abs();
        }
      }
      expect(maxRootX, greaterThan(0.03));
      final hipsComponent = sampleComponentPose(result.clip, skeleton, 0.25);
      final hipsPos = jointWorldPosition(
        hipsComponent,
        skeleton.indexOfId('hips')!,
      );
      // Only rest height and residual bounce remain (no lateral sway).
      expect(hipsPos[0].abs(), lessThan(1e-6));
      expect(hipsPos[1], closeTo(0.95, 1e-6));
    });

    test(
      'extractVertical captures bounce while planar-only keeps it in pose',
      () {
        final skeleton = buildHipsFallbackSkeleton();
        final original = buildHipsFallbackWalkClip(skeleton: skeleton);
        final vertical = RootMotionExtractor.extract(
          clip: original,
          skeleton: skeleton,
          options: const RootExtractionOptions(
            hipsJointId: 'hips',
            policy: RootMotionPolicy.exportedDelta,
            extractPlanar: true,
            extractVertical: true,
            extractYaw: false,
          ),
        );
        final track = vertical.clip.rootTrack!;
        var maxY = 0.0;
        for (var i = 0; i < track.times.length; i++) {
          final y = track.translations[i * 3 + 1].abs();
          if (y > maxY) maxY = y;
        }
        expect(maxY, closeTo(0.025, 0.001));
        final hipsTrack = vertical.clip.tracks.firstWhere(
          (t) =>
              t.jointIndex == skeleton.indexOfId('hips') &&
              t.channel == MotionChannel.translation,
        );
        for (var k = 0; k < hipsTrack.times.length; k++) {
          expect(hipsTrack.values[k * 3 + 1], closeTo(0.95, 1e-9));
        }
      },
    );
  });

  group('RootMotionExtractor integration and turning', () {
    test('100 straight 1.77 m cycles integrate to 177 m within 1 cm', () {
      final skeleton = buildRootMotionSkeleton();
      final original = buildStraightWalkClip(skeleton: skeleton);
      final result = RootMotionExtractor.extract(
        clip: original,
        skeleton: skeleton,
        options: const RootExtractionOptions(
          policy: RootMotionPolicy.exportedDelta,
        ),
      );
      final track = result.clip.rootTrack!;
      final last = track.times.length - 1;
      final cycleTranslation = <double>[
        track.translations[last * 3] - track.translations[0],
        track.translations[last * 3 + 1] - track.translations[1],
        track.translations[last * 3 + 2] - track.translations[2],
      ];
      final cycleRotation = quatNormalize(
        quatMultiply(
          <double>[
            track.rotations[last * 4],
            track.rotations[last * 4 + 1],
            track.rotations[last * 4 + 2],
            track.rotations[last * 4 + 3],
          ],
          quatConjugate(<double>[
            track.rotations[0],
            track.rotations[1],
            track.rotations[2],
            track.rotations[3],
          ]),
        ),
      );
      expect(cycleTranslation[0], closeTo(0, 1e-9));
      expect(cycleTranslation[1], closeTo(0, 1e-9));
      expect(cycleTranslation[2], closeTo(-straightLoopDistance, 1e-9));
      expect(
        angleDegrees(cycleRotation, const <double>[0, 0, 0, 1]),
        lessThan(1e-9),
      );
      var actorTranslation = <double>[0, 0, 0];
      var actorRotation = <double>[0, 0, 0, 1];
      for (var cycle = 0; cycle < 100; cycle++) {
        final composed = composeRigidTransforms(
          actorTranslation,
          actorRotation,
          cycleTranslation,
          cycleRotation,
        );
        actorTranslation = composed.translation;
        actorRotation = composed.rotation;
      }
      expect(actorTranslation[0].abs(), lessThan(1e-9));
      expect(actorTranslation[1].abs(), lessThan(1e-9));
      final distance = actorTranslation[2].abs();
      // ignore: avoid_print
      print('INTEGRATE_100 distance=${distance.toStringAsFixed(6)}');
      expect((distance - 177.0).abs(), lessThanOrEqualTo(0.01));
      expect(result.cycleDisplacement[2], closeTo(cycleTranslation[2], 1e-9));
    });

    test('turning loop composes direction changes in the local frame', () {
      final skeleton = buildRootMotionSkeleton();
      final original = buildTurningLoopClip(skeleton: skeleton);
      final result = RootMotionExtractor.extract(
        clip: original,
        skeleton: skeleton,
        options: const RootExtractionOptions(
          policy: RootMotionPolicy.exportedDelta,
          extractPlanar: true,
          extractVertical: false,
          extractYaw: true,
          keepLateralWeightShift: false,
        ),
      );
      expect(result.unwrappedYaw, closeTo(math.pi / 2, 1e-9));
      expect(result.cycleDisplacement[0], closeTo(1.0, 1e-9));
      expect(result.cycleDisplacement[1], closeTo(0, 1e-9));
      expect(result.cycleDisplacement[2], closeTo(-1.0, 1e-9));
      final track = result.clip.rootTrack!;
      final last = track.times.length - 1;
      final endRotation = quatNormalize(<double>[
        track.rotations[last * 4],
        track.rotations[last * 4 + 1],
        track.rotations[last * 4 + 2],
        track.rotations[last * 4 + 3],
      ]);
      final expectedEnd = quatFromAxisAngle(const <double>[
        0,
        1,
        0,
      ], -math.pi / 2);
      expect(angleDegrees(endRotation, expectedEnd), lessThan(1e-6));
      // Pose root is in-place after yaw extraction.
      final rootIndex = skeleton.indexOfId('root')!;
      for (final time in <double>[0, 0.5, 1.0, 1.5, 2.0]) {
        final component = sampleComponentPose(result.clip, skeleton, time);
        final position = jointWorldPosition(component, rootIndex);
        expect(vec3Distance(position, const <double>[0, 0, 0]), lessThan(1e-9));
        expect(
          angleDegrees(jointWorldRotation(component, rootIndex), const <double>[
            0,
            0,
            0,
            1,
          ]),
          lessThan(1e-6),
        );
      }
      // Compose four 90-degree cycles: returns to origin on a circle.
      final cycleTranslation = <double>[
        track.translations[last * 3],
        track.translations[last * 3 + 1],
        track.translations[last * 3 + 2],
      ];
      final cycleRotation = endRotation;
      var actorTranslation = <double>[0, 0, 0];
      var actorRotation = <double>[0, 0, 0, 1];
      final expectedPositions = <List<double>>[
        <double>[1, 0, -1],
        <double>[2, 0, 0],
        <double>[1, 0, 1],
        <double>[0, 0, 0],
      ];
      for (var cycle = 0; cycle < 4; cycle++) {
        final composed = composeRigidTransforms(
          actorTranslation,
          actorRotation,
          cycleTranslation,
          cycleRotation,
        );
        actorTranslation = composed.translation;
        actorRotation = composed.rotation;
        expect(
          vec3Distance(actorTranslation, expectedPositions[cycle]),
          lessThan(0.001),
          reason: 'cycle ${cycle + 1} position $actorTranslation',
        );
      }
      // Without applying yaw in the actor local frame the path diverges.
      var naiveTranslation = <double>[0, 0, 0];
      for (var cycle = 0; cycle < 4; cycle++) {
        naiveTranslation = <double>[
          naiveTranslation[0] + cycleTranslation[0],
          naiveTranslation[1] + cycleTranslation[1],
          naiveTranslation[2] + cycleTranslation[2],
        ];
      }
      expect(
        vec3Distance(naiveTranslation, const <double>[0, 0, 0]),
        greaterThan(5.0),
      );
      _expectRecomposeMatches(
        original,
        result.clip,
        skeleton,
        rootIndex: rootIndex,
      );
    });

    test('turning about an offset start keeps the pose in its own frame', () {
      final skeleton = buildRootMotionSkeleton();
      final clip = buildTurningLoopClip(skeleton: skeleton);
      final root = skeleton.indexOfId('root')!;
      const start = <double>[1.2, 0, -0.7];
      for (final retainSway in [false, true]) {
        RootMotionResult extract(List<double> offset) =>
            RootMotionExtractor.extract(
              clip: clip,
              skeleton: skeleton,
              options: RootExtractionOptions(
                policy: RootMotionPolicy.exportedDelta,
                extractPlanar: true,
                extractYaw: true,
                keepLateralWeightShift: retainSway,
                planarStartTransform: offset,
              ),
            );
        final origin = extract(const []);
        final shifted = extract(start);
        // After a quarter turn, (x, z) maps to (-z, x).
        final delta = origin.cycleDisplacement;
        expect(
          shifted.cycleDisplacement[0],
          closeTo(delta[0] + start[0] + start[2], 1e-9),
        );
        expect(
          shifted.cycleDisplacement[2],
          closeTo(delta[2] + start[2] - start[0], 1e-9),
        );
        for (final t in [0.0, clip.duration / 2, clip.duration]) {
          final a = sampleComponentPose(origin.clip, skeleton, t);
          final b = sampleComponentPose(shifted.clip, skeleton, t);
          final p = jointWorldPosition(a, root);
          final q = jointWorldPosition(b, root);
          expect(q[0] - p[0], closeTo(start[0], 1e-9));
          expect(q[2] - p[2], closeTo(start[2], 1e-9));
        }
      }
    });

    test('extractYaw=false keeps root yaw in pose and identity rootTrack', () {
      final skeleton = buildRootMotionSkeleton();
      final original = buildTurningLoopClip(skeleton: skeleton);
      final result = RootMotionExtractor.extract(
        clip: original,
        skeleton: skeleton,
        options: const RootExtractionOptions(
          policy: RootMotionPolicy.exportedDelta,
          extractPlanar: true,
          extractYaw: false,
          keepLateralWeightShift: false,
        ),
      );
      expect(result.unwrappedYaw, closeTo(math.pi / 2, 1e-9));
      final track = result.clip.rootTrack!;
      for (var i = 0; i < track.times.length; i++) {
        final rotation = <double>[
          track.rotations[i * 4],
          track.rotations[i * 4 + 1],
          track.rotations[i * 4 + 2],
          track.rotations[i * 4 + 3],
        ];
        expect(
          angleDegrees(rotation, const <double>[0, 0, 0, 1]),
          lessThan(1e-9),
        );
      }
      final endOriginal = sampleComponentPose(original, skeleton, 2.0);
      final endExtracted = sampleComponentPose(result.clip, skeleton, 2.0);
      final rootIndex = skeleton.indexOfId('root')!;
      expect(
        angleDegrees(
          jointWorldRotation(endExtracted, rootIndex),
          jointWorldRotation(endOriginal, rootIndex),
        ),
        lessThan(1e-9),
      );
      _expectRecomposeMatches(
        original,
        result.clip,
        skeleton,
        rootIndex: rootIndex,
      );
    });

    test('jump retains exactly the requested vertical authority', () {
      final skeleton = buildRootMotionSkeleton();
      final original = buildJumpClip(skeleton: skeleton);
      final rootIndex = skeleton.indexOfId('root')!;
      final vertical = RootMotionExtractor.extract(
        clip: original,
        skeleton: skeleton,
        options: const RootExtractionOptions(
          policy: RootMotionPolicy.exportedDelta,
          extractPlanar: true,
          extractVertical: true,
          extractYaw: false,
        ),
      );
      final vTrack = vertical.clip.rootTrack!;
      var peakY = 0.0;
      for (var i = 0; i < vTrack.times.length; i++) {
        final y = vTrack.translations[i * 3 + 1];
        if (y > peakY) peakY = y;
      }
      expect(peakY, closeTo(0.8, 1e-6));
      expect(vertical.cycleDisplacement[1], closeTo(0, 1e-9));
      final vRootTrack = vertical.clip.tracks.firstWhere(
        (t) =>
            t.jointIndex == rootIndex && t.channel == MotionChannel.translation,
      );
      for (var i = 0; i < vRootTrack.values.length; i++) {
        expect(vRootTrack.values[i].abs(), lessThan(1e-9));
      }
      _expectRecomposeMatches(
        original,
        vertical.clip,
        skeleton,
        rootIndex: rootIndex,
      );

      final planarOnly = RootMotionExtractor.extract(
        clip: original,
        skeleton: skeleton,
        options: const RootExtractionOptions(
          policy: RootMotionPolicy.exportedDelta,
          extractPlanar: true,
          extractVertical: false,
          extractYaw: false,
        ),
      );
      final pTrack = planarOnly.clip.rootTrack!;
      for (var i = 0; i < pTrack.times.length; i++) {
        expect(pTrack.translations[i * 3 + 1].abs(), lessThan(1e-12));
      }
      final pRoot = planarOnly.clip.tracks.firstWhere(
        (t) =>
            t.jointIndex == rootIndex && t.channel == MotionChannel.translation,
      );
      final originalRoot = original.tracks.firstWhere(
        (t) =>
            t.jointIndex == rootIndex && t.channel == MotionChannel.translation,
      );
      expect(pRoot.values[1], closeTo(0, 1e-9));
      expect(
        pRoot.values[(pRoot.values.length ~/ 2) ~/ 3 * 3 + 1],
        closeTo(
          originalRoot.values[(originalRoot.values.length ~/ 2) ~/ 3 * 3 + 1],
          1e-9,
        ),
      );
      _expectRecomposeMatches(
        original,
        planarOnly.clip,
        skeleton,
        rootIndex: rootIndex,
      );
    });
  });

  group('RootMotionExtractor validation and start transform', () {
    test(
      'unknown joint references and invalid start transform are rejected',
      () {
        final skeleton = buildRootMotionSkeleton();
        final clip = buildStraightWalkClip(skeleton: skeleton);
        expect(
          () => RootMotionExtractor.extract(
            clip: clip,
            skeleton: skeleton,
            options: const RootExtractionOptions(rootJointId: 'missing'),
          ),
          throwsA(
            isA<SceneLocomotionException>().having(
              (e) => e.diagnostics.single.code,
              'code',
              'rootMotion.unknown_root_joint',
            ),
          ),
        );
        expect(
          () => RootMotionExtractor.extract(
            clip: clip,
            skeleton: skeleton,
            options: const RootExtractionOptions(hipsJointId: 'missing'),
          ),
          throwsA(
            isA<SceneLocomotionException>().having(
              (e) => e.diagnostics.single.code,
              'code',
              'rootMotion.unknown_hips_joint',
            ),
          ),
        );
        expect(
          () => RootMotionExtractor.extract(
            clip: clip,
            skeleton: skeleton,
            options: const RootExtractionOptions(
              planarStartTransform: <double>[1, 2],
            ),
          ),
          throwsA(
            isA<SceneLocomotionException>().having(
              (e) => e.diagnostics.single.code,
              'code',
              'rootMotion.invalid_start_transform',
            ),
          ),
        );
      },
    );

    test('planarStartTransform overrides the output start position', () {
      final skeleton = buildRootMotionSkeleton();
      final original = buildStraightWalkClip(skeleton: skeleton);
      final result = RootMotionExtractor.extract(
        clip: original,
        skeleton: skeleton,
        options: const RootExtractionOptions(
          policy: RootMotionPolicy.exportedDelta,
          planarStartTransform: <double>[2, 0, 3],
        ),
      );
      expect(result.startTranslation, <double>[2, 0, 3]);
      expect(result.cycleDisplacement[2], closeTo(-straightLoopDistance, 1e-9));
      final rootIndex = skeleton.indexOfId('root')!;
      final start = sampleComponentPose(result.clip, skeleton, 0);
      expect(jointWorldPosition(start, rootIndex), <double>[2, 0, 3]);
      final rootTrack = result.clip.rootTrack!;
      final last = rootTrack.times.length - 1;
      expect(
        rootTrack.translations[last * 3 + 2],
        closeTo(-straightLoopDistance, 1e-9),
      );
    });

    test('ambiguous multi-root rigs require explicit root selection', () {
      final skeleton = SkeletonDefinition.build(
        joints: const <SkeletonJointInput>[
          SkeletonJointInput(
            id: 'first',
            name: 'First',
            path: 'First',
            restTranslation: <double>[0, 0, 0],
            restRotation: <double>[0, 0, 0, 1],
            restScale: <double>[1, 1, 1],
          ),
          SkeletonJointInput(
            id: 'second',
            name: 'Second',
            path: 'Second',
            restTranslation: <double>[0, 0, 0.5],
            restRotation: <double>[0, 0, 0, 1],
            restScale: <double>[1, 1, 1],
          ),
        ],
      );
      final clip = MotionClip(
        id: 'multi_root',
        skeletonFingerprint: skeleton.fingerprint,
        duration: 0.5,
        tracks: <MotionTrack>[
          MotionTrack(
            jointIndex: 0,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: Float64List.fromList(<double>[0, 0.5]),
            values: Float64List.fromList(<double>[0, 0, 0, 0, 0, -0.5]),
          ),
        ],
      );
      expect(
        () => RootMotionExtractor.extract(clip: clip, skeleton: skeleton),
        throwsA(
          isA<SceneLocomotionException>().having(
            (e) => e.diagnostics.single.code,
            'code',
            'rootMotion.missing_root_joint',
          ),
        ),
      );
      final result = RootMotionExtractor.extract(
        clip: clip,
        skeleton: skeleton,
        options: const RootExtractionOptions(rootJointId: 'first'),
      );
      expect(result.rootJointIndex, 0);
      expect(result.cycleDisplacement[2], closeTo(-0.5, 1e-12));
    });

    test('multiple declared root nodes report ambiguous_root_joint', () {
      final skeleton = SkeletonDefinition.build(
        joints: const <SkeletonJointInput>[
          SkeletonJointInput(
            id: 'root_a',
            name: 'Root',
            path: 'RootA',
            tags: <String>['root'],
            restTranslation: <double>[0, 0, 0],
            restRotation: <double>[0, 0, 0, 1],
            restScale: <double>[1, 1, 1],
          ),
          SkeletonJointInput(
            id: 'root_b',
            name: 'RootB',
            path: 'RootB',
            tags: <String>['root'],
            restTranslation: <double>[0, 0, 0.5],
            restRotation: <double>[0, 0, 0, 1],
            restScale: <double>[1, 1, 1],
          ),
        ],
      );
      final clip = MotionClip(
        id: 'ambiguous_root',
        skeletonFingerprint: skeleton.fingerprint,
        duration: 0.5,
        tracks: <MotionTrack>[
          MotionTrack(
            jointIndex: 0,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: Float64List.fromList(<double>[0, 0.5]),
            values: Float64List.fromList(<double>[0, 0, 0, 0, 0, -0.5]),
          ),
        ],
      );
      expect(
        () => RootMotionExtractor.extract(clip: clip, skeleton: skeleton),
        throwsA(
          isA<SceneLocomotionException>().having(
            (e) => e.diagnostics.single.code,
            'code',
            'rootMotion.ambiguous_root_joint',
          ),
        ),
      );
      final explicit = RootMotionExtractor.extract(
        clip: clip,
        skeleton: skeleton,
        options: const RootExtractionOptions(rootJointId: 'root_b'),
      );
      expect(explicit.rootJointIndex, 1);
      expect(explicit.cycleDisplacement[2], closeTo(0, 1e-12));
    });
  });
}
