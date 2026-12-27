import 'dart:convert';
import 'dart:io';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_locomotion/src/import/import_cache.dart';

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
/// to the renderer nodes.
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
      final loaded = await loadImportedLibrary(out);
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
          File('$out/character.glb').readAsBytesSync(),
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

      // Poses sampled from distinct clips drive visibly different node transforms.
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
      loaded.library.dispose();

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
      final loaded = await loadImportedLibrary(out);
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
      loaded.library.dispose();
      stdout.writeln('SL016_FBX_RENDER_EVIDENCE=${jsonEncode(report)}');
    },
  );
}
