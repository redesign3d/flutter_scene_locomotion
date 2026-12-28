/// Production import pipeline for `flutter_scene_locomotion:import`.
///
/// Discovers supported sources, imports them with the real format modules,
/// normalizes the rig and each take, applies per-clip trim/loop/root/contact
/// policies, compresses payloads and publishes a complete motion library from
/// a staging directory.
///
/// `ImportRunner.run` is the entry point used by `bin/import.dart` and by
/// tests. It never publishes partial results: any failed required take or
/// strict-mode warning leaves the previous output directory untouched.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../animation/motion_clip.dart';
import '../core/diagnostics.dart';
import '../serialization/motion_clip_codec.dart';
import '../serialization/motion_hash.dart';
import '../serialization/motion_json.dart';
import '../serialization/motion_manifest.dart';
import '../skeleton/skeleton_definition.dart';
import 'bvh_parser.dart';
import 'compress.dart';
import 'contact_detector.dart';
import 'fbx_bridge.dart';
import 'gltf_parser.dart';
import 'import_cache.dart';
import 'import_config.dart';
import 'import_paths.dart';
import 'import_report.dart';
import 'loop_repair.dart';
import 'normalize.dart';
import 'root_motion.dart';
import 'source_model.dart';

/// Output relative paths fixed by the import layout.
const String importCharacterGlbFileName = 'character.glb';
const String importSkeletonJsonFileName = 'skeleton.json';
const String importLibraryJsonFileName = 'library.json';
const String importReportFileName = 'import-report.json';

/// Supported animation source extensions mapped to formats.
const Map<String, SourceFormat> supportedAnimationExtensions =
    <String, SourceFormat>{
      '.fbx': SourceFormat.fbx,
      '.glb': SourceFormat.glb,
      '.gltf': SourceFormat.gltf,
      '.bvh': SourceFormat.bvh,
    };

/// Cooperative cancellation token for [ImportRunner.run] and CLI runs.
///
/// Calling [cancel] requests cancellation; the running import stops at the
/// next safe boundary, cleans up any staging directory and leaves previous
/// outputs byte-identical. The token exposes [whenCancelled] for external
/// tools such as the Blender bridge.
final class ImportCancelToken {
  bool _cancelled = false;
  final Completer<void> _completer = Completer<void>();

  bool get isCancelled => _cancelled;

  Future<void> get whenCancelled => _completer.future;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    if (!_completer.isCompleted) _completer.complete();
  }
}

/// Entry point for the authoring pipeline.
final class ImportRunner {
  ImportRunner._();

  /// Runs the import described by [config].
  ///
  /// Returns an [ImportRunResult] whose `exitCode` is `0` on success, `1` on
  /// any source/take/publish failure or cancellation. Dry runs never write
  /// files. When [cancel] is cancelled mid-run, outputs remain untouched and
  /// staging directories are cleaned; the report carries `import.cancelled`.
  static Future<ImportRunResult> run(
    ImportConfig config, {
    ImportCancelToken? cancel,
  }) async {
    final context = _RunContext(config, cancel);
    try {
      await context.execute();
      return context.result();
    } on SceneLocomotionException catch (error) {
      context.addTopLevelDiagnostics(error.diagnostics);
      context.failed = true;
      return context.result();
    } on FileSystemException catch (error) {
      context.addTopLevelDiagnostic(
        Diagnostic(
          stage: 'import',
          code: 'import.filesystem_error',
          severity: DiagnosticSeverity.error,
          message: error.message.isEmpty ? error.toString() : error.message,
          fieldPath: error.path,
        ),
      );
      context.failed = true;
      return context.result();
    }
  }
}

final class _RunContext {
  _RunContext(this.config, [this._cancelToken]);

  final ImportConfig config;
  final ImportCancelToken? _cancelToken;
  final List<Diagnostic> diagnostics = <Diagnostic>[];
  final Map<String, Object?> toolVersions = <String, Object?>{};
  final List<_SourceState> sourceStates = <_SourceState>[];
  final Map<String, _SourceState> _sourceStatesByPath =
      <String, _SourceState>{};
  final List<ImportTakeReport> takeReports = <ImportTakeReport>[];
  final List<ImportOutputArtifact> outputs = <ImportOutputArtifact>[];
  final Map<String, Object?> skeletonSummary = <String, Object?>{};
  final List<_TakeArtifact> _artifacts = <_TakeArtifact>[];
  ImportCache _previousCache = ImportCache();
  final ImportCache _newCache = ImportCache();
  final Map<String, String> _fileHashes = <String, String>{};
  final Map<String, Map<String, String>> _referencedHashes =
      <String, Map<String, String>>{};
  final Map<String, Map<String, Object?>> _newSourceRecords =
      <String, Map<String, Object?>>{};
  final Map<String, Map<String, Object?>> _carriedSourceRecords =
      <String, Map<String, Object?>>{};
  final Set<String> _retainedPaths = <String>{};
  Map<String, String>? _converterVersionsCache;
  List<_TakeReportBuilder> _planned = const <_TakeReportBuilder>[];
  bool _skeletonFromCache = false;
  Uint8List? _characterBytes;
  Uint8List? _skeletonJsonBytes;
  bool failed = false;
  bool _dryRun = false;

  SourceAsset? _skeletonAsset;
  NormalizedSkeleton? _normalizedSkeleton;
  _SourceState? _skeletonState;
  bool _blenderChecked = false;
  Object? _blenderFailure;

  bool get _isCancelled => _cancelToken?.isCancelled ?? false;

  void _checkCancelled() {
    if (!_isCancelled) return;
    throw SceneLocomotionException(<Diagnostic>[
      const Diagnostic(
        stage: 'import',
        code: 'import.cancelled',
        severity: DiagnosticSeverity.error,
        message:
            'Import was cancelled; previous outputs were left untouched and '
            'staging was cleaned.',
      ),
    ], message: 'Import cancelled.');
  }

  void addTopLevelDiagnostic(Diagnostic diagnostic) {
    diagnostics.add(diagnostic);
    if (diagnostic.severity == DiagnosticSeverity.error) failed = true;
  }

  void addTopLevelDiagnostics(Iterable<Diagnostic> list) {
    for (final diagnostic in list) {
      addTopLevelDiagnostic(diagnostic);
    }
  }

  void _applyStrictTo(List<Diagnostic> list) {
    if (!config.strict) return;
    final warnings = list
        .where(
          (diagnostic) => diagnostic.severity == DiagnosticSeverity.warning,
        )
        .toList();
    for (final warning in warnings) {
      list.add(
        Diagnostic(
          stage: 'import',
          code: 'import.strict_warning',
          severity: DiagnosticSeverity.error,
          message:
              'Strict mode promoted warning ${warning.stage}/${warning.code}: '
              '${warning.message}',
          resourceId: warning.resourceId,
          nodeId: warning.nodeId,
          fieldPath: warning.fieldPath,
          remediation: 'Resolve the warning or disable strict mode.',
        ),
      );
    }
  }

  void _applyStrict() {
    _applyStrictTo(diagnostics);
    for (final state in sourceStates) {
      _applyStrictTo(state.diagnostics);
    }
    for (final take in takeReports) {
      _applyStrictTo(take.diagnostics);
    }
  }

  // ---------------------------------------------------------------------------
  // Import cache support

  /// Stable logical source identity independent of the checkout/temp root:
  /// the path relative to the configuration file directory when a config file
  /// was used, otherwise the source basename.
  String _sourceIdentity(String path) {
    final normalized = importNormalizePath(path);
    final configPath = config.configPath;
    if (configPath != null && configPath.isNotEmpty) {
      final relative = importRelativePath(
        importPathDirname(importNormalizePath(configPath)),
        normalized,
      );
      if (relative.isNotEmpty &&
          !relative.startsWith('../') &&
          relative != '..') {
        return relative;
      }
      return relative.isEmpty ? importPathBasename(normalized) : relative;
    }
    return importPathBasename(normalized);
  }

  String _sourceRecordKey(String path, SourceFormat format) =>
      '${_sourceIdentity(path)}|${format.name}|${_hashFile(path)}';

  String _hashFile(String path) =>
      _fileHashes[path] ??= importFileSha256Hex(path);

  Map<String, String> _referencedFilesFor(String path, SourceFormat format) {
    return _referencedHashes.putIfAbsent(path, () {
      if (format != SourceFormat.gltf) return const <String, String>{};
      try {
        final decoded = jsonDecode(File(path).readAsStringSync());
        if (decoded is! Map) return const <String, String>{};
        final buffers = decoded['buffers'];
        if (buffers is! List) return const <String, String>{};
        final directory = importPathDirname(path);
        final hashes = <String, String>{};
        for (final buffer in buffers) {
          if (buffer is! Map) continue;
          final uri = buffer['uri'];
          if (uri is! String || uri.isEmpty || uri.startsWith('data:')) {
            continue;
          }
          final parsed = Uri.tryParse(uri);
          if (parsed == null ||
              parsed.hasScheme ||
              parsed.hasAuthority ||
              parsed.hasQuery ||
              parsed.hasFragment) {
            continue;
          }
          final resolved = importJoinPath(directory, parsed.toFilePath());
          if (File(resolved).existsSync()) {
            hashes[uri] = _hashFile(resolved);
          }
        }
        return Map<String, String>.unmodifiable(hashes);
      } catch (_) {
        return const <String, String>{};
      }
    });
  }

  Map<String, String> _converterVersions() {
    final cached = _converterVersionsCache;
    if (cached != null) return cached;
    final versions = <String, String>{
      'importConfigSchema': '$importConfigSchemaVersion',
      'importCacheSchema': '$importCacheSchemaVersion',
      'gltfParser': '1',
      'bvhParser': '2',
      'fbxBridge': '2',
      'skeletonNormalizer': '2',
      'rootMotion': '1',
      'loopRepair': '1',
      'contactDetector': '2',
      'compressor': '1',
    };
    if (_hasFbxSources()) {
      versions['blenderExecutable'] = config.blenderExecutable ?? 'auto';
      final info = toolVersions['blender'];
      versions['blenderVersion'] = info is Map && info['version'] is String
          ? info['version']! as String
          : 'unavailable';
    }
    _converterVersionsCache = Map<String, String>.unmodifiable(versions);
    return _converterVersionsCache!;
  }

  String _parserVersionFor(SourceFormat format) {
    final versions = _converterVersions();
    return switch (format) {
      SourceFormat.glb || SourceFormat.gltf => versions['gltfParser']!,
      SourceFormat.bvh => versions['bvhParser']!,
      SourceFormat.fbx => versions['fbxBridge']!,
    };
  }

  Map<String, Object?> _rigMaterial({String? fingerprint}) => <String, Object?>{
    'profile': config.profile,
    'skeletonIdentity': _sourceIdentity(config.skeletonPath),
    'skeletonSource': _hashFile(config.skeletonPath),
    'sourceRigOverrides': Map<String, String>.from(config.sourceRigOverrides),
    if (config.basis != null) 'basis': config.basis!.toJson(),
    'fingerprint': ?fingerprint,
  };

  ImportDependencyKey _skeletonDependencies({String artifact = 'skeleton'}) =>
      ImportDependencyKey(
        source: <String, String>{
          _sourceIdentity(config.skeletonPath): _hashFile(config.skeletonPath),
        },
        referencedFiles: _referencedFilesFor(
          config.skeletonPath,
          _formatForPath(config.skeletonPath) ?? SourceFormat.glb,
        ),
        rig: _rigMaterial(),
        converterVersions: _converterVersions(),
        settings: <String, Object?>{
          'artifact': artifact,
          'profile': config.profile,
          'sourceRigOverrides': Map<String, String>.from(
            config.sourceRigOverrides,
          ),
          if (config.basis != null) 'basis': config.basis!.toJson(),
        },
      );

  ImportDependencyKey _characterDependencies() =>
      _skeletonDependencies(artifact: 'character');

  ImportDependencyKey _clipDependencies(_TakeReportBuilder entry) {
    final rig = _rigMaterial(
      fingerprint: _normalizedSkeleton?.definition.fingerprint,
    );
    final override = entry.override;
    final contactConfig =
        override?.contactPolicy ?? const ImportContactPolicyConfig();
    final sidecars = <String, String>{};
    if (contactConfig.enabled && contactConfig.overrides.isNotEmpty) {
      sidecars['contactOverride'] = motionSha256Hex(
        utf8.encode(canonicalMotionJsonEncode(contactConfig.overrides)),
      );
    }
    final sourceIdentity = _sourceIdentity(entry.sourcePath);
    final takeDigest = entry.takeDigest.isNotEmpty
        ? entry.takeDigest
        : importTakeContentSha256(
            entry.take,
            referenceSkeleton:
                entry.take.sourceSkeleton ?? entry.asset!.skeleton,
            format: entry.state.format.name,
          );
    final settings = <String, Object?>{
      ...entry.settings,
      'clipId': entry.clipId,
    };
    if (settings.containsKey('source')) {
      settings['source'] = sourceIdentity;
    }
    return ImportDependencyKey(
      source: <String, String>{sourceIdentity: takeDigest},
      referencedFiles: _referencedFilesFor(
        entry.sourcePath,
        entry.state.format,
      ),
      rig: rig,
      converterVersions: _converterVersions(),
      settings: settings,
      sidecars: sidecars,
    );
  }

