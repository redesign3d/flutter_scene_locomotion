import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_manifest.dart';

SceneLocomotionException _expectFormatError(
  void Function() body,
  String expectedCode,
) {
  try {
    body();
  } on SceneLocomotionException catch (error) {
    expect(
      error.diagnostics,
      isNotEmpty,
      reason: 'format error must carry structured diagnostics',
    );
    expect(error.diagnostics.first.stage, 'serialization');
    expect(error.diagnostics.first.code, expectedCode);
    return error;
  }
  fail('Expected SceneLocomotionException with code $expectedCode');
}

MotionClipEntry _entry(
  String id, {
  String? path,
  String contentId = '0123456789abcdef',
  int byteLength = 123,
  double duration = 1.5,
  Map<String, Object?> metadata = const <String, Object?>{},
}) => MotionClipEntry(
  id: id,
  path: path ?? 'clips/$id.motion',
  contentId: contentId,
  byteLength: byteLength,
  duration: duration,
  metadata: metadata,
);

void main() {
  group('MotionManifest', () {
    test('round-trips v1 fields, order and metadata deterministically', () {
      final manifest = MotionManifest(
        skeletonFingerprint: 'skel-abc',
        clips: <MotionClipEntry>[
          _entry(
            'walk',
            metadata: <String, Object?>{
              'tags': <Object?>['locomotion', 'loop'],
              'source': <String, Object?>{'kind': 'authored', 'revision': 2},
            },
          ),
          _entry('idle', duration: 0, contentId: 'sha256-like-id'),
        ],
        metadata: <String, Object?>{
          'title': 'Demo library',
          'nested': <String, Object?>{'b': 1, 'a': 2},
        },
      );
      final text = manifest.toJsonString();
      final decoded = MotionManifest.fromJsonString(text);
      expect(decoded.schemaVersion, MotionManifest.currentSchemaVersion);
      expect(decoded.skeletonFingerprint, 'skel-abc');
      expect(decoded.metadata, manifest.metadata);
      expect(decoded.clips.map((c) => c.id).toList(), <String>['walk', 'idle']);
      expect(decoded.clips[1].duration, 0);
      expect(decoded.clips[0].metadata, manifest.clips[0].metadata);
      expect(
        decoded.clips[0].metadata['tags'],
        manifest.clips[0].metadata['tags'],
      );
      expect(decoded.toJsonString(), text);

      // Same content constructed with differently ordered metadata maps yields
      // byte-identical canonical JSON.
      final reordered = MotionManifest(
        skeletonFingerprint: 'skel-abc',
        clips: <MotionClipEntry>[
          _entry(
            'walk',
            metadata: <String, Object?>{
              'source': <String, Object?>{'revision': 2, 'kind': 'authored'},
              'tags': <Object?>['locomotion', 'loop'],
            },
          ),
          _entry('idle', duration: 0, contentId: 'sha256-like-id'),
        ],
        metadata: <String, Object?>{
          'nested': <String, Object?>{'a': 2, 'b': 1},
          'title': 'Demo library',
        },
      );
      expect(reordered.toJsonString(), text);
      expect(
        text,
        '{"clips":[{"byteLength":123,"contentId":"0123456789abcdef",'
        '"duration":1.5,"id":"walk","metadata":{"source":{"kind":"authored",'
        '"revision":2},"tags":["locomotion","loop"]},'
        '"path":"clips/walk.motion"},{"byteLength":123,'
        '"contentId":"sha256-like-id","duration":0.0,"id":"idle",'
        '"metadata":{},"path":"clips/idle.motion"}],'
        '"metadata":{"nested":{"a":2,"b":1},"title":"Demo library"},'
        '"schemaVersion":1,"skeletonFingerprint":"skel-abc"}',
      );
    });

    test('entry toJson/fromJson round-trips optional metadata', () {
      final entry = _entry(
        'run',
        metadata: <String, Object?>{
          'aliases': <Object?>['sprint', 'fast'],
        },
      );
      final json = entry.toJson();
      expect(json, <String, Object?>{
        'id': 'run',
        'path': 'clips/run.motion',
        'contentId': '0123456789abcdef',
        'byteLength': 123,
        'duration': 1.5,
        'metadata': <String, Object?>{
          'aliases': <Object?>['sprint', 'fast'],
        },
      });
      final decoded = MotionClipEntry.fromJson(json);
      expect(decoded.id, 'run');
      expect(decoded.metadata, entry.metadata);
    });

    test('migrates schemaVersion 0 legacy layout to canonical v1', () {
      const legacy = '''
      {
        "version": 0,
        "rig": {"fingerprint": "skel-legacy", "name": "optional"},
        "tracks": [
          {
            "id": "walk",
            "file": "clips/walk.motion",
            "hash": "sha256:aabbcc",
            "size": 900,
            "length": 2.0,
            "meta": {"tags": ["old"]},
            "optionalOldField": 7
          }
        ],
        "meta": {"generator": "pre-freeze"},
        "requiredExtensions": []
      }
      ''';
      final manifest = MotionManifest.fromJsonString(legacy);
      expect(manifest.schemaVersion, 1);
      expect(manifest.skeletonFingerprint, 'skel-legacy');
      expect(manifest.clips, hasLength(1));
      final clip = manifest.clips.single;
      expect(clip.id, 'walk');
      expect(clip.path, 'clips/walk.motion');
      expect(clip.contentId, 'aabbcc');
      expect(clip.byteLength, 900);
      expect(clip.duration, 2.0);
      expect(clip.metadata, <String, Object?>{
        'tags': <Object?>['old'],
      });
      expect(manifest.metadata, <String, Object?>{'generator': 'pre-freeze'});

      final migratedJson = manifest.toJson();
      expect(migratedJson['schemaVersion'], 1);
      expect(migratedJson.containsKey('version'), isFalse);
      expect(migratedJson.containsKey('rig'), isFalse);
      expect(migratedJson.containsKey('tracks'), isFalse);
      final reparsed = MotionManifest.fromJsonString(manifest.toJsonString());
      expect(reparsed.toJsonString(), manifest.toJsonString());
    });

    test('rejects malformed legacy v0 fields', () {
      _expectFormatError(
        () => MotionManifest.fromJson(<String, Object?>{
          'version': 0,
          'rig': <String, Object?>{'fingerprint': 'skel'},
          'tracks': <Object?>[
            <String, Object?>{
              'id': 'walk',
              'file': 'clips/walk.motion',
              'hash': 'sha256:aa',
              'size': 10,
              // missing length
            },
          ],
        }),
        'motion.manifest_invalid_field',
      );
      _expectFormatError(
        () => MotionManifest.fromJson(<String, Object?>{
          'version': 0,
          'rig': <String, Object?>{},
          'tracks': <Object?>[],
        }),
        'motion.manifest_invalid_field',
      );
    });

    test('ignores optional unknown fields and rejects required ones', () {
      final base = <String, Object?>{
        'schemaVersion': 1,
        'skeletonFingerprint': 'skel',
        'clips': <Object?>[
          <String, Object?>{
            'id': 'walk',
            'path': 'clips/walk.motion',
            'contentId': 'id1',
            'byteLength': 100,
            'duration': 1,
            'futureOptionalEntryField': <String, Object?>{'x': true},
          },
        ],
        'futureOptionalTopLevel': <String, Object?>{'version': 99},
        'requiredExtensions': <Object?>[],
      };
      final manifest = MotionManifest.fromJson(base);
      expect(manifest.clips.single.id, 'walk');
      expect(manifest.toJson().containsKey('futureOptionalTopLevel'), isFalse);

      _expectFormatError(
        () => MotionManifest.fromJson(<String, Object?>{
          ...base,
          'requiredExtensions': <Object?>['future-required-feature'],
        }),
        'motion.unsupported_required_extension',
      );
      _expectFormatError(
        () => MotionManifest.fromJson(<String, Object?>{
          ...base,
          'clips': <Object?>[
            <String, Object?>{
              'id': 'walk',
              'path': 'clips/walk.motion',
              'contentId': 'id1',
              'byteLength': 100,
              'duration': 1,
              'requiredExtensions': <Object?>['entry-feature'],
            },
          ],
        }),
        'motion.unsupported_required_extension',
      );
    });

    test('rejects unsupported schema versions and missing version', () {
      _expectFormatError(
        () => MotionManifest.fromJson(<String, Object?>{
          'schemaVersion': 2,
          'skeletonFingerprint': 'skel',
          'clips': <Object?>[],
        }),
        'motion.unsupported_version',
      );
      _expectFormatError(
        () => MotionManifest.fromJson(<String, Object?>{
          'schemaVersion': -1,
          'skeletonFingerprint': 'skel',
          'clips': <Object?>[],
        }),
        'motion.unsupported_version',
      );
      _expectFormatError(
        () => MotionManifest.fromJson(<String, Object?>{
          'schemaVersion': '1',
          'skeletonFingerprint': 'skel',
          'clips': <Object?>[],
        }),
        'motion.unsupported_version',
      );
      _expectFormatError(
        () => MotionManifest.fromJson(<String, Object?>{
          'skeletonFingerprint': 'skel',
          'clips': <Object?>[],
        }),
        'motion.manifest_invalid_field',
      );
    });

    test('rejects invalid paths, duplicates and bad field values', () {
      Map<String, Object?> manifestWithEntry(Map<String, Object?> entry) =>
          <String, Object?>{
            'schemaVersion': 1,
            'skeletonFingerprint': 'skel',
            'clips': <Object?>[entry],
          };
      final validEntry = <String, Object?>{
        'id': 'walk',
        'path': 'clips/walk.motion',
        'contentId': 'id1',
        'byteLength': 100,
        'duration': 1,
      };
      for (final badPath in <String>[
        '/abs/walk.motion',
        '../walk.motion',
        'clips/../walk.motion',
        'clips\\walk.motion',
        'C:/clips/walk.motion',
        'clips//walk.motion',
        'clips/walk.motion/',
      ]) {
        _expectFormatError(
          () => MotionManifest.fromJson(
            manifestWithEntry(<String, Object?>{
              ...validEntry,
              'path': badPath,
            }),
          ),
          'motion.invalid_path',
        );
      }
      _expectFormatError(
        () => MotionManifest.fromJson(
          manifestWithEntry(<String, Object?>{...validEntry, 'path': ''}),
        ),
        'motion.manifest_invalid_field',
      );
      _expectFormatError(
        () => MotionManifest.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'skeletonFingerprint': 'skel',
          'clips': <Object?>[validEntry, validEntry],
        }),
        'motion.duplicate_clip_id',
      );
      _expectFormatError(
        () => MotionManifest.fromJson(
          manifestWithEntry(<String, Object?>{...validEntry, 'byteLength': 0}),
        ),
        'motion.manifest_invalid_field',
      );
      _expectFormatError(
        () => MotionManifest.fromJson(
          manifestWithEntry(<String, Object?>{
            ...validEntry,
            'byteLength': 1024 * 1024 * 1024,
          }),
        ),
        'motion.unsafe_size',
      );
      _expectFormatError(
        () => MotionManifest.fromJson(
          manifestWithEntry(<String, Object?>{
            ...validEntry,
            'duration': double.nan,
          }),
        ),
        'motion.non_finite',
      );
      _expectFormatError(
        () => MotionManifest.fromJson(
          manifestWithEntry(<String, Object?>{...validEntry, 'duration': -1}),
        ),
        'motion.non_finite',
      );
      _expectFormatError(
        () => MotionManifest.fromJson(
          manifestWithEntry(<String, Object?>{...validEntry, 'id': ''}),
        ),
        'motion.manifest_invalid_field',
      );
      _expectFormatError(
        () => MotionManifest.fromJson(
          manifestWithEntry(<String, Object?>{...validEntry, 'contentId': ''}),
        ),
        'motion.manifest_invalid_field',
      );
      _expectFormatError(
        () => MotionManifest.fromJson(
          manifestWithEntry(<String, Object?>{
            ...validEntry,
            'metadata': <String, Object?>{'bad': double.infinity},
          }),
        ),
        'motion.non_finite',
      );
      _expectFormatError(
        () => MotionManifest.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'skeletonFingerprint': '',
          'clips': <Object?>[],
        }),
        'motion.manifest_invalid_field',
      );
      _expectFormatError(
        () => MotionManifest.fromJson(<String, Object?>{
          'schemaVersion': 1,
          'skeletonFingerprint': 'skel',
          'clips': 'not-a-list',
        }),
        'motion.manifest_invalid_field',
      );
    });

    test('rejects invalid JSON and non-object roots', () {
      _expectFormatError(
        () => MotionManifest.fromJsonString('{not json'),
        'motion.manifest_invalid_json',
      );
      _expectFormatError(
        () => MotionManifest.fromJsonString('[]'),
        'motion.manifest_invalid_field',
      );
      _expectFormatError(
        () => MotionManifest.fromJsonString('"text"'),
        'motion.manifest_invalid_field',
      );
    });

    test('toJson validates constructed manifests before emitting', () {
      final duplicate = MotionManifest(
        skeletonFingerprint: 'skel',
        clips: <MotionClipEntry>[_entry('walk'), _entry('walk')],
      );
      _expectFormatError(
        () => duplicate.toJsonString(),
        'motion.duplicate_clip_id',
      );
      final badPath = MotionManifest(
        skeletonFingerprint: 'skel',
        clips: <MotionClipEntry>[_entry('walk', path: '/absolute.motion')],
      );
      _expectFormatError(() => badPath.toJson(), 'motion.invalid_path');
      final badVersion = MotionManifest(
        skeletonFingerprint: 'skel',
        clips: const <MotionClipEntry>[],
        schemaVersion: 9,
      );
      _expectFormatError(
        () => badVersion.toJson(),
        'motion.unsupported_version',
      );
    });
  });
}
