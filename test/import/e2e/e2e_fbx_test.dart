import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'package:flutter_scene_locomotion/src/import/import_cache.dart';
import 'package:flutter_scene_locomotion/src/import/import_config.dart';
import 'package:flutter_scene_locomotion/src/import/import_pipeline.dart';

import 'support/e2e_support.dart';

void main() {
  test(
    'FBX sample config imports animation-only FBX takes onto the target rig and caches them',
    () async {
      final blender = resolveBlenderExecutable();
      expect(
        blender,
        isNotNull,
        reason:
            'Blender 4.2 LTS or 5.x is required for the FBX end-to-end path; '
            'set BLENDER_BIN or install Blender at /Applications/Blender.app.',
      );
      final root = createFixtureWorkspace();
      addTearDown(() {
        final dir = Directory(root);
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final config = '$root/configs/skinned_mixamo_fbx.json';
      final out = '$root/fbx_out';
      final cold = await runImportCliProcess(<String>[
        '--config',
        config,
        '--output',
        out,
        '--blender',
        blender!,
      ], workingDirectory: root);
      expect(cold.exitCode, 0, reason: cold.toString());
      expect(cold.out, contains('imported 2 clip(s) to $out'));
      expect(cold.out, contains('clip run: clips/run.motion'));
      expect(cold.out, contains('clip walk: clips/walk.motion'));

      // Mesh-bearing character output and animation-only takes.
      final characterBytes = File('$out/character.glb').readAsBytesSync();
      expect(characterBytes.length, greaterThan(0));
      final gltf = _gltfHeader(characterBytes);
      expect((gltf['meshes']! as List), isNotEmpty);
      expect((gltf['skins']! as List), isNotEmpty);
      final manifest =
          jsonDecode(File('$out/library.json').readAsStringSync())
              as Map<String, Object?>;
      final clips = (manifest['clips']! as List).cast<Map<String, Object?>>();
      expect(clips.map((clip) => clip['id']).toList(), <String>['run', 'walk']);
      final entryById = <String, Map<String, Object?>>{
        for (final clip in clips) clip['id']! as String: clip,
      };
      expect(
        (entryById['walk']!['metadata']! as Map)['source'],
        containsPair('format', 'fbx'),
      );
      expect(
        (entryById['walk']!['metadata']! as Map)['take'],
        containsPair('name', 'MixamoWalk'),
      );
      expect(
        (entryById['walk']!['metadata']! as Map)['classification'],
        startsWith('compatible'),
      );

      final report =
          jsonDecode(File('$out/import-report.json').readAsStringSync())
              as Map<String, Object?>;
      expect(report['result'], 'succeeded');
      final skeletonSummary = report['skeleton']! as Map<String, Object?>;
      expect(skeletonSummary['format'], 'fbx');
      expect(skeletonSummary['targetSource'], 'character.glb');
      final blenderInfo = (report['toolVersions']! as Map)['blender'] as Map;
      expect(blenderInfo['status'], 'available');
      expect(blenderInfo['supported'], isTrue);
      expect(blenderInfo['version'], isA<String>());
      expect(
        (report['takes']! as List).every(
          (take) => (take as Map)['result'] == 'succeeded',
        ),
        isTrue,
      );

      // Clips decode through MotionLibrary and play on the target skeleton.
      final fbxClips = <String, Object?>{};
      final fbxEvidence = <String, Object?>{
        'blenderVersion': blenderInfo['version'],
        'skeletonFingerprint': manifest['skeletonFingerprint'],
        'clips': fbxClips,
      };
      final opened = await openMotionLibrary(out);
      final skeleton = opened.skeleton;
      expect(skeleton.fingerprint, manifest['skeletonFingerprint']);
      final leftUpperLeg = skeleton.indexOfId('leftUpperLeg');
      expect(leftUpperLeg, isNotNull);
      final hips = skeleton.indexOfId('hips');
      expect(hips, isNotNull);
      for (final id in <String>['run', 'walk']) {
        final lease = await opened.library.acquire(id);
        final clip = lease.clip;
        expect(clip.skeletonFingerprint, skeleton.fingerprint);
        expect(clip.tracks, isNotEmpty);
        final first = sampleClip(clip, skeleton, 0.0);
        final quarter = sampleClip(clip, skeleton, clip.duration * 0.25);
        final half = sampleClip(clip, skeleton, clip.duration * 0.5);
        for (final buffer in <PoseBuffer>[first, quarter, half]) {
          expect(buffer.translations.every((v) => v.isFinite), isTrue);
          expect(buffer.rotations.every((v) => v.isFinite), isTrue);
        }
        // Leg swing animates over the take and the extracted root trajectory
        // carries the Hips travel on the target rig.
        var poseDelta = 0.0;
        for (var i = 0; i < first.translations.length; i++) {
          poseDelta += (first.translations[i] - quarter.translations[i]).abs();
        }
        for (var i = 0; i < first.rotations.length; i++) {
          poseDelta += (first.rotations[i] - quarter.rotations[i]).abs();
        }
        var legRotationDelta = 0.0;
        for (var c = 0; c < 4; c++) {
          legRotationDelta +=
              (first.rotations[leftUpperLeg! * 4 + c] -
                      quarter.rotations[leftUpperLeg * 4 + c])
                  .abs();
        }
        expect(poseDelta, greaterThan(1e-4), reason: '$id pose changes');
        expect(legRotationDelta, greaterThan(1e-4), reason: '$id leg swings');
        expect(clip.rootTrack, isNotNull, reason: '$id extracted root track');
        expect(hips, isNotNull);
        fbxClips[id] = <String, Object?>{
          'duration': clip.duration,
          'skeletonFingerprint': clip.skeletonFingerprint,
          'trackCount': clip.tracks.length,
          'poseDeltaQuarter': poseDelta,
          'leftUpperLegRotationDeltaQuarter': legRotationDelta,
          'hasRootTrack': clip.rootTrack != null,
        };
        if (id == 'walk') {
          expect(clip.duration, closeTo(1.0, 0.05));
        } else {
          expect(clip.duration, closeTo(0.6, 0.05));
        }
        lease.release();
      }
      opened.library.dispose();
      stdout.writeln('SL016_FBX_EVIDENCE=${jsonEncode(fbxEvidence)}');

      // Warm reimport does no conversion: no payload is rewritten.
      final cacheFile = File('$root/fbx_out.import-cache.json');
      expect(cacheFile.existsSync(), isTrue);
      final before = fileMtimes(Directory(out));
      await timestampTick();
      final warm = await runImportCliProcess(<String>[
        '--config',
        config,
        '--output',
        out,
        '--blender',
        blender,
      ], workingDirectory: root);
      expect(warm.exitCode, 0, reason: warm.toString());
      final after = fileMtimes(Directory(out));
      for (final path in <String>[
        'character.glb',
        'skeleton.json',
        'clips/run.motion',
        'clips/walk.motion',
      ]) {
        expect(after[path], before[path], reason: path);
      }

      // Replacing one animation-only FBX source regenerates only that clip.
      final beforeContent = <String, String>{
        for (final clip in clips)
          clip['id']! as String: clip['contentId']! as String,
      };
      File('$root/fixtures/fbx/motions/mixamo_run.fbx').writeAsBytesSync(
        File('$root/fixtures/fbx/motions/mixamo_walk.fbx').readAsBytesSync(),
        flush: true,
      );
      await timestampTick();
      final changed = await runImportCliProcess(<String>[
        '--config',
        config,
        '--output',
        out,
        '--blender',
        blender,
      ], workingDirectory: root);
      expect(changed.exitCode, 0, reason: changed.toString());
      final changedAfter = fileMtimes(Directory(out));
      expect(changedAfter['clips/walk.motion'], before['clips/walk.motion']);
      expect(changedAfter['character.glb'], before['character.glb']);
      expect(
        changedAfter['clips/run.motion']!.isAfter(before['clips/run.motion']!),
        isTrue,
      );
      final manifestAfter =
          jsonDecode(File('$out/library.json').readAsStringSync())
              as Map<String, Object?>;
      final contentAfter = <String, String>{
        for (final clip
            in (manifestAfter['clips']! as List).cast<Map<String, Object?>>())
          clip['id']! as String: clip['contentId']! as String,
      };
      expect(contentAfter['walk'], beforeContent['walk']);
      expect(contentAfter['run'], isNot(beforeContent['run']));
    },
  );

  test(
    'FBX cancellation mid-import leaves prior outputs intact and reports import.cancelled',
    () async {
      final blender = resolveBlenderExecutable();
      expect(
        blender,
        isNotNull,
        reason:
            'Blender 4.2 LTS or 5.x is required for the FBX cancellation test.',
      );
      final root = createFixtureWorkspace();
      addTearDown(() {
        final dir = Directory(root);
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final out = '$root/fbx_cancel_out';
      final priorRun = await runImportCliProcess(<String>[
        '--config',
        '$root/configs/e2e_glb_bundle.json',
        '--output',
        out,
      ], workingDirectory: root);
      expect(priorRun.exitCode, 0, reason: priorRun.toString());
      final priorInv = fileInventory(Directory(out));
      final cacheFile = File('$root/fbx_cancel_out.import-cache.json');
      final priorCache = cacheFile.readAsStringSync();
      final config = await resolveImportConfig(
        cli: ImportCliOverrides(
          configPath: '$root/configs/skinned_mixamo_fbx.json',
          output: out,
          blender: blender,
        ),
        workingDirectory: root,
      );
      final token = ImportCancelToken();
      final timer = Timer(const Duration(milliseconds: 1000), token.cancel);
      final sw = Stopwatch()..start();
      final result = await ImportRunner.run(config, cancel: token);
      sw.stop();
      timer.cancel();
      expect(token.isCancelled, isTrue);
      expect(result.exitCode, 1);
      expect(result.report.errorCodes, contains('import.cancelled'));
      expect(
        sw.elapsedMilliseconds,
        lessThan(3500),
        reason: 'cancellation must stop the Blender import promptly',
      );
      expect(fileInventory(Directory(out)), priorInv);
      expect(cacheFile.readAsStringSync(), priorCache);
      expect(
        Directory('$out/$importStagingDirectoryName').existsSync(),
        isFalse,
      );
      expect(
        Directory('$out/$importObjectsDirectoryName').existsSync(),
        isFalse,
      );
      final opened = await openMotionLibrary(out);
      expect(opened.library.clipIds, <String>['idle', 'run', 'walk']);
      opened.library.dispose();
    },
  );
}

Map<String, Object?> _gltfHeader(List<int> bytes) {
  final view = ByteData.sublistView(Uint8List.fromList(bytes));
  final magic = view.getUint32(0, Endian.little);
  expect(magic, 0x46546c67, reason: 'GLB magic');
  final jsonLength = view.getUint32(12, Endian.little);
  final jsonText = utf8.decode(bytes.sublist(20, 20 + jsonLength));
  return jsonDecode(jsonText) as Map<String, Object?>;
}
