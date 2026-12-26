import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

import '../../tool/fixtures/generate.dart';
import '../../tool/fixtures/sha256.dart';
import 'glb_inspection.dart';

const String manifestPath = 'test/fixtures/manifest.json';

Map<String, Object?> _map(Object? value) =>
    (value as Map).cast<String, Object?>();

List<Object?> _list(Object? value) => (value as List).cast<Object?>();

Map<String, Object?> loadManifest() =>
    _map(jsonDecode(File(manifestPath).readAsStringSync()));

Map<String, Object?> manifestEntry(String id) => _map(
  _list(
    loadManifest()['fixtures'],
  ).firstWhere((entry) => _map(entry)['id'] == id),
);

void main() {
  group('SL-001 fixture manifest', () {
    test(
      'records source, rights, hash, axes, units, frame rate and expectations',
      () {
        final manifest = loadManifest();
        expect(manifest['schemaVersion'], 1);
        expect(manifest['generator'], 'tool/fixtures/generate.dart');
        expect(manifest['source'], contains('Authored synthetic'));
        expect(manifest['rights'], contains('CC0-1.0'));
        expect(manifest['rights'], contains('redistributable'));
        expect(manifest['axes'], isA<Map>());
        expect(_map(manifest['axes'])['up'], '+Y');
        expect(_map(manifest['axes'])['forward'], '-Z');
        expect(_map(manifest['axes'])['handedness'], 'right-handed');
        expect(_map(manifest['units'])['length'], 'metre');
        expect(_map(manifest['units'])['angle'], 'radian');
        expect(_map(manifest['units'])['time'], 'second');
        expect(manifest['frameRateHz'], 120);
        final fixtures = _list(manifest['fixtures']);
        expect(fixtures.length, greaterThanOrEqualTo(19));
        final ids = fixtures.map((entry) => _map(entry)['id']).toList();
        expect(
          ids,
          containsAll([
            'tiny_character',
            'tiny_character_cpu',
            'three_joint_chain',
            'branched_nonhumanoid',
            'humanoid_a',
            'humanoid_b',
            'duplicate_names',
            'negative_quaternion',
          ]),
        );
        for (final raw in fixtures) {
          final entry = _map(raw);
          for (final key in [
            'id',
            'path',
            'kind',
            'description',
            'source',
            'rights',
            'sha256',
            'byteLength',
            'axes',
            'units',
            'frameRate',
            'duration',
            'expectedJoints',
            'materials',
            'animations',
            'features',
          ]) {
            expect(
              entry.containsKey(key),
              isTrue,
              reason: '${entry['id']} $key',
            );
          }
          final path = entry['path'] as String;
          expect(path, startsWith('test/fixtures/'));
          final file = File(path);
          expect(file.existsSync(), isTrue, reason: path);
          final bytes = file.readAsBytesSync();
          expect(entry['byteLength'], bytes.length, reason: '$path byteLength');
          expect(entry['sha256'], sha256Hex(bytes), reason: '$path sha256');
          expect((entry['sha256'] as String).length, 64);
          expect(entry['source'], isNotEmpty);
          expect(entry['rights'], contains('CC0-1.0'));
          expect(_map(entry['axes'])['up'], '+Y');
          expect(_map(entry['units'])['length'], 'metre');
          expect(entry['frameRate'], 120);
          expect(entry['features'], isNotEmpty);
          if (entry['kind'] == 'malformed') {
            expect(entry['expectedFailure'], isA<Map>());
            expect(_map(entry['expectedFailure'])['category'], isNotEmpty);
            expect(_map(entry['expectedFailure'])['description'], isNotEmpty);
          } else {
            expect(entry['kind'], 'runtime_asset');
            expect(entry['duration'], isA<num>());
            expect((entry['duration'] as num).toDouble(), greaterThan(0));
            expect(entry['expectedJoints'], isNotEmpty);
            expect(entry['animations'], isNotEmpty);
          }
        }
      },
    );

    test('asset expectations match authored fixture features', () {
      final tiny = manifestEntry('tiny_character');
      expect(tiny['materials'], ['Body', 'Accent']);
      final tinyAnimations = _list(tiny['animations']);
      expect(tinyAnimations.map((entry) => _map(entry)['name']), [
        'Idle',
        'Walk',
        'Run',
        'Jump',
      ]);
      final durations = [
        for (final entry in tinyAnimations)
          (_map(entry)['duration'] as num).toDouble(),
      ];
      expect(durations.toSet().length, 4, reason: 'durations must be distinct');
      expect(durations, [2.0, 1.0, 0.6, 1.5]);
      final interpolations = {
        for (final entry in tinyAnimations)
          ...(_list(_map(entry)['interpolations']).cast<String>()),
      };
      expect(interpolations, containsAll(['LINEAR', 'CUBICSPLINE']));
      final jump = _map(
        tinyAnimations.firstWhere((entry) => _map(entry)['name'] == 'Jump'),
      );
      expect(_map(jump['metadata'])['takeoffSeconds'], 0.25);
      expect(_map(jump['metadata'])['touchdownSeconds'], 1.0);
      expect(_map(jump['metadata'])['apexSeconds'], 0.75);
      expect(
        tiny['features'],
        containsAll([
          'skinned_mesh',
          'weighted_mesh',
          'two_materials',
          'non_skeletal_parent_transform',
          'negative_quaternion_sign',
          'embedded_animations',
        ]),
      );
      expect(_map(tiny['mesh'])['primitives'], 2);
      expect(_map(tiny['mesh'])['vertexCount'], greaterThan(0));
      expect(_map(tiny['skin'])['jointCount'], 14);
      expect(_map(tiny['skin'])['jointOrder'], hasLength(14));
      expect(_map(tiny['nonSkeletalAncestor'])['node'], 'CharacterRoot');
      expect(_map(tiny['nonSkeletalAncestor'])['scale'], [0.75, 0.75, 0.75]);
      expect(_map(tiny['negativeQuaternionSigns']), isNotEmpty);

      final tinyCpu = manifestEntry('tiny_character_cpu');
      expect(tinyCpu['materials'], isEmpty);
      expect(tinyCpu['features'], contains('cpu_only_no_gpu_upload'));
      expect(_map(tinyCpu)['matchesAssetHierarchy'], 'tiny_character');
      expect(_map(tinyCpu)['matchesAssetTracks'], 'tiny_character');
      expect(
        _map(tinyCpu)['omittedUploads'],
        containsAll(['meshes', 'materials', 'skins']),
      );
      expect(
        _list(tinyCpu['animations']).map((entry) => _map(entry)['name']),
        _list(tiny['animations']).map((entry) => _map(entry)['name']),
      );

      final chain = manifestEntry('three_joint_chain');
      expect(_list(chain['expectedJoints']), hasLength(3));
      final chainAnimations = _list(chain['animations']);
      expect(chainAnimations, hasLength(3));
      final chainInterpolations = {
        for (final entry in chainAnimations)
          ...(_list(_map(entry)['interpolations']).cast<String>()),
      };
      expect(
        chainInterpolations,
        containsAll(['LINEAR', 'CUBICSPLINE', 'STEP']),
      );
      final chainMetadata = _map(
        chainAnimations.firstWhere(
          (entry) => _map(entry)['name'] == 'ChainLinear',
        ),
      );
      expect(_map(_map(chainMetadata['metadata'])['analytic']), isNotEmpty);

      final branched = manifestEntry('branched_nonhumanoid');
      expect(_list(branched['expectedJoints']), hasLength(7));
      expect(branched['features'], contains('branched_nonhumanoid'));
      expect(branched['features'], contains('no_humanoid_assumptions'));
      expect(_map(branched['scaledRoot'])['scale'], [1.5, 1.5, 1.5]);

      final humanoidA = manifestEntry('humanoid_a');
      final humanoidB = manifestEntry('humanoid_b');
      expect(_list(humanoidA['expectedJoints']), hasLength(9));
      expect(_list(humanoidB['expectedJoints']), hasLength(9));
      expect(
        _map(humanoidA['restPoseSummary'])['hipsTranslation'],
        isNot(equals(_map(humanoidB['restPoseSummary'])['hipsTranslation'])),
      );
      expect(
        _map(humanoidA['restPoseSummary'])['rootScale'],
        isNot(equals(_map(humanoidB['restPoseSummary'])['rootScale'])),
      );
      expect(
        _map(humanoidA['restPoseSummary'])['headRotation'],
        isNot(equals(_map(humanoidB['restPoseSummary'])['headRotation'])),
      );
      expect(
        _list(humanoidA['animations']).map((entry) => _map(entry)['duration']),
        isNot(
          equals(
            _list(
              humanoidB['animations'],
            ).map((entry) => _map(entry)['duration']),
          ),
        ),
      );

      final duplicate = manifestEntry('duplicate_names');
      expect(duplicate['features'], contains('duplicate_display_names'));
      final duplicateJoints = _list(
        duplicate['expectedJoints'],
      ).map(_map).toList();
      final duplicateNames = duplicateJoints
          .map((entry) => entry['name'])
          .toList();
      expect(duplicateNames.where((name) => name == 'Upper').length, 2);
      expect(duplicateNames.where((name) => name == 'Joint').length, 2);
      expect(
        duplicateJoints.map((entry) => entry['path']).toSet().length,
        duplicateJoints.length,
      );

      final negative = manifestEntry('negative_quaternion');
      expect(negative['features'], contains('negative_quaternion_sign'));
      expect(negative['features'], contains('sign_flipping_animation_keys'));
    });

    test(
      'generator is deterministic and reproduces committed fixture bytes',
      () async {
        final committed = Directory('test/fixtures');
        final committedFiles = <String, List<int>>{};
        for (final entity in committed.listSync(recursive: true)) {
          if (entity is! File) continue;
          final path = entity.path.replaceAll('\\', '/');
          final generatedPath =
              path == manifestPath ||
              path.startsWith('test/fixtures/assets/') ||
              path.startsWith('test/fixtures/malformed/');
          if (!generatedPath) continue;
          committedFiles[path] = entity.readAsBytesSync();
        }
        expect(committedFiles.keys, contains(manifestPath));

        final tempRoots = <Directory>[
          Directory.systemTemp.createTempSync('sl001_fixture_a_'),
          Directory.systemTemp.createTempSync('sl001_fixture_b_'),
        ];
        try {
          for (final root in tempRoots) {
            await generateFixtures(outputRoot: root);
          }
          for (final root in tempRoots) {
            final generatedFiles = <String, List<int>>{};
            for (final entity in Directory(
              '${root.path}/test/fixtures',
            ).listSync(recursive: true)) {
              if (entity is! File) continue;
              final path = entity.path
                  .replaceAll('\\', '/')
                  .replaceFirst('${root.path}/', '');
              generatedFiles[path] = entity.readAsBytesSync();
            }
            expect(
              generatedFiles.keys.toSet(),
              committedFiles.keys.toSet(),
              reason: 'generated file set must match committed fixture set',
            );
            for (final entry in committedFiles.entries) {
              final generated = generatedFiles[entry.key];
              expect(generated, isNotNull, reason: entry.key);
              expect(
                sha256Hex(generated!),
                sha256Hex(entry.value),
                reason: '${entry.key} must be byte-identical across runs',
              );
            }
          }
          // The two temp runs also match each other byte for byte.
          final first = _snapshotFixtures(tempRoots[0]);
          final second = _snapshotFixtures(tempRoots[1]);
          expect(first.keys.toSet(), second.keys.toSet());
          for (final path in first.keys) {
            expect(first[path], second[path], reason: path);
          }
        } finally {
          for (final root in tempRoots) {
            if (root.existsSync()) root.deleteSync(recursive: true);
          }
        }
      },
    );

    test(
      'malformed fixture family is structurally flawed in the declared way',
      () {
        final malformed = _list(
          loadManifest()['fixtures'],
        ).map(_map).where((entry) => entry['kind'] == 'malformed').toList();
        expect(malformed.length, 11);
        expect(
          malformed.map((entry) => entry['id']),
          containsAll([
            'bad_magic',
            'truncated_header',
            'invalid_json_chunk',
            'out_of_range_node',
            'zero_duration_clips',
            'nonfinite_motion_json',
            'duplicate_times_motion_json',
            'non_monotonic_times_motion_json',
            'cycle_skeleton_json',
            'duplicate_joint_id_json',
            'non_unit_quaternion_json',
          ]),
        );
        File file(String id) {
          final entry = malformed.firstWhere((entry) => entry['id'] == id);
          return File(entry['path'] as String);
        }

        expect(
          () => readGlb(file('bad_magic').readAsBytesSync()),
          throwsA(isA<FormatException>()),
        );
        expect(
          () => readGlb(file('truncated_header').readAsBytesSync()),
          throwsA(isA<FormatException>()),
        );
        expect(
          () => readGlb(file('invalid_json_chunk').readAsBytesSync()),
          throwsA(isA<FormatException>()),
        );
        final outOfRange = readGlb(file('out_of_range_node').readAsBytesSync());
        final outNodes = glbMaps(outOfRange.json['nodes']);
        final children = glbMap(outNodes.single)['children'] as List;
        expect(children.single, 99);
        expect(outNodes.length, 1);

        final zeroDuration = readGlb(
          file('zero_duration_clips').readAsBytesSync(),
        );
        expect(glbMaps(zeroDuration.json['animations']).length, 4);
        for (final animation in glbMaps(zeroDuration.json['animations'])) {
          final sampler = glbMaps(animation['samplers']).single;
          final times = readFloatAccessor(
            zeroDuration,
            sampler['input'] as int,
          );
          expect(times, [0.0]);
        }
        expect(zeroDuration.json['meshes'], isNull);

        final nonfinite =
            jsonDecode(file('nonfinite_motion_json').readAsStringSync())
                as Map<String, Object?>;
        final nonfiniteTrack = _map(_list(nonfinite['tracks']).single);
        final nonfiniteValues = _list(
          nonfiniteTrack['values'],
        ).map((value) => (value as num).toDouble()).toList();
        expect(nonfiniteValues.any((value) => !value.isFinite), isTrue);

        final duplicateTimes = _map(
          jsonDecode(file('duplicate_times_motion_json').readAsStringSync()),
        );
        final duplicateTrack = _map(_list(duplicateTimes['tracks']).single);
        final duplicateTimeValues = _list(
          duplicateTrack['times'],
        ).map((value) => (value as num).toDouble()).toList();
        expect(duplicateTimeValues[1], duplicateTimeValues[2]);

        final nonMonotonic = _map(
          jsonDecode(
            file('non_monotonic_times_motion_json').readAsStringSync(),
          ),
        );
        final nonMonotonicTrack = _map(_list(nonMonotonic['tracks']).single);
        final nonMonotonicTimes = _list(
          nonMonotonicTrack['times'],
        ).map((value) => (value as num).toDouble()).toList();
        expect(nonMonotonicTimes[1], greaterThan(nonMonotonicTimes[2]));

        final cycle = _map(
          jsonDecode(file('cycle_skeleton_json').readAsStringSync()),
        );
        final cycleJoints = _list(cycle['joints']).map(_map).toList();
        final parents = {
          for (final joint in cycleJoints) joint['id']: joint['parentId'],
        };
        expect(parents['a'], 'b');
        expect(parents['b'], 'a');

        final duplicateId = _map(
          jsonDecode(file('duplicate_joint_id_json').readAsStringSync()),
        );
        final duplicateJointIds = _list(
          duplicateId['joints'],
        ).map((joint) => _map(joint)['id']).toList();
        expect(
          duplicateJointIds.toSet().length,
          lessThan(duplicateJointIds.length),
        );

        final nonUnit = _map(
          jsonDecode(file('non_unit_quaternion_json').readAsStringSync()),
        );
        final rotation = _list(
          _map(_list(nonUnit['joints']).single)['restRotation'],
        ).cast<num>();
        final norm = math.sqrt(
          rotation.fold<double>(0, (sum, value) => sum + value * value),
        );
        expect(norm, isNot(closeTo(1.0, 1e-6)));
      },
    );
  });
}

Map<String, String> _snapshotFixtures(Directory root) {
  final files = <String, String>{};
  for (final entity in Directory(
    '${root.path}/test/fixtures',
  ).listSync(recursive: true)) {
    if (entity is! File) continue;
    final path = entity.path
        .replaceAll('\\', '/')
        .replaceFirst('${root.path}/', '');
    files[path] = sha256Hex(entity.readAsBytesSync());
  }
  return files;
}
