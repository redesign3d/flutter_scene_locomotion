/// Dependency cache and staged atomic publication for the import pipeline.
///
/// The cache stores one [ImportCacheArtifact] per produced output keyed by a
/// complete [ImportDependencyKey]: source file contents, referenced files, rig
/// inputs, converter versions, per-artifact settings and sidecar hashes. An
/// artifact is reusable only when every dependency is unchanged; changing one
/// clip changes only that clip's key, while changing the rig or a converter
/// version changes every dependent key. A cached artifact is never trusted by
/// name alone: [ImportCache.lookup] re-hashes the file on disk and rejects a
/// missing, truncated or modified payload.
///
/// Cache metadata lives in the sibling file `<output>.import-cache.json`
/// (the output directory path plus [importCacheFileSuffix]); the published
/// output directory itself keeps the fixed SL-009 layout. It is derived data:
/// [ImportCache.load] treats a missing, malformed or unsupported cache file as
/// an empty cache and the next [ImportCache.save] atomically replaces it.
///
/// [ImportStaging] publishes staged files with `library.json` last among
/// library payloads and protects the previous manifest from referencing new
/// payload bytes: existing changed payloads are copied to immutable object
/// files and the old manifest is atomically repointed to those copies before
/// canonical payload paths are updated. Backups and a journal live in
/// `.import-staging`; [ImportStaging.recover] restores the prior library after
/// an interrupted publish and only prunes paths the caller declares as owned,
/// so unrelated files in the output directory are never deleted.
library;

import 'dart:convert';
import 'dart:io';

import '../core/diagnostics.dart';
import '../serialization/motion_hash.dart';
import '../serialization/motion_json.dart';
import 'source_model.dart';

/// Schema version written to the sibling cache file.
const int importCacheSchemaVersion = 2;

/// Cache file name reserved for destination-collision checks. The active
/// pipeline cache lives in the sibling file `<output>.import-cache.json`
/// ([importCacheFileSuffix]); `import-cache.json` inside the output directory
/// stays reserved so reports or sources cannot claim it.
const String importCacheFileName = 'import-cache.json';

/// Suffix appended to the output directory path for the sibling cache file.
const String importCacheFileSuffix = '.import-cache.json';

/// Reserved staging directory name inside the output directory.
const String importStagingDirectoryName = '.import-staging';

/// Reserved hidden directory holding immutable payload objects created during
/// an in-progress publish. It is removed once the final manifest is published
/// and on recovery.
const String importObjectsDirectoryName = '.import-objects';

const String _journalFileName = 'journal.json';
const String _backupDirectoryName = 'backup';

/// Artifact kinds stored in [ImportCache].
abstract final class ImportArtifactKind {
  static const String clip = 'clip';
  static const String character = 'character';
  static const String skeleton = 'skeleton';
}

/// SHA-256 hex digest of [bytes].
String importBytesSha256Hex(List<int> bytes) => motionSha256Hex(bytes);

/// SHA-256 hex digest of the file at [path].
String importFileSha256Hex(String path) =>
    motionSha256Hex(File(path).readAsBytesSync());

