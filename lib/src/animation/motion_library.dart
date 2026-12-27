import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../core/diagnostics.dart';
import 'byte_source.dart';
import '../serialization/motion_clip_codec.dart';
import '../serialization/motion_manifest.dart';
import '../skeleton/skeleton_definition.dart';
import 'motion_clip.dart';

/// Configuration for [MotionLibrary] budgets, decoder accounting and retries.
///
/// [maxResidentBytes] bounds the decoded payload bytes kept resident across all
/// clips. Decoder scratch and in-flight reads are reported separately by
/// [MotionLibraryStats] and do not consume the resident budget.
final class MotionLibraryOptions {
  const MotionLibraryOptions({
    this.maxResidentBytes = 64 * 1024 * 1024,
    this.decoderScratchBytesPerClip = 1 << 20,
    this.readRetries = 0,
    this.deferPublication = false,
    this.substituteClipId,
  });

  /// Byte budget for resident decoded clip payloads.
  final int maxResidentBytes;

  /// Scratch bytes charged while one clip payload is decoded. Reported in
  /// [MotionLibraryStats.decoderScratchBytes] during decode and as a peak
  /// afterwards.
  final int decoderScratchBytesPerClip;

  /// Fixed-step hosts opt in and call [MotionLibrary.publishPending] at
  /// each tick before evaluating poses. Standalone tools can await directly.
  final bool deferPublication;

  /// Extra source read attempts after the first failed attempt.
  final int readRetries;

  /// Optional explicit substitute clip used only when a requested id or alias
  /// is absent from the manifest. Substitutions are counted in
  /// [MotionLibraryStats.substitutions]; no implicit bind-pose fallback exists.
  final String? substituteClipId;
}

/// Immutable snapshot of [MotionLibrary] accounting counters.
final class MotionLibraryStats {
  const MotionLibraryStats({
    required this.maxResidentBytes,
    required this.residentBytes,
    required this.pinnedBytes,
    required this.inFlightBytes,
    required this.decoderScratchBytes,
    required this.residentClipCount,
    required this.pinnedClipCount,
    required this.pendingRequestCount,
    required this.activeLoadCount,
    required this.reads,
    required this.cacheHits,
    required this.coalescedRequests,
    required this.evictions,
    required this.pressureEvents,
    required this.failedReads,
    required this.failedDecodes,
    required this.cancelledRequests,
    required this.staleCompletions,
    required this.substitutions,
    required this.peakResidentBytes,
    required this.peakInFlightBytes,
    required this.peakDecoderScratchBytes,
  });

  final int maxResidentBytes;

  /// Sum of per-clip charges, the larger of the verified payload length and
  /// decoded numeric arrays. Excludes Dart object and allocator overhead.
  final int residentBytes;

  /// Resident payload bytes held by clips with at least one active lease.
  final int pinnedBytes;

  /// Declared bytes during reads, raised to the decoded charge while queued.
  final int inFlightBytes;

  /// Decoder scratch bytes currently in use (non-zero only during a decode).
  final int decoderScratchBytes;

  final int residentClipCount;
  final int pinnedClipCount;

  /// Unsettled acquire waiters across all active loads.
  final int pendingRequestCount;

  /// In-flight load operations (coalesced waiters share one operation).
  final int activeLoadCount;

  /// Source `load` invocations for clip payloads (manifest open excluded).
  final int reads;
  final int cacheHits;
  final int coalescedRequests;
  final int evictions;
  final int pressureEvents;
  final int failedReads;
  final int failedDecodes;
  final int cancelledRequests;
  final int staleCompletions;
  final int substitutions;
  final int peakResidentBytes;
  final int peakInFlightBytes;
  final int peakDecoderScratchBytes;
}

/// Cooperative cancellation token for pending [MotionLibrary] requests.
final class MotionLoadCancellation {
  bool _cancelled = false;
  final Set<void Function()> _listeners = <void Function()>{};

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final listeners = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }

  void _listen(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void _unlisten(void Function() listener) {
    _listeners.remove(listener);
  }
}

/// Internal single-owner waiter. A fixed-step player can use the published
/// pin immediately, even when it steps and disposes before the next microtask.
/// The ordinary acquire API continues to complete asynchronously.
final class PlaybackLoad extends MotionLoadCancellation {
  PlaybackLoad(MotionLibrary lib, String id) {
    lib
        .acquire(id, cancel: this)
        .then(
          (value) {
            // A resident hit bypasses _publish. Queued loads already handed
            // their lease to this request before completing the future.
            if (!_published) _receive(value);
          },
          onError: (Object error) {
            if (!isCancelled) _failure = error;
          },
        );
  }

  MotionClipLease? _lease;
  Object? _failure;
  bool _published = false;
  Object? get failure => _failure;
  bool get pending => !_published && _failure == null && !isCancelled;

