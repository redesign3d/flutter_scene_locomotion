import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

import '../../bin/import.dart' as cli;

/// Explicit GPU-enabled FBX target-skeleton binding check for SL-009/SL-016:
///
///   fvm flutter test --no-pub --enable-impeller --enable-flutter-gpu \
///     test/import/cli_fbx_binding_check.dart
///
/// It runs the production CLI on the real SL-016 Mixamo FBX fixtures, loads
/// the published `character.glb` through Flutter Scene, binds it with
/// `FlutterSceneBinding.bind` using no `jointOverrides`, and commits a sampled
/// clip pose. It is not named `*_test.dart` so plain GPU-free test runs skip
/// it; the structural path/rest and CLI behavior are covered by
/// `test/import/cli_fbx_test.dart`.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'FBX CLI target skeleton binds character.glb without jointOverrides',
    () async {
      String? blender = Platform.environment['BLENDER_BIN'];
      if (blender == null || blender.isEmpty || !File(blender).existsSync()) {
        blender = <String>[
          '/Applications/Blender.app/Contents/MacOS/Blender',
          '/Applications/Blender 2.app/Contents/MacOS/Blender',
        ].where((path) => File(path).existsSync()).firstOrNull;
      }
      blender ??= '';
      expect(
        blender.isNotEmpty && File(blender).existsSync(),
        isTrue,
        reason: 'Blender 4.2 LTS or 5.x is required for the FBX binding check.',
      );
      final temp = Directory.systemTemp.createTempSync('sl009 bind café ');
      addTearDown(() {
        if (temp.existsSync()) temp.deleteSync(recursive: true);
      });
      final root = temp.path;
      void copyFixture(String repoRelative, String relative) {
        final source = File('${Directory.current.path}/$repoRelative');
        final target = File('$root/$relative')
          ..parent.createSync(recursive: true);
        source.copySync(target.path);
      }

      copyFixture(
        'test/import/e2e/fixtures/fbx/mixamo_full_character.fbx',
        'fixtures/fbx/mixamo_full_character.fbx',
      );
      copyFixture(
        'test/import/e2e/fixtures/fbx/motions/mixamo_walk.fbx',
        'fixtures/fbx/motions/mixamo_walk.fbx',
      );
      final config = <String, Object?>{
        'schemaVersion': 1,
        'skeleton': 'fixtures/fbx/mixamo_full_character.fbx',
        'animations': ['fixtures/fbx/motions/mixamo_walk.fbx'],
        'output': 'out',
        'profile': 'mixamo',
        'clips': [
          {
            'source': 'fixtures/fbx/motions/mixamo_walk.fbx',
            'clipId': 'walk',
            'contactPolicy': {'enabled': false},
          },
        ],
      };
      File('$root/config.json').writeAsStringSync(jsonEncode(config));
      final out = StringBuffer();
      final err = StringBuffer();
      final exitCode = await cli.runImportCli(
        <String>['--config', 'config.json', '--blender', blender],
        out: out,
        err: err,
        workingDirectory: root,
      );
      expect(exitCode, 0, reason: '${err.toString()}\n${out.toString()}');

      FlutterScene.ensureInitialized();
      final skeleton = SkeletonDefinition.fromJson(
        jsonDecode(File('$root/out/skeleton.json').readAsStringSync())
            as Map<String, Object?>,
      );
      final model = await Node.fromGlbBytes(
        File('$root/out/character.glb').readAsBytesSync(),
      );
      final binding = FlutterSceneBinding.bind(
        modelRoot: model,
        skeleton: skeleton,
      );
      final library = await MotionLibrary.open(
        skeleton: skeleton,
        source: _FileSource('$root/out'),
        manifestPath: '$root/out/library.json',
      );
      final lease = await library.acquire('walk');
      final pose = PoseBuffer(skeleton);
      ClipSampler(
        lease.clip,
        skeleton: skeleton,
      ).sampleAt(pose, lease.clip.duration * 0.25);
      binding.commitPose(pose);
      expect(binding.commitCount, 1);
      expect(skeleton.fingerprint, lease.clip.skeletonFingerprint);
      for (final value in pose.translations) {
        expect(value.isFinite, isTrue);
      }
      lease.release();
      library.dispose();
      binding.detach();
      stdout.writeln(
        'SL009_FBX_BIND_EVIDENCE=${jsonEncode(<String, Object?>{'skeletonFingerprint': skeleton.fingerprint, 'jointCount': skeleton.jointCount, 'rootId': skeleton[0].id, 'rootPath': skeleton[0].path, 'jointOverrides': 0, 'commitCount': binding.commitCount})}',
      );
    },
  );
}

final class _FileSource implements MotionByteSource {
  _FileSource(this.base);
  final String base;

  @override
  Future<Uint8List> load(String path) async {
    final resolved = path.startsWith('/') ? path : '$base/$path';
    return File(resolved).readAsBytes();
  }
}
