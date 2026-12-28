import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'package:flutter_scene_locomotion/src/import/import_cache.dart';
import 'package:flutter_scene_locomotion/src/import/import_config.dart';
import 'package:flutter_scene_locomotion/src/import/import_pipeline.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_json.dart';

import 'support/e2e_support.dart';

class _Workspace {
  _Workspace(this.root);
  final String root;

  String get configs => '$root/configs';
  String get fixtures => '$root/fixtures';

  String config(String name) => '$configs/$name';
  String fixture(String relative) => '$fixtures/$relative';
  String output(String name) => '$root/$name';
  String cacheFile(String outputName) => '$root/$outputName.import-cache.json';

  Map<String, Object?> readConfig(String name) =>
      jsonDecode(File(config(name)).readAsStringSync()) as Map<String, Object?>;

  void writeConfig(String name, Map<String, Object?> json) {
    File(config(name)).writeAsStringSync('${jsonEncode(json)}\n');
  }

  Future<CliRun> runCli(List<String> args) =>
      runImportCliProcess(args, workingDirectory: root);
}

Map<String, Object?> _decodeMap(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;

Map<String, int> _clipSizes(Map<String, Object?> manifest) => <String, int>{
  for (final clip in (manifest['clips']! as List).cast<Map<String, Object?>>())
    clip['id']! as String: clip['byteLength']! as int,
};

Map<String, String> _clipContentIds(
  Map<String, Object?> manifest,
) => <String, String>{
  for (final clip in (manifest['clips']! as List).cast<Map<String, Object?>>())
    clip['id']! as String: clip['contentId']! as String,
};

String _readText(String path) => File(path).readAsStringSync();

Map<String, Object?> _artifactIn(
  Map<String, Object?> cache,
  String kind,
  String id,
) {
  return (cache['artifacts']! as List).cast<Map<String, Object?>>().firstWhere(
    (a) => a['kind'] == kind && a['id'] == id,
  );
}

Map<String, String> _artifactKeys(Map<String, Object?> cache) =>
    <String, String>{
      for (final artifact
          in (cache['artifacts']! as List).cast<Map<String, Object?>>())
        '${artifact['kind']}:${artifact['id']}': artifact['key']! as String,
    };

List<String> _changedCategories(
  Map<String, Object?> oldArtifact,
  Map<String, Object?> newArtifact,
) {
  const categories = ImportDependencyKey.categories;
  final oldDeps = (oldArtifact['dependencies']! as Map).cast<String, Object?>();
  final newDeps = (newArtifact['dependencies']! as Map).cast<String, Object?>();
  return <String>[
    for (final category in categories)
      if (canonicalMotionJsonEncode(oldDeps[category]) !=
          canonicalMotionJsonEncode(newDeps[category]))
        category,
  ];
}

void _writeCacheFile(String path, Map<String, Object?> cache) {
  File(path).writeAsStringSync('${canonicalMotionJsonEncode(cache)}\n');
}

void main() {
  late _Workspace ws;

  setUp(() {
    final root = createFixtureWorkspace();
    ws = _Workspace(root);
  });

  tearDown(() {
    final dir = Directory(ws.root);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test(
    'GLB bundle cold run publishes and warm reimport preserves payload mtimes and output bytes',
    () async {
      final out = ws.output('out');
      final cold = await ws.runCli(<String>[
        '--config',
        ws.config('e2e_glb_bundle.json'),
        '--output',
        out,
      ]);
      expect(cold.exitCode, 0, reason: cold.toString());
      expect(cold.out, contains('imported 3 clip(s) to $out'));
      expect(cold.out, contains('clip idle: clips/idle.motion'));
      expect(cold.out, contains('clip run: clips/run.motion'));
      expect(cold.out, contains('clip walk: clips/walk.motion'));

      final inventory = fileInventory(Directory(out));
      expect(inventory.keys.toList()..sort(), <String>[
        'character.glb',
        'clips/idle.motion',
        'clips/run.motion',
        'clips/walk.motion',
        'import-report.json',
        'library.json',
        'skeleton.json',
      ]);
      // character.glb is the source skinned model copied once, byte-identical.
      expect(
        inventory['character.glb']!.sha256,
        importBytesSha256Hex(
          File(ws.fixture('e2e_character.glb')).readAsBytesSync(),
        ),
      );
      expect(
        File('$out/character.glb').readAsBytesSync(),
        File(ws.fixture('e2e_character.glb')).readAsBytesSync(),
      );

      final skeleton = SkeletonDefinition.fromJson(
        _decodeMap('$out/skeleton.json'),
      );
      expect(skeleton.jointCount, 20);
      expect(skeleton.fingerprint, startsWith('skel-v1-'));

      final manifest = _decodeMap('$out/library.json');
      expect(manifest['schemaVersion'], 1);
      expect(manifest['skeletonFingerprint'], skeleton.fingerprint);
      final clips = (manifest['clips']! as List).cast<Map<String, Object?>>();
      expect(clips.map((clip) => clip['id']).toList(), <String>[
        'idle',
        'run',
        'walk',
      ]);
      final entryById = <String, Map<String, Object?>>{
        for (final clip in clips) clip['id']! as String: clip,
      };
      expect((entryById['walk']!['metadata']! as Map)['semanticTags'], <String>[
        'locomotion',
        'walk',
      ]);
      expect((entryById['run']!['metadata']! as Map)['semanticTags'], <String>[
        'locomotion',
        'run',
      ]);
      expect((entryById['idle']!['metadata']! as Map)['semanticTags'], <String>[
        'idle',
      ]);
      expect(
        (entryById['walk']!['metadata']! as Map)['take'],
        containsPair('name', 'walk'),
      );

      final report = _decodeMap('$out/import-report.json');
      expect(report['result'], 'succeeded');
      expect((report['takes']! as List), hasLength(3));
      for (final output
          in (report['outputs']! as List).cast<Map<String, Object?>>()) {
        final path = output['path']! as String;
        expect(inventory[path]!.sha256, output['sha256'], reason: path);
        expect(inventory[path]!.bytes, output['byteLength'], reason: path);
      }

      final cacheFile = File(ws.cacheFile('out'));
      expect(cacheFile.existsSync(), isTrue);
      final cache = _decodeMap(cacheFile.path);
      expect(cache['schemaVersion'], importCacheSchemaVersion);
      final cacheArtifacts = (cache['artifacts']! as List)
          .cast<Map<String, Object?>>();
      expect(
        cacheArtifacts.map((a) => '${a['kind']}:${a['id']}').toSet(),
        <String>{
          'character:character',
          'skeleton:skeleton',
          'clip:idle',
          'clip:run',
          'clip:walk',
        },
      );
      final sourceIndex =
          (cache['metadata']! as Map)['sourceIndex']! as Map<String, Object?>;
      expect(
        sourceIndex.keys
            .map((key) => key.split('|').first.split('/').last)
            .toSet(),
        <String>{'e2e_character.glb', 'idle.glb', 'run.glb', 'walk.glb'},
      );

      // Library loads through the public runtime and all clips decode/sample.
      final opened = await openMotionLibrary(out);
      expect(opened.library.clipIds, <String>['idle', 'run', 'walk']);
      for (final id in opened.library.clipIds) {
        expect(opened.library.contains(id), isTrue);
        final lease = await opened.library.acquire(id);
        expect(lease.clip.skeletonFingerprint, opened.skeleton.fingerprint);
        final pose = sampleClip(lease.clip, opened.skeleton, 0.25);
        for (final value in pose.translations) {
          expect(value.isFinite, isTrue);
        }
        lease.release();
      }
      opened.library.dispose();

      // Unrelated user file survives reimports.
      File('$out/notes.txt').writeAsStringSync('keep me');
      final beforeMtimes = fileMtimes(Directory(out));
      final beforeInventory = fileInventory(Directory(out));
      final beforeLibrary = File('$out/library.json').readAsStringSync();
      final beforeReport = File('$out/import-report.json').readAsStringSync();
      final beforeCache = cacheFile.readAsStringSync();
      await timestampTick();

      final warm = await ws.runCli(<String>[
        '--config',
        ws.config('e2e_glb_bundle.json'),
        '--output',
        out,
      ]);
      expect(warm.exitCode, 0, reason: warm.toString());
      expect(warm.out, contains('imported 3 clip(s) to $out'));

      final afterMtimes = fileMtimes(Directory(out));
      for (final path in <String>[
        'character.glb',
        'skeleton.json',
        'clips/idle.motion',
        'clips/run.motion',
        'clips/walk.motion',
        'notes.txt',
      ]) {
        expect(
          afterMtimes[path],
          beforeMtimes[path],
          reason: 'unchanged reimport must not rewrite $path',
        );
      }
      expect(File('$out/library.json').readAsStringSync(), beforeLibrary);
      expect(File('$out/import-report.json').readAsStringSync(), beforeReport);
      expect(cacheFile.readAsStringSync(), beforeCache);
      final afterInventory = fileInventory(Directory(out));
      for (final entry in beforeInventory.entries) {
        expect(afterInventory[entry.key], entry.value, reason: entry.key);
      }
      expect(
        Directory('$out/$importStagingDirectoryName').existsSync(),
        isFalse,
      );
    },
  );

  test(
    'changing one clip source regenerates only that clip and its metadata',
    () async {
      final out = ws.output('out');
      final config = ws.config('e2e_glb_bundle.json');
      expect(
        (await ws.runCli(['--config', config, '--output', out])).exitCode,
        0,
      );
      File('$out/notes.txt').writeAsStringSync('unrelated');
      File('$out/clips/user_keep.motion').writeAsStringSync('user clip');
      final beforeManifest = _decodeMap('$out/library.json');
      final beforeContent = _clipContentIds(beforeManifest);
      final beforeSizes = _clipSizes(beforeManifest);
      final beforeCache = _decodeMap(ws.cacheFile('out'));
      final beforeMtimes = fileMtimes(Directory(out));
      final beforeInventory = fileInventory(Directory(out));
      await timestampTick();

      // Replace one clip source with a different cyclic take (same take count).
      File(ws.fixture('motions/idle.glb')).writeAsBytesSync(
        File(ws.fixture('motions/walk.glb')).readAsBytesSync(),
        flush: true,
      );
      final changed = await ws.runCli(['--config', config, '--output', out]);
      expect(changed.exitCode, 0, reason: changed.toString());

      final afterManifest = _decodeMap('$out/library.json');
      final afterContent = _clipContentIds(afterManifest);
      final afterSizes = _clipSizes(afterManifest);
      expect(
        afterManifest['skeletonFingerprint'],
        beforeManifest['skeletonFingerprint'],
      );
      expect(afterContent.keys.toList(), beforeContent.keys.toList());
      expect(afterContent['walk'], beforeContent['walk']);
      expect(afterContent['run'], beforeContent['run']);
      expect(afterContent['idle'], isNot(beforeContent['idle']));
      expect(afterSizes['walk'], beforeSizes['walk']);
      expect(afterSizes['run'], beforeSizes['run']);
      expect(afterSizes['idle'], isNot(beforeSizes['idle']));

      final afterMtimes = fileMtimes(Directory(out));
      final afterInventory = fileInventory(Directory(out));
      for (final path in <String>[
        'character.glb',
        'skeleton.json',
        'clips/run.motion',
        'clips/walk.motion',
        'notes.txt',
        'clips/user_keep.motion',
      ]) {
        expect(
          afterMtimes[path],
          beforeMtimes[path],
          reason: 'unaffected output $path must not be rewritten',
        );
        expect(afterInventory[path], beforeInventory[path], reason: path);
      }
      expect(
        afterInventory['clips/idle.motion'],
        isNot(beforeInventory['clips/idle.motion']),
      );
      expect(File('$out/notes.txt').readAsStringSync(), 'unrelated');
      expect(
        File('$out/clips/user_keep.motion').readAsStringSync(),
        'user clip',
      );
      expect(
        afterMtimes['clips/idle.motion']!.isAfter(
          beforeMtimes['clips/idle.motion']!,
        ),
        isTrue,
      );

      // Cache keys: only idle's key changed.
      final afterCache = _decodeMap(ws.cacheFile('out'));
      Map<String, String> keysByClip(Map<String, Object?> cache) =>
          <String, String>{
            for (final artifact
                in (cache['artifacts']! as List).cast<Map<String, Object?>>())
              if (artifact['kind'] == 'clip')
                artifact['id']! as String: artifact['key']! as String,
          };
      final beforeKeys = keysByClip(beforeCache);
      final afterKeys = keysByClip(afterCache);
      expect(afterKeys['walk'], beforeKeys['walk']);
      expect(afterKeys['run'], beforeKeys['run']);
      expect(afterKeys['idle'], isNot(beforeKeys['idle']));

      // The changed clip keeps its clip ID but reflects the new take source.
      final idleEntry = (afterManifest['clips']! as List)
          .cast<Map<String, Object?>>()
          .firstWhere((clip) => clip['id'] == 'idle');
      final idleMetadata = idleEntry['metadata']! as Map<String, Object?>;
      expect((idleMetadata['take']! as Map)['name'], 'walk');
    },
  );

  test(
    'rest-rig change invalidates all dependent payloads and re-warms',
    () async {
      final out = ws.output('out');
      final config = ws.config('e2e_glb_bundle.json');
      expect(
        (await ws.runCli(['--config', config, '--output', out])).exitCode,
        0,
      );
      final beforeManifest = _decodeMap('$out/library.json');
      final beforeContent = _clipContentIds(beforeManifest);
      final beforeMtimes = fileMtimes(Directory(out));
      await timestampTick();

      File(ws.fixture('e2e_character.glb')).writeAsBytesSync(
        File(ws.fixture('e2e_character_rest_shift.glb')).readAsBytesSync(),
        flush: true,
      );
      final changed = await ws.runCli(['--config', config, '--output', out]);
      expect(changed.exitCode, 0, reason: changed.toString());

      final afterManifest = _decodeMap('$out/library.json');
      final afterContent = _clipContentIds(afterManifest);
      expect(
        afterManifest['skeletonFingerprint'],
        isNot(beforeManifest['skeletonFingerprint']),
      );
      for (final id in <String>['idle', 'run', 'walk']) {
        expect(afterContent[id], isNot(beforeContent[id]), reason: id);
      }
      final afterMtimes = fileMtimes(Directory(out));
      for (final path in <String>[
        'character.glb',
        'skeleton.json',
        'clips/idle.motion',
        'clips/run.motion',
        'clips/walk.motion',
      ]) {
        expect(
          afterMtimes[path]!.isAfter(beforeMtimes[path]!),
          isTrue,
          reason: '$path must be regenerated after a rest-rig change',
        );
      }

      // Warm again: nothing is rewritten.
      final warmed = fileMtimes(Directory(out));
      final inventory = fileInventory(Directory(out));
      await timestampTick();
      expect(
        (await ws.runCli(['--config', config, '--output', out])).exitCode,
        0,
      );
      final rewarmed = fileMtimes(Directory(out));
      for (final path in <String>[
        'character.glb',
        'skeleton.json',
        'clips/idle.motion',
        'clips/run.motion',
        'clips/walk.motion',
      ]) {
        expect(rewarmed[path], warmed[path], reason: path);
      }
      expect(fileInventory(Directory(out)), inventory);
    },
  );

  test('a stopped rig replacement remains playable before recovery', () async {
    final out = ws.output('prior');
    final replacement = ws.output('next');
    final config = ws.config('e2e_glb_bundle.json');
    expect(
      (await ws.runCli(['--config', config, '--output', out])).exitCode,
      0,
    );
    final prior = fileInventory(Directory(out));
    final priorRig = _decodeMap('$out/library.json')['skeletonFingerprint'];
    File(
      ws.fixture('e2e_character_rest_shift.glb'),
    ).copySync(ws.fixture('e2e_character.glb'));
    final next = await ws.runCli(['--config', config, '--output', replacement]);
    expect(next.exitCode, 0, reason: next.toString());
    final newRig = _decodeMap(
      '$replacement/library.json',
    )['skeletonFingerprint'];
    expect(newRig, isNot(priorRig));

    final spec = File('${ws.root}/rig-crash.json');
    spec.writeAsStringSync(
      jsonEncode({
        'manifestPath': 'library.json',
        'files': [
          for (final path in prior.keys)
            if (path != 'import-report.json')
              {
                'path': path,
                'contentBase64': base64Encode(
                  File('$replacement/$path').readAsBytesSync(),
                ),
              },
        ],
      }),
    );
    final crash = await Process.run(dartExecutable(), [
      'run',
      '${repoRoot()}/test/import/e2e/support/crash_publish.dart',
      out,
      'manifest',
      spec.path,
    ], workingDirectory: repoRoot());
    expect(crash.exitCode, 137, reason: crash.stderr.toString());
    expect(
      SkeletonDefinition.fromJson(_decodeMap('$out/skeleton.json')).fingerprint,
      newRig,
    );
    final opened = await openMotionLibrary(out);
    expect(opened.skeleton.fingerprint, priorRig);
    final model = File('$out/${opened.library.characterAssetPath}');
    expect(
      importBytesSha256Hex(model.readAsBytesSync()),
      prior['character.glb']!.sha256,
    );
    for (final id in opened.library.clipIds) {
      final lease = await opened.library.acquire(id);
      expect(lease.clip.skeletonFingerprint, priorRig);
      lease.release();
    }
    opened.library.dispose();
    expect(ImportStaging.recover(out), ImportRecoveryAction.rolledBack);
    expect(fileInventory(Directory(out)), prior);
  });

  test(
    'removing a clip preserves a user replacement at its former path',
    () async {
      final out = ws.output('repurposed');
      final config = ws.config('e2e_glb_bundle.json');
      expect(
        (await ws.runCli(['--config', config, '--output', out])).exitCode,
        0,
      );
      final oldClip = File('$out/clips/idle.motion');
      final replacement = Uint8List(oldClip.lengthSync())
        ..fillRange(0, oldClip.lengthSync(), 42);
      oldClip.writeAsBytesSync(replacement);
      final updated = _decodeMap(config);
      (updated['clips']! as List).removeWhere(
        (clip) => clip['clipId'] == 'idle',
      );
      File(ws.fixture('motions/idle.glb')).deleteSync();
      ws.writeConfig('repurposed.json', updated);
      final rerun = await ws.runCli([
        '--config',
        ws.config('repurposed.json'),
        '--output',
        out,
      ]);
      expect(rerun.exitCode, 0, reason: rerun.toString());
      expect(
        _clipContentIds(_decodeMap('$out/library.json')),
        isNot(contains('idle')),
      );
      expect(oldClip.readAsBytesSync(), replacement);
    },
  );

  test(
    'rename and removal prune only owned outputs, keep unrelated files and --force bypasses cache',
    () async {
      final out = ws.output('out');
      final base = ws.readConfig('e2e_glb_bundle.json');
      expect(
        (await ws.runCli([
          '--config',
          ws.config('e2e_glb_bundle.json'),
          '--output',
          out,
        ])).exitCode,
        0,
      );
      File('$out/notes.txt').writeAsStringSync('keep');
      final beforeMtimes = fileMtimes(Directory(out));
      await timestampTick();

      // Rename clip idle -> breath while walk/run stay.
      final renamed = <String, Object?>{
        ...base,
        'clips': <Object?>[
          <String, Object?>{
            'source': '../fixtures/motions/idle.glb',
            'clipId': 'breath',
            'loop': true,
            'semanticTags': <String>['idle'],
          },
          ...(base['clips']! as List).cast<Map<String, Object?>>().where(
            (clip) => (clip['source']! as String).contains('walk.glb'),
          ),
          ...(base['clips']! as List).cast<Map<String, Object?>>().where(
            (clip) => (clip['source']! as String).contains('run.glb'),
          ),
        ],
      };
      ws.writeConfig('renamed.json', renamed);
      final renameRun = await ws.runCli([
        '--config',
        ws.config('renamed.json'),
        '--output',
        out,
      ]);
      expect(renameRun.exitCode, 0, reason: renameRun.toString());
      expect(File('$out/clips/breath.motion').existsSync(), isTrue);
      expect(File('$out/clips/idle.motion').existsSync(), isFalse);
      expect(
        _clipContentIds(_decodeMap('$out/library.json')).keys.toList(),
        <String>['breath', 'run', 'walk'],
      );
      final afterRename = fileMtimes(Directory(out));
      expect(afterRename['clips/run.motion'], beforeMtimes['clips/run.motion']);
      expect(
        afterRename['clips/walk.motion'],
        beforeMtimes['clips/walk.motion'],
      );
      expect(afterRename['character.glb'], beforeMtimes['character.glb']);
      expect(afterRename['notes.txt'], beforeMtimes['notes.txt']);

      // Remove run: delete both the source file and its override entry.
      final removal = <String, Object?>{
        ...renamed,
        'clips': (renamed['clips']! as List)
            .cast<Map<String, Object?>>()
            .where((clip) => !(clip['source']! as String).contains('run.glb'))
            .toList(),
      };
      ws.writeConfig('removal.json', removal);
      File(ws.fixture('motions/run.glb')).deleteSync();
      final removeRun = await ws.runCli([
        '--config',
        ws.config('removal.json'),
        '--output',
        out,
      ]);
      expect(removeRun.exitCode, 0, reason: removeRun.toString());
      expect(File('$out/clips/run.motion').existsSync(), isFalse);
      expect(
        _clipContentIds(_decodeMap('$out/library.json')).keys.toList(),
        <String>['breath', 'walk'],
      );
      expect(File('$out/notes.txt').readAsStringSync(), 'keep');
      // clips/ from the removed clip directory is not wholesale deleted.
      File('$out/clips/user_keep.motion').writeAsStringSync('custom');
      expect(File('$out/clips/user_keep.motion').existsSync(), isTrue);

      final beforeForce = fileMtimes(Directory(out));
      final beforeHashes = fileInventory(Directory(out));
      await timestampTick();
      final forced = await ws.runCli([
        '--config',
        ws.config('removal.json'),
        '--output',
        out,
        '--force',
      ]);
      expect(forced.exitCode, 0, reason: forced.toString());
      final afterForce = fileMtimes(Directory(out));
      for (final path in <String>[
        'character.glb',
        'skeleton.json',
        'clips/breath.motion',
        'clips/walk.motion',
      ]) {
        expect(
          afterForce[path]!.isAfter(beforeForce[path]!),
          isTrue,
          reason: '--force must regenerate $path',
        );
      }
      final afterHashes = fileInventory(Directory(out));
      for (final path in <String>[
        'character.glb',
        'skeleton.json',
        'clips/breath.motion',
        'clips/walk.motion',
        'library.json',
        'notes.txt',
        'clips/user_keep.motion',
      ]) {
        expect(afterHashes[path], beforeHashes[path], reason: path);
      }
    },
  );

  test(
    'failed import and interrupted publish leave a usable prior library',
    () async {
      final out = ws.output('out');
      final config = ws.config('e2e_glb_bundle.json');
      expect(
        (await ws.runCli(['--config', config, '--output', out])).exitCode,
        0,
      );
      final prior = fileInventory(Directory(out));
      final priorCache = File(ws.cacheFile('out')).readAsStringSync();

      Future<void> expectLoadable() async {
        final opened = await openMotionLibrary(out);
        expect(opened.library.clipIds, <String>['idle', 'run', 'walk']);
        for (final id in opened.library.clipIds) {
          final lease = await opened.library.acquire(id);
          expect(lease.clip.skeletonFingerprint, opened.skeleton.fingerprint);
          lease.release();
        }
        opened.library.dispose();
      }

      await expectLoadable();
      final walkBytes = File(ws.fixture('motions/walk.glb')).readAsBytesSync();

      // 1) Conversion failure (corrupt source) preserves the prior library.
      File(
        ws.fixture('motions/walk.glb'),
      ).writeAsBytesSync(Uint8List.fromList('not a glb'.codeUnits));
      final failed = await ws.runCli(['--config', config, '--output', out]);
      expect(failed.exitCode, 1, reason: failed.toString());
      expect(fileInventory(Directory(out)), prior);
      expect(File(ws.cacheFile('out')).readAsStringSync(), priorCache);
      expect(
        Directory('$out/$importStagingDirectoryName').existsSync(),
        isFalse,
      );
      await expectLoadable();
      // Restore the source.
      File(
        ws.fixture('motions/walk.glb'),
      ).writeAsBytesSync(walkBytes, flush: true);
      expect(
        (await ws.runCli(['--config', config, '--output', out])).exitCode,
        0,
      );
      expect(fileInventory(Directory(out)), prior);

      // 2) Interrupted staging: crash helper stages partial outputs and exits.
      final helper = File(
        '${repoRoot()}/test/import/e2e/support/crash_publish.dart',
      );
      final spec = File('${ws.root}/.crash-spec.json');
      spec.writeAsStringSync(
        jsonEncode(<String, Object?>{
          'files': <Object?>[
            <String, Object?>{
              'path': 'clips/walk.motion',
              'content': 'partial-new-walk',
            },
            <String, Object?>{
              'path': 'library.json',
              'content': '{"clips":[]}',
            },
          ],
          'manifestPath': 'library.json',
          'afterManifest': <String>[],
          'ownedPaths': <String>[],
        }),
      );
      var crash = await Process.run(dartExecutable(), <String>[
        'run',
        helper.path,
        out,
        'staging',
        spec.path,
      ], workingDirectory: repoRoot());
      expect(crash.exitCode, 137, reason: crash.stderr.toString());
      expect(
        Directory('$out/$importStagingDirectoryName').existsSync(),
        isTrue,
      );
      // Staged files are invisible to the published library.
      final stagedInventory = fileInventory(Directory(out));
      for (final entry in prior.entries) {
        expect(stagedInventory[entry.key], entry.value, reason: entry.key);
      }
      await expectLoadable();
      // Next import recovers the stale staging directory and succeeds.
      expect(
        (await ws.runCli(['--config', config, '--output', out])).exitCode,
        0,
      );
      expect(
        Directory('$out/$importStagingDirectoryName').existsSync(),
        isFalse,
      );
      expect(fileInventory(Directory(out)), prior);
      await expectLoadable();

      // 3) Interrupted publish mid-payload: production recovery restores the
      // prior files byte-for-byte and removes the new clip.
      spec.writeAsStringSync(
        jsonEncode(<String, Object?>{
          'files': <Object?>[
            <String, Object?>{'path': 'clips/new.motion', 'content': 'new'},
            <String, Object?>{'path': 'clips/walk.motion', 'content': 'bad'},
            <String, Object?>{
              'path': 'library.json',
              'content': '{"clips":[]}',
            },
          ],
          'manifestPath': 'library.json',
          'afterManifest': <String>[],
          'ownedPaths': <String>['clips/run.motion'],
        }),
      );
      crash = await Process.run(dartExecutable(), <String>[
        'run',
        helper.path,
        out,
        'payload',
        spec.path,
        'clips/walk.motion',
      ], workingDirectory: repoRoot());
      expect(crash.exitCode, 137, reason: crash.stderr.toString());
      // Mid-crash state is partially published; recovery rolls it back.
      expect(ImportStaging.recover(out), ImportRecoveryAction.rolledBack);
      expect(fileInventory(Directory(out)), prior);
      expect(File('$out/clips/new.motion').existsSync(), isFalse);
      await expectLoadable();
      expect(
        (await ws.runCli(['--config', config, '--output', out])).exitCode,
        0,
      );
      expect(fileInventory(Directory(out)), prior);
    },
  );

  test(
    '500-entry batch yields 500 distinct addressable clip IDs without copying the character',
    () async {
      final out = ws.output('out500');
      final cold = await ws.runCli([
        '--config',
        ws.config('batch_500_glb.json'),
        '--output',
        out,
      ]);
      expect(cold.exitCode, 0, reason: cold.toString());

      final manifest = _decodeMap('$out/library.json');
      final clips = (manifest['clips']! as List).cast<Map<String, Object?>>();
      expect(clips, hasLength(500));
      final ids = <String>[for (final clip in clips) clip['id']! as String];
      expect(ids.toSet(), hasLength(500));
      expect(ids.first, 'batch_000');
      expect(ids.last, 'batch_499');
      final paths = <String>{for (final clip in clips) clip['path']! as String};
      expect(paths, hasLength(500));
      final contentIds = <String>{
        for (final clip in clips) clip['contentId']! as String,
      };
      expect(contentIds, hasLength(500));

      final inventory = fileInventory(Directory(out));
      expect(
        inventory.keys.where((p) => p.contains('character')).toList(),
        <String>['character.glb'],
      );
      expect(
        inventory['character.glb']!.sha256,
        importBytesSha256Hex(
          File(ws.fixture('e2e_character.glb')).readAsBytesSync(),
        ),
      );
      expect(inventory.keys.where((p) => p.startsWith('clips/')).length, 500);
      // Byte inventory accounts for one character copy, 500 clips and metadata.
      final clipBytes = inventory.entries
          .where((entry) => entry.key.startsWith('clips/'))
          .fold<int>(0, (sum, entry) => sum + entry.value.bytes);
      expect(
        inventory['character.glb']!.bytes,
        File(ws.fixture('e2e_character.glb')).lengthSync(),
      );
      expect(clipBytes, greaterThan(0));

      // All 500 IDs are addressable and decodable through MotionLibrary.
      final opened = await openMotionLibrary(out);
      expect(opened.library.clipIds, ids);
      for (final id in <String>[
        'batch_000',
        'batch_123',
        'batch_250',
        'batch_499',
      ]) {
        expect(opened.library.contains(id), isTrue);
        final lease = await opened.library.acquire(id);
        expect(lease.clip.id, id);
        expect(lease.clip.duration, closeTo(0.2, 1e-6));
        final pose = sampleClip(lease.clip, opened.skeleton, 0.1);
        expect(pose.translations.every((v) => v.isFinite), isTrue);
        lease.release();
      }
      opened.library.dispose();

      final before = fileMtimes(Directory(out));
      final cacheSize = File(ws.cacheFile('out500')).lengthSync();
      expect(cacheSize, greaterThan(0));
      await timestampTick();
      final warm = await ws.runCli([
        '--config',
        ws.config('batch_500_glb.json'),
        '--output',
        out,
      ]);
      expect(warm.exitCode, 0, reason: warm.toString());
      final after = fileMtimes(Directory(out));
      expect(after['character.glb'], before['character.glb']);
      expect(after['clips/batch_000.motion'], before['clips/batch_000.motion']);
      expect(after['clips/batch_499.motion'], before['clips/batch_499.motion']);
      expect(fileInventory(Directory(out)), inventory);
    },
  );

  test(
    'standalone consumer package imports outside the repository working directory',
    () async {
      final consumer = createStandaloneConsumerPackage();
      final spacedRoot = createFixtureWorkspace(
        directoryPrefix: 'sl016 standalone café 空間 ',
      );
      final spacedWs = _Workspace(spacedRoot);
      addTearDown(() {
        for (final dirPath in <String>[consumer, spacedRoot]) {
          final dir = Directory(dirPath);
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        }
      });
      // Consumer package, workspace, config, and output paths all contain
      // spaces and non-ASCII characters (SL-009 A1a + SL-016 standalone).
      final nonAscii = RegExp(r'[^\x00-\x7F]');
      expect(consumer, contains(' '));
      expect(nonAscii.hasMatch(consumer), isTrue);
      expect(spacedRoot, contains(' '));
      expect(nonAscii.hasMatch(spacedRoot), isTrue);
      final out = spacedWs.output('standalone_out');
      final cold = await runImportCliProcess(
        <String>[
          '--config',
          spacedWs.config('e2e_glb_bundle.json'),
          '--output',
          out,
        ],
        workingDirectory: consumer,
        consumerPackageDirectory: consumer,
      );
      expect(cold.exitCode, 0, reason: cold.toString());
      final inventory = fileInventory(Directory(out));
      expect(inventory.keys.toList()..sort(), <String>[
        'character.glb',
        'clips/idle.motion',
        'clips/run.motion',
        'clips/walk.motion',
        'import-report.json',
        'library.json',
        'skeleton.json',
      ]);
      expect(File(spacedWs.cacheFile('standalone_out')).existsSync(), isTrue);
      final opened = await openMotionLibrary(out);
      expect(opened.library.clipIds, <String>['idle', 'run', 'walk']);
      final lease = await opened.library.acquire('walk');
      expect(lease.clip.skeletonFingerprint, opened.skeleton.fingerprint);
      lease.release();
      opened.library.dispose();

      final before = fileMtimes(Directory(out));
      await timestampTick();
      final warm = await runImportCliProcess(
        <String>[
          '--config',
          spacedWs.config('e2e_glb_bundle.json'),
          '--output',
          out,
        ],
        workingDirectory: consumer,
        consumerPackageDirectory: consumer,
      );
      expect(warm.exitCode, 0, reason: warm.toString());
      final after = fileMtimes(Directory(out));
      expect(after['character.glb'], before['character.glb']);
      expect(after['skeleton.json'], before['skeleton.json']);
      expect(after['clips/walk.motion'], before['clips/walk.motion']);
    },
  );

  test(
    'sample configs convert multi-take GLB, external glTF and BVH sources',
    () async {
      final cases = <({String config, List<String> clipIds})>[
        (config: 'multi_take_glb.json', clipIds: <String>['step', 'wave']),
        (config: 'external_gltf.json', clipIds: <String>['step_ext']),
        (config: 'bvh.json', clipIds: <String>['bvh_run', 'bvh_walk']),
      ];
      for (final sample in cases) {
        final out = ws.output(sample.config.replaceAll('.json', '_out'));
        final run = await ws.runCli([
          '--config',
          ws.config(sample.config),
          '--output',
          out,
        ]);
        expect(run.exitCode, 0, reason: '$sample: $run');
        final manifest = _decodeMap('$out/library.json');
        final ids = <String>[
          for (final clip
              in (manifest['clips']! as List).cast<Map<String, Object?>>())
            clip['id']! as String,
        ];
        expect(ids, sample.clipIds, reason: sample.config);
        final opened = await openMotionLibrary(out);
        for (final id in ids) {
          final lease = await opened.library.acquire(id);
          expect(lease.clip.skeletonFingerprint, opened.skeleton.fingerprint);
          final pose = sampleClip(lease.clip, opened.skeleton, 0.1);
          expect(pose.translations.every((v) => v.isFinite), isTrue);
          lease.release();
        }
        opened.library.dispose();
        // BVH has no character mesh in the source, but the skeleton GLB is the
        // target rig and loads through the public API.
        expect(File('$out/character.glb').existsSync(), isTrue);
      }
    },
  );

  test(
    'multi-take GLB invalidates only the changed take; shared reference skeleton invalidates all takes',
    () async {
      final out = ws.output('multi_out');
      final config = ws.config('multi_take_glb.json');
      final cold = await ws.runCli(['--config', config, '--output', out]);
      expect(cold.exitCode, 0, reason: cold.toString());
      File('$out/notes.txt').writeAsStringSync('keep');
      final manifest1 = _decodeMap('$out/library.json');
      final content1 = _clipContentIds(manifest1);
      expect(content1.keys.toList(), <String>['step', 'wave']);
      final mtimes1 = fileMtimes(Directory(out));
      final inv1 = fileInventory(Directory(out));
      final cache1 = _decodeMap(ws.cacheFile('multi_out'));
      expect(content1['step'], isNot(content1['wave']));
      await timestampTick();

      // Replace the source with a file where only the `step` take changed.
      File(ws.fixture('multi_take.glb')).writeAsBytesSync(
        File(
          ws.fixture('extras/multi_take_step_changed.glb'),
        ).readAsBytesSync(),
        flush: true,
      );
      final stepChanged = await ws.runCli([
        '--config',
        config,
        '--output',
        out,
      ]);
      expect(stepChanged.exitCode, 0, reason: stepChanged.toString());
      final manifest2 = _decodeMap('$out/library.json');
      final content2 = _clipContentIds(manifest2);
      expect(content2.keys.toList(), <String>['step', 'wave']);
      expect(content2['step'], isNot(content1['step']));
      expect(content2['wave'], content1['wave']);
      final mtimes2 = fileMtimes(Directory(out));
      final inv2 = fileInventory(Directory(out));
      expect(mtimes2['clips/step.motion'], isNot(mtimes1['clips/step.motion']));
      expect(inv2['clips/step.motion'], isNot(inv1['clips/step.motion']));
      expect(mtimes2['clips/wave.motion'], mtimes1['clips/wave.motion']);
      expect(inv2['clips/wave.motion'], inv1['clips/wave.motion']);
      expect(mtimes2['character.glb'], mtimes1['character.glb']);
      expect(mtimes2['skeleton.json'], mtimes1['skeleton.json']);
      expect(inv2['clips/wave.motion'], inv1['clips/wave.motion']);
      final cache2 = _decodeMap(ws.cacheFile('multi_out'));
      final stepKey1 = _artifactIn(cache1, 'clip', 'step');
      final stepKey2 = _artifactIn(cache2, 'clip', 'step');
      final waveKey1 = _artifactIn(cache1, 'clip', 'wave');
      final waveKey2 = _artifactIn(cache2, 'clip', 'wave');
      expect(stepKey2['key'], isNot(stepKey1['key']));
      expect(waveKey2['key'], waveKey1['key']);
      expect(_changedCategories(stepKey1, stepKey2), <String>['source']);
      expect(_changedCategories(waveKey1, waveKey2), isEmpty);
      expect(
        _artifactKeys(cache2)['clip:wave'],
        _artifactKeys(cache1)['clip:wave'],
      );

      // Change the shared reference skeleton in the multi-take source: both
      // takes must invalidate even though their animation curves are unchanged.
      await timestampTick();
      File(ws.fixture('multi_take.glb')).writeAsBytesSync(
        File(ws.fixture('extras/multi_take_ref_shift.glb')).readAsBytesSync(),
        flush: true,
      );
      final rigShifted = await ws.runCli(['--config', config, '--output', out]);
      expect(rigShifted.exitCode, 0, reason: rigShifted.toString());
      final manifest3 = _decodeMap('$out/library.json');
      final content3 = _clipContentIds(manifest3);
      expect(content3.keys.toList(), <String>['step', 'wave']);
      for (final id in <String>['step', 'wave']) {
        expect(content3[id], isNot(content2[id]), reason: id);
      }
      final mtimes3 = fileMtimes(Directory(out));
      for (final path in <String>['clips/step.motion', 'clips/wave.motion']) {
        expect(
          mtimes3[path]!.isAfter(mtimes2[path]!),
          isTrue,
          reason: '$path rewritten after shared reference skeleton change',
        );
      }
      expect(mtimes3['character.glb'], mtimes2['character.glb']);
      expect(mtimes3['skeleton.json'], mtimes2['skeleton.json']);
      expect(_readText('$out/notes.txt'), 'keep');
      final cache3 = _decodeMap(ws.cacheFile('multi_out'));
      for (final id in <String>['step', 'wave']) {
        expect(
          _changedCategories(
            _artifactIn(cache2, 'clip', id),
            _artifactIn(cache3, 'clip', id),
          ),
          <String>['source'],
          reason: id,
        );
      }
    },
  );

  test(
    'referenced external buffer and sidecar override invalidate only affected clips',
    () async {
      final base = ws.readConfig('external_gltf.json');
      final combined = <String, Object?>{
        ...base,
        'animations': <Object?>[
          '../fixtures/external_gltf/step.gltf',
          '../fixtures/motions/walk.glb',
        ],
        'clips': <Object?>[
          <String, Object?>{
            'source': '../fixtures/external_gltf/step.gltf',
            'clipId': 'step_ext',
            'loop': true,
          },
          <String, Object?>{
            'source': '../fixtures/motions/walk.glb',
            'clipId': 'walk',
            'loop': true,
          },
        ],
      };
      ws.writeConfig('combined_ext.json', combined);
      final out = ws.output('ext_sidecar_out');
      final config = ws.config('combined_ext.json');
      final cold = await ws.runCli(['--config', config, '--output', out]);
      expect(cold.exitCode, 0, reason: cold.toString());
      final manifest1 = _decodeMap('$out/library.json');
      final content1 = _clipContentIds(manifest1);
      expect(content1.keys.toList(), <String>['step_ext', 'walk']);
      final mtimes1 = fileMtimes(Directory(out));
      final inv1 = fileInventory(Directory(out));
      final cache1 = _decodeMap(ws.cacheFile('ext_sidecar_out'));
      await timestampTick();

      // Append an unused byte to the external .bin buffer: only the clip from
      // that glTF source invalidates (referencedFiles category).
      final binFile = File(ws.fixture('external_gltf/step.bin'));
      binFile.writeAsBytesSync(<int>[
        ...binFile.readAsBytesSync(),
        0,
      ], flush: true);
      final bufferChanged = await ws.runCli([
        '--config',
        config,
        '--output',
        out,
      ]);
      expect(bufferChanged.exitCode, 0, reason: bufferChanged.toString());
      final manifest2 = _decodeMap('$out/library.json');
      expect(_clipContentIds(manifest2), content1);
      final mtimes2 = fileMtimes(Directory(out));
      final inv2 = fileInventory(Directory(out));
      expect(
        mtimes2['clips/step_ext.motion'],
        isNot(mtimes1['clips/step_ext.motion']),
      );
      expect(mtimes2['clips/walk.motion'], mtimes1['clips/walk.motion']);
      expect(inv2['clips/walk.motion'], inv1['clips/walk.motion']);
      expect(mtimes2['character.glb'], mtimes1['character.glb']);
      expect(mtimes2['skeleton.json'], mtimes1['skeleton.json']);
      final cache2 = _decodeMap(ws.cacheFile('ext_sidecar_out'));
      expect(
        _changedCategories(
          _artifactIn(cache1, 'clip', 'step_ext'),
          _artifactIn(cache2, 'clip', 'step_ext'),
        ),
        <String>['referencedFiles'],
      );
      expect(
        _artifactIn(cache2, 'clip', 'walk')['key'],
        _artifactIn(cache1, 'clip', 'walk')['key'],
      );

      // Author a contact sidecar override on the walk clip only: its settings
      // and sidecar hash categories change; step_ext stays cached.
      final withSidecar = <String, Object?>{
        ...combined,
        'clips': <Object?>[
          <String, Object?>{
            'source': '../fixtures/external_gltf/step.gltf',
            'clipId': 'step_ext',
            'loop': true,
          },
          <String, Object?>{
            'source': '../fixtures/motions/walk.glb',
            'clipId': 'walk',
            'loop': true,
            'contactPolicy': <String, Object?>{
              'enabled': true,
              'overrides': <String, Object?>{
                'metadata': <String, Object?>{'sidecar': 'walk_v2'},
              },
            },
          },
        ],
      };
      ws.writeConfig('combined_sidecar.json', withSidecar);
      await timestampTick();
      final sidecarRun = await ws.runCli([
        '--config',
        ws.config('combined_sidecar.json'),
        '--output',
        out,
      ]);
      expect(sidecarRun.exitCode, 0, reason: sidecarRun.toString());
      final mtimes3 = fileMtimes(Directory(out));
      expect(
        mtimes3['clips/walk.motion']!.isAfter(mtimes2['clips/walk.motion']!),
        isTrue,
      );
      expect(
        mtimes3['clips/step_ext.motion'],
        mtimes2['clips/step_ext.motion'],
      );
      expect(mtimes3['character.glb'], mtimes2['character.glb']);
      final cache3 = _decodeMap(ws.cacheFile('ext_sidecar_out'));
      final changedWalk = _changedCategories(
        _artifactIn(cache2, 'clip', 'walk'),
        _artifactIn(cache3, 'clip', 'walk'),
      );
      expect(changedWalk, containsAll(<String>['settings', 'sidecars']));
      expect(
        _artifactIn(cache3, 'clip', 'step_ext')['key'],
        _artifactIn(cache2, 'clip', 'step_ext')['key'],
      );
    },
  );

  test(
    'converter version change in cached dependency material invalidates every artifact',
    () async {
      final out = ws.output('conv_out');
      final config = ws.config('e2e_glb_bundle.json');
      expect(
        (await ws.runCli(['--config', config, '--output', out])).exitCode,
        0,
      );
      final mtimes1 = fileMtimes(Directory(out));
      final inv1 = fileInventory(Directory(out));
      final cache1 = _decodeMap(ws.cacheFile('conv_out'));
      final expectedConverterKeys = <String>{
        'importConfigSchema',
        'importCacheSchema',
        'gltfParser',
        'bvhParser',
        'fbxBridge',
        'skeletonNormalizer',
        'rootMotion',
        'loopRepair',
        'contactDetector',
        'compressor',
      };
      final clipArtifact = _artifactIn(cache1, 'clip', 'walk');
      final versions =
          ((clipArtifact['dependencies']! as Map)['converterVersions']! as Map)
              .cast<String, String>();
      expect(versions.keys.toSet(), containsAll(expectedConverterKeys));
      expect(versions.values.every((value) => value.isNotEmpty), isTrue);

      // Simulate a cache produced by an older converter version: rewrite each
      // artifact's converterVersions material and recompute its key.
      final stale = jsonDecode(jsonEncode(cache1)) as Map<String, Object?>;
      for (final artifact
          in (stale['artifacts']! as List).cast<Map<String, Object?>>()) {
        final deps = (artifact['dependencies']! as Map).cast<String, Object?>();
        final staleVersions = Map<String, String>.from(
          deps['converterVersions']! as Map,
        )..['compressor'] = 'older-test-converter';
        deps['converterVersions'] = staleVersions;
        artifact['key'] = ImportDependencyKey.fromJson(deps).digest;
      }
      final staleArtifacts = (stale['artifacts']! as List)
          .cast<Map<String, Object?>>()
          .map((a) => jsonDecode(jsonEncode(a)) as Map<String, Object?>)
          .toList();
      _writeCacheFile(ws.cacheFile('conv_out'), stale);
      await timestampTick();
      final rerun = await ws.runCli(['--config', config, '--output', out]);
      expect(rerun.exitCode, 0, reason: rerun.toString());
      final mtimes2 = fileMtimes(Directory(out));
      for (final path in <String>[
        'character.glb',
        'skeleton.json',
        'clips/idle.motion',
        'clips/run.motion',
        'clips/walk.motion',
      ]) {
        expect(
          mtimes2[path]!.isAfter(mtimes1[path]!),
          isTrue,
          reason: '$path regenerated after converter version change',
        );
      }
      final inv2 = fileInventory(Directory(out));
      for (final path in <String>[
        'character.glb',
        'skeleton.json',
        'clips/idle.motion',
        'clips/run.motion',
        'clips/walk.motion',
        'library.json',
      ]) {
        expect(inv2[path], inv1[path], reason: path);
      }
      final cache2 = _decodeMap(ws.cacheFile('conv_out'));
      expect(staleArtifacts, isNotEmpty);
      for (final oldArtifact in staleArtifacts) {
        final newArtifact = _artifactIn(
          cache2,
          oldArtifact['kind']! as String,
          oldArtifact['id']! as String,
        );
        expect(_changedCategories(oldArtifact, newArtifact), <String>[
          'converterVersions',
        ], reason: '${oldArtifact['kind']}:${oldArtifact['id']}');
      }
      expect(
        (((_artifactIn(cache2, 'clip', 'walk')['dependencies']!
                as Map)['converterVersions']!
            as Map)['compressor']),
        '1',
      );
    },
  );

  test(
    'adding one clip from a new source updates the library without touching existing outputs',
    () async {
      final out = ws.output('add_clip_out');
      final config = ws.config('e2e_glb_bundle.json');
      expect(
        (await ws.runCli(['--config', config, '--output', out])).exitCode,
        0,
      );
      File('$out/notes.txt').writeAsStringSync('keep');
      final manifest1 = _decodeMap('$out/library.json');
      final mtimes1 = fileMtimes(Directory(out));
      final inv1 = fileInventory(Directory(out));
      await timestampTick();

      // Add one clip by dropping an animation-only GLB into the motion folder;
      // no Dart source edit and no mesh re-export.
      File(
        ws.fixture('extras/jump.glb'),
      ).copySync(ws.fixture('motions/jump.glb'));
      final added = await ws.runCli(['--config', config, '--output', out]);
      expect(added.exitCode, 0, reason: added.toString());
      final manifest2 = _decodeMap('$out/library.json');
      expect(_clipContentIds(manifest2).keys.toList(), <String>[
        'idle',
        'jump',
        'run',
        'walk',
      ]);
      expect(
        manifest2['skeletonFingerprint'],
        manifest1['skeletonFingerprint'],
      );
      final content1 = _clipContentIds(manifest1);
      final content2 = _clipContentIds(manifest2);
      for (final existing in <String>['idle', 'run', 'walk']) {
        expect(content2[existing], content1[existing], reason: existing);
      }
      expect(content2['jump'], isNotEmpty);
      final mtimes2 = fileMtimes(Directory(out));
      final inv2 = fileInventory(Directory(out));
      for (final path in <String>[
        'character.glb',
        'skeleton.json',
        'clips/idle.motion',
        'clips/run.motion',
        'clips/walk.motion',
        'notes.txt',
      ]) {
        expect(mtimes2[path], mtimes1[path], reason: '$path must not change');
        expect(inv2[path], inv1[path], reason: path);
      }
      expect(File('$out/clips/jump.motion').existsSync(), isTrue);
      expect(inv2.containsKey('clips/jump.motion'), isTrue);
      expect(inv2['character.glb'], inv1['character.glb']);
      final report = _decodeMap('$out/import-report.json');
      expect(report['result'], 'succeeded');
      expect((report['takes']! as List), hasLength(4));
      final opened = await openMotionLibrary(out);
      expect(opened.library.clipIds, <String>['idle', 'jump', 'run', 'walk']);
      final jumpLease = await opened.library.acquire('jump');
      expect(jumpLease.clip.id, 'jump');
      expect(jumpLease.clip.duration, closeTo(1.0, 1e-3));
      final pose = sampleClip(jumpLease.clip, opened.skeleton, 0.5);
      expect(pose.translations.every((v) => v.isFinite), isTrue);
      jumpLease.release();
      opened.library.dispose();
      final cache = _decodeMap(ws.cacheFile('add_clip_out'));
      expect(_artifactIn(cache, 'clip', 'jump')['path'], 'clips/jump.motion');
      expect(
        _artifactIn(cache, 'clip', 'walk')['key'],
        _artifactKeys(_decodeMap(ws.cacheFile('add_clip_out')))['clip:walk'],
      );
    },
  );

  test(
    'equivalent workspaces produce identical library/payloads and remain cache hits after move',
    () async {
      final wsA = _Workspace(
        createFixtureWorkspace(directoryPrefix: 'sl016 det A café 空間 '),
      );
      final wsB = _Workspace(
        createFixtureWorkspace(directoryPrefix: 'sl016 det B 空間 '),
      );
      addTearDown(() {
        for (final dir in <String>[wsA.root, wsB.root]) {
          final d = Directory(dir);
          if (d.existsSync()) d.deleteSync(recursive: true);
        }
      });
      final outA = wsA.output('out');
      final outB = wsB.output('out');
      final runA = await wsA.runCli([
        '--config',
        wsA.config('e2e_glb_bundle.json'),
        '--output',
        outA,
      ]);
      final runB = await wsB.runCli([
        '--config',
        wsB.config('e2e_glb_bundle.json'),
        '--output',
        outB,
      ]);
      expect(runA.exitCode, 0, reason: runA.toString());
      expect(runB.exitCode, 0, reason: runB.toString());
      final invA = fileInventory(Directory(outA));
      final invB = fileInventory(Directory(outB));
      for (final path in <String>[
        'library.json',
        'character.glb',
        'skeleton.json',
        'clips/idle.motion',
        'clips/run.motion',
        'clips/walk.motion',
      ]) {
        expect(
          invB[path],
          invA[path],
          reason: 'cross-root byte equality: $path',
        );
        expect(
          File('$outB/$path').readAsBytesSync(),
          File('$outA/$path').readAsBytesSync(),
          reason: path,
        );
      }
      final cacheA = _decodeMap(wsA.cacheFile('out'));
      final cacheB = _decodeMap(wsB.cacheFile('out'));
      expect(_artifactKeys(cacheB), _artifactKeys(cacheA));
      // Cache keys use relative source identities, not absolute roots.
      final serializedCache = jsonEncode(cacheA);
      expect(serializedCache, isNot(contains(wsA.root)));
      expect(serializedCache, isNot(contains(wsB.root)));

      // Move the entire workspace (including output and sibling cache) to a
      // different absolute path with spaces/non-ASCII; reimport must hit cache
      // without rewriting any payload and keep identical library bytes.
      final movedRoot = copyWorkspace(wsA.root);
      addTearDown(() {
        final d = Directory(movedRoot);
        if (d.existsSync()) d.deleteSync(recursive: true);
      });
      final moved = _Workspace(movedRoot);
      final movedOut = moved.output('out');
      final movedBefore = fileMtimes(Directory(movedOut));
      final movedInvBefore = fileInventory(Directory(movedOut));
      await timestampTick();
      final warm = await moved.runCli([
        '--config',
        moved.config('e2e_glb_bundle.json'),
        '--output',
        movedOut,
      ]);
      expect(warm.exitCode, 0, reason: warm.toString());
      final movedAfter = fileMtimes(Directory(movedOut));
      final movedInvAfter = fileInventory(Directory(movedOut));
      for (final path in <String>[
        'character.glb',
        'skeleton.json',
        'clips/idle.motion',
        'clips/run.motion',
        'clips/walk.motion',
      ]) {
        expect(
          movedAfter[path],
          movedBefore[path],
          reason: '$path must be a cache hit after move',
        );
        expect(movedInvAfter[path], movedInvBefore[path], reason: path);
      }
      expect(
        movedInvAfter['library.json'],
        invA['library.json'],
        reason: 'moved library bytes must equal original library bytes',
      );
      final opened = await openMotionLibrary(movedOut);
      expect(opened.library.clipIds, <String>['idle', 'run', 'walk']);
      opened.library.dispose();
    },
  );

  test(
    'cancellation leaves prior outputs intact, cleans staging, and SIGINT reports import.cancelled',
    () async {
      final out = ws.output('cancel_out');
      expect(
        (await ws.runCli([
          '--config',
          ws.config('e2e_glb_bundle.json'),
          '--output',
          out,
        ])).exitCode,
        0,
      );
      File('$out/notes.txt').writeAsStringSync('keep');
      final priorInv = fileInventory(Directory(out));
      final priorCache = File(ws.cacheFile('cancel_out')).readAsStringSync();
      final batchConfig = await resolveImportConfig(
        cli: ImportCliOverrides(
          configPath: ws.config('batch_500_glb.json'),
          output: out,
        ),
        workingDirectory: ws.root,
      );
      // Pre-cancelled token stops before any conversion or output write.
      final preCancelled = ImportCancelToken()..cancel();
      final preResult = await ImportRunner.run(
        batchConfig,
        cancel: preCancelled,
      );
      expect(preResult.exitCode, 1);
      expect(preResult.report.errorCodes, contains('import.cancelled'));
      expect(fileInventory(Directory(out)), priorInv);
      expect(File(ws.cacheFile('cancel_out')).readAsStringSync(), priorCache);

      // Cancel mid-run from a timer while background batch conversion runs.
      final token = ImportCancelToken();
      final timer = Timer(const Duration(milliseconds: 200), token.cancel);
      final sw = Stopwatch()..start();
      final cancelled = await ImportRunner.run(batchConfig, cancel: token);
      sw.stop();
      timer.cancel();
      expect(token.isCancelled, isTrue);
      expect(cancelled.exitCode, 1);
      expect(cancelled.report.errorCodes, contains('import.cancelled'));
      expect(sw.elapsedMilliseconds, lessThan(4000));
      expect(fileInventory(Directory(out)), priorInv);
      expect(File(ws.cacheFile('cancel_out')).readAsStringSync(), priorCache);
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
      for (final id in opened.library.clipIds) {
        final lease = await opened.library.acquire(id);
        lease.release();
      }
      opened.library.dispose();

      // SIGINT in a real CLI subprocess mid-import. Run the script directly
      // (without the `dart run` compilation wrapper) so the signal reaches
      // the process that installed the SIGINT handler.
      final sigOut = ws.output('cancel_sigint_out');
      final process = await Process.start(dartExecutable(), <String>[
        cliScriptPath(),
        '--config',
        ws.config('batch_500_glb.json'),
        '--output',
        sigOut,
        '--progress',
      ], workingDirectory: repoRoot());
      final stdoutBuffer = StringBuffer();
      final stderrBuffer = StringBuffer();
      final ready = Completer<void>();
      final outDone = process.stdout.transform(utf8.decoder).listen((text) {
        stdoutBuffer.write(text);
        if (!ready.isCompleted &&
            stdoutBuffer.toString().contains('import.started')) {
          ready.complete();
        }
      }).asFuture<void>();
      final errDone = process.stderr
          .transform(utf8.decoder)
          .listen(stderrBuffer.write)
          .asFuture<void>();
      // A cold Linux runner may still be compiling after several seconds.
      // Signal the actual CLI only once its handler and config are ready.
      try {
        await ready.future.timeout(const Duration(seconds: 20));
        expect(process.kill(ProcessSignal.sigint), isTrue);
      } catch (_) {
        process.kill(ProcessSignal.sigkill);
        rethrow;
      }
      final exitCode = await process.exitCode.timeout(
        const Duration(seconds: 15),
      );
      await Future.wait<void>(<Future<void>>[outDone, errDone]);
      expect(exitCode, 1, reason: 'stderr=${stderrBuffer.toString()}');
      expect(
        '${stdoutBuffer.toString()}${stderrBuffer.toString()}',
        contains('import.cancelled'),
      );
      expect(
        Directory('$sigOut/$importStagingDirectoryName').existsSync(),
        isFalse,
      );
      expect(Directory(sigOut).existsSync(), isFalse);
    },
  );

  test(
    'crash mid-publish keeps prior library loadable through MotionLibrary before and after recovery',
    () async {
      final config = ws.config('e2e_glb_bundle.json');
      final out = ws.output('crash_lib_out');
      final cold = await ws.runCli(['--config', config, '--output', out]);
      expect(cold.exitCode, 0, reason: cold.toString());
      File('$out/notes.txt').writeAsStringSync('unrelated');
      final priorInv = fileInventory(Directory(out));
      final priorManifest = _decodeMap('$out/library.json');
      final priorContent = _clipContentIds(priorManifest);
      final priorIdleBytes = File('$out/clips/idle.motion').readAsBytesSync();

      // Build a second valid library B whose `idle` clip is replaced by a
      // jump take mapped to the same clip ID (duration 1.0 instead of 1.5).
      final base = ws.readConfig('e2e_glb_bundle.json');
      final altConfig = <String, Object?>{
        ...base,
        'animations': <Object?>[
          '../fixtures/motions/walk.glb',
          '../fixtures/motions/run.glb',
          '../fixtures/extras/jump.glb',
        ],
        'clips': <Object?>[
          <String, Object?>{
            'source': '../fixtures/motions/walk.glb',
            'clipId': 'walk',
            'loop': true,
            'semanticTags': <String>['locomotion', 'walk'],
          },
          <String, Object?>{
            'source': '../fixtures/motions/run.glb',
            'clipId': 'run',
            'loop': true,
            'semanticTags': <String>['locomotion', 'run'],
          },
          <String, Object?>{
            'source': '../fixtures/extras/jump.glb',
            'clipId': 'idle',
            'loop': false,
            'semanticTags': <String>['idle'],
          },
        ],
      };
      ws.writeConfig('alt_idle.json', altConfig);
      final altOut = ws.output('crash_alt_out');
      final altRun = await ws.runCli([
        '--config',
        ws.config('alt_idle.json'),
        '--output',
        altOut,
      ]);
      expect(altRun.exitCode, 0, reason: altRun.toString());
      final altManifestText = File('$altOut/library.json').readAsStringSync();
      final altManifest = _decodeMap('$altOut/library.json');
      final altIdleBytes = File('$altOut/clips/idle.motion').readAsBytesSync();
      expect(_clipContentIds(altManifest)['idle'], isNot(priorContent['idle']));

      Future<void> loadAndExpect(String outDir, {required bool altIdle}) async {
        final opened = await openMotionLibrary(outDir);
        expect(opened.library.clipIds, <String>['idle', 'run', 'walk']);
        final idleLease = await opened.library.acquire('idle');
        expect(idleLease.clip.duration, closeTo(altIdle ? 1.0 : 1.5, 1e-3));
        idleLease.release();
        for (final id in <String>['run', 'walk']) {
          final lease = await opened.library.acquire(id);
          expect(lease.clip.skeletonFingerprint, opened.skeleton.fingerprint);
          lease.release();
        }
        opened.library.dispose();
      }

      final helper = File(
        '${repoRoot()}/test/import/e2e/support/crash_publish.dart',
      );
      final spec = File('${ws.root}/.crash-spec.json');
      // Crash after clips/idle.motion was renamed (clips/run.motion event is
      // second in sorted payload order), before the new manifest is published.
      spec.writeAsStringSync(
        jsonEncode(<String, Object?>{
          'files': <Object?>[
            <String, Object?>{
              'path': 'clips/idle.motion',
              'contentBase64': base64Encode(altIdleBytes),
            },
            <String, Object?>{
              'path': 'clips/run.motion',
              'contentBase64': base64Encode(
                File('$out/clips/run.motion').readAsBytesSync(),
              ),
            },
            <String, Object?>{
              'path': 'library.json',
              'contentBase64': base64Encode(utf8.encode(altManifestText)),
            },
          ],
          'manifestPath': 'library.json',
          'afterManifest': <String>[],
          'ownedPaths': <String>[],
        }),
      );
      final crash = await Process.run(dartExecutable(), <String>[
        'run',
        helper.path,
        out,
        'payload',
        spec.path,
        'clips/run.motion',
      ], workingDirectory: repoRoot());
      expect(crash.exitCode, 137, reason: crash.stderr.toString());
      // Mixed state: canonical idle bytes are new, but old manifest points to
      // immutable old copy and remains fully loadable.
      expect(File('$out/clips/idle.motion').readAsBytesSync(), altIdleBytes);
      final mixedManifest = _decodeMap('$out/library.json');
      final mixedIdlePath =
          ((mixedManifest['clips']! as List)
                  .cast<Map<String, Object?>>()
                  .firstWhere((clip) => clip['id'] == 'idle')['path']!)
              as String;
      expect(mixedIdlePath, startsWith('.import-objects/old-'));
      expect(File('$out/$mixedIdlePath').readAsBytesSync(), priorIdleBytes);
      expect(_clipContentIds(mixedManifest)['idle'], priorContent['idle']);
      await loadAndExpect(out, altIdle: false);
      expect(File('$out/notes.txt').readAsStringSync(), 'unrelated');

      expect(ImportStaging.recover(out), ImportRecoveryAction.rolledBack);
      final recoveredInv = fileInventory(Directory(out));
      for (final entry in priorInv.entries) {
        expect(recoveredInv[entry.key], entry.value, reason: entry.key);
      }
      expect(
        Directory('$out/$importObjectsDirectoryName').existsSync(),
        isFalse,
      );
      await loadAndExpect(out, altIdle: false);

      // Crash after the new manifest is published (roll-forward): the new
      // library must load before and after recovery, with unrelated files kept.
      spec.writeAsStringSync(
        jsonEncode(<String, Object?>{
          'files': <Object?>[
            <String, Object?>{
              'path': 'clips/idle.motion',
              'contentBase64': base64Encode(altIdleBytes),
            },
            <String, Object?>{
              'path': 'clips/run.motion',
              'contentBase64': base64Encode(
                File('$out/clips/run.motion').readAsBytesSync(),
              ),
            },
            <String, Object?>{
              'path': 'library.json',
              'contentBase64': base64Encode(utf8.encode(altManifestText)),
            },
            <String, Object?>{
              'path': 'import-report.json',
              'content': '{"v":2}',
            },
          ],
          'manifestPath': 'library.json',
          'afterManifest': <String>['import-report.json'],
          'ownedPaths': <String>[],
        }),
      );
      final crashAfterManifest = await Process.run(dartExecutable(), <String>[
        'run',
        helper.path,
        out,
        'metadata',
        spec.path,
      ], workingDirectory: repoRoot());
      expect(
        crashAfterManifest.exitCode,
        137,
        reason: crashAfterManifest.stderr.toString(),
      );
      await loadAndExpect(out, altIdle: true);
      expect(File('$out/notes.txt').readAsStringSync(), 'unrelated');
      expect(ImportStaging.recover(out), ImportRecoveryAction.rolledForward);
      await loadAndExpect(out, altIdle: true);
      expect(
        Directory('$out/$importObjectsDirectoryName').existsSync(),
        isFalse,
      );
      expect(
        Directory('$out/$importStagingDirectoryName').existsSync(),
        isFalse,
      );
      expect(File('$out/clips/idle.motion').readAsBytesSync(), altIdleBytes);
      expect(File('$out/library.json').readAsStringSync(), altManifestText);
    },
  );
}