  void _receive(MotionClipLease value) {
    _published = true;
    if (isCancelled) {
      value.release();
    } else {
      _lease = value;
    }
  }

  MotionClipLease? take() {
    if (_failure case final Object error) throw error;
    final value = _lease;
    _lease = null;
    return value;
  }

  @override
  void cancel() {
    super.cancel();
    _lease?.release();
    _lease = null;
  }
}

/// Reference-counted pin on one resident [MotionClip].
///
/// Releasing a lease is idempotent. The clip stays resident and pinned until
/// its last reader releases it.
final class MotionClipLease {
  MotionClipLease._(
    this._library,
    this._record,
    this._epoch,
    this.clip,
    this.id,
  );

  final MotionLibrary _library;
  final _ClipRecord _record;
  final int _epoch;

  /// Decoded immutable motion data.
  final MotionClip clip;

  /// Manifest clip ID that owns this lease.
  final String id;

  bool _released = false;
  bool get isReleased => _released;

  int get byteLength => _record.entry.byteLength;

  void release() {
    if (_released) return;
    _released = true;
    _library._releaseLease(this);
  }
}

/// Catalog of available motion clips plus a small byte-budgeted resident set.
///
/// Manifest metadata schema (documented in `docs/verification/SL-007.md`):
/// * `metadata.aliases`: optional list of non-empty strings resolving to the
///   clip. Alias names share a namespace with clip IDs and are unique.
/// * `metadata.tags`: optional list of non-empty strings used as preload
///   groups. Tag names may label several clips but must not collide with clip
///   IDs or aliases.
///
/// Lookup ([contains], [resolveId], [clipIds], [idsWithTag], [entryFor])
/// reads only the manifest and never decodes a clip payload.
///
/// With [MotionLibraryOptions.deferPublication], decoded clips remain
/// in flight until [publishPending]. Existing leases remain usable during
/// a load. Standalone consumers may instead await [acquire] directly.
final class MotionLibrary {
  MotionLibrary._({
    required this.skeleton,
    required this.options,
    required this.manifest,
    required MotionByteSource source,
    required String manifestPath,
  }) : _source = source,
       _manifestPath = manifestPath {
    _buildRegistry();
  }

  final SkeletonDefinition skeleton;
  final MotionLibraryOptions options;
  final MotionManifest manifest;

  final MotionByteSource _source;
  final String _manifestPath;

  final Map<String, _ClipRecord> _records = <String, _ClipRecord>{};
  final List<String> _order = <String>[];
  final Map<String, String> _aliasToId = <String, String>{};
  final Map<String, List<String>> _tagToIds = <String, List<String>>{};
  final Set<String> _allTags = <String>{};

  final Set<_LoadOperation> _activeOps = <_LoadOperation>{};

  int _generation = 0;
  bool _disposed = false;
  int _accessCounter = 0;
  int _inFlightBytes = 0;
  int _scratchBytes = 0;
  int _reads = 0;
  int _cacheHits = 0;
  int _coalesced = 0;
  int _evictions = 0;
  int _pressureEvents = 0;
  int _failedReads = 0;
  int _failedDecodes = 0;
  int _cancelled = 0;
  int _staleCompletions = 0;
  int _substitutions = 0;
  int _peakResidentBytes = 0;
  int _peakInFlightBytes = 0;
  int _peakDecoderScratchBytes = 0;

  /// Loads the manifest from [manifestPath] and prepares the catalog.
  ///
  /// Clip entry paths are resolved relative to [manifestPath]'s directory.
  /// The manifest fingerprint must match [skeleton]'s fingerprint.
  static Future<MotionLibrary> open({
    required SkeletonDefinition skeleton,
    required MotionByteSource source,
    required String manifestPath,
    MotionLibraryOptions options = const MotionLibraryOptions(),
  }) async {
    final manifest = await _readManifest(source, manifestPath, options);
    return _bindManifest(skeleton, source, manifestPath, manifest, options);
  }

  /// Open an imported bundle from a single manifest snapshot. This also
  /// works after a writer stopped between replacing the rig and committing
  /// the new manifest. Use [characterAssetPath] to load the matching model.
  static Future<MotionLibrary> openImported({
    required MotionByteSource source,
    required String manifestPath,
    MotionLibraryOptions options = const MotionLibraryOptions(),
  }) async {
    final manifest = await _readManifest(source, manifestPath, options);
    final path = _relativeAsset(manifestPath, manifest.skeletonPath);
    final SkeletonDefinition skeleton;
    try {
      final json = jsonDecode(utf8.decode(await source.load(path)));
      if (json is! Map<String, Object?>) {
        throw const FormatException('Expected a skeleton JSON object');
      }
      skeleton = SkeletonDefinition.fromJson(json);
    } on SceneLocomotionException {
      rethrow;
    } catch (error) {
      throw _libraryError(
        'skeleton_read_failed',
        'Failed to load imported skeleton "$path": $error',
        resourceId: path,
      );
    }
    return _bindManifest(skeleton, source, manifestPath, manifest, options);
  }

