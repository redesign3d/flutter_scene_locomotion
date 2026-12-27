/// Canonical in-memory source model shared by format importers, normalization
/// and the authoring CLI pipeline.
///
/// All numeric TRS values, quaternions and matrices use double precision.
/// Quaternions are `[x, y, z, w]`, matrices are 16-element column-major,
/// times are seconds and the runtime basis is right-handed `+Y` up,
/// `-Z` forward, `+X` right in metres and radians.
///
/// The types are value objects with `final` fields. Producers are expected to
/// pass unmodifiable collections; [SourceSkeleton.copyWith] and the JSON
/// factories always return deeply unmodifiable collections.
library;

import 'dart:typed_data';

import '../animation/motion_clip.dart';
import '../core/diagnostics.dart';

/// Supported animation source file formats.
enum SourceFormat { fbx, glb, gltf, bvh }

/// Coordinate basis and unit scale of a source file.
///
/// [rightAxis], [upAxis] and [forwardAxis] are signed axis names (`+X`, `-X`,
/// `+Y`, `-Y`, `+Z`, `-Z`). They must name three distinct absolute axes and
/// preserve [rightHanded] under the convention
/// `dot(cross(right, up), forward) < 0` for right-handed bases (`+X` right,
/// `+Y` up, `-Z` forward) and `> 0` for left-handed bases.
///
/// [unitScaleMetres] converts one source length unit to metres and must be
/// finite and positive. [facingOffsetRadians] is added once at the character
/// root when the source model faces away from the canonical `-Z` forward axis;
/// it is never applied per bone.
final class SourceBasis {
  const SourceBasis({
    required this.rightAxis,
    required this.upAxis,
    required this.forwardAxis,
    required this.rightHanded,
    required this.unitScaleMetres,
    this.facingOffsetRadians = 0,
  });

  /// Validates and parses a source basis from JSON.
  factory SourceBasis.fromJson(Map<String, Object?> json) {
    String readAxis(String key) {
      final value = json[key];
      if (value is! String) {
        throw _basisError('Field "$key" must be a signed axis string.');
      }
      return value;
    }

    final rightAxis = readAxis('rightAxis');
    final upAxis = readAxis('upAxis');
    final forwardAxis = readAxis('forwardAxis');
    final rightHanded = json['rightHanded'];
    if (rightHanded is! bool) {
      throw _basisError('Field "rightHanded" must be a boolean.');
    }
    final unitScale = json['unitScaleMetres'];
    if (unitScale is! num) {
      throw _basisError('Field "unitScaleMetres" must be a number.');
    }
    final facing = json['facingOffsetRadians'];
    if (facing != null && facing is! num) {
      throw _basisError('Field "facingOffsetRadians" must be a number.');
    }
    final basis = SourceBasis(
      rightAxis: rightAxis,
      upAxis: upAxis,
      forwardAxis: forwardAxis,
      rightHanded: rightHanded,
      unitScaleMetres: unitScale.toDouble(),
      facingOffsetRadians: (facing as num?)?.toDouble() ?? 0,
    );
    basis.validate();
    return basis;
  }

  final String rightAxis;
  final String upAxis;
  final String forwardAxis;
  final bool rightHanded;
  final double unitScaleMetres;
  final double facingOffsetRadians;

  /// Canonical runtime basis: right-handed `+Y` up, `-Z` forward, metres.
  static const SourceBasis runtime = SourceBasis(
    rightAxis: '+X',
    upAxis: '+Y',
    forwardAxis: '-Z',
    rightHanded: true,
    unitScaleMetres: 1,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'rightAxis': rightAxis,
    'upAxis': upAxis,
    'forwardAxis': forwardAxis,
    'rightHanded': rightHanded,
    'unitScaleMetres': unitScaleMetres,
    'facingOffsetRadians': facingOffsetRadians,
  };