/// Sibling cache file path for [outputDirectory]: `<output>.import-cache.json`.
String importCacheFilePath(String outputDirectory) {
  var normalized = outputDirectory.replaceAll('\\', '/');
  while (normalized.length > 1 && normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return '$normalized$importCacheFileSuffix';
}

/// Deterministic canonical digest of a source reference skeleton.
///
/// Only semantic rig data participates (joint identity, hierarchy, rest and
/// bind TRS, skin palette joins and inverse binds). Provenance metadata such
/// as absolute `sourcePath` values and tool indices is excluded so equivalent
/// rigs in different directories hash identically.
String importReferenceSkeletonSha256(SourceSkeleton skeleton) {
  List<Object?> vector(List<double> values) => <Object?>[
    for (final value in values) value,
  ];
  final joints = <Object?>[
    for (final joint in skeleton.joints)
      <String, Object?>{
        'id': joint.id,
        'name': joint.name,
        'path': joint.path,
        'parentId': joint.parentId,
        'restTranslation': vector(joint.restTranslation),
        'restRotation': vector(joint.restRotation),
        'restScale': vector(joint.restScale),
        'bindTranslation': vector(joint.bindTranslation),
        'bindRotation': vector(joint.bindRotation),
        'bindScale': vector(joint.bindScale),
        'isSkinJoint': joint.isSkinJoint,
        'tags': List<String>.of(joint.tags),
      },
  ];
  final skins = <Object?>[
    for (final skin in skeleton.skins)
      <String, Object?>{
        'name': skin.name,
        'jointIds': List<String>.of(skin.jointIds),
        'inverseBindMatrices': <Object?>[
          for (final matrix in skin.inverseBindMatrices) vector(matrix),
        ],
      },
  ];
  return motionSha256Hex(
    utf8.encode(
      canonicalMotionJsonEncode(<String, Object?>{
        'schema': 'scene_locomotion.source_skeleton.v1',
        'name': skeleton.name,
        'joints': joints,
        'skins': skins,
      }),
    ),
  );
}

/// Deterministic canonical digest of one source take's semantic content.
///
/// The digest covers the take identity, timing, tracks, events, reference
/// skeleton and semantic metadata, but excludes volatile source metadata
/// (animation/channel/sampler indices, absolute paths). Two takes in the same
/// multi-take file therefore hash independently, while changing the shared
/// reference skeleton changes every take digest. [format] is the source
/// container format name (`glb`, `gltf`, `bvh`, `fbx`).
String importTakeContentSha256(
  SourceTake take, {
  required SourceSkeleton referenceSkeleton,
  required String format,
}) {
  final skeletonDigest = importReferenceSkeletonSha256(
    take.sourceSkeleton ?? referenceSkeleton,
  );
  final tracks = <({String sortKey, Map<String, Object?> value})>[
    for (final track in take.tracks)
      (
        sortKey:
            '${track.jointId}\u0000${track.channel.index}\u0000'
            '${track.interpolation.index}',
        value: <String, Object?>{
          'jointId': track.jointId,
          'channel': track.channel.name,
          'interpolation': track.interpolation.name,
          'times': <Object?>[for (final time in track.times) time],
          'values': <Object?>[for (final value in track.values) value],
        },
      ),
  ]..sort((a, b) => a.sortKey.compareTo(b.sortKey));
  final events = <({String sortKey, Map<String, Object?> value})>[
    for (final event in take.events)
      (
        sortKey: '${event.time}\u0000${event.id}',
        value: <String, Object?>{
          'id': event.id,
          'time': event.time,
          'jointId': event.jointId,
          'metadata': _sanitizeSourceMetadata(event.metadata),
        },
      ),
  ]..sort((a, b) => a.sortKey.compareTo(b.sortKey));
  return motionSha256Hex(
    utf8.encode(
      canonicalMotionJsonEncode(<String, Object?>{
        'schema': 'scene_locomotion.source_take.v1',
        'format': format,
        'id': take.id,
        'name': take.name,
        'duration': take.duration,
        'sourceFps': take.sourceFps,
        'frameCount': take.frameCount,
        'referenceSkeleton': skeletonDigest,
        'tracks': <Object?>[for (final track in tracks) track.value],
        'events': <Object?>[for (final event in events) event.value],
        'metadata': _sanitizeSourceMetadata(take.metadata),
      }),
    ),
  );
}

const Set<String> _volatileSourceMetadataKeys = <String>{
  'sourcePath',
  'sourceId',
  'animationIndex',
  'channelIndex',
  'samplerIndex',
  'channelCount',
  'trackCount',
  'keySlotCount',
};

Object? _sanitizeSourceMetadata(Object? value) {
  if (value is Map) {
    final keys = <String>[];
    for (final key in value.keys) {
      if (key is String && !_volatileSourceMetadataKeys.contains(key)) {
        keys.add(key);
      }
    }
    keys.sort();
    final out = <String, Object?>{};
    for (final key in keys) {
      final sanitized = _sanitizeSourceMetadata(value[key]);
      if (sanitized is Map && sanitized.isEmpty) continue;
      out[key] = sanitized;
    }
    return out;
  }
  if (value is List) {
    return <Object?>[for (final item in value) _sanitizeSourceMetadata(item)];
  }
  return value;
}

/// Complete dependency material for one output artifact.
///
/// Every category is part of [digest], so a change to any input invalidates
/// exactly the artifacts whose key includes that input. Keys are serialized
/// with canonical JSON (sorted object keys) so equal material always produces
/// the same digest regardless of insertion order.
final class ImportDependencyKey {
  ImportDependencyKey({
    Map<String, String> source = const <String, String>{},
    Map<String, String> referencedFiles = const <String, String>{},
    Map<String, Object?> rig = const <String, Object?>{},
    Map<String, String> converterVersions = const <String, String>{},
    Map<String, Object?> settings = const <String, Object?>{},
    Map<String, String> sidecars = const <String, String>{},
  }) : source = Map<String, String>.unmodifiable(source),
       referencedFiles = Map<String, String>.unmodifiable(referencedFiles),
       rig = Map<String, Object?>.unmodifiable(rig),
       converterVersions = Map<String, String>.unmodifiable(converterVersions),
       settings = Map<String, Object?>.unmodifiable(settings),
       sidecars = Map<String, String>.unmodifiable(sidecars);

  /// Source content hashes keyed by logical source identity.
  final Map<String, String> source;

  /// External referenced file hashes (for example `.bin` buffers) keyed by URI.
  final Map<String, String> referencedFiles;

  /// Rig inputs: skeleton source hashes, profile, rest-rig overrides.
  final Map<String, Object?> rig;

  /// Converter stage versions (bridge, parser, normalizer, compressor, ...).
  final Map<String, String> converterVersions;

  /// Per-artifact import settings (clip id, take, trims, policies, overrides).
  final Map<String, Object?> settings;

  /// Sidecar override/annotation file hashes keyed by path.
  final Map<String, String> sidecars;

  /// Category names in fixed order.
  static const List<String> categories = <String>[
    'source',
    'referencedFiles',
    'rig',
    'converterVersions',
    'settings',
    'sidecars',
  ];

  Map<String, Object?> toJson() => <String, Object?>{
    'source': Map<String, Object?>.from(source),
    'referencedFiles': Map<String, Object?>.from(referencedFiles),
    'rig': rig,
    'converterVersions': Map<String, Object?>.from(converterVersions),
    'settings': settings,
    'sidecars': Map<String, Object?>.from(sidecars),
  };

  factory ImportDependencyKey.fromJson(Map<String, Object?> json) {
    return ImportDependencyKey(
      source: _readStringMap(json['source'], r'$.source'),
      referencedFiles: _readStringMap(
        json['referencedFiles'],
        r'$.referencedFiles',
      ),
      rig: _readJsonMap(json['rig'], r'$.rig'),
      converterVersions: _readStringMap(
        json['converterVersions'],
        r'$.converterVersions',
      ),
      settings: _readJsonMap(json['settings'], r'$.settings'),
      sidecars: _readStringMap(json['sidecars'], r'$.sidecars'),
    );
  }

  /// Canonical JSON encoding of every dependency category.
  String get canonicalJson => canonicalMotionJsonEncode(toJson());

  /// Lowercase SHA-256 hex digest of [canonicalJson].
  String get digest => motionSha256Hex(utf8.encode(canonicalJson));

  /// Dependency categories whose material differs from [previous].
  ///
  /// Returns every category when [previous] is null.
  List<String> changedFrom(ImportDependencyKey? previous) {
    if (previous == null) return List<String>.of(categories);
    final changed = <String>[];
    for (final category in categories) {
      if (_categoryJson(category) != previous._categoryJson(category)) {
        changed.add(category);
      }
    }
    return changed;
  }

  String _categoryJson(String category) =>
      canonicalMotionJsonEncode(toJson()[category], fieldPath: '\$.$category');
}

/// Status of one cache lookup.
enum ImportCacheLookupStatus {
  hit,
  forced,
  absent,
  dependencyMismatch,
  fileMissing,
  fileCorrupt,
}

/// Result of looking up one artifact, including why a lookup missed.
final class ImportCacheLookup {
  const ImportCacheLookup({
    required this.status,
    this.artifact,
    this.changedDependencies = const <String>[],
  });

  final ImportCacheLookupStatus status;

  /// Cached artifact, present only for [ImportCacheLookupStatus.hit].
  final ImportCacheArtifact? artifact;

  /// Dependency categories that changed for
  /// [ImportCacheLookupStatus.dependencyMismatch].
  final List<String> changedDependencies;

  bool get isHit => status == ImportCacheLookupStatus.hit;
}

/// One cached output artifact and the dependency key that produced it.
final class ImportCacheArtifact {
  ImportCacheArtifact({
    required this.kind,
    required this.id,
    required String path,
    required this.contentHash,
    required this.byteLength,
    required this.dependencies,
    this.duration,
    Map<String, Object?> metadata = const <String, Object?>{},
  }) : path = _validateRelativePath(path, r'$.path'),
       metadata = Map<String, Object?>.unmodifiable(
         _validatedJsonMap(metadata, r'$.metadata'),
       ) {
    if (kind.isEmpty) {
      throw _cacheError(
        'invalid_artifact',
        'Artifact kind must not be empty.',
        fieldPath: r'$.kind',
      );
    }
    if (id.isEmpty) {
      throw _cacheError(
        'invalid_artifact',
        'Artifact id must not be empty.',
        fieldPath: r'$.id',
      );
    }
    if (!_isSha256Hex(contentHash)) {
      throw _cacheError(
        'invalid_artifact',
        'Artifact contentHash must be 64 lowercase hex characters.',
        fieldPath: r'$.contentHash',
        resourceId: id,
      );
    }
    if (byteLength <= 0) {
      throw _cacheError(
        'invalid_artifact',
        'Artifact byteLength must be positive.',
        fieldPath: r'$.byteLength',
        resourceId: id,
      );
    }
    if (duration != null && (!duration!.isFinite || duration! < 0)) {
      throw _cacheError(
        'invalid_artifact',
        'Artifact duration must be finite and non-negative.',
        fieldPath: r'$.duration',
        resourceId: id,
      );
    }
  }

  final String kind;
  final String id;
  final String path;
  final String contentHash;
  final int byteLength;
  final double? duration;
  final Map<String, Object?> metadata;
  final ImportDependencyKey dependencies;

  /// Dependency digest this artifact was produced from.
  String get key => dependencies.digest;

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind,
    'id': id,
    'key': key,
    'path': path,
    'contentHash': contentHash,
    'byteLength': byteLength,
    if (duration != null) 'duration': duration,
    'metadata': canonicalMotionJsonValue(metadata, fieldPath: r'$.metadata'),
    'dependencies': dependencies.toJson(),
  };

  factory ImportCacheArtifact.fromJson(Map<String, Object?> json) {
    final rawDeps = json['dependencies'];
    if (rawDeps is! Map) {
      throw _cacheError(
        'invalid_artifact',
        'Artifact dependencies must be a JSON object.',
        fieldPath: r'$.dependencies',
      );
    }
    final dependencies = ImportDependencyKey.fromJson(
      _asStringKeyedMap(rawDeps, r'$.dependencies'),
    );
    final storedKey = json['key'];
    if (storedKey is! String || storedKey != dependencies.digest) {
      throw _cacheError(
        'invalid_artifact',
        'Artifact key does not match its dependency material.',
        fieldPath: r'$.key',
        resourceId: json['id'] is String ? json['id']! as String : null,
      );
    }
    final duration = json['duration'];
    if (duration != null && duration is! num) {
      throw _cacheError(
        'invalid_artifact',
        'Artifact duration must be a number.',
        fieldPath: r'$.duration',
      );
    }
    final byteLength = json['byteLength'];
    if (byteLength is! int) {
      throw _cacheError(
        'invalid_artifact',
        'Artifact byteLength must be an integer.',
        fieldPath: r'$.byteLength',
      );
    }
    return ImportCacheArtifact(
      kind: _readNonEmptyString(json, 'kind', r'$'),
      id: _readNonEmptyString(json, 'id', r'$'),
      path: _readNonEmptyString(json, 'path', r'$'),
      contentHash: _readNonEmptyString(json, 'contentHash', r'$'),
      byteLength: byteLength,
      duration: duration == null ? null : (duration as num).toDouble(),
      metadata: _readJsonMap(json['metadata'], r'$.metadata'),
      dependencies: dependencies,
    );
  }
}

