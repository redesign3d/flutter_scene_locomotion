import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'package:flutter_scene_locomotion/src/import/gltf_parser.dart';
import 'package:flutter_scene_locomotion/src/import/import_paths.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';

import '../../bin/import.dart' as cli;

final class _CliResult {
  const _CliResult(this.exitCode, this.out, this.err);
  final int exitCode;
  final String out;
  final String err;
}

Future<_CliResult> _run(List<String> args, String workingDirectory) async {
  final out = StringBuffer();
  final err = StringBuffer();
  final code = await cli.runImportCli(
    args,
    out: out,
    err: err,
    workingDirectory: workingDirectory,
  );
  return _CliResult(code, out.toString(), err.toString());
}

String _repoPath(String relative) =>
    importNormalizePath(importJoinPath(Directory.current.path, relative));

String _resolveBlender() {
  final env = Platform.environment['BLENDER_BIN'];
  if (env != null && env.isNotEmpty && File(env).existsSync()) return env;
  for (final candidate in <String>[
    '/Applications/Blender.app/Contents/MacOS/Blender',
    '/Applications/Blender 2.app/Contents/MacOS/Blender',
  ]) {
    if (File(candidate).existsSync()) return candidate;
  }
  fail(
    'Blender 4.2 LTS or 5.x is required for the FBX CLI test; set '
    'BLENDER_BIN or install Blender at /Applications/Blender.app.',
  );
}

void _copyFixture(String sourceRelative, String destination) {
  final target = File(destination);
  target.parent.createSync(recursive: true);
  File(_repoPath(sourceRelative)).copySync(target.path);
}

