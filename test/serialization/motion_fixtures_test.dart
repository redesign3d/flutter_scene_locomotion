import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_clip_codec.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_hash.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_manifest.dart';

import 'motion_fixtures.dart';

Map<String, Object?> _readJson(String path) =>
    (jsonDecode(File(path).readAsStringSync()) as Map<Object?, Object?>)
        .cast<String, Object?>();

MotionClip _buildFixtureClip(String id, dynamic rig) => switch (id) {
  'walk_rich' => buildRichWalkClip(skeleton: rig),
  'idle_simple' => buildSimpleIdleClip(skeleton: rig),
  'stance_hold' => buildZeroDurationClip(skeleton: rig),
  _ => throw StateError('Unknown fixture clip $id'),
};

bool _containsForbiddenAssetKey(Object? value) {
  if (value is Map) {
    for (final entry in value.entries) {
      final key = entry.key.toString().toLowerCase();
      if (key.contains('mesh') ||
          key.contains('material') ||
          key.contains('texture')) {
        return true;
      }
      if (_containsForbiddenAssetKey(entry.value)) return true;
    }
  } else if (value is List) {
    for (final item in value) {
      if (_containsForbiddenAssetKey(item)) return true;
    }
  }
  return false;
}

void main() {
  final fixturesDir = 'test/serialization/fixtures';
  final recorded = _readJson('$fixturesDir/fixtures.json');
  final rig = buildSerializationSkeleton();

  group('stable fixtures', () {
    test('skeleton fingerprint matches recorded fixture metadata', () {
      expect(recorded['skeletonFingerprint'], rig.fingerprint);
    });

    test('manifest bytes and hash are stable and canonical', () {
      final manifestPath = '$fixturesDir/motion_manifest.json';
      final manifestBytes = File(manifestPath).readAsBytesSync();
      final manifestText = utf8.decode(manifestBytes);
      final manifestRecord = (recorded['manifest']! as Map)
          .cast<String, Object?>();
      expect(manifestBytes.length, manifestRecord['byteLength']);
      expect(motionSha256Hex(manifestBytes), manifestRecord['sha256']);
      final manifest = MotionManifest.fromJsonString(manifestText);
      expect(manifest.schemaVersion, 1);
      expect(manifest.skeletonFingerprint, rig.fingerprint);
      expect(manifest.toJsonString(), manifestText);
      expect(manifest.clips.map((entry) => entry.id).toList(), <String>[
        'walk_rich',
        'idle_simple',
        'stance_hold',
      ]);
      expect(_containsForbiddenAssetKey(manifest.toJson()), isFalse);
    });

    test('clip fixture hashes, content IDs, sizes and rebuild are stable', () {
      final fixtureClips = (recorded['clips']! as List<Object?>)
          .cast<Map<String, Object?>>();
      final manifest = MotionManifest.fromJsonString(
        File('$fixturesDir/motion_manifest.json').readAsStringSync(),
      );
      expect(fixtureClips, hasLength(manifest.clips.length));
      for (var i = 0; i < fixtureClips.length; i++) {
        final fixture = fixtureClips[i];
        final id = fixture['id']! as String;
        final path = '$fixturesDir/${fixture['path']}';
        final bytes = File(path).readAsBytesSync();
        expect(bytes.length, fixture['byteLength'], reason: '$id byteLength');
        expect(
          motionSha256Hex(bytes),
          fixture['sha256'],
          reason: '$id file sha256',
        );
        final info = MotionClipCodec.inspect(bytes);
        expect(
          info['contentId'],
          fixture['contentId'],
          reason: '$id contentId',
        );
        expect(
          info['contentId'],
          motionSha256HexWithZeroedRange(bytes, 40, 32),
          reason: '$id embedded digest',
        );
        expect(info['byteLength'], fixture['byteLength']);
        expect(info['duration'], fixture['duration']);
        expect(info['skeletonFingerprint'], rig.fingerprint);
        expect(info['id'], id);
        expect(_containsForbiddenAssetKey(info), isFalse);

        final decoded = MotionClipCodec.decode(bytes, skeleton: rig);
        expect(decoded.id, id);
        expect(MotionClipCodec.encode(decoded), orderedEquals(bytes));
        final inMemory = MotionClipCodec.encode(_buildFixtureClip(id, rig));
        expect(inMemory, orderedEquals(bytes));

        final manifestEntry = manifest.clips[i];
        expect(manifestEntry.id, id);
        expect(manifestEntry.path, fixture['path']);
        expect(manifestEntry.contentId, fixture['contentId']);
        expect(manifestEntry.byteLength, fixture['byteLength']);
        expect(manifestEntry.duration, fixture['duration']);
      }
    });

    test('recorded size breakdown matches actual section layout', () {
      final fixtureClips = (recorded['clips']! as List<Object?>)
          .cast<Map<String, Object?>>();
      for (final fixture in fixtureClips) {
        final id = fixture['id']! as String;
        final bytes = File('$fixturesDir/${fixture['path']}').readAsBytesSync();
        final breakdown = (fixture['sectionBreakdown']! as Map)
            .cast<String, Object?>();
        expect(breakdown['headerBytes'], 72, reason: '$id header');
        expect(breakdown['sectionTableBytes'], 256, reason: '$id table');
        final info = MotionClipCodec.inspect(bytes);
        final sections = (info['sections']! as List<Object?>)
            .cast<Map<String, Object?>>();
        final recordedSections = (breakdown['sections']! as Map)
            .cast<String, Object?>();
        expect(recordedSections.keys.toList(), <String>[
          'META',
          'TRACKS',
          'CURVES',
          'MARKERS',
          'CONTACTS',
          'ROOT',
          'STRINGS',
          'DATA',
        ]);
        var sectionBytes = 0;
        var paddedBytes = 0;
        for (final section in sections) {
          final name = section['name']! as String;
          final expected = (recordedSections[name]! as Map)
              .cast<String, Object?>();
          final length = section['length']! as int;
          final padded = (length + 7) & ~7;
          sectionBytes += length;
          paddedBytes += padded;
          expect(expected['id'], section['id'], reason: '$id $name id');
          expect(
            expected['offset'],
            section['offset'],
            reason: '$id $name offset',
          );
          expect(expected['length'], length, reason: '$id $name length');
          expect(expected['paddedLength'], padded, reason: '$id $name padded');
          expect(
            expected['count'],
            section['count'],
            reason: '$id $name count',
          );
        }
        expect(
          breakdown['sectionBytes'],
          sectionBytes,
          reason: '$id section bytes',
        );
        expect(
          breakdown['paddedSectionBytes'],
          paddedBytes,
          reason: '$id padded bytes',
        );
        expect(
          breakdown['paddingBytes'],
          paddedBytes - sectionBytes,
          reason: '$id padding bytes',
        );
        expect(breakdown['totalBytes'], bytes.length, reason: '$id total');
        expect(72 + 256 + paddedBytes, bytes.length, reason: '$id sum');
      }
    });
  });
}
