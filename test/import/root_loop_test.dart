import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_math.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/import/loop_repair.dart';
import 'package:flutter_scene_locomotion/src/import/root_motion.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'root_fixtures.dart';

MotionTrack _findTrack(MotionClip clip, int jointIndex, MotionChannel channel) {
  return clip.tracks.firstWhere(
    (track) => track.jointIndex == jointIndex && track.channel == channel,
  );
}

MotionClip _replaceTrackValues(
  MotionClip clip,
  int jointIndex,
  MotionChannel channel,
  List<double> values, {
  Map<String, Object?>? metadata,
}) {
  final tracks = <MotionTrack>[];
  for (final track in clip.tracks) {
    if (track.jointIndex == jointIndex && track.channel == channel) {
      tracks.add(
        MotionTrack(
          jointIndex: track.jointIndex,
          channel: track.channel,
          interpolation: track.interpolation,
          times: track.times,
          values: Float64List.fromList(values),
        ),
      );
    } else {
      tracks.add(track);
    }
  }
  return MotionClip(
    id: clip.id,
    skeletonFingerprint: clip.skeletonFingerprint,
    duration: clip.duration,
    tracks: List<MotionTrack>.unmodifiable(tracks),
    curves: clip.curves,
    markers: clip.markers,
    contactWindows: clip.contactWindows,
    rootTrack: clip.rootTrack,
    metadata: metadata == null
        ? clip.metadata
        : Map<String, Object?>.unmodifiable(metadata),
  );
}

List<double> _copyValues(Float64List source) => List<double>.of(source);

MotionClip _copyWithMetadata(MotionClip clip, Map<String, Object?> metadata) {
  return MotionClip(
    id: clip.id,
    skeletonFingerprint: clip.skeletonFingerprint,
    duration: clip.duration,
    tracks: clip.tracks,
    curves: clip.curves,
    markers: clip.markers,
    contactWindows: clip.contactWindows,
    rootTrack: clip.rootTrack,
    metadata: Map<String, Object?>.unmodifiable(metadata),
  );
}

void _expectPosesClose(
  MotionClip a,
  double timeA,
  MotionClip b,
  double timeB,
  SkeletonDefinition skeleton, {
  double positionTolerance = 1e-9,
  double rotationToleranceDegrees = 1e-4,
  String label = 'pose',
}) {
  final componentA = sampleComponentPose(a, skeleton, timeA);
  final componentB = sampleComponentPose(b, skeleton, timeB);
  for (var j = 0; j < skeleton.jointCount; j++) {
    final posError = vec3Distance(
      jointWorldPosition(componentA, j),
      jointWorldPosition(componentB, j),
    );
    final rotError = angleDegrees(
      jointWorldRotation(componentA, j),
      jointWorldRotation(componentB, j),
    );
    expect(
      posError,
      lessThanOrEqualTo(positionTolerance),
      reason: '$label joint $j (${skeleton[j].id}) position error $posError',
    );
    expect(
      rotError,
      lessThanOrEqualTo(rotationToleranceDegrees),
      reason: '$label joint $j (${skeleton[j].id}) rotation error $rotError',
    );
  }
}

double _sampleCurve(MotionClip clip, String id, double time) {
  final sampler = ClipSampler(clip);
  final curve = clip.curves.firstWhere((c) => c.id == id);
  return sampler.sampleCurve(curve, time);
}

RootMotionResult _extractedStraight(SkeletonDefinition skeleton, {String? id}) {
  final original = buildStraightWalkClip(
    skeleton: skeleton,
    id: id ?? 'walk_straight_177',
  );
  return RootMotionExtractor.extract(
    clip: original,
    skeleton: skeleton,
    options: const RootExtractionOptions(
      policy: RootMotionPolicy.inPlace,
      extractPlanar: true,
      extractVertical: false,
      extractYaw: false,
    ),
  );
}