  /// Asset key resolved against the same manifest as the loaded skeleton.
  String get characterAssetPath => _resolveAssetPath(manifest.characterPath);

  static Future<MotionManifest> _readManifest(
    MotionByteSource source,
    String manifestPath,
    MotionLibraryOptions options,
  ) async {
    _validateOptions(options);
    if (manifestPath.isEmpty) {
      throw _libraryError(
        'invalid_manifest_path',
        'manifestPath must not be empty.',
        fieldPath: 'manifestPath',
      );
    }
    Uint8List manifestBytes;
    try {
      manifestBytes = await source.load(manifestPath);
    } catch (error) {
      throw _libraryError(
        'manifest_read_failed',
        'Failed to read manifest "$manifestPath": $error',
        resourceId: manifestPath,
        remediation: 'Check the manifest path and MotionByteSource.',
      );
    }
    try {
      return MotionManifest.fromJsonString(utf8.decode(manifestBytes));
    } on FormatException catch (error) {
      throw _libraryError(
        'manifest_invalid_utf8',
        'Manifest "$manifestPath" is not valid UTF-8: $error',
        resourceId: manifestPath,
      );
    }
  }

  static MotionLibrary _bindManifest(
    SkeletonDefinition skeleton,
    MotionByteSource source,
    String manifestPath,
    MotionManifest manifest,
    MotionLibraryOptions options,
  ) {
    if (manifest.skeletonFingerprint != skeleton.fingerprint) {
      throw _libraryError(
        'skeleton_mismatch',
        'Manifest skeleton fingerprint "${manifest.skeletonFingerprint}" does '
            'not match skeleton fingerprint "${skeleton.fingerprint}".',
        resourceId: manifestPath,
        remediation:
            'Load a manifest authored for this skeleton or retarget it.',
      );
    }
    return MotionLibrary._(
      skeleton: skeleton,
      options: options,
      manifest: manifest,
      source: source,
      manifestPath: manifestPath,
    );
  }

  /// Manifest clip IDs in manifest order.
  List<String> get clipIds => List<String>.unmodifiable(_order);

  /// All alias names in manifest insertion order.
  List<String> get aliases => List<String>.unmodifiable(_aliasToId.keys);

  /// All tag names in manifest order.
  List<String> get tags {
    final out = <String>[];
    for (final id in _order) {
      for (final tag in _records[id]!.tags) {
        if (_allTags.contains(tag) && !out.contains(tag)) {
          out.add(tag);
        }
      }
    }
    return List<String>.unmodifiable(out);
  }

  /// Resolves a clip ID or alias to a clip ID without decoding. Returns `null`
  /// when unknown.
  String? resolveId(String idOrAlias) {
    if (_records.containsKey(idOrAlias)) return idOrAlias;
    return _aliasToId[idOrAlias];
  }

  /// True when [idOrAlias] names a clip in the catalog; does not decode.
  bool contains(String idOrAlias) => resolveId(idOrAlias) != null;

  /// Manifest IDs carrying [tag], in manifest order. Unknown tags return an
  /// empty list.
  List<String> idsWithTag(String tag) =>
      List<String>.unmodifiable(_tagToIds[tag] ?? const <String>[]);

  /// Manifest metadata entry for [idOrAlias] without decoding the payload.
  MotionClipEntry? entryFor(String idOrAlias) {
    final id = resolveId(idOrAlias);
    if (id == null) return null;
    return _records[id]!.entry;
  }

  /// Aliases declared for [idOrAlias] by the manifest.
  List<String> aliasesOf(String idOrAlias) {
    final id = resolveId(idOrAlias);
    if (id == null) return const <String>[];
    return List<String>.unmodifiable(_records[id]!.aliases);
  }

  /// Tags declared for [idOrAlias] by the manifest.
  List<String> tagsOf(String idOrAlias) {
    final id = resolveId(idOrAlias);
    if (id == null) return const <String>[];
    return List<String>.unmodifiable(_records[id]!.tags);
  }

