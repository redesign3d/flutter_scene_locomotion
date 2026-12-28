import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/flutter_scene/asset_source.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_clip_codec.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_manifest.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

SkeletonDefinition buildLibrarySkeleton() {
  return SkeletonDefinition.build(
    joints: const <SkeletonJointInput>[
      SkeletonJointInput(
        id: 'root',
        name: 'root',
        path: 'root',
        restTranslation: <double>[0, 0, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'spine',
        name: 'spine',
        path: 'root/spine',
        parentId: 'root',
        restTranslation: <double>[0, 1, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
    ],
  );
}

MotionClip buildLibraryClip(
  SkeletonDefinition skeleton,
  String id, {
  double duration = 1,
  double targetY = 1,
}) {
  return MotionClip(
    id: id,
    skeletonFingerprint: skeleton.fingerprint,
    duration: duration,
    tracks: <MotionTrack>[
      MotionTrack(
        jointIndex: 0,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: Float64List.fromList(<double>[0, duration]),
        values: Float64List.fromList(<double>[0, 0, 0, 0, targetY, 0]),
      ),
    ],
    metadata: <String, Object?>{'source': 'synthetic:$id'},
  );
}

final class TestClipData {
  TestClipData({
    required this.id,
    required this.entryPath,
    required this.clip,
    required this.bytes,
    required this.contentId,
  });

  final String id;
  final String entryPath;
  final MotionClip clip;
  final Uint8List bytes;
  final String contentId;
}

TestClipData scriptedClip(
  SkeletonDefinition skeleton,
  String id, {
  double duration = 1,
  double targetY = 1,
}) {
  final clip = buildLibraryClip(
    skeleton,
    id,
    duration: duration,
    targetY: targetY,
  );
  final bytes = MotionClipCodec.encode(clip);
  final contentId = MotionClipCodec.inspect(bytes)['contentId'] as String;
  return TestClipData(
    id: id,
    entryPath: 'clips/$id.mcl',
    clip: clip,
    bytes: bytes,
    contentId: contentId,
  );
}

String resolveFixturePath(String manifestPath, String entryPath) {
  final slash = manifestPath.lastIndexOf('/');
  if (slash < 0) return entryPath;
  return '${manifestPath.substring(0, slash + 1)}$entryPath';
}

Map<String, Map<String, Object?>> standardLibraryMetadata() {
  return <String, Map<String, Object?>>{
    'Idle': <String, Object?>{
      'tags': <String>['idle', 'base'],
      'aliases': <String>['idle_loop'],
    },
    'Walk': <String, Object?>{
      'tags': <String>['locomotion', 'base'],
      'aliases': <String>['walk_cycle'],
    },
    'Run': <String, Object?>{
      'tags': <String>['locomotion', 'base'],
      'aliases': <String>['run_cycle'],
    },
    'Jump': <String, Object?>{
      'tags': <String>['action'],
      'aliases': <String>['jump_once'],
    },
  };
}

final class LibraryFixture {
  LibraryFixture({
    required this.skeleton,
    required this.manifestPath,
    required this.manifest,
    required this.clips,
  }) : manifestBytes = Uint8List.fromList(
         utf8.encode(manifest.toJsonString()),
       ) {
    assetFiles[manifestPath] = manifestBytes;
    for (final clip in clips) {
      assetFiles[resolveFixturePath(manifestPath, clip.entryPath)] = clip.bytes;
    }
  }

  final SkeletonDefinition skeleton;
  final String manifestPath;
  final MotionManifest manifest;
  final List<TestClipData> clips;
  final Uint8List manifestBytes;
  final Map<String, Uint8List> assetFiles = <String, Uint8List>{};

  factory LibraryFixture.build({
    List<String> ids = const <String>['Idle', 'Walk', 'Run', 'Jump'],
    Map<String, Map<String, Object?>> metadataById =
        const <String, Map<String, Object?>>{},
    Map<String, Object?> manifestMetadata = const <String, Object?>{},
    String manifestPath = 'motions/manifest.json',
    SkeletonDefinition? skeleton,
  }) {
    final rig = skeleton ?? buildLibrarySkeleton();
    final clips = <TestClipData>[];
    final entries = <MotionClipEntry>[];
    for (final id in ids) {
      final data = scriptedClip(rig, id);
      final metadata = metadataById[id] ?? const <String, Object?>{};
      clips.add(data);
      entries.add(
        MotionClipEntry(
          id: id,
          path: data.entryPath,
          contentId: data.contentId,
          byteLength: data.bytes.length,
          duration: data.clip.duration,
          metadata: metadata,
        ),
      );
    }
    return LibraryFixture(
      skeleton: rig,
      manifestPath: manifestPath,
      manifest: MotionManifest(
        skeletonFingerprint: rig.fingerprint,
        clips: entries,
        metadata: manifestMetadata,
      ),
      clips: clips,
    );
  }

  factory LibraryFixture.standard({
    String manifestPath = 'motions/manifest.json',
  }) {
    return LibraryFixture.build(
      metadataById: standardLibraryMetadata(),
      manifestPath: manifestPath,
    );
  }

  TestClipData clip(String id) => clips.firstWhere(
    (clip) => clip.id == id,
    orElse: () {
      throw StateError('Unknown fixture clip "$id"');
    },
  );

  MotionClipEntry entry(String id) =>
      manifest.clips.firstWhere((entry) => entry.id == id);

  Uint8List bytesFor(String id) => clip(id).bytes;

  String assetPathFor(String id) =>
      resolveFixturePath(manifestPath, clip(id).entryPath);

  List<String> get clipIds => <String>[for (final clip in clips) clip.id];

  Map<String, Uint8List> get files => Map<String, Uint8List>.of(assetFiles);
}

Map<String, Uint8List> rawManifestFiles(
  String manifestPath,
  SkeletonDefinition skeleton,
  List<Map<String, Object?>> clipMaps,
) {
  final bytes = Uint8List.fromList(
    utf8.encode(
      jsonEncode(<String, Object?>{
        'schemaVersion': 1,
        'skeletonFingerprint': skeleton.fingerprint,
        'clips': clipMaps,
      }),
    ),
  );
  return <String, Uint8List>{manifestPath: bytes};
}

Map<String, Object?> rawClipEntry(
  TestClipData data, {
  Map<String, Object?> metadata = const <String, Object?>{},
}) {
  return <String, Object?>{
    'id': data.id,
    'path': data.entryPath,
    'contentId': data.contentId,
    'byteLength': data.bytes.length,
    'duration': data.clip.duration,
    'metadata': metadata,
  };
}

final class PendingLoad {
  PendingLoad(this.path, this.completer);

  final String path;
  final Completer<Uint8List> completer;
}

/// Deterministic byte source with a call trace, injectable failures and manual
/// completion gates for coalescing/cancellation/late-completion tests.
final class ControlledByteSource implements MotionByteSource {
  ControlledByteSource(Map<String, Uint8List> files)
    : _files = <String, Uint8List>{
        for (final entry in files.entries)
          entry.key: Uint8List.fromList(entry.value),
      };

  final Map<String, Uint8List> _files;

  /// Every `load` invocation, in call order (including the manifest).
  final List<String> calls = <String>[];

  /// Loads waiting for manual completion while [hold] is true.
  final List<PendingLoad> pending = <PendingLoad>[];

  /// Number of failures to inject before succeeding for a given path.
  final Map<String, int> failAttempts = <String, int>{};

  /// When true, clip reads return pending futures completed by the test.
  bool hold = false;

  int callsFor(String path) =>
      calls.where((candidate) => candidate == path).length;

  void setBytes(String path, Uint8List bytes) {
    _files[path] = Uint8List.fromList(bytes);
  }

  PendingLoad takePending(String path) {
    final index = pending.indexWhere((load) => load.path == path);
    if (index < 0) {
      throw StateError(
        'No pending load for "$path"; pending: '
        '${pending.map((load) => load.path).toList()}',
      );
    }
    return pending.removeAt(index);
  }

  PendingLoad takePendingAt(int index) => pending.removeAt(index);

  void completePending(PendingLoad load, {Uint8List? bytes, Object? error}) {
    if (load.completer.isCompleted) {
      throw StateError('Pending load for "${load.path}" already completed');
    }
    if (error != null) {
      load.completer.completeError(error);
      return;
    }
    final resolved = bytes ?? _files[load.path];
    if (resolved == null) {
      load.completer.completeError(StateError('missing asset ${load.path}'));
      return;
    }
    load.completer.complete(Uint8List.fromList(resolved));
  }

  @override
  Future<Uint8List> load(String path) {
    calls.add(path);
    if (hold) {
      final completer = Completer<Uint8List>();
      pending.add(PendingLoad(path, completer));
      return completer.future;
    }
    final remaining = failAttempts[path] ?? 0;
    if (remaining > 0) {
      failAttempts[path] = remaining - 1;
      return Future<Uint8List>.error(
        StateError('injected read failure for $path'),
      );
    }
    final bytes = _files[path];
    if (bytes == null) {
      return Future<Uint8List>.error(StateError('missing asset $path'));
    }
    return Future<Uint8List>.value(Uint8List.fromList(bytes));
  }
}
