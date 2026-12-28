/// Versioned import configuration, CLI override resolution and path rules for
/// the `flutter_scene_locomotion:import` authoring command.
///
/// The JSON configuration schema (version 1) is documented in
/// `doc/import.md`. Explicit CLI flags take precedence over configuration
/// values, which take precedence over documented defaults. Relative paths in
/// a configuration file resolve from the directory containing that file;
/// relative CLI paths resolve from the current working directory.
library;

import 'dart:convert';
import 'dart:io';

import '../core/diagnostics.dart';
import 'import_paths.dart';
import 'source_model.dart';

/// Current configuration `schemaVersion` accepted by [resolveImportConfig].
const int importConfigSchemaVersion = 1;

/// Default rig profile used when neither CLI nor configuration specifies one.
const String defaultImportProfile = 'mixamo';

/// Raised for configuration/usage problems before any output is written.
SceneLocomotionException importConfigError(
  String code,
  String message, {
  String? fieldPath,
  String? remediation,
}) {
  return SceneLocomotionException(<Diagnostic>[
    Diagnostic(
      stage: 'import.config',
      code: code,
      severity: DiagnosticSeverity.error,
      message: message,
      fieldPath: fieldPath,
      remediation: remediation,
    ),
  ], message: message);
}

/// Trim instructions for one take, in seconds or source frames.
///
/// Seconds and frames may not be mixed in the same trim block. When frames
/// are used, [sourceFps] overrides the take's declared rate; otherwise the
/// take's [SourceTake.sourceFps] is used.
final class ImportTrim {
  const ImportTrim({
    this.startSeconds,
    this.endSeconds,
    this.startFrame,
    this.endFrame,
    this.sourceFps,
    this.sourceFrameInclusiveEnd = true,
  });

  final double? startSeconds;
  final double? endSeconds;
  final int? startFrame;
  final int? endFrame;
  final double? sourceFps;
  final bool sourceFrameInclusiveEnd;

  bool get usesFrames => startFrame != null || endFrame != null;
  bool get usesSeconds => startSeconds != null || endSeconds != null;
  bool get isActive => usesFrames || usesSeconds;

  Map<String, Object?> toJson() => <String, Object?>{
    if (startSeconds != null) 'startSeconds': startSeconds,
    if (endSeconds != null) 'endSeconds': endSeconds,
    if (startFrame != null) 'startFrame': startFrame,
    if (endFrame != null) 'endFrame': endFrame,
    if (sourceFps != null) 'sourceFps': sourceFps,
    if (usesFrames) 'sourceFrameInclusiveEnd': sourceFrameInclusiveEnd,
  };

  static ImportTrim fromJson(Object? raw, String fieldPath) {
    final map = _readObject(raw, fieldPath);
    const allowed = <String>{
      'startSeconds',
      'endSeconds',
      'startFrame',
      'endFrame',
      'sourceFps',
      'sourceFrameInclusiveEnd',
    };
    _rejectUnknownKeys(map, allowed, fieldPath);
    final trim = ImportTrim(
      startSeconds: _readOptionalDouble(map, 'startSeconds', fieldPath),
      endSeconds: _readOptionalDouble(map, 'endSeconds', fieldPath),
      startFrame: _readOptionalInt(map, 'startFrame', fieldPath),
      endFrame: _readOptionalInt(map, 'endFrame', fieldPath),
      sourceFps: _readOptionalDouble(map, 'sourceFps', fieldPath),
      sourceFrameInclusiveEnd:
          _readOptionalBool(map, 'sourceFrameInclusiveEnd', fieldPath) ?? true,
    );
    if (!trim.isActive) {
      throw importConfigError(
        'import.config_invalid',
        'trim must declare at least one of startSeconds, endSeconds, '
            'startFrame or endFrame.',
        fieldPath: fieldPath,
      );
    }
    if (trim.usesSeconds && trim.usesFrames) {
      throw importConfigError(
        'import.config_invalid',
        'trim cannot mix seconds and frame bounds.',
        fieldPath: fieldPath,
      );
    }
    if (trim.startSeconds != null && trim.startSeconds! < 0) {
      throw importConfigError(
        'import.config_invalid',
        'trim.startSeconds must be non-negative.',
        fieldPath: '$fieldPath.startSeconds',
      );
    }
    if (trim.endSeconds != null && trim.endSeconds! < 0) {
      throw importConfigError(
        'import.config_invalid',
        'trim.endSeconds must be non-negative.',
        fieldPath: '$fieldPath.endSeconds',
      );
    }
    if (trim.startSeconds != null &&
        trim.endSeconds != null &&
        trim.endSeconds! < trim.startSeconds!) {
      throw importConfigError(
        'import.config_invalid',
        'trim.endSeconds must be greater than or equal to startSeconds.',
        fieldPath: fieldPath,
      );
    }
    if (trim.startFrame != null && trim.startFrame! < 0) {
      throw importConfigError(
        'import.config_invalid',
        'trim.startFrame must be non-negative.',
        fieldPath: '$fieldPath.startFrame',
      );
    }
    if (trim.endFrame != null && trim.endFrame! < 0) {
      throw importConfigError(
        'import.config_invalid',
        'trim.endFrame must be non-negative.',
        fieldPath: '$fieldPath.endFrame',
      );
    }
    if (trim.startFrame != null &&
        trim.endFrame != null &&
        trim.endFrame! < trim.startFrame!) {
      throw importConfigError(
        'import.config_invalid',
        'trim.endFrame must be greater than or equal to startFrame.',
        fieldPath: fieldPath,
      );
    }
    if (trim.sourceFps != null && trim.sourceFps! <= 0) {
      throw importConfigError(
        'import.config_invalid',
        'trim.sourceFps must be positive.',
        fieldPath: '$fieldPath.sourceFps',
      );
    }
    return trim;
  }
}