  /// Current accounting snapshot.
  MotionLibraryStats get stats {
    var residentBytes = 0;
    var pinnedBytes = 0;
    var residentCount = 0;
    var pinnedCount = 0;
    for (final record in _records.values) {
      if (record.clip == null) continue;
      residentCount++;
      residentBytes += record.charge;
      if (record.leaseCount > 0) {
        pinnedCount++;
        pinnedBytes += record.charge;
      }
    }
    var pending = 0;
    var activeLoads = 0;
    for (final op in _activeOps) {
      if (op.settled) continue;
      activeLoads++;
      for (final waiter in op.waiters) {
        if (!waiter.settled) pending++;
      }
    }
    return MotionLibraryStats(
      maxResidentBytes: options.maxResidentBytes,
      residentBytes: residentBytes,
      pinnedBytes: pinnedBytes,
      inFlightBytes: _inFlightBytes,
      decoderScratchBytes: _scratchBytes,
      residentClipCount: residentCount,
      pinnedClipCount: pinnedCount,
      pendingRequestCount: pending,
      activeLoadCount: activeLoads,
      reads: _reads,
      cacheHits: _cacheHits,
      coalescedRequests: _coalesced,
      evictions: _evictions,
      pressureEvents: _pressureEvents,
      failedReads: _failedReads,
      failedDecodes: _failedDecodes,
      cancelledRequests: _cancelled,
      staleCompletions: _staleCompletions,
      substitutions: _substitutions,
      peakResidentBytes: _peakResidentBytes,
      peakInFlightBytes: _peakInFlightBytes,
      peakDecoderScratchBytes: _peakDecoderScratchBytes,
    );
  }

  /// Pin an already published take without starting IO or waiting on a Future.
  MotionClipLease? tryAcquireResident(String key) {
    if (_disposed) throw StateError('MotionLibrary disposed');
    final record = _records[resolveId(key)];
    final clip = record?.clip;
    if (record == null || clip == null) return null;
    record.leaseCount++;
    record.lastAccess = ++_accessCounter;
    _cacheHits++;
    return MotionClipLease._(this, record, record.epoch, clip, record.entry.id);
  }

  /// Acquires a reference-counted lease for [idOrAlias].
  ///
  /// Identical concurrent requests for the same clip share one source read and
  /// one decode. A resident clip resolves immediately without a read. The
  /// returned future completes only after the decoded clip is published
  /// atomically (budget check, resident install and waiter completion in one
  /// synchronous block). Deferred hosts must keep ticking while requests
  /// are pending, including during preload. Never block the tick on a lease.
  Future<MotionClipLease> acquire(
    String idOrAlias, {
    MotionLoadCancellation? cancel,
  }) {
    if (_disposed) {
      return Future<MotionClipLease>.error(
        _libraryError(
          'disposed',
          'MotionLibrary was disposed.',
          resourceId: idOrAlias,
          remediation: 'Open a new MotionLibrary before requesting clips.',
        ),
      );
    }
    if (cancel != null && cancel.isCancelled) {
      _cancelled++;
      return Future<MotionClipLease>.error(_cancelledError(idOrAlias));
    }
    var resolved = resolveId(idOrAlias);
    if (resolved == null) {
      final substitute = options.substituteClipId;
      if (substitute == null) {
        return Future<MotionClipLease>.error(
          _libraryError(
            'unknown_clip',
            'Motion clip "$idOrAlias" is not present in the manifest.',
            resourceId: idOrAlias,
            remediation:
                'Use contains(), clipIds or idsWithTag() to inspect '
                'the catalog, or configure MotionLibraryOptions.substituteClipId.',
          ),
        );
      }
      final substituteId = resolveId(substitute);
      if (substituteId == null) {
        return Future<MotionClipLease>.error(
          _libraryError(
            'substitute_missing',
            'Configured substitute clip "$substitute" is not present in the '
                'manifest while resolving "$idOrAlias".',
            resourceId: idOrAlias,
            fieldPath: 'options.substituteClipId',
          ),
        );
      }
      _substitutions++;
      resolved = substituteId;
    }
    final record = _records[resolved]!;
    final resident = record.clip;
    if (resident != null) {
      record.leaseCount++;
      record.lastAccess = ++_accessCounter;
      _cacheHits++;
      return Future<MotionClipLease>.value(
        MotionClipLease._(
          this,
          record,
          record.epoch,
          resident,
          record.entry.id,
        ),
      );
    }
    final completer = Completer<MotionClipLease>();
    final waiter = _Waiter(completer, cancel, record.entry.id);
    final existing = record.load;
    if (existing != null) {
      _coalesced++;
      _attachWaiter(existing, waiter);
      return completer.future;
    }
    final op = _LoadOperation(record, _generation);
    record.load = op;
    _activeOps.add(op);
    op.accounted = true;
    _inFlightBytes += record.entry.byteLength;
    _peakInFlightBytes = math.max(_peakInFlightBytes, _inFlightBytes);
    _attachWaiter(op, waiter);
    unawaited(_runLoad(op));
    return completer.future;
  }