/// Persistent artifact cache loaded from and saved to the sibling file
/// `<output>.import-cache.json`.
final class ImportCache {
  ImportCache({
    List<ImportCacheArtifact> artifacts = const [],
    Map<String, Object?> metadata = const <String, Object?>{},
  }) : metadata = Map<String, Object?>.unmodifiable(
         _validatedJsonMap(metadata, r'$.metadata'),
       ) {
    for (final artifact in artifacts) {
      put(artifact);
    }
  }

  /// Optional cache-level metadata not tied to a single output file (for
  /// example per-source take discovery records keyed by source hash).
  final Map<String, Object?> metadata;

  final Map<String, ImportCacheArtifact> _artifacts =
      <String, ImportCacheArtifact>{};

  /// Loads the cache for [outputDirectory] from
  /// `<outputDirectory>.import-cache.json`.
  ///
  /// A missing, malformed or unsupported cache file yields an empty cache:
  /// cache metadata is derived data and never blocks an import.
  static Future<ImportCache> load(String outputDirectory) =>
      loadFromPath(importCacheFilePath(outputDirectory));

  /// Loads the cache from the explicit cache file [path].
  ///
  /// A missing, malformed or unsupported cache file yields an empty cache.
  static Future<ImportCache> loadFromPath(String path) async {
    final file = File(path);
    if (!file.existsSync()) return ImportCache();
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      return ImportCache.fromJson(_asStringKeyedMap(decoded, r'$'));
    } catch (_) {
      return ImportCache();
    }
  }

  factory ImportCache.fromJson(Map<String, Object?> json) {
    final version = json['schemaVersion'];
    if (version != importCacheSchemaVersion) {
      throw _cacheError(
        'unsupported_version',
        'Unsupported import cache schemaVersion $version; expected '
            '$importCacheSchemaVersion.',
        fieldPath: r'$.schemaVersion',
      );
    }
    final rawArtifacts = json['artifacts'];
    if (rawArtifacts is! List) {
      throw _cacheError(
        'invalid_cache',
        'Import cache field "artifacts" must be a list.',
        fieldPath: r'$.artifacts',
      );
    }
    final artifacts = <ImportCacheArtifact>[];
    for (var i = 0; i < rawArtifacts.length; i++) {
      artifacts.add(
        ImportCacheArtifact.fromJson(
          _asStringKeyedMap(rawArtifacts[i], '\$.artifacts[$i]'),
        ),
      );
    }
    return ImportCache(
      artifacts: artifacts,
      metadata: _readJsonMap(json['metadata'], r'$.metadata'),
    );
  }

  factory ImportCache.fromJsonString(String source) =>
      ImportCache.fromJson(_asStringKeyedMap(jsonDecode(source), r'$'));

  /// Artifacts sorted by kind then id.
  List<ImportCacheArtifact> get artifacts {
    final out = _artifacts.values.toList()
      ..sort((a, b) {
        final kindOrder = a.kind.compareTo(b.kind);
        return kindOrder != 0 ? kindOrder : a.id.compareTo(b.id);
      });
    return List<ImportCacheArtifact>.unmodifiable(out);
  }

  /// Canonical JSON encoding of the cache.
  String toCanonicalJson() => canonicalMotionJsonEncode(<String, Object?>{
    'schemaVersion': importCacheSchemaVersion,
    'artifacts': <Object?>[for (final artifact in artifacts) artifact.toJson()],
    'metadata': canonicalMotionJsonValue(metadata, fieldPath: r'$.metadata'),
  });

  /// Atomically writes the cache sibling file `<outputDirectory>.import-cache.json`.
  Future<void> save(String outputDirectory) =>
      saveToPath(importCacheFilePath(outputDirectory));

  /// Atomically writes the cache to the explicit cache file [path].
  Future<void> saveToPath(String path) async {
    _atomicWriteString(path, toCanonicalJson());
  }

  /// Returns the cached artifact for ([kind], [id]) regardless of freshness.
  ImportCacheArtifact? find(String kind, String id) =>
      _artifacts[_artifactSlot(kind, id)];

  /// Stores or replaces the artifact for its ([kind], [id]).
  void put(ImportCacheArtifact artifact) {
    _artifacts[_artifactSlot(artifact.kind, artifact.id)] = artifact;
  }

  /// Removes and returns the artifact for ([kind], [id]).
  ImportCacheArtifact? remove(String kind, String id) =>
      _artifacts.remove(_artifactSlot(kind, id));

  /// Output paths owned by cached artifacts. Callers pass this to
  /// [ImportStaging.publish] so only previously managed outputs can be pruned.
  Set<String> get ownedPaths => <String>{
    for (final artifact in _artifacts.values) artifact.path,
  };

  /// Checks whether the artifact ([kind], [id]) can be reused without
  /// conversion.
  ///
  /// A hit requires identical dependency material, an existing file at the
  /// artifact's relative path, matching byte length and matching SHA-256.
  /// [force] reports [ImportCacheLookupStatus.forced] without inspecting disk.
  ImportCacheLookup lookup({
    required String outputDirectory,
    required String kind,
    required String id,
    required ImportDependencyKey dependencies,
    bool force = false,
  }) {
    if (force) {
      return const ImportCacheLookup(status: ImportCacheLookupStatus.forced);
    }
    final artifact = find(kind, id);
    if (artifact == null) {
      return const ImportCacheLookup(status: ImportCacheLookupStatus.absent);
    }
    final changed = dependencies.changedFrom(artifact.dependencies);
    if (changed.isNotEmpty) {
      return ImportCacheLookup(
        status: ImportCacheLookupStatus.dependencyMismatch,
        changedDependencies: List<String>.unmodifiable(changed),
      );
    }
    final file = File(_outputPath(outputDirectory, artifact.path));
    if (!file.existsSync()) {
      return const ImportCacheLookup(
        status: ImportCacheLookupStatus.fileMissing,
      );
    }
    if (file.lengthSync() != artifact.byteLength) {
      return const ImportCacheLookup(
        status: ImportCacheLookupStatus.fileCorrupt,
      );
    }
    final bytes = file.readAsBytesSync();
    if (motionSha256Hex(bytes) != artifact.contentHash) {
      return const ImportCacheLookup(
        status: ImportCacheLookupStatus.fileCorrupt,
      );
    }
    return ImportCacheLookup(
      status: ImportCacheLookupStatus.hit,
      artifact: artifact,
    );
  }
}