  List<Diagnostic> _decodeDiagnostics(Object? raw) {
    if (raw is! List) return const <Diagnostic>[];
    final out = <Diagnostic>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final map = item.cast<String, Object?>();
      final stage = map['stage'];
      final code = map['code'];
      final message = map['message'];
      if (stage is! String || code is! String || message is! String) continue;
      var severity = DiagnosticSeverity.error;
      final rawSeverity = map['severity'];
      if (rawSeverity is String) {
        for (final candidate in DiagnosticSeverity.values) {
          if (candidate.name == rawSeverity) severity = candidate;
        }
      }
      out.add(
        Diagnostic(
          stage: stage,
          code: code,
          severity: severity,
          message: message,
          resourceId: map['resourceId'] is String
              ? map['resourceId']! as String
              : null,
          nodeId: map['nodeId'] is String ? map['nodeId']! as String : null,
          fieldPath: map['fieldPath'] is String
              ? map['fieldPath']! as String
              : null,
          remediation: map['remediation'] is String
              ? map['remediation']! as String
              : null,
        ),
      );
    }
    return out;
  }

  List<double>? _doubleList(Object? raw) {
    if (raw is! List) return null;
    final out = <double>[];
    for (final item in raw) {
      if (item is! num) return null;
      out.add(item.toDouble());
    }
    return out;
  }

  Map<String, Object?>? _cachedSourceRecord(String path, SourceFormat format) {
    if (_dryRun) return null;
    final sourceIndex = _previousCache.metadata['sourceIndex'];
    if (sourceIndex is! Map) return null;
    final raw = sourceIndex[_sourceRecordKey(path, format)];
    if (raw is! Map) return null;
    final record = raw.cast<String, Object?>();
    if (record['sourceHash'] != _hashFile(path)) return null;
    if (record['format'] != format.name) return null;
    if (record['parserVersion'] != _parserVersionFor(format)) return null;
    if (record['takes'] is! List) return null;
    return record;
  }

  Map<String, String> _takeDigestsFromRecord(Map<String, Object?> record) {
    final out = <String, String>{};
    for (final raw in record['takes']! as List) {
      if (raw is! Map) continue;
      final map = raw.cast<String, Object?>();
      final id = map['id'];
      final digest = map['digest'];
      if (id is String && digest is String && digest.isNotEmpty) {
        out[id] = digest;
      }
    }
    return out;
  }

  void _applySourceRecord(_SourceState state, Map<String, Object?> record) {
    state.surrogateTakes = _surrogateTakes(record);
    state.cachedTakeDigests = _takeDigestsFromRecord(record);
    _carriedSourceRecords[_sourceRecordKey(state.path, state.format)] = record;
  }

  String _takeDigestFor(_SourceState state, SourceTake take) {
    final asset = state.asset;
    if (asset != null) {
      return importTakeContentSha256(
        take,
        referenceSkeleton: take.sourceSkeleton ?? asset.skeleton,
        format: state.format.name,
      );
    }
    return state.cachedTakeDigests?[take.id] ?? '';
  }

  List<SourceTake> _surrogateTakes(Map<String, Object?> record) {
    final out = <SourceTake>[];
    for (final raw in record['takes']! as List) {
      if (raw is! Map) continue;
      final map = raw.cast<String, Object?>();
      final id = map['id'];
      final name = map['name'];
      if (id is! String || name is! String) continue;
      final duration = map['duration'];
      final fps = map['sourceFps'];
      final frames = map['frameCount'];
      out.add(
        SourceTake(
          id: id,
          name: name,
          duration: duration is num ? duration.toDouble() : 0.0,
          sourceFps: fps is num ? fps.toDouble() : 0,
          frameCount: frames is int ? frames : 0,
        ),
      );
    }
    return out;
  }

  void _recordSource(
    String path,
    SourceFormat format,
    List<SourceTake> takes,
    SourceSkeleton referenceSkeleton,
  ) {
    _newSourceRecords[_sourceRecordKey(path, format)] = <String, Object?>{
      'sourceHash': _hashFile(path),
      'format': format.name,
      'parserVersion': _parserVersionFor(format),
      'takes': <Object?>[
        for (final take in takes)
          <String, Object?>{
            'id': take.id,
            'name': take.name,
            'duration': take.duration,
            'sourceFps': take.sourceFps,
            'frameCount': take.frameCount,
            'digest': importTakeContentSha256(
              take,
              referenceSkeleton: take.sourceSkeleton ?? referenceSkeleton,
              format: format.name,
            ),
          },
      ],
    };
  }

  SourceTake? _matchTake(List<SourceTake> takes, String id, String name) {
    for (final take in takes) {
      if (take.id == id) return take;
    }
    for (final take in takes) {
      if (take.name == name) return take;
    }
    return null;
  }

  bool _tryReuseSkeleton(
    _SourceState skeletonState,
    SourceFormat skeletonFormat,
  ) {
    if (_dryRun) return false;
    final output = importNormalizePath(config.outputDirectory);
    final skeletonLookup = _previousCache.lookup(
      outputDirectory: output,
      kind: ImportArtifactKind.skeleton,
      id: 'skeleton',
      dependencies: _skeletonDependencies(),
      force: config.force,
    );
    if (!skeletonLookup.isHit) return false;
    final characterLookup = _previousCache.lookup(
      outputDirectory: output,
      kind: ImportArtifactKind.character,
      id: 'character',
      dependencies: _characterDependencies(),
      force: config.force,
    );
    if (!characterLookup.isHit) return false;
    final record = _cachedSourceRecord(config.skeletonPath, skeletonFormat);
    if (record == null) return false;
    final skeletonArtifact = skeletonLookup.artifact!;
    try {
      final skeletonBytes = File(
        '$output/$importSkeletonJsonFileName',
      ).readAsBytesSync();
      final decoded = jsonDecode(utf8.decode(skeletonBytes));
      if (decoded is! Map) return false;
      final definition = SkeletonDefinition.fromJson(
        decoded.cast<String, Object?>(),
      );
      final rawNorm = skeletonArtifact.metadata['normalization'];
      if (rawNorm is! Map) return false;
      final norm = rawNorm.cast<String, Object?>();
      final rawBasis = norm['sourceBasis'];
      final rawJointMap = norm['sourceJointIdToRuntimeId'];
      final rawMeta = norm['metadata'];
      final basisMatrix = _doubleList(norm['basisMatrix']);
      final inverseBasisMatrix = _doubleList(norm['inverseBasisMatrix']);
      if (rawBasis is! Map ||
          rawJointMap is! Map ||
          rawMeta is! Map ||
          basisMatrix == null ||
          inverseBasisMatrix == null) {
        return false;
      }
      final normalized = NormalizedSkeleton(
        definition: definition,
        sourceBasis: SourceBasis.fromJson(rawBasis.cast<String, Object?>()),
        basisMatrix: List<double>.unmodifiable(basisMatrix),
        inverseBasisMatrix: List<double>.unmodifiable(inverseBasisMatrix),
        sourceJointIdToRuntimeId: rawJointMap.cast<String, String>(),
        diagnostics: _decodeDiagnostics(norm['diagnostics']),
        metadata: rawMeta.cast<String, Object?>(),
      );
      final diagnostics = _decodeDiagnostics(
        skeletonArtifact.metadata['diagnostics'],
      );
      final summary = skeletonArtifact.metadata['skeletonSummary'];
      _normalizedSkeleton = normalized;
      if (summary is Map) {
        skeletonSummary.addAll(summary.cast<String, Object?>());
      }
      skeletonState.diagnostics.addAll(diagnostics);
      _applySourceRecord(skeletonState, record);
      skeletonSummary['source'] = config.skeletonPath;
      if (skeletonFormat == SourceFormat.fbx &&
          !skeletonSummary.containsKey('targetSource')) {
        skeletonSummary['targetSource'] = 'character.glb';
      }
      _newCache.put(skeletonArtifact);
      _newCache.put(characterLookup.artifact!);
      _retainedPaths.add(importSkeletonJsonFileName);
      _retainedPaths.add(importCharacterGlbFileName);
      _skeletonFromCache = true;
      return true;
    } catch (_) {
      return false;
    }
  }

  void _registerSkeletonArtifacts(
    NormalizedSkeleton normalized,
    _SourceState skeletonState,
  ) {
    final characterBytes = _skeletonAsset?.characterGlbBytes;
    if (characterBytes == null) return;
    final skeletonJson = Uint8List.fromList(
      utf8.encode(canonicalMotionJsonEncode(normalized.definition.toJson())),
    );
    _skeletonJsonBytes = skeletonJson;
    _characterBytes = characterBytes;
    _newCache.put(
      ImportCacheArtifact(
        kind: ImportArtifactKind.skeleton,
        id: 'skeleton',
        path: importSkeletonJsonFileName,
        contentHash: motionSha256Hex(skeletonJson),
        byteLength: skeletonJson.length,
        dependencies: _skeletonDependencies(),
        metadata: <String, Object?>{
          // Cache-facing metadata is path-independent; absolute provenance
          // stays in the report (re-attached on cache reuse).
          'skeletonSummary': Map<String, Object?>.from(skeletonSummary)
            ..remove('source'),
          'normalization': <String, Object?>{
            'sourceBasis': normalized.sourceBasis.toJson(),
            'basisMatrix': List<double>.of(normalized.basisMatrix),
            'inverseBasisMatrix': List<double>.of(
              normalized.inverseBasisMatrix,
            ),
            'sourceJointIdToRuntimeId': Map<String, String>.from(
              normalized.sourceJointIdToRuntimeId,
            ),
            'diagnostics': <Object?>[
              for (final diagnostic in normalized.diagnostics)
                diagnostic.toJson(),
            ],
            'metadata': normalized.metadata,
          },
          'diagnostics': <Object?>[
            for (final diagnostic in skeletonState.diagnostics)
              diagnostic.toJson(),
          ],
        },
      ),
    );
    _newCache.put(
      ImportCacheArtifact(
        kind: ImportArtifactKind.character,
        id: 'character',
        path: importCharacterGlbFileName,
        contentHash: motionSha256Hex(characterBytes),
        byteLength: characterBytes.length,
        dependencies: _characterDependencies(),
        metadata: <String, Object?>{
          'name': _skeletonAsset?.characterGlbName ?? 'character',
        },
      ),
    );
  }

  String _cacheFilePath(String output) => importCacheFilePath(output);

  // The cache can outlive an output directory. Neither a cached filename
  // nor a path from another tool's manifest grants ownership of a user file.
  Set<String> _obsoleteClips(String output, Set<String> current) {
    final manifestFile = File('$output/$importLibraryJsonFileName');
    if (!manifestFile.existsSync()) return const {};
    final MotionManifest previous;
    try {
      previous = MotionManifest.fromJsonString(manifestFile.readAsStringSync());
    } on SceneLocomotionException {
      return const {};
    }
    final generator = previous.metadata['generator'];
    if (generator != 'flutter_scene_locomotion:import' &&
        generator != 'scene_locomotion:import') {
      return const {};
    }
    final obsolete = <String>{};
    for (final entry in previous.clips) {
      if (current.contains(entry.path) ||
          !isValidClipId(entry.id) ||
          entry.path != 'clips/${entry.id}.motion') {
        continue;
      }
      _validateGeneratedPath(output, entry.path, expectDirectory: false);
      final file = File(importJoinPath(output, entry.path));
      if (!file.existsSync() || file.lengthSync() != entry.byteLength) continue;
      try {
        final info = MotionClipCodec.inspect(file.readAsBytesSync());
        if (info['id'] == entry.id && info['contentId'] == entry.contentId) {
          obsolete.add(entry.path);
        }
      } on SceneLocomotionException {
        // The user replaced the former output. Leave the file alone.
      }
    }
    return obsolete;
  }

  Future<bool> _ensureSourceAsset(_TakeReportBuilder entry) async {
    final state = entry.state;
    if (state.asset != null) return true;
    try {
      final asset = await _importSourceAsset(
        path: state.path,
        format: state.format,
        isSkeleton: false,
      );
      state.asset = asset;
      state.surrogateTakes = null;
      state.cachedTakeDigests = null;
      if (!_dryRun) {
        _recordSource(state.path, state.format, asset.takes, asset.skeleton);
      }
      for (final planned in _planned.where(
        (candidate) => identical(candidate.state, state),
      )) {
        final real = _matchTake(
          asset.takes,
          planned.take.id,
          planned.take.name,
        );
        if (real != null) {
          planned.asset = asset;
          planned.take = real;
          planned.takeDigest = importTakeContentSha256(
            real,
            referenceSkeleton: real.sourceSkeleton ?? asset.skeleton,
            format: state.format.name,
          );
        }
      }
      return true;
    } on SceneLocomotionException catch (error) {
      state.failed = true;
      state.diagnostics.addAll(error.diagnostics);
      entry.diagnostics.addAll(error.diagnostics);
      return false;
    } catch (error) {
      state.failed = true;
      final diagnostic = _unexpectedError(state.path, error);
      state.diagnostics.add(diagnostic);
      entry.diagnostics.add(diagnostic);
      return false;
    }
  }

  bool _applyCachedClip(
    _TakeReportBuilder entry,
    ImportCacheArtifact artifact,
  ) {
    final meta = artifact.metadata;
    final manifestEntry = meta['manifestEntry'];
    final report = meta['report'];
    final settings = meta['settings'];
    final contentId = meta['contentId'];
    if (manifestEntry is! Map ||
        report is! Map ||
        settings is! Map ||
        contentId is! String) {
      return false;
    }
    final reportMap = report.cast<String, Object?>();
    entry.effectiveSettings = settings.cast<String, Object?>();
    entry.classification = reportMap['classification'] is String
        ? reportMap['classification']! as String
        : null;
    entry.mappingConfidence = reportMap['mappingConfidence'] is num
        ? (reportMap['mappingConfidence']! as num).toDouble()
        : null;
    entry.durationSeconds = reportMap['durationSeconds'] is num
        ? (reportMap['durationSeconds']! as num).toDouble()
        : null;
    entry.sourceFps = reportMap['sourceFps'] is num
        ? (reportMap['sourceFps']! as num).toDouble()
        : null;
    entry.frameCount = reportMap['frameCount'] is int
        ? reportMap['frameCount']! as int
        : null;
    final reportMeta = reportMap['metadata'];
    if (reportMeta is Map) {
      entry.metadata = reportMeta.cast<String, Object?>();
    }
    entry.diagnostics.addAll(_decodeDiagnostics(meta['diagnostics']));
    _applyStrictTo(entry.diagnostics);
    entry.failed = entry.diagnostics.any(
      (diagnostic) => diagnostic.severity == DiagnosticSeverity.error,
    );
    if (entry.failed) {
      takeReports.add(entry.toReport('failed'));
      return true;
    }
    _artifacts.add(
      _TakeArtifact(
        clipId: entry.clipId,
        outputPath: artifact.path,
        contentId: contentId,
        byteLength: artifact.byteLength,
        sha256: artifact.contentHash,
        duration:
            artifact.duration ??
            (reportMap['durationSeconds'] as num?)?.toDouble() ??
            0.0,
        entryMetadata: manifestEntry.cast<String, Object?>(),
        payload: null,
      ),
    );
    _newCache.put(artifact);
    _retainedPaths.add(artifact.path);
    takeReports.add(entry.toReport('succeeded', output: null));
    return true;
  }

  Future<NormalizedSkeleton> _normalizeTargetSkeleton(
    SourceAsset skeletonAsset,
    SourceFormat skeletonFormat,
  ) async {
    if (skeletonFormat != SourceFormat.fbx) {
      return SkeletonNormalizer.normalizeSkeleton(
        source: skeletonAsset.skeleton,
        basis: skeletonAsset.basis,
        profile: config.profile,
        explicitMapping: config.sourceRigOverrides,
      );
    }
    final bytes = skeletonAsset.characterGlbBytes;
    if (bytes == null) {
      return SkeletonNormalizer.normalizeSkeleton(
        source: skeletonAsset.skeleton,
        basis: skeletonAsset.basis,
        profile: config.profile,
        explicitMapping: config.sourceRigOverrides,
      );
    }
    // FBX exports character.glb with Y-up GLB node hierarchy/local rest. The
    // target skeleton must match that exported GLB exactly so
    // FlutterSceneBinding can resolve paths and rest without overrides.
    final characterAsset = await GltfImporter.parseBytes(
      Uint8List.fromList(bytes),
      options: GltfImportOptions(
        sourceId: importPathBasename(config.skeletonPath),
        basis: SourceBasis.runtime,
        includeCharacterBytes: false,
      ),
    );
    final normalized = SkeletonNormalizer.normalizeSkeleton(
      source: characterAsset.skeleton,
      basis: SourceBasis.runtime,
      profile: config.profile,
      explicitMapping: config.sourceRigOverrides,
    );
    return _rewireTargetFromCharacterGlb(
      skeletonAsset.skeleton,
      characterAsset.skeleton,
      normalized,
    );
  }

  NormalizedSkeleton _rewireTargetFromCharacterGlb(
    SourceSkeleton fbxSkeleton,
    SourceSkeleton glbSkeleton,
    NormalizedSkeleton normalized,
  ) {
    final glbById = <String, SourceJoint>{
      for (final joint in glbSkeleton.joints) joint.id: joint,
    };
    final candidates = <_TargetCandidate>[];
    for (final entry in normalized.sourceJointIdToRuntimeId.entries) {
      final glb = glbById[entry.key];
      final targetIndex = normalized.definition.indexOfId(entry.value);
      if (glb == null || targetIndex == null) continue;
      candidates.add(
        _TargetCandidate(
          glb: glb,
          targetId: entry.value,
          targetIndex: targetIndex,
        ),
      );
    }
    String stripNamespace(String value) =>
        value.replaceFirst(RegExp(r'^mixamorig\d*:'), '');
    String matchName(String value) => stripNamespace(value).toLowerCase();

    _TargetCandidate? matchFbxJoint(SourceJoint fbx) {
      for (final candidate in candidates) {
        if (candidate.targetId == fbx.id) return candidate;
      }
      final byExactName = candidates
          .where((candidate) => candidate.glb.name == fbx.name)
          .toList();
      if (byExactName.length == 1) return byExactName.first;
      final rawName = fbx.metadata['rawName'];
      if (rawName is String) {
        final byRaw = candidates
            .where((candidate) => candidate.glb.name == rawName)
            .toList();
        if (byRaw.length == 1) return byRaw.first;
      }
      final fbxName = matchName(fbx.name);
      final byStrippedName = candidates
          .where((candidate) => matchName(candidate.glb.name) == fbxName)
          .toList();
      if (byStrippedName.length == 1) return byStrippedName.first;
      final fbxId = matchName(fbx.id);
      final byStrippedId = candidates
          .where(
            (candidate) =>
                matchName(candidate.glb.name) == fbxId ||
                matchName(candidate.targetId) == fbxId,
          )
          .toList();
      if (byStrippedId.length == 1) return byStrippedId.first;
      return null;
    }

    final fbxMatches = <SourceJoint, _TargetCandidate>{};
    final keptTargetIds = <String>{};
    for (final fbxJoint in fbxSkeleton.joints) {
      final match = matchFbxJoint(fbxJoint);
      if (match == null) continue;
      fbxMatches[fbxJoint] = match;
      keptTargetIds.add(match.targetId);
    }
    final keepIndices = <int>{};
    if (keptTargetIds.isEmpty) {
      for (var i = 0; i < normalized.definition.jointCount; i++) {
        keepIndices.add(i);
      }
    } else {
      for (final targetId in keptTargetIds) {
        final index = normalized.definition.indexOfId(targetId);
        if (index != null) keepIndices.add(index);
      }
    }
    final targetIdToGlbPath = <String, String>{
      for (final candidate in candidates)
        candidate.targetId: candidate.glb.path,
    };
    final inputs = <SkeletonJointInput>[];
    for (var i = 0; i < normalized.definition.jointCount; i++) {
      if (!keepIndices.contains(i)) continue;
      final joint = normalized.definition[i];
      var parent = joint.parent;
      while (parent >= 0 && !keepIndices.contains(parent)) {
        parent = normalized.definition[parent].parent;
      }
      inputs.add(
        SkeletonJointInput(
          id: joint.id,
          name: joint.name,
          path: targetIdToGlbPath[joint.id] ?? joint.path,
          parentId: parent < 0 ? null : normalized.definition[parent].id,
          restTranslation: joint.restTranslation,
          restRotation: joint.restRotation,
          restScale: joint.restScale,
          tags: joint.tags,
        ),
      );
    }
    final palettes = <SkinPaletteInput>[];
    for (final palette in normalized.definition.skinPalettes) {
      final jointIds = <String>[];
      final matrices = <List<double>>[];
      for (var k = 0; k < palette.jointIndices.length; k++) {
        final index = palette.jointIndices[k];
        if (!keepIndices.contains(index)) continue;
        jointIds.add(normalized.definition[index].id);
        matrices.add(palette.inverseBindMatrices[k]);
      }
      if (jointIds.isNotEmpty) {
        palettes.add(
          SkinPaletteInput(
            name: palette.name,
            jointIds: jointIds,
            inverseBindMatrices: matrices,
          ),
        );
      }
    }
    final definition = SkeletonDefinition.build(
      joints: inputs,
      skinPalettes: palettes,
    );
    final aliasCandidates = <String, Set<String>>{};
    void addAlias(String key, String targetId) {
      if (key.isEmpty) return;
      aliasCandidates.putIfAbsent(key, () => <String>{}).add(targetId);
    }

    for (final candidate in candidates) {
      if (!keepIndices.contains(candidate.targetIndex)) continue;
      addAlias(candidate.glb.path, candidate.targetId);
      final segments = candidate.glb.path.split('/');
      if (segments.length > 1) {
        addAlias(segments.sublist(1).join('/'), candidate.targetId);
      }
      addAlias(segments.map(stripNamespace).join('/'), candidate.targetId);
    }
    for (final entry in fbxMatches.entries) {
      final fbx = entry.key;
      final targetId = entry.value.targetId;
      addAlias(fbx.path, targetId);
      addAlias(fbx.path.split('/').map(stripNamespace).join('/'), targetId);
    }
    final sourcePathToTargetId = <String, String>{
      for (final entry in aliasCandidates.entries)
        if (entry.value.length == 1) entry.key: entry.value.first,
    };
    final existingMap = normalized.metadata['sourcePathToTargetId'];
    if (existingMap is Map) {
      for (final entry in existingMap.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is! String || value is! String) continue;
        if (!keepIndices.contains(normalized.definition.indexOfId(value))) {
          continue;
        }
        sourcePathToTargetId.putIfAbsent(key, () => value);
      }
    }
    final sourceJointIdToRuntimeId = <String, String>{
      for (final entry in normalized.sourceJointIdToRuntimeId.entries)
        if (definition.indexOfId(entry.value) != null) entry.key: entry.value,
    };
    return NormalizedSkeleton(
      definition: definition,
      sourceBasis: normalized.sourceBasis,
      basisMatrix: normalized.basisMatrix,
      inverseBasisMatrix: normalized.inverseBasisMatrix,
      sourceJointIdToRuntimeId: Map<String, String>.unmodifiable(
        sourceJointIdToRuntimeId,
      ),
      diagnostics: normalized.diagnostics,
      metadata: Map<String, Object?>.unmodifiable(<String, Object?>{
        ...normalized.metadata,
        'profile': config.profile,
        'sourcePathToTargetId': sourcePathToTargetId,
        'derivedFromCharacterGlb': true,
        'targetPathsFromCharacterGlb': true,
      }),
    );
  }

  Future<void> execute() async {
    _dryRun = config.dryRun;
    _initializeToolVersions();
    _checkCancelled();

    final discovered = _discoverSources();
    _validateDestinations(discovered);
    _dryRun = config.dryRun;
    _checkCancelled();

    if (!_dryRun) {
      final output = importNormalizePath(config.outputDirectory);
      // Recover before any reuse decisions. A staged rig or clip may still
      // occupy a canonical path while the previous library is authoritative.
      ImportStaging.recover(output);
      _previousCache = await ImportCache.loadFromPath(_cacheFilePath(output));
      if (_hasFbxSources()) {
        try {
          await _ensureBlender();
        } catch (_) {
          // FBX import reports the tool failure per source below.
        }
      }
    }
    _converterVersions();
    _checkCancelled();

    // Import skeleton source first.
    final skeletonFormat = _formatForPath(config.skeletonPath);
    if (skeletonFormat == null || skeletonFormat == SourceFormat.bvh) {
      throw _importError(
        'import.unsupported_skeleton_format',
        'Unsupported skeleton source extension for "${config.skeletonPath}"; '
            'expected .fbx, .glb or .gltf.',
        fieldPath: 'skeleton',
      );
    }
    final skeletonState = _SourceState(
      path: config.skeletonPath,
      format: skeletonFormat,
      role: 'skeleton',
    );
    _skeletonState = skeletonState;
    _registerSourceState(skeletonState);

    if (!_dryRun && _tryReuseSkeleton(skeletonState, skeletonFormat)) {
      // Cached skeleton, character.glb, skeleton.json and source take list.
    } else {
      try {
        _skeletonAsset = await _importSourceAsset(
          path: config.skeletonPath,
          format: skeletonFormat,
          isSkeleton: true,
        );
        skeletonState.asset = _skeletonAsset;
        if (!_dryRun && _skeletonAsset != null) {
          _recordSource(
            config.skeletonPath,
            skeletonFormat,
            _skeletonAsset!.takes,
            _skeletonAsset!.skeleton,
          );
        }
      } on SceneLocomotionException catch (error) {
        skeletonState.failed = true;
        skeletonState.diagnostics.addAll(error.diagnostics);
        addTopLevelDiagnostics(error.diagnostics);
      } catch (error) {
        skeletonState.failed = true;
        final diagnostic = _unexpectedError('skeleton', error);
        skeletonState.diagnostics.add(diagnostic);
        addTopLevelDiagnostic(diagnostic);
      }

      if (_skeletonAsset != null) {
        if (_skeletonAsset!.characterGlbBytes == null) {
          final reason = _skeletonAsset!.metadata['characterGlbReason'];
          skeletonState.failed = true;
          final diagnostic = Diagnostic(
            stage: 'import',
            code: 'import.missing_character_glb',
            severity: DiagnosticSeverity.error,
            message:
                'Skeleton source "${config.skeletonPath}" did not provide '
                'character GLB bytes${reason == null ? '' : ' ($reason)'}.',
            resourceId: config.skeletonPath,
            remediation:
                'Use a skinned FBX/GLB/glTF character source or a source that '
                'can export the character mesh.',
          );
          skeletonState.diagnostics.add(diagnostic);
          addTopLevelDiagnostic(diagnostic);
        } else {
          try {
            final normalized = await _normalizeTargetSkeleton(
              _skeletonAsset!,
              skeletonFormat,
            );
            _normalizedSkeleton = normalized;
            skeletonState.diagnostics.addAll(normalized.diagnostics);
            skeletonSummary.addAll(<String, Object?>{
              'source': config.skeletonPath,
              'format': skeletonFormat.name,
              'fingerprint': normalized.definition.fingerprint,
              'jointCount': normalized.definition.jointCount,
              'skinPaletteCount': normalized.definition.skinPalettes.length,
              'basis': normalized.sourceBasis.toJson(),
              if (skeletonFormat == SourceFormat.fbx)
                'targetSource': 'character.glb',
              'metadata': normalized.metadata,
            });
            if (!_dryRun) {
              _registerSkeletonArtifacts(normalized, skeletonState);
            }
          } on SceneLocomotionException catch (error) {
            skeletonState.failed = true;
            skeletonState.diagnostics.addAll(error.diagnostics);
            addTopLevelDiagnostics(error.diagnostics);
          }
        }
      }
    }

    // Register animation source states in sorted discovery order. Unchanged
    // sources reuse cached take discovery records and skip source import.
    _checkCancelled();
    for (final source in discovered) {
      _checkCancelled();
      if (source.path == skeletonState.path) {
        skeletonState.role = 'skeleton+animations';
        continue;
      }
      final state = _SourceState(
        path: source.path,
        format: source.format,
        role: 'animations',
      );
      _registerSourceState(state);
      final cachedRecord = _dryRun
          ? null
          : _cachedSourceRecord(source.path, source.format);
      if (cachedRecord != null) {
        _applySourceRecord(state, cachedRecord);
        continue;
      }
      try {
        state.asset = await _importSourceAsset(
          path: source.path,
          format: source.format,
          isSkeleton: false,
        );
        if (!_dryRun && state.asset != null) {
          _recordSource(
            source.path,
            source.format,
            state.asset!.takes,
            state.asset!.skeleton,
          );
        }
      } on SceneLocomotionException catch (error) {
        state.failed = true;
        state.diagnostics.addAll(error.diagnostics);
      } catch (error) {
        state.failed = true;
        state.diagnostics.add(_unexpectedError(source.path, error));
      }
      _checkCancelled();
    }

    // Select takes and resolve clip IDs/overrides.
    _checkCancelled();
    final planned = _planTakes(discovered);
    _planned = planned;
    _validatePlannedPublishPaths(planned);
    _checkCancelled();

    // Apply strict promotion before deciding failures.
    _applyStrict();

    for (final state in sourceStates) {
      final hasError =
          state.failed ||
          state.diagnostics.any(
            (diagnostic) => diagnostic.severity == DiagnosticSeverity.error,
          );
      if (hasError) failed = true;
    }

    final skeletonUsable =
        _normalizedSkeleton != null &&
        (_skeletonFromCache || _skeletonAsset?.characterGlbBytes != null) &&
        !(_skeletonState?.failed ?? true) &&
        !(_skeletonState?.diagnostics.any(
              (diagnostic) => diagnostic.severity == DiagnosticSeverity.error,
            ) ??
            false);

    if (_dryRun) {
      for (final entry in planned) {
        final hasError = entry.diagnostics.any(
          (diagnostic) => diagnostic.severity == DiagnosticSeverity.error,
        );
        entry.failed = hasError;
        takeReports.add(entry.toReport(hasError ? 'failed' : 'planned'));
      }
      _finalizeSourceTakeIds(planned);
      failed = failed || planned.any((entry) => entry.failed);
      return;
    }

    if (!skeletonUsable) {
      for (final entry in planned) {
        entry.failed = true;
        entry.diagnostics.add(
          Diagnostic(
            stage: 'import',
            code: 'import.skeleton_unavailable',
            severity: DiagnosticSeverity.error,
            message:
                'Take cannot be processed because the skeleton source '
                'failed to import or normalize.',
            resourceId: entry.sourcePath,
          ),
        );
        takeReports.add(entry.toReport('failed'));
      }
      _finalizeSourceTakeIds(planned);
      failed = true;
      return;
    }

    // Process every planned take. Failures are recorded per take so the
    // report remains actionable; nothing is published unless all succeed.
    _checkCancelled();
    for (final entry in planned) {
      _checkCancelled();
      await _processTake(entry);
      // Yield so timer-driven cancellation and SIGINT signal callbacks can run
      // between takes of large batches.
      await Future<void>.delayed(Duration.zero);
      _checkCancelled();
    }
    _finalizeSourceTakeIds(planned);
    if (planned.any((entry) => entry.failed) || failed) {
      failed = true;
      return;
    }

    // Build manifest and stage/publish outputs (manifest last).
    _checkCancelled();
    await _prepareAndPublish();
  }

  void _initializeToolVersions() {
    toolVersions['dart'] = Platform.version;
    toolVersions['platform'] = Platform.operatingSystem;
    toolVersions['package'] = '0.1.0';
    toolVersions['importSchema'] = importConfigSchemaVersion;
    if (!_hasFbxSources()) {
      toolVersions['blender'] = <String, Object?>{
        'status': 'notRequired',
        'executable': config.blenderExecutable,
      };
    }
  }

  bool _hasFbxSources() {
    if (_formatForPath(config.skeletonPath) == SourceFormat.fbx) return true;
    for (final input in config.animationPaths) {
      final type = FileSystemEntity.typeSync(input, followLinks: true);
      if (type == FileSystemEntityType.file &&
          _formatForPath(input) == SourceFormat.fbx) {
        return true;
      }
      if (type == FileSystemEntityType.directory) {
        try {
          for (final file in Directory(
            input,
          ).listSync(recursive: true, followLinks: false)) {
            if (file is File &&
                _formatForPath(importNormalizePath(file.path)) ==
                    SourceFormat.fbx) {
              return true;
            }
          }
        } on FileSystemException {
          // Missing inputs are reported during discovery.
        }
      }
    }
    return false;
  }

  void _registerSourceState(_SourceState state) {
    sourceStates.add(state);
    _sourceStatesByPath[state.path] = state;
  }

  List<_DiscoveredSource> _discoverSources() {
    final discovered = <String, _DiscoveredSource>{};
    final implicitSkeleton =
        config.animationPaths.isEmpty ||
        (config.animationPaths.length == 1 &&
            importNormalizePath(config.animationPaths.first) ==
                config.skeletonPath);
    final inputs = config.animationPaths.isEmpty
        ? <String>[config.skeletonPath]
        : config.animationPaths;

    for (final input in inputs) {
      final normalized = importNormalizePath(input);
      final type = FileSystemEntity.typeSync(normalized, followLinks: true);
      if (type == FileSystemEntityType.file) {
        final format = _formatForPath(normalized);
        if (format == null) {
          throw _importError(
            'import.unsupported_format',
            'Unsupported animation source extension for "$normalized".',
            fieldPath: 'animations',
            remediation: 'Use .fbx, .glb, .gltf or .bvh files.',
          );
        }
        final relative = importPathBasename(normalized);
        if (implicitSkeleton || _matchesFileFilters(relative, normalized)) {
          discovered[normalized] = _DiscoveredSource(
            path: normalized,
            format: format,
          );
        }
        continue;
      }
      if (type == FileSystemEntityType.directory) {
        final files =
            Directory(normalized)
                .listSync(recursive: true, followLinks: false)
                .whereType<File>()
                .map((file) => importNormalizePath(file.path))
                .where((path) => _formatForPath(path) != null)
                .toList()
              ..sort();
        for (final file in files) {
          final relative = importRelativePath(normalized, file);
          if (_matchesFileFilters(relative, file)) {
            discovered[file] = _DiscoveredSource(
              path: file,
              format: _formatForPath(file)!,
            );
          }
        }
        continue;
      }
      throw _importError(
        'import.source_not_found',
        'Animation source path not found: "$normalized".',
        fieldPath: 'animations',
      );
    }

    if (discovered.isEmpty) {
      throw _importError(
        'import.no_sources',
        'No supported animation source files were selected.',
        fieldPath: 'animations',
        remediation:
            'Check includes/excludes and supported extensions '
            '(.fbx, .glb, .gltf, .bvh).',
      );
    }
    final sorted = discovered.values.toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    _validateSkeletonExists();
    return sorted;
  }

  void _validateSkeletonExists() {
    final type = FileSystemEntity.typeSync(
      config.skeletonPath,
      followLinks: true,
    );
    if (type != FileSystemEntityType.file) {
      throw _importError(
        'import.skeleton_not_found',
        'Skeleton source file not found: "${config.skeletonPath}".',
        fieldPath: 'skeleton',
      );
    }
  }

  bool _matchesFileFilters(String relativePath, String absolutePath) {
    final basename = importPathBasename(absolutePath);
    bool matchesPattern(String pattern) {
      if (importGlobMatches(pattern, relativePath)) return true;
      if (importGlobMatches(pattern, basename)) return true;
      if (pattern.contains('/') && importGlobMatches(pattern, absolutePath)) {
        return true;
      }
      return false;
    }

    if (config.includes.isNotEmpty && !config.includes.any(matchesPattern)) {
      return false;
    }
    if (config.excludes.any(matchesPattern)) return false;
    return true;
  }

  bool _matchesTakeFilters(SourceTake take) {
    bool matchesPattern(String pattern) =>
        importGlobMatches(pattern, take.id) ||
        importGlobMatches(pattern, take.name);
    if (config.takeIncludes.isNotEmpty &&
        !config.takeIncludes.any(matchesPattern)) {
      return false;
    }
    if (config.takeExcludes.any(matchesPattern)) return false;
    return true;
  }

  void _validateDestinations(List<_DiscoveredSource> discovered) {
    final output = importNormalizePath(config.outputDirectory);
    final outputType = FileSystemEntity.typeSync(output, followLinks: true);
    if (outputType == FileSystemEntityType.file) {
      throw _importError(
        'import.output_is_file',
        'Output path "$output" is an existing file.',
        fieldPath: 'output',
      );
    }
    final outputCanonical = importCanonicalPath(output);
    final inputFiles = <String>{
      importCanonicalPath(config.skeletonPath),
      for (final source in discovered) importCanonicalPath(source.path),
    };
    for (final input in inputFiles) {
      if (input == outputCanonical) {
        throw _importError(
          'import.output_overlaps_input',
          'Output directory "$output" equals an input source file.',
          fieldPath: 'output',
        );
      }
      if (input.startsWith('$outputCanonical/')) {
        throw _importError(
          'import.output_contains_input',
          'Input source "$input" lies inside the output directory "$output"; '
              'publishing would overwrite or remove source files.',
          fieldPath: 'output',
          remediation: 'Choose an output directory outside the input tree.',
        );
      }
    }
    for (final input in config.animationPaths) {
      final normalized = importNormalizePath(input);
      if (FileSystemEntity.typeSync(normalized, followLinks: true) ==
          FileSystemEntityType.directory) {
        final canonicalDir = importCanonicalPath(normalized);
        if (outputCanonical == canonicalDir ||
            outputCanonical.startsWith('$canonicalDir/')) {
          throw _importError(
            'import.output_inside_input',
            'Output directory "$output" lies inside animation input '
                'directory "$normalized"; outputs would be rediscovered as '
                'inputs.',
            fieldPath: 'output',
            remediation: 'Choose a sibling output directory.',
          );
        }
      }
    }

    // Generated output paths must not traverse symlinks inside the output
    // directory or have conflicting existing file/directory types.
    _validateGeneratedPath(
      output,
      importCharacterGlbFileName,
      expectDirectory: false,
    );
    _validateGeneratedPath(
      output,
      importSkeletonJsonFileName,
      expectDirectory: false,
    );
    _validateGeneratedPath(
      output,
      importLibraryJsonFileName,
      expectDirectory: false,
    );
    _validateGeneratedPath(output, 'clips', expectDirectory: true);
    _validateGeneratedPath(
      output,
      importStagingDirectoryName,
      expectDirectory: true,
    );
    _validateGeneratedPath(
      output,
      importObjectsDirectoryName,
      expectDirectory: true,
    );

    final reportPath = importNormalizePath(config.reportPath);
    final reportRelative = importRelativePath(output, reportPath);
    if (reportRelative == '.' || !importIsSafeRelativePath(reportRelative)) {
      throw _importError(
        'import.report_outside_output',
        'Report path "$reportPath" must resolve inside output directory '
            '"\$output".',
        fieldPath: 'report',
        remediation:
            'Omit --report to use <output>/import-report.json or '
            'place the report inside the output directory.',
      );
    }
    final fixedOutputs = <String>{
      importCharacterGlbFileName,
      importSkeletonJsonFileName,
      importLibraryJsonFileName,
      'import-cache.json',
    };
    final reservedPrefixes = <String>[
      'clips/',
      '$importStagingDirectoryName/',
      '$importObjectsDirectoryName/',
    ];
    final collidesWithGenerated =
        fixedOutputs.contains(reportRelative) ||
        reportRelative == 'clips' ||
        reportRelative == importStagingDirectoryName ||
        reportRelative == importObjectsDirectoryName ||
        reservedPrefixes.any(reportRelative.startsWith);
    if (collidesWithGenerated) {
      throw _importError(
        'import.report_collides_output',
        'Report path "$reportPath" collides with a generated output path '
            'inside "$output".',
        fieldPath: 'report',
        resourceId: reportPath,
        remediation:
            'Choose a report path that is not character.glb, skeleton.json, '
            'library.json, import-cache.json, clips/** or the reserved '
            'staging directory.',
      );
    }
    final reportLink = importFirstSymlinkComponent(output, reportPath);
    if (reportLink != null) {
      throw _importError(
        'import.report_symlink_escape',
        'Report path "$reportPath" traverses symbolic link "$reportLink" '
            'inside output directory "$output".',
        fieldPath: 'report',
        resourceId: reportPath,
        remediation:
            'Remove the symlink or place the report under a regular '
            'directory inside the output directory.',
      );
    }
    _validateExistingPathShape(
      output,
      reportRelative,
      expectDirectory: false,
      code: 'import.report_destination_invalid',
      fieldPath: 'report',
    );
    final reportCanonical = importCanonicalPath(reportPath);
    if (reportCanonical == outputCanonical ||
        !importPathIsWithin(outputCanonical, reportCanonical)) {
      throw _importError(
        'import.report_symlink_escape',
        'Report path "$reportPath" resolves outside output directory "$output".',
        fieldPath: 'report',
        resourceId: reportPath,
        remediation:
            'Place the report under a regular directory inside the output '
            'directory without symlinked components.',
      );
    }
    for (final input in inputFiles) {
      if (reportCanonical == input) {
        throw _importError(
          'import.report_overlaps_input',
          'Report path "$reportPath" would overwrite input source "$input".',
          fieldPath: 'report',
        );
      }
    }
  }

  void _validatePlannedPublishPaths(List<_TakeReportBuilder> planned) {
    final output = importNormalizePath(config.outputDirectory);
    final generated = <String>{};
    for (final entry in planned) {
      final relative = 'clips/${entry.clipId}.motion';
      if (!generated.add(relative)) {
        continue;
      }
      _validateGeneratedPath(output, relative, expectDirectory: false);
    }
  }

  void _validateGeneratedPath(
    String output,
    String relativePath, {
    required bool expectDirectory,
  }) {
    final target = importJoinPath(output, relativePath);
    final link = importFirstSymlinkComponent(output, target);
    if (link != null) {
      throw _importError(
        'import.output_symlink_escape',
        'Generated output path "$relativePath" traverses symbolic link '
            '"$link" inside output directory "$output".',
        fieldPath: 'output',
        resourceId: target,
        remediation:
            'Remove the symlink or choose an output directory without '
            'symlinked subdirectories.',
      );
    }
    _validateExistingPathShape(
      output,
      relativePath,
      expectDirectory: expectDirectory,
      code: 'import.output_destination_invalid',
      fieldPath: 'output',
    );
  }

  void _validateExistingPathShape(
    String output,
    String relativePath, {
    required bool expectDirectory,
    required String code,
    required String fieldPath,
  }) {
    final segments = relativePath.split('/');
    var current = output;
    for (var i = 0; i < segments.length; i++) {
      current = importJoinPath(current, segments[i]);
      final type = FileSystemEntity.typeSync(current, followLinks: false);
      if (type == FileSystemEntityType.notFound) return;
      final isLast = i == segments.length - 1;
      if (isLast) {
        if (expectDirectory) {
          if (type != FileSystemEntityType.directory) {
            throw _importError(
              code,
              'Generated output directory "$relativePath" exists as a '
              'non-directory under "$output".',
              fieldPath: fieldPath,
              resourceId: current,
            );
          }
        } else if (type != FileSystemEntityType.file) {
          throw _importError(
            code,
            'Generated output file "$relativePath" exists as a non-regular '
            'file under "$output".',
            fieldPath: fieldPath,
            resourceId: current,
            remediation:
                'Remove the conflicting directory or link before importing.',
          );
        }
      } else if (type != FileSystemEntityType.directory) {
        throw _importError(
          code,
          'Parent of generated output "$relativePath" exists as a '
          'non-directory under "$output".',
          fieldPath: fieldPath,
          resourceId: current,
          remediation: 'Remove the conflicting file or link before importing.',
        );
      }
    }
  }

  Future<SourceAsset> _importSourceAsset({
    required String path,
    required SourceFormat format,
    required bool isSkeleton,
  }) async {
    final sourceId = importPathBasename(path);
    switch (format) {
      case SourceFormat.glb:
        final Uint8List bytes;
        try {
          bytes = await File(path).readAsBytes();
        } on FileSystemException catch (error) {
          throw _importError(
            'import.read_failed',
            'Cannot read source file "$path": ${error.message}',
            resourceId: path,
          );
        }
        return GltfImporter.parseBytes(
          bytes,
          options: GltfImportOptions(
            sourceId: sourceId,
            basis: config.basis,
            includeCharacterBytes: isSkeleton,
          ),
        );
      case SourceFormat.gltf:
        final String text;
        try {
          text = await File(path).readAsString();
        } on FileSystemException catch (error) {
          throw _importError(
            'import.read_failed',
            'Cannot read source file "$path": ${error.message}',
            resourceId: path,
          );
        }
        final directory = importPathDirname(path);
        final externalHashes = <String, String>{};
        final asset = await GltfImporter.parseGltfJson(
          text,
          options: GltfImportOptions(
            sourceId: sourceId,
            basis: config.basis,
            includeCharacterBytes: isSkeleton,
            resolveExternal: (uri) async {
              final parsed = Uri.parse(uri);
              if (parsed.hasScheme ||
                  parsed.hasAuthority ||
                  parsed.hasQuery ||
                  parsed.hasFragment) {
                throw Diagnostic(
                  stage: 'import',
                  code: 'import.external_buffer_uri',
                  severity: DiagnosticSeverity.error,
                  message:
                      'External glTF buffer URI "$uri" is not a local '
                      'relative file path.',
                  resourceId: path,
                ).toException();
              }
              final relative = parsed.toFilePath();
              final resolved = importJoinPath(directory, relative);
              final bytes = await File(resolved).readAsBytes();
              externalHashes[uri] = motionSha256Hex(bytes);
              return bytes;
            },
          ),
        );
        if (externalHashes.isNotEmpty && isSkeleton) {
          skeletonSummary['externalBuffers'] = Map<String, String>.from(
            externalHashes,
          );
        }
        return asset;
      case SourceFormat.bvh:
        final String text;
        try {
          text = await File(path).readAsString();
        } on FileSystemException catch (error) {
          throw _importError(
            'import.read_failed',
            'Cannot read source file "$path": ${error.message}',
            resourceId: path,
          );
        }
        return BvhImporter.parse(
          text,
          options: BvhImportOptions(
            sourceId: sourceId,
            basis: config.basis,
            metadata: <String, Object?>{'sourcePath': _sourceIdentity(path)},
          ),
        );
      case SourceFormat.fbx:
        await _ensureBlender();
        _checkCancelled();
        return BlenderFbxImporter.importFile(
          path: path,
          id: sourceId,
          executable: config.blenderExecutable,
          includeCharacter: isSkeleton,
          includeEmbeddedActions: true,
          profile: config.profile,
          sourceRigOverrides: config.sourceRigOverrides,
          cancellation: _cancelToken?.whenCancelled,
        );
    }
  }

  Future<void> _ensureBlender() async {
    if (_blenderChecked) {
      if (_blenderFailure != null) {
        throw _blenderFailure!;
      }
      return;
    }
    _blenderChecked = true;
    try {
      final info = await BlenderFbxImporter.probe(
        executable: config.blenderExecutable,
      );
      toolVersions['blender'] = <String, Object?>{
        'status': info.supported ? 'available' : 'unsupported',
        'executable': info.executable,
        'version': info.version,
        'supported': info.supported,
        'supportedVersions': List<String>.of(info.supportedVersions),
      };
      if (!info.supported) {
        _blenderFailure = _importError(
          'import.blender_unsupported',
          'Blender ${info.version} at "${info.executable}" is not supported; '
              'supported versions: ${info.supportedVersions.join(', ')}.',
          resourceId: info.executable,
        );
        throw _blenderFailure!;
      }
    } on SceneLocomotionException catch (error) {
      toolVersions['blender'] = <String, Object?>{
        'status': 'unavailable',
        'executable': config.blenderExecutable,
        'supported': false,
        'error': error.message.isEmpty ? error.toString() : error.message,
      };
      _blenderFailure = error;
      rethrow;
    }
  }

  List<_TakeReportBuilder> _planTakes(List<_DiscoveredSource> discovered) {
    final planned = <_TakeReportBuilder>[];
    final overrideMatched = List<bool>.filled(
      config.clipOverrides.length,
      false,
    );

    for (final source in discovered) {
      final state = _sourceStatesByPath[source.path];
      if (state == null) continue;
      final asset = state.asset;
      final takes = state.availableTakes;
      if (takes == null) continue;
      var selectedFromSource = 0;
      for (final take in takes) {
        if (!_matchesTakeFilters(take)) continue;
        selectedFromSource++;
        final matching = <int>[];
        for (var i = 0; i < config.clipOverrides.length; i++) {
          final override = config.clipOverrides[i];
          if (override.matchesSource(source.path) &&
              override.matchesTake(take)) {
            matching.add(i);
          }
        }
        final entry = _TakeReportBuilder(
          state: state,
          sourcePath: source.path,
          take: take,
          asset: asset,
          profile: config.profile,
        );
        if (matching.length > 1) {
          entry.diagnostics.add(
            Diagnostic(
              stage: 'import',
              code: 'import.ambiguous_override',
              severity: DiagnosticSeverity.error,
              message:
                  'Take "${take.name}" from "${source.path}" matches '
                  '${matching.length} clip overrides '
                  '(${matching.map((index) => 'clips[$index]').join(', ')}).',
              resourceId: source.path,
              fieldPath: 'clips',
              remediation:
                  'Narrow source/take patterns so exactly one '
                  'override matches each take.',
            ),
          );
        } else if (matching.length == 1) {
          final index = matching.first;
          overrideMatched[index] = true;
          entry.override = config.clipOverrides[index];
        }
        final rawClipId =
            entry.override?.clipId ??
            (take.id.isNotEmpty ? take.id : take.name);
        entry.clipId = rawClipId;
        entry.effectiveSettings = _effectiveSettingsFor(entry);
        entry.takeDigest = _takeDigestFor(state, take);
        if (!isValidClipId(rawClipId)) {
          entry.diagnostics.add(
            Diagnostic(
              stage: 'import',
              code: 'import.invalid_clip_id',
              severity: DiagnosticSeverity.error,
              message:
                  'Clip ID "$rawClipId" from take "${take.name}" is not '
                  'a safe output file name.',
              resourceId: source.path,
              fieldPath: 'clips',
              remediation:
                  'Set a safe clipId override (no "/", "\\", ":", '
                  'control characters or "."/".." names).',
            ),
          );
        }
        planned.add(entry);
      }
      if (selectedFromSource == 0) {
        state.diagnostics.add(
          Diagnostic(
            stage: 'import',
            code: 'import.no_takes_in_source',
            severity: DiagnosticSeverity.warning,
            message:
                'Source "${source.path}" contributed no selected takes '
                'after take filters.',
            resourceId: source.path,
          ),
        );
      }
    }

    for (var i = 0; i < overrideMatched.length; i++) {
      if (!overrideMatched[i]) {
        final override = config.clipOverrides[i];
        diagnostics.add(
          Diagnostic(
            stage: 'import',
            code: 'import.override_unmatched',
            severity: DiagnosticSeverity.warning,
            message:
                'Clip override clips[$i] '
                '${override.source == null ? '' : '(source "${override.source}") '}'
                'did not match any selected take.',
            fieldPath: 'clips[$i]',
            remediation: 'Fix the source/take pattern or remove the override.',
          ),
        );
      }
    }

    // Case-insensitive clip ID collision detection.
    final groups = <String, List<_TakeReportBuilder>>{};
    for (final entry in planned) {
      groups.putIfAbsent(entry.clipId.toLowerCase(), () => []).add(entry);
    }
    for (final group in groups.values) {
      if (group.length < 2) continue;
      final ids = group.map((entry) => entry.clipId).join(', ');
      for (final entry in group) {
        entry.diagnostics.add(
          Diagnostic(
            stage: 'import',
            code: 'import.clip_id_collision',
            severity: DiagnosticSeverity.error,
            message:
                'Clip ID "${entry.clipId}" collides case-insensitively '
                'with another selected take ($ids).',
            resourceId: entry.sourcePath,
            fieldPath: 'clips',
            remediation: 'Set unique clipId overrides for the colliding takes.',
          ),
        );
      }
    }
    if (planned.isEmpty) {
      addTopLevelDiagnostic(
        Diagnostic(
          stage: 'import',
          code: 'import.no_takes',
          severity: DiagnosticSeverity.error,
          message: 'No takes were selected for import.',
          fieldPath: 'animations',
        ),
      );
    }
    return planned;
  }

  Map<String, Object?> _effectiveSettingsFor(_TakeReportBuilder entry) {
    final override = entry.override;
    final tags = override?.semanticTags ?? const <String>[];
    final rigOverrides = <String, String>{
      ...config.sourceRigOverrides,
      ...?override?.sourceRigOverride,
    };
    final rootConfig = override?.rootPolicy ?? const ImportRootPolicyConfig();
    final contactConfig =
        override?.contactPolicy ?? const ImportContactPolicyConfig();
    return <String, Object?>{
      'source': _sourceIdentity(entry.sourcePath),
      'take': entry.take.name,
      'takeId': entry.take.id,
      'clipId': entry.clipId,
      'profile': config.profile,
      'trim': override?.trim?.toJson(),
      'loop': override?.loop ?? false,
      'sourceRigOverride': Map<String, String>.from(rigOverrides),
      'semanticTags': List<String>.of(tags),
      'rootPolicy': rootConfig.toJson(),
      'contactPolicy': contactConfig.toJson(),
    };
  }

  Future<void> _processTake(_TakeReportBuilder entry) async {
    // Planning errors (collision, ambiguous override, invalid id) skip work.
    if (entry.diagnostics.any(
      (diagnostic) => diagnostic.severity == DiagnosticSeverity.error,
    )) {
      entry.failed = true;
      takeReports.add(entry.toReport('failed'));
      return;
    }
    if (!_dryRun) {
      final cached = _previousCache.lookup(
        outputDirectory: importNormalizePath(config.outputDirectory),
        kind: ImportArtifactKind.clip,
        id: entry.clipId,
        dependencies: _clipDependencies(entry),
        force: config.force,
      );
      if (cached.isHit && _applyCachedClip(entry, cached.artifact!)) return;
      if (!await _ensureSourceAsset(entry)) {
        entry.failed = true;
        takeReports.add(entry.toReport('failed'));
        return;
      }
    }
    final take = entry.take;
    final asset = entry.asset!;
    final skeleton = _normalizedSkeleton!;
    final override = entry.override;
    final tags = override?.semanticTags ?? const <String>[];
    final rigOverrides = <String, String>{
      ...config.sourceRigOverrides,
      ...?override?.sourceRigOverride,
    };
    final rootConfig = override?.rootPolicy ?? const ImportRootPolicyConfig();
    final contactConfig =
        override?.contactPolicy ?? const ImportContactPolicyConfig();
    final trimConfig = override?.trim;
    final loop = override?.loop ?? false;
    final effectiveSettings = entry.settings;
    final dependencies = _clipDependencies(entry);

    try {
      final normalizedTake = SkeletonNormalizer.normalizeTake(
        take: take,
        sourceSkeleton: take.sourceSkeleton ?? asset.skeleton,
        basis: asset.basis,
        target: skeleton,
        profile: config.profile,
        explicitMapping: rigOverrides,
      );
      entry.diagnostics.addAll(normalizedTake.diagnostics);
      entry.classification = normalizedTake.classification.name;
      entry.mappingConfidence = normalizedTake.mappingConfidence;
      if (normalizedTake.classification ==
              NormalizationClassification.invalid ||
          normalizedTake.classification ==
              NormalizationClassification.requiresRetargeting) {
        entry.diagnostics.add(
          Diagnostic(
            stage: 'import',
            code: 'import.not_compatible',
            severity: DiagnosticSeverity.error,
            message:
                'Take "${take.name}" classification '
                '${normalizedTake.classification.name} cannot be imported for '
                'profile "${config.profile}" without retargeting.',
            resourceId: entry.sourcePath,
            remediation:
                'Use a compatible rig or add an explicit source rig '
                'override.',
          ),
        );
        throw _TakeFailure();
      }
      var clip = _cloneClip(normalizedTake.clip, id: entry.clipId);
      entry.classification = normalizedTake.classification.name;
      entry.mappingConfidence = normalizedTake.mappingConfidence;

      if (trimConfig != null && trimConfig.isActive) {
        double? fps = trimConfig.sourceFps;
        if (trimConfig.usesFrames && (fps == null || fps <= 0)) {
          final takeFps = take.sourceFps;
          if (!takeFps.isFinite || takeFps <= 0) {
            entry.diagnostics.add(
              Diagnostic(
                stage: 'import',
                code: 'import.trim_missing_fps',
                severity: DiagnosticSeverity.error,
                message:
                    'Frame-based trim for take "${take.name}" requires '
                    'trim.sourceFps or a declared source frame rate.',
                resourceId: entry.sourcePath,
              ),
            );
            throw _TakeFailure();
          }
          fps = takeFps;
        }
        clip = MotionClipTrimmer.trim(
          clip: clip,
          options: TrimOptions(
            startSeconds: trimConfig.startSeconds,
            endSeconds: trimConfig.endSeconds,
            startFrame: trimConfig.startFrame,
            endFrame: trimConfig.endFrame,
            sourceFps: fps,
            sourceFrameInclusiveEnd: trimConfig.sourceFrameInclusiveEnd,
          ),
          skeleton: skeleton.definition,
        );
      }

      RootMotionResult? rootResult;
      if (rootConfig.enabled) {
        rootResult = RootMotionExtractor.extract(
          clip: clip,
          skeleton: skeleton.definition,
          options: RootExtractionOptions(
            rootJointId: rootConfig.rootJointId,
            hipsJointId: rootConfig.hipsJointId,
            policy: _rootMotionPolicy(rootConfig.policy),
            extractPlanar: rootConfig.extractPlanar,
            extractVertical: rootConfig.extractVertical,
            extractYaw: rootConfig.extractYaw,
            keepLateralWeightShift: rootConfig.keepLateralWeightShift,
          ),
        );
        entry.diagnostics.addAll(rootResult.diagnostics);
        clip = rootResult.clip;
      }

      LoopRepairResult? loopResult;
      if (loop) {
        loopResult = LoopSeamRepairer.repair(
          clip: clip,
          skeleton: skeleton.definition,
          options: const LoopRepairOptions(loop: true),
        );
        entry.diagnostics.addAll(loopResult.diagnostics);
        clip = loopResult.clip;
      }

      ContactDetectionReport? contactReport;
      if (contactConfig.enabled) {
        final settings = _buildContactSettings(contactConfig.settings);
        final overrides = _buildContactOverrides(contactConfig.overrides);
        final result = ContactDetector.detect(
          clip: clip,
          skeleton: skeleton.definition,
          settings: settings,
          overrides: overrides,
        );
        entry.diagnostics.addAll(result.report.diagnostics);
        clip = result.clip;
        contactReport = result.report;
      }

      // Attach semantic tags and deterministic import metadata before
      // compression so clips and the manifest carry them.
      final metadata = <String, Object?>{
        ...clip.metadata,
        if (tags.isNotEmpty) 'semanticTags': List<String>.of(tags),
        'import': <String, Object?>{
          'profile': config.profile,
          'clipId': entry.clipId,
          'loop': loop,
          if (trimConfig != null) 'trim': trimConfig.toJson(),
          if (rigOverrides.isNotEmpty)
            'sourceRigOverride': Map<String, String>.from(rigOverrides),
          'rootPolicy': rootConfig.toJson(),
          'contactPolicy': contactConfig.toJson(),
        },
      };
      clip = _cloneClip(clip, id: entry.clipId, metadata: metadata);

      final compression = MotionCompressor.compress(
        clip: clip,
        skeleton: skeleton.definition,
      );
      entry.diagnostics.addAll(compression.report.diagnostics);
      final payload = compression.payload;
      final finalClip = compression.clip;
      final inspected = MotionClipCodec.inspect(payload);
      final contentId = inspected['contentId'] as String;
      final compressionSummary = <String, Object?>{
        'clipId': compression.report.clipId,
        'codec': compression.report.codec,
        'originalBytes': compression.report.originalBytes,
        'outputBytes': compression.report.outputBytes,
        'originalKeyCount': compression.report.originalKeyCount,
        'retainedKeyCount': compression.report.retainedKeyCount,
        'worstWorldErrorMetres': compression.report.worstWorldErrorMetres,
        'peakErrorMetres': compression.report.peakErrorMetres,
        'rmsErrorMetres': compression.report.rmsErrorMetres,
        if (compression.report.worstJoint != null)
          'worstJoint': compression.report.worstJoint,
        if (compression.report.worstTimeSeconds != null)
          'worstTimeSeconds': compression.report.worstTimeSeconds,
        'decodeSampleMicroseconds': compression.report.decodeSampleMicroseconds,
      };
      final reportMetadata = <String, Object?>{
        if (finalClip.metadata['source'] != null)
          'source': finalClip.metadata['source'],
        if (finalClip.metadata['normalization'] != null)
          'normalization': finalClip.metadata['normalization'],
        if (finalClip.metadata['rootMotion'] != null)
          'rootMotion': finalClip.metadata['rootMotion'],
        if (rootResult != null)
          'root': <String, Object?>{
            'rootJointIndex': rootResult.rootJointIndex,
            'startTranslation': List<double>.of(rootResult.startTranslation),
            'startRotation': List<double>.of(rootResult.startRotation),
            'cycleDisplacement': List<double>.of(rootResult.cycleDisplacement),
            'unwrappedYaw': rootResult.unwrappedYaw,
            if (rootResult.metadata.isNotEmpty) 'metadata': rootResult.metadata,
          },
        if (finalClip.metadata['contacts'] != null)
          'contacts': finalClip.metadata['contacts'],
        if (contactReport != null)
          'contactSummary': <String, Object?>{
            'clipId': contactReport.clipId,
            'strideMetres': contactReport.strideMetres,
            'confidence': contactReport.confidence,
            'flags': List<String>.of(contactReport.flags),
            'markerCount': contactReport.markers.length,
            'contactWindowCount': contactReport.contactWindows.length,
          },
        if (loopResult != null)
          'loopRepair': <String, Object?>{
            'repaired': loopResult.repaired,
            'seamPositionError': loopResult.seamPositionError,
            'seamRotationDegrees': loopResult.seamRotationDegrees,
            if (loopResult.metadata.isNotEmpty) 'metadata': loopResult.metadata,
          },
        if (tags.isNotEmpty) 'semanticTags': List<String>.of(tags),
        'compression': compressionSummary,
      };

      entry.durationSeconds = finalClip.duration;
      entry.sourceFps = take.sourceFps;
      entry.frameCount = take.frameCount;
      entry.metadata = reportMetadata;
      _applyStrictTo(entry.diagnostics);
      entry.failed = entry.diagnostics.any(
        (diagnostic) => diagnostic.severity == DiagnosticSeverity.error,
      );
      if (entry.failed) {
        takeReports.add(entry.toReport('failed'));
        return;
      }
      final outputPath = 'clips/${entry.clipId}.motion';
      final payloadHash = motionSha256Hex(payload);
      final manifestEntryMetadata = <String, Object?>{
        'source': <String, Object?>{
          'format': entry.state.format.name,
          'file': importPathBasename(entry.sourcePath),
        },
        'take': <String, Object?>{
          'id': take.id,
          'name': take.name,
          'sourceFps': take.sourceFps,
          'frameCount': take.frameCount,
        },
        'profile': config.profile,
        'classification': normalizedTake.classification.name,
        'mappingConfidence': normalizedTake.mappingConfidence,
        if (tags.isNotEmpty) 'semanticTags': List<String>.of(tags),
        'settings': effectiveSettings,
        if (finalClip.metadata['rootMotion'] != null)
          'rootMotion': finalClip.metadata['rootMotion'],
        if (finalClip.metadata['contacts'] != null)
          'contacts': finalClip.metadata['contacts'],
      };
      if (!_dryRun) {
        _newCache.put(
          ImportCacheArtifact(
            kind: ImportArtifactKind.clip,
            id: entry.clipId,
            path: outputPath,
            contentHash: payloadHash,
            byteLength: payload.length,
            duration: finalClip.duration,
            dependencies: dependencies,
            metadata: <String, Object?>{
              'contentId': contentId,
              'manifestEntry': manifestEntryMetadata,
              'report': <String, Object?>{
                'takeId': take.id,
                'takeName': take.name,
                'classification': normalizedTake.classification.name,
                'mappingConfidence': normalizedTake.mappingConfidence,
                'durationSeconds': finalClip.duration,
                'sourceFps': take.sourceFps,
                'frameCount': take.frameCount,
                'metadata': reportMetadata,
              },
              'settings': effectiveSettings,
              'diagnostics': <Object?>[
                for (final diagnostic in entry.diagnostics) diagnostic.toJson(),
              ],
            },
          ),
        );
      }
      _artifacts.add(
        _TakeArtifact(
          clipId: entry.clipId,
          outputPath: outputPath,
          contentId: contentId,
          byteLength: payload.length,
          sha256: payloadHash,
          duration: finalClip.duration,
          entryMetadata: manifestEntryMetadata,
          payload: payload,
        ),
      );
      takeReports.add(entry.toReport('succeeded', output: null));
    } on _TakeFailure {
      _applyStrictTo(entry.diagnostics);
      entry.failed = true;
      takeReports.add(entry.toReport('failed'));
    } on SceneLocomotionException catch (error) {
      entry.diagnostics.addAll(error.diagnostics);
      if (error.diagnostics.isEmpty) {
        entry.diagnostics.add(
          Diagnostic(
            stage: 'import',
            code: 'import.take_failed',
            severity: DiagnosticSeverity.error,
            message: error.message.isEmpty
                ? 'Take "${take.name}" failed.'
                : error.message,
            resourceId: entry.sourcePath,
          ),
        );
      }
      _applyStrictTo(entry.diagnostics);
      entry.failed = true;
      takeReports.add(entry.toReport('failed'));
    } catch (error) {
      entry.diagnostics.add(
        Diagnostic(
          stage: 'import',
          code: 'import.take_failed',
          severity: DiagnosticSeverity.error,
          message: 'Take "${take.name}" failed: $error',
          resourceId: entry.sourcePath,
        ),
      );
      _applyStrictTo(entry.diagnostics);
      entry.failed = true;
      takeReports.add(entry.toReport('failed'));
    }
  }

  void _finalizeSourceTakeIds(List<_TakeReportBuilder> planned) {
    final idsBySource = <String, List<String>>{};
    for (final entry in planned) {
      idsBySource
          .putIfAbsent(entry.sourcePath, () => <String>[])
          .add(entry.clipId.isEmpty ? entry.take.name : entry.clipId);
    }
    for (final state in sourceStates) {
      state.takeIds = List<String>.unmodifiable(
        idsBySource[state.path] ?? const <String>[],
      );
    }
  }

  Future<void> _prepareAndPublish() async {
    _checkCancelled();
    final definition = _normalizedSkeleton!.definition;
    final output = importNormalizePath(config.outputDirectory);
    final skeletonCache = _newCache.find(
      ImportArtifactKind.skeleton,
      'skeleton',
    );
    final characterCache = _newCache.find(
      ImportArtifactKind.character,
      'character',
    );
    if (skeletonCache == null || characterCache == null) {
      addTopLevelDiagnostic(
        Diagnostic(
          stage: 'import',
          code: 'import.publish_failed',
          severity: DiagnosticSeverity.error,
          message: 'Skeleton/character outputs are missing from the cache set.',
          resourceId: config.skeletonPath,
        ),
      );
      failed = true;
      return;
    }
    final clipEntries = <MotionClipEntry>[];
    for (final artifact in _artifacts) {
      clipEntries.add(
        MotionClipEntry(
          id: artifact.clipId,
          path: artifact.outputPath,
          contentId: artifact.contentId,
          byteLength: artifact.byteLength,
          duration: artifact.duration,
          metadata: artifact.entryMetadata,
        ),
      );
    }
    final manifest = MotionManifest(
      skeletonFingerprint: definition.fingerprint,
      clips: List<MotionClipEntry>.unmodifiable(clipEntries),
      metadata: <String, Object?>{
        'generator': 'flutter_scene_locomotion:import',
        'configSchemaVersion': config.schemaVersion,
        'profile': config.profile,
        'strict': config.strict,
        'takeCount': clipEntries.length,
      },
    );
    final libraryBytes = Uint8List.fromList(
      utf8.encode(manifest.toJsonString()),
    );

    final artifacts = <ImportOutputArtifact>[
      ImportOutputArtifact(
        path: importCharacterGlbFileName,
        byteLength: characterCache.byteLength,
        sha256: characterCache.contentHash,
      ),
      ImportOutputArtifact(
        path: importSkeletonJsonFileName,
        byteLength: skeletonCache.byteLength,
        sha256: skeletonCache.contentHash,
      ),
      ImportOutputArtifact(
        path: importLibraryJsonFileName,
        byteLength: libraryBytes.length,
        sha256: motionSha256Hex(libraryBytes),
      ),
      for (final artifact in _artifacts)
        ImportOutputArtifact(
          path: artifact.outputPath,
          byteLength: artifact.byteLength,
          sha256: artifact.sha256,
        ),
    ];
    outputs.addAll(artifacts);
    for (var i = 0; i < takeReports.length; i++) {
      final report = takeReports[i];
      if (report.result != 'succeeded') continue;
      final artifact = _artifacts.where(
        (candidate) => candidate.clipId == report.clipId,
      );
      if (artifact.isEmpty) continue;
      final a = artifact.first;
      takeReports[i] = report.withOutput(<String, Object?>{
        'path': a.outputPath,
        'byteLength': a.byteLength,
        'sha256': a.sha256,
        'contentId': a.contentId,
      });
    }
    final reportRelative = importRelativePath(
      output,
      importNormalizePath(config.reportPath),
    );
    final reportBytes = Uint8List.fromList(
      utf8.encode(
        canonicalMotionJsonEncode(buildReport(result: 'succeeded').toJson()),
      ),
    );
    final sourcesMetadata = <String, Object?>{
      ..._carriedSourceRecords,
      ..._newSourceRecords,
    };
    final newCache = ImportCache(
      artifacts: _newCache.artifacts,
      metadata: <String, Object?>{'sourceIndex': sourcesMetadata},
    );

    final staging = await ImportStaging.open(output);
    try {
      final retained = <String>{..._retainedPaths};
      if (_skeletonFromCache) {
        retained.add(importCharacterGlbFileName);
        retained.add(importSkeletonJsonFileName);
      } else {
        final characterBytes = _characterBytes;
        final skeletonBytes = _skeletonJsonBytes;
        if (characterBytes == null || skeletonBytes == null) {
          throw StateError('Prepared skeleton outputs are missing.');
        }
        await staging.writeBytes(importCharacterGlbFileName, characterBytes);
        await staging.writeBytes(importSkeletonJsonFileName, skeletonBytes);
      }
      for (final artifact in _artifacts) {
        final payload = artifact.payload;
        if (payload != null) {
          await staging.writeBytes(artifact.outputPath, payload);
        } else {
          retained.add(artifact.outputPath);
        }
      }
      await staging.writeBytes(importLibraryJsonFileName, libraryBytes);
      await staging.writeBytes(reportRelative, reportBytes);
      _checkCancelled();
      final previousOwned = _obsoleteClips(output, {
        for (final entry in clipEntries) entry.path,
      });
      await staging.publish(
        manifestPath: importLibraryJsonFileName,
        afterManifest: <String>[reportRelative],
        ownedPaths: previousOwned,
        retainedPaths: retained,
      );
      try {
        await newCache.saveToPath(_cacheFilePath(output));
      } catch (error) {
        addTopLevelDiagnostic(
          Diagnostic(
            stage: 'import',
            code: 'import.cache_write_failed',
            severity: DiagnosticSeverity.warning,
            message:
                'Outputs were published but the cache file could not be '
                'written: $error',
            resourceId: _cacheFilePath(output),
          ),
        );
      }
    } catch (error) {
      try {
        await staging.abort();
      } catch (_) {
        // Best-effort staging cleanup.
      }
      if (error is SceneLocomotionException &&
          error.diagnostics.any((d) => d.code == 'import.cancelled')) {
        rethrow;
      }
      addTopLevelDiagnostic(
        Diagnostic(
          stage: 'import',
          code: 'import.publish_failed',
          severity: DiagnosticSeverity.error,
          message: 'Failed to publish output directory "$output": $error',
          resourceId: output,
        ),
      );
      failed = true;
    }
  }

  ImportReport buildReport({required String result}) {
    final sources = <ImportSourceReport>[
      for (final state in sourceStates)
        ImportSourceReport(
          path: state.path,
          format: state.format.name,
          role: state.role,
          result:
              state.failed ||
                  state.diagnostics.any(
                    (diagnostic) =>
                        diagnostic.severity == DiagnosticSeverity.error,
                  ) ||
                  state.takeIds.any((id) => _takeFailed(id))
              ? 'failed'
              : (result == 'planned' ? 'planned' : 'succeeded'),
          takeIds: state.takeIds,
          diagnostics: List<Diagnostic>.unmodifiable(state.diagnostics),
        ),
    ];
    return ImportReport(
      result: result,
      dryRun: config.dryRun,
      strict: config.strict,
      force: config.force,
      profile: config.profile,
      outputDirectory: importNormalizePath(config.outputDirectory),
      settings: config.toSettingsJson(),
      toolVersions: Map<String, Object?>.unmodifiable(toolVersions),
      skeleton: skeletonSummary.isEmpty
          ? null
          : Map<String, Object?>.unmodifiable(skeletonSummary),
      sources: List<ImportSourceReport>.unmodifiable(sources),
      takes: List<ImportTakeReport>.unmodifiable(takeReports),
      outputs: List<ImportOutputArtifact>.unmodifiable(outputs),
      diagnostics: List<Diagnostic>.unmodifiable(diagnostics),
    );
  }

  bool _takeFailed(String clipId) {
    for (final report in takeReports) {
      if (report.clipId == clipId && report.result == 'failed') return true;
    }
    return false;
  }

  ImportRunResult result() {
    if (!_dryRun && takeReports.isEmpty && diagnostics.isNotEmpty) {
      // Early failure before take processing: report still available.
    }
    final reportResult = failed
        ? 'failed'
        : (_dryRun ? 'planned' : 'succeeded');
    final report = buildReport(result: reportResult);
    return ImportRunResult(exitCode: failed ? 1 : 0, report: report);
  }

  Diagnostic _unexpectedError(String resourceId, Object error) => Diagnostic(
    stage: 'import',
    code: 'import.source_failed',
    severity: DiagnosticSeverity.error,
    message: 'Source "$resourceId" failed: $error',
    resourceId: resourceId,
  );
}

