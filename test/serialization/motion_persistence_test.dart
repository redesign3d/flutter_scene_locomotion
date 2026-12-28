import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_clip_codec.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_hash.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_manifest.dart';

import 'motion_fixtures.dart';

void main() {
  group('incremental rebuild and asset separation', () {
    test(
      'adding one clip leaves unrelated payloads and character asset intact',
      () {
        final rig = buildSerializationSkeleton();
        final clipA = buildSimpleIdleClip(skeleton: rig);
        final clipB = buildRichWalkClip(skeleton: rig);

        final tempDir = Directory.systemTemp.createTempSync('sl006_add_clip_');
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final characterFile = File('${tempDir.path}/character.glb');
        final syntheticCharacter = Uint8List.fromList(
          utf8.encode('synthetic character mesh/material/texture placeholder'),
        );
        characterFile.writeAsBytesSync(syntheticCharacter, flush: true);
        final characterHashBefore = motionSha256Hex(syntheticCharacter);

        final payloadA = MotionClipCodec.encode(clipA);
        final infoA = MotionClipCodec.inspect(payloadA);
        final payloadB = MotionClipCodec.encode(clipB);
        final infoB = MotionClipCodec.inspect(payloadB);
        final entryA = MotionClipEntry(
          id: clipA.id,
          path: 'clips/${clipA.id}.motion',
          contentId: infoA['contentId']! as String,
          byteLength: payloadA.length,
          duration: clipA.duration,
          metadata: const <String, Object?>{'role': 'baseline'},
        );
        final entryB = MotionClipEntry(
          id: clipB.id,
          path: 'clips/${clipB.id}.motion',
          contentId: infoB['contentId']! as String,
          byteLength: payloadB.length,
          duration: clipB.duration,
          metadata: const <String, Object?>{'role': 'added'},
        );

        final manifestBefore = MotionManifest(
          skeletonFingerprint: rig.fingerprint,
          clips: <MotionClipEntry>[entryA],
          metadata: const <String, Object?>{'library': 'sl-006'},
        );
        final manifestBeforeText = manifestBefore.toJsonString();
        final clipsDir = Directory('${tempDir.path}/clips')..createSync();
        final clipAFile = File('${clipsDir.path}/${clipA.id}.motion')
          ..writeAsBytesSync(payloadA, flush: true);
        final manifestFile = File('${tempDir.path}/motion_manifest.json')
          ..writeAsStringSync(manifestBeforeText, flush: true);

        // Adding clip B: existing payload bytes, manifest entry A, character
        // asset and unrelated file metadata stay identical.
        final payloadAAgain = MotionClipCodec.encode(clipA);
        expect(payloadAAgain, orderedEquals(payloadA));
        final manifestAfter = MotionManifest(
          skeletonFingerprint: rig.fingerprint,
          clips: <MotionClipEntry>[entryA, entryB],
          metadata: const <String, Object?>{'library': 'sl-006'},
        );
        final manifestAfterText = manifestAfter.toJsonString();
        final decodedAfter = MotionManifest.fromJsonString(manifestAfterText);
        expect(decodedAfter.clips, hasLength(2));
        expect(decodedAfter.clips.first.id, clipA.id);
        expect(decodedAfter.toJson()['clips']! as List<Object?>, hasLength(2));
        expect(
          (decodedAfter.toJson()['clips']! as List<Object?>).first,
          entryA.toJson(),
        );
        expect(decodedAfter.skeletonFingerprint, rig.fingerprint);
        expect(decodedAfter.metadata, manifestBefore.metadata);
        expect(
          File('${clipsDir.path}/${clipB.id}.motion').existsSync(),
          isFalse,
        );
        File(
          '${clipsDir.path}/${clipB.id}.motion',
        ).writeAsBytesSync(payloadB, flush: true);
        manifestFile.writeAsStringSync(manifestAfterText, flush: true);

        expect(clipAFile.readAsBytesSync(), orderedEquals(payloadA));
        expect(
          characterFile.readAsBytesSync(),
          orderedEquals(syntheticCharacter),
        );
        expect(
          motionSha256Hex(characterFile.readAsBytesSync()),
          characterHashBefore,
        );
        expect(
          motionSha256Hex(clipAFile.readAsBytesSync()),
          motionSha256Hex(payloadA),
        );
        // Only the manifest text and the new clip file changed.
        final beforeLines = manifestBeforeText.split('"clips":[');
        final afterLines = manifestAfterText.split('"clips":[');
        expect(beforeLines.first, afterLines.first);
        expect(
          manifestAfterText,
          startsWith(
            '{"clips":[{"byteLength":${entryA.byteLength},"contentId":'
            '"${entryA.contentId}","duration":${clipA.duration},'
            '"id":"idle_simple","metadata":{"role":"baseline"},'
            '"path":"clips/idle_simple.motion"},',
          ),
        );
      },
    );

    test('rebuilding an unchanged clip yields identical bytes', () {
      final rig = buildSerializationSkeleton();
      final clip = buildRichWalkClip(skeleton: rig);
      final first = MotionClipCodec.encode(clip);
      final second = MotionClipCodec.encode(clip);
      final decoded = MotionClipCodec.decode(first, skeleton: rig);
      final rebuilt = MotionClipCodec.encode(decoded);
      expect(second, orderedEquals(first));
      expect(rebuilt, orderedEquals(first));
      final info = MotionClipCodec.inspect(rebuilt);
      expect(info['contentId'], MotionClipCodec.inspect(first)['contentId']);
    });

    test('payloads contain no platform paths or run timestamps', () {
      final rig = buildSerializationSkeleton();
      final clip = buildSimpleIdleClip(skeleton: rig);
      final first = MotionClipCodec.encode(clip);
      final info = MotionClipCodec.inspect(first);
      final meta = info['metadata']! as Map<String, Object?>;
      expect(meta, isEmpty);
      final metaText = utf8.decode(sectionBytesForTest(first, 1));
      expect(metaText.contains(Directory.current.path), isFalse);
      expect(metaText.contains('/Users/'), isFalse);
      expect(metaText.contains('\\\\'), isFalse);
      for (final forbidden in <String>[
        'createdAt',
        'generatedAt',
        'timestamp',
        'runTimestamp',
      ]) {
        expect(metaText.contains(forbidden), isFalse);
      }
    });
  });

  group('lazy manifest inspection', () {
    test('reading a manifest alone loads zero pose tracks and no payloads', () {
      final rig = buildSerializationSkeleton();
      final tempDir = Directory.systemTemp.createTempSync('sl006_manifest_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final realClip = buildSimpleIdleClip(skeleton: rig);
      final realBytes = MotionClipCodec.encode(realClip);
      final realInfo = MotionClipCodec.inspect(realBytes);
      final entries = <MotionClipEntry>[
        MotionClipEntry(
          id: realClip.id,
          path: 'clips/${realClip.id}.motion',
          contentId: realInfo['contentId']! as String,
          byteLength: realBytes.length,
          duration: realClip.duration,
        ),
        for (var i = 0; i < 99; i++)
          MotionClipEntry(
            id: 'missing_$i',
            path: 'clips/missing_$i.motion',
            contentId: 'missing-content-$i',
            byteLength: 1000 + i,
            duration: 1 + i / 10,
          ),
        const MotionClipEntry(
          id: 'corrupt_payload',
          path: 'clips/corrupt.motion',
          contentId: 'corrupt-content',
          byteLength: 32,
          duration: 1,
        ),
      ];
      // Deliberately write a corrupt payload file: decoding it would fail.
      final clipsDir = Directory('${tempDir.path}/clips')..createSync();
      File(
        '${clipsDir.path}/corrupt.motion',
      ).writeAsBytesSync(Uint8List.fromList(List<int>.filled(32, 0xab)));
      final manifest = MotionManifest(
        skeletonFingerprint: rig.fingerprint,
        clips: entries,
        metadata: const <String, Object?>{'lazy': true},
      );
      final manifestText = manifest.toJsonString();
      File(
        '${tempDir.path}/motion_manifest.json',
      ).writeAsStringSync(manifestText, flush: true);

      // Observable lazy proof: the missing paths do not exist and the one
      // present payload is corrupt, yet manifest parsing succeeds. Any payload
      // read or decode during manifest parsing would throw FileSystemException,
      // bad magic, or checksum failure before reaching these assertions.
      for (var i = 0; i < 99; i++) {
        expect(
          File('${clipsDir.path}/missing_$i.motion').existsSync(),
          isFalse,
          reason: 'missing_$i.motion must remain absent',
        );
      }
      final corruptFile = File('${clipsDir.path}/corrupt.motion');
      expect(corruptFile.existsSync(), isTrue);
      final corruptBytes = corruptFile.readAsBytesSync();
      expect(
        (ByteData.sublistView(corruptBytes).getUint32(0, Endian.little)),
        isNot(0x4e4f4d53),
      );
      expect(
        () => MotionClipCodec.inspect(corruptBytes),
        throwsA(
          isA<SceneLocomotionException>().having(
            (error) => error.diagnostics.first.code,
            'code',
            'motion.truncated',
          ),
        ),
      );
      expect(
        () => MotionClipCodec.decode(corruptBytes, skeleton: rig),
        throwsA(
          isA<SceneLocomotionException>().having(
            (error) => error.diagnostics.first.code,
            'code',
            'motion.truncated',
          ),
        ),
      );

      final decoded = MotionManifest.fromJsonString(
        File('${tempDir.path}/motion_manifest.json').readAsStringSync(),
      );
      expect(decoded.clips, hasLength(101));
      expect(decoded.clips.first.id, 'idle_simple');
      expect(decoded.clips.last.id, 'corrupt_payload');
      // No payload files were created or removed by parsing the manifest.
      expect(
        clipsDir.listSync().map((entity) => entity.uri.pathSegments.last),
        <String>['corrupt.motion'],
      );
      expect(decoded.toJsonString(), manifestText);
    });
  });
}

Uint8List sectionBytesForTest(Uint8List bytes, int sectionId) {
  final view = ByteData.sublistView(bytes);
  final tableOffset = view.getUint32(32, Endian.little);
  final count = view.getUint32(28, Endian.little);
  for (var i = 0; i < count; i++) {
    final base = tableOffset + i * 32;
    if (view.getUint32(base, Endian.little) == sectionId) {
      final offset = view.getUint32(base + 12, Endian.little);
      final length = view.getUint32(base + 16, Endian.little);
      return Uint8List.sublistView(bytes, offset, offset + length);
    }
  }
  throw StateError('Missing section $sectionId');
}