Map<String, Object?> _decodeMap(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;

Future<void> _expectTargetMatchesCharacterGlb(
  String outputDirectory,
  Map<String, Object?> skeletonJson,
) async {
  final definition = SkeletonDefinition.fromJson(skeletonJson);
  final glbBytes = File('$outputDirectory/character.glb').readAsBytesSync();
  final characterAsset = await GltfImporter.parseBytes(
    Uint8List.fromList(glbBytes),
    options: const GltfImportOptions(
      sourceId: 'character.glb',
      basis: SourceBasis.runtime,
      includeCharacterBytes: false,
    ),
  );
  final glbSkeleton = characterAsset.skeleton;
  final targetPaths = {for (final joint in definition.joints) joint.path};
  final glbById = <String, SourceJoint>{
    for (final joint in glbSkeleton.joints) joint.id: joint,
  };
  final glbByPath = <String, SourceJoint>{
    for (final joint in glbSkeleton.joints) joint.path: joint,
  };
  for (final joint in definition.joints) {
    final glbJoint = glbByPath[joint.path];
    expect(
      glbJoint,
      isNotNull,
      reason:
          'target joint "${joint.id}" path "${joint.path}" must exist '
          'in character.glb',
    );
    final sourceJoint = glbJoint!;
    for (var k = 0; k < 3; k++) {
      expect(
        joint.restTranslation[k],
        closeTo(sourceJoint.restTranslation[k], 1e-9),
        reason: '${joint.id} translation[$k]',
      );
      expect(
        joint.restScale[k],
        closeTo(sourceJoint.restScale[k], 1e-9),
        reason: '${joint.id} scale[$k]',
      );
    }
    for (var k = 0; k < 4; k++) {
      expect(
        joint.restRotation[k],
        closeTo(sourceJoint.restRotation[k], 1e-9),
        reason: '${joint.id} rotation[$k]',
      );
    }
    if (joint.parent < 0) continue;
    final expectedParentPath = definition[joint.parent].path;
    // The nearest kept ancestor of the GLB joint must be the target parent.
    var actualParentPath = sourceJoint.parentId == null
        ? null
        : glbById[sourceJoint.parentId]?.path;
    while (actualParentPath != null &&
        !targetPaths.contains(actualParentPath)) {
      final parentJoint = glbByPath[actualParentPath];
      actualParentPath = parentJoint?.parentId == null
          ? null
          : glbById[parentJoint!.parentId]?.path;
    }
    expect(actualParentPath, expectedParentPath, reason: '${joint.id} parent');
  }
}

void main() {
  late Directory temp;
  late String root;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('sl009 fbx café ');
    root = importNormalizePath(temp.path);
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test(
    'generic FBX CLI imports SL-010 skinned + animation FBX onto character.glb target',
    () async {
      final blender = _resolveBlender();
      _copyFixture(
        'test/import/fbx/fixtures/skinned_character.fbx',
        '$root/fixtures/skinned_character.fbx',
      );
      _copyFixture(
        'test/import/fbx/fixtures/take_plain_30fps.fbx',
        '$root/fixtures/motions/take_plain_30fps.fbx',
      );
      final skeletonBefore = File(
        '$root/fixtures/skinned_character.fbx',
      ).readAsBytesSync();
      final animationBefore = File(
        '$root/fixtures/motions/take_plain_30fps.fbx',
      ).readAsBytesSync();
      File('$root/config.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'skeleton': 'fixtures/skinned_character.fbx',
          'animations': ['fixtures/motions'],
          'output': 'out',
          'profile': 'generic',
          'clips': [
            {
              'take': 'PlainMarch',
              'clipId': 'plain_march',
              'contactPolicy': {'enabled': false},
            },
          ],
        }),
      );

      final result = await _run(<String>[
        '--config',
        'config.json',
        '--blender',
        blender,
      ], root);
      expect(result.exitCode, 0, reason: '${result.err}\n${result.out}');
      final report = _decodeMap('$root/out/import-report.json');
      expect(report['result'], 'succeeded');
      expect(report['profile'], 'generic');
      expect(report['errorCodes'], isEmpty);
      final blenderInfo =
          (report['toolVersions']! as Map)['blender'] as Map<String, Object?>;
      expect(blenderInfo['status'], 'available');
      expect(blenderInfo['supported'], isTrue);
      final skeletonSummary = report['skeleton']! as Map<String, Object?>;
      expect(skeletonSummary['targetSource'], 'character.glb');
      expect(skeletonSummary['jointCount'], 14);

      final skeletonJson = _decodeMap('$root/out/skeleton.json');
      final definition = SkeletonDefinition.fromJson(skeletonJson);
      expect(definition.jointCount, 14);
      expect(definition.roots, hasLength(1));
      expect(definition[0].path, 'MixamoRig/mixamorig:Hips');
      await _expectTargetMatchesCharacterGlb('$root/out', skeletonJson);

      final manifest = MotionManifest.fromJsonString(
        File('$root/out/library.json').readAsStringSync(),
      );
      expect(manifest.skeletonFingerprint, definition.fingerprint);
      expect(manifest.clips.map((entry) => entry.id).toList(), <String>[
        'plain_march',
      ]);
      final clip = MotionClipCodec.decode(
        File('$root/out/clips/plain_march.motion').readAsBytesSync(),
        skeleton: definition,
      );
      expect(clip.id, 'plain_march');
      expect(clip.duration, closeTo(1.5, 0.05));
      expect(clip.tracks, isNotEmpty);
      expect(clip.skeletonFingerprint, definition.fingerprint);

      final takes = (report['takes']! as List).cast<Map<String, Object?>>();
      expect(takes, hasLength(1));
      final take = takes.single;
      expect(take['result'], 'succeeded');
      expect(take['classification'], startsWith('compatible'));
      expect(take['source'], '$root/fixtures/motions/take_plain_30fps.fbx');
      final settings = take['settings']! as Map<String, Object?>;
      expect(settings['source'], '$root/fixtures/motions/take_plain_30fps.fbx');
      expect(settings['sourceRef'], 'fixtures/motions/take_plain_30fps.fbx');
      final manifestEntry =
          (manifest.clips.single.metadata['settings']! as Map<String, Object?>);
      expect(manifestEntry['source'], 'fixtures/motions/take_plain_30fps.fbx');
      expect(
        File('$root/fixtures/skinned_character.fbx').readAsBytesSync(),
        skeletonBefore,
      );
      expect(
        File('$root/fixtures/motions/take_plain_30fps.fbx').readAsBytesSync(),
        animationBefore,
      );
    },
  );

  test(
    'mixamo FBX CLI imports animation-only FBX onto character.glb target for binding',
    () async {
      final blender = _resolveBlender();
      _copyFixture(
        'test/import/e2e/fixtures/fbx/mixamo_full_character.fbx',
        '$root/fixtures/fbx/mixamo_full_character.fbx',
      );
      _copyFixture(
        'test/import/e2e/fixtures/fbx/motions/mixamo_walk.fbx',
        '$root/fixtures/fbx/motions/mixamo_walk.fbx',
      );
      File('$root/config.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'skeleton': 'fixtures/fbx/mixamo_full_character.fbx',
          'animations': ['fixtures/fbx/motions'],
          'output': 'out',
          'profile': 'mixamo',
          'clips': [
            {
              'source': 'fixtures/fbx/motions/mixamo_walk.fbx',
              'clipId': 'walk',
              'contactPolicy': {'enabled': false},
            },
          ],
        }),
      );

      final result = await _run(<String>[
        '--config',
        'config.json',
        '--blender',
        blender,
      ], root);
      expect(result.exitCode, 0, reason: '${result.err}\n${result.out}');
      final report = _decodeMap('$root/out/import-report.json');
      expect(report['result'], 'succeeded');
      expect(report['profile'], 'mixamo');
      expect(report['errorCodes'], isEmpty);
      final skeletonSummary = report['skeleton']! as Map<String, Object?>;
      expect(skeletonSummary['targetSource'], 'character.glb');
      expect(skeletonSummary['jointCount'], 20);

      final skeletonJson = _decodeMap('$root/out/skeleton.json');
      final definition = SkeletonDefinition.fromJson(skeletonJson);
      expect(definition.jointCount, 20);
      expect(definition.roots, hasLength(1));
      expect(definition[0].id, 'hips');
      expect(definition[0].path, 'MixamoRig/mixamorig:Hips');
      expect(definition[0].restTranslation, <double>[0, 1, 0]);
      expect(definition[0].restRotation, <double>[0, 0, 0, 1]);
      await _expectTargetMatchesCharacterGlb('$root/out', skeletonJson);

      final manifest = MotionManifest.fromJsonString(
        File('$root/out/library.json').readAsStringSync(),
      );
      expect(manifest.skeletonFingerprint, definition.fingerprint);
      expect(manifest.clips.map((entry) => entry.id).toList(), <String>[
        'walk',
      ]);
      final clip = MotionClipCodec.decode(
        File('$root/out/clips/walk.motion').readAsBytesSync(),
        skeleton: definition,
      );
      expect(clip.id, 'walk');
      expect(clip.duration, closeTo(1.0, 0.05));
      expect(clip.tracks, isNotEmpty);
      expect(clip.rootTrack, isNotNull);
      expect(clip.rootTrack!.jointIndex, definition.indexOfId('hips'));
      final take = (report['takes']! as List)
          .cast<Map<String, Object?>>()
          .single;
      expect(take['result'], 'succeeded');
      expect(take['classification'], startsWith('compatible'));
      final settings = take['settings']! as Map<String, Object?>;
      expect(settings['source'], '$root/fixtures/fbx/motions/mixamo_walk.fbx');
      expect(settings['sourceRef'], 'fixtures/fbx/motions/mixamo_walk.fbx');
      final manifestSettings =
          manifest.clips.single.metadata['settings']! as Map<String, Object?>;
      expect(
        manifestSettings['source'],
        'fixtures/fbx/motions/mixamo_walk.fbx',
      );
    },
  );
}