  /// Throws a structured [SceneLocomotionException] when this basis is not
  /// orthonormal, finite or self-consistent.
  void validate() {
    final right = _axisVector(rightAxis, 'rightAxis');
    final up = _axisVector(upAxis, 'upAxis');
    final forward = _axisVector(forwardAxis, 'forwardAxis');
    if (!unitScaleMetres.isFinite || unitScaleMetres <= 0) {
      throw _basisError('unitScaleMetres must be finite and positive.');
    }
    if (!facingOffsetRadians.isFinite) {
      throw _basisError('facingOffsetRadians must be finite.');
    }
    final rightFamily = _axisFamily(rightAxis, 'rightAxis');
    final upFamily = _axisFamily(upAxis, 'upAxis');
    final forwardFamily = _axisFamily(forwardAxis, 'forwardAxis');
    if (rightFamily == upFamily ||
        rightFamily == forwardFamily ||
        upFamily == forwardFamily) {
      throw _basisError(
        'rightAxis, upAxis and forwardAxis must name three distinct axes.',
      );
    }
    final crossX = up[1] * forward[2] - up[2] * forward[1];
    final crossY = up[2] * forward[0] - up[0] * forward[2];
    final crossZ = up[0] * forward[1] - up[1] * forward[0];
    final dot = right[0] * crossX + right[1] * crossY + right[2] * crossZ;
    if (dot == 0) {
      throw _basisError(
        'rightAxis, upAxis and forwardAxis must be orthogonal.',
      );
    }
    final isRightHanded = dot < 0;
    if (isRightHanded != rightHanded) {
      throw _basisError('Axis order does not match rightHanded=$rightHanded.');
    }
  }

  static List<double> _axisVector(String value, String field) {
    final family = _axisFamily(value, field);
    final sign = value.startsWith('-') ? -1.0 : 1.0;
    return switch (family) {
      'X' => <double>[sign, 0, 0],
      'Y' => <double>[0, sign, 0],
      _ => <double>[0, 0, sign],
    };
  }

  static String _axisFamily(String value, String field) {
    if (value.length != 2 ||
        (value[0] != '+' && value[0] != '-') ||
        !const <String>{'X', 'Y', 'Z'}.contains(value[1])) {
      throw _basisError(
        'Field "$field" must be one of +X, -X, +Y, -Y, +Z, -Z.',
      );
    }
    return value[1];
  }

  static SceneLocomotionException _basisError(String message) {
    return SceneLocomotionException(<Diagnostic>[
      Diagnostic(
        stage: 'import',
        code: 'source.invalid_basis',
        severity: DiagnosticSeverity.error,
        message: message,
        fieldPath: 'basis',
        remediation:
            'Provide three orthogonal signed axes with matching '
            'handedness and a positive finite unit scale.',
      ),
    ], message: 'Invalid source basis.');
  }
}

/// One joint in a source skeleton.
///
/// [id] and [path] are unique within a skeleton; [name] is the display name
/// and may repeat. [restTranslation]/[restRotation]/[restScale] are local rest
/// TRS in source units and basis. Bind TRS default to the rest values when
/// omitted.
final class SourceJoint {
  const SourceJoint({
    required this.id,
    required this.name,
    required this.path,
    this.parentId,
    required this.restTranslation,
    required this.restRotation,
    required this.restScale,
    List<double>? bindTranslation,
    List<double>? bindRotation,
    List<double>? bindScale,
    this.isSkinJoint = true,
    this.tags = const <String>[],
    this.metadata = const <String, Object?>{},
  }) : bindTranslation = bindTranslation ?? restTranslation,
       bindRotation = bindRotation ?? restRotation,
       bindScale = bindScale ?? restScale;

  final String id;
  final String name;
  final String path;
  final String? parentId;

  /// Local rest translation `[x, y, z]` in source units.
  final List<double> restTranslation;

  /// Local rest rotation unit quaternion `[x, y, z, w]`.
  final List<double> restRotation;

  /// Local rest scale `[x, y, z]`.
  final List<double> restScale;

