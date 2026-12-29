import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'fbx_test_support.dart';

const _bridgePath = 'tool/blender/fbx_bridge.py';
const _probeScript = 'test/import/fbx/stale_curve_probe.py';

void main() {
  test(
    'stale F-curve targets are classified and diagnosed by the real bridge on both Blender versions',
    () async {
      for (final blender in [blender42Path, blender53Path]) {
        requireBlenderBinary(blender);
        final temp = await Directory.systemTemp.createTemp('sl_stale_curve_');
        try {
          final out = File('${temp.path}/result.json');
          final run = await Process.run(blender, <String>[
            '--background',
            '--factory-startup',
            '--disable-autoexec',
            '--python-exit-code',
            '1',
            '--python',
            _probeScript,
            '--',
            '$repositoryRoot/$_bridgePath',
            out.path,
          ], workingDirectory: repositoryRoot);
          expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
          expect(out.existsSync(), isTrue);
          final data = (jsonDecode(out.readAsStringSync()) as Map)
              .cast<String, Object?>();
          final enumeration = (data['enumeration']! as Map)
              .cast<String, Object?>();
          final actions = (enumeration['actions']! as List)
              .cast<Map<String, Object?>>();
          final stale = actions.singleWhere(
            (entry) => entry['rawName'] == 'StaleTake',
          );
          expect(stale['valid'], false);
          expect(stale['issues'], ['missing_target_bones']);
          expect(stale['targetBones'], ['Root', 'GhostBone']);
          expect(stale['matchedRigs'], isEmpty);
          final valid = actions.singleWhere(
            (entry) => entry['rawName'] == 'ValidTake',
          );
          expect(valid['valid'], true);
          expect(valid['matchedRigs'], ['StaleRig']);
          final invalid = (data['invalid']! as List)
              .cast<Map<String, Object?>>();
          expect(invalid, hasLength(1));
          expect(invalid.single['rawName'], 'StaleTake');
          expect(invalid.single['issues'], ['missing_target_bones:GhostBone']);
          final error = (data['error']! as Map).cast<String, Object?>();
          expect(error['code'], 'invalid_action');
          expect(error['message'], contains('StaleTake'));
          expect(error['message'], contains('GhostBone'));
          expect(error['remediation'], contains('existing bones'));
          final details = (error['details']! as Map).cast<String, Object?>();
          expect(details['armature'], 'StaleRig');
          expect(
            (details['actions']! as List).cast<Map<String, Object?>>().single,
            containsPair('rawName', 'StaleTake'),
          );
        } finally {
          await temp.delete(recursive: true);
        }
      }
    },
  );
}
