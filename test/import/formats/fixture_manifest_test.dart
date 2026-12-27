import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../../tool/fixtures/sha256.dart';

Map<String, Object?> _map(Object? value) =>
    (value as Map).cast<String, Object?>();
List<Object?> _list(Object? value) => (value as List).cast<Object?>();

void main() {
  group('SL-011 fixture manifest', () {
    late Map<String, Object?> manifest;

    setUpAll(() {
      manifest = _map(
        jsonDecode(
          File('test/import/formats/manifest.json').readAsStringSync(),
        ),
      );
    });

    test('lists redistributable fixtures with matching hashes and sizes', () {
      expect(
        manifest['generator'],
        'test/import/formats/tools/generate_fixtures.dart',
      );
      expect(manifest['rights'], contains('CC0-1.0'));
      final fixtures = _list(manifest['fixtures']).map(_map).toList();
      expect(fixtures.length, 19);
      final ids = fixtures.map((entry) => entry['id'] as String).toList();
      expect(ids.toSet().length, ids.length);
      expect(
        ids,
        containsAll(<String>[
          'equivalent_glb',
          'equivalent_external_gltf',
          'equivalent_external_bin',
          'equivalent_data_uri_gltf',
          'malformed_buffer',
          'unknown_required_extension',
          'broken_hierarchy',
          'short_frames',
          'mixed_sample_counts',
          'unsupported_interpolation',
          'bvh_known',
          'bvh_order_zxy',
          'bvh_order_xyz',
          'bvh_malformed_hierarchy',
          'bvh_unsupported_channel',
          'bvh_short_frame',
          'bvh_frame_count_mismatch',
          'bvh_missing_motion',
          'bvh_invalid_frame_time',
        ]),
      );
      for (final entry in fixtures) {
        final relative = entry['path'] as String;
        final file = File('test/import/formats/$relative');
        expect(file.existsSync(), isTrue, reason: 'missing $relative');
        final bytes = file.readAsBytesSync();
        expect(bytes.length, entry['bytes'], reason: 'byte count $relative');
        expect(sha256Hex(bytes), entry['sha256'], reason: 'sha256 $relative');
      }

      final equivalent = fixtures.firstWhere(
        (entry) => entry['id'] == 'equivalent_glb',
      );
      expect(equivalent['format'], 'glb');
      expect(equivalent['units'], 'metre');
      expect(equivalent['axes'], contains('+Y up'));
      expect(equivalent['takes'], <String>['Walk', 'CubicTurn']);
      expect(equivalent['joints'], <String>['Root', 'Hips', 'Spine']);
      expect(equivalent['skinJointPalette'], <String>['Spine', 'Hips']);

      final known = fixtures.firstWhere((entry) => entry['id'] == 'bvh_known');
      expect(known['fps'], 2.0);
      expect(known['frames'], 3);
      expect(known['joints'], <String>['Hips', 'Spine', 'End Site']);
      expect(known['knownWorldEndSite'], <Object?>[
        <double>[0, 1.5, 0],
        <double>[0, 0, 0.5],
        <double>[0, 3.5, 0],
      ]);

      final failureCases = _list(manifest['failureCases']).map(_map).toList();
      final failureIds = failureCases
          .map((entry) => entry['id'] as String)
          .toList();
      expect(
        failureIds,
        containsAll(<String>[
          'gltf_malformed_buffer',
          'gltf_unknown_required_extension',
          'gltf_broken_hierarchy',
          'gltf_short_frames',
          'gltf_mixed_sample_counts',
          'gltf_unsupported_interpolation',
          'gltf_nonexistent_take',
          'gltf_external_buffer_unavailable',
          'bvh_missing_basis',
          'bvh_malformed_hierarchy',
          'bvh_unsupported_channel',
          'bvh_short_frame',
          'bvh_frame_count_mismatch',
          'bvh_missing_motion',
          'bvh_invalid_frame_time',
          'bvh_nonexistent_take',
        ]),
      );
      for (final entry in failureCases) {
        final fixture = entry['fixture'] as String;
        expect(
          File('test/import/formats/fixtures/$fixture').existsSync(),
          isTrue,
          reason: 'failure fixture $fixture',
        );
        expect(entry['expectedCode'], isA<String>());
      }
    });
  });
}