/// Root motion policy settings for a clip.
final class ImportRootPolicyConfig {
  const ImportRootPolicyConfig({
    this.enabled = true,
    this.policy = 'inPlace',
    this.rootJointId,
    this.hipsJointId,
    this.extractPlanar = true,
    this.extractVertical = false,
    this.extractYaw = false,
    this.keepLateralWeightShift = true,
  });

  final bool enabled;

  /// One of `preserve`, `inPlace`, `exportedDelta`.
  final String policy;
  final String? rootJointId;
  final String? hipsJointId;
  final bool extractPlanar;
  final bool extractVertical;
  final bool extractYaw;
  final bool keepLateralWeightShift;

  Map<String, Object?> toJson() => <String, Object?>{
    'enabled': enabled,
    if (enabled) 'policy': policy,
    if (rootJointId != null) 'rootJointId': rootJointId,
    if (hipsJointId != null) 'hipsJointId': hipsJointId,
    if (enabled) 'extractPlanar': extractPlanar,
    if (enabled) 'extractVertical': extractVertical,
    if (enabled) 'extractYaw': extractYaw,
    if (enabled) 'keepLateralWeightShift': keepLateralWeightShift,
  };

  static ImportRootPolicyConfig fromJson(Object? raw, String fieldPath) {
    if (raw is String) {
      return ImportRootPolicyConfig(policy: _parseRootPolicy(raw, fieldPath));
    }
    if (raw is bool) {
      return ImportRootPolicyConfig(enabled: raw);
    }
    final map = _readObject(raw, fieldPath);
    const allowed = <String>{
      'enabled',
      'policy',
      'rootJointId',
      'hipsJointId',
      'extractPlanar',
      'extractVertical',
      'extractYaw',
      'keepLateralWeightShift',
    };
    _rejectUnknownKeys(map, allowed, fieldPath);
    final policyRaw = map['policy'];
    return ImportRootPolicyConfig(
      enabled: _readOptionalBool(map, 'enabled', fieldPath) ?? true,
      policy: policyRaw == null
          ? 'inPlace'
          : _parseRootPolicy(policyRaw, '$fieldPath.policy'),
      rootJointId: _readOptionalString(map, 'rootJointId', fieldPath),
      hipsJointId: _readOptionalString(map, 'hipsJointId', fieldPath),
      extractPlanar: _readOptionalBool(map, 'extractPlanar', fieldPath) ?? true,
      extractVertical:
          _readOptionalBool(map, 'extractVertical', fieldPath) ?? false,
      extractYaw: _readOptionalBool(map, 'extractYaw', fieldPath) ?? false,
      keepLateralWeightShift:
          _readOptionalBool(map, 'keepLateralWeightShift', fieldPath) ?? true,
    );
  }

  static String _parseRootPolicy(Object? raw, String fieldPath) {
    if (raw is! String) {
      throw importConfigError(
        'import.config_invalid',
        'rootPolicy must be a string or object.',
        fieldPath: fieldPath,
      );
    }
    if (raw == 'none') return 'none';
    if (raw == 'preserve' || raw == 'inPlace' || raw == 'exportedDelta') {
      return raw;
    }
    throw importConfigError(
      'import.config_invalid',
      'Unsupported rootPolicy "$raw"; expected preserve, inPlace, '
          'exportedDelta or none.',
      fieldPath: fieldPath,
    );
  }
}

