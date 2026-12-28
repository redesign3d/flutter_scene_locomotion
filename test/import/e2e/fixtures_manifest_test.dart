import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/import/import_cache.dart';

void main() {
  test('e2e fixture manifests match committed bytes and provenance', () {
    final manifest =
        jsonDecode(
              File('test/import/e2e/fixtures/manifest.json').readAsStringSync(),
            )
            as Map<String, Object?>;
    expect(manifest['rights'], contains('CC0-1.0'));
    final files = manifest['files']! as Map<String, Object?>;
    expect(files.length, greaterThanOrEqualTo(11));
    for (final entry in files.entries) {
      final record = entry.value! as Map<String, Object?>;
      final file = File('test/import/e2e/fixtures/${entry.key}');
      expect(file.existsSync(), isTrue, reason: entry.key);
      final bytes = file.readAsBytesSync();
      expect(record['byteLength'], bytes.length, reason: entry.key);
      expect(record['sha256'], importBytesSha256Hex(bytes), reason: entry.key);
    }
    expect((manifest['joints']! as List).cast<String>(), hasLength(20));

    final fbxManifest =
        jsonDecode(
              File(
                'test/import/e2e/fixtures/fbx/manifest.json',
              ).readAsStringSync(),
            )
            as Map<String, Object?>;
    expect(fbxManifest['rights'], contains('CC0-1.0'));
    final fbxFiles = fbxManifest['files']! as Map<String, Object?>;
    expect(fbxFiles.keys.toSet(), <String>{
      'mixamo_full_character.fbx',
      'motions/mixamo_walk.fbx',
      'motions/mixamo_run.fbx',
    });
    for (final entry in fbxFiles.entries) {
      final record = entry.value! as Map<String, Object?>;
      final bytes = File(
        'test/import/e2e/fixtures/fbx/${entry.key}',
      ).readAsBytesSync();
      expect(record['byteLength'], bytes.length, reason: entry.key);
      expect(record['sha256'], importBytesSha256Hex(bytes), reason: entry.key);
    }
    expect(
      (fbxManifest['canonicalJoints']! as List).cast<String>(),
      hasLength(20),
    );
  });
}