/// What recovery did when [ImportStaging.open] inspected the output directory.
enum ImportRecoveryAction { none, discardedStaging, rolledBack, rolledForward }

/// Phase of staged publication reported through [ImportStaging.publish].
enum ImportPublishPhase {
  backup,
  compatManifest,
  payload,
  manifest,
  metadata,
  prune,
}

/// One publication event.
final class ImportPublishEvent {
  const ImportPublishEvent(this.phase, [this.path]);

  final ImportPublishPhase phase;
  final String? path;
}

/// Result of [ImportStaging.publish].
final class ImportPublishResult {
  const ImportPublishResult({
    required this.manifestPath,
    required this.publishedPaths,
    required this.removedStalePaths,
  });

  final String manifestPath;

  /// Relative paths in the order their atomic renames were applied.
  final List<String> publishedPaths;

  /// Previously owned relative paths deleted after the manifest was published.
  final List<String> removedStalePaths;
}

/// Staging directory with journal-backed atomic publication and recovery.
///
/// Call [writeBytes]/[writeString] for every output, then [publish] with the
/// manifest last among library payloads. Until [publish] starts, no target
/// file is touched; [abort] only deletes the staging directory. If the process
/// dies mid-publish, [open] on the next run (or [recover] directly) restores
/// the backed-up prior files and removes files created by the interrupted run
/// so the previous library stays loadable.
final class ImportStaging {
  ImportStaging._(
    this.outputDirectory,
    this.stagingDirectory,
    this.recoveryAction,
  );

  /// Opens a fresh staging directory after recovering any interrupted publish.
  static Future<ImportStaging> open(String outputDirectory) async {
    final action = recover(outputDirectory);
    final staging = _stagingPath(outputDirectory);
    Directory(staging).createSync(recursive: true);
    return ImportStaging._(outputDirectory, staging, action);
  }