final class _TargetCandidate {
  const _TargetCandidate({
    required this.glb,
    required this.targetId,
    required this.targetIndex,
  });

  final SourceJoint glb;
  final String targetId;
  final int targetIndex;
}

final class _DiscoveredSource {
  const _DiscoveredSource({required this.path, required this.format});
  final String path;
  final SourceFormat format;
}

final class _SourceState {
  _SourceState({required this.path, required this.format, required this.role});

  final String path;
  final SourceFormat format;
  String role;
  SourceAsset? asset;
  List<SourceTake>? surrogateTakes;
  Map<String, String>? cachedTakeDigests;
  List<SourceTake>? get availableTakes => surrogateTakes ?? asset?.takes;
  final List<Diagnostic> diagnostics = <Diagnostic>[];
  bool failed = false;
  List<String> takeIds = const <String>[];
}

final class _TakeReportBuilder {
  _TakeReportBuilder({
    required this.state,
    required this.sourcePath,
    required this.take,
    required this.asset,
    required this.profile,
  });

  final _SourceState state;
  final String sourcePath;
  SourceTake take;
  SourceAsset? asset;
  ImportClipOverride? override;
  String clipId = '';
  String takeDigest = '';
  final List<Diagnostic> diagnostics = <Diagnostic>[];
  String? classification;
  double? mappingConfidence;
  double? durationSeconds;
  double? sourceFps;
  int? frameCount;
  Map<String, Object?> settings = const <String, Object?>{};
  Map<String, Object?> metadata = const <String, Object?>{};
  bool failed = false;
  String profile = '';