  /// Loads every clip in [idsOrAliases] and releases its lease immediately.
  ///
  /// Entries are loaded in iteration order. If a clip does not fit the current
  /// budget because pinned clips consume it, the structured pressure error is
  /// propagated and remaining entries are not requested.
  Future<void> preload(
    Iterable<String> idsOrAliases, {
    MotionLoadCancellation? cancel,
  }) async {
    if (_disposed) {
      throw _libraryError(
        'disposed',
        'MotionLibrary was disposed.',
        remediation: 'Open a new MotionLibrary before preloading clips.',
      );
    }
    for (final idOrAlias in idsOrAliases) {
      if (cancel != null && cancel.isCancelled) {
        _cancelled++;
        throw _cancelledError(idOrAlias);
      }
      final lease = await acquire(idOrAlias, cancel: cancel);
      try {
        if (cancel != null && cancel.isCancelled) {
          _cancelled++;
          throw _cancelledError(idOrAlias);
        }
      } finally {
        lease.release();
      }
    }
  }

  /// Preloads all manifest clips carrying [tag] as one group.
  Future<void> preloadTag(String tag, {MotionLoadCancellation? cancel}) async {
    final ids = idsWithTag(tag);
    if (ids.isEmpty) {
      throw _libraryError(
        'unknown_tag',
        'No motion clips are tagged "$tag".',
        resourceId: tag,
        remediation: 'Check tags or idsWithTag() before preloading a group.',
      );
    }
    await preload(ids, cancel: cancel);
  }

  /// Invalidates pending loads and clears the resident cache.
  ///
  /// Call when the owning graph changes so late completions from the previous
  /// generation are discarded instead of published. Already issued leases keep
  /// their immutable clip data until released; releases from before the reset
  /// do not affect clips loaded afterwards.
  void reset() {
    if (_disposed) return;
    _generation++;
    final ops = List<_LoadOperation>.of(_activeOps);
    for (final op in ops) {
      if (op.settled) continue;
      final waiters = _closeOperation(op);
      for (final waiter in waiters) {
        waiter.completer.completeError(
          _libraryError(
            'stale_generation',
            'Motion load for "${op.record.entry.id}" was invalidated by a '
                'library reset.',
            resourceId: op.record.entry.id,
            remediation: 'Request the clip again from the current generation.',
          ),
        );
      }
    }
    for (final record in _records.values) {
      if (record.clip != null) {
        record.clip = null;
        record.epoch++;
        record.leaseCount = 0;
        record.lastAccess = 0;
      }
      record.load = null;
    }
  }

