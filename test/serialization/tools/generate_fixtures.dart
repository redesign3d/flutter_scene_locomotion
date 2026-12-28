import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/src/serialization/motion_clip_codec.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_hash.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_manifest.dart';

import '../motion_fixtures.dart';

/// Regenerates the deterministic SL-006 fixture bytes and their hashes.
///
/// Run from anywhere with:
/// `fvm dart run test/serialization/tools/generate_fixtures.dart`
void main() {
  final fixturesDir = Directory.fromUri(
    Platform.script.resolve('../fixtures/'),
  );
  final clipsDir = Directory('${fixturesDir.path}/clips');
  clipsDir.createSync(recursive: true);

  final skeleton = buildSerializationSkeleton();
  final clips = <dynamic>[
    buildRichWalkClip(skeleton: skeleton),
    buildSimpleIdleClip(skeleton: skeleton),
    buildZeroDurationClip(skeleton: skeleton),
  ];

  final entries = <MotionClipEntry>[];
  final fixtureClips = <Map<String, Object?>>[];
  for (final clip in clips) {
    final bytes = MotionClipCodec.encode(clip);
    final info = MotionClipCodec.inspect(bytes);
    final relativePath = 'clips/${clip.id}.motion';
    final outFile = File('${fixturesDir.path}/$relativePath');
    outFile.writeAsBytesSync(bytes, flush: true);
    entries.add(
      MotionClipEntry(
        id: clip.id,
        path: relativePath,
        contentId: info['contentId']! as String,
        byteLength: bytes.length,
        duration: clip.duration,
        metadata: clip.id == 'walk_rich'
            ? const <String, Object?>{'fixture': true}
            : const <String, Object?>{},
      ),
    );
    fixtureClips.add(<String, Object?>{
      'id': clip.id,
      'path': relativePath,
      'sha256': motionSha256Hex(bytes),
      'contentId': info['contentId'],
      'byteLength': bytes.length,
      'duration': clip.duration,
      'sectionBreakdown': _sizeBreakdown(bytes, info),
    });
  }

  final manifest = MotionManifest(
    skeletonFingerprint: skeleton.fingerprint,
    clips: entries,
    metadata: const <String, Object?>{
      'description': 'SL-006 deterministic serialization fixtures',
      'generator': 'test/serialization/tools/generate_fixtures.dart',
    },
  );
  final manifestText = manifest.toJsonString();
  File(
    '${fixturesDir.path}/motion_manifest.json',
  ).writeAsStringSync(manifestText, flush: true);

  final fixtures = <String, Object?>{
    'generator': 'test/serialization/tools/generate_fixtures.dart',
    'skeletonFingerprint': skeleton.fingerprint,
    'manifest': <String, Object?>{
      'path': 'motion_manifest.json',
      'sha256': motionSha256Hex(utf8.encode(manifestText)),
      'byteLength': utf8.encode(manifestText).length,
    },
    'clips': fixtureClips,
  };
  final fixturesText = const JsonEncoder.withIndent('  ').convert(fixtures);
  File(
    '${fixturesDir.path}/fixtures.json',
  ).writeAsStringSync('$fixturesText\n', flush: true);

  stdout.writeln('Skeleton fingerprint: ${skeleton.fingerprint}');
  for (final clip in fixtureClips) {
    stdout.writeln(
      '${clip['id']}: ${clip['byteLength']} bytes, '
      'sha256=${clip['sha256']}, contentId=${clip['contentId']}',
    );
  }
  stdout.writeln(
    'manifest: ${utf8.encode(manifestText).length} bytes, '
    'sha256=${motionSha256Hex(utf8.encode(manifestText))}',
  );
}

Map<String, Object?> _sizeBreakdown(
  Uint8List bytes,
  Map<String, Object?> info,
) {
  final sections = (info['sections']! as List<Object?>)
      .cast<Map<String, Object?>>();
  var sectionBytes = 0;
  var paddedBytes = 0;
  final sectionMap = <String, Object?>{};
  for (final section in sections) {
    final length = section['length']! as int;
    final padded = (length + 7) & ~7;
    sectionBytes += length;
    paddedBytes += padded;
    sectionMap[section['name']! as String] = <String, Object?>{
      'id': section['id'],
      'offset': section['offset'],
      'length': length,
      'paddedLength': padded,
      'count': section['count'],
    };
  }
  const headerBytes = 72;
  const sectionTableBytes = 8 * 32;
  return <String, Object?>{
    'headerBytes': headerBytes,
    'sectionTableBytes': sectionTableBytes,
    'sectionBytes': sectionBytes,
    'paddedSectionBytes': paddedBytes,
    'paddingBytes': paddedBytes - sectionBytes,
    'totalBytes': bytes.length,
    'sections': sectionMap,
  };
}