  set effectiveSettings(Map<String, Object?> value) => settings = value;

  ImportTakeReport toReport(String result, {Map<String, Object?>? output}) =>
      ImportTakeReport(
        source: sourcePath,
        takeId: take.id,
        takeName: take.name,
        clipId: clipId,
        profile: profile,
        result: result,
        settings: Map<String, Object?>.unmodifiable(<String, Object?>{
          ...settings,
          'source': sourcePath,
          if (settings['source'] is String) 'sourceRef': settings['source'],
        }),
        classification: classification,
        mappingConfidence: mappingConfidence,
        durationSeconds: durationSeconds,
        sourceFps: sourceFps,
        frameCount: frameCount,
        output: output,
        metadata: Map<String, Object?>.unmodifiable(metadata),
        diagnostics: List<Diagnostic>.unmodifiable(diagnostics),
      );
}

final class _TakeArtifact {
  const _TakeArtifact({
    required this.clipId,
    required this.outputPath,
    required this.contentId,
    required this.byteLength,
    required this.sha256,
    required this.duration,
    required this.entryMetadata,
    this.payload,
  });

  final String clipId;
  final String outputPath;
  final String contentId;
  final int byteLength;
  final String sha256;
  final double duration;
  final Map<String, Object?> entryMetadata;

  /// Encoded payload for newly converted clips; `null` for cache hits that
  /// stay on disk untouched.
  final Uint8List? payload;
}