  /// Repairs state left by an interrupted publish or staging run.
  ///
  /// * A journal with `manifestPublished: false` is rolled back: backed-up
  ///   files are restored, files created by the interrupted run are deleted
  ///   and immutable object copies are discarded.
  /// * A journal with `manifestPublished: true` is rolled forward by deleting
  ///   staging metadata and immutable object copies (the canonical new library
  ///   is already complete).
  /// * A staging directory without a journal means nothing was published;
  ///   only the reserved staging/object directories are deleted.
  static ImportRecoveryAction recover(String outputDirectory) {
    final staging = _stagingPath(outputDirectory);
    final stagingType = FileSystemEntity.typeSync(staging, followLinks: false);
    if (stagingType == FileSystemEntityType.notFound) {
      _deleteReservedDirectory(outputDirectory, importObjectsDirectoryName);
      return ImportRecoveryAction.none;
    }
    if (stagingType == FileSystemEntityType.link ||
        stagingType == FileSystemEntityType.file) {
      // A symlink/file in the reserved staging path is never followed.
      _deleteReservedPath(staging);
      _deleteReservedDirectory(outputDirectory, importObjectsDirectoryName);
      return ImportRecoveryAction.discardedStaging;
    }
    final journalFile = File(_joinRelative(staging, _journalFileName));
    if (!journalFile.existsSync()) {
      _deleteReservedDirectory(outputDirectory, importStagingDirectoryName);
      _deleteReservedDirectory(outputDirectory, importObjectsDirectoryName);
      return ImportRecoveryAction.discardedStaging;
    }
    _Journal? journal;
    try {
      final decoded = jsonDecode(journalFile.readAsStringSync());
      journal = _Journal.fromJson(_asStringKeyedMap(decoded, r'$'));
    } catch (_) {
      journal = null;
    }
    if (journal == null) {
      // A corrupt journal cannot name created files, but every backup is a
      // copy of a prior output. Restore them, then drop staging/objects.
      _restoreAllBackups(staging, outputDirectory);
      _deleteReservedDirectory(outputDirectory, importObjectsDirectoryName);
      _deleteReservedDirectory(outputDirectory, importStagingDirectoryName);
      return ImportRecoveryAction.rolledBack;
    }
    if (journal.manifestPublished) {
      _deleteReservedDirectory(outputDirectory, importObjectsDirectoryName);
      _deleteReservedDirectory(outputDirectory, importStagingDirectoryName);
      return ImportRecoveryAction.rolledForward;
    }
    // Keep the compatibility manifest in place until the prior payloads
    // are back, even when journal serialization sorted its keys.
    final committedPath = journal.manifestPath;
    final restore = journal.backups.entries.toList()
      ..sort(
        (a, b) => (a.key == committedPath ? 1 : 0).compareTo(
          b.key == committedPath ? 1 : 0,
        ),
      );
    for (final entry in restore) {
      _ensureContainedOutputPath(outputDirectory, entry.key);
      final backup = File(_joinRelative(staging, entry.value));
      if (!backup.existsSync()) continue;
      final target = File(_outputPath(outputDirectory, entry.key));
      target.parent.createSync(recursive: true);
      backup.renameSync(target.path);
    }
    for (final created in journal.created) {
      _ensureContainedOutputPath(outputDirectory, created);
      final targetPath = _outputPath(outputDirectory, created);
      final type = FileSystemEntity.typeSync(targetPath, followLinks: false);
      if (type == FileSystemEntityType.notFound) continue;
      if (type == FileSystemEntityType.link) {
        Link(targetPath).deleteSync();
      } else if (type == FileSystemEntityType.file) {
        File(targetPath).deleteSync();
      }
    }
    _deleteReservedDirectory(outputDirectory, importObjectsDirectoryName);
    _deleteReservedDirectory(outputDirectory, importStagingDirectoryName);
    return ImportRecoveryAction.rolledBack;
  }

  final String outputDirectory;
  final String stagingDirectory;
  final ImportRecoveryAction recoveryAction;

  final Set<String> _stagedPaths = <String>{};
  bool _finished = false;

  /// Staged relative paths in sorted order.
  List<String> get stagedPaths =>
      List<String>.unmodifiable(_stagedPaths.toList()..sort());

  /// Stages [bytes] at [relativePath]. Paths are relative to the output
  /// directory and use `/` separators.
  Future<void> writeBytes(String relativePath, List<int> bytes) async {
    _ensureOpen();
    final path = _validateRelativePath(relativePath, 'relativePath');
    final target = File(_joinRelative(stagingDirectory, path));
    target.parent.createSync(recursive: true);
    target.writeAsBytesSync(bytes, flush: true);
    _stagedPaths.add(path);
  }

  /// Stages UTF-8 [text] at [relativePath].
  Future<void> writeString(
    String relativePath,
    String text, {
    bool ensureTrailingNewline = true,
  }) {
    final content = ensureTrailingNewline && !text.endsWith('\n')
        ? '$text\n'
        : text;
    return writeBytes(relativePath, utf8.encode(content));
  }

  /// Discards the staging directory without touching published outputs.
  Future<void> abort() async {
    if (_finished) return;
    _finished = true;
    _deleteReservedPath(stagingDirectory);
  }

