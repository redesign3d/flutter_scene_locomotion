import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

import '../../tool/fixtures/sha256.dart';
import 'binding_fixture.dart';

double _rotationAngle(List<double> a, List<double> b) {
  final dot = (a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3]).abs();
  final la = math.sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2] + a[3] * a[3]);
  final lb = math.sqrt(b[0] * b[0] + b[1] * b[1] + b[2] * b[2] + b[3] * b[3]);
  final cosine = la == 0 || lb == 0 ? 0.0 : (dot / (la * lb)).clamp(0.0, 1.0);
  return 2 * math.acos(cosine);
}

final class _SampleError {
  double translation = 0;
  double rotationRadians = 0;
  double scale = 0;
  String detail = '';
  @override
  String toString() =>
      '$detail\n'
      't=${translation.toStringAsExponential(3)} '
      'r=${(rotationRadians * 180 / math.pi).toStringAsExponential(3)}deg '
      's=${scale.toStringAsExponential(3)}';
}

_SampleError _compareSample(
  PoseBuffer sampled,
  Node referenceModel,
  SkeletonDefinition skeleton,
) {
  final error = _SampleError();
  for (var runtime = 0; runtime < skeleton.jointCount; runtime++) {
    final node = findNodeByPath(referenceModel, skeleton[runtime].path);
    final actual = nodeTrs(node);
    for (var i = 0; i < 3; i++) {
      final d = (actual[i] - sampled.translations[runtime * 3 + i]).abs();
      if (d > error.translation) {
        error.translation = d;
        error.detail =
            'joint ${skeleton[runtime].id} t[$i] $actual vs '
            '${sampled.translations[runtime * 3 + i]}';
      }
      final ds = (actual[7 + i] - sampled.scales[runtime * 3 + i]).abs();
      if (ds > error.scale) error.scale = ds;
    }
    final angle = _rotationAngle(actual.sublist(3, 7), <double>[
      sampled.rotations[runtime * 4],
      sampled.rotations[runtime * 4 + 1],
      sampled.rotations[runtime * 4 + 2],
      sampled.rotations[runtime * 4 + 3],
    ]);
    if (angle > error.rotationRadians) {
      error.rotationRadians = angle;
      error.detail =
          'joint ${skeleton[runtime].id} rot ${actual.sublist(3, 7)} vs '
          '${sampled.rotations.sublist(runtime * 4, runtime * 4 + 4)}';
    }
  }
  return error;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('converts all fixture takes and matches engine evaluation', () async {
    final model = await loadFixtureModel();
    final skeleton = buildFixtureSkeleton(model);
    final parsedBefore = List<Animation>.of(model.parsedAnimations);
    final nodeTrsBefore = <String, List<double>>{
      for (final spec in fixtureJointSpecs())
        spec.path: nodeTrs(findNodeByPath(model, spec.path)),
    };

    final clips = EmbeddedAnimationAdapter.convertAll(
      modelRoot: model,
      skeleton: skeleton,
    );
    expect(clips.map((clip) => clip.id).toList(), [
      'Idle',
      'Walk',
      'Run',
      'Jump',
    ]);
    expect(clips.map((clip) => clip.duration).toList(), [
      closeTo(2.0, 1e-6),
      closeTo(1.0, 1e-6),
      closeTo(0.6, 1e-6),
      closeTo(1.5, 1e-6),
    ]);
    for (final clip in clips) {
      expect(clip.skeletonFingerprint, skeleton.fingerprint);
      expect(clip.metadata['source'], 'embeddedAnimation');
      expect(clip.metadata['sampleRateHz'], 120);
      expect(clip.metadata['keyCount'], greaterThan(1));
      validateMotionClip(clip, skeleton: skeleton);
      for (var i = 0; i < clip.tracks.length; i++) {
        final track = clip.tracks[i];
        expect(track.interpolation, MotionInterpolation.linear);
        expect(track.times.first, closeTo(0, 1e-12));
        expect(track.times.last, closeTo(clip.duration, 1e-12));
        if (i > 0) {
          final previous = clip.tracks[i - 1];
          expect(track.jointIndex, greaterThanOrEqualTo(previous.jointIndex));
          if (track.jointIndex == previous.jointIndex) {
            expect(track.channel.index, greaterThan(previous.channel.index));
          }
        }
      }
    }

    // Conversion does not touch parsed animations or the visible model.
    expect(model.parsedAnimations.length, parsedBefore.length);
    for (var i = 0; i < parsedBefore.length; i++) {
      expect(model.parsedAnimations[i], same(parsedBefore[i]));
      expect(model.parsedAnimations[i].name, parsedBefore[i].name);
      expect(model.parsedAnimations[i].endTime, parsedBefore[i].endTime);
    }
    for (final entry in nodeTrsBefore.entries) {
      final actual = nodeTrs(findNodeByPath(model, entry.key));
      for (var i = 0; i < 10; i++) {
        expect(actual[i], closeTo(entry.value[i], 1e-9), reason: entry.key);
      }
    }

    // Independent engine evaluation on a fresh loaded model per take, sampled
    // at the conversion grid and at intermediate times.
    final pose = PoseBuffer(skeleton);
    const translationBudget = 1e-4;
    const rotationBudgetRadians = 0.05 * math.pi / 180;
    const scaleBudget = 1e-4;
    const denseSamples = 97;
    final clipReports = <Map<String, Object?>>[];

    for (final clip in clips) {
      final reference = await loadFixtureModel();
      final player = AnimationPlayer();
      final animation = reference.parsedAnimations.firstWhere(
        (candidate) => candidate.name == clip.id,
      );
      final clipPlayer = player.createAnimationClip(animation, reference);
      final sampler = ClipSampler(clip, skeleton: skeleton);
      final sampleTimes = clip.tracks.first.times;
      var worstGrid = _SampleError();
      for (final time in sampleTimes) {
        clipPlayer.seek(time);
        player.update(0);
        sampler.sampleAt(pose, time);
        final error = _compareSample(pose, reference, skeleton);
        if (error.translation > worstGrid.translation) {
          worstGrid.translation = error.translation;
          worstGrid.detail = error.detail;
        }
        if (error.rotationRadians > worstGrid.rotationRadians) {
          worstGrid.rotationRadians = error.rotationRadians;
          worstGrid.detail = error.detail;
        }
        if (error.scale > worstGrid.scale) worstGrid.scale = error.scale;
      }
      expect(
        worstGrid.translation,
        lessThanOrEqualTo(1e-4),
        reason: '${clip.id} grid translation error: $worstGrid',
      );
      expect(
        worstGrid.rotationRadians,
        lessThanOrEqualTo(0.05 * math.pi / 180),
        reason: '${clip.id} grid rotation error: $worstGrid',
      );
      expect(
        worstGrid.scale,
        lessThanOrEqualTo(1e-4),
        reason: '${clip.id} grid scale error: $worstGrid',
      );

      // Dense interpolation check between grid keys (includes cubic take).
      var worstDense = _SampleError();
      for (var i = 0; i < denseSamples; i++) {
        final time = clip.duration * i / (denseSamples - 1);
        clipPlayer.seek(time);
        player.update(0);
        sampler.sampleAt(pose, time);
        final error = _compareSample(pose, reference, skeleton);
        if (error.translation > worstDense.translation) {
          worstDense.translation = error.translation;
          worstDense.detail = error.detail;
        }
        if (error.rotationRadians > worstDense.rotationRadians) {
          worstDense.rotationRadians = error.rotationRadians;
          worstDense.detail = error.detail;
        }
        if (error.scale > worstDense.scale) worstDense.scale = error.scale;
      }
      // Resampling budget for the 120 Hz linear adapter: 0.1 mm position,
      // 0.05 degrees rotation and 1e-4 scale.
      expect(
        worstDense.translation,
        lessThanOrEqualTo(1e-4),
        reason: '${clip.id} dense translation error: $worstDense',
      );
      expect(
        worstDense.rotationRadians,
        lessThanOrEqualTo(0.05 * math.pi / 180),
        reason: '${clip.id} dense rotation error: $worstDense',
      );
      expect(
        worstDense.scale,
        lessThanOrEqualTo(1e-4),
        reason: '${clip.id} dense scale error: $worstDense',
      );
      final pass =
          worstGrid.translation <= translationBudget &&
          worstGrid.rotationRadians <= rotationBudgetRadians &&
          worstGrid.scale <= scaleBudget &&
          worstDense.translation <= translationBudget &&
          worstDense.rotationRadians <= rotationBudgetRadians &&
          worstDense.scale <= scaleBudget;
      clipReports.add(<String, Object?>{
        'id': clip.id,
        'duration': clip.duration,
        'tracks': clip.tracks.length,
        'keyCount': clip.metadata['keyCount'],
        'refinedKeys': clip.metadata['refinedKeys'],
        'gridSampleCount': sampleTimes.length,
        'denseSampleCount': denseSamples,
        'worstGrid': <String, Object?>{
          'translationMetres': worstGrid.translation,
          'rotationRadians': worstGrid.rotationRadians,
          'rotationDegrees': worstGrid.rotationRadians * 180 / math.pi,
          'scale': worstGrid.scale,
          'detail': worstGrid.detail,
        },
        'worstDense': <String, Object?>{
          'translationMetres': worstDense.translation,
          'rotationRadians': worstDense.rotationRadians,
          'rotationDegrees': worstDense.rotationRadians * 180 / math.pi,
          'scale': worstDense.scale,
          'detail': worstDense.detail,
        },
        'budgets': <String, Object?>{
          'translationMetres': translationBudget,
          'rotationRadians': rotationBudgetRadians,
          'rotationDegrees': 0.05,
          'scale': scaleBudget,
        },
        'pass': pass,
      });
    }
    final report = <String, Object?>{
      'fixture': <String, Object?>{
        'id': 'tiny_character_cpu',
        'path': cpuFixturePath,
        'sha256': sha256Hex(File(cpuFixturePath).readAsBytesSync()),
      },
      'skeletonFingerprint': skeleton.fingerprint,
      'sampleRateHz': 120,
      'clips': clipReports,
      'allPassed': clipReports.every((clip) => clip['pass'] == true),
    };
    final reportFile = File(
      'docs/verification/artifacts/SL-008/adapter_report.json',
    );
    reportFile.parent.createSync(recursive: true);
    reportFile.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(report),
    );
  });

  test(
    'direct four-clip Node playback stays available after conversion',
    () async {
      final model = await loadFixtureModel();
      final skeleton = buildFixtureSkeleton(model);
      EmbeddedAnimationAdapter.convertAll(modelRoot: model, skeleton: skeleton);
      // Legacy direct playback constructs and drives the model's own animations.
      final mixer = LocomotionMixer(
        model,
        idle: 'Idle',
        walk: const (name: 'Walk', strideMetres: 1.77, stanceFraction: 0.55),
        run: const (name: 'Run', strideMetres: 2.79, stanceFraction: 0.28),
        jump: 'Jump',
        takeoffSeconds: 0.25,
        touchdownSeconds: 1.0,
      );
      final before = <double>[
        for (final spec in fixtureJointSpecs())
          ...nodeTrs(findNodeByPath(model, spec.path)),
      ];
      mixer.advance(1 / 120, speed: 1.5);
      mixer.apply();
      var changed = false;
      final after = <double>[
        for (final spec in fixtureJointSpecs())
          ...nodeTrs(findNodeByPath(model, spec.path)),
      ];
      for (var i = 0; i < before.length; i++) {
        if ((before[i] - after[i]).abs() > 1e-6) changed = true;
      }
      expect(changed, isTrue, reason: 'legacy mixer still drives the model');
      expect(mixer.planted(left: true), isA<bool>());
      // A fresh binding can still be taken after legacy playback once the model
      // is restored to its authored rest pose by a fresh load.
      final fresh = await loadFixtureModel();
      final binding = FlutterSceneBinding.bind(
        modelRoot: fresh,
        skeleton: buildFixtureSkeleton(fresh),
      );
      expect(binding.isAttached, isTrue);
      binding.detach();
    },
  );

  test('unmapped channels, empty takes and duplicate ids are handled', () async {
    final root = Node(name: 'root');
    final rig = Node(name: 'Rig');
    final hips = Node(name: 'Hips');
    final prop = Node(name: 'Prop');
    rig.add(hips);
    rig.add(prop);
    root.add(rig);
    final skeleton = SkeletonDefinition.build(
      joints: const [
        SkeletonJointInput(
          id: 'Hips',
          name: 'Hips',
          path: 'Rig/Hips',
          restTranslation: [0, 0, 0],
          restRotation: [0, 0, 0, 1],
          restScale: [1, 1, 1],
        ),
      ],
    );
    // No channels: empty conversion with duration 0.
    final empty = EmbeddedAnimationAdapter.convertAnimation(
      modelRoot: root,
      skeleton: skeleton,
      animation: Animation(name: 'Empty'),
      id: 'empty',
    );
    expect(empty.id, 'empty');
    expect(empty.duration, 0);
    expect(empty.tracks, isEmpty);
    validateMotionClip(empty, skeleton: skeleton);

    // Non-skeletal animation on the visible node tree: channels for Prop are
    // ignored, the visible model is not bound or modified.
    final bytes = File(cpuFixturePath).readAsBytesSync();
    expect(bytes, isNotEmpty);
    // Reuse the fixture's real animations but restrict the skeleton to none of
    // their targets: all channels are unmapped and no tracks are emitted.
    final fixture = await loadFixtureModel();
    final fixtureSkeleton = buildFixtureSkeleton(fixture);
    final unrelatedSkeleton = SkeletonDefinition.build(
      joints: const [
        SkeletonJointInput(
          id: 'Unrelated',
          name: 'Unrelated',
          path: 'Unrelated/Root',
          restTranslation: [0, 0, 0],
          restRotation: [0, 0, 0, 1],
          restScale: [1, 1, 1],
        ),
      ],
    );
    expect(unrelatedSkeleton.fingerprint, isNot(fixtureSkeleton.fingerprint));
    for (final animation in fixture.parsedAnimations) {
      final clip = EmbeddedAnimationAdapter.convertAnimation(
        modelRoot: fixture,
        skeleton: unrelatedSkeleton,
        animation: animation,
        id: animation.name,
      );
      expect(clip.tracks, isEmpty);
      expect(clip.duration, closeTo(animation.endTime, 1e-9));
      expect(clip.metadata['convertedTracks'], 0);
      validateMotionClip(clip, skeleton: unrelatedSkeleton);
    }

    // Duplicate and unnamed animation names get deterministic unique ids.
    fixture.addParsedAnimation(Animation(name: 'Duplicate'));
    fixture.addParsedAnimation(Animation(name: 'Duplicate'));
    fixture.addParsedAnimation(Animation(name: ''));
    final all = EmbeddedAnimationAdapter.convertAll(
      modelRoot: fixture,
      skeleton: fixtureSkeleton,
    );
    final ids = all.map((clip) => clip.id).toList();
    expect(ids.toSet().length, ids.length);
    expect(ids.sublist(ids.length - 3), [
      'Duplicate',
      'Duplicate_5',
      'animation_6',
    ]);

    // Invalid sample rate and empty id fail with structured diagnostics.
    expect(
      () => EmbeddedAnimationAdapter.convertAnimation(
        modelRoot: root,
        skeleton: skeleton,
        animation: Animation(name: 'Empty'),
        id: 'bad-rate',
        sampleRateHz: 0,
      ),
      throwsA(
        isA<SceneLocomotionException>().having(
          (error) => error.diagnostics.map((d) => d.code),
          'codes',
          contains('adapter.invalid_sample_rate'),
        ),
      ),
    );
    expect(
      () => EmbeddedAnimationAdapter.convertAnimation(
        modelRoot: root,
        skeleton: skeleton,
        animation: Animation(name: 'Empty'),
        id: '',
      ),
      throwsA(isA<SceneLocomotionException>()),
    );
  });
}