final class _TakeFailure implements Exception {
  const _TakeFailure();
}

SourceFormat? _formatForPath(String path) =>
    supportedAnimationExtensions[importPathExtension(path)];

RootMotionPolicy _rootMotionPolicy(String policy) => switch (policy) {
  'preserve' => RootMotionPolicy.preserve,
  'inPlace' => RootMotionPolicy.inPlace,
  'exportedDelta' => RootMotionPolicy.exportedDelta,
  _ => throw _importError(
    'import.invalid_root_policy',
    'Unsupported root motion policy "$policy".',
  ),
};

ContactDetectionSettings _buildContactSettings(Map<String, Object?> overrides) {
  const known = <String>{
    'footHeightThresholdMetres',
    'horizontalSpeedThreshold',
    'verticalSpeedThreshold',
    'hysteresis',
    'minContactDurationSeconds',
    'mergeGapSeconds',
    'leftFootJointId',
    'rightFootJointId',
    'leftHeelJointId',
    'leftToeJointId',
    'rightHeelJointId',
    'rightToeJointId',
    'suppliedStrideMetres',
    'suppliedScaleMetresPerUnit',
    'minConfidence',
    'strideToleranceFraction',
    'sampleRateHz',
    'groundHeightMetres',
    'rootJointId',
    'hipsJointId',
    'inPlaceTravelThresholdMetres',
    'allowNonDistancePlayback',
    'simultaneousOnsetToleranceSeconds',
  };
  for (final key in overrides.keys) {
    if (!known.contains(key)) {
      throw _importError(
        'import.config_invalid',
        'Unknown contactPolicy.settings field "$key".',
        fieldPath: 'contactPolicy.settings.$key',
      );
    }
  }
  double? d(String key) {
    final value = overrides[key];
    if (value == null) return null;
    if (value is! num || !value.toDouble().isFinite) {
      throw _importError(
        'import.config_invalid',
        'contactPolicy.settings.$key must be a finite number.',
        fieldPath: 'contactPolicy.settings.$key',
      );
    }
    return value.toDouble();
  }

  bool? b(String key) {
    final value = overrides[key];
    if (value == null) return null;
    if (value is! bool) {
      throw _importError(
        'import.config_invalid',
        'contactPolicy.settings.$key must be a boolean.',
        fieldPath: 'contactPolicy.settings.$key',
      );
    }
    return value;
  }

  String? s(String key) {
    final value = overrides[key];
    if (value == null) return null;
    if (value is! String) {
      throw _importError(
        'import.config_invalid',
        'contactPolicy.settings.$key must be a string.',
        fieldPath: 'contactPolicy.settings.$key',
      );
    }
    return value;
  }

  const defaults = ContactDetectionSettings();
  return ContactDetectionSettings(
    footHeightThresholdMetres:
        d('footHeightThresholdMetres') ?? defaults.footHeightThresholdMetres,
    horizontalSpeedThreshold:
        d('horizontalSpeedThreshold') ?? defaults.horizontalSpeedThreshold,
    verticalSpeedThreshold:
        d('verticalSpeedThreshold') ?? defaults.verticalSpeedThreshold,
    hysteresis: d('hysteresis') ?? defaults.hysteresis,
    minContactDurationSeconds:
        d('minContactDurationSeconds') ?? defaults.minContactDurationSeconds,
    mergeGapSeconds: d('mergeGapSeconds') ?? defaults.mergeGapSeconds,
    leftFootJointId: s('leftFootJointId') ?? defaults.leftFootJointId,
    rightFootJointId: s('rightFootJointId') ?? defaults.rightFootJointId,
    leftHeelJointId: s('leftHeelJointId') ?? defaults.leftHeelJointId,
    leftToeJointId: s('leftToeJointId') ?? defaults.leftToeJointId,
    rightHeelJointId: s('rightHeelJointId') ?? defaults.rightHeelJointId,
    rightToeJointId: s('rightToeJointId') ?? defaults.rightToeJointId,
    suppliedStrideMetres:
        d('suppliedStrideMetres') ?? defaults.suppliedStrideMetres,
    suppliedScaleMetresPerUnit:
        d('suppliedScaleMetresPerUnit') ?? defaults.suppliedScaleMetresPerUnit,
    minConfidence: d('minConfidence') ?? defaults.minConfidence,
    strideToleranceFraction:
        d('strideToleranceFraction') ?? defaults.strideToleranceFraction,
    sampleRateHz: d('sampleRateHz') ?? defaults.sampleRateHz,
    groundHeightMetres: d('groundHeightMetres') ?? defaults.groundHeightMetres,
    rootJointId: s('rootJointId') ?? defaults.rootJointId,
    hipsJointId: s('hipsJointId') ?? defaults.hipsJointId,
    inPlaceTravelThresholdMetres:
        d('inPlaceTravelThresholdMetres') ??
        defaults.inPlaceTravelThresholdMetres,
    allowNonDistancePlayback:
        b('allowNonDistancePlayback') ?? defaults.allowNonDistancePlayback,
    simultaneousOnsetToleranceSeconds:
        d('simultaneousOnsetToleranceSeconds') ??
        defaults.simultaneousOnsetToleranceSeconds,
  );
}

