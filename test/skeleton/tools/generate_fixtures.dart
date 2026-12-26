// Deterministic generator for SL-003 skeleton input fixtures.
//
// Run from the repository root:
//   fvm dart run test/skeleton/tools/generate_fixtures.dart
//
// Inverse bind matrices are derived from the independent row-major reference
// implementation in test/skeleton/reference_math.dart, not from production
// code.

import 'dart:convert';
import 'dart:io';

import '../reference_math.dart';

void main() {
  final definitions = <Map<String, Object?>>[
    humanoidScaledRootFixture(),
    branchedNonHumanoidFixture(),
    duplicateNamesFixture(),
  ];
  final outputDirectory = Directory('test/skeleton/fixtures')
    ..createSync(recursive: true);
  for (final definition in definitions) {
    final joints = (definition['joints']! as List).cast<Map<String, Object?>>();
    final worlds = referenceRestWorldsRowMajor(joints);
    final palettes = <Map<String, Object?>>[];
    for (final raw
        in (definition['skinPalettes']! as List).cast<Map<String, Object?>>()) {
      final jointIds = (raw['jointIds']! as List).cast<String>();
      palettes.add(<String, Object?>{
        'name': raw['name'],
        'jointIds': jointIds,
        'inverseBindMatrices': <Object?>[
          for (final id in jointIds)
            rowMajorToColumnMajor(inverseAffineRowMajor(worlds[id]!)),
        ],
      });
    }
    final payload = <String, Object?>{
      'id': definition['id'],
      'description': definition['description'],
      'joints': joints,
      'skinPalettes': palettes,
    };
    final file = File('${outputDirectory.path}/${definition['id']}.input.json');
    file.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(payload)}\n',
    );
  }
}
