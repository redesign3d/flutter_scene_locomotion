import 'motion_diagnostics.dart';
import 'motion_json.dart';
import 'motion_limits.dart';

/// One clip entry in a [MotionManifest].
///
/// [path] is always relative to the manifest location and uses `/` separators.
/// [contentId] is the deterministic content identifier embedded in the clip
/// payload (lowercase SHA-256 hex for payloads written by `MotionClipCodec`).
final class MotionClipEntry {
  const MotionClipEntry({
    required this.id,
    required this.path,
    required this.contentId,
    required this.byteLength,
    required this.duration,
    this.metadata = const <String, Object?>{},
  });

  final String id;
  final String path;
  final String contentId;
  final int byteLength;
  final double duration;
  final Map<String, Object?> metadata;

  Map<String, Object?> toJson() {
    _validateClipEntryFields(
      id: id,
      path: path,
      contentId: contentId,
      byteLength: byteLength,
      duration: duration,
      metadata: metadata,
      fieldPath: r'$',
    );
    return <String, Object?>{
      'id': id,
      'path': path,
      'contentId': contentId,
      'byteLength': byteLength,
      'duration': duration,
      'metadata': canonicalMotionJsonValue(metadata, fieldPath: r'$.metadata'),
    };
  }

  factory MotionClipEntry.fromJson(Map<String, Object?> json) {
    final path = r'$';
    _rejectUnknownRequiredExtensions(
      json['requiredExtensions'],
      fieldPath: '$path.requiredExtensions',
    );
    return MotionClipEntry(
      id: _readString(json, 'id', path),
      path: _readString(json, 'path', path),
      contentId: _readString(json, 'contentId', path),
      byteLength: _readInt(json, 'byteLength', path),
      duration: _readDuration(json, 'duration', path),
      metadata: _readMetadata(json['metadata'], '$path.metadata'),
    )._validated(path);
  }

  MotionClipEntry _validated(String fieldPath) {
    _validateClipEntryFields(
      id: id,
      path: path,
      contentId: contentId,
      byteLength: byteLength,
      duration: duration,
      metadata: metadata,
      fieldPath: fieldPath,
    );
    return this;
  }
}

/// Versioned UTF-8 JSON catalog of animation-only clip payloads.
///
/// Reading a manifest never opens or decodes a clip payload. Current schema is
/// [currentSchemaVersion] (1). Schema 0 is the legacy pre-freeze layout
/// (`version`, `rig.fingerprint`, `tracks[].{file,hash,size,length,meta}`) and
/// is migrated in memory while parsing.
final class MotionManifest {
  const MotionManifest({
    required this.skeletonFingerprint,
    required this.clips,
    this.schemaVersion = currentSchemaVersion,
    this.metadata = const <String, Object?>{},
  });

  static const int currentSchemaVersion = 1;

  final String skeletonFingerprint;
  final List<MotionClipEntry> clips;
  final int schemaVersion;
  final Map<String, Object?> metadata;

  /// Bundle paths, relative to the manifest. An interrupted reimport may
  /// temporarily redirect either asset to the previous generation.
  String get skeletonPath => _bundlePath('skeletonPath', 'skeleton.json');
  String get characterPath => _bundlePath('characterPath', 'character.glb');

  String _bundlePath(String key, String fallback) {
    if (!metadata.containsKey(key)) return fallback;
    final path = _readString(metadata, key, r'$.metadata');
    _validateRelativePath(path, '\$.metadata.$key');
    return path;
  }

  factory MotionManifest.fromJson(Map<String, Object?> json) {
    final version = _readVersion(json);
    if (version < 0 || version > currentSchemaVersion) {
      throwMotionFormatError(
        'motion.unsupported_version',
        'Unsupported manifest schemaVersion $version; supported 0..$currentSchemaVersion',
        fieldPath: r'$.schemaVersion',
      );
    }
    if (json.containsKey('requiredExtensions')) {
      _rejectUnknownRequiredExtensions(
        json['requiredExtensions'],
        fieldPath: r'$.requiredExtensions',
      );
    }
    final legacy =
        version == 0 && (json.containsKey('rig') || json.containsKey('tracks'));
    return legacy ? _migrateV0(json) : _parseCurrent(json);
  }

  factory MotionManifest.fromJsonString(String source) {
    final decoded = decodeMotionJsonString(
      source,
      code: 'motion.manifest_invalid_json',
      remediation:
          'Pass a UTF-8 JSON object produced by MotionManifest.toJsonString.',
    );
    return MotionManifest.fromJson(_asStringKeyedMap(decoded, r'$'));
  }