ContactOverrides? _buildContactOverrides(Map<String, Object?> raw) {
  if (raw.isEmpty) return null;
  List<ContactWindow>? windows;
  List<MotionMarker>? markers;
  double? stride;
  Map<String, Object?> metadata = const <String, Object?>{};
  if (raw.containsKey('contactWindows')) {
    final list = raw['contactWindows'];
    if (list is! List) {
      throw _importError(
        'import.config_invalid',
        'contactPolicy.overrides.contactWindows must be a list.',
      );
    }
    windows = <ContactWindow>[];
    for (var i = 0; i < list.length; i++) {
      final item = list[i];
      if (item is! Map) {
        throw _importError(
          'import.config_invalid',
          'contactWindows[$i] must be an object.',
        );
      }
      final map = Map<String, Object?>.from(item);
      for (final key in map.keys) {
        if (!const <String>{
          'id',
          'side',
          'startTime',
          'endTime',
          'loaded',
        }.contains(key)) {
          throw _importError(
            'import.config_invalid',
            'Unknown contactWindows[$i] field "$key".',
          );
        }
      }
      final id = map['id'];
      final side = map['side'];
      final start = map['startTime'];
      final end = map['endTime'];
      final loaded = map['loaded'];
      if (id is! String ||
          side is! String ||
          start is! num ||
          end is! num ||
          (loaded != null && loaded is! bool)) {
        throw _importError(
          'import.config_invalid',
          'contactWindows[$i] requires string id/side and numeric '
              'startTime/endTime.',
        );
      }
      windows.add(
        ContactWindow(
          id: id,
          side: side,
          startTime: start.toDouble(),
          endTime: end.toDouble(),
          loaded: loaded as bool? ?? false,
        ),
      );
    }
  }
  if (raw.containsKey('markers')) {
    final list = raw['markers'];
    if (list is! List) {
      throw _importError(
        'import.config_invalid',
        'contactPolicy.overrides.markers must be a list.',
      );
    }
    markers = <MotionMarker>[];
    for (var i = 0; i < list.length; i++) {
      final item = list[i];
      if (item is! Map) {
        throw _importError(
          'import.config_invalid',
          'markers[$i] must be an object.',
        );
      }
      final map = Map<String, Object?>.from(item);
      for (final key in map.keys) {
        if (!const <String>{
          'id',
          'time',
          'bone',
          'side',
          'confidence',
          'metadata',
        }.contains(key)) {
          throw _importError(
            'import.config_invalid',
            'Unknown markers[$i] field "$key".',
          );
        }
      }
      final id = map['id'];
      final time = map['time'];
      final bone = map['bone'];
      final side = map['side'];
      final confidence = map['confidence'];
      final metadataRaw = map['metadata'];
      if (id is! String ||
          time is! num ||
          (bone != null && bone is! String) ||
          (side != null && side is! String) ||
          (confidence != null && confidence is! num) ||
          (metadataRaw != null && metadataRaw is! Map)) {
        throw _importError(
          'import.config_invalid',
          'markers[$i] requires string id, numeric time and optional '
              'bone/side/confidence/metadata.',
        );
      }
      markers.add(
        MotionMarker(
          id: id,
          time: time.toDouble(),
          bone: bone as String?,
          side: side as String?,
          confidence: (confidence as num?)?.toDouble() ?? 1,
          metadata: metadataRaw == null
              ? const <String, Object?>{}
              : Map<String, Object?>.unmodifiable(
                  Map<String, Object?>.from(metadataRaw as Map),
                ),
        ),
      );
    }
  }
  if (raw.containsKey('strideMetres')) {
    final value = raw['strideMetres'];
    if (value is! num || !value.toDouble().isFinite) {
      throw _importError(
        'import.config_invalid',
        'contactPolicy.overrides.strideMetres must be a finite number.',
      );
    }
    stride = value.toDouble();
  }
  if (raw.containsKey('metadata')) {
    final value = raw['metadata'];
    if (value is! Map) {
      throw _importError(
        'import.config_invalid',
        'contactPolicy.overrides.metadata must be an object.',
      );
    }
    metadata = Map<String, Object?>.unmodifiable(
      Map<String, Object?>.from(value),
    );
  }
  return ContactOverrides(
    contactWindows: windows == null
        ? null
        : List<ContactWindow>.unmodifiable(windows),
    markers: markers == null ? null : List<MotionMarker>.unmodifiable(markers),
    strideMetres: stride,
    metadata: metadata,
  );
}

MotionClip _cloneClip(
  MotionClip clip, {
  String? id,
  Map<String, Object?>? metadata,
}) {
  return MotionClip(
    id: id ?? clip.id,
    skeletonFingerprint: clip.skeletonFingerprint,
    duration: clip.duration,
    tracks: clip.tracks,
    curves: clip.curves,
    markers: clip.markers,
    contactWindows: clip.contactWindows,
    rootTrack: clip.rootTrack,
    metadata: metadata == null
        ? clip.metadata
        : Map<String, Object?>.unmodifiable(metadata),
  );
}

SceneLocomotionException _importError(
  String code,
  String message, {
  String? resourceId,
  String? nodeId,
  String? fieldPath,
  String? remediation,
}) {
  final diagnostic = Diagnostic(
    stage: 'import',
    code: code,
    severity: DiagnosticSeverity.error,
    message: message,
    resourceId: resourceId,
    nodeId: nodeId,
    fieldPath: fieldPath,
    remediation: remediation,
  );
  return SceneLocomotionException(<Diagnostic>[diagnostic], message: message);
}

extension on Diagnostic {
  SceneLocomotionException toException() =>
      SceneLocomotionException(<Diagnostic>[this], message: message);
}