/// Contact detection/override settings for a clip.
///
/// [settings] is a JSON object with fields named after the production
/// `ContactDetectionSettings` fields (see `doc/import.md`). [overrides] may
/// contain `contactWindows`, `markers`, `strideMetres` and `metadata`.
final class ImportContactPolicyConfig {
  const ImportContactPolicyConfig({
    this.enabled = true,
    this.settings = const <String, Object?>{},
    this.overrides = const <String, Object?>{},
  });

  final bool enabled;
  final Map<String, Object?> settings;
  final Map<String, Object?> overrides;

  Map<String, Object?> toJson() => <String, Object?>{
    'enabled': enabled,
    if (enabled && settings.isNotEmpty) 'settings': settings,
    if (enabled && overrides.isNotEmpty) 'overrides': overrides,
  };

  static ImportContactPolicyConfig fromJson(Object? raw, String fieldPath) {
    if (raw is bool) return ImportContactPolicyConfig(enabled: raw);
    if (raw is String) {
      if (raw == 'auto' || raw == 'detect') {
        return const ImportContactPolicyConfig();
      }
      if (raw == 'none' || raw == 'off') {
        return const ImportContactPolicyConfig(enabled: false);
      }
      throw importConfigError(
        'import.config_invalid',
        'Unsupported contactPolicy "$raw"; expected auto or none.',
        fieldPath: fieldPath,
      );
    }
    final map = _readObject(raw, fieldPath);
    const allowed = <String>{'enabled', 'settings', 'overrides'};
    _rejectUnknownKeys(map, allowed, fieldPath);
    final enabled = _readOptionalBool(map, 'enabled', fieldPath) ?? true;
    final settings = map['settings'] == null
        ? const <String, Object?>{}
        : _readJsonObject(map['settings'], '$fieldPath.settings');
    final overrides = map['overrides'] == null
        ? const <String, Object?>{}
        : _readJsonObject(map['overrides'], '$fieldPath.overrides');
    const overrideKeys = <String>{
      'contactWindows',
      'markers',
      'strideMetres',
      'metadata',
    };
    _rejectUnknownKeys(overrides, overrideKeys, '$fieldPath.overrides');
    return ImportContactPolicyConfig(
      enabled: enabled,
      settings: settings,
      overrides: overrides,
    );
  }
}

/// Per-take override entry from the configuration `clips` array.
final class ImportClipOverride {
  const ImportClipOverride({
    this.source,
    this.take,
    this.clipId,
    this.trim,
    this.loop,
    this.sourceRigOverride = const <String, String>{},
    this.semanticTags = const <String>[],
    this.rootPolicy,
    this.contactPolicy,
    this.baseDirectory,
  });

  /// Source path/glob matcher; `null` matches every source.
  final String? source;

  /// Take name/id matcher (exact or glob); `null` matches every take.
  final String? take;

  /// Explicit clip ID (also the `clips/<id>.motion` stem).
  final String? clipId;
  final ImportTrim? trim;

  /// `true` enables loop seam repair; `false` declares a non-loop clip;
  /// `null` leaves the pipeline default (no seam repair).
  final bool? loop;
  final Map<String, String> sourceRigOverride;
  final List<String> semanticTags;
  final ImportRootPolicyConfig? rootPolicy;
  final ImportContactPolicyConfig? contactPolicy;

  /// Directory used to resolve relative [source] patterns from config files.
  final String? baseDirectory;

  ImportClipOverride withBaseDirectory(String directory) => ImportClipOverride(
    source: source,
    take: take,
    clipId: clipId,
    trim: trim,
    loop: loop,
    sourceRigOverride: sourceRigOverride,
    semanticTags: semanticTags,
    rootPolicy: rootPolicy,
    contactPolicy: contactPolicy,
    baseDirectory: directory,
  );

  /// Whether this override selects [absoluteSourcePath].
  bool matchesSource(String absoluteSourcePath) {
    final pattern = source;
    if (pattern == null || pattern.isEmpty) return true;
    final candidates = <String>[
      importPathBasename(absoluteSourcePath),
      absoluteSourcePath,
    ];
    if (baseDirectory != null) {
      candidates.add(importRelativePath(baseDirectory!, absoluteSourcePath));
      final joined = importIsAbsolutePath(pattern)
          ? importNormalizePath(pattern)
          : importJoinPath(baseDirectory!, pattern);
      if (importGlobMatches(joined, absoluteSourcePath)) return true;
    }
    for (final candidate in candidates) {
      if (importGlobMatches(pattern, candidate)) return true;
    }
    return false;
  }