  static MotionManifest _parseCurrent(Map<String, Object?> json) {
    final fingerprint = _readString(json, 'skeletonFingerprint', r'$');
    final rawClips = json['clips'];
    if (rawClips is! List) {
      throwMotionFormatError(
        'motion.manifest_invalid_field',
        'Manifest field "clips" must be a list',
        fieldPath: r'$.clips',
      );
    }
    if (rawClips.length > motionMaxManifestClips) {
      throwMotionFormatError(
        'motion.unsafe_size',
        'Manifest declares ${rawClips.length} clips; limit is $motionMaxManifestClips',
        fieldPath: r'$.clips',
      );
    }
    final entries = <MotionClipEntry>[];
    final ids = <String>{};
    for (var i = 0; i < rawClips.length; i++) {
      final fieldPath = '\$.clips[$i]';
      final entry = MotionClipEntry.fromJson(
        _asStringKeyedMap(rawClips[i], fieldPath),
      );
      if (!ids.add(entry.id)) {
        throwMotionFormatError(
          'motion.duplicate_clip_id',
          'Manifest contains duplicate clip id "${entry.id}"',
          fieldPath: '$fieldPath.id',
        );
      }
      entries.add(entry);
    }
    final metadata = _readMetadata(json['metadata'], r'$.metadata');
    return MotionManifest(
      skeletonFingerprint: fingerprint,
      clips: List<MotionClipEntry>.unmodifiable(entries),
      metadata: metadata,
    );
  }

  static MotionManifest _migrateV0(Map<String, Object?> json) {
    final rig = _asStringKeyedMap(json['rig'], r'$.rig');
    final fingerprint = _readString(rig, 'fingerprint', r'$.rig');
    final rawTracks = json['tracks'];
    if (rawTracks is! List) {
      throwMotionFormatError(
        'motion.manifest_invalid_field',
        'Legacy manifest field "tracks" must be a list',
        fieldPath: r'$.tracks',
      );
    }
    if (rawTracks.length > motionMaxManifestClips) {
      throwMotionFormatError(
        'motion.unsafe_size',
        'Legacy manifest declares ${rawTracks.length} tracks; limit is $motionMaxManifestClips',
        fieldPath: r'$.tracks',
      );
    }
    final entries = <MotionClipEntry>[];
    final ids = <String>{};
    for (var i = 0; i < rawTracks.length; i++) {
      final fieldPath = '\$.tracks[$i]';
      final track = _asStringKeyedMap(rawTracks[i], fieldPath);
      _rejectUnknownRequiredExtensions(
        track['requiredExtensions'],
        fieldPath: '$fieldPath.requiredExtensions',
      );
      final rawHash = _readString(track, 'hash', fieldPath);
      final contentId = rawHash.startsWith('sha256:')
          ? rawHash.substring('sha256:'.length)
          : rawHash;
      final entry = MotionClipEntry(
        id: _readString(track, 'id', fieldPath),
        path: _readString(track, 'file', fieldPath),
        contentId: contentId,
        byteLength: _readInt(track, 'size', fieldPath),
        duration: _readDuration(track, 'length', fieldPath),
        metadata: _readMetadata(track['meta'], '$fieldPath.meta'),
      )._validated(fieldPath);
      if (!ids.add(entry.id)) {
        throwMotionFormatError(
          'motion.duplicate_clip_id',
          'Legacy manifest contains duplicate clip id "${entry.id}"',
          fieldPath: '$fieldPath.id',
        );
      }
      entries.add(entry);
    }
    final metadata = _readMetadata(
      json.containsKey('meta') ? json['meta'] : json['metadata'],
      r'$.meta',
    );
    return MotionManifest(
      skeletonFingerprint: fingerprint,
      clips: List<MotionClipEntry>.unmodifiable(entries),
      metadata: metadata,
      schemaVersion: currentSchemaVersion,
    );
  }