  /// Local bind translation for skinning; defaults to [restTranslation].
  final List<double> bindTranslation;
  final List<double> bindRotation;
  final List<double> bindScale;

  final bool isSkinJoint;
  final List<String> tags;
  final Map<String, Object?> metadata;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'path': path,
    if (parentId != null) 'parentId': parentId,
    'restTranslation': List<double>.of(restTranslation),
    'restRotation': List<double>.of(restRotation),
    'restScale': List<double>.of(restScale),
    'bindTranslation': List<double>.of(bindTranslation),
    'bindRotation': List<double>.of(bindRotation),
    'bindScale': List<double>.of(bindScale),
    'isSkinJoint': isSkinJoint,
    'tags': List<String>.of(tags),
    'metadata': _cloneJsonMap(metadata),
  };

  factory SourceJoint.fromJson(Map<String, Object?> json) {
    return SourceJoint(
      id: _readString(json, 'id'),
      name: _readString(json, 'name'),
      path: _readString(json, 'path'),
      parentId: json['parentId'] as String?,
      restTranslation: _readDoubleList(json, 'restTranslation'),
      restRotation: _readDoubleList(json, 'restRotation'),
      restScale: _readDoubleList(json, 'restScale'),
      bindTranslation: json.containsKey('bindTranslation')
          ? _readDoubleList(json, 'bindTranslation')
          : null,
      bindRotation: json.containsKey('bindRotation')
          ? _readDoubleList(json, 'bindRotation')
          : null,
      bindScale: json.containsKey('bindScale')
          ? _readDoubleList(json, 'bindScale')
          : null,
      isSkinJoint: json['isSkinJoint'] as bool? ?? true,
      tags: _readStringList(json['tags'], 'tags'),
      metadata: _readJsonMap(json['metadata'], 'metadata'),
    );
  }
}

/// One skin palette in source skeleton order.
///
/// [jointIds] is the palette order used by mesh skin weights and may reference
/// the same joint more than once. [inverseBindMatrices] holds one 16-element
/// column-major matrix per palette entry.
final class SourceSkin {
  const SourceSkin({
    required this.name,
    required this.jointIds,
    required this.inverseBindMatrices,
  });

  final String name;
  final List<String> jointIds;
  final List<List<double>> inverseBindMatrices;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'jointIds': List<String>.of(jointIds),
    'inverseBindMatrices': <Object?>[
      for (final matrix in inverseBindMatrices) List<double>.of(matrix),
    ],
  };

  factory SourceSkin.fromJson(Map<String, Object?> json) {
    final rawMatrices = json['inverseBindMatrices'];
    if (rawMatrices is! List) {
      throw _sourceError(
        'source.invalid_json',
        'inverseBindMatrices must be '
            'a list of 16-value matrices.',
      );
    }
    final matrices = <List<double>>[];
    for (final raw in rawMatrices) {
      if (raw is! List || raw.length != 16) {
        throw _sourceError(
          'source.invalid_json',
          'Each inverse bind matrix '
              'must be a list of 16 numbers.',
        );
      }
      matrices.add(
        List<double>.unmodifiable(
          raw.map((value) {
            if (value is! num || !value.toDouble().isFinite) {
              throw _sourceError(
                'source.invalid_json',
                'Inverse bind matrix '
                    'values must be finite numbers.',
              );
            }
            return value.toDouble();
          }),
        ),
      );
    }
    return SourceSkin(
      name: json['name'] as String? ?? '',
      jointIds: _readStringList(json['jointIds'], 'jointIds'),
      inverseBindMatrices: List<List<double>>.unmodifiable(matrices),
    );
  }
}

/// Source skeleton with parent-first canonical joints.
final class SourceSkeleton {
  const SourceSkeleton({
    required this.name,
    required this.joints,
    this.skins = const <SourceSkin>[],
    this.metadata = const <String, Object?>{},
  });

  final String name;

  /// Joints in parent-first canonical order with stable ids and paths.
  final List<SourceJoint> joints;
  final List<SourceSkin> skins;
  final Map<String, Object?> metadata;