  /// Whether this override selects [take] (matches its id or name).
  bool matchesTake(SourceTake take) {
    final pattern = this.take;
    if (pattern == null || pattern.isEmpty) return true;
    return importGlobMatches(pattern, take.id) ||
        importGlobMatches(pattern, take.name);
  }

  Map<String, Object?> toSettingsJson() => <String, Object?>{
    if (source != null) 'source': source,
    if (take != null) 'take': take,
    if (clipId != null) 'clipId': clipId,
    if (trim != null) 'trim': trim!.toJson(),
    if (loop != null) 'loop': loop,
    if (sourceRigOverride.isNotEmpty)
      'sourceRigOverride': Map<String, String>.from(sourceRigOverride),
    if (semanticTags.isNotEmpty) 'semanticTags': List<String>.of(semanticTags),
    if (rootPolicy != null) 'rootPolicy': rootPolicy!.toJson(),
    if (contactPolicy != null) 'contactPolicy': contactPolicy!.toJson(),
  };

  static ImportClipOverride fromJson(Object? raw, String fieldPath) {
    final map = _readObject(raw, fieldPath);
    const allowed = <String>{
      'source',
      'take',
      'clipId',
      'trim',
      'loop',
      'sourceRigOverride',
      'sourceRigOverrides',
      'semanticTags',
      'rootPolicy',
      'contactPolicy',
    };
    _rejectUnknownKeys(map, allowed, fieldPath);
    if (map.containsKey('sourceRigOverride') &&
        map.containsKey('sourceRigOverrides')) {
      throw importConfigError(
        'import.config_invalid',
        'Use either sourceRigOverride or sourceRigOverrides, not both.',
        fieldPath: fieldPath,
      );
    }
    final clipId = _readOptionalString(map, 'clipId', fieldPath);
    if (clipId != null && !isValidClipId(clipId)) {
      throw importConfigError(
        'import.config_invalid',
        'Invalid clipId "$clipId": clip IDs must be non-empty printable '
            'path-safe names without "/", "\\", ":" or ".".." segments.',
        fieldPath: '$fieldPath.clipId',
      );
    }
    final rawRig = map.containsKey('sourceRigOverride')
        ? map['sourceRigOverride']
        : map['sourceRigOverrides'];
    return ImportClipOverride(
      source: _readOptionalString(map, 'source', fieldPath),
      take: _readOptionalString(map, 'take', fieldPath),
      clipId: clipId,
      trim: map['trim'] == null
          ? null
          : ImportTrim.fromJson(map['trim'], '$fieldPath.trim'),
      loop: _readOptionalBool(map, 'loop', fieldPath),
      sourceRigOverride: rawRig == null
          ? const <String, String>{}
          : _readStringMap(rawRig, '$fieldPath.sourceRigOverride'),
      semanticTags: _readStringList(
        map['semanticTags'],
        '$fieldPath.semanticTags',
      ),
      rootPolicy: map['rootPolicy'] == null
          ? null
          : ImportRootPolicyConfig.fromJson(
              map['rootPolicy'],
              '$fieldPath.rootPolicy',
            ),
      contactPolicy: map['contactPolicy'] == null
          ? null
          : ImportContactPolicyConfig.fromJson(
              map['contactPolicy'],
              '$fieldPath.contactPolicy',
            ),
    );
  }
}

/// Validates a clip ID used as the `clips/<id>.motion` file stem.
bool isValidClipId(String value) {
  if (value.isEmpty || value.length > 128) return false;
  if (value == '.' || value == '..') return false;
  if (value.startsWith('.') || value.endsWith('.')) return false;
  if (value.contains('/') || value.contains('\\') || value.contains(':')) {
    return false;
  }
  for (final unit in value.codeUnits) {
    if (unit < 0x20 || unit == 0x7f) return false;
  }
  return true;
}

/// Explicit CLI overrides layered over configuration and defaults.
final class ImportCliOverrides {
  const ImportCliOverrides({
    this.configPath,
    this.skeleton,
    this.animations,
    this.output,
    this.profile,
    this.blender,
    this.report,
    this.strict,
    this.force,
    this.dryRun,
  });

  /// Path of the JSON configuration file, relative to the working directory.
  final String? configPath;
  final String? skeleton;

  /// Replaces configured animation inputs when non-null (even when empty).
  final List<String>? animations;
  final String? output;
  final String? profile;
  final String? blender;
  final String? report;
  final bool? strict;
  final bool? force;
  final bool? dryRun;
}

/// Fully resolved, absolute-path import configuration.
final class ImportConfig {
  const ImportConfig({
    required this.schemaVersion,
    required this.configPath,
    required this.skeletonPath,
    required this.animationPaths,
    required this.outputDirectory,
    required this.reportPath,
    required this.profile,
    required this.blenderExecutable,
    required this.strict,
    required this.force,
    required this.dryRun,
    required this.includes,
    required this.excludes,
    required this.takeIncludes,
    required this.takeExcludes,
    required this.sourceRigOverrides,
    required this.clipOverrides,
    this.basis,
  });

