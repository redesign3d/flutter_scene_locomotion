/// Headless Blender FBX bridge for the authoring import pipeline.
///
/// This file is authoring-only code: it is not exported from
/// `lib/flutter_scene_locomotion.dart` and must never be reachable from the runtime
/// barrel. It launches `tool/blender/fbx_bridge.py` with an explicit argument
/// list (no shell), a factory-startup headless Blender process, disabled script
/// auto-execution and isolated temporary files, then converts the bridge's
/// JSON description into the canonical [SourceAsset] model.
///
/// All Blender-specific logic lives in `tool/blender/`; this Dart layer only
/// resolves the packaged bridge and executable, enforces timeouts and
/// cancellation, validates the bridge protocol and builds immutable source
/// types. Failures are surfaced as [SceneLocomotionException] with stable
/// `import.fbx` diagnostics naming the source or executable.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import '../animation/motion_clip.dart';
import '../core/diagnostics.dart';
import 'source_model.dart';

const String _stage = 'import.fbx';
const String _bridgeRelativePath = 'tool/blender/fbx_bridge.py';
const int _bridgeProtocolVersion = 1;

/// Probed Blender executable and FBX bridge capability description.
final class BlenderInfo {
  const BlenderInfo({
    required this.executable,
    required this.version,
    required this.supported,
    this.supportedVersions = const <String>[],
  });

  /// Resolved absolute executable path used for the probe.
  final String executable;

  /// Normalized `major.minor.patch` Blender version reported by the bridge.
  final String version;

  /// Whether this version and its FBX/glTF operators are supported.
  final bool supported;

  /// Blender versions explicitly exercised by the test suite.
  final List<String> supportedVersions;
}

/// Imports FBX sources through the packaged headless Blender bridge.
final class BlenderFbxImporter {
  BlenderFbxImporter._();

  /// Bridge protocol version expected from `tool/blender/fbx_bridge.py`.
  static const int bridgeProtocolVersion = _bridgeProtocolVersion;

  /// Blender versions exercised by the repository's FBX bridge tests.
  static const List<String> testedBlenderVersions = <String>['4.2.2', '5.3.0'];

  /// Common macOS Blender application bundle paths, checked in order after
  /// `BLENDER_BIN` and `PATH`.
  static const List<String> commonMacBlenderPaths = <String>[
    '/Applications/Blender.app/Contents/MacOS/Blender',
    '/Applications/Blender 2.app/Contents/MacOS/Blender',
    '/Applications/Blender 3.app/Contents/MacOS/Blender',
    '/Applications/Blender 4.app/Contents/MacOS/Blender',
    '/Applications/Blender 5.app/Contents/MacOS/Blender',
    '/Applications/Blender 6.app/Contents/MacOS/Blender',
  ];

  /// Whether [version] is inside the bridge's supported Blender range.
  ///
  /// The bridge targets the Blender 4.2+ and 5.x Python operator surface. Only
  /// [testedBlenderVersions] are recorded as tested evidence; other versions in
  /// the range are accepted after the capability probe confirms the FBX
  /// importer and glTF exporter operators exist.
  static bool isSupportedBlenderVersion(String version) {
    final match = RegExp(r'^(\d+)\.(\d+)\.(\d+)').firstMatch(version.trim());
    if (match == null) return false;
    final major = int.parse(match.group(1)!);
    final minor = int.parse(match.group(2)!);
    if (major == 4) return minor >= 2;
    return major == 5;
  }