  /// Publishes every staged file into [outputDirectory] with crash-safe
  /// manifest/payload ordering.
  ///
  /// Existing payload files that are being replaced are first copied to
  /// immutable object files under `.import-objects/`. If the previous manifest
  /// references any of those payload paths, it is atomically rewritten to
  /// point at the immutable copies before any canonical payload path is
  /// touched, so the old library stays loadable and the old manifest never
  /// references new payload bytes. Canonical payloads are then renamed in
  /// sorted order, [manifestPath] is published last among library payloads,
  /// and [afterManifest] files are published afterwards. The immutable object
  /// directory is removed once the new manifest is published. [ownedPaths]
  /// limits stale pruning to previously managed outputs; [retainedPaths] names
  /// cached outputs reused without re-staging; unrelated files are kept.
  Future<ImportPublishResult> publish({
    required String manifestPath,
    List<String> afterManifest = const <String>[],
    Set<String> ownedPaths = const <String>{},
    Set<String> retainedPaths = const <String>{},
    void Function(ImportPublishEvent event)? onEvent,
  }) async {
    _ensureOpen();
    final manifest = _validateRelativePath(manifestPath, 'manifestPath');
    final metadataPaths = <String>[
      for (final path in afterManifest)
        _validateRelativePath(path, 'afterManifest'),
    ]..sort();
    if (!_stagedPaths.contains(manifest)) {
      throw _cacheError(
        'manifest_not_staged',
        'Manifest "$manifest" was not staged before publish.',
        resourceId: manifest,
        fieldPath: 'manifestPath',
      );
    }
    final metadataSet = metadataPaths.toSet();
    if (metadataSet.length != metadataPaths.length ||
        metadataSet.contains(manifest)) {
      throw _cacheError(
        'invalid_publish_plan',
        'afterManifest must not contain duplicates or the manifest path.',
        fieldPath: 'afterManifest',
      );
    }
    for (final path in metadataPaths) {
      if (!_stagedPaths.contains(path)) {
        throw _cacheError(
          'not_staged',
          'Path "$path" was not staged before publish.',
          resourceId: path,
          fieldPath: 'afterManifest',
        );
      }
    }
    final payloads =
        _stagedPaths
            .where((path) => path != manifest && !metadataSet.contains(path))
            .toList()
          ..sort();
    final ordered = <String>[...payloads, manifest, ...metadataPaths];
    for (final path in ordered) {
      _ensureContainedOutputPath(outputDirectory, path);
    }
    final orderedSet = ordered.toSet();
    final retainedSet = <String>{
      for (final raw in retainedPaths) ?_tryValidateRelativePath(raw),
    };
    final pruneCandidates = <String>[
      for (final raw in ownedPaths.toList()..sort())
        if (_tryValidateRelativePath(raw) case final path?
            when !orderedSet.contains(path) && !retainedSet.contains(path))
          path,
    ];
    for (final path in pruneCandidates) {
      _ensureContainedOutputPath(outputDirectory, path);
    }

    final backups = <String, String>{};
    final created = <String>[];
    // A later prune can fail after earlier stale files have been removed.
    // They too are still needed by the previous manifest on rollback.
    for (final path in [...ordered, ...pruneCandidates]) {
      final targetPath = _outputPath(outputDirectory, path);
      final type = FileSystemEntity.typeSync(targetPath, followLinks: false);
      if (type == FileSystemEntityType.file) {
        final backupRel = '$_backupDirectoryName/$path';
        final backupFile = File(_joinRelative(stagingDirectory, backupRel));
        backupFile.parent.createSync(recursive: true);
        File(targetPath).copySync(backupFile.path);
        backups[path] = backupRel;
        onEvent?.call(ImportPublishEvent(ImportPublishPhase.backup, path));
      } else if (orderedSet.contains(path)) {
        created.add(path);
      }
    }

    // Immutable copies of existing payload bytes that will be replaced.
    final oldObjectPaths = <String, String>{};
    for (final path in payloads) {
      if (!backups.containsKey(path)) continue;
      final stagedBytes = File(
        _joinRelative(stagingDirectory, path),
      ).readAsBytesSync();
      final existingBytes = File(
        _outputPath(outputDirectory, path),
      ).readAsBytesSync();
      final stagedHash = motionSha256Hex(stagedBytes);
      final existingHash = motionSha256Hex(existingBytes);
      if (stagedHash == existingHash) continue;
      oldObjectPaths[path] =
          '$importObjectsDirectoryName/old-$existingHash/$path';
    }

    final journalFile = File(_joinRelative(stagingDirectory, _journalFileName));
    final journal = _Journal(
      manifestPath: manifest,
      manifestPublished: false,
      backups: backups,
      created: created,
    );
    _atomicWriteString(journalFile.path, journal.toCanonicalJson());

    try {
      // Write immutable old-byte copies before repointing the old manifest.
      for (final entry in oldObjectPaths.entries) {
        final source = File(_outputPath(outputDirectory, entry.key));
        final objectFile = File(_outputPath(outputDirectory, entry.value));
        objectFile.parent.createSync(recursive: true);
        source.copySync(objectFile.path);
      }
      if (oldObjectPaths.isNotEmpty) {
        final oldManifest = File(_outputPath(outputDirectory, manifest));
        if (oldManifest.existsSync()) {
          final repointed = _repointManifestPaths(
            oldManifest.readAsStringSync(),
            oldObjectPaths,
          );
          if (repointed != null) {
            final temp = File(
              _joinRelative(
                stagingDirectory,
                '.old-manifest-$pid-${_tempCounter++}',
              ),
            );
            temp.writeAsBytesSync(repointed, flush: true);
            temp.renameSync(oldManifest.path);
            onEvent?.call(
              ImportPublishEvent(ImportPublishPhase.compatManifest, manifest),
            );
          }
        }
      }
      for (final path in payloads) {
        onEvent?.call(ImportPublishEvent(ImportPublishPhase.payload, path));
        _publishOne(path);
      }
      onEvent?.call(ImportPublishEvent(ImportPublishPhase.manifest, manifest));
      _publishOne(manifest);
      journal.manifestPublished = true;
      _atomicWriteString(journalFile.path, journal.toCanonicalJson());
      for (final path in metadataPaths) {
        onEvent?.call(ImportPublishEvent(ImportPublishPhase.metadata, path));
        _publishOne(path);
      }
      final removed = <String>[];
      for (final path in pruneCandidates) {
        final targetPath = _outputPath(outputDirectory, path);
        final type = FileSystemEntity.typeSync(targetPath, followLinks: false);
        if (type == FileSystemEntityType.notFound) continue;
        if (type != FileSystemEntityType.file) continue;
        onEvent?.call(ImportPublishEvent(ImportPublishPhase.prune, path));
        File(targetPath).deleteSync();
        removed.add(path);
      }
      _finished = true;
      _deleteReservedDirectory(outputDirectory, importObjectsDirectoryName);
      _deleteReservedDirectory(outputDirectory, importStagingDirectoryName);
      return ImportPublishResult(
        manifestPath: manifest,
        publishedPaths: List<String>.unmodifiable(ordered),
        removedStalePaths: List<String>.unmodifiable(removed),
      );
    } catch (_) {
      // Restore every backed-up file, remove files created by this publish and
      // drop immutable objects so the prior library stays intact. The journal
      // is rewritten before restoring so a crash during rollback recovers
      // idempotently.
      journal.manifestPublished = false;
      try {
        _atomicWriteString(journalFile.path, journal.toCanonicalJson());
      } catch (_) {}
      for (final path in [
        ...payloads,
        ...pruneCandidates.where(backups.containsKey),
        ...metadataPaths,
        manifest,
      ]) {
        final backupRel = backups[path];
        if (backupRel != null) {
          final backup = File(_joinRelative(stagingDirectory, backupRel));
          if (backup.existsSync()) {
            final target = File(_outputPath(outputDirectory, path));
            target.parent.createSync(recursive: true);
            backup.renameSync(target.path);
          }
        } else {
          final targetPath = _outputPath(outputDirectory, path);
          final type = FileSystemEntity.typeSync(
            targetPath,
            followLinks: false,
          );
          if (type == FileSystemEntityType.link) {
            Link(targetPath).deleteSync();
          } else if (type == FileSystemEntityType.file) {
            File(targetPath).deleteSync();
          }
        }
      }
      _finished = true;
      _deleteReservedDirectory(outputDirectory, importObjectsDirectoryName);
      _deleteReservedDirectory(outputDirectory, importStagingDirectoryName);
      rethrow;
    }
  }

