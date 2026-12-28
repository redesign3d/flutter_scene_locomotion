import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_clip_codec.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'motion_fixtures.dart';
import 'motion_payload_tools.dart';

SceneLocomotionException _expectError(
  void Function() body,
  String expectedCode,
) {
  try {
    body();
  } on SceneLocomotionException catch (error) {
    expect(error.diagnostics, isNotEmpty);
    expect(error.diagnostics.first.stage, 'serialization');
    expect(error.diagnostics.first.code, expectedCode);
    return error;
  }
  fail('Expected SceneLocomotionException with code $expectedCode');
}

void _expectInspectAndDecodeError(
  Uint8List bytes,
  SkeletonDefinition rig,
  String expectedCode,
) {
  _expectError(() => MotionClipCodec.inspect(bytes), expectedCode);
  _expectError(
    () => MotionClipCodec.decode(bytes, skeleton: rig),
    expectedCode,
  );
}

void main() {
  late SkeletonDefinition rig;
  late Uint8List valid;
  late SectionRecord metaSection;
  late SectionRecord tracksSection;
  late SectionRecord markersSection;
  late SectionRecord contactsSection;
  late SectionRecord stringsSection;
  late SectionRecord dataSection;

  setUp(() {
    rig = buildSerializationSkeleton();
    valid = MotionClipCodec.encode(buildRichWalkClip(skeleton: rig));
    metaSection = sectionById(valid, 1);
    tracksSection = sectionById(valid, 2);
    markersSection = sectionById(valid, 4);
    contactsSection = sectionById(valid, 5);
    stringsSection = sectionById(valid, 7);
    dataSection = sectionById(valid, 8);
  });

  group('truncation and framing', () {
    test('short header fails as truncated', () {
      final short = Uint8List.sublistView(valid, 0, 40);
      _expectInspectAndDecodeError(short, rig, 'motion.truncated');
      final zero = Uint8List(0);
      _expectInspectAndDecodeError(zero, rig, 'motion.truncated');
    });

    test('truncated body fails before parsing', () {
      final truncated = Uint8List.sublistView(valid, 0, valid.length - 16);
      _expectInspectAndDecodeError(truncated, rig, 'motion.truncated');
    });

    test('trailing bytes beyond declared length fail', () {
      final trailing = Uint8List(valid.length + 8)
        ..setRange(0, valid.length, valid);
      _expectInspectAndDecodeError(trailing, rig, 'motion.invalid_range');
    });

    test('bad magic fails', () {
      final badMagic = mutatePayload(
        valid,
        (view, bytes) => bytes[0] ^= 0xff,
        reseal: false,
      );
      _expectInspectAndDecodeError(badMagic, rig, 'motion.bad_magic');
    });

    test('unsupported major and minor versions fail', () {
      for (final patch in <void Function(ByteData)>[
        (view) => view.setUint16(8, 2, Endian.little),
        (view) => view.setUint16(8, 0, Endian.little),
        (view) => view.setUint16(10, 1, Endian.little),
      ]) {
        final bad = mutatePayload(
          valid,
          (view, bytes) => patch(view),
          reseal: false,
        );
        _expectInspectAndDecodeError(bad, rig, 'motion.unsupported_version');
      }
    });

    test('invalid header fields fail', () {
      final badHeaderBytes = mutatePayload(
        valid,
        (view, bytes) => view.setUint32(12, 64, Endian.little),
        reseal: false,
      );
      _expectInspectAndDecodeError(
        badHeaderBytes,
        rig,
        'motion.invalid_header',
      );
      final badTableOffset = mutatePayload(
        valid,
        (view, bytes) => view.setUint32(32, 80, Endian.little),
        reseal: false,
      );
      _expectInspectAndDecodeError(
        badTableOffset,
        rig,
        'motion.invalid_header',
      );
      final badSectionCount = mutatePayload(
        valid,
        (view, bytes) => view.setUint32(28, 65, Endian.little),
        reseal: false,
      );
      _expectInspectAndDecodeError(
        badSectionCount,
        rig,
        'motion.invalid_header',
      );
    });

    test('unknown required header flag is rejected', () {
      final badFlags = mutatePayload(
        valid,
        (view, bytes) => view.setUint32(16, 2, Endian.little),
        reseal: false,
      );
      _expectInspectAndDecodeError(
        badFlags,
        rig,
        'motion.unsupported_required_feature',
      );
    });

    test('checksum mismatch detects corrupted data', () {
      final corrupted = mutatePayload(
        valid,
        (view, bytes) => bytes[dataSection.offset] ^= 0x01,
        reseal: false,
      );
      _expectInspectAndDecodeError(corrupted, rig, 'motion.checksum_mismatch');
      final corruptedContentId = mutatePayload(
        valid,
        (view, bytes) => bytes[40] ^= 0x01,
        reseal: false,
      );
      _expectInspectAndDecodeError(
        corruptedContentId,
        rig,
        'motion.checksum_mismatch',
      );
    });
  });

  group('section descriptors and bounds', () {
    test('misaligned section offset fails', () {
      final bad = mutatePayload(
        valid,
        (view, bytes) =>
            view.setUint32(72 + 12, metaSection.offset + 1, Endian.little),
      );
      _expectInspectAndDecodeError(bad, rig, 'motion.invalid_range');
    });

    test('section range past payload fails', () {
      final bad = mutatePayload(
        valid,
        (view, bytes) => view.setUint32(72 + 16, 0xffffffff, Endian.little),
      );
      _expectInspectAndDecodeError(bad, rig, 'motion.invalid_range');
    });

    test('unknown codec and descriptor mismatch fail', () {
      final badCodec = mutatePayload(
        valid,
        (view, bytes) => view.setUint32(72 + 4, 9, Endian.little),
      );
      _expectInspectAndDecodeError(badCodec, rig, 'motion.invalid_descriptor');

      final badCount = mutatePayload(
        valid,
        (view, bytes) => view.setUint32(72 + 32 + 20, 7, Endian.little),
      );
      _expectInspectAndDecodeError(badCount, rig, 'motion.invalid_descriptor');

      final badStride = mutatePayload(
        valid,
        (view, bytes) => view.setUint32(72 + 32 + 24, 47, Endian.little),
      );
      _expectInspectAndDecodeError(badStride, rig, 'motion.invalid_descriptor');

      final badReserved = mutatePayload(
        valid,
        (view, bytes) => view.setUint32(72 + 28, 1, Endian.little),
      );
      _expectInspectAndDecodeError(
        badReserved,
        rig,
        'motion.invalid_descriptor',
      );
    });

    test('unreasonable declared counts and lengths fail as unsafe size', () {
      final hugeLength = mutatePayload(valid, (view, bytes) {
        view.setUint32(20, 0x20000000, Endian.little);
        view.setUint32(24, 0, Endian.little);
      }, reseal: false);
      _expectInspectAndDecodeError(hugeLength, rig, 'motion.unsafe_size');

      final hugeTracks = mutatePayload(
        valid,
        (view, bytes) =>
            view.setUint32(72 + 32 + 20, 0xffffffff, Endian.little),
      );
      _expectInspectAndDecodeError(hugeTracks, rig, 'motion.unsafe_size');

      final hugeKeys = mutatePayload(
        valid,
        (view, bytes) =>
            view.setUint32(tracksSection.offset + 8, 0xffffffff, Endian.little),
      );
      _expectInspectAndDecodeError(hugeKeys, rig, 'motion.unsafe_size');
    });

    test('unreasonable declared sizes fail before unbounded allocation', () {
      final before = ProcessInfo.currentRss;
      for (var i = 0; i < 20; i++) {
        final hugeLength = mutatePayload(valid, (view, bytes) {
          view.setUint32(20, 0xffffffff, Endian.little);
          // Also exercise a nonzero high word (u64 little-endian) without
          // dart2js-incompatible ByteData.setUint64.
          view.setUint32(24, i.isEven ? 0 : 1, Endian.little);
        }, reseal: false);
        _expectError(
          () => MotionClipCodec.decode(hugeLength, skeleton: rig),
          'motion.unsafe_size',
        );
        _expectError(
          () => MotionClipCodec.inspect(hugeLength),
          'motion.unsafe_size',
        );
        final hugeKeys = mutatePayload(
          valid,
          (view, bytes) => view.setUint32(
            tracksSection.offset + 8,
            0xffffffff,
            Endian.little,
          ),
        );
        _expectError(
          () => MotionClipCodec.decode(hugeKeys, skeleton: rig),
          'motion.unsafe_size',
        );
        _expectError(
          () => MotionClipCodec.inspect(hugeKeys),
          'motion.unsafe_size',
        );
      }
      final after = ProcessInfo.currentRss;
      expect(after - before, lessThan(64 * 1024 * 1024));
    });
  });

  group('track and data validation', () {
    test('record reserved fields and codecs are validated', () {
      final badReserved = mutatePayload(
        valid,
        (view, bytes) =>
            view.setUint16(tracksSection.offset + 6, 1, Endian.little),
      );
      _expectInspectAndDecodeError(
        badReserved,
        rig,
        'motion.invalid_descriptor',
      );
      final badCodec = mutatePayload(
        valid,
        (view, bytes) =>
            view.setUint32(tracksSection.offset + 20, 2, Endian.little),
      );
      _expectInspectAndDecodeError(badCodec, rig, 'motion.invalid_descriptor');
      final zeroKeys = mutatePayload(valid, (view, bytes) {
        final record = tracksSection.offset;
        view.setUint32(record + 8, 0, Endian.little);
        view.setUint32(record + 12, 0, Endian.little);
        view.setUint32(record + 28, dataSection.offset, Endian.little);
        view.setUint32(record + 32, 0, Endian.little);
        view.setUint32(record + 36, dataSection.offset, Endian.little);
        view.setUint32(record + 40, 0, Endian.little);
      });
      _expectInspectAndDecodeError(zeroKeys, rig, 'motion.invalid_descriptor');
    });

    test('valueCount and byte length mismatches fail', () {
      final badValues = mutatePayload(
        valid,
        (view, bytes) =>
            view.setUint32(tracksSection.offset + 12, 13, Endian.little),
      );
      _expectInspectAndDecodeError(badValues, rig, 'motion.invalid_descriptor');
      final badLength = mutatePayload(
        valid,
        (view, bytes) =>
            view.setUint32(tracksSection.offset + 32, 41, Endian.little),
      );
      _expectInspectAndDecodeError(badLength, rig, 'motion.invalid_descriptor');
    });

    test('misaligned DATA offset fails', () {
      final view = ByteData.sublistView(valid);
      final valueOffset = view.getUint32(
        tracksSection.offset + 36,
        Endian.little,
      );
      final bad = mutatePayload(
        valid,
        (view, bytes) => view.setUint32(
          tracksSection.offset + 36,
          valueOffset + 1,
          Endian.little,
        ),
      );
      _expectInspectAndDecodeError(bad, rig, 'motion.invalid_range');
    });

    test('non-finite values and times fail', () {
      final view = ByteData.sublistView(valid);
      final valueOffset = view.getUint32(
        tracksSection.offset + 36,
        Endian.little,
      );
      final timeOffset = view.getUint32(
        tracksSection.offset + 28,
        Endian.little,
      );
      final nanValue = mutatePayload(
        valid,
        (view, bytes) =>
            view.setFloat64(valueOffset, double.nan, Endian.little),
      );
      _expectInspectAndDecodeError(nanValue, rig, 'motion.non_finite');
      final infTime = mutatePayload(
        valid,
        (view, bytes) =>
            view.setFloat64(timeOffset, double.infinity, Endian.little),
      );
      _expectInspectAndDecodeError(infTime, rig, 'motion.non_finite');
    });

    test('duplicate, negative and unsorted key times fail', () {
      final view = ByteData.sublistView(valid);
      final timeOffset = view.getUint32(
        tracksSection.offset + 28,
        Endian.little,
      );
      final duplicate = mutatePayload(
        valid,
        (view, bytes) => view.setFloat64(
          timeOffset + 8,
          view.getFloat64(timeOffset, Endian.little),
          Endian.little,
        ),
      );
      _expectInspectAndDecodeError(duplicate, rig, 'motion.invalid_times');
      final negative = mutatePayload(
        valid,
        (view, bytes) => view.setFloat64(timeOffset, -0.5, Endian.little),
      );
      _expectInspectAndDecodeError(negative, rig, 'motion.invalid_times');
      final decreasing = mutatePayload(
        valid,
        (view, bytes) => view.setFloat64(timeOffset + 8, -1, Endian.little),
      );
      _expectInspectAndDecodeError(decreasing, rig, 'motion.invalid_times');
    });

    test('unsorted or duplicate tracks fail', () {
      final bad = mutatePayload(valid, (view, bytes) {
        final first = tracksSection.offset;
        final second = first + 48;
        final temp = Uint8List.fromList(bytes.sublist(first, first + 48));
        bytes.setRange(first, first + 48, bytes.sublist(second, second + 48));
        bytes.setRange(second, second + 48, temp);
      });
      _expectInspectAndDecodeError(bad, rig, 'motion.invalid_track_order');
    });

    test('contact window range and marker null sentinel are validated', () {
      final badContact = mutatePayload(
        valid,
        (view, bytes) =>
            view.setFloat64(contactsSection.offset + 16, 1, Endian.little),
      );
      _expectInspectAndDecodeError(badContact, rig, 'motion.invalid_range');

      final badNull = mutatePayload(
        valid,
        (view, bytes) =>
            view.setUint32(markersSection.offset + 48 + 8, 4, Endian.little),
      );
      _expectInspectAndDecodeError(badNull, rig, 'motion.invalid_descriptor');
    });
  });

  group('metadata, strings and schema extensions', () {
    test('invalid UTF-8 string fails', () {
      final bad = mutatePayload(
        valid,
        (view, bytes) => bytes[stringsSection.offset] = 0xff,
      );
      _expectInspectAndDecodeError(bad, rig, 'motion.invalid_utf8');
    });

    test('marker metadata JSON must be an object', () {
      final view = ByteData.sublistView(valid);
      final metadataOffset = view.getUint32(
        markersSection.offset + 40,
        Endian.little,
      );
      final metadataLength = view.getUint32(
        markersSection.offset + 44,
        Endian.little,
      );
      final bad = mutatePayload(valid, (view, bytes) {
        final replacement = utf8.encode('null');
        bytes[metadataOffset] = replacement[0];
        bytes[metadataOffset + 1] = replacement[1];
        bytes[metadataOffset + 2] = replacement[2];
        bytes[metadataOffset + 3] = replacement[3];
        for (var i = 4; i < metadataLength; i++) {
          bytes[metadataOffset + i] = 0x20;
        }
      });
      _expectInspectAndDecodeError(bad, rig, 'motion.invalid_metadata');
    });

    test('invalid META JSON and unsupported units/root policy fail', () {
      final invalidJson = rebuildPayload(
        valid,
        replacedSections: <int, Uint8List>{
          1: Uint8List.fromList(utf8.encode('{')),
        },
      );
      _expectInspectAndDecodeError(invalidJson, rig, 'motion.invalid_json');

      final wrongUnits = replaceMetaJson(valid, (meta) {
        (meta['units']! as Map).cast<String, Object?>()['time'] = 'minutes';
      });
      _expectInspectAndDecodeError(wrongUnits, rig, 'motion.invalid_metadata');

      final wrongRootPolicy = replaceMetaJson(valid, (meta) {
        meta['rootPolicy'] = 'inPlace';
        (meta['metadata']! as Map).cast<String, Object?>()['rootPolicy'] =
            'inPlace';
      });
      _expectInspectAndDecodeError(
        wrongRootPolicy,
        rig,
        'motion.invalid_root_policy',
      );
    });

    test('required extension fields are rejected; optional ones ignored', () {
      final requiredExtension = replaceMetaJson(valid, (meta) {
        meta['requiredExtensions'] = <Object?>['future-motion-feature'];
      });
      _expectInspectAndDecodeError(
        requiredExtension,
        rig,
        'motion.unsupported_required_extension',
      );

      final optionalMeta = replaceMetaJson(valid, (meta) {
        meta['futureOptionalField'] = <String, Object?>{'x': 1};
        final metadata = (meta['metadata']! as Map).cast<String, Object?>();
        metadata['futureOptionalEntry'] = <Object?>[1, 2, 3];
      });
      final info = MotionClipCodec.inspect(optionalMeta);
      expect(info['id'], 'walk_rich');
      final decoded = MotionClipCodec.decode(optionalMeta, skeleton: rig);
      expect(decoded.id, 'walk_rich');
      expect(decoded.metadata['futureOptionalEntry'], <Object?>[1, 2, 3]);
    });

    test('optional unknown sections are skipped; required ones rejected', () {
      final optionalSection = rebuildPayload(
        valid,
        extraSections: <ExtraSection>[
          ExtraSection(
            id: 0x80000009,
            codec: 7,
            bytes: Uint8List.fromList(<int>[1, 2, 3, 4, 5]),
            count: 5,
            stride: 1,
          ),
        ],
      );
      final info = MotionClipCodec.inspect(optionalSection);
      final counts = info['counts']! as Map<String, Object?>;
      expect(counts['sections'], 9);
      final sections = (info['sections']! as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(sections.last['name'], 'optional:0x80000009');
      expect(sections.last['known'], isFalse);
      final decoded = MotionClipCodec.decode(optionalSection, skeleton: rig);
      expect(decoded.id, 'walk_rich');
      // Re-encoding drops the optional extension and restores canonical bytes.
      expect(MotionClipCodec.encode(decoded), orderedEquals(valid));

      final requiredSection = rebuildPayload(
        valid,
        extraSections: <ExtraSection>[
          ExtraSection(
            id: 99,
            codec: 1,
            bytes: Uint8List.fromList(<int>[0]),
            count: 1,
            stride: 0,
          ),
        ],
      );
      _expectInspectAndDecodeError(
        requiredSection,
        rig,
        'motion.unsupported_required_feature',
      );
    });
  });

  group('skeleton-dependent validation', () {
    test('wrong skeleton fingerprint and out-of-range joints fail decode', () {
      final other = buildOtherSerializationSkeleton();
      _expectError(
        () => MotionClipCodec.decode(valid, skeleton: other),
        'motion.fingerprint_mismatch',
      );
      // Inspect does not require a skeleton and still succeeds.
      expect(MotionClipCodec.inspect(valid)['id'], 'walk_rich');

      final badJoint = mutatePayload(
        valid,
        (view, bytes) =>
            view.setUint32(tracksSection.offset + 4 * 48, 99, Endian.little),
      );
      // Inspection validates structure/data but not skeleton indices.
      expect(MotionClipCodec.inspect(badJoint)['id'], 'walk_rich');
      _expectError(
        () => MotionClipCodec.decode(badJoint, skeleton: rig),
        'motion.invalid_joint_index',
      );
    });
  });
}