  /// Index of the joint with [id], or `null` when absent.
  int? indexOfId(String id) {
    for (var i = 0; i < joints.length; i++) {
      if (joints[i].id == id) return i;
    }
    return null;
  }

  SourceJoint? byId(String id) {
    final index = indexOfId(id);
    return index == null ? null : joints[index];
  }

  SourceJoint? byPath(String path) {
    for (final joint in joints) {
      if (joint.path == path) return joint;
    }
    return null;
  }

  /// Returns a copy with the provided fields replaced.
  SourceSkeleton copyWith({
    String? name,
    List<SourceJoint>? joints,
    List<SourceSkin>? skins,
    Map<String, Object?>? metadata,
  }) {
    return SourceSkeleton(
      name: name ?? this.name,
      joints: List<SourceJoint>.unmodifiable(joints ?? this.joints),
      skins: List<SourceSkin>.unmodifiable(skins ?? this.skins),
      metadata: Map<String, Object?>.unmodifiable(metadata ?? this.metadata),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'joints': <Object?>[for (final joint in joints) joint.toJson()],
    'skins': <Object?>[for (final skin in skins) skin.toJson()],
    'metadata': _cloneJsonMap(metadata),
  };

  factory SourceSkeleton.fromJson(Map<String, Object?> json) {
    final rawJoints = json['joints'];
    if (rawJoints is! List) {
      throw _sourceError('source.invalid_json', 'joints must be a list.');
    }
    final joints = <SourceJoint>[];
    for (final raw in rawJoints) {
      joints.add(SourceJoint.fromJson(_asJsonMap(raw, 'joints')));
    }
    final rawSkins = json['skins'];
    final skins = <SourceSkin>[];
    if (rawSkins is List) {
      for (final raw in rawSkins) {
        skins.add(SourceSkin.fromJson(_asJsonMap(raw, 'skins')));
      }
    }
    return SourceSkeleton(
      name: json['name'] as String? ?? '',
      joints: List<SourceJoint>.unmodifiable(joints),
      skins: List<SourceSkin>.unmodifiable(skins),
      metadata: _readJsonMap(json['metadata'], 'metadata'),
    );
  }
}

/// Named source event (for example an authored footstep or gameplay marker).
final class SourceEvent {
  const SourceEvent({
    required this.id,
    required this.time,
    this.jointId,
    this.metadata = const <String, Object?>{},
  });

  final String id;
  final double time;
  final String? jointId;
  final Map<String, Object?> metadata;
}

/// One animated channel for a source joint.
///
/// [times] are strictly increasing finite seconds. [values] is flattened
/// per key (`keys * components`) with 3 components for translation/scale and
/// 4 for rotation `[x, y, z, w]`. `cubicSpline` stores per key
/// `[inTangent, value, outTangent]` (components each), matching
/// [MotionTrack]. A `constant` track is only valid with a single key.
final class SourceTrack {
  const SourceTrack({
    required this.jointId,
    required this.channel,
    required this.interpolation,
    required this.times,
    required this.values,
    this.metadata = const <String, Object?>{},
  });

  final String jointId;
  final MotionChannel channel;
  final MotionInterpolation interpolation;
  final List<double> times;
  final List<double> values;
  final Map<String, Object?> metadata;
}

/// One animation take extracted from a source file.
final class SourceTake {
  const SourceTake({
    required this.id,
    required this.name,
    required this.duration,
    this.sourceFps = 0,
    this.frameCount = 0,
    this.tracks = const <SourceTrack>[],
    this.events = const <SourceEvent>[],
    this.sourceSkeleton,
    this.metadata = const <String, Object?>{},
  });

  /// Raw take identifier from the source. CLI clip ID overrides are applied
  /// later; this value stays the source identifier.
  final String id;

  /// Raw take/action name from the source.
  final String name;

  /// Duration in seconds.
  final double duration;