  void _publishOne(String relativePath) {
    final staged = File(_joinRelative(stagingDirectory, relativePath));
    final target = File(_outputPath(outputDirectory, relativePath));
    target.parent.createSync(recursive: true);
    staged.renameSync(target.path);
  }

  void _ensureOpen() {
    if (_finished) {
      throw _cacheError(
        'staging_closed',
        'Import staging was already published or aborted.',
      );
    }
  }
}

final class _Journal {
  _Journal({
    required this.manifestPath,
    required this.manifestPublished,
    required this.backups,
    required this.created,
  });

  final String manifestPath;
  bool manifestPublished;
  final Map<String, String> backups;
  final List<String> created;

  String toCanonicalJson() => canonicalMotionJsonEncode(<String, Object?>{
    'schemaVersion': importCacheSchemaVersion,
    'manifestPath': manifestPath,
    'manifestPublished': manifestPublished,
    'backups': backups,
    'created': created,
  });

  factory _Journal.fromJson(Map<String, Object?> json) {
    if (json['schemaVersion'] != importCacheSchemaVersion) {
      throw const FormatException('Unsupported journal schemaVersion');
    }
    final manifestPublished = json['manifestPublished'];
    if (manifestPublished is! bool) {
      throw const FormatException('Journal manifestPublished must be boolean');
    }
    final manifestPath = json['manifestPath'];
    if (manifestPath is! String ||
        _tryValidateRelativePath(manifestPath) == null) {
      throw const FormatException('Journal manifestPath is invalid');
    }
    final backups = <String, String>{};
    final rawBackups = json['backups'];
    if (rawBackups is! Map) {
      throw const FormatException('Journal backups must be an object');
    }
    for (final entry in rawBackups.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key is! String ||
          value is! String ||
          _tryValidateRelativePath(key) == null ||
          _tryValidateRelativePath(value) == null) {
        throw const FormatException('Journal backup entry is invalid');
      }
      backups[key] = value;
    }
    final created = <String>[];
    final rawCreated = json['created'];
    if (rawCreated is! List) {
      throw const FormatException('Journal created must be a list');
    }
    for (final item in rawCreated) {
      if (item is! String || _tryValidateRelativePath(item) == null) {
        throw const FormatException('Journal created entry is invalid');
      }
      created.add(item);
    }
    return _Journal(
      manifestPath: manifestPath,
      manifestPublished: manifestPublished,
      backups: backups,
      created: created,
    );
  }
}

// -----------------------------------------------------------------------------
// Path and JSON helpers

String _artifactSlot(String kind, String id) => '$kind\u0000$id';

String _outputPath(String outputDirectory, String relativePath) =>
    _joinRelative(outputDirectory, relativePath);

String _joinRelative(String root, String relativePath) {
  final cleanRoot = root.endsWith(Platform.pathSeparator)
      ? root.substring(0, root.length - 1)
      : root;
  final segments = relativePath.split('/');
  return <String>[cleanRoot, ...segments].join(Platform.pathSeparator);
}

String _stagingPath(String outputDirectory) =>
    _joinRelative(outputDirectory, importStagingDirectoryName);

void _deleteReservedPath(String path) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return;
  if (type == FileSystemEntityType.link) {
    Link(path).deleteSync();
    return;
  }
  if (type == FileSystemEntityType.directory) {
    Directory(path).deleteSync(recursive: true);
    return;
  }
  File(path).deleteSync();
}

void _deleteReservedDirectory(String outputDirectory, String name) {
  _deleteReservedPath(_joinRelative(outputDirectory, name));
}

/// Rejects output paths that traverse a symbolic link or resolve outside
/// [outputDirectory]. Missing trailing components are allowed (they will be
/// created later).
void _ensureContainedOutputPath(String outputDirectory, String relativePath) {
  final rootType = FileSystemEntity.typeSync(
    outputDirectory,
    followLinks: false,
  );
  final String resolvedRoot;
  try {
    resolvedRoot =
        rootType == FileSystemEntityType.directory ||
            rootType == FileSystemEntityType.link
        ? Directory(outputDirectory).resolveSymbolicLinksSync()
        : Directory(outputDirectory).absolute.path;
  } catch (_) {
    throw _cacheError(
      'unsafe_path',
      'Cannot resolve output directory "$outputDirectory".',
      resourceId: relativePath,
    );
  }
  final separator = Platform.pathSeparator;
  var cursor = outputDirectory;
  for (final segment in relativePath.split('/')) {
    cursor = '$cursor$separator$segment';
    final type = FileSystemEntity.typeSync(cursor, followLinks: false);
    if (type == FileSystemEntityType.link) {
      throw _cacheError(
        'unsafe_symlink',
        'Output path "$relativePath" traverses a symbolic link component '
            '("$segment"); refusing to modify it.',
        resourceId: relativePath,
      );
    }
    if (type == FileSystemEntityType.notFound) break;
    final String resolved;
    try {
      resolved = File(cursor).resolveSymbolicLinksSync();
    } catch (_) {
      throw _cacheError(
        'unsafe_path',
        'Cannot resolve output path "$relativePath".',
        resourceId: relativePath,
      );
    }
    if (resolved != resolvedRoot &&
        !resolved.startsWith('$resolvedRoot$separator')) {
      throw _cacheError(
        'unsafe_path',
        'Output path "$relativePath" resolves outside the output directory.',
        resourceId: relativePath,
      );
    }
  }
}

