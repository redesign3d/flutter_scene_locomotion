import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_clip_codec.dart';

import 'motion_fixtures.dart';

final BigInt _maxSafeInteger = BigInt.parse('1fffffffffffff', radix: 16);

/// Returns human-readable JS/web safety violations for [source].
List<String> webSafetyViolations(String source) {
  final violations = <String>[];
  for (final forbidden in <String>['.setUint64(', '.getUint64(']) {
    if (source.contains(forbidden)) {
      violations.add('contains dart2js-unsupported $forbidden');
    }
  }
  final hexLiteral = RegExp(r'0x[0-9a-fA-F]+');
  for (final match in hexLiteral.allMatches(source)) {
    final literal = match.group(0)!;
    final value = BigInt.parse(literal.substring(2), radix: 16);
    if (value > _maxSafeInteger) {
      violations.add('integer literal $literal exceeds 2^53-1');
    }
  }
  final decimalLiteral = RegExp(
    r'(?<![A-Za-z0-9_.])(\d{15,})(?![A-Za-z0-9_.])',
  );
  for (final match in decimalLiteral.allMatches(source)) {
    final literal = match.group(0)!;
    final value = BigInt.parse(literal);
    if (value > _maxSafeInteger) {
      violations.add('integer literal $literal exceeds 2^53-1');
    }
  }
  return violations;
}

void main() {
  group('web/JS safety', () {
    test(
      'serialization sources avoid dart2js-unsupported APIs and literals',
      () {
        // Guard the scanner itself against regressions.
        expect(
          webSafetyViolations('const x = 0xffffffffffffffff;'),
          isNotEmpty,
        );
        expect(
          webSafetyViolations('view.setUint64(0, 1, Endian.little);'),
          isNotEmpty,
        );
        expect(webSafetyViolations('final x = 9007199254740993;'), isNotEmpty);
        expect(webSafetyViolations('const x = 0xffffffff;'), isEmpty);

        final files =
            Directory('lib/src/serialization')
                .listSync()
                .whereType<File>()
                .where((file) => file.path.endsWith('.dart'))
                .toList()
              ..sort((a, b) => a.path.compareTo(b.path));
        expect(files, isNotEmpty);
        for (final file in files) {
          final violations = webSafetyViolations(file.readAsStringSync());
          expect(
            violations,
            isEmpty,
            reason: '${file.path}: ${violations.join('; ')}',
          );
        }
      },
    );

    test('payload totalLength is stored as two little-endian u32 words', () {
      final rig = buildSerializationSkeleton();
      final bytes = MotionClipCodec.encode(buildSimpleIdleClip(skeleton: rig));
      final view = ByteData.sublistView(bytes);
      expect(view.getUint32(20, Endian.little), bytes.length);
      expect(view.getUint32(24, Endian.little), 0);
      // Low word byte order is little-endian.
      expect(bytes.sublist(20, 24), <int>[
        bytes.length & 0xff,
        (bytes.length >> 8) & 0xff,
        (bytes.length >> 16) & 0xff,
        (bytes.length >> 24) & 0xff,
      ]);
      expect(bytes.sublist(24, 28), <int>[0, 0, 0, 0]);
    });
  });
}
