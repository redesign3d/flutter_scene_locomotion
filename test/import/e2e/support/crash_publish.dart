/// Child-process helper that starts a real [ImportStaging] publish and dies
/// hard at a chosen point so the parent test can verify crash recovery.
///
/// Usage: `dart run crash_publish.dart OUTPUT_DIR MODE SPEC_JSON [ARG]`
///   mode = staging   -> stages files and exits without publishing
///   mode = payload   -> exits during the payload rename of ARG
///   mode = manifest  -> exits after all payloads, just before commit
///   mode = metadata  -> exits right after the manifest publish event
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_scene_locomotion/src/import/import_cache.dart';

Future<void> main(List<String> args) async {
  final outputDir = args[0];
  final mode = args[1];
  final specPath = args[2];
  final arg = args.length > 3 ? args[3] : '';
  final spec =
      jsonDecode(File(specPath).readAsStringSync()) as Map<String, Object?>;
  final files = (spec['files']! as List).cast<Map<String, Object?>>();
  final manifestPath = spec['manifestPath']! as String;
  final afterManifest = (spec['afterManifest'] as List? ?? const <Object?>[])
      .cast<String>();
  final ownedPaths = <String>{
    ...(spec['ownedPaths'] as List? ?? const <Object?>[]).cast<String>(),
  };

  final staging = await ImportStaging.open(outputDir);
  for (final entry in files) {
    final base64Content = entry['contentBase64'];
    if (base64Content is String) {
      await staging.writeBytes(
        entry['path']! as String,
        base64Decode(base64Content),
      );
    } else {
      await staging.writeString(
        entry['path']! as String,
        entry['content']! as String,
      );
    }
  }
  if (mode == 'staging') {
    exit(137);
  }
  await staging.publish(
    manifestPath: manifestPath,
    afterManifest: afterManifest,
    ownedPaths: ownedPaths,
    onEvent: (event) {
      if (mode == 'payload' &&
          event.phase == ImportPublishPhase.payload &&
          event.path == arg) {
        exit(137);
      }
      if (mode == 'manifest' && event.phase == ImportPublishPhase.manifest) {
        exit(137);
      }
      if (mode == 'metadata' && event.phase == ImportPublishPhase.metadata) {
        exit(137);
      }
    },
  );
  exit(0);
}