/// Rewrites exact string path values in an existing manifest to immutable
/// object copies. Returns `null` when nothing matched (or the manifest is not
/// parseable), in which case the manifest is left untouched.
List<int>? _repointManifestPaths(
  String manifestText,
  Map<String, String> replacements,
) {
  if (replacements.isEmpty) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(manifestText);
  } catch (_) {
    return null;
  }
  if (decoded is! Map<String, dynamic>) return null;
  var changed = false;
  // Only rewrite resource references. A clip ID, tag or author note may
  // happen to equal a filename and must not be changed by a publish.
  final legacy = decoded.containsKey('tracks') && !decoded.containsKey('clips');
  final rows = decoded[legacy ? 'tracks' : 'clips'];
  final field = legacy ? 'file' : 'path';
  if (rows is List) {
    for (final row in rows) {
      if (row is! Map<String, dynamic>) continue;
      final replacement = replacements[row[field]];
      if (replacement == null) continue;
      row[field] = replacement;
      changed = true;
    }
  }
  final metaKey = legacy && decoded.containsKey('meta') ? 'meta' : 'metadata';
  for (final (key, fallback) in const [
    ('skeletonPath', 'skeleton.json'),
    ('characterPath', 'character.glb'),
  ]) {
    final metadata = decoded[metaKey];
    if (metadata != null && metadata is! Map<String, dynamic>) continue;
    final fields = metadata as Map<String, dynamic>? ?? <String, dynamic>{};
    final replacement = replacements[fields[key] ?? fallback];
    if (replacement == null) continue;
    fields[key] = replacement;
    decoded[metaKey] = fields;
    changed = true;
  }
  if (!changed) return null;
  return utf8.encode(canonicalMotionJsonEncode(decoded));
}

void _restoreAllBackups(String staging, String outputDirectory) {
  final backupRoot = Directory(_joinRelative(staging, _backupDirectoryName));
  if (!backupRoot.existsSync()) return;
  final prefix = '${backupRoot.path}${Platform.pathSeparator}';
  for (final entity in backupRoot.listSync(recursive: true)) {
    if (entity is! File) continue;
    final fullPath = entity.path;
    if (!fullPath.startsWith(prefix)) continue;
    final relative = fullPath
        .substring(prefix.length)
        .split(Platform.pathSeparator)
        .join('/');
    final safe = _tryValidateRelativePath(relative);
    if (safe == null) continue;
    _ensureContainedOutputPath(outputDirectory, safe);
    final target = File(_outputPath(outputDirectory, safe));
    target.parent.createSync(recursive: true);
    entity.renameSync(target.path);
  }
}

void _atomicWriteString(String path, String content) {
  final target = File(path);
  target.parent.createSync(recursive: true);
  final temp = File('$path.tmp-$pid-${_tempCounter++}');
  temp.writeAsStringSync(content, flush: true);
  try {
    temp.renameSync(path);
  } catch (_) {
    if (temp.existsSync()) temp.deleteSync();
    rethrow;
  }
}

int _tempCounter = 0;

String _validateRelativePath(String path, String fieldPath) {
  final valid = _tryValidateRelativePath(path);
  if (valid == null) {
    throw _cacheError(
      'invalid_path',
      'Path "$path" must be a relative path with "/" separators and no '
          'traversal segments.',
      fieldPath: fieldPath,
      resourceId: path,
    );
  }
  return valid;
}

String? _tryValidateRelativePath(String path) {
  if (path.isEmpty || path.startsWith('/') || path.contains('\\')) {
    return null;
  }
  if (path.contains(':')) return null;
  for (final unit in path.codeUnits) {
    if (unit < 0x20 || unit == 0x7f) return null;
  }
  for (final segment in path.split('/')) {
    if (segment.isEmpty || segment == '.' || segment == '..') return null;
  }
  return path;
}

bool _isSha256Hex(String value) {
  if (value.length != 64) return false;
  for (final unit in value.codeUnits) {
    final isDigit = unit >= 0x30 && unit <= 0x39;
    final isLowerHex = unit >= 0x61 && unit <= 0x66;
    if (!isDigit && !isLowerHex) return false;
  }
  return true;
}

Map<String, Object?> _asStringKeyedMap(Object? value, String fieldPath) {
  if (value is! Map) {
    throw _cacheError(
      'invalid_cache',
      'Expected a JSON object.',
      fieldPath: fieldPath,
    );
  }
  final out = <String, Object?>{};
  for (final entry in value.entries) {
    final key = entry.key;
    if (key is! String) {
      throw _cacheError(
        'invalid_cache',
        'JSON object keys must be strings.',
        fieldPath: fieldPath,
      );
    }
    out[key] = entry.value;
  }
  return out;
}

Map<String, String> _readStringMap(Object? raw, String fieldPath) {
  final map = _asStringKeyedMap(raw, fieldPath);
  final out = <String, String>{};
  for (final entry in map.entries) {
    final value = entry.value;
    if (value is! String) {
      throw _cacheError(
        'invalid_cache',
        'Dependency map "$fieldPath.${entry.key}" must be a string.',
        fieldPath: '$fieldPath.${entry.key}',
      );
    }
    out[entry.key] = value;
  }
  return out;
}

Map<String, Object?> _readJsonMap(Object? raw, String fieldPath) {
  if (raw == null) return const <String, Object?>{};
  return _validatedJsonMap(_asStringKeyedMap(raw, fieldPath), fieldPath);
}

Map<String, Object?> _validatedJsonMap(
  Map<String, Object?> map,
  String fieldPath,
) {
  validateMotionJsonValue(map, fieldPath: fieldPath);
  return map;
}

String _readNonEmptyString(
  Map<String, Object?> json,
  String key,
  String parentPath,
) {
  final value = json[key];
  if (value is! String || value.isEmpty) {
    throw _cacheError(
      'invalid_cache',
      'Field "$key" must be a non-empty string.',
      fieldPath: '$parentPath.$key',
    );
  }
  return value;
}

SceneLocomotionException _cacheError(
  String code,
  String message, {
  String? resourceId,
  String? fieldPath,
}) {
  return SceneLocomotionException(<Diagnostic>[
    Diagnostic(
      stage: 'import_cache',
      code: 'import_cache.$code',
      severity: DiagnosticSeverity.error,
      message: message,
      resourceId: resourceId,
      fieldPath: fieldPath,
    ),
  ], message: message);
}