void main() {
  group('MotionClipTrimmer trim by seconds and frames', () {
    test('seconds trim preserves exact boundary samples and metadata', () {
      final skeleton = buildRootMotionSkeleton();
      final extracted = _extractedStraight(skeleton).clip;
      final trimmed = MotionClipTrimmer.trim(
        clip: extracted,
        options: const TrimOptions(startSeconds: 0.25, endSeconds: 0.75),
        skeleton: skeleton,
      );
      expect(trimmed.duration, closeTo(0.5, 1e-12));
      expect(trimmed.id, extracted.id);
      expect(trimmed.skeletonFingerprint, extracted.skeletonFingerprint);
      _expectPosesClose(
        trimmed,
        0,
        extracted,
        0.25,
        skeleton,
        label: 'trim start boundary',
      );
      _expectPosesClose(
        trimmed,
        0.5,
        extracted,
        0.75,
        skeleton,
        label: 'trim end boundary',
      );
      _expectPosesClose(
        trimmed,
        0.1,
        extracted,
        0.35,
        skeleton,
        label: 'trim interior',
      );
      // Curves preserve boundary and interior samples.
      expect(
        _sampleCurve(trimmed, 'speedScale', 0),
        closeTo(_sampleCurve(extracted, 'speedScale', 0.25), 1e-12),
      );
      expect(
        _sampleCurve(trimmed, 'speedScale', 0.5),
        closeTo(_sampleCurve(extracted, 'speedScale', 0.75), 1e-12),
      );
      expect(
        _sampleCurve(trimmed, 'speedScale', 0.1),
        closeTo(_sampleCurve(extracted, 'speedScale', 0.35), 1e-12),
      );
      // Root delta trajectory is preserved and rebased to the new start.
      final oldStart = sampleRootTrackAt(extracted.rootTrack!, 0.25);
      final newStart = sampleRootTrackAt(trimmed.rootTrack!, 0);
      expect(newStart.translation, <double>[0, 0, 0]);
      expect(
        angleDegrees(newStart.rotation, const <double>[0, 0, 0, 1]),
        lessThan(1e-9),
      );
      final oldDelta = sampleRootTrackAt(extracted.rootTrack!, 0.35);
      final newDelta = sampleRootTrackAt(trimmed.rootTrack!, 0.1);
      final expected = composeRigidTransforms(
        oldStart.translation,
        oldStart.rotation,
        newDelta.translation,
        newDelta.rotation,
      );
      expect(
        vec3Distance(expected.translation, oldDelta.translation),
        lessThan(1e-9),
      );
      expect(
        angleDegrees(expected.rotation, oldDelta.rotation),
        lessThan(1e-9),
      );
      final oldEnd = sampleRootTrackAt(extracted.rootTrack!, 0.75);
      final newEnd = sampleRootTrackAt(trimmed.rootTrack!, 0.5);
      final expectedEnd = composeRigidTransforms(
        oldStart.translation,
        oldStart.rotation,
        newEnd.translation,
        newEnd.rotation,
      );
      expect(
        vec3Distance(expectedEnd.translation, oldEnd.translation),
        lessThan(1e-9),
      );
      expect(newEnd.translation[2], closeTo(-0.5 * straightLoopDistance, 1e-9));
      // Events preserved at shifted times.
      expect(trimmed.markers.length, 3);
      expect(trimmed.markers.map((m) => m.id).toList(), <String>[
        'contact_left',
        'contact_right',
        'mid_left',
      ]);
      expect(trimmed.markers[0].time, closeTo(0, 1e-12));
      expect(trimmed.markers[1].time, closeTo(0.5, 1e-12));
      expect(trimmed.markers[2].time, closeTo(0.25, 1e-12));
      expect(trimmed.markers[0].metadata['event'], 'touchdown');
      // Contact windows clipped to the trim range.
      expect(trimmed.contactWindows.length, 2);
      expect(trimmed.contactWindows[0].id, 'left_stance');
      expect(trimmed.contactWindows[0].startTime, closeTo(0, 1e-12));
      expect(trimmed.contactWindows[0].endTime, closeTo(0.25, 1e-12));
      expect(trimmed.contactWindows[1].id, 'right_stance');
      expect(trimmed.contactWindows[1].startTime, closeTo(0.45, 1e-12));
      expect(trimmed.contactWindows[1].endTime, closeTo(0.5, 1e-12));
      expect(trimmed.contactWindows[0].loaded, isTrue);
      expect(trimmed.metadata['trim'], isA<Map>());
      expect((trimmed.metadata['trim']! as Map)['startSeconds'], 0.25);
      expect(trimmed.metadata['trim'], isA<Map>());
      // Original clip is untouched.
      expect(extracted.duration, straightLoopDuration);
      expect(extracted.markers.length, 3);
      validateMotionClip(trimmed, skeleton: skeleton);
    });

    test(
      'frame trim uses inclusive/exclusive end and drops outside events',
      () {
        final skeleton = buildRootMotionSkeleton();
        final extracted = _extractedStraight(skeleton).clip;
        final inclusive = MotionClipTrimmer.trim(
          clip: extracted,
          options: const TrimOptions(
            startFrame: 6,
            endFrame: 21,
            sourceFps: 30,
            sourceFrameInclusiveEnd: true,
          ),
          skeleton: skeleton,
        );
        expect(inclusive.duration, closeTo(0.5, 1e-12));
        _expectPosesClose(
          inclusive,
          0,
          extracted,
          0.2,
          skeleton,
          label: 'inclusive frame start',
        );
        _expectPosesClose(
          inclusive,
          inclusive.duration,
          extracted,
          0.7,
          skeleton,
          label: 'inclusive frame end',
        );
        final exclusive = MotionClipTrimmer.trim(
          clip: extracted,
          options: const TrimOptions(
            startFrame: 6,
            endFrame: 21,
            sourceFps: 30,
            sourceFrameInclusiveEnd: false,
          ),
          skeleton: skeleton,
        );
        expect(exclusive.duration, closeTo(20 / 30 - 6 / 30, 1e-12));
        _expectPosesClose(
          exclusive,
          exclusive.duration,
          extracted,
          20 / 30,
          skeleton,
          label: 'exclusive frame end',
        );
        // Metadata source fps fallback works when sourceFps is omitted.
        final fallback = MotionClipTrimmer.trim(
          clip: extracted,
          options: const TrimOptions(startFrame: 6, endFrame: 21),
          skeleton: skeleton,
        );
        expect(fallback.duration, closeTo(0.5, 1e-12));

        final middle = MotionClipTrimmer.trim(
          clip: extracted,
          options: const TrimOptions(startSeconds: 0.4, endSeconds: 0.6),
          skeleton: skeleton,
        );
        expect(middle.markers.map((m) => m.id).toList(), <String>['mid_left']);
        expect(middle.markers.single.time, closeTo(0.1, 1e-12));
        expect(middle.contactWindows.length, 1);
        expect(middle.contactWindows.single.id, 'left_stance');
        expect(middle.contactWindows.single.startTime, closeTo(0, 1e-12));
        expect(middle.contactWindows.single.endTime, closeTo(0.1, 1e-12));
        // Marker exactly at a boundary is preserved at time 0.
        final boundary = MotionClipTrimmer.trim(
          clip: extracted,
          options: const TrimOptions(startSeconds: 0.25, endSeconds: 0.5),
          skeleton: skeleton,
        );
        expect(boundary.markers.first.id, 'contact_left');
        expect(boundary.markers.first.time, closeTo(0, 1e-12));
        expect(boundary.markers.last.id, 'mid_left');
        expect(boundary.markers.last.time, closeTo(0.25, 1e-12));
      },
    );

    test('invalid or ambiguous trim options throw structured diagnostics', () {
      final skeleton = buildRootMotionSkeleton();
      final extracted = _extractedStraight(skeleton).clip;
      expect(
        () => MotionClipTrimmer.trim(
          clip: extracted,
          options: const TrimOptions(
            startSeconds: 0.1,
            startFrame: 3,
            sourceFps: 30,
          ),
          skeleton: skeleton,
        ),
        throwsA(
          isA<SceneLocomotionException>().having(
            (e) => e.diagnostics.single.code,
            'code',
            'trim.ambiguous_start',
          ),
        ),
      );
      expect(
        () => MotionClipTrimmer.trim(
          clip: extracted,
          options: const TrimOptions(endSeconds: 2.0),
          skeleton: skeleton,
        ),
        throwsA(
          isA<SceneLocomotionException>().having(
            (e) => e.diagnostics.single.code,
            'code',
            'trim.out_of_range',
          ),
        ),
      );
      expect(
        () => MotionClipTrimmer.trim(
          clip: extracted,
          options: const TrimOptions(startSeconds: 0.5, endSeconds: 0.5),
          skeleton: skeleton,
        ),
        throwsA(
          isA<SceneLocomotionException>().having(
            (e) => e.diagnostics.single.code,
            'code',
            'trim.empty_range',
          ),
        ),
      );
      final noFps = MotionClip(
        id: extracted.id,
        skeletonFingerprint: extracted.skeletonFingerprint,
        duration: extracted.duration,
        tracks: extracted.tracks,
        curves: extracted.curves,
        markers: extracted.markers,
        contactWindows: extracted.contactWindows,
        rootTrack: extracted.rootTrack,
      );
      expect(
        () => MotionClipTrimmer.trim(
          clip: noFps,
          options: const TrimOptions(startFrame: 3, endFrame: 6),
          skeleton: skeleton,
        ),
        throwsA(
          isA<SceneLocomotionException>().having(
            (e) => e.diagnostics.single.code,
            'code',
            'trim.missing_fps',
          ),
        ),
      );
    });

    test('preserve-policy trim keeps authored root travel at boundaries', () {
      final skeleton = buildRootMotionSkeleton();
      final original = buildStraightWalkClip(skeleton: skeleton);
      final trimmed = MotionClipTrimmer.trim(
        clip: original,
        options: const TrimOptions(startSeconds: 0.25, endSeconds: 0.75),
        skeleton: skeleton,
      );
      expect(trimmed.rootTrack, isNull);
      _expectPosesClose(
        trimmed,
        0,
        original,
        0.25,
        skeleton,
        label: 'authored trim start',
      );
      _expectPosesClose(
        trimmed,
        0.5,
        original,
        0.75,
        skeleton,
        label: 'authored trim end',
      );
    });

    test(
      'hasRepeatedEndFrame distinguishes duplicate vs unique end sample',
      () {
        final skeleton = buildRootMotionSkeleton();
        final repeated = _extractedStraight(skeleton).clip;
        expect(MotionClipTrimmer.hasRepeatedEndFrame(clip: repeated), isTrue);
        final uniqueOriginal = buildStraightWalkClip(
          skeleton: skeleton,
          repeatEndFrame: false,
        );
        final unique = RootMotionExtractor.extract(
          clip: uniqueOriginal,
          skeleton: skeleton,
        ).clip;
        expect(MotionClipTrimmer.hasRepeatedEndFrame(clip: unique), isFalse);
        // The unextracted root-motion clip ends one cycle ahead in the root
        // channel, so it is not a repeated end frame.
        expect(
          MotionClipTrimmer.hasRepeatedEndFrame(clip: uniqueOriginal),
          isFalse,
        );
        final empty = MotionClip(
          id: 'empty',
          skeletonFingerprint: skeleton.fingerprint,
          duration: 1.0,
        );
        expect(MotionClipTrimmer.hasRepeatedEndFrame(clip: empty), isFalse);
      },
    );
  });

  group('MotionClipTrimmer rephase', () {
    test('rephase aligns authored contact marker and preserves content', () {
      final skeleton = buildRootMotionSkeleton();
      final extracted = _extractedStraight(skeleton).clip;
      final rephased = MotionClipTrimmer.rephase(
        clip: extracted,
        contactTimeSeconds: 0.25,
        skeleton: skeleton,
      );
      expect(rephased.duration, closeTo(1.0, 1e-12));
      _expectPosesClose(
        rephased,
        0,
        extracted,
        0.25,
        skeleton,
        label: 'rephase zero boundary',
      );
      _expectPosesClose(
        rephased,
        1.0,
        extracted,
        0.25,
        skeleton,
        label: 'rephase end boundary',
      );
      _expectPosesClose(
        rephased,
        0.1,
        extracted,
        0.35,
        skeleton,
        label: 'rephase interior before wrap',
      );
      _expectPosesClose(
        rephased,
        0.85,
        extracted,
        0.1,
        skeleton,
        label: 'rephase interior after wrap',
      );
      // Markers rotated, preserved in original order and metadata.
      expect(rephased.markers.length, 3);
      expect(rephased.markers.map((m) => m.id).toList(), <String>[
        'contact_left',
        'contact_right',
        'mid_left',
      ]);
      expect(rephased.markers[0].id, 'contact_left');
      expect(rephased.markers[0].time, closeTo(0, 1e-12));
      expect(rephased.markers[1].id, 'contact_right');
      expect(rephased.markers[1].time, closeTo(0.5, 1e-12));
      expect(rephased.markers[2].id, 'mid_left');
      expect(rephased.markers[2].time, closeTo(0.25, 1e-12));
      expect(rephased.markers[0].metadata['event'], 'touchdown');
      expect(rephased.markers[0].bone, 'Root/Hips/Foot_L');
      // Contact windows rotated; window crossing the contact splits.
      expect(rephased.contactWindows.length, 3);
      final byId = <String, ContactWindow>{
        for (final window in rephased.contactWindows) window.id: window,
      };
      expect(byId['left_stance']!.startTime, closeTo(0, 1e-12));
      expect(byId['left_stance']!.endTime, closeTo(0.25, 1e-12));
      expect(byId['left_stance_wrapped']!.startTime, closeTo(0.95, 1e-12));
      expect(byId['left_stance_wrapped']!.endTime, closeTo(1.0, 1e-12));
      expect(byId['right_stance']!.startTime, closeTo(0.45, 1e-12));
      expect(byId['right_stance']!.endTime, closeTo(0.7, 1e-12));
      expect(byId['right_stance']!.loaded, isTrue);
      // Curves rotated.
      for (final time in <double>[0, 0.1, 0.4, 0.85, 1.0]) {
        final oldTime = (time + 0.25) % 1.0;
        final expected = _sampleCurve(extracted, 'speedScale', oldTime);
        if ((oldTime - 1.0).abs() < 1e-12) {
          // Original curve wraps to phase 0 at loop boundary.
        }
        expect(
          _sampleCurve(rephased, 'speedScale', time),
          closeTo(
            oldTime == 0 && time == 1.0
                ? _sampleCurve(extracted, 'speedScale', 0)
                : expected,
            1e-9,
          ),
          reason: 'curve at rephased time $time',
        );
      }
      // Root delta trajectory rebased and incrementally preserved.
      final newStart = sampleRootTrackAt(rephased.rootTrack!, 0);
      expect(newStart.translation, <double>[0, 0, 0]);
      expect(
        angleDegrees(newStart.rotation, const <double>[0, 0, 0, 1]),
        lessThan(1e-9),
      );
      final oldStart = sampleRootTrackAt(extracted.rootTrack!, 0.25);
      final oldMid = sampleRootTrackAt(extracted.rootTrack!, 0.85);
      final newMid = sampleRootTrackAt(rephased.rootTrack!, 0.6);
      final expectedMid = composeRigidTransforms(
        oldStart.translation,
        oldStart.rotation,
        newMid.translation,
        newMid.rotation,
      );
      expect(
        vec3Distance(expectedMid.translation, oldMid.translation),
        lessThan(1e-9),
      );
      expect(newMid.translation[2], closeTo(-0.6 * straightLoopDistance, 1e-9));
      final newEnd = sampleRootTrackAt(rephased.rootTrack!, 1.0);
      expect(newEnd.translation[2], closeTo(-straightLoopDistance, 1e-9));
      final rootMotion = rephased.metadata['rootMotion']! as Map;
      expect(rootMotion['cycleDisplacement']![2], closeTo(-1.77, 1e-9));
      expect(rootMotion['unwrappedYaw'], closeTo(0, 1e-9));
      expect(rephased.metadata['rephase'], isA<Map>());
      validateMotionClip(rephased, skeleton: skeleton);
    });

    test('rephase at contact=0 preserves times and turning delta frame', () {
      final skeleton = buildRootMotionSkeleton();
      final extracted = _extractedStraight(skeleton).clip;
      final zero = MotionClipTrimmer.rephase(
        clip: extracted,
        contactTimeSeconds: 0,
        skeleton: skeleton,
      );
      _expectPosesClose(
        zero,
        0.3,
        extracted,
        0.3,
        skeleton,
        label: 'rephase zero identity',
      );
      expect(zero.markers[0].time, closeTo(0.25, 1e-12));
      expect(zero.markers[1].time, closeTo(0.75, 1e-12));
      final newStart = sampleRootTrackAt(zero.rootTrack!, 0);
      expect(newStart.translation, <double>[0, 0, 0]);
      final newEnd = sampleRootTrackAt(zero.rootTrack!, 1.0);
      expect(newEnd.translation[2], closeTo(-1.77, 1e-9));

      final turning = buildTurningLoopClip(skeleton: skeleton);
      final turningExtracted = RootMotionExtractor.extract(
        clip: turning,
        skeleton: skeleton,
        options: const RootExtractionOptions(
          policy: RootMotionPolicy.exportedDelta,
          extractPlanar: true,
          extractVertical: false,
          extractYaw: true,
          keepLateralWeightShift: false,
        ),
      ).clip;
      final contact = 0.5;
      final rephasedTurning = MotionClipTrimmer.rephase(
        clip: turningExtracted,
        contactTimeSeconds: contact,
        skeleton: skeleton,
      );
      _expectPosesClose(
        rephasedTurning,
        0,
        turningExtracted,
        contact,
        skeleton,
        label: 'turning rephase boundary',
      );
      final oldContact = sampleRootTrackAt(
        turningExtracted.rootTrack!,
        contact,
      );
      final oldEnd = sampleRootTrackAt(
        turningExtracted.rootTrack!,
        turningExtracted.duration,
      );
      final oldContactExtended = sampleRootTrackAt(
        turningExtracted.rootTrack!,
        contact,
      );
      // E'(T) = E(c)^-1 * E(duration) * E(c) for periodic continuation.
      final cycleExtend = composeRigidTransforms(
        oldEnd.translation,
        oldEnd.rotation,
        oldContact.translation,
        oldContact.rotation,
      );
      final qInv = quatConjugate(oldContact.rotation);
      final invT = quatRotateVector(qInv, <double>[
        -oldContact.translation[0],
        -oldContact.translation[1],
        -oldContact.translation[2],
      ]);
      expect(oldContactExtended.translation, oldContact.translation);
      final expectedEnd = composeRigidTransforms(
        invT,
        qInv,
        cycleExtend.translation,
        cycleExtend.rotation,
      );
      final newEndTurning = sampleRootTrackAt(
        rephasedTurning.rootTrack!,
        turning.duration,
      );
      expect(
        vec3Distance(newEndTurning.translation, expectedEnd.translation),
        lessThan(1e-9),
      );
      expect(
        angleDegrees(newEndTurning.rotation, expectedEnd.rotation),
        lessThan(1e-4),
      );
      final rootMotion = rephasedTurning.metadata['rootMotion']! as Map;
      expect(rootMotion['unwrappedYaw'], closeTo(math.pi / 2, 1e-9));
      // Four rephased cycles still return to the origin in the local frame.
      final cycleTranslation = newEndTurning.translation;
      final cycleRotation = newEndTurning.rotation;
      var actorTranslation = <double>[0, 0, 0];
      var actorRotation = <double>[0, 0, 0, 1];
      for (var cycle = 0; cycle < 4; cycle++) {
        final composed = composeRigidTransforms(
          actorTranslation,
          actorRotation,
          cycleTranslation,
          cycleRotation,
        );
        actorTranslation = composed.translation;
        actorRotation = composed.rotation;
      }
      expect(
        vec3Distance(actorTranslation, const <double>[0, 0, 0]),
        lessThan(0.01),
      );
    });
  });

  group('LoopSeamRepairer', () {
    test('smooth loop reports clean seam without modifying clip', () {
      final skeleton = buildRootMotionSkeleton();
      final extracted = _extractedStraight(skeleton).clip;
      final result = LoopSeamRepairer.repair(
        clip: extracted,
        skeleton: skeleton,
      );
      expect(result.repaired, isFalse);
      expect(result.metadata['status'], 'clean');
      expect(result.seamPositionError, lessThanOrEqualTo(0.001));
      expect(result.seamRotationDegrees, lessThanOrEqualTo(0.25));
      expect(result.metadata['velocitySpike'], isFalse);
      expect(
        (result.metadata['velocitySpikeRatio']! as num).toDouble(),
        lessThanOrEqualTo(2.0),
      );
      expect(result.diagnostics, isEmpty);
      expect(result.clip.rootTrack, same(extracted.rootTrack));
      expect(result.clip.curves, same(extracted.curves));
      expect(result.clip.markers, same(extracted.markers));
      expect(result.clip.contactWindows, same(extracted.contactWindows));
      expect(result.clip.metadata['loopRepair'], isA<Map>());
      expect(extracted.metadata.containsKey('loopRepair'), isFalse);
    });

    test('repairs a small seam discontinuity without flattening interior', () {
      final skeleton = buildRootMotionSkeleton();
      final extracted = _extractedStraight(skeleton).clip;
      final hipsIndex = skeleton.indexOfId('hips')!;
      final rootIndex = skeleton.indexOfId('root')!;
      final translationTrack = _findTrack(
        extracted,
        hipsIndex,
        MotionChannel.translation,
      );
      final rotationTrack = _findTrack(
        extracted,
        hipsIndex,
        MotionChannel.rotation,
      );
      final corruptedTranslation = _copyValues(translationTrack.values);
      final lastTranslationBase = (translationTrack.times.length - 1) * 3;
      corruptedTranslation[lastTranslationBase] += 0.004;
      final corruptedRotation = _copyValues(rotationTrack.values);
      final lastRotationBase = (rotationTrack.times.length - 1) * 4;
      final rotationOffset = quatFromAxisAngle(const <double>[
        0,
        0,
        1,
      ], 0.5 * math.pi / 180);
      for (var c = 0; c < 4; c++) {
        corruptedRotation[lastRotationBase + c] = rotationOffset[c];
      }
      var corrupted = _replaceTrackValues(
        extracted,
        hipsIndex,
        MotionChannel.translation,
        corruptedTranslation,
      );
      corrupted = _replaceTrackValues(
        corrupted,
        hipsIndex,
        MotionChannel.rotation,
        corruptedRotation,
      );
      final result = LoopSeamRepairer.repair(
        clip: corrupted,
        skeleton: skeleton,
        options: const LoopRepairOptions(windowSeconds: 0.1),
      );
      expect(result.repaired, isTrue);
      expect(result.metadata['status'], 'repaired');
      expect(
        result.diagnostics.map((d) => d.code),
        contains('loop.seam_repaired'),
      );
      expect(result.seamPositionError, lessThanOrEqualTo(0.001));
      expect(result.seamRotationDegrees, lessThanOrEqualTo(0.25));
      expect(result.metadata['velocitySpike'], isFalse);
      expect(
        (result.metadata['velocitySpikeRatio']! as num).toDouble(),
        lessThanOrEqualTo(2.0),
      );
      // Independent boundary check: pose at 0 and duration agree.
      final start = sampleComponentPose(result.clip, skeleton, 0);
      final end = sampleComponentPose(
        result.clip,
        skeleton,
        result.clip.duration,
      );
      for (var j = 0; j < skeleton.jointCount; j++) {
        expect(
          vec3Distance(
            jointWorldPosition(start, j),
            jointWorldPosition(end, j),
          ),
          lessThanOrEqualTo(0.001),
          reason: 'boundary position joint ${skeleton[j].id}',
        );
        expect(
          angleDegrees(
            jointWorldRotation(start, j),
            jointWorldRotation(end, j),
          ),
          lessThanOrEqualTo(0.25),
          reason: 'boundary rotation joint ${skeleton[j].id}',
        );
      }
      // Interior before the repair window is unchanged.
      for (final time in <double>[0, 0.25, 0.5, 0.8, 0.89]) {
        _expectPosesClose(
          result.clip,
          time,
          corrupted,
          time,
          skeleton,
          label: 'interior at $time',
        );
      }
      // Sway amplitude is not flattened.
      final repairedHips = sampleComponentPose(result.clip, skeleton, 0.25);
      final originalHips = sampleComponentPose(corrupted, skeleton, 0.25);
      expect(
        vec3Distance(
          jointWorldPosition(repairedHips, hipsIndex),
          jointWorldPosition(originalHips, hipsIndex),
        ),
        lessThan(1e-9),
      );
      // Root delta, curves, markers and contacts are preserved byte-for-byte.
      expect(result.clip.rootTrack!.times, extracted.rootTrack!.times);
      for (var i = 0; i < extracted.rootTrack!.translations.length; i++) {
        expect(
          result.clip.rootTrack!.translations[i],
          extracted.rootTrack!.translations[i],
        );
      }
      for (var i = 0; i < extracted.rootTrack!.rotations.length; i++) {
        expect(
          result.clip.rootTrack!.rotations[i],
          extracted.rootTrack!.rotations[i],
        );
      }
      expect(result.clip.markers, same(corrupted.markers));
      expect(result.clip.contactWindows, same(corrupted.contactWindows));
      expect(result.clip.curves, same(corrupted.curves));
      // Independent velocity-spike check on the root-relative hips curve.
      final steps = 120;
      final h = result.clip.duration / steps;
      final positions = <List<double>>[];
      for (var i = 0; i <= steps; i++) {
        final time = i == steps ? result.clip.duration : i * h;
        final component = sampleComponentPose(result.clip, skeleton, time);
        final rootPos = jointWorldPosition(component, rootIndex);
        final rootRot = jointWorldRotation(component, rootIndex);
        final hipsPos = jointWorldPosition(component, hipsIndex);
        final diff = <double>[
          hipsPos[0] - rootPos[0],
          hipsPos[1] - rootPos[1],
          hipsPos[2] - rootPos[2],
        ];
        final local = quatRotateVector(quatConjugate(rootRot), diff);
        positions.add(List<double>.from(local));
      }
      final velocities = <List<double>>[];
      for (var i = 0; i < steps; i++) {
        velocities.add(<double>[
          for (var c = 0; c < 3; c++)
            (positions[i + 1][c] - positions[i][c]) / h,
        ]);
      }
      var maxInterior = 0.0;
      for (var i = 1; i < velocities.length; i++) {
        for (var c = 0; c < 3; c++) {
          final diff = (velocities[i][c] - velocities[i - 1][c]).abs();
          if (diff > maxInterior) maxInterior = diff;
        }
      }
      var seamJump = 0.0;
      for (var c = 0; c < 3; c++) {
        final jump = (velocities.first[c] - velocities.last[c]).abs();
        if (jump > seamJump) seamJump = jump;
      }
      // ignore: avoid_print
      print(
        'SEAM_VELOCITY seamJump=${seamJump.toStringAsExponential(4)} '
        'interiorMax=${maxInterior.toStringAsExponential(4)}',
      );
      expect(
        seamJump,
        lessThanOrEqualTo(2.0 * math.max(maxInterior, 1e-6) + 1e-9),
      );
      validateMotionClip(result.clip, skeleton: skeleton);
    });

    test('deliberately bad cycle is rejected with diagnostics', () {
      final skeleton = buildRootMotionSkeleton();
      final extracted = _extractedStraight(skeleton).clip;
      final hipsIndex = skeleton.indexOfId('hips')!;
      final translationTrack = _findTrack(
        extracted,
        hipsIndex,
        MotionChannel.translation,
      );
      final values = _copyValues(translationTrack.values);
      final keyCount = translationTrack.times.length;
      for (var k = keyCount - 6; k < keyCount; k++) {
        values[k * 3] += 0.2;
      }
      final bad = _replaceTrackValues(
        extracted,
        hipsIndex,
        MotionChannel.translation,
        values,
      );
      final result = LoopSeamRepairer.repair(clip: bad, skeleton: skeleton);
      expect(result.repaired, isFalse);
      expect(result.metadata['status'], 'rejected');
      expect(result.seamPositionError, greaterThan(0.05));
      expect(
        result.diagnostics.any(
          (d) =>
              d.severity == DiagnosticSeverity.error &&
              (d.code == 'loop.seam_too_large' ||
                  d.code == 'loop.seam_rejected'),
        ),
        isTrue,
      );
      final returnedTrack = _findTrack(
        result.clip,
        hipsIndex,
        MotionChannel.translation,
      );
      for (var i = 0; i < values.length; i++) {
        expect(returnedTrack.values[i], values[i]);
      }
    });

    test('one-shot, turn and jump clips are not auto-repaired', () {
      final skeleton = buildRootMotionSkeleton();
      // Tagged one-shot is skipped without modification.
      final taggedOneShot = buildOneShotClip(skeleton: skeleton);
      final taggedResult = LoopSeamRepairer.repair(
        clip: taggedOneShot,
        skeleton: skeleton,
      );
      expect(taggedResult.repaired, isFalse);
      expect(taggedResult.metadata['status'], 'skippedNonLoopClassification');
      expect(
        taggedResult.diagnostics.single.code,
        'loop.non_loop_classification',
      );
      _expectPosesClose(
        taggedResult.clip,
        0.5,
        taggedOneShot,
        0.5,
        skeleton,
        label: 'tagged one-shot unchanged',
      );

      // Untagged one-shot with large mismatch is rejected, not repaired.
      final untaggedOneShot = MotionClip(
        id: taggedOneShot.id,
        skeletonFingerprint: taggedOneShot.skeletonFingerprint,
        duration: taggedOneShot.duration,
        tracks: taggedOneShot.tracks,
        curves: taggedOneShot.curves,
        markers: taggedOneShot.markers,
        contactWindows: taggedOneShot.contactWindows,
        rootTrack: taggedOneShot.rootTrack,
        metadata: const <String, Object?>{'source': 'untagged'},
      );
      final untaggedResult = LoopSeamRepairer.repair(
        clip: untaggedOneShot,
        skeleton: skeleton,
      );
      expect(untaggedResult.repaired, isFalse);
      expect(untaggedResult.metadata['status'], 'rejected');
      expect(
        untaggedResult.diagnostics.any(
          (d) =>
              d.severity == DiagnosticSeverity.error &&
              (d.code == 'loop.seam_too_large' ||
                  d.code == 'loop.seam_rejected'),
        ),
        isTrue,
      );

      // One-shot with explicit loop=false is skipped cleanly.
      final explicitNonLoop = LoopSeamRepairer.repair(
        clip: untaggedOneShot,
        skeleton: skeleton,
        options: const LoopRepairOptions(loop: false),
      );
      expect(explicitNonLoop.repaired, isFalse);
      expect(explicitNonLoop.metadata['status'], 'skippedExplicitNonLoop');
      expect(explicitNonLoop.diagnostics.single.code, 'loop.explicit_non_loop');

      // Turn clip extracted without yaw has a 90-degree seam mismatch and is
      // rejected rather than flattened into a loop.
      final turnClip = buildTurnOneShotClip(skeleton: skeleton);
      final untaggedTurn = MotionClip(
        id: turnClip.id,
        skeletonFingerprint: turnClip.skeletonFingerprint,
        duration: turnClip.duration,
        tracks: turnClip.tracks,
        curves: turnClip.curves,
        markers: turnClip.markers,
        contactWindows: turnClip.contactWindows,
        rootTrack: turnClip.rootTrack,
        metadata: const <String, Object?>{'source': 'untagged'},
      );
      final turnExtracted = RootMotionExtractor.extract(
        clip: untaggedTurn,
        skeleton: skeleton,
        options: const RootExtractionOptions(
          policy: RootMotionPolicy.exportedDelta,
          extractPlanar: true,
          extractYaw: false,
        ),
      ).clip;
      final turnResult = LoopSeamRepairer.repair(
        clip: turnExtracted,
        skeleton: skeleton,
      );
      expect(turnResult.repaired, isFalse);
      expect(turnResult.seamRotationDegrees, greaterThan(5.0));
      expect(turnResult.metadata['status'], 'rejected');
      expect(
        turnResult.diagnostics.any(
          (d) => d.severity == DiagnosticSeverity.error,
        ),
        isTrue,
      );

      // Jump clip: tagged or explicit non-loop skips; an untagged jump has a
      // root-velocity sign flip across the seam and is rejected unchanged,
      // preserving vertical authority.
      final jump = buildJumpClip(skeleton: skeleton);
      final jumpTagged = LoopSeamRepairer.repair(
        clip: jump,
        skeleton: skeleton,
      );
      expect(jumpTagged.repaired, isFalse);
      expect(jumpTagged.metadata['status'], 'skippedNonLoopClassification');
      final rootIndex = skeleton.indexOfId('root')!;
      final jumpTrack = _findTrack(
        jumpTagged.clip,
        rootIndex,
        MotionChannel.translation,
      );
      var jumpPeak = 0.0;
      for (var i = 0; i < jumpTrack.times.length; i++) {
        final y = jumpTrack.values[i * 3 + 1];
        if (y > jumpPeak) jumpPeak = y;
      }
      expect(jumpPeak, closeTo(0.8, 1e-9));
      final jumpExtracted = RootMotionExtractor.extract(
        clip: jump,
        skeleton: skeleton,
        options: const RootExtractionOptions(
          policy: RootMotionPolicy.exportedDelta,
          extractPlanar: true,
          extractVertical: true,
        ),
      ).clip;
      final jumpExtractedResult = LoopSeamRepairer.repair(
        clip: jumpExtracted,
        skeleton: skeleton,
        options: const LoopRepairOptions(loop: false),
      );
      expect(jumpExtractedResult.repaired, isFalse);
      expect(jumpExtractedResult.metadata['status'], 'skippedExplicitNonLoop');
      expect(jumpExtractedResult.clip.rootTrack, same(jumpExtracted.rootTrack));
      var extractedPeak = 0.0;
      for (
        var i = 0;
        i < jumpExtractedResult.clip.rootTrack!.times.length;
        i++
      ) {
        final y = jumpExtractedResult.clip.rootTrack!.translations[i * 3 + 1];
        if (y > extractedPeak) extractedPeak = y;
      }
      expect(extractedPeak, closeTo(0.8, 1e-6));
      final jumpUntagged = MotionClip(
        id: jump.id,
        skeletonFingerprint: jump.skeletonFingerprint,
        duration: jump.duration,
        tracks: jump.tracks,
        curves: jump.curves,
        markers: jump.markers,
        contactWindows: jump.contactWindows,
        rootTrack: jump.rootTrack,
        metadata: const <String, Object?>{'source': 'untagged'},
      );
      final jumpUntaggedResult = LoopSeamRepairer.repair(
        clip: jumpUntagged,
        skeleton: skeleton,
      );
      expect(jumpUntaggedResult.repaired, isFalse);
      expect(jumpUntaggedResult.metadata['status'], 'rejected');
      expect(jumpUntaggedResult.metadata['velocitySpike'], isTrue);
      expect(
        (jumpUntaggedResult.metadata['velocitySpikeRatio']! as num).toDouble(),
        greaterThan(2.0),
      );
      expect(
        jumpUntaggedResult.diagnostics.map((d) => d.code),
        contains('loop.seam_unrepaired'),
      );
      final untaggedTrack = _findTrack(
        jumpUntaggedResult.clip,
        rootIndex,
        MotionChannel.translation,
      );
      var untaggedPeak = 0.0;
      for (var i = 0; i < untaggedTrack.times.length; i++) {
        final y = untaggedTrack.values[i * 3 + 1];
        if (y > untaggedPeak) untaggedPeak = y;
      }
      expect(untaggedPeak, closeTo(0.8, 1e-9));
    });

    test('raw and preserve root motion detect seam velocity flips', () {
      final skeleton = buildRootMotionSkeleton();
      final rootIndex = skeleton.indexOfId('root')!;
      final straight = buildStraightWalkClip(skeleton: skeleton);
      // A clean preserve-policy loop has periodic root-world velocity.
      final preserve = RootMotionExtractor.extract(
        clip: straight,
        skeleton: skeleton,
        options: const RootExtractionOptions(policy: RootMotionPolicy.preserve),
      ).clip;
      final clean = LoopSeamRepairer.repair(clip: preserve, skeleton: skeleton);
      expect(clean.repaired, isFalse);
      expect(clean.metadata['status'], 'clean');
      expect(clean.metadata['velocitySpike'], isFalse);
      expect(clean.seamPositionError, lessThanOrEqualTo(0.001));
      expect(clean.seamRotationDegrees, lessThanOrEqualTo(0.25));

      // Out-and-back root motion returns to the start pose but reverses root
      // velocity at the seam; raw and preserve clips must reject it unchanged.
      List<double> outAndBackValues(Float64List trackTimes) {
        final values = <double>[];
        for (final time in trackTimes) {
          values.addAll(<double>[
            0,
            0,
            -0.5 * math.sin(math.pi * time / straight.duration),
          ]);
        }
        return values;
      }

      final rawRoot = _findTrack(
        straight,
        rootIndex,
        MotionChannel.translation,
      );
      final badRawValues = outAndBackValues(rawRoot.times);
      final badRaw = _replaceTrackValues(
        straight,
        rootIndex,
        MotionChannel.translation,
        badRawValues,
      );
      final rawResult = LoopSeamRepairer.repair(
        clip: badRaw,
        skeleton: skeleton,
      );
      expect(rawResult.repaired, isFalse);
      expect(rawResult.metadata['status'], 'rejected');
      expect(rawResult.metadata['velocitySpike'], isTrue);
      expect(rawResult.seamPositionError, lessThanOrEqualTo(0.001));
      expect(
        rawResult.diagnostics.map((d) => d.code),
        contains('loop.seam_unrepaired'),
      );
      final returnedRawRoot = _findTrack(
        rawResult.clip,
        rootIndex,
        MotionChannel.translation,
      );
      for (var i = 0; i < badRawValues.length; i++) {
        expect(returnedRawRoot.values[i], badRawValues[i]);
      }

      final preserveRoot = _findTrack(
        preserve,
        rootIndex,
        MotionChannel.translation,
      );
      final badPreserveValues = outAndBackValues(preserveRoot.times);
      final badPreserve = _replaceTrackValues(
        preserve,
        rootIndex,
        MotionChannel.translation,
        badPreserveValues,
      );
      final preserveResult = LoopSeamRepairer.repair(
        clip: badPreserve,
        skeleton: skeleton,
      );
      expect(preserveResult.repaired, isFalse);
      expect(preserveResult.metadata['status'], 'rejected');
      expect(preserveResult.metadata['velocitySpike'], isTrue);
      expect(
        preserveResult.diagnostics.map((d) => d.code),
        contains('loop.seam_unrepaired'),
      );
      final returnedPreserveRoot = _findTrack(
        preserveResult.clip,
        rootIndex,
        MotionChannel.translation,
      );
      for (var i = 0; i < badPreserveValues.length; i++) {
        expect(returnedPreserveRoot.values[i], badPreserveValues[i]);
      }

      // Untagged preserve-policy jump also rejects on root Y velocity sign flip.
      final jump = buildJumpClip(skeleton: skeleton);
      final rawUntaggedJump = _copyWithMetadata(jump, const <String, Object?>{
        'source': 'untagged',
      });
      final preserveJump = RootMotionExtractor.extract(
        clip: rawUntaggedJump,
        skeleton: skeleton,
        options: const RootExtractionOptions(policy: RootMotionPolicy.preserve),
      ).clip;
      final preserveJumpResult = LoopSeamRepairer.repair(
        clip: preserveJump,
        skeleton: skeleton,
      );
      expect(preserveJumpResult.repaired, isFalse);
      expect(preserveJumpResult.metadata['status'], 'rejected');
      expect(preserveJumpResult.metadata['velocitySpike'], isTrue);
      expect(
        preserveJumpResult.diagnostics.map((d) => d.code),
        contains('loop.seam_unrepaired'),
      );
      final preserveJumpRoot = _findTrack(
        preserveJumpResult.clip,
        rootIndex,
        MotionChannel.translation,
      );
      var preserveJumpPeak = 0.0;
      for (var i = 0; i < preserveJumpRoot.times.length; i++) {
        final y = preserveJumpRoot.values[i * 3 + 1];
        if (y > preserveJumpPeak) preserveJumpPeak = y;
      }
      expect(preserveJumpPeak, closeTo(0.8, 1e-9));
    });

    test('repair can trim first and preserves trimmed loop metadata', () {
      final skeleton = buildRootMotionSkeleton();
      final smallOriginal = buildStraightWalkClip(
        skeleton: skeleton,
        lateralAmplitude: 0.015,
        bounceAmplitude: 0.005,
        spineRotationAmplitude: 0.02,
        rollAmplitude: 0.01,
        id: 'walk_small_seam',
      );
      final extracted = RootMotionExtractor.extract(
        clip: smallOriginal,
        skeleton: skeleton,
      ).clip;
      final result = LoopSeamRepairer.repair(
        clip: extracted,
        skeleton: skeleton,
        options: const LoopRepairOptions(
          trim: TrimOptions(startSeconds: 0.25, endSeconds: 0.75),
        ),
      );
      expect(result.metadata['trimmed'], isTrue);
      expect(result.clip.duration, closeTo(0.5, 1e-12));
      expect(result.repaired, isTrue);
      expect(result.metadata['status'], 'repaired');
      expect(result.seamPositionError, lessThanOrEqualTo(0.001));
      expect(result.seamRotationDegrees, lessThanOrEqualTo(0.25));
      expect(result.seamPositionError, closeTo(1.734723475976807e-18, 1e-15));
      expect(
        result.seamRotationDegrees,
        closeTo(0.0000017075472925031877, 1e-9),
      );
      expect(result.metadata['velocitySpike'], isFalse);
      expect(
        result.metadata['seamPositionError'],
        closeTo(1.734723475976807e-18, 1e-15),
      );
      expect(
        result.metadata['seamRotationDegrees'],
        closeTo(0.0000017075472925031877, 1e-9),
      );
      expect(result.clip.metadata['trim'], isA<Map>());
      // Markers and contact windows shifted by the trim step and preserved.
      expect(result.clip.markers.map((m) => m.id).toList(), <String>[
        'contact_left',
        'contact_right',
        'mid_left',
      ]);
      expect(result.clip.markers[0].time, closeTo(0, 1e-12));
      expect(result.clip.markers[1].time, closeTo(0.5, 1e-12));
      expect(result.clip.markers[2].time, closeTo(0.25, 1e-12));
      final rootTrack = result.clip.rootTrack!;
      final last = rootTrack.times.length - 1;
      expect(
        rootTrack.translations[last * 3 + 2],
        closeTo(-0.5 * straightLoopDistance, 1e-9),
      );
      // Explicit non-loop still applies the trim before skipping repair.
      final skipped = LoopSeamRepairer.repair(
        clip: extracted,
        skeleton: skeleton,
        options: const LoopRepairOptions(
          loop: false,
          trim: TrimOptions(startSeconds: 0.25, endSeconds: 0.75),
        ),
      );
      expect(skipped.repaired, isFalse);
      expect(skipped.metadata['trimmed'], isTrue);
      expect(skipped.clip.duration, closeTo(0.5, 1e-12));
      expect(skipped.metadata['status'], 'skippedExplicitNonLoop');
      expect(skipped.seamPositionError, closeTo(0.046784550179241505, 1e-12));
      expect(skipped.seamRotationDegrees, closeTo(2.5482747539033856, 1e-9));
      expect(skipped.metadata['velocitySpike'], isFalse);
    });
  });

  group('Cubic boundary sampling and turning-loop repair', () {
    test('cubic tracks and curves keep exact values when split by trim', () {
      final skeleton = buildRootMotionSkeleton();
      final rootIndex = skeleton.indexOfId('root')!;
      final times = Float64List.fromList(<double>[0, 0.5, 1.0]);
      final cubicValues = Float64List.fromList(<double>[
        // key 0: in, value, out (z component carries the curve)
        0, 0, 0, 0, 0, 0, 0, 0, -2,
        // key 1
        0, 0, 0, 0, 0, -0.75, 0, 0, 0,
        // key 2
        0, 0, -2, 0, 0, 0, 0, 0, 0,
      ]);
      final clip = MotionClip(
        id: 'cubic_trim',
        skeletonFingerprint: skeleton.fingerprint,
        duration: 1.0,
        tracks: <MotionTrack>[
          MotionTrack(
            jointIndex: rootIndex,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.cubicSpline,
            times: times,
            values: cubicValues,
          ),
        ],
        curves: <ScalarCurve>[
          ScalarCurve(
            id: 'cubicCurve',
            interpolation: MotionInterpolation.cubicSpline,
            times: times,
            values: Float64List.fromList(<double>[
              1,
              0,
              -2,
              0,
              1.5,
              0,
              -2,
              0,
              1,
            ]),
          ),
        ],
      );
      validateMotionClip(clip, skeleton: skeleton);
      final trimmed = MotionClipTrimmer.trim(
        clip: clip,
        options: const TrimOptions(startSeconds: 0.2, endSeconds: 0.8),
        skeleton: skeleton,
      );
      for (final offset in <double>[0, 0.15, 0.3, 0.45, 0.6]) {
        _expectPosesClose(
          trimmed,
          offset,
          clip,
          offset + 0.2,
          skeleton,
          label: 'cubic trim at $offset',
        );
      }
      for (final offset in <double>[0, 0.05, 0.3, 0.55, 0.6]) {
        expect(
          _sampleCurve(trimmed, 'cubicCurve', offset),
          closeTo(_sampleCurve(clip, 'cubicCurve', offset + 0.2), 1e-9),
          reason: 'cubic curve at $offset',
        );
      }
    });

    test('rephase preserves cubic in/out tangents at the contact key', () {
      final skeleton = buildRootMotionSkeleton();
      final rootIndex = skeleton.indexOfId('root')!;
      final times = Float64List.fromList(<double>[0, 0.5, 1.0]);
      final curve = ScalarCurve(
        id: 'cubicInOutCurve',
        interpolation: MotionInterpolation.cubicSpline,
        times: times,
        values: Float64List.fromList(<double>[
          // key0: in=1, value=0, out=1
          1, 0, 1,
          // key1 at contact 0.5: in=-1, value=0.5, out=3
          -1, 0.5, 3,
          // key2 (periodic match with key0): in=1, value=0, out=1
          1, 0, 1,
        ]),
      );
      final track = MotionTrack(
        jointIndex: rootIndex,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.cubicSpline,
        times: times,
        values: Float64List.fromList(<double>[
          // key0 x: in=1, value=0, out=1
          1, 0, 0, 0, 0, 0, 1, 0, 0,
          // key1 x at contact 0.5: in=-1, value=0.5, out=3
          -1, 0, 0, 0.5, 0, 0, 3, 0, 0,
          // key2 x (periodic match with key0): in=1, value=0, out=1
          1, 0, 0, 0, 0, 0, 1, 0, 0,
        ]),
      );
      final clip = MotionClip(
        id: 'cubic_in_out',
        skeletonFingerprint: skeleton.fingerprint,
        duration: 1.0,
        tracks: <MotionTrack>[track],
        curves: <ScalarCurve>[curve],
      );
      validateMotionClip(clip, skeleton: skeleton);
      final oldSampler = ClipSampler(clip, skeleton: skeleton);
      final rephased = MotionClipTrimmer.rephase(
        clip: clip,
        contactTimeSeconds: 0.5,
        skeleton: skeleton,
      );
      final newSampler = ClipSampler(rephased, skeleton: skeleton);
      final newCurve = rephased.curves.single;
      expect(newCurve.times.length, 3);
      expect(newCurve.values[0], closeTo(-1, 1e-12));
      expect(newCurve.values[1], closeTo(0.5, 1e-12));
      expect(newCurve.values[2], closeTo(3, 1e-12));
      final endBase = (newCurve.times.length - 1) * 3;
      expect(newCurve.values[endBase], closeTo(-1, 1e-12));
      expect(newCurve.values[endBase + 1], closeTo(0.5, 1e-12));
      expect(newCurve.values[endBase + 2], closeTo(3, 1e-12));
      final newTrack = rephased.tracks.single;
      final trackEndBase = (newTrack.times.length - 1) * 9;
      expect(newTrack.values[0], closeTo(-1, 1e-12));
      expect(newTrack.values[3], closeTo(0.5, 1e-12));
      expect(newTrack.values[6], closeTo(3, 1e-12));
      expect(newTrack.values[trackEndBase], closeTo(-1, 1e-12));
      expect(newTrack.values[trackEndBase + 3], closeTo(0.5, 1e-12));
      expect(newTrack.values[trackEndBase + 6], closeTo(3, 1e-12));
      for (final time in <double>[
        0,
        0.05,
        0.15,
        0.25,
        0.4,
        0.5,
        0.55,
        0.75,
        0.9,
        0.99,
        1.0,
      ]) {
        expect(
          newSampler.sampleCurve(newCurve, time),
          closeTo(oldSampler.sampleCurve(curve, time + 0.5), 1e-9),
          reason: 'cubic rephased curve at $time',
        );
        final oldPose = sampleLocalPose(clip, skeleton, time + 0.5);
        final newPose = sampleLocalPose(rephased, skeleton, time);
        expect(
          newPose.translations[rootIndex * 3],
          closeTo(oldPose.translations[rootIndex * 3], 1e-9),
          reason: 'cubic rephased track at $time',
        );
      }
      // Trimming cubic values at non-key boundaries stays exact too.
      final trimmed = MotionClipTrimmer.trim(
        clip: clip,
        options: const TrimOptions(startSeconds: 0.25, endSeconds: 0.75),
        skeleton: skeleton,
      );
      final trimSampler = ClipSampler(trimmed, skeleton: skeleton);
      final trimmedCurve = trimmed.curves.single;
      for (final offset in <double>[0, 0.1, 0.25, 0.4, 0.5]) {
        expect(
          trimSampler.sampleCurve(trimmedCurve, offset),
          closeTo(oldSampler.sampleCurve(curve, offset + 0.25), 1e-9),
          reason: 'cubic trimmed curve at $offset',
        );
      }
    });

    test('turning loop extraction reports a clean seam', () {
      final skeleton = buildRootMotionSkeleton();
      final turning = buildTurningLoopClip(skeleton: skeleton);
      final extracted = RootMotionExtractor.extract(
        clip: turning,
        skeleton: skeleton,
        options: const RootExtractionOptions(
          policy: RootMotionPolicy.exportedDelta,
          extractPlanar: true,
          extractYaw: true,
          keepLateralWeightShift: false,
        ),
      ).clip;
      final result = LoopSeamRepairer.repair(
        clip: extracted,
        skeleton: skeleton,
      );
      expect(result.repaired, isFalse);
      expect(result.metadata['status'], 'clean');
      expect(result.seamPositionError, lessThanOrEqualTo(0.001));
      expect(result.seamRotationDegrees, lessThanOrEqualTo(0.25));
      expect(result.metadata['velocitySpike'], isFalse);
    });
  });
}