  Map<String, Object?> toJson() {
    if (schemaVersion < 0 || schemaVersion > currentSchemaVersion) {
      throwMotionFormatError(
        'motion.unsupported_version',
        'Unsupported manifest schemaVersion $schemaVersion; supported 0..$currentSchemaVersion',
        fieldPath: r'$.schemaVersion',
      );
    }
    _validateFingerprint(skeletonFingerprint, r'$.skeletonFingerprint');
    if (clips.length > motionMaxManifestClips) {
      throwMotionFormatError(
        'motion.unsafe_size',
        'Manifest contains ${clips.length} clips; limit is $motionMaxManifestClips',
        fieldPath: r'$.clips',
      );
    }
    final ids = <String>{};
    final clipJson = <Object?>[];
    for (var i = 0; i < clips.length; i++) {
      final fieldPath = '\$.clips[$i]';
      final entry = clips[i];
      final entryJson = entry.toJson();
      final id = entry.id;
      if (!ids.add(id)) {
        throwMotionFormatError(
          'motion.duplicate_clip_id',
          'Manifest contains duplicate clip id "$id"',
          fieldPath: '$fieldPath.id',
        );
      }
      clipJson.add(entryJson);
    }
    return <String, Object?>{
      'schemaVersion': currentSchemaVersion,
      'skeletonFingerprint': skeletonFingerprint,
      'clips': clipJson,
      'metadata': canonicalMotionJsonValue(metadata, fieldPath: r'$.metadata'),
    };
  }

  String toJsonString() => canonicalMotionJsonEncode(toJson());
}

int _readVersion(Map<String, Object?> json) {
  final hasCurrent = json.containsKey('schemaVersion');
  final hasLegacy = json.containsKey('version');
  if (!hasCurrent && !hasLegacy) {
    throwMotionFormatError(
      'motion.manifest_invalid_field',
      'Manifest must declare schemaVersion',
      fieldPath: r'$.schemaVersion',
    );
  }
  final key = hasCurrent ? 'schemaVersion' : 'version';
  final raw = json[key];
  if (raw is! int) {
    throwMotionFormatError(
      'motion.unsupported_version',
      'Manifest $key must be an integer',
      fieldPath: '\$.$key',
    );
  }
  return raw;
}

Map<String, Object?> _asStringKeyedMap(Object? value, String fieldPath) {
  if (value is! Map) {
    throwMotionFormatError(
      'motion.manifest_invalid_field',
      'Expected a JSON object',
      fieldPath: fieldPath,
    );
  }
  final out = <String, Object?>{};
  for (final entry in value.entries) {
    if (entry.key is! String) {
      throwMotionFormatError(
        'motion.manifest_invalid_field',
        'JSON object keys must be strings',
        fieldPath: fieldPath,
      );
    }
    out[entry.key as String] = entry.value;
  }
  return out;
}

String _readString(
  Map<String, Object?> json,
  String key,
  String parentPath, {
  String? fieldPath,
}) {
  final value = json[key];
  final path = fieldPath == null ? '$parentPath.$key' : '$fieldPath.$key';
  if (value is! String || value.isEmpty) {
    throwMotionFormatError(
      'motion.manifest_invalid_field',
      'Field "$key" must be a non-empty string',
      fieldPath: path,
    );
  }
  return value;
}

int _readInt(
  Map<String, Object?> json,
  String key,
  String parentPath, {
  String? fieldPath,
}) {
  final value = json[key];
  final path = fieldPath == null ? '$parentPath.$key' : '$fieldPath.$key';
  if (value is! int) {
    throwMotionFormatError(
      'motion.manifest_invalid_field',
      'Field "$key" must be an integer',
      fieldPath: path,
    );
  }
  return value;
}

double _readDuration(
  Map<String, Object?> json,
  String key,
  String parentPath, {
  String? fieldPath,
}) {
  final value = json[key];
  final path = fieldPath == null ? '$parentPath.$key' : '$fieldPath.$key';
  if (value is! num) {
    throwMotionFormatError(
      'motion.manifest_invalid_field',
      'Field "$key" must be a number',
      fieldPath: path,
    );
  }
  final duration = value.toDouble();
  if (!duration.isFinite || duration < 0) {
    throwMotionFormatError(
      'motion.non_finite',
      'Field "$key" must be a finite non-negative duration',
      fieldPath: path,
    );
  }
  return duration;
}

Map<String, Object?> _readMetadata(Object? raw, String fieldPath) {
  if (raw == null) return const <String, Object?>{};
  final map = _asStringKeyedMap(raw, fieldPath);
  validateMotionJsonValue(map, fieldPath: fieldPath);
  return freezeMotionMetadata(map);
}

void _validateFingerprint(String fingerprint, String fieldPath) {
  if (fingerprint.isEmpty) {
    throwMotionFormatError(
      'motion.manifest_invalid_field',
      'skeletonFingerprint must not be empty',
      fieldPath: fieldPath,
    );
  }
  if (fingerprint.length > motionMaxFingerprintLength ||
      _hasControlCharacters(fingerprint)) {
    throwMotionFormatError(
      'motion.manifest_invalid_field',
      'skeletonFingerprint must be a printable string of at most '
          '$motionMaxFingerprintLength characters',
      fieldPath: fieldPath,
    );
  }
}