  /// Releases all residents and invalidates pending requests.
  ///
  /// Idempotent. Pending acquire futures fail with a structured `disposed`
  /// diagnostic and late source completions perform no decode or publication.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    final ops = List<_LoadOperation>.of(_activeOps);
    for (final op in ops) {
      if (op.settled) continue;
      final waiters = _closeOperation(op);
      for (final waiter in waiters) {
        waiter.completer.completeError(
          _libraryError(
            'disposed',
            'MotionLibrary was disposed while "${op.record.entry.id}" was '
                'loading.',
            resourceId: op.record.entry.id,
            remediation: 'Open a new MotionLibrary to request clips.',
          ),
        );
      }
    }
    for (final record in _records.values) {
      record.clip = null;
      record.load = null;
      record.epoch++;
      record.leaseCount = 0;
      record.lastAccess = 0;
    }
    _activeOps.clear();
    _inFlightBytes = 0;
    _scratchBytes = 0;
  }

  // ---------------------------------------------------------------------------
  // Registry

  void _buildRegistry() {
    for (final entry in manifest.clips) {
      if (_records.containsKey(entry.id)) {
        throw _libraryError(
          'duplicate_id',
          'Manifest declares duplicate clip id "${entry.id}".',
          resourceId: entry.id,
          fieldPath: r'$.clips[].id',
        );
      }
      final aliases = _metadataStrings(entry, 'aliases');
      final tags = _metadataStrings(entry, 'tags');
      final seenAliases = <String>{};
      for (final alias in aliases) {
        if (!seenAliases.add(alias)) {
          throw _libraryError(
            'duplicate_alias',
            'Clip "${entry.id}" declares alias "$alias" more than once.',
            resourceId: entry.id,
            fieldPath: 'metadata.aliases',
          );
        }
      }
      final seenTags = <String>{};
      for (final tag in tags) {
        if (!seenTags.add(tag)) {
          throw _libraryError(
            'duplicate_tag',
            'Clip "${entry.id}" declares tag "$tag" more than once.',
            resourceId: entry.id,
            fieldPath: 'metadata.tags',
          );
        }
      }
      _records[entry.id] = _ClipRecord(
        entry: entry,
        assetPath: _resolveAssetPath(entry.path),
        aliases: List<String>.unmodifiable(aliases),
        tags: List<String>.unmodifiable(tags),
      );
      _order.add(entry.id);
    }
    for (final id in _order) {
      final record = _records[id]!;
      for (final alias in record.aliases) {
        if (_records.containsKey(alias)) {
          throw _libraryError(
            'alias_collision',
            'Alias "$alias" of clip "$id" collides with a clip ID.',
            resourceId: id,
            fieldPath: 'metadata.aliases',
            remediation: 'Use an alias that is distinct from every clip ID.',
          );
        }
        final existing = _aliasToId[alias];
        if (existing != null) {
          throw _libraryError(
            'duplicate_alias',
            'Alias "$alias" of clip "$id" is already bound to clip "$existing".',
            resourceId: id,
            fieldPath: 'metadata.aliases',
            remediation: 'Aliases must resolve to exactly one clip.',
          );
        }
        _aliasToId[alias] = id;
      }
    }
    for (final id in _order) {
      final record = _records[id]!;
      for (final tag in record.tags) {
        if (_records.containsKey(tag) || _aliasToId.containsKey(tag)) {
          throw _libraryError(
            'tag_collision',
            'Tag "$tag" of clip "$id" collides with a clip ID or alias.',
            resourceId: id,
            fieldPath: 'metadata.tags',
            remediation: 'Keep tag names distinct from clip IDs and aliases.',
          );
        }
        _allTags.add(tag);
        (_tagToIds[tag] ??= <String>[]).add(id);
      }
    }
  }

  List<String> _metadataStrings(MotionClipEntry entry, String key) {
    final raw = entry.metadata[key];
    if (raw == null) return const <String>[];
    if (raw is! List) {
      throw _libraryError(
        'invalid_metadata',
        'Clip "${entry.id}" metadata "$key" must be a list of non-empty strings.',
        resourceId: entry.id,
        fieldPath: 'metadata.$key',
      );
    }
    final out = <String>[];
    for (var i = 0; i < raw.length; i++) {
      final value = raw[i];
      if (value is! String || value.isEmpty) {
        throw _libraryError(
          'invalid_metadata',
          'Clip "${entry.id}" metadata "$key" entry $i must be a non-empty '
              'string.',
          resourceId: entry.id,
          fieldPath: 'metadata.$key[$i]',
        );
      }
      out.add(value);
    }
    return out;
  }

  String _resolveAssetPath(String relative) =>
      _relativeAsset(_manifestPath, relative);

  static String _relativeAsset(String manifestPath, String relative) {
    final slash = manifestPath.lastIndexOf('/');
    if (slash < 0) return relative;
    return '${manifestPath.substring(0, slash + 1)}$relative';
  }

  // ---------------------------------------------------------------------------
  // Loading, coalescing and cancellation

  void _attachWaiter(_LoadOperation op, _Waiter waiter) {
    op.waiters.add(waiter);
    final cancel = waiter.cancel;
    if (cancel == null) return;
    void onCancel() {
      _cancelWaiter(op, waiter);
    }

    waiter.onCancel = onCancel;
    cancel._listen(onCancel);
  }

  void _cancelWaiter(_LoadOperation op, _Waiter waiter) {
    if (waiter.settled) return;
    waiter.settled = true;
    op.waiters.remove(waiter);
    _cancelled++;
    waiter.completer.completeError(_cancelledError(waiter.clipId));
    if (op.waiters.isEmpty && !op.settled) {
      // No caller remains interested; release accounting immediately. Any
      // still-pending source read is discarded on late completion.
      _closeOperation(op);
    }
  }

  Future<void> _runLoad(_LoadOperation op) async {
    if (op.settled) return;
    if (_disposed || op.generation != _generation) {
      _discardStale(op);
      return;
    }
    final record = op.record;
    final entry = record.entry;
    final attempts = options.readRetries + 1;
    for (var attempt = 0; attempt < attempts; attempt++) {
      if (op.settled) return;
      if (_disposed || op.generation != _generation) {
        _discardStale(op);
        return;
      }
      _reads++;
      Uint8List bytes;
      try {
        bytes = await _source.load(record.assetPath);
      } catch (error) {
        if (op.settled) {
          _staleCompletions++;
          return;
        }
        if (_disposed || op.generation != _generation) {
          _discardStale(op);
          return;
        }
        _failedReads++;
        final failure = _libraryError(
          'read_failed',
          'Failed to read motion asset "${entry.path}" at '
              '"${record.assetPath}": $error',
          resourceId: entry.id,
          remediation:
              'Check the asset path and byte source, then retry '
              'acquire().',
        );
        if (attempt + 1 < attempts) continue;
        _failOperation(op, failure);
        return;
      }
      if (op.settled) {
        _staleCompletions++;
        return;
      }
      if (_disposed || op.generation != _generation) {
        _discardStale(op);
        return;
      }
      MotionClip clip;
      _scratchBytes += options.decoderScratchBytesPerClip;
      _peakDecoderScratchBytes = math.max(
        _peakDecoderScratchBytes,
        _scratchBytes,
      );
      try {
        clip = MotionClipCodec.decode(
          bytes,
          skeleton: skeleton,
          expectedEntry: entry,
        );
      } on SceneLocomotionException catch (error) {
        _failedDecodes++;
        _failOperation(op, error);
        return;
      } catch (error) {
        _failedDecodes++;
        _failOperation(
          op,
          _libraryError(
            'decode_failed',
            'Failed to decode motion asset "${entry.path}": $error',
            resourceId: entry.id,
            remediation:
                'Verify the payload was produced by MotionClipCodec '
                'for this skeleton.',
          ),
        );
        return;
      } finally {
        _scratchBytes -= options.decoderScratchBytesPerClip;
        if (_scratchBytes < 0) _scratchBytes = 0;
      }
      if (op.settled) {
        _staleCompletions++;
        return;
      }
      if (_disposed || op.generation != _generation) {
        _discardStale(op);
        return;
      }
      final decoded = _decodedBytes(clip);
      if (decoded > op.charge) {
        _inFlightBytes += decoded - op.charge;
        op.charge = decoded;
        _peakInFlightBytes = math.max(_peakInFlightBytes, _inFlightBytes);
      }
      if (options.deferPublication) {
        op.ready = clip;
      } else {
        _publish(op, clip);
      }
      return;
    }
  }

  /// Publish ready loads in request order at the start of a simulation step.
  /// Hits on existing residents need no publication. Failed reads, cancelled
  /// requests and invalidated generations never wait for the next tick.
  void publishPending() {
    if (_disposed || !options.deferPublication || _activeOps.isEmpty) return;
    for (final op in _activeOps.toList(growable: false)) {
      final clip = op.ready;
      if (clip == null || op.settled) continue;
      if (op.generation != _generation) {
        _discardStale(op);
        continue;
      }
      _publish(op, clip);
    }
  }

  // Codec 2 can expand substantially into the runtime's Float64 arrays.
  static int _decodedBytes(MotionClip clip) {
    var bytes = 0;
    for (final track in clip.tracks) {
      bytes += track.times.lengthInBytes + track.values.lengthInBytes;
    }
    for (final curve in clip.curves) {
      bytes += curve.times.lengthInBytes + curve.values.lengthInBytes;
    }
    if (clip.rootTrack case final root?) {
      bytes +=
          root.times.lengthInBytes +
          root.translations.lengthInBytes +
          root.rotations.lengthInBytes;
    }
    return bytes;
  }

  void _publish(_LoadOperation op, MotionClip clip) {
    final record = op.record;
    final entry = record.entry;
    if (!_makeRoomFor(op.charge)) {
      _pressureEvents++;
      final pinned = _pinnedBytes();
      _failOperation(
        op,
        _libraryError(
          'pressure',
          'Cannot publish motion clip "${entry.id}" (${op.charge} '
              'bytes): pinned clips occupy $pinned of the '
              '${options.maxResidentBytes} byte resident budget.',
          resourceId: entry.id,
          remediation:
              'Release inactive leases or raise '
              'MotionLibraryOptions.maxResidentBytes.',
        ),
      );
      return;
    }
    final waiters = _closeOperation(op);
    record.charge = op.charge;
    record.clip = clip;
    record.epoch++;
    record.lastAccess = ++_accessCounter;
    final epoch = record.epoch;
    var issued = 0;
    for (final waiter in waiters) {
      issued++;
      final lease = MotionClipLease._(this, record, epoch, clip, entry.id);
      if (waiter.cancel case final PlaybackLoad load) load._receive(lease);
      waiter.completer.complete(lease);
    }
    record.leaseCount += issued;
    _peakResidentBytes = math.max(_peakResidentBytes, _residentBytes());
  }

  /// Marks [op] settled, detaches it from accounting and returns its pending
  /// waiters with cancellation listeners removed and [waiter.settled] set.
  List<_Waiter> _closeOperation(_LoadOperation op) {
    if (op.settled) return const <_Waiter>[];
    op.settled = true;
    op.ready = null;
    _activeOps.remove(op);
    if (op.record.load == op) op.record.load = null;
    if (op.accounted) {
      op.accounted = false;
      _inFlightBytes -= op.charge;
      if (_inFlightBytes < 0) _inFlightBytes = 0;
    }
    final waiters = <_Waiter>[];
    for (final waiter in op.waiters) {
      if (waiter.settled) continue;
      waiter.settled = true;
      final onCancel = waiter.onCancel;
      if (onCancel != null) {
        waiter.cancel?._unlisten(onCancel);
        waiter.onCancel = null;
      }
      waiters.add(waiter);
    }
    op.waiters.clear();
    return waiters;
  }

  void _failOperation(_LoadOperation op, SceneLocomotionException exception) {
    final waiters = _closeOperation(op);
    for (final waiter in waiters) {
      waiter.completer.completeError(exception);
    }
  }

  void _discardStale(_LoadOperation op) {
    if (op.settled) {
      _staleCompletions++;
      return;
    }
    final waiters = _closeOperation(op);
    final error = _libraryError(
      _disposed ? 'disposed' : 'stale_generation',
      _disposed
          ? 'MotionLibrary was disposed while the request was pending.'
          : 'Motion load was invalidated by a library reset.',
      resourceId: op.record.entry.id,
      remediation: 'Retry the request in the current library state.',
    );
    for (final waiter in waiters) {
      waiter.completer.completeError(error);
    }
  }

  // ---------------------------------------------------------------------------
  // Leases, LRU eviction and budget pressure

  void _releaseLease(MotionClipLease lease) {
    if (_disposed) return;
    final record = lease._record;
    if (record.clip == null || record.epoch != lease._epoch) return;
    if (record.leaseCount <= 0) {
      record.leaseCount = 0;
      return;
    }
    record.leaseCount--;
    _evictToBudget();
  }

  int _residentBytes() {
    var total = 0;
    for (final record in _records.values) {
      if (record.clip != null) total += record.charge;
    }
    return total;
  }

  int _pinnedBytes() {
    var total = 0;
    for (final record in _records.values) {
      if (record.clip != null && record.leaseCount > 0) {
        total += record.charge;
      }
    }
    return total;
  }

  /// Evicts unpinned least-recently-used residents until [incomingBytes] fits
  /// the resident budget. Returns false when pinned content leaves no room.
  ///
  // ponytail: O(n) LRU scan over manifest records; replace with a linked
  // resident index if catalogs grow beyond a few thousand loaded clips.
  bool _makeRoomFor(int incomingBytes) {
    var excess = _residentBytes() + incomingBytes - options.maxResidentBytes;
    if (excess <= 0) return true;
    // A request that cannot possibly fit must not flush healthy residents.
    if (incomingBytes > options.maxResidentBytes - _pinnedBytes()) return false;
    while (excess > 0) {
      final victim = _pickEvictionCandidate();
      if (victim == null) return false;
      excess -= victim.charge;
      _evict(victim);
    }
    return true;
  }

  void _evictToBudget() {
    while (_residentBytes() > options.maxResidentBytes) {
      final victim = _pickEvictionCandidate();
      if (victim == null) return;
      _evict(victim);
    }
  }

  _ClipRecord? _pickEvictionCandidate() {
    _ClipRecord? candidate;
    for (final record in _records.values) {
      if (record.clip == null || record.leaseCount > 0) continue;
      if (candidate == null || record.lastAccess < candidate.lastAccess) {
        candidate = record;
      }
    }
    return candidate;
  }

  void _evict(_ClipRecord record) {
    record.clip = null;
    record.epoch++;
    record.lastAccess = 0;
    _evictions++;
  }

  static void _validateOptions(MotionLibraryOptions options) {
    if (options.maxResidentBytes <= 0) {
      throw _libraryError(
        'invalid_options',
        'maxResidentBytes must be positive.',
        fieldPath: 'options.maxResidentBytes',
      );
    }
    if (options.decoderScratchBytesPerClip < 0) {
      throw _libraryError(
        'invalid_options',
        'decoderScratchBytesPerClip must not be negative.',
        fieldPath: 'options.decoderScratchBytesPerClip',
      );
    }
    if (options.readRetries < 0) {
      throw _libraryError(
        'invalid_options',
        'readRetries must not be negative.',
        fieldPath: 'options.readRetries',
      );
    }
  }
}