  /// Resolves a Blender executable and probes its version and bridge support.
  ///
  /// Resolution order: explicit [executable], `BLENDER_BIN`, `blender` on
  /// `PATH`, then [commonMacBlenderPaths].
  static Future<BlenderInfo> probe({
    String? executable,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final script = await _resolveBridgeScript();
    if (script == null) {
      throw _exception(
        'fbx.bridge_missing',
        'Packaged Blender bridge "$_bridgeRelativePath" could not be resolved '
            'from the flutter_scene_locomotion package.',
        remediation:
            'Keep tool/blender/fbx_bridge.py inside the flutter_scene_locomotion '
            'package checkout.',
      );
    }
    return _probeResolved(
      executable: executable,
      timeout: timeout,
      sourcePath: null,
      scriptPath: script,
    );
  }

  /// Imports one FBX file into the canonical [SourceAsset] model.
  ///
  /// [takeNames] selects takes by derived take name or exact raw action name;
  /// an empty list selects every eligible take. Multiple armatures or
  /// colliding take names fail with structured diagnostics until
  /// [sourceRigOverrides] (reserved key `'armature'`) or raw action names
  /// select them explicitly. [profile] `'mixamo'` strips `mixamorig:`/
  /// `mixamorigN:` prefixes; `'generic'` and `'raw'` preserve raw bone names
  /// as pass-through canonical names. `includeEmbeddedActions` controls
  /// actions carried by a skinned rig; `includeCharacter` exports the
  /// character GLB once.
  static Future<SourceAsset> importFile({
    required String path,
    required String id,
    String? executable,
    List<String> takeNames = const <String>[],
    bool includeCharacter = false,
    bool includeEmbeddedActions = true,
    String profile = 'mixamo',
    Map<String, String> sourceRigOverrides = const <String, String>{},
    Duration timeout = const Duration(minutes: 2),
    void Function(String line)? onLog,
    Future<void>? cancellation,
  }) async {
    if (path.trim().isEmpty) {
      throw _exception(
        'fbx.source_missing',
        'FBX source path must not be empty.',
        resourceId: path,
        fieldPath: 'path',
      );
    }
    final sourceFile = File(path);
    if (!sourceFile.existsSync()) {
      throw _exception(
        'fbx.source_missing',
        'FBX source file does not exist: "$path".',
        resourceId: path,
        fieldPath: 'path',
        remediation: 'Provide an existing FBX file path.',
      );
    }
    final script = await _resolveBridgeScript();
    if (script == null) {
      throw _exception(
        'fbx.bridge_missing',
        'Packaged Blender bridge "$_bridgeRelativePath" could not be resolved '
            'from the flutter_scene_locomotion package while importing "$path".',
        resourceId: path,
        remediation:
            'Keep tool/blender/fbx_bridge.py inside the flutter_scene_locomotion '
            'package checkout.',
      );
    }
    final probeTimeout = timeout < const Duration(seconds: 30)
        ? timeout
        : const Duration(seconds: 30);
    final info = await _probeResolved(
      executable: executable,
      timeout: probeTimeout,
      sourcePath: path,
      scriptPath: script,
    );
    if (!info.supported) {
      throw _exception(
        'fbx.blender_unsupported',
        'Blender ${info.version} at "${info.executable}" is not a supported '
            'FBX bridge configuration for source "$path". Tested versions: '
            '${info.supportedVersions.join(', ')}; supported range is '
            '4.2.0 <= version < 6.0.0.',
        resourceId: path,
        fieldPath: 'executable',
        remediation:
            'Install a tested Blender version '
            '(${info.supportedVersions.join(', ')}), pass the executable path, '
            'or set BLENDER_BIN.',
      );
    }

    final tempDir = await Directory.systemTemp.createTemp('sl_fbx_');
    try {
      final copiedInput = await sourceFile.copy(
        _joinPath(tempDir.path, 'input.fbx'),
      );
      final requestPath = _joinPath(tempDir.path, 'request.json');
      final resultPath = _joinPath(tempDir.path, 'result.json');
      final characterPath = _joinPath(tempDir.path, 'character.glb');
      final request = <String, Object?>{
        'input': copiedInput.path,
        'profile': profile,
        'takeNames': List<String>.of(takeNames),
        'includeCharacter': includeCharacter,
        'includeEmbeddedActions': includeEmbeddedActions,
        'sourceRigOverrides': Map<String, String>.of(sourceRigOverrides),
        if (includeCharacter) 'characterOut': characterPath,
      };
      await File(requestPath).writeAsString(jsonEncode(request));
      final args = _buildBridgeArguments(script, <String>[
        'import',
        '--request',
        requestPath,
        '--out',
        resultPath,
      ]);
      final outcome = await _invokeProcess(
        executable: info.executable,
        arguments: args,
        workingDirectory: tempDir.path,
        timeout: timeout,
        cancellation: cancellation,
        onLog: onLog,
        sourcePath: path,
      );
      if (outcome.cancelled) {
        throw _exception(
          'fbx.cancelled',
          'FBX import was cancelled for source "$path".',
          resourceId: path,
          remediation: 'Retry the import without cancelling the operation.',
        );
      }
      if (outcome.timedOut) {
        throw _exception(
          'fbx.blender_timeout',
          'Blender import timed out after ${timeout.inMilliseconds} ms for '
              'source "$path".',
          resourceId: path,
          fieldPath: 'timeout',
          remediation:
              'Increase timeout or inspect the source file for blocking FBX '
              'import behavior.',
        );
      }
      final result = _readJsonMap(resultPath);
      if (result == null) {
        throw _exception(
          'fbx.bridge_failed',
          'Blender bridge exited with code ${outcome.exitCode} for source '
              '"$path" without a valid result JSON.${outcome.stderrSuffix}',
          resourceId: path,
          remediation:
              'Inspect the Blender log output and verify the bridge script is '
              'compatible with the selected Blender version.',
        );
      }
      if (result['ok'] != true) {
        final error = result['error'];
        if (error is Map) {
          _throwBridgeError(error.cast<String, Object?>(), sourcePath: path);
        }
        throw _exception(
          'fbx.bridge_failed',
          'Blender bridge reported failure for source "$path".'
              '${outcome.stderrSuffix}',
          resourceId: path,
        );
      }
      if (outcome.exitCode != 0) {
        throw _exception(
          'fbx.bridge_failed',
          'Blender bridge exited with code ${outcome.exitCode} for source '
              '"$path" despite reporting success.${outcome.stderrSuffix}',
          resourceId: path,
        );
      }
      final protocol = result['bridgeVersion'];
      if (protocol is! int || protocol != _bridgeProtocolVersion) {
        throw _exception(
          'fbx.invalid_result',
          'Blender bridge protocol version "$protocol" is incompatible with '
              'expected version $_bridgeProtocolVersion for source "$path".',
          resourceId: path,
        );
      }
      Uint8List? characterBytes;
      if (includeCharacter) {
        final characterFile = File(characterPath);
        if (!characterFile.existsSync()) {
          throw _exception(
            'fbx.character_export_failed',
            'Blender reported character export success but "$path" did not '
                'produce character GLB bytes.',
            resourceId: path,
          );
        }
        characterBytes = characterFile.readAsBytesSync();
        if (characterBytes.length < 12 ||
            String.fromCharCodes(characterBytes.sublist(0, 4)) != 'glTF') {
          throw _exception(
            'fbx.character_export_failed',
            'Exported character GLB for source "$path" is not valid GLB data.',
            resourceId: path,
          );
        }
      }
      return _parseAsset(
        result,
        id: id,
        sourcePath: path,
        includeCharacter: includeCharacter,
        profile: profile,
        characterBytes: characterBytes,
      );
    } on FileSystemException catch (error) {
      throw _exception(
        'fbx.source_unreadable',
        'Failed to read or copy FBX source "$path": ${error.message}.',
        resourceId: path,
        fieldPath: 'path',
        remediation: 'Verify the FBX file is readable and retry the import.',
      );
    } finally {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {
        // Best-effort cleanup of isolated temporary files.
      }
    }
  }

  static Future<BlenderInfo> _probeResolved({
    required String? executable,
    required Duration timeout,
    required String? sourcePath,
    required String scriptPath,
  }) async {
    final resolved = _resolveExecutable(explicit: executable);
    final resourceId = sourcePath ?? executable ?? resolved ?? 'blender';
    if (resolved == null) {
      throw _exception(
        'fbx.blender_missing',
        sourcePath == null
            ? 'No Blender executable found. Checked BLENDER_BIN, "blender" on '
                  'PATH, and common macOS application paths '
                  '(${commonMacBlenderPaths.join(', ')}).'
            : 'No Blender executable found while importing "$sourcePath". '
                  'Checked BLENDER_BIN, "blender" on PATH, and common macOS '
                  'application paths '
                  '(${commonMacBlenderPaths.join(', ')}).',
        resourceId: resourceId,
        fieldPath: 'executable',
        remediation:
            'Install Blender 4.2 LTS or 5.x, pass executable: "<path>", or set '
            'BLENDER_BIN.',
      );
    }
    final tempDir = await Directory.systemTemp.createTemp('sl_fbx_probe_');
    try {
      final outPath = _joinPath(tempDir.path, 'probe.json');
      final args = _buildBridgeArguments(scriptPath, <String>[
        'probe',
        '--out',
        outPath,
      ]);
      final outcome = await _invokeProcess(
        executable: resolved,
        arguments: args,
        workingDirectory: tempDir.path,
        timeout: timeout,
        cancellation: null,
        onLog: null,
        sourcePath: sourcePath,
      );
      if (outcome.timedOut) {
        throw _exception(
          'fbx.blender_timeout',
          sourcePath == null
              ? 'Blender probe timed out after ${timeout.inMilliseconds} ms '
                    'for executable "$resolved".'
              : 'Blender probe timed out after ${timeout.inMilliseconds} ms '
                    'for source "$sourcePath".',
          resourceId: resourceId,
          fieldPath: 'timeout',
          remediation:
              'Increase timeout or verify the Blender executable runs.',
        );
      }
      final result = _readJsonMap(outPath);
      if (result == null || outcome.exitCode != 0 || result['ok'] != true) {
        final bridgeError = result?['error'];
        final detail = bridgeError is Map
            ? ' ${bridgeError['code']}: ${bridgeError['message']}'
            : outcome.stderrSuffix;
        throw _exception(
          'fbx.probe_failed',
          sourcePath == null
              ? 'Blender probe failed for executable "$resolved" '
                    '(exit ${outcome.exitCode}).$detail'
              : 'Blender probe failed for source "$sourcePath" using '
                    'executable "$resolved" (exit ${outcome.exitCode}).$detail',
          resourceId: resourceId,
          fieldPath: 'executable',
          remediation:
              'Verify the executable is a working Blender 4.2 LTS or 5.x '
              'installation.',
        );
      }
      final rawVersion = result['blenderVersion'];
      if (rawVersion is! String || rawVersion.trim().isEmpty) {
        throw _exception(
          'fbx.probe_failed',
          'Blender probe returned no version for executable "$resolved".',
          resourceId: resourceId,
        );
      }
      final version = rawVersion.trim();
      final supported =
          isSupportedBlenderVersion(version) &&
          result['fbxImporter'] is String &&
          result['hasGltfExporter'] == true;
      return BlenderInfo(
        executable: resolved,
        version: version,
        supported: supported,
        supportedVersions: List<String>.unmodifiable(testedBlenderVersions),
      );
    } finally {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {
        // Best-effort cleanup of isolated probe files.
      }
    }
  }

  static List<String> _buildBridgeArguments(
    String scriptPath,
    List<String> tail,
  ) {
    return <String>[
      '--background',
      '--factory-startup',
      '--disable-autoexec',
      '--python-exit-code',
      '1',
      '--python',
      scriptPath,
      '--',
      ...tail,
    ];
  }

  static Future<_ProcessOutcome> _invokeProcess({
    required String executable,
    required List<String> arguments,
    required String workingDirectory,
    required Duration timeout,
    required Future<void>? cancellation,
    required void Function(String line)? onLog,
    required String? sourcePath,
  }) async {
    final Process process;
    try {
      process = await Process.start(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        runInShell: false,
      );
    } on ProcessException catch (error) {
      throw _exception(
        'fbx.blender_missing',
        sourcePath == null
            ? 'Failed to start Blender executable "$executable": '
                  '${error.message}.'
            : 'Failed to start Blender executable "$executable" while '
                  'importing "$sourcePath": ${error.message}.',
        resourceId: sourcePath ?? executable,
        fieldPath: 'executable',
        remediation:
            'Verify the Blender executable exists and is runnable, or configure '
            'a valid path via executable or BLENDER_BIN.',
      );
    }
    final stderrTail = StringBuffer();
    var timedOut = false;
    var cancelled = false;
    var finished = false;
    void killProcess() {
      if (finished) return;
      try {
        process.kill(ProcessSignal.sigkill);
      } catch (_) {
        // Process already exited.
      }
    }

    final timer = Timer(timeout, () {
      timedOut = true;
      killProcess();
    });
    if (cancellation != null) {
      unawaited(
        cancellation.then((_) {
          if (finished) return;
          cancelled = true;
          killProcess();
        }, onError: (Object _) {}),
      );
    }
    final stdoutDone = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .forEach((line) {
          onLog?.call(line);
        });
    final stderrDone = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .forEach((line) {
          onLog?.call(line);
          stderrTail.write('$line\n');
          final text = stderrTail.toString();
          if (text.length > 6000) {
            stderrTail
              ..clear()
              ..write(text.substring(text.length - 6000));
          }
        });
    final exitCode = await process.exitCode;
    await Future.wait<void>(<Future<void>>[stdoutDone, stderrDone]);
    timer.cancel();
    finished = true;
    return _ProcessOutcome(
      exitCode: exitCode,
      stderrTail: stderrTail.toString().trim(),
      timedOut: timedOut,
      cancelled: cancelled,
    );
  }

  static SourceAsset _parseAsset(
    Map<String, Object?> result, {
    required String id,
    required String sourcePath,
    required bool includeCharacter,
    required String profile,
    required Uint8List? characterBytes,
  }) {
    final basisRaw = result['basis'];
    if (basisRaw is! Map) {
      throw _invalidResult(sourcePath, 'basis is missing');
    }
    final basis = SourceBasis.fromJson(basisRaw.cast<String, Object?>());
    final skeletonRaw = result['skeleton'];
    if (skeletonRaw is! Map) {
      throw _invalidResult(sourcePath, 'skeleton is missing');
    }
    final skeletonMap = skeletonRaw.cast<String, Object?>();
    final skeleton = _parseSkeleton(skeletonMap, sourcePath);
    final takesRaw = result['takes'];
    if (takesRaw is! List) {
      throw _invalidResult(sourcePath, 'takes is missing');
    }
    final takes = <SourceTake>[];
    final jointIds = <String>{for (final joint in skeleton.joints) joint.id};
    for (final rawTake in takesRaw) {
      if (rawTake is! Map) {
        throw _invalidResult(sourcePath, 'take entry is not an object');
      }
      takes.add(
        _parseTake(
          rawTake.cast<String, Object?>(),
          skeleton: skeleton,
          jointIds: jointIds,
          sourcePath: sourcePath,
          profile: profile,
        ),
      );
    }
    final metadata = <String, Object?>{
      'profile': profile,
      'namespace': skeleton.metadata['namespace'],
      'namespacePrefixes': skeleton.metadata['namespacePrefixes'],
      'axes': basis.toJson(),
      'unitScaleMetres': basis.unitScaleMetres,
      'blenderVersion': result['blenderVersion'],
      'bridgeVersion': result['bridgeVersion'],
      if (result['enumerate'] is Map)
        'enumerate': _freezeJson(result['enumerate']),
      if (result['characterExport'] is Map)
        'characterExport': _freezeJson(result['characterExport']),
    };
    return SourceAsset(
      format: SourceFormat.fbx,
      basis: basis,
      skeleton: skeleton,
      takes: List<SourceTake>.unmodifiable(takes),
      characterGlbBytes: includeCharacter ? characterBytes : null,
      characterGlbName: includeCharacter ? '$id.glb' : null,
      sourcePath: sourcePath,
      metadata: Map<String, Object?>.unmodifiable(metadata),
    );
  }

  static SourceSkeleton _parseSkeleton(
    Map<String, Object?> raw,
    String sourcePath,
  ) {
    final jointsRaw = raw['joints'];
    if (jointsRaw is! List || jointsRaw.isEmpty) {
      throw _invalidResult(sourcePath, 'skeleton.joints is missing or empty');
    }
    final joints = <SourceJoint>[];
    final seenIds = <String>{};
    for (final entry in jointsRaw) {
      if (entry is! Map) {
        throw _invalidResult(
          sourcePath,
          'skeleton joint entry is not an object',
        );
      }
      final joint = entry.cast<String, Object?>();
      final jointId = _readString(joint['id'], sourcePath, 'joint id');
      if (!seenIds.add(jointId)) {
        throw _invalidResult(
          sourcePath,
          'duplicate source joint id "$jointId"',
        );
      }
      final parentId = joint['parentId'];
      if (parentId != null && parentId is! String) {
        throw _invalidResult(
          sourcePath,
          'joint "$jointId" parentId is invalid',
        );
      }
      final metadata = joint['metadata'];
      joints.add(
        SourceJoint(
          id: jointId,
          name: _readString(joint['name'], sourcePath, 'joint name'),
          path: _readString(joint['path'], sourcePath, 'joint path'),
          parentId: parentId as String?,
          restTranslation: _readVector(
            joint['restTranslation'],
            3,
            sourcePath,
            'joint "$jointId" restTranslation',
          ),
          restRotation: _readVector(
            joint['restRotation'],
            4,
            sourcePath,
            'joint "$jointId" restRotation',
          ),
          restScale: _readVector(
            joint['restScale'],
            3,
            sourcePath,
            'joint "$jointId" restScale',
          ),
          isSkinJoint: joint['isSkinJoint'] as bool? ?? false,
          tags: const <String>[],
          metadata: metadata is Map
              ? _freezeJsonMap(metadata)
              : const <String, Object?>{},
        ),
      );
    }
    final skinsRaw = raw['skins'];
    final skins = <SourceSkin>[];
    if (skinsRaw is List) {
      for (final entry in skinsRaw) {
        if (entry is! Map) {
          throw _invalidResult(sourcePath, 'skin entry is not an object');
        }
        final skinMap = entry.cast<String, Object?>();
        final jointIdsRaw = skinMap['jointIds'];
        final matricesRaw = skinMap['inverseBindMatrices'];
        if (jointIdsRaw is! List || matricesRaw is! List) {
          throw _invalidResult(sourcePath, 'skin palette is malformed');
        }
        final palette = <String>[];
        for (final jointId in jointIdsRaw) {
          if (jointId is! String || !seenIds.contains(jointId)) {
            throw _invalidResult(
              sourcePath,
              'skin joint id "$jointId" is not a skeleton joint',
            );
          }
          palette.add(jointId);
        }
        if (palette.length != matricesRaw.length) {
          throw _invalidResult(
            sourcePath,
            'skin jointIds and inverseBindMatrices lengths differ',
          );
        }
        final matrices = <List<double>>[];
        for (final matrix in matricesRaw) {
          matrices.add(
            _readVector(matrix, 16, sourcePath, 'skin inverse bind matrix'),
          );
        }
        skins.add(
          SourceSkin(
            name: _readString(skinMap['name'], sourcePath, 'skin name'),
            jointIds: List<String>.unmodifiable(palette),
            inverseBindMatrices: List<List<double>>.unmodifiable(matrices),
          ),
        );
      }
    }
    final metadata = raw['metadata'];
    return SourceSkeleton(
      name: _readString(raw['name'], sourcePath, 'skeleton name'),
      joints: List<SourceJoint>.unmodifiable(joints),
      skins: List<SourceSkin>.unmodifiable(skins),
      metadata: metadata is Map
          ? _freezeJsonMap(metadata)
          : const <String, Object?>{},
    );
  }

  static SourceTake _parseTake(
    Map<String, Object?> raw, {
    required SourceSkeleton skeleton,
    required Set<String> jointIds,
    required String sourcePath,
    required String profile,
  }) {
    final name = _readString(raw['name'], sourcePath, 'take name');
    final rawActionName = raw['action'] is String
        ? raw['action'] as String
        : name;
    final frameCount = raw['frameCount'];
    if (frameCount is! int || frameCount < 1) {
      throw _invalidResult(sourcePath, 'take "$name" frameCount is invalid');
    }
    final fps = _readFiniteDouble(raw['fps'], sourcePath, 'take "$name" fps');
    if (fps <= 0) {
      throw _invalidResult(sourcePath, 'take "$name" fps must be positive');
    }
    final duration = _readFiniteDouble(
      raw['duration'],
      sourcePath,
      'take "$name" duration',
    );
    if (duration < 0) {
      throw _invalidResult(sourcePath, 'take "$name" duration is negative');
    }
    final timesRaw = raw['times'];
    if (timesRaw is! List || timesRaw.length != frameCount) {
      throw _invalidResult(
        sourcePath,
        'take "$name" times length does not match frameCount',
      );
    }
    final times = <double>[];
    var previousTime = -double.infinity;
    for (var i = 0; i < frameCount; i++) {
      final time = _readFiniteDouble(
        timesRaw[i],
        sourcePath,
        'take "$name" time[$i]',
      );
      if (time <= previousTime) {
        throw _invalidResult(
          sourcePath,
          'take "$name" sample times are not strictly increasing',
        );
      }
      previousTime = time;
      times.add(time);
    }
    final frozenTimes = List<double>.unmodifiable(times);
    final jointsRaw = raw['joints'];
    if (jointsRaw is! List) {
      throw _invalidResult(sourcePath, 'take "$name" joints are missing');
    }
    final tracks = <SourceTrack>[];
    final seenJoints = <String>{};
    for (final entry in jointsRaw) {
      if (entry is! Map) {
        throw _invalidResult(sourcePath, 'take "$name" joint entry malformed');
      }
      final jointMap = entry.cast<String, Object?>();
      final jointId = _readString(
        jointMap['id'],
        sourcePath,
        'take "$name" joint id',
      );
      if (!jointIds.contains(jointId) || !seenJoints.add(jointId)) {
        throw _invalidResult(
          sourcePath,
          'take "$name" references unknown or duplicate joint "$jointId"',
        );
      }
      final translation = _readFlatKeys(
        jointMap['translation'],
        frameCount,
        3,
        sourcePath,
        'take "$name" joint "$jointId" translation',
      );
      final rotation = _readFlatKeys(
        jointMap['rotation'],
        frameCount,
        4,
        sourcePath,
        'take "$name" joint "$jointId" rotation',
      );
      final scale = _readFlatKeys(
        jointMap['scale'],
        frameCount,
        3,
        sourcePath,
        'take "$name" joint "$jointId" scale',
      );
      tracks.add(
        SourceTrack(
          jointId: jointId,
          channel: MotionChannel.translation,
          interpolation: MotionInterpolation.linear,
          times: frozenTimes,
          values: translation,
        ),
      );
      tracks.add(
        SourceTrack(
          jointId: jointId,
          channel: MotionChannel.rotation,
          interpolation: MotionInterpolation.linear,
          times: frozenTimes,
          values: rotation,
        ),
      );
      tracks.add(
        SourceTrack(
          jointId: jointId,
          channel: MotionChannel.scale,
          interpolation: MotionInterpolation.linear,
          times: frozenTimes,
          values: scale,
        ),
      );
    }
    if (seenJoints.length != jointIds.length) {
      throw _invalidResult(
        sourcePath,
        'take "$name" does not provide tracks for every skeleton joint',
      );
    }
    final embedded = raw['embedded'] == true;
    final isSkinned = skeleton.skins.isNotEmpty;
    final metadata = <String, Object?>{
      'action': rawActionName,
      'takeName': name,
      'profile': profile,
      'namespace': raw['namespace'],
      'embedded': embedded,
      'fps': fps,
      'fpsBase': raw['fpsBase'],
      'frameStart': raw['frameStart'],
      'frameEnd': raw['frameEnd'],
      'frameCount': frameCount,
    };
    return SourceTake(
      id: name,
      name: name,
      duration: duration,
      sourceFps: fps,
      frameCount: frameCount,
      tracks: List<SourceTrack>.unmodifiable(tracks),
      events: const <SourceEvent>[],
      sourceSkeleton: isSkinned ? null : skeleton,
      metadata: Map<String, Object?>.unmodifiable(metadata),
    );
  }

  static String? _resolveExecutable({String? explicit}) {
    if (explicit != null && explicit.trim().isNotEmpty) {
      return explicit;
    }
    final environment = Platform.environment;
    final fromEnv = environment['BLENDER_BIN'];
    if (fromEnv != null && fromEnv.trim().isNotEmpty) {
      return fromEnv;
    }
    final pathVariable = environment['PATH'] ?? '';
    final separator = Platform.isWindows ? ';' : ':';
    for (final directory in pathVariable.split(separator)) {
      if (directory.isEmpty) continue;
      final candidate = _joinPath(directory, 'blender');
      if (_isExecutableFile(candidate)) return candidate;
    }
    final home = environment['HOME'];
    final candidates = <String>[
      ...commonMacBlenderPaths,
      if (home != null && home.isNotEmpty)
        _joinPath(home, 'Applications/Blender.app/Contents/MacOS/Blender'),
    ];
    for (final candidate in candidates) {
      if (_isExecutableFile(candidate)) return candidate;
    }
    return null;
  }

  static Future<String?> _resolveBridgeScript() async {
    try {
      final packageUri = await Isolate.resolvePackageUri(
        Uri.parse(
          'package:flutter_scene_locomotion/flutter_scene_locomotion.dart',
        ),
      );
      if (packageUri != null && packageUri.scheme == 'file') {
        final packageFile = File.fromUri(packageUri);
        final root = packageFile.parent.parent.path;
        final script = _joinPath(root, _bridgeRelativePath);
        if (File(script).existsSync()) return File(script).absolute.path;
      }
    } catch (_) {
      // Fall through to script-relative discovery.
    }
    try {
      var directory = File.fromUri(Platform.script).parent;
      for (var depth = 0; depth < 8; depth++) {
        final script = _joinPath(directory.path, _bridgeRelativePath);
        if (File(script).existsSync()) return File(script).absolute.path;
        final parent = directory.parent;
        if (parent.path == directory.path) break;
        directory = parent;
      }
    } catch (_) {
      // No package or script location available.
    }
    return null;
  }

  static bool _isExecutableFile(String path) {
    final stat = FileStat.statSync(path);
    if (stat.type != FileSystemEntityType.file) return false;
    if (Platform.isWindows) return true;
    return (stat.mode & 0x49) != 0;
  }

  static String _joinPath(String directory, String child) {
    if (directory.endsWith(Platform.pathSeparator)) return '$directory$child';
    return '$directory${Platform.pathSeparator}$child';
  }

  static Map<String, Object?>? _readJsonMap(String path) {
    final file = File(path);
    if (!file.existsSync()) return null;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is Map) return decoded.cast<String, Object?>();
    } catch (_) {
      return null;
    }
    return null;
  }

  static Never _throwBridgeError(
    Map<String, Object?> error, {
    required String sourcePath,
  }) {
    final code = error['code'] is String ? error['code'] as String : 'error';
    final message = error['message'] is String
        ? error['message'] as String
        : 'Blender bridge reported an error.';
    final remediation = error['remediation'] is String
        ? error['remediation'] as String
        : null;
    final fieldPath = switch (code) {
      'ambiguous_armature' ||
      'armature_not_found' ||
      'invalid_override' ||
      'namespace_collision' => 'sourceRigOverrides',
      'unknown_profile' => 'profile',
      'ambiguous_take' ||
      'take_not_found' ||
      'take_excluded' ||
      'invalid_action' => 'takeNames',
      'missing_character_mesh' ||
      'character_export_failed' => 'includeCharacter',
      'import_failed' => 'path',
      _ => null,
    };
    throw _exception(
      'fbx.$code',
      'FBX import failed for source "$sourcePath": $message',
      resourceId: sourcePath,
      fieldPath: fieldPath,
      remediation: remediation,
    );
  }

  static String _readString(Object? value, String sourcePath, String field) {
    if (value is String && value.isNotEmpty) return value;
    throw _invalidResult(sourcePath, '$field is missing or not a string');
  }

  static double _readFiniteDouble(
    Object? value,
    String sourcePath,
    String field,
  ) {
    if (value is num && value.toDouble().isFinite) return value.toDouble();
    throw _invalidResult(sourcePath, '$field is not a finite number');
  }

  static List<double> _readVector(
    Object? value,
    int length,
    String sourcePath,
    String field,
  ) {
    if (value is! List || value.length != length) {
      throw _invalidResult(sourcePath, '$field must have $length components');
    }
    final result = <double>[];
    for (var i = 0; i < length; i++) {
      final component = value[i];
      if (component is! num || !component.toDouble().isFinite) {
        throw _invalidResult(sourcePath, '$field[$i] is not finite');
      }
      result.add(component.toDouble());
    }
    return List<double>.unmodifiable(result);
  }

  static List<double> _readFlatKeys(
    Object? value,
    int keyCount,
    int components,
    String sourcePath,
    String field,
  ) {
    if (value is! List || value.length != keyCount) {
      throw _invalidResult(sourcePath, '$field must have $keyCount keys');
    }
    final flattened = <double>[];
    for (var key = 0; key < keyCount; key++) {
      final entry = value[key];
      if (entry is! List || entry.length != components) {
        throw _invalidResult(
          sourcePath,
          '$field[$key] must have $components components',
        );
      }
      for (var component = 0; component < components; component++) {
        final number = entry[component];
        if (number is! num || !number.toDouble().isFinite) {
          throw _invalidResult(
            sourcePath,
            '$field[$key][$component] is not finite',
          );
        }
        flattened.add(number.toDouble());
      }
    }
    return List<double>.unmodifiable(flattened);
  }

  static Map<String, Object?> _freezeJsonMap(Map<dynamic, dynamic> value) {
    return _freezeJson(value)! as Map<String, Object?>;
  }

  static Object? _freezeJson(Object? value) {
    if (value is Map) {
      return Map<String, Object?>.unmodifiable(<String, Object?>{
        for (final entry in value.entries)
          entry.key.toString(): _freezeJson(entry.value),
      });
    }
    if (value is List) {
      return List<Object?>.unmodifiable(<Object?>[
        for (final item in value) _freezeJson(item),
      ]);
    }
    return value;
  }

  static Never _invalidResult(String sourcePath, String detail) {
    throw _exception(
      'fbx.invalid_result',
      'Blender bridge result for source "$sourcePath" is malformed: $detail.',
      resourceId: sourcePath,
      remediation:
          'Verify tool/blender/fbx_bridge.py matches the Dart bridge protocol '
          'version $_bridgeProtocolVersion.',
    );
  }

  static SceneLocomotionException _exception(
    String code,
    String message, {
    String? resourceId,
    String? fieldPath,
    String? remediation,
  }) {
    return SceneLocomotionException(<Diagnostic>[
      Diagnostic(
        stage: _stage,
        code: code,
        severity: DiagnosticSeverity.error,
        message: message,
        resourceId: resourceId,
        fieldPath: fieldPath,
        remediation: remediation,
      ),
    ], message: message);
  }
}

final class _ProcessOutcome {
  const _ProcessOutcome({
    required this.exitCode,
    required this.stderrTail,
    required this.timedOut,
    required this.cancelled,
  });

  final int exitCode;
  final String stderrTail;
  final bool timedOut;
  final bool cancelled;

  String get stderrSuffix {
    if (stderrTail.isEmpty) return '';
    final lines = stderrTail.split('\n');
    final tail = lines.length > 8
        ? lines.sublist(lines.length - 8).join('\n')
        : stderrTail;
    return ' Blender log tail: $tail';
  }
}