bool _hasControlCharacters(String value) {
  for (final unit in value.codeUnits) {
    if (unit < 0x20 || unit == 0x7f) return true;
  }
  return false;
}

void _validateRelativePath(String path, String fieldPath) {
  if (path.isEmpty || path.length > motionMaxPathLength) {
    throwMotionFormatError(
      'motion.invalid_path',
      'Manifest path must be 1..$motionMaxPathLength characters',
      fieldPath: fieldPath,
      remediation: 'Use a manifest-relative path with / separators.',
    );
  }
  if (path.contains('\\') ||
      path.startsWith('/') ||
      path.contains(':') ||
      _hasControlCharacters(path)) {
    throwMotionFormatError(
      'motion.invalid_path',
      'Manifest path must be relative and platform-neutral: "$path"',
      fieldPath: fieldPath,
      remediation: 'Use a manifest-relative path with / separators.',
    );
  }
  for (final segment in path.split('/')) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      throwMotionFormatError(
        'motion.invalid_path',
        'Manifest path contains an empty or traversal segment: "$path"',
        fieldPath: fieldPath,
        remediation: 'Use a canonical manifest-relative path.',
      );
    }
  }
}

void _validateContentId(String contentId, String fieldPath) {
  if (contentId.isEmpty || contentId.length > 256) {
    throwMotionFormatError(
      'motion.manifest_invalid_field',
      'contentId must be a non-empty identifier of at most 256 characters',
      fieldPath: fieldPath,
    );
  }
  for (final unit in contentId.codeUnits) {
    if (unit <= 0x20 || unit > 0x7e) {
      throwMotionFormatError(
        'motion.manifest_invalid_field',
        'contentId must be printable non-whitespace ASCII',
        fieldPath: fieldPath,
      );
    }
  }
}

void _validateClipEntryFields({
  required String id,
  required String path,
  required String contentId,
  required int byteLength,
  required double duration,
  required Map<String, Object?> metadata,
  required String fieldPath,
}) {
  if (id.isEmpty ||
      id.length > motionMaxClipIdLength ||
      _hasControlCharacters(id)) {
    throwMotionFormatError(
      'motion.manifest_invalid_field',
      'Clip id must be a non-empty printable string of at most '
          '$motionMaxClipIdLength characters',
      fieldPath: '$fieldPath.id',
    );
  }
  _validateRelativePath(path, '$fieldPath.path');
  _validateContentId(contentId, '$fieldPath.contentId');
  if (byteLength <= 0) {
    throwMotionFormatError(
      'motion.manifest_invalid_field',
      'Clip byteLength must be positive',
      fieldPath: '$fieldPath.byteLength',
    );
  }
  if (byteLength > motionMaxPayloadBytes) {
    throwMotionFormatError(
      'motion.unsafe_size',
      'Clip byteLength $byteLength exceeds the $motionMaxPayloadBytes byte limit',
      fieldPath: '$fieldPath.byteLength',
    );
  }
  if (!duration.isFinite || duration < 0) {
    throwMotionFormatError(
      'motion.non_finite',
      'Clip duration must be finite and non-negative',
      fieldPath: '$fieldPath.duration',
    );
  }
  validateMotionJsonValue(metadata, fieldPath: '$fieldPath.metadata');
}

void _rejectUnknownRequiredExtensions(
  Object? raw, {
  required String fieldPath,
}) {
  if (raw == null) return;
  if (raw is! List) {
    throwMotionFormatError(
      'motion.manifest_invalid_field',
      'requiredExtensions must be a list of strings',
      fieldPath: fieldPath,
    );
  }
  const supported = <String>{};
  for (var i = 0; i < raw.length; i++) {
    final extension = raw[i];
    if (extension is! String || extension.isEmpty) {
      throwMotionFormatError(
        'motion.manifest_invalid_field',
        'requiredExtensions entries must be non-empty strings',
        fieldPath: '$fieldPath[$i]',
      );
    }
    if (!supported.contains(extension)) {
      throwMotionFormatError(
        'motion.unsupported_required_extension',
        'Manifest requires unsupported extension "$extension"',
        fieldPath: '$fieldPath[$i]',
        remediation: 'Upgrade the reader or remove the required extension.',
      );
    }
  }
}
