import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_locomotion/src/import/import_cache.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

import 'support/e2e_support.dart';

/// Explicitly-invoked renderer check for SL-016 (not discovered by plain
/// `flutter test` because the filename does not end in `_test.dart`):
///
///   fvm flutter test --no-pub --enable-impeller --enable-flutter-gpu \
///     test/import/e2e/renderer_load_check.dart
///
/// It runs the real import CLI for the GLB sample bundle, loads the published
/// character.glb into Flutter Scene, binds it through FlutterSceneBinding,
/// selects/loads clips from the public MotionLibrary and commits sampled poses
/// to the renderer nodes. Compares actual RGBA readbacks at a fixed camera.
/// Set SL016_FRAME_DIR to retain the corresponding evidence PNGs.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'imported GLB library loads through MotionLibrary and renders through FlutterSceneBinding',
    () async {
      final root = createFixtureWorkspace();
      addTearDown(() {
        final dir = Directory(root);
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final out = '$root/renderer_out';
      final cold = await runImportCliProcess(<String>[
        '--config',
        '$root/configs/e2e_glb_bundle.json',
        '--output',
        out,
      ], workingDirectory: root);
      expect(cold.exitCode, 0, reason: cold.toString());

      FlutterScene.ensureInitialized();
      final frames = await _ActionFrames.create();
      addTearDown(frames.scene.dispose);
      final loaded = await loadImportedLibrary(out, scene: frames.scene);
      frames.scene.add(loaded.model);
      addTearDown(loaded.binding.detach);
      addTearDown(loaded.library.dispose);
      expect(loaded.skeleton.jointCount, 20);
      expect(loaded.library.clipIds, <String>['idle', 'run', 'walk']);
      expect(loaded.library.resolveId('walk'), 'walk');
      expect(loaded.library.entryFor('walk')!.contentId, isNotEmpty);
      expect(loaded.binding.modelRoot.children, isNotEmpty);

      final clipsReport = <String, Object?>{};
      final report = <String, Object?>{
        'output': out,
        'libraryManifestSha': importBytesSha256Hex(
          File('$out/library.json').readAsBytesSync(),
        ),
        'characterGlbSha': importBytesSha256Hex(
          File('$out/${loaded.library.characterAssetPath}').readAsBytesSync(),
        ),
        'skeletonFingerprint': loaded.skeleton.fingerprint,
        'clips': clipsReport,
      };
      final positionsByClip = <String, Map<String, List<double>>>{};
      var expectedCommits = 0;
      for (final id in loaded.library.clipIds) {
        final lease = await loaded.library.acquire(id);
        final clip = lease.clip;
        final clipPositions = <String, List<double>>{};
        for (final fraction in <double>[0.0, 0.25, 0.5]) {
          final time = clip.duration * fraction;
          final pose = sampleClip(clip, loaded.skeleton, time);
          loaded.binding.commitPose(pose);
          expectedCommits++;
          await frames.capture('glb', id, fraction);
          final samples = <double>[
            ...jointWorldPosition(loaded.binding, loaded.skeleton, 'hips'),
            ...jointWorldPosition(loaded.binding, loaded.skeleton, 'leftFoot'),
          ];
          clipPositions[fraction.toStringAsFixed(2)] = samples;
          for (final value in samples) {
            expect(value.isFinite, isTrue, reason: '$id @ $fraction');
          }
        }
        positionsByClip[id] = clipPositions;
        clipsReport[id] = <String, Object?>{
          'duration': clip.duration,
          'skeletonFingerprint': clip.skeletonFingerprint,
          'positions': clipPositions,
        };
        expect(clip.skeletonFingerprint, loaded.skeleton.fingerprint);
        lease.release();
      }
      expect(loaded.binding.commitCount, expectedCommits);
      expect(loaded.binding.presentedCommitCount, expectedCommits);
      for (final record in loaded.binding.commitLog) {
        expect(record.commitsInWindow, 1);
      }
      report['rendered'] = frames.compare(loaded.library.clipIds);

      // Check joint displacement separately from the rendered silhouette.
      final idle = positionsByClip['idle']!['0.25']!;
      final walk = positionsByClip['walk']!['0.25']!;
      final runClip = positionsByClip['run']!['0.25']!;
      double distance(List<double> a, List<double> b) {
        var maxDelta = 0.0;
        for (var i = 0; i < a.length; i++) {
          final delta = (a[i] - b[i]).abs();
          if (delta > maxDelta) maxDelta = delta;
        }
        return maxDelta;
      }

      expect(distance(idle, walk), greaterThan(0.01));
      expect(distance(walk, runClip), greaterThan(0.01));
      final walkStart = positionsByClip['walk']!['0.00']!;
      final walkMid = positionsByClip['walk']!['0.50']!;
      expect(distance(walkStart, walkMid), greaterThan(0.01));

      // Reset restores bound nodes to the imported model rest pose.
      loaded.binding.resetToRest();
      final restHips = jointWorldPosition(
        loaded.binding,
        loaded.skeleton,
        'hips',
      );
      expect(restHips[1], closeTo(1.0, 1e-3));
      expect(restHips[0], closeTo(0.0, 1e-3));

      // Residency: a released clip reloads from the library cache without a read.
      final beforeStats = loaded.library.stats;
      final reacquired = await loaded.library.acquire('walk');
      expect(reacquired.id, 'walk');
      expect(loaded.library.stats.cacheHits, beforeStats.cacheHits + 1);
      reacquired.release();

      stdout.writeln('SL016_RENDER_EVIDENCE=${jsonEncode(report)}');
    },
  );

  test(
    'FBX published character.glb binds without jointOverrides and plays clips through MotionLibrary',
    () async {
      final blender = resolveBlenderExecutable();
      expect(
        blender,
        isNotNull,
        reason:
            'Blender 4.2 LTS or 5.x is required to render-check the FBX '
            'sample output; set BLENDER_BIN or install Blender.',
      );
      final root = createFixtureWorkspace();
      addTearDown(() {
        final dir = Directory(root);
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final out = '$root/fbx_renderer_out';
      final run = await runImportCliProcess(<String>[
        '--config',
        '$root/configs/skinned_mixamo_fbx.json',
        '--output',
        out,
        '--blender',
        blender!,
      ], workingDirectory: root);
      expect(run.exitCode, 0, reason: run.toString());

      FlutterScene.ensureInitialized();
      final frames = await _ActionFrames.create();
      addTearDown(frames.scene.dispose);
      final loaded = await loadImportedLibrary(out, scene: frames.scene);
      frames.scene.add(loaded.model);
      addTearDown(loaded.binding.detach);
      addTearDown(loaded.library.dispose);
      expect(loaded.skeleton.jointCount, 20);
      expect(
        loaded.skeleton.joints.every((j) => j.path.startsWith('MixamoRig/')),
        isTrue,
      );
      expect(loaded.library.clipIds, <String>['run', 'walk']);
      // Binding succeeded without jointOverrides; every runtime joint maps to
      // a real scene node through the normalized skeleton paths.
      for (var index = 0; index < loaded.skeleton.jointCount; index++) {
        expect(
          loaded.binding.nodeForJoint(index),
          isNotNull,
          reason: 'joint $index bound without overrides',
        );
      }

      final clipsReport = <String, Object?>{};
      final report = <String, Object?>{
        'output': '<temp-workspace>/fbx_renderer_out',
        'skeletonFingerprint': loaded.skeleton.fingerprint,
        'jointCount': loaded.skeleton.jointCount,
        'jointOverridesUsed': false,
        'clips': clipsReport,
      };
      final positionsByClip = <String, Map<String, List<double>>>{};
      var expectedCommits = 0;
      for (final id in loaded.library.clipIds) {
        final lease = await loaded.library.acquire(id);
        final clip = lease.clip;
        expect(clip.skeletonFingerprint, loaded.skeleton.fingerprint);
        final clipPositions = <String, List<double>>{};
        for (final fraction in <double>[0.0, 0.25, 0.5]) {
          final pose = sampleClip(
            clip,
            loaded.skeleton,
            clip.duration * fraction,
          );
          loaded.binding.commitPose(pose);
          expectedCommits++;
          await frames.capture('fbx', id, fraction);
          final samples = <double>[
            ...jointWorldPosition(loaded.binding, loaded.skeleton, 'hips'),
            ...jointWorldPosition(loaded.binding, loaded.skeleton, 'leftFoot'),
          ];
          clipPositions[fraction.toStringAsFixed(2)] = samples;
          for (final value in samples) {
            expect(value.isFinite, isTrue, reason: '$id @ $fraction');
          }
        }
        positionsByClip[id] = clipPositions;
        clipsReport[id] = <String, Object?>{
          'duration': clip.duration,
          'skeletonFingerprint': clip.skeletonFingerprint,
          'positions': clipPositions,
        };
        lease.release();
      }
      expect(loaded.binding.commitCount, expectedCommits);
      expect(loaded.binding.presentedCommitCount, expectedCommits);
      for (final record in loaded.binding.commitLog) {
        expect(record.commitsInWindow, 1);
      }
      report['rendered'] = frames.compare(loaded.library.clipIds);
      double distance(List<double> a, List<double> b) {
        var maxDelta = 0.0;
        for (var i = 0; i < a.length; i++) {
          final delta = (a[i] - b[i]).abs();
          if (delta > maxDelta) maxDelta = delta;
        }
        return maxDelta;
      }

      expect(
        distance(
          positionsByClip['walk']!['0.25']!,
          positionsByClip['run']!['0.25']!,
        ),
        greaterThan(0.01),
      );
      expect(
        distance(
          positionsByClip['walk']!['0.00']!,
          positionsByClip['walk']!['0.50']!,
        ),
        greaterThan(0.01),
      );
      loaded.binding.resetToRest();
      final restHips = jointWorldPosition(
        loaded.binding,
        loaded.skeleton,
        'hips',
      );
      expect(restHips[1], closeTo(1.0, 1e-3));
      stdout.writeln('SL016_FBX_RENDER_EVIDENCE=${jsonEncode(report)}');
    },
  );
}

/// No animation on the camera or lights. Compare each action with the empty
/// scene and with the other actions, and measure repeated-frame noise.
final class _ActionFrames {
  final scene = Scene();
  final camera = PerspectiveCamera(
    fovRadiansY: .68,
    position: Vector3(1.9, 1.3, 3.8),
    target: Vector3(.1, .85, 0),
  );
  final _images = <String, Uint8List>{};
  late final Uint8List _empty;
  var _repeatDelta = 0;

  static Future<_ActionFrames> create() async {
    final frames = _ActionFrames();
    await Scene.initializeStaticResources();
    expect(Scene.isReadyToRender, isTrue);
    frames._empty = await frames._read();
    return frames;
  }

  Future<void> capture(String format, String id, double fraction) async {
    final suffix = (fraction * 100).round().toString().padLeft(3, '0');
    final image = await _read(filename: '${format}_${id}_$suffix.png');
    expect(
      _changed(_empty, image),
      greaterThan(256),
      reason: 'empty $format $id frame at $fraction',
    );
    if (fraction != .25) return;
    _images[id] = image;
    // Render again without a new pose to measure GPU noise and tick drift.
    final delta = _changed(image, await _read());
    if (delta > _repeatDelta) _repeatDelta = delta;
  }

  Map<String, Object> compare(Iterable<String> clipIds) {
    final foreground = <String, int>{};
    final pairs = <String, int>{};
    final ids = clipIds.toList();
    expect(ids.length, greaterThanOrEqualTo(2));
    for (var i = 0; i < ids.length; i++) {
      final id = ids[i];
      final frame = _images[id]!;
      foreground[id] = _changed(_empty, frame);
      expect(foreground[id], greaterThan(256), reason: 'empty $id frame');
      for (final other in ids.take(i)) {
        final count = _changed(frame, _images[other]!);
        pairs['$other/$id'] = count;
        expect(
          count,
          greaterThan(32 + _repeatDelta),
          reason: '$other and $id must differ beyond repeated-frame noise',
        );
      }
    }
    return {
      'viewport': [640, 480],
      'fraction': 0.25,
      'foregroundPixels': foreground,
      'maxRepeatDeltaPixels': _repeatDelta,
      'changedPixels': pairs,
    };
  }

  static int _changed(Uint8List a, Uint8List b) {
    var count = 0;
    for (var i = 0; i < a.length; i += 4) {
      for (var c = 0; c < 4; c++) {
        if ((a[i + c] - b[i + c]).abs() > 12) {
          count++;
          break;
        }
      }
    }
    return count;
  }

  Future<Uint8List> _read({String? filename}) async {
    final recorder = ui.PictureRecorder();
    scene.render(
      camera,
      ui.Canvas(recorder),
      viewport: const ui.Rect.fromLTWH(0, 0, 640, 480),
      pixelRatio: 1,
    );
    final picture = recorder.endRecording();
    try {
      final image = await picture.toImage(640, 480);
      try {
        final dir = Platform.environment['SL016_FRAME_DIR'];
        if (filename != null && dir != null && dir.isNotEmpty) {
          Directory(dir).createSync(recursive: true);
          final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
          File('$dir/$filename').writeAsBytesSync(
            png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
          );
        }
        final data = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        return Uint8List.fromList(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
      } finally {
        image.dispose();
      }
    } finally {
      picture.dispose();
    }
  }
}