  final int schemaVersion;

  /// Absolute configuration file path, or `null` when resolved from flags.
  final String? configPath;
  final String skeletonPath;

  /// Absolute animation input paths (files or directories) as resolved.
  final List<String> animationPaths;

  /// Absolute output directory path.
  final String outputDirectory;

  /// Absolute report file path; defaults to `<output>/import-report.json`.
  final String reportPath;
  final String profile;
  final String? blenderExecutable;
  final bool strict;
  final bool force;
  final bool dryRun;
  final List<String> includes;
  final List<String> excludes;
  final List<String> takeIncludes;
  final List<String> takeExcludes;

  /// Alias for [takeIncludes] matching the configuration field `takes`.
  List<String> get takes => takeIncludes;

  /// Alias for [takeExcludes] matching `excludeTakes`.
  List<String> get excludeTakes => takeExcludes;

  final Map<String, String> sourceRigOverrides;
  final List<ImportClipOverride> clipOverrides;
  final SourceBasis? basis;

  /// Settings recorded in the import report.
  Map<String, Object?> toSettingsJson() => <String, Object?>{
    'schemaVersion': schemaVersion,
    if (configPath != null) 'config': configPath,
    'skeleton': skeletonPath,
    'animations': List<String>.of(animationPaths),
    'output': outputDirectory,
    'report': reportPath,
    'profile': profile,
    if (blenderExecutable != null) 'blender': blenderExecutable,
    'strict': strict,
    'force': force,
    'dryRun': dryRun,
    if (includes.isNotEmpty) 'includes': List<String>.of(includes),
    if (excludes.isNotEmpty) 'excludes': List<String>.of(excludes),
    if (takeIncludes.isNotEmpty) 'takes': List<String>.of(takeIncludes),
    if (takeExcludes.isNotEmpty) 'excludeTakes': List<String>.of(takeExcludes),
    if (sourceRigOverrides.isNotEmpty)
      'sourceRigOverrides': Map<String, String>.from(sourceRigOverrides),
    if (basis != null) 'basis': basis!.toJson(),
    'clips': <Object?>[
      for (final override in clipOverrides) override.toSettingsJson(),
    ],
  };
}

