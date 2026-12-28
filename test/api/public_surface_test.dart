import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

/// Consumer-defined binding built only from the public barrel.
final class _PublicBinding implements PoseBinding {
  _PublicBinding(this.skeleton);

  @override
  final SkeletonDefinition skeleton;

  @override
  bool isAttached = true;

  int commitCount = 0;
  int detachCount = 0;
  int lastJointCount = 0;

  @override
  void commitPose(PoseBuffer pose) {
    commitCount += 1;
    lastJointCount = pose.jointCount;
  }

  @override
  void detach() {
    detachCount += 1;
    isAttached = false;
  }
}

void main() {
  test('consumer using only public imports compiles and runs lifecycle', () {
    final skeleton = SkeletonDefinition.build(
      joints: const <SkeletonJointInput>[
        SkeletonJointInput(
          id: 'root',
          name: 'Root',
          path: 'Root',
          restTranslation: <double>[0, 0, 0],
          restRotation: <double>[0, 0, 0, 1],
          restScale: <double>[1, 1, 1],
        ),
        SkeletonJointInput(
          id: 'tip',
          name: 'Tip',
          path: 'Root/Tip',
          parentId: 'root',
          restTranslation: <double>[0, 1, 0],
          restRotation: <double>[0, 0, 0, 1],
          restScale: <double>[1, 1, 1],
        ),
      ],
    );
    final graph = AnimationGraph(
      id: 'public-consumer',
      parameterSchema: const <String>['speed'],
      skeletonFingerprint: skeleton.fingerprint,
    );
    final compiled = graph.compile(
      skeleton: skeleton,
      parameters: AnimationParameters(<String, Object?>{'speed': 2.0}),
    );
    final binding = _PublicBinding(skeleton);
    final instance = compiled.createInstance(binding: binding);

    expect(instance.state, LifecycleState.bound);
    instance.step(1 / 60);
    expect(instance.commit(), isTrue);
    expect(instance.apply(), isTrue);
    expect(binding.commitCount, 2);
    expect(binding.lastJointCount, 2);
    expect(instance.snapshot().stepCount, 1);

    instance.seek(0.5);
    instance.reset();
    instance.pause();
    instance.resume();
    instance.detach();
    expect(binding.detachCount, 1);
    expect(instance.state, LifecycleState.created);

    instance.bind(_PublicBinding(skeleton));
    instance.dispose();
    instance.dispose();
    expect(instance.state, LifecycleState.disposed);

    final Diagnostic diagnostic = const Diagnostic(
      stage: 'consumer',
      code: 'example',
      severity: DiagnosticSeverity.info,
      message: 'public surface check',
    );
    expect(diagnostic.toJson()['code'], 'example');
    expect(
      SceneLocomotionException(<Diagnostic>[diagnostic]),
      isA<Exception>(),
    );
  });

  test('public MotionLibrary.open loads and leases a clip', () async {
    final skeleton = SkeletonDefinition.build(
      joints: const <SkeletonJointInput>[
        SkeletonJointInput(
          id: 'root',
          name: 'Root',
          path: 'Root',
          restTranslation: <double>[0, 0, 0],
          restRotation: <double>[0, 0, 0, 1],
          restScale: <double>[1, 1, 1],
        ),
        SkeletonJointInput(
          id: 'tip',
          name: 'Tip',
          path: 'Root/Tip',
          parentId: 'root',
          restTranslation: <double>[0, 1, 0],
          restRotation: <double>[0, 0, 0, 1],
          restScale: <double>[1, 1, 1],
        ),
      ],
    );
    final clip = MotionClip(
      id: 'walk',
      skeletonFingerprint: skeleton.fingerprint,
      duration: 1.0,
      tracks: <MotionTrack>[
        MotionTrack(
          jointIndex: 1,
          channel: MotionChannel.translation,
          interpolation: MotionInterpolation.linear,
          times: Float64List.fromList(<double>[0.0, 1.0]),
          values: Float64List.fromList(<double>[0, 1, 0, 0, 1.5, 0]),
        ),
      ],
      metadata: const <String, Object?>{'source': 'public-api-test'},
    );
    final clipBytes = MotionClipCodec.encode(clip);
    final inspected = MotionClipCodec.inspect(clipBytes);
    expect(inspected['id'], 'walk');
    final manifest = MotionManifest(
      skeletonFingerprint: skeleton.fingerprint,
      clips: <MotionClipEntry>[
        MotionClipEntry(
          id: 'walk',
          path: 'clips/walk.motion',
          contentId: inspected['contentId'] as String,
          byteLength: clipBytes.length,
          duration: clip.duration,
          metadata: const <String, Object?>{
            'aliases': <String>['WALK'],
            'tags': <String>['locomotion'],
          },
        ),
      ],
    );
    final source = MemoryMotionByteSource(<String, Uint8List>{
      'motion/manifest.json': Uint8List.fromList(
        utf8.encode(manifest.toJsonString()),
      ),
      'motion/clips/walk.motion': clipBytes,
    });

    final library = await MotionLibrary.open(
      skeleton: skeleton,
      source: source,
      manifestPath: 'motion/manifest.json',
    );
    expect(library.clipIds, <String>['walk']);
    expect(library.resolveId('WALK'), 'walk');
    expect(library.contains('WALK'), isTrue);

    final lease = await library.acquire('WALK');
    expect(lease.id, 'walk');
    expect(lease.isReleased, isFalse);
    expect(lease.clip.id, 'walk');
    expect(lease.clip.skeletonFingerprint, skeleton.fingerprint);
    expect(lease.clip.duration, 1.0);
    expect(lease.clip.tracks, hasLength(1));
    expect(lease.clip.tracks.single.jointIndex, 1);
    expect(lease.clip.tracks.single.channel, MotionChannel.translation);
    expect(lease.clip.tracks.single.times, <double>[0.0, 1.0]);
    expect(lease.clip.tracks.single.values, <double>[0, 1, 0, 0, 1.5, 0]);
    expect(library.stats.reads, 1);
    expect(library.stats.residentClipCount, 1);
    expect(library.stats.pinnedClipCount, 1);

    lease.release();
    lease.release();
    expect(lease.isReleased, isTrue);
    expect(library.stats.pinnedClipCount, 0);

    library.dispose();
    library.dispose();
    expect(library.stats.residentClipCount, 0);
  });

  test('legacy and library symbols remain available from the barrel', () {
    const Gait gait = (name: 'Walk', strideMetres: 1.7, stanceFraction: 0.55);
    expect(gait.name, 'Walk');
    expect(gait.strideMetres, 1.7);
    expect(gait.stanceFraction, 0.55);

    final Type mixerType = LocomotionMixer;
    expect(mixerType, LocomotionMixer);
    final Type byteSourceType = MotionByteSource;
    expect(byteSourceType, MotionByteSource);
  });
}