  /// Source sampling rate in frames per second, or `0` when unknown.
  final double sourceFps;

  /// Number of source frames, or `0` when unknown.
  final int frameCount;

  final List<SourceTrack> tracks;
  final List<SourceEvent> events;

  /// Reference skeleton for this take; `null` means the asset skeleton.
  final SourceSkeleton? sourceSkeleton;
  final Map<String, Object?> metadata;
}

/// Complete imported source asset: basis, primary skeleton and takes.
final class SourceAsset {
  const SourceAsset({
    required this.format,
    required this.basis,
    required this.skeleton,
    required this.takes,
    this.characterGlbBytes,
    this.characterGlbName,
    this.sourcePath,
    this.metadata = const <String, Object?>{},
  });

  final SourceFormat format;
  final SourceBasis basis;

  /// Primary character skeleton.
  final SourceSkeleton skeleton;
  final List<SourceTake> takes;

  /// Skinned mesh-bearing GLB bytes for `character.glb` when the source
  /// provides a character mesh; `null` for animation-only sources.
  final Uint8List? characterGlbBytes;
  final String? characterGlbName;

  /// Provenance path only; never serialized into deterministic payloads.
  final String? sourcePath;
  final Map<String, Object?> metadata;
}

Object? _cloneJsonValue(Object? value) {
  if (value is Map) {
    final out = <String, Object?>{};
    for (final entry in value.entries) {
      out[entry.key.toString()] = _cloneJsonValue(entry.value);
    }
    return out;
  }
  if (value is List) {
    return <Object?>[for (final item in value) _cloneJsonValue(item)];
  }
  return value;
}

Map<String, Object?> _cloneJsonMap(Map<String, Object?> value) =>
    _cloneJsonValue(value)! as Map<String, Object?>;

Map<String, Object?> _asJsonMap(Object? value, String field) {
  if (value is! Map) {
    throw _sourceError(
      'source.invalid_json',
      'Field "$field" must be an '
          'object.',
    );
  }
  final out = <String, Object?>{};
  for (final entry in value.entries) {
    if (entry.key is! String) {
      throw _sourceError(
        'source.invalid_json',
        'Field "$field" keys must be '
            'strings.',
      );
    }
    out[entry.key as String] = entry.value;
  }
  return out;
}

String _readString(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value is! String) {
    throw _sourceError(
      'source.invalid_json',
      'Field "$field" must be a '
          'string.',
    );
  }
  return value;
}

List<double> _readDoubleList(Map<String, Object?> json, String field) {
  final value = json[field];
  if (value is! List) {
    throw _sourceError(
      'source.invalid_json',
      'Field "$field" must be a list '
          'of numbers.',
    );
  }
  final out = <double>[];
  for (final item in value) {
    if (item is! num || !item.toDouble().isFinite) {
      throw _sourceError(
        'source.invalid_json',
        'Field "$field" must contain '
            'finite numbers.',
      );
    }
    out.add(item.toDouble());
  }
  return List<double>.unmodifiable(out);
}

List<String> _readStringList(Object? value, String field) {
  if (value == null) return const <String>[];
  if (value is! List) {
    throw _sourceError(
      'source.invalid_json',
      'Field "$field" must be a list '
          'of strings.',
    );
  }
  final out = <String>[];
  for (final item in value) {
    if (item is! String) {
      throw _sourceError(
        'source.invalid_json',
        'Field "$field" must contain '
            'strings.',
      );
    }
    out.add(item);
  }
  return List<String>.unmodifiable(out);
}

Map<String, Object?> _readJsonMap(Object? value, String field) {
  if (value == null) return const <String, Object?>{};
  return Map<String, Object?>.unmodifiable(_asJsonMap(value, field));
}

SceneLocomotionException _sourceError(String code, String message) {
  return SceneLocomotionException(<Diagnostic>[
    Diagnostic(
      stage: 'import',
      code: code,
      severity: DiagnosticSeverity.error,
      message: message,
    ),
  ], message: message);
}