/// Loads the optional configuration file, layers explicit CLI overrides and
/// validates required paths.
///
/// Throws [SceneLocomotionException] with stage `import.config` on invalid
/// configuration or missing required fields.
Future<ImportConfig> resolveImportConfig({
  ImportCliOverrides cli = const ImportCliOverrides(),
  String? workingDirectory,
}) async {
  final cwd = importNormalizePath(workingDirectory ?? Directory.current.path);
  String? configPath;
  _ConfigData? data;
  if (cli.configPath != null && cli.configPath!.isNotEmpty) {
    configPath = importNormalizePath(cli.configPath!, baseDirectory: cwd);
    final file = File(configPath);
    if (!file.existsSync()) {
      throw importConfigError(
        'import.config_not_found',
        'Configuration file not found: $configPath',
        fieldPath: 'config',
      );
    }
    final String text;
    try {
      text = await file.readAsString();
    } on FileSystemException catch (error) {
      throw importConfigError(
        'import.config_read_failed',
        'Cannot read configuration file $configPath: ${error.message}',
        fieldPath: 'config',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (error) {
      throw importConfigError(
        'import.config_invalid_json',
        'Invalid JSON in configuration file $configPath: ${error.message}',
        fieldPath: 'config',
      );
    }
    data = _parseConfigData(decoded, importPathDirname(configPath));
  }

  final skeletonRaw = cli.skeleton ?? data?.skeleton;
  if (skeletonRaw == null || skeletonRaw.isEmpty) {
    throw importConfigError(
      'import.config_missing_skeleton',
      'A skeleton source is required (--skeleton or config "skeleton").',
      fieldPath: 'skeleton',
    );
  }
  final skeletonPath = cli.skeleton != null
      ? importNormalizePath(cli.skeleton!, baseDirectory: cwd)
      : data!.skeletonResolved!;

  final List<String> animationPaths;
  if (cli.animations != null) {
    animationPaths = List<String>.unmodifiable(<String>[
      for (final value in cli.animations!)
        importNormalizePath(value, baseDirectory: cwd),
    ]);
  } else {
    animationPaths = data?.animationsResolved ?? const <String>[];
  }

  final outputRaw = cli.output ?? data?.output;
  if (outputRaw == null || outputRaw.isEmpty) {
    throw importConfigError(
      'import.config_missing_output',
      'An output directory is required (--output or config "output").',
      fieldPath: 'output',
    );
  }
  final outputDirectory = cli.output != null
      ? importNormalizePath(cli.output!, baseDirectory: cwd)
      : data!.outputResolved!;

  final profile = cli.profile ?? data?.profile ?? defaultImportProfile;
  if (profile.isEmpty) {
    throw importConfigError(
      'import.config_invalid',
      'profile must be a non-empty string.',
      fieldPath: 'profile',
    );
  }

  String? blenderExecutable;
  if (cli.blender != null) {
    blenderExecutable = _resolveBlender(cli.blender!, cwd);
  } else if (data?.blender != null) {
    blenderExecutable = data!.blenderResolved;
  }

  final strict = cli.strict ?? data?.strict ?? false;
  final force = cli.force ?? data?.force ?? false;
  final dryRun = cli.dryRun ?? data?.dryRun ?? false;

  String reportPath;
  if (cli.report != null) {
    reportPath = importNormalizePath(cli.report!, baseDirectory: cwd);
  } else if (data?.reportResolved != null) {
    reportPath = data!.reportResolved!;
  } else {
    reportPath = importJoinPath(outputDirectory, 'import-report.json');
  }

  final resolvedOverrides = <ImportClipOverride>[
    for (final override in data?.clipOverrides ?? const <ImportClipOverride>[])
      override,
  ];

  return ImportConfig(
    schemaVersion: data?.schemaVersion ?? importConfigSchemaVersion,
    configPath: configPath,
    skeletonPath: skeletonPath,
    animationPaths: animationPaths,
    outputDirectory: outputDirectory,
    reportPath: reportPath,
    profile: profile,
    blenderExecutable: blenderExecutable,
    strict: strict,
    force: force,
    dryRun: dryRun,
    includes: data?.includes ?? const <String>[],
    excludes: data?.excludes ?? const <String>[],
    takeIncludes: data?.takeIncludes ?? const <String>[],
    takeExcludes: data?.takeExcludes ?? const <String>[],
    sourceRigOverrides: data?.sourceRigOverrides ?? const <String, String>{},
    clipOverrides: List<ImportClipOverride>.unmodifiable(resolvedOverrides),
    basis: data?.basis,
  );
}

String _resolveBlender(String value, String baseDirectory) {
  final normalized = value.replaceAll('\\', '/');
  if (normalized.contains('/') || normalized.startsWith('.')) {
    return importNormalizePath(value, baseDirectory: baseDirectory);
  }
  return value;
}

final class _ConfigData {
  _ConfigData({
    required this.schemaVersion,
    required this.baseDirectory,
    this.skeleton,
    this.animationsRaw = const <String>[],
    this.output,
    this.profile,
    this.blender,
    this.report,
    this.strict = false,
    this.force = false,
    this.dryRun = false,
    this.includes = const <String>[],
    this.excludes = const <String>[],
    this.takeIncludes = const <String>[],
    this.takeExcludes = const <String>[],
    this.sourceRigOverrides = const <String, String>{},
    this.clipOverrides = const <ImportClipOverride>[],
    this.basis,
  });

  final int schemaVersion;
  final String baseDirectory;
  final String? skeleton;
  final List<String> animationsRaw;
  final String? output;
  final String? profile;
  final String? blender;
  final String? report;
  final bool strict;
  final bool force;
  final bool dryRun;
  final List<String> includes;
  final List<String> excludes;
  final List<String> takeIncludes;
  final List<String> takeExcludes;

  /// Alias for [takeIncludes] matching the configuration field `takes`.
  List<String> get takes => takeIncludes;

  /// Alias for [takeExcludes] matching `excludeTakes`.
  List<String> get excludeTakes => takeExcludes;

  final Map<String, String> sourceRigOverrides;
  final List<ImportClipOverride> clipOverrides;
  final SourceBasis? basis;

  late final String? skeletonResolved = skeleton == null
      ? null
      : importNormalizePath(skeleton!, baseDirectory: baseDirectory);
  late final List<String> animationsResolved =
      List<String>.unmodifiable(<String>[
        for (final value in animationsRaw)
          importNormalizePath(value, baseDirectory: baseDirectory),
      ]);
  late final String? outputResolved = output == null
      ? null
      : importNormalizePath(output!, baseDirectory: baseDirectory);
  late final String? blenderResolved = blender == null
      ? null
      : _resolveBlender(blender!, baseDirectory);
  late final String? reportResolved = report == null
      ? null
      : importNormalizePath(report!, baseDirectory: baseDirectory);
}

_ConfigData _parseConfigData(Object? decoded, String baseDirectory) {
  final map = _readObject(decoded, r'$');
  if (!map.containsKey('schemaVersion')) {
    throw importConfigError(
      'import.config_invalid',
      'Configuration must declare schemaVersion.',
      fieldPath: 'schemaVersion',
    );
  }
  final version = map['schemaVersion'];
  if (version is! int) {
    throw importConfigError(
      'import.config_invalid',
      'schemaVersion must be an integer.',
      fieldPath: 'schemaVersion',
    );
  }
  if (version != importConfigSchemaVersion) {
    throw importConfigError(
      'import.config_unsupported_version',
      'Unsupported configuration schemaVersion $version; supported '
          '$importConfigSchemaVersion.',
      fieldPath: 'schemaVersion',
    );
  }
  const allowed = <String>{
    'schemaVersion',
    'skeleton',
    'animations',
    'output',
    'profile',
    'blender',
    'strict',
    'force',
    'dryRun',
    'report',
    'includes',
    'excludes',
    'takes',
    'excludeTakes',
    'sourceRigOverrides',
    'basis',
    'clips',
    'clipOverrides',
  };
  _rejectUnknownKeys(map, allowed, r'$');
  if (map.containsKey('clips') && map.containsKey('clipOverrides')) {
    throw importConfigError(
      'import.config_invalid',
      'Use either "clips" or "clipOverrides", not both.',
      fieldPath: r'$',
    );
  }
  final rawClips = map.containsKey('clips')
      ? map['clips']
      : map['clipOverrides'];
  var clipOverrides = const <ImportClipOverride>[];
  if (rawClips != null) {
    if (rawClips is! List) {
      throw importConfigError(
        'import.config_invalid',
        'clips must be a list of objects.',
        fieldPath: 'clips',
      );
    }
    clipOverrides = List<ImportClipOverride>.unmodifiable(<ImportClipOverride>[
      for (var i = 0; i < rawClips.length; i++)
        ImportClipOverride.fromJson(
          rawClips[i],
          'clips[$i]',
        ).withBaseDirectory(baseDirectory),
    ]);
  }
  final rawBasis = map['basis'];
  SourceBasis? basis;
  if (rawBasis != null) {
    final basisMap = _readObject(rawBasis, 'basis');
    try {
      basis = SourceBasis.fromJson(basisMap);
    } on SceneLocomotionException catch (error) {
      throw importConfigError(
        'import.config_invalid',
        'Invalid basis: ${error.message}',
        fieldPath: 'basis',
      );
    }
  }
  return _ConfigData(
    schemaVersion: version,
    baseDirectory: baseDirectory,
    skeleton: map['skeleton'] == null
        ? null
        : _readString(map['skeleton'], 'skeleton'),
    animationsRaw: map['animations'] == null
        ? const <String>[]
        : _readStringList(map['animations'], 'animations'),
    output: map['output'] == null ? null : _readString(map['output'], 'output'),
    profile: map['profile'] == null
        ? null
        : _readString(map['profile'], 'profile'),
    blender: map['blender'] == null
        ? null
        : _readString(map['blender'], 'blender'),
    strict: _readOptionalBool(map, 'strict', r'$') ?? false,
    force: _readOptionalBool(map, 'force', r'$') ?? false,
    dryRun: _readOptionalBool(map, 'dryRun', r'$') ?? false,
    report: map['report'] == null ? null : _readString(map['report'], 'report'),
    includes: _readStringList(map['includes'], 'includes'),
    excludes: _readStringList(map['excludes'], 'excludes'),
    takeIncludes: _readStringList(map['takes'], 'takes'),
    takeExcludes: _readStringList(map['excludeTakes'], 'excludeTakes'),
    sourceRigOverrides: map['sourceRigOverrides'] == null
        ? const <String, String>{}
        : _readStringMap(map['sourceRigOverrides'], 'sourceRigOverrides'),
    clipOverrides: clipOverrides,
    basis: basis,
  );
}

Map<String, Object?> _readObject(Object? raw, String fieldPath) {
  if (raw is! Map) {
    throw importConfigError(
      'import.config_invalid',
      'Expected a JSON object.',
      fieldPath: fieldPath,
    );
  }
  final out = <String, Object?>{};
  for (final entry in raw.entries) {
    if (entry.key is! String) {
      throw importConfigError(
        'import.config_invalid',
        'JSON object keys must be strings.',
        fieldPath: fieldPath,
      );
    }
    out[entry.key as String] = entry.value;
  }
  return out;
}

Map<String, Object?> _readJsonObject(Object? raw, String fieldPath) {
  final map = _readObject(raw, fieldPath);
  validateJsonObject(map, fieldPath);
  return map;
}

/// Validates that [value] is JSON-compatible and finite.
void validateJsonObject(Object? value, String fieldPath) {
  if (value == null || value is bool || value is String || value is int) {
    return;
  }
  if (value is double) {
    if (!value.isFinite) {
      throw importConfigError(
        'import.config_invalid',
        'Non-finite numbers are not allowed.',
        fieldPath: fieldPath,
      );
    }
    return;
  }
  if (value is List) {
    for (var i = 0; i < value.length; i++) {
      validateJsonObject(value[i], '$fieldPath[$i]');
    }
    return;
  }
  if (value is Map) {
    for (final entry in value.entries) {
      if (entry.key is! String) {
        throw importConfigError(
          'import.config_invalid',
          'JSON object keys must be strings.',
          fieldPath: fieldPath,
        );
      }
      validateJsonObject(entry.value, '$fieldPath.${entry.key}');
    }
    return;
  }
  throw importConfigError(
    'import.config_invalid',
    'Unsupported value type ${value.runtimeType}.',
    fieldPath: fieldPath,
  );
}

void _rejectUnknownKeys(
  Map<String, Object?> map,
  Set<String> allowed,
  String fieldPath,
) {
  for (final key in map.keys) {
    if (!allowed.contains(key)) {
      throw importConfigError(
        'import.config_unknown_field',
        'Unknown configuration field "$key".',
        fieldPath: fieldPath == r'$' ? key : '$fieldPath.$key',
      );
    }
  }
}

String _readString(Object? value, String fieldPath) {
  if (value is! String || value.isEmpty) {
    throw importConfigError(
      'import.config_invalid',
      'Field "$fieldPath" must be a non-empty string.',
      fieldPath: fieldPath,
    );
  }
  return value;
}

String? _readOptionalString(
  Map<String, Object?> map,
  String key,
  String fieldPath,
) {
  final value = map[key];
  if (value == null) return null;
  return _readString(value, '$fieldPath.$key');
}

double? _readOptionalDouble(
  Map<String, Object?> map,
  String key,
  String fieldPath,
) {
  final value = map[key];
  if (value == null) return null;
  if (value is! num || !value.toDouble().isFinite) {
    throw importConfigError(
      'import.config_invalid',
      'Field "$fieldPath.$key" must be a finite number.',
      fieldPath: '$fieldPath.$key',
    );
  }
  return value.toDouble();
}

int? _readOptionalInt(Map<String, Object?> map, String key, String fieldPath) {
  final value = map[key];
  if (value == null) return null;
  if (value is! int) {
    throw importConfigError(
      'import.config_invalid',
      'Field "$fieldPath.$key" must be an integer.',
      fieldPath: '$fieldPath.$key',
    );
  }
  return value;
}

bool? _readOptionalBool(
  Map<String, Object?> map,
  String key,
  String fieldPath,
) {
  final value = map[key];
  if (value == null) return null;
  if (value is! bool) {
    throw importConfigError(
      'import.config_invalid',
      'Field "$fieldPath.$key" must be a boolean.',
      fieldPath: '$fieldPath.$key',
    );
  }
  return value;
}

List<String> _readStringList(Object? value, String fieldPath) {
  if (value == null) return const <String>[];
  if (value is! List) {
    throw importConfigError(
      'import.config_invalid',
      'Field "$fieldPath" must be a list of strings.',
      fieldPath: fieldPath,
    );
  }
  final out = <String>[];
  for (var i = 0; i < value.length; i++) {
    final item = value[i];
    if (item is! String || item.isEmpty) {
      throw importConfigError(
        'import.config_invalid',
        'Field "$fieldPath[$i]" must be a non-empty string.',
        fieldPath: '$fieldPath[$i]',
      );
    }
    out.add(item);
  }
  return List<String>.unmodifiable(out);
}

Map<String, String> _readStringMap(Object? value, String fieldPath) {
  final map = _readObject(value, fieldPath);
  final out = <String, String>{};
  for (final entry in map.entries) {
    if (entry.value is! String) {
      throw importConfigError(
        'import.config_invalid',
        'Field "$fieldPath.${entry.key}" must be a string.',
        fieldPath: '$fieldPath.${entry.key}',
      );
    }
    if (entry.key.isEmpty) {
      throw importConfigError(
        'import.config_invalid',
        'Field "$fieldPath" keys must be non-empty.',
        fieldPath: fieldPath,
      );
    }
    out[entry.key] = entry.value as String;
  }
  return Map<String, String>.unmodifiable(out);
}