SceneLocomotionException _libraryError(
  String code,
  String message, {
  String? resourceId,
  String? fieldPath,
  String? remediation,
}) {
  return SceneLocomotionException(<Diagnostic>[
    Diagnostic(
      stage: 'library',
      code: code,
      severity: DiagnosticSeverity.error,
      message: message,
      resourceId: resourceId,
      fieldPath: fieldPath,
      remediation: remediation,
    ),
  ], message: message);
}

SceneLocomotionException _cancelledError(String resourceId) {
  return _libraryError(
    'cancelled',
    'Motion request for "$resourceId" was cancelled.',
    resourceId: resourceId,
  );
}

final class _ClipRecord {
  _ClipRecord({
    required this.entry,
    required this.assetPath,
    required this.aliases,
    required this.tags,
  });

  final MotionClipEntry entry;
  final String assetPath;
  final List<String> aliases;
  final List<String> tags;

  MotionClip? clip;
  int charge = 0;
  int leaseCount = 0;
  int lastAccess = 0;
  int epoch = 0;
  _LoadOperation? load;
}

final class _Waiter {
  _Waiter(this.completer, this.cancel, this.clipId);

  final Completer<MotionClipLease> completer;
  final MotionLoadCancellation? cancel;
  final String clipId;
  void Function()? onCancel;
  bool settled = false;
}

final class _LoadOperation {
  _LoadOperation(this.record, this.generation)
    : charge = record.entry.byteLength;

  int charge;

  final _ClipRecord record;
  final int generation;
  MotionClip? ready;
  final List<_Waiter> waiters = <_Waiter>[];
  bool settled = false;
  bool accounted = false;
}
