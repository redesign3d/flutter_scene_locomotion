/// Pure-Dart glTF 2.0 / GLB importer producing the canonical source model.
///
/// Supported inputs are binary GLB containers (JSON + optional BIN chunk) and
/// external `.gltf` JSON documents whose buffers are embedded, data URIs or
/// resolved through [GltfImportOptions.resolveExternal]. The importer reads
/// node TRS or column-major matrices, skin palettes in authored joint order,
/// and animation channels for every supported interpolation mode.
///
/// Diagnostic codes are stable strings prefixed with `gltf.`. Animation
/// channels that target nodes outside the skeletal hierarchy (or use morph
/// weight paths) are reported by name in `metadata['nonSkeletalChannels']`
/// instead of being silently dropped. Every channel that targets a skeletal
/// node with a TRS path produces a track or fails with a structured error.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../animation/motion_clip.dart';
import '../animation/pose_math.dart';
import '../core/diagnostics.dart';
import 'source_model.dart';

/// Resolves an external buffer URI relative to the source document.
typedef ExternalBufferResolver = Future<Uint8List> Function(String uri);

/// Options controlling glTF/GLB import.
final class GltfImportOptions {
  const GltfImportOptions({
    this.sourceId = 'gltf',
    this.basis,
    this.resolveExternal,
    this.includeCharacterBytes = true,
    this.takeNames = const <String>[],
  });

  /// Identifier used for diagnostics and the character GLB name.
  final String sourceId;

  /// Explicit source basis; defaults to right-handed +Y up, -Z forward with a
  /// half-turn facing offset because glTF assets face +Z.
  final SourceBasis? basis;

  /// Scoped resolver for external buffer URIs. When absent, external buffers
  /// fail with `gltf.external_buffer_unavailable`.
  final ExternalBufferResolver? resolveExternal;

  /// Preserve the original GLB bytes (or bundle an external glTF) as
  /// `characterGlbBytes` when the source contains a skinned mesh.
  final bool includeCharacterBytes;

  /// Optional selection of animation names/ids. Empty imports every take;
  /// an unknown requested name fails with `gltf.nonexistent_take`.
  final List<String> takeNames;
}

/// The default glTF basis: right-handed, +Y up, -Z coordinate forward, metres,
/// with a half-turn facing offset because glTF characters face +Z.
const SourceBasis gltfDefaultBasis = SourceBasis(
  rightAxis: '+X',
  upAxis: '+Y',
  forwardAxis: '-Z',
  rightHanded: true,
  unitScaleMetres: 1,
  facingOffsetRadians: math.pi,
);

/// Imports GLB containers and external glTF 2.0 documents.
final class GltfImporter {
  const GltfImporter._();

  /// Parses a binary GLB container (or UTF-8 glTF JSON bytes).
  static Future<SourceAsset> parseBytes(
    Uint8List bytes, {
    GltfImportOptions options = const GltfImportOptions(),
  }) async {
    if (_looksLikeJson(bytes)) {
      final text = utf8.decode(bytes);
      return parseGltfJson(text, options: options);
    }
    final container = _parseGlbContainer(bytes, options);
    final parser = _GltfParser(options);
    return parser.parseDocument(
      container.json,
      embeddedBin: container.bin,
      sourceWasGlb: true,
      originalGlbBytes: bytes,
    );
  }

  /// Parses an external glTF 2.0 JSON document.
  static Future<SourceAsset> parseGltfJson(
    String jsonText, {
    GltfImportOptions options = const GltfImportOptions(),
    Uint8List? embeddedBin,
  }) async {
    final parser = _GltfParser(options);
    final dynamic decoded;
    try {
      decoded = jsonDecode(jsonText);
    } on FormatException catch (error) {
      parser.fail(
        'gltf.invalid_json',
        'glTF JSON is not valid: ${error.message}',
        fieldPath: r'$',
      );
    }
    final document = parser.requireMap(decoded, r'$');
    return parser.parseDocument(
      document,
      embeddedBin: embeddedBin,
      sourceWasGlb: false,
      originalGlbBytes: null,
    );
  }
}

bool _looksLikeJson(Uint8List bytes) {
  for (final byte in bytes) {
    if (byte == 0x20 || byte == 0x09 || byte == 0x0a || byte == 0x0d) continue;
    return byte == 0x7b || byte == 0x5b;
  }
  return false;
}

final class _GlbContainer {
  const _GlbContainer({required this.json, required this.bin});
  final Map<String, Object?> json;
  final Uint8List? bin;
}

_GlbContainer _parseGlbContainer(Uint8List bytes, GltfImportOptions options) {
  final parser = _GltfParser(options);
  if (bytes.length < 12) {
    parser.fail(
      'gltf.malformed_glb',
      'GLB header needs 12 bytes, found ${bytes.length}.',
      fieldPath: 'glb.header',
    );
  }
  final header = ByteData.sublistView(bytes, 0, 12);
  final magic = header.getUint32(0, Endian.little);
  if (magic != 0x46546c67) {
    parser.fail(
      'gltf.invalid_magic',
      'Expected GLB magic 0x46546c67, found 0x${magic.toRadixString(16)}.',
      fieldPath: 'glb.magic',
    );
  }
  final version = header.getUint32(4, Endian.little);
  if (version != 2) {
    parser.fail(
      'gltf.unsupported_version',
      'Only GLB/glTF version 2 is supported, found $version.',
      fieldPath: 'glb.version',
    );
  }
  final declaredLength = header.getUint32(8, Endian.little);
  if (declaredLength > bytes.length) {
    parser.fail(
      'gltf.truncated_glb',
      'GLB declares $declaredLength bytes but only ${bytes.length} are '
          'present.',
      fieldPath: 'glb.length',
    );
  }
  if (declaredLength < 20) {
    parser.fail(
      'gltf.malformed_glb',
      'GLB length $declaredLength is too small to contain a JSON chunk.',
      fieldPath: 'glb.length',
    );
  }

  String? jsonText;
  Uint8List? bin;
  var offset = 12;
  var chunkIndex = 0;
  while (offset < declaredLength) {
    if (offset + 8 > declaredLength) {
      parser.fail(
        'gltf.malformed_glb',
        'Truncated chunk header at byte $offset.',
        fieldPath: 'glb.chunks[$chunkIndex]',
      );
    }
    final chunkHeader = ByteData.sublistView(bytes, offset, offset + 8);
    final chunkLength = chunkHeader.getUint32(0, Endian.little);
    final chunkType = chunkHeader.getUint32(4, Endian.little);
    offset += 8;
    if (offset + chunkLength > declaredLength ||
        offset + chunkLength > bytes.length) {
      parser.fail(
        'gltf.truncated_chunk',
        'Chunk $chunkIndex declares $chunkLength bytes but the container ends '
            'at $declaredLength.',
        fieldPath: 'glb.chunks[$chunkIndex]',
      );
    }
    final chunkBytes = Uint8List.sublistView(
      bytes,
      offset,
      offset + chunkLength,
    );
    if (chunkIndex == 0 && chunkType != 0x4e4f534a) {
      parser.fail(
        'gltf.missing_json_chunk',
        'The first GLB chunk must be JSON, found type '
            '0x${chunkType.toRadixString(16)}.',
        fieldPath: 'glb.chunks[0]',
      );
    }
    if (chunkType == 0x4e4f534a) {
      if (jsonText != null) {
        parser.fail(
          'gltf.malformed_glb',
          'GLB contains more than one JSON chunk.',
          fieldPath: 'glb.chunks[$chunkIndex]',
        );
      }
      try {
        jsonText = utf8.decode(chunkBytes);
      } on FormatException catch (error) {
        parser.fail(
          'gltf.invalid_json',
          'GLB JSON chunk is not valid UTF-8: ${error.message}',
          fieldPath: 'glb.chunks[$chunkIndex]',
        );
      }
    } else if (chunkType == 0x004e4942) {
      if (bin != null) {
        parser.fail(
          'gltf.malformed_glb',
          'GLB contains more than one BIN chunk.',
          fieldPath: 'glb.chunks[$chunkIndex]',
        );
      }
      bin = chunkBytes;
    }
    offset += chunkLength;
    chunkIndex++;
  }
  if (jsonText == null) {
    parser.fail(
      'gltf.missing_json_chunk',
      'GLB container has no JSON chunk.',
      fieldPath: 'glb.chunks',
    );
  }
  final dynamic decoded;
  try {
    decoded = jsonDecode(jsonText);
  } on FormatException catch (error) {
    parser.fail(
      'gltf.invalid_json',
      'GLB JSON chunk is not valid JSON: ${error.message}',
      fieldPath: r'$',
    );
  }
  return _GlbContainer(json: parser.requireMap(decoded, r'$'), bin: bin);
}

final class _BufferViewInfo {
  const _BufferViewInfo({
    required this.buffer,
    required this.byteOffset,
    required this.byteLength,
    required this.byteStride,
  });
  final int buffer;
  final int byteOffset;
  final int byteLength;
  final int? byteStride;
}

final class _SparseInfo {
  const _SparseInfo({
    required this.count,
    required this.indicesView,
    required this.indicesByteOffset,
    required this.indicesComponentType,
    required this.valuesView,
    required this.valuesByteOffset,
  });
  final int count;
  final int indicesView;
  final int indicesByteOffset;
  final int indicesComponentType;
  final int valuesView;
  final int valuesByteOffset;
}

final class _AccessorInfo {
  const _AccessorInfo({
    required this.bufferView,
    required this.byteOffset,
    required this.componentType,
    required this.componentSize,
    required this.components,
    required this.normalized,
    required this.count,
    required this.typeName,
    required this.sparse,
  });
  final int? bufferView;
  final int byteOffset;
  final int componentType;
  final int componentSize;
  final int components;
  final bool normalized;
  final int count;
  final String typeName;
  final _SparseInfo? sparse;

  int get elementSize => componentSize * components;
}

const Map<int, int> _componentSizes = <int, int>{
  5120: 1, // BYTE
  5121: 1, // UNSIGNED_BYTE
  5122: 2, // SHORT
  5123: 2, // UNSIGNED_SHORT
  5125: 4, // UNSIGNED_INT
  5126: 4, // FLOAT
};

const Map<String, int> _accessorComponents = <String, int>{
  'SCALAR': 1,
  'VEC2': 2,
  'VEC3': 3,
  'VEC4': 4,
  'MAT2': 4,
  'MAT3': 9,
  'MAT4': 16,
};

const Set<String> _supportedRequiredExtensions = <String>{};

final class _NodeInfo {
  const _NodeInfo({
    required this.index,
    required this.name,
    required this.children,
    required this.translation,
    required this.rotation,
    required this.scale,
    required this.parent,
    required this.isCameraOrLight,
  });
  final int index;
  final String name;
  final List<int> children;
  final List<double> translation;
  final List<double> rotation;
  final List<double> scale;
  final int? parent;
  final bool isCameraOrLight;

  _NodeInfo withParent(int? value) => _NodeInfo(
    index: index,
    name: name,
    children: children,
    translation: translation,
    rotation: rotation,
    scale: scale,
    parent: value,
    isCameraOrLight: isCameraOrLight,
  );
}

final class _GltfParser {
  _GltfParser(this.options);

  final GltfImportOptions options;
  late Map<String, Object?> _document;
  late List<Map<String, Object?>> _bufferMaps;
  late List<_BufferViewInfo> _bufferViews;
  final List<Uint8List> _buffers = <Uint8List>[];
  final List<ByteData> _bufferData = <ByteData>[];
  final List<int> _bufferDeclaredLengths = <int>[];
  late List<_AccessorInfo> _accessors;
  final Map<int, List<double>> _accessorCache = <int, List<double>>{};
  late List<_NodeInfo> _nodes;
  late SourceSkeleton _skeleton;
  final List<Map<String, Object?>> _nonSkeletalChannels =
      <Map<String, Object?>>[];

  SourceBasis get _basis {
    final explicit = options.basis;
    if (explicit != null) {
      explicit.validate();
      return explicit;
    }
    return gltfDefaultBasis;
  }

  Never fail(
    String code,
    String message, {
    String? nodeId,
    String? fieldPath,
    String? remediation,
    List<Diagnostic> extra = const <Diagnostic>[],
  }) {
    final diagnostics = <Diagnostic>[
      Diagnostic(
        stage: 'import',
        code: code,
        severity: DiagnosticSeverity.error,
        message: message,
        resourceId: options.sourceId,
        nodeId: nodeId,
        fieldPath: fieldPath,
        remediation: remediation,
      ),
      ...extra,
    ];
    throw SceneLocomotionException(diagnostics, message: message);
  }

  Map<String, Object?> requireMap(Object? value, String fieldPath) {
    if (value is Map) {
      final out = <String, Object?>{};
      for (final entry in value.entries) {
        if (entry.key is! String) {
          fail(
            'gltf.invalid_json',
            'Object at $fieldPath has a non-string key.',
            fieldPath: fieldPath,
          );
        }
        out[entry.key as String] = entry.value;
      }
      return out;
    }
    fail(
      'gltf.invalid_json',
      'Expected an object at $fieldPath.',
      fieldPath: fieldPath,
    );
  }

  List<Object?> requireList(Object? value, String fieldPath) {
    if (value is List) return value;
    fail(
      'gltf.invalid_json',
      'Expected an array at $fieldPath.',
      fieldPath: fieldPath,
    );
  }

  List<Object?>? optionalList(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    final value = map[key];
    if (value == null) return null;
    return requireList(value, '$path.$key');
  }

  Map<String, Object?> requireMapField(
    Map<String, Object?> map,
    String key,
    String path,
  ) {
    final value = map[key];
    return requireMap(value, '$path.$key');
  }

  int requireInt(Object? value, String fieldPath) {
    if (value is int) return value;
    fail(
      'gltf.invalid_json',
      'Expected an integer at $fieldPath.',
      fieldPath: fieldPath,
    );
  }

  int optionalInt(
    Map<String, Object?> map,
    String key,
    String path,
    int fallback,
  ) {
    final value = map[key];
    if (value == null) return fallback;
    return requireInt(value, '$path.$key');
  }

  int? optionalNullableInt(Map<String, Object?> map, String key, String path) {
    final value = map[key];
    if (value == null) return null;
    return requireInt(value, '$path.$key');
  }

  double requireDouble(Object? value, String fieldPath) {
    if (value is num) {
      final result = value.toDouble();
      if (!result.isFinite) {
        fail(
          'gltf.non_finite_value',
          'Non-finite number at $fieldPath.',
          fieldPath: fieldPath,
        );
      }
      return result;
    }
    fail(
      'gltf.invalid_json',
      'Expected a number at $fieldPath.',
      fieldPath: fieldPath,
    );
  }

  String? optionalString(Map<String, Object?> map, String key, String path) {
    final value = map[key];
    if (value == null) return null;
    if (value is String) return value;
    fail(
      'gltf.invalid_json',
      'Expected a string at $path.$key.',
      fieldPath: '$path.$key',
    );
  }

  List<double> requireDoubleList(Object? value, String fieldPath, int length) {
    final list = requireList(value, fieldPath);
    if (list.length != length) {
      fail(
        'gltf.invalid_node_transform',
        'Expected $length numbers at $fieldPath, found ${list.length}.',
        fieldPath: fieldPath,
      );
    }
    return <double>[
      for (var i = 0; i < list.length; i++)
        requireDouble(list[i], '$fieldPath[$i]'),
    ];
  }

  Future<SourceAsset> parseDocument(
    Map<String, Object?> document, {
    required Uint8List? embeddedBin,
    required bool sourceWasGlb,
    required Uint8List? originalGlbBytes,
  }) async {
    _document = document;
    _validateAssetVersion();
    _validateRequiredExtensions();
    await _loadBuffers(embeddedBin);
    _parseBufferViews();
    _parseAccessors();
    _parseNodes();
    final skins = _parseSkins();
    final skeletalNodes = _computeSkeletalNodes(skins);
    _skeleton = _buildSkeleton(skins, skeletalNodes, sourceWasGlb);
    final allTakes = _parseAnimations(skeletalNodes);
    final selectedTakes = _selectTakes(allTakes);
    final metadata = <String, Object?>{
      'format': sourceWasGlb ? 'glb' : 'gltf',
      'nodeCount': _nodes.length,
      'skinCount': skins.length,
      'jointCount': _skeleton.joints.length,
      'takeCount': selectedTakes.length,
      'nonSkeletalChannels': <Object?>[
        for (final channel in _nonSkeletalChannels)
          if (selectedTakes.any(
            (take) =>
                (take.metadata['animationIndex'] as int?) ==
                channel['animationIndex'],
          ))
            channel,
      ],
    };
    final asset = await _attachCharacterBytes(
      metadata: metadata,
      sourceWasGlb: sourceWasGlb,
      originalGlbBytes: originalGlbBytes,
    );
    return SourceAsset(
      format: sourceWasGlb ? SourceFormat.glb : SourceFormat.gltf,
      basis: _basis,
      skeleton: _skeleton,
      takes: List<SourceTake>.unmodifiable(selectedTakes),
      characterGlbBytes: asset.bytes,
      characterGlbName: asset.name,
      metadata: Map<String, Object?>.unmodifiable(metadata),
    );
  }

  void _validateAssetVersion() {
    final asset = _document['asset'];
    if (asset == null) {
      fail(
        'gltf.invalid_json',
        'Missing required "asset" object.',
        fieldPath: 'asset',
      );
    }
    final assetMap = requireMap(asset, 'asset');
    final version = optionalString(assetMap, 'version', 'asset');
    if (version == null || !version.startsWith('2.')) {
      fail(
        'gltf.unsupported_version',
        'glTF asset.version must be 2.x, found "${version ?? '<missing>'}".',
        fieldPath: 'asset.version',
      );
    }
    final minVersion = optionalString(assetMap, 'minVersion', 'asset');
    if (minVersion != null && minVersion != '2.0') {
      fail(
        'gltf.unsupported_version',
        'glTF asset.minVersion "$minVersion" is not supported.',
        fieldPath: 'asset.minVersion',
      );
    }
  }

  void _validateRequiredExtensions() {
    final required = optionalList(_document, 'extensionsRequired', r'$');
    if (required == null) return;
    final unsupported = <Diagnostic>[];
    for (var i = 0; i < required.length; i++) {
      final entry = required[i];
      if (entry is! String) {
        fail(
          'gltf.invalid_json',
          'extensionsRequired[$i] must be a string.',
          fieldPath: 'extensionsRequired[$i]',
        );
      }
      if (!_supportedRequiredExtensions.contains(entry)) {
        unsupported.add(
          Diagnostic(
            stage: 'import',
            code: 'gltf.unsupported_extension',
            severity: DiagnosticSeverity.error,
            message: 'Required extension "$entry" is not supported.',
            resourceId: options.sourceId,
            fieldPath: 'extensionsRequired[$i]',
            remediation:
                'Remove the extension requirement or supply a converter that '
                'supports "$entry".',
          ),
        );
      }
    }
    if (unsupported.isNotEmpty) {
      final names = unsupported
          .map((diagnostic) => diagnostic.message)
          .join('; ');
      throw SceneLocomotionException(
        unsupported,
        message: 'Unsupported required extensions: $names',
      );
    }
  }

  Future<void> _loadBuffers(Uint8List? embeddedBin) async {
    final rawBuffers =
        optionalList(_document, 'buffers', r'$') ?? const <Object?>[];
    _bufferMaps = <Map<String, Object?>>[];
    _buffers
      ..clear()
      ..addAll(List<Uint8List>.filled(rawBuffers.length, Uint8List(0)));
    _bufferData
      ..clear()
      ..addAll(
        List<ByteData>.filled(
          rawBuffers.length,
          ByteData.sublistView(Uint8List(0)),
        ),
      );
    _bufferDeclaredLengths
      ..clear()
      ..addAll(List<int>.filled(rawBuffers.length, 0));
    for (var i = 0; i < rawBuffers.length; i++) {
      _bufferMaps.add(requireMap(rawBuffers[i], 'buffers[$i]'));
    }
    final rawViews =
        optionalList(_document, 'bufferViews', r'$') ?? const <Object?>[];
    final usedBuffers = <int>{};
    for (var i = 0; i < rawViews.length; i++) {
      final view = requireMap(rawViews[i], 'bufferViews[$i]');
      final buffer = requireInt(view['buffer'], 'bufferViews[$i].buffer');
      if (buffer < 0 || buffer >= rawBuffers.length) {
        fail(
          'gltf.malformed_buffer',
          'bufferViews[$i] references buffer $buffer, but only '
              '${rawBuffers.length} buffers exist.',
          fieldPath: 'bufferViews[$i].buffer',
        );
      }
      usedBuffers.add(buffer);
    }
    for (var i = 0; i < rawBuffers.length; i++) {
      final map = _bufferMaps[i];
      final byteLength = requireInt(
        map['byteLength'],
        'buffers[$i].byteLength',
      );
      if (byteLength < 0) {
        fail(
          'gltf.malformed_buffer',
          'buffers[$i].byteLength must be non-negative.',
          fieldPath: 'buffers[$i].byteLength',
        );
      }
      _bufferDeclaredLengths[i] = byteLength;
      if (!usedBuffers.contains(i)) {
        _buffers[i] = Uint8List(0);
        _bufferData[i] = ByteData.sublistView(_buffers[i]);
        continue;
      }
      final uri = optionalString(map, 'uri', 'buffers[$i]');
      Uint8List loaded;
      if (uri == null) {
        if (i != 0 || embeddedBin == null) {
          fail(
            'gltf.malformed_buffer',
            'buffers[$i] has no URI and no embedded BIN chunk is available.',
            fieldPath: 'buffers[$i]',
            remediation:
                'Embed the buffer in a GLB BIN chunk or supply a URI plus a '
                'resolver.',
          );
        }
        loaded = embeddedBin;
      } else if (uri.startsWith('data:')) {
        loaded = _decodeDataUri(uri, 'buffers[$i].uri');
      } else {
        final resolver = options.resolveExternal;
        if (resolver == null) {
          fail(
            'gltf.external_buffer_unavailable',
            'Buffer URI "$uri" requires GltfImportOptions.resolveExternal.',
            fieldPath: 'buffers[$i].uri',
            remediation:
                'Supply a scoped resolver for external buffers instead of '
                'fetching URIs implicitly.',
          );
        }
        try {
          loaded = await resolver(uri);
        } catch (error) {
          fail(
            'gltf.external_buffer_error',
            'Resolver failed for "$uri": $error',
            fieldPath: 'buffers[$i].uri',
          );
        }
      }
      if (loaded.length < byteLength) {
        fail(
          'gltf.malformed_buffer',
          'buffers[$i] declares $byteLength bytes but only ${loaded.length} '
              'were loaded.',
          fieldPath: 'buffers[$i].byteLength',
        );
      }
      _buffers[i] = loaded;
      _bufferData[i] = ByteData.sublistView(loaded);
    }
  }

  Uint8List _decodeDataUri(String uri, String fieldPath) {
    final comma = uri.indexOf(',');
    if (comma == -1) {
      fail(
        'gltf.malformed_buffer',
        'Malformed data URI at $fieldPath (missing comma).',
        fieldPath: fieldPath,
      );
    }
    final header = uri.substring(0, comma);
    final payload = uri.substring(comma + 1);
    try {
      if (header.endsWith(';base64')) {
        return Uint8List.fromList(base64.decode(payload));
      }
      return Uint8List.fromList(utf8.encode(Uri.decodeComponent(payload)));
    } on FormatException catch (error) {
      fail(
        'gltf.malformed_buffer',
        'Malformed data URI at $fieldPath: ${error.message}',
        fieldPath: fieldPath,
      );
    }
  }

  void _parseBufferViews() {
    final rawViews =
        optionalList(_document, 'bufferViews', r'$') ?? const <Object?>[];
    _bufferViews = <_BufferViewInfo>[];
    for (var i = 0; i < rawViews.length; i++) {
      final map = requireMap(rawViews[i], 'bufferViews[$i]');
      final buffer = requireInt(map['buffer'], 'bufferViews[$i].buffer');
      final byteOffset = optionalInt(map, 'byteOffset', 'bufferViews[$i]', 0);
      final byteLength = requireInt(
        map['byteLength'],
        'bufferViews[$i].byteLength',
      );
      if (byteOffset < 0 || byteLength < 0) {
        fail(
          'gltf.malformed_buffer',
          'bufferViews[$i] has a negative offset or length.',
          fieldPath: 'bufferViews[$i]',
        );
      }
      final stride = optionalNullableInt(map, 'byteStride', 'bufferViews[$i]');
      if (stride != null && stride <= 0) {
        fail(
          'gltf.invalid_stride',
          'bufferViews[$i].byteStride must be positive.',
          fieldPath: 'bufferViews[$i].byteStride',
        );
      }
      final bufferBytes = _buffers[buffer];
      final declared = _bufferDeclaredLengths[buffer];
      if (byteOffset + byteLength > declared ||
          byteOffset + byteLength > bufferBytes.length) {
        fail(
          'gltf.malformed_buffer',
          'bufferViews[$i] range $byteOffset+$byteLength exceeds buffer $buffer '
              '($declared bytes).',
          fieldPath: 'bufferViews[$i]',
        );
      }
      _bufferViews.add(
        _BufferViewInfo(
          buffer: buffer,
          byteOffset: byteOffset,
          byteLength: byteLength,
          byteStride: stride,
        ),
      );
    }
  }

  void _parseAccessors() {
    final raw = optionalList(_document, 'accessors', r'$') ?? const <Object?>[];
    _accessors = <_AccessorInfo>[];
    for (var i = 0; i < raw.length; i++) {
      final path = 'accessors[$i]';
      final map = requireMap(raw[i], path);
      final componentType = requireInt(
        map['componentType'],
        '$path.componentType',
      );
      final componentSize = _componentSizes[componentType];
      if (componentSize == null) {
        fail(
          'gltf.invalid_accessor',
          'Unsupported componentType $componentType at $path.',
          fieldPath: '$path.componentType',
        );
      }
      final typeName = map['type'];
      if (typeName is! String || _accessorComponents[typeName] == null) {
        fail(
          'gltf.invalid_accessor',
          'Unsupported accessor type "$typeName" at $path.',
          fieldPath: '$path.type',
        );
      }
      final components = _accessorComponents[typeName]!;
      final count = requireInt(map['count'], '$path.count');
      if (count < 0) {
        fail(
          'gltf.invalid_accessor',
          '$path.count must be non-negative.',
          fieldPath: '$path.count',
        );
      }
      final normalized = map['normalized'] == true;
      final rawBufferView = optionalNullableInt(map, 'bufferView', path);
      int? bufferView;
      if (rawBufferView != null) {
        if (rawBufferView < 0 || rawBufferView >= _bufferViews.length) {
          fail(
            'gltf.invalid_accessor',
            '$path.bufferView references missing bufferView $rawBufferView.',
            fieldPath: '$path.bufferView',
          );
        }
        bufferView = rawBufferView;
      }
      final byteOffset = optionalInt(map, 'byteOffset', path, 0);
      if (byteOffset < 0) {
        fail(
          'gltf.invalid_accessor',
          '$path.byteOffset must be non-negative.',
          fieldPath: '$path.byteOffset',
        );
      }
      _SparseInfo? sparse;
      if (map['sparse'] != null) {
        final sparseMap = requireMap(map['sparse'], '$path.sparse');
        final sparseCount = requireInt(
          sparseMap['count'],
          '$path.sparse.count',
        );
        if (sparseCount < 0 || sparseCount > count) {
          fail(
            'gltf.invalid_sparse',
            '$path.sparse.count $sparseCount must be between 0 and $count.',
            fieldPath: '$path.sparse.count',
          );
        }
        final indices = requireMapField(sparseMap, 'indices', '$path.sparse');
        final values = requireMapField(sparseMap, 'values', '$path.sparse');
        final indicesView = requireInt(
          indices['bufferView'],
          '$path.sparse.indices.bufferView',
        );
        final valuesView = requireInt(
          values['bufferView'],
          '$path.sparse.values.bufferView',
        );
        if (indicesView < 0 ||
            indicesView >= _bufferViews.length ||
            valuesView < 0 ||
            valuesView >= _bufferViews.length) {
          fail(
            'gltf.invalid_sparse',
            '$path.sparse references a missing bufferView.',
            fieldPath: '$path.sparse',
          );
        }
        final indicesComponentType = requireInt(
          indices['componentType'],
          '$path.sparse.indices.componentType',
        );
        if (indicesComponentType != 5121 &&
            indicesComponentType != 5123 &&
            indicesComponentType != 5125) {
          fail(
            'gltf.invalid_sparse',
            '$path.sparse.indices.componentType $indicesComponentType is not '
                'an unsigned integer type.',
            fieldPath: '$path.sparse.indices.componentType',
          );
        }
        final indicesOffset = optionalInt(
          indices,
          'byteOffset',
          '$path.sparse.indices',
          0,
        );
        final valuesOffset = optionalInt(
          values,
          'byteOffset',
          '$path.sparse.values',
          0,
        );
        final indexSize = _componentSizes[indicesComponentType]!;
        final indexRange = indicesOffset + sparseCount * indexSize;
        if (indicesOffset < 0 ||
            indexRange > _bufferViews[indicesView].byteLength) {
          fail(
            'gltf.malformed_buffer',
            '$path.sparse.indices exceeds its bufferView.',
            fieldPath: '$path.sparse.indices',
          );
        }
        final valueRange =
            valuesOffset + sparseCount * components * componentSize;
        if (valuesOffset < 0 ||
            valueRange > _bufferViews[valuesView].byteLength) {
          fail(
            'gltf.malformed_buffer',
            '$path.sparse.values exceeds its bufferView.',
            fieldPath: '$path.sparse.values',
          );
        }
        sparse = _SparseInfo(
          count: sparseCount,
          indicesView: indicesView,
          indicesByteOffset: indicesOffset,
          indicesComponentType: indicesComponentType,
          valuesView: valuesView,
          valuesByteOffset: valuesOffset,
        );
      }
      final elementSize = componentSize * components;
      if (bufferView != null) {
        final view = _bufferViews[bufferView];
        final stride = view.byteStride ?? elementSize;
        if (stride < elementSize) {
          fail(
            'gltf.invalid_stride',
            '$path uses byteStride $stride smaller than element size '
                '$elementSize.',
            fieldPath: '$path.bufferView',
          );
        }
        final required = count == 0
            ? 0
            : byteOffset + (count - 1) * stride + elementSize;
        if (byteOffset + (count == 0 ? 0 : elementSize) > view.byteLength ||
            required > view.byteLength) {
          fail(
            'gltf.malformed_buffer',
            '$path data range exceeds bufferViews[$bufferView] '
                '(${view.byteLength} bytes).',
            fieldPath: path,
          );
        }
      }
      _accessors.add(
        _AccessorInfo(
          bufferView: bufferView,
          byteOffset: byteOffset,
          componentType: componentType,
          componentSize: componentSize,
          components: components,
          normalized: normalized,
          count: count,
          typeName: typeName,
          sparse: sparse,
        ),
      );
    }
  }

  List<double> readAccessor(int index, String fieldPath) {
    if (index < 0 || index >= _accessors.length) {
      fail(
        'gltf.invalid_accessor',
        'Accessor $index does not exist (referenced at $fieldPath).',
        fieldPath: fieldPath,
      );
    }
    final cached = _accessorCache[index];
    if (cached != null) return cached;
    final info = _accessors[index];
    final values = List<double>.filled(info.count * info.components, 0);
    final elementSize = info.elementSize;
    if (info.bufferView != null) {
      final view = _bufferViews[info.bufferView!];
      final bytes = _bufferData[view.buffer];
      final stride = view.byteStride ?? elementSize;
      var base = view.byteOffset + info.byteOffset;
      for (var key = 0; key < info.count; key++) {
        for (var component = 0; component < info.components; component++) {
          values[key * info.components + component] = _readComponent(
            bytes,
            base + component * info.componentSize,
            info.componentType,
            info.normalized,
          );
        }
        base += stride;
      }
    }
    final sparse = info.sparse;
    if (sparse != null) {
      final indicesView = _bufferViews[sparse.indicesView];
      final indicesBytes = _bufferData[indicesView.buffer];
      final valuesView = _bufferViews[sparse.valuesView];
      final valueBytes = _bufferData[valuesView.buffer];
      final indexSize = _componentSizes[sparse.indicesComponentType]!;
      var previous = -1;
      for (var entry = 0; entry < sparse.count; entry++) {
        final rawIndex = _readComponent(
          indicesBytes,
          indicesView.byteOffset + sparse.indicesByteOffset + entry * indexSize,
          sparse.indicesComponentType,
          false,
        ).toInt();
        if (rawIndex <= previous || rawIndex >= info.count) {
          fail(
            'gltf.invalid_sparse',
            'Accessor $index sparse index $rawIndex at entry $entry is out of '
                'range or not strictly increasing.',
            fieldPath: 'accessors[$index].sparse.indices',
          );
        }
        previous = rawIndex;
        final valueBase =
            valuesView.byteOffset +
            sparse.valuesByteOffset +
            entry * elementSize;
        for (var component = 0; component < info.components; component++) {
          values[rawIndex * info.components + component] = _readComponent(
            valueBytes,
            valueBase + component * info.componentSize,
            info.componentType,
            info.normalized,
          );
        }
      }
    }
    final result = List<double>.unmodifiable(values);
    _accessorCache[index] = result;
    return result;
  }

  double _readComponent(
    ByteData data,
    int offset,
    int componentType,
    bool normalized,
  ) {
    switch (componentType) {
      case 5120:
        final value = data.getInt8(offset);
        return normalized ? math.max(value / 127.0, -1.0) : value.toDouble();
      case 5121:
        final value = data.getUint8(offset);
        return normalized ? value / 255.0 : value.toDouble();
      case 5122:
        final value = data.getInt16(offset, Endian.little);
        return normalized ? math.max(value / 32767.0, -1.0) : value.toDouble();
      case 5123:
        final value = data.getUint16(offset, Endian.little);
        return normalized ? value / 65535.0 : value.toDouble();
      case 5125:
        return data.getUint32(offset, Endian.little).toDouble();
      case 5126:
        return data.getFloat32(offset, Endian.little);
      default:
        fail(
          'gltf.invalid_accessor',
          'Unsupported componentType $componentType.',
        );
    }
  }

  List<double> _nodeTrsFromMatrix(List<double> matrix, int nodeIndex) {
    final out = Float64List(10);
    final issue = decomposeTrsMatrixInto(matrix, 0, out, 0);
    if (issue != MatrixDecompositionIssue.none) {
      fail(
        'gltf.invalid_node_transform',
        'Node $nodeIndex matrix cannot be represented as TRS '
            '(${issue.name}).',
        fieldPath: 'nodes[$nodeIndex].matrix',
        remediation: 'Export node transforms as pure translate/rotate/scale.',
      );
    }
    return <double>[
      out[0],
      out[1],
      out[2],
      out[3],
      out[4],
      out[5],
      out[6],
      out[7],
      out[8],
      out[9],
    ];
  }

  void _parseNodes() {
    final rawNodes =
        optionalList(_document, 'nodes', r'$') ?? const <Object?>[];
    _nodes = <_NodeInfo>[];
    final parentOf = List<int?>.filled(rawNodes.length, null);
    for (var i = 0; i < rawNodes.length; i++) {
      final path = 'nodes[$i]';
      final map = requireMap(rawNodes[i], path);
      final rawName = optionalString(map, 'name', path);
      final name = (rawName == null || rawName.isEmpty) ? 'node_$i' : rawName;
      final children = <int>[];
      final rawChildren = optionalList(map, 'children', path);
      if (rawChildren != null) {
        for (var c = 0; c < rawChildren.length; c++) {
          final child = requireInt(rawChildren[c], '$path.children[$c]');
          if (child < 0 || child >= rawNodes.length) {
            fail(
              'gltf.broken_hierarchy',
              'Node $i child $child is out of range (0..${rawNodes.length - 1}).',
              nodeId: 'node_$i',
              fieldPath: '$path.children[$c]',
            );
          }
          if (child == i) {
            fail(
              'gltf.broken_hierarchy',
              'Node $i lists itself as a child.',
              nodeId: 'node_$i',
              fieldPath: '$path.children[$c]',
            );
          }
          if (parentOf[child] != null) {
            fail(
              'gltf.broken_hierarchy',
              'Node $child has multiple parents (${parentOf[child]} and $i).',
              nodeId: 'node_$child',
              fieldPath: '$path.children[$c]',
            );
          }
          parentOf[child] = i;
          children.add(child);
        }
      }
      List<double> translation;
      List<double> rotation;
      List<double> scale;
      if (map['matrix'] != null) {
        final matrix = requireDoubleList(map['matrix'], '$path.matrix', 16);
        final trs = _nodeTrsFromMatrix(matrix, i);
        translation = List<double>.unmodifiable(trs.sublist(0, 3));
        rotation = List<double>.unmodifiable(trs.sublist(3, 7));
        scale = List<double>.unmodifiable(trs.sublist(7, 10));
      } else {
        translation = map['translation'] == null
            ? const <double>[0, 0, 0]
            : List<double>.unmodifiable(
                requireDoubleList(map['translation'], '$path.translation', 3),
              );
        final rawRotation = map['rotation'] == null
            ? const <double>[0, 0, 0, 1]
            : requireDoubleList(map['rotation'], '$path.rotation', 4);
        final normSq = rawRotation.fold<double>(
          0,
          (sum, value) => sum + value * value,
        );
        if (!normSq.isFinite || normSq <= 1e-24) {
          fail(
            'gltf.invalid_node_transform',
            'Node $i rotation quaternion has zero length.',
            nodeId: 'node_$i',
            fieldPath: '$path.rotation',
          );
        }
        final norm = math.sqrt(normSq);
        rotation = List<double>.unmodifiable(
          rawRotation.map((value) => value / norm).toList(growable: false),
        );
        scale = map['scale'] == null
            ? const <double>[1, 1, 1]
            : List<double>.unmodifiable(
                requireDoubleList(map['scale'], '$path.scale', 3),
              );
      }
      final extensions = map['extensions'];
      final isCameraOrLight =
          map['camera'] != null ||
          (extensions is Map && extensions.containsKey('KHR_lights_punctual'));
      _nodes.add(
        _NodeInfo(
          index: i,
          name: name,
          children: List<int>.unmodifiable(children),
          translation: translation,
          rotation: rotation,
          scale: scale,
          parent: null,
          isCameraOrLight: isCameraOrLight,
        ),
      );
    }
    for (var i = 0; i < _nodes.length; i++) {
      _nodes[i] = _nodes[i].withParent(parentOf[i]);
    }
    _validateNoCycles();
    _validateScenes();
  }

  void _validateNoCycles() {
    final state = List<int>.filled(_nodes.length, 0);
    for (var start = 0; start < _nodes.length; start++) {
      if (state[start] != 0) continue;
      int? cursor = start;
      final chain = <int>[];
      while (cursor != null) {
        if (state[cursor] == 1) {
          final cycleStart = chain.indexOf(cursor);
          final cycle = [...chain.sublist(cycleStart), cursor].join(' -> ');
          fail(
            'gltf.broken_hierarchy',
            'Node hierarchy contains a cycle: $cycle.',
            nodeId: 'node_$cursor',
            fieldPath: 'nodes[$cursor]',
          );
        }
        if (state[cursor] == 2) break;
        state[cursor] = 1;
        chain.add(cursor);
        cursor = _nodes[cursor].parent;
      }
      for (final node in chain) {
        state[node] = 2;
      }
    }
  }

  void _validateScenes() {
    final rawScenes = optionalList(_document, 'scenes', r'$');
    if (rawScenes == null) return;
    for (var s = 0; s < rawScenes.length; s++) {
      final scene = requireMap(rawScenes[s], 'scenes[$s]');
      final roots = optionalList(scene, 'nodes', 'scenes[$s]');
      if (roots == null) continue;
      for (var i = 0; i < roots.length; i++) {
        final node = requireInt(roots[i], 'scenes[$s].nodes[$i]');
        if (node < 0 || node >= _nodes.length) {
          fail(
            'gltf.broken_hierarchy',
            'scenes[$s].nodes[$i] references missing node $node.',
            fieldPath: 'scenes[$s].nodes[$i]',
          );
        }
        final parent = _nodes[node].parent;
        if (parent != null) {
          fail(
            'gltf.broken_hierarchy',
            'Scene root node $node also has parent $parent.',
            nodeId: 'node_$node',
            fieldPath: 'scenes[$s].nodes[$i]',
          );
        }
      }
    }
    final active = optionalNullableInt(_document, 'scene', r'$');
    if (active != null && (active < 0 || active >= rawScenes.length)) {
      fail(
        'gltf.broken_hierarchy',
        'Default scene index $active is out of range.',
        fieldPath: 'scene',
      );
    }
  }

  List<_RawSkin> _parseSkins() {
    final rawSkins =
        optionalList(_document, 'skins', r'$') ?? const <Object?>[];
    final result = <_RawSkin>[];
    for (var i = 0; i < rawSkins.length; i++) {
      final path = 'skins[$i]';
      final map = requireMap(rawSkins[i], path);
      final rawJoints = optionalList(map, 'joints', path);
      if (rawJoints == null) {
        fail(
          'gltf.invalid_skin',
          '$path.joints is required.',
          fieldPath: '$path.joints',
        );
      }
      final jointNodes = <int>[];
      for (var j = 0; j < rawJoints.length; j++) {
        final node = requireInt(rawJoints[j], '$path.joints[$j]');
        if (node < 0 || node >= _nodes.length) {
          fail(
            'gltf.broken_hierarchy',
            '$path.joints[$j] references missing node $node.',
            fieldPath: '$path.joints[$j]',
          );
        }
        jointNodes.add(node);
      }
      final name = optionalString(map, 'name', path);
      final rawIbm = optionalNullableInt(map, 'inverseBindMatrices', path);
      List<List<double>> matrices;
      if (rawIbm == null) {
        matrices = List<List<double>>.unmodifiable(<List<double>>[
          for (var j = 0; j < jointNodes.length; j++)
            List<double>.unmodifiable(<double>[
              1,
              0,
              0,
              0,
              0,
              1,
              0,
              0,
              0,
              0,
              1,
              0,
              0,
              0,
              0,
              1,
            ]),
        ]);
      } else {
        if (rawIbm < 0 || rawIbm >= _accessors.length) {
          fail(
            'gltf.invalid_skin',
            '$path.inverseBindMatrices references missing accessor $rawIbm.',
            fieldPath: '$path.inverseBindMatrices',
          );
        }
        final accessor = _accessors[rawIbm];
        if (accessor.typeName != 'MAT4') {
          fail(
            'gltf.invalid_skin',
            '$path.inverseBindMatrices accessor must be MAT4, found '
                '${accessor.typeName}.',
            fieldPath: '$path.inverseBindMatrices',
          );
        }
        if (accessor.count != jointNodes.length) {
          fail(
            'gltf.invalid_skin',
            '$path has ${jointNodes.length} joints but ${accessor.count} '
                'inverse bind matrices.',
            fieldPath: '$path.inverseBindMatrices',
          );
        }
        final flat = readAccessor(rawIbm, '$path.inverseBindMatrices');
        matrices = <List<double>>[];
        for (var j = 0; j < jointNodes.length; j++) {
          final matrix = flat.sublist(j * 16, j * 16 + 16);
          for (final value in matrix) {
            if (!value.isFinite) {
              fail(
                'gltf.non_finite_value',
                '$path inverse bind matrix $j contains a non-finite value.',
                fieldPath: '$path.inverseBindMatrices',
              );
            }
          }
          matrices.add(List<double>.unmodifiable(matrix));
        }
        matrices = List<List<double>>.unmodifiable(matrices);
      }
      result.add(
        _RawSkin(
          name: name == null || name.isEmpty ? 'skin_$i' : name,
          jointNodes: List<int>.unmodifiable(jointNodes),
          inverseBindMatrices: matrices,
        ),
      );
    }
    return result;
  }

  Set<int> _computeSkeletalNodes(List<_RawSkin> skins) {
    final skeletal = <int>{};
    if (skins.any((skin) => skin.jointNodes.isNotEmpty)) {
      for (final skin in skins) {
        for (final node in skin.jointNodes) {
          int? cursor = node;
          while (cursor != null && skeletal.add(cursor)) {
            cursor = _nodes[cursor].parent;
          }
          // Ancestors already added; continue with other joints.
        }
      }
      return skeletal;
    }
    final rawAnimations =
        optionalList(_document, 'animations', r'$') ?? const <Object?>[];
    for (var a = 0; a < rawAnimations.length; a++) {
      final animation = requireMap(rawAnimations[a], 'animations[$a]');
      final channels = optionalList(animation, 'channels', 'animations[$a]');
      if (channels == null) continue;
      for (var c = 0; c < channels.length; c++) {
        final channel = requireMap(channels[c], 'animations[$a].channels[$c]');
        final target = requireMapField(
          channel,
          'target',
          'animations[$a].channels[$c]',
        );
        final node = optionalNullableInt(
          target,
          'node',
          'animations[$a].channels[$c].target',
        );
        final path = optionalString(
          target,
          'path',
          'animations[$a].channels[$c].target',
        );
        if (node == null || node < 0 || node >= _nodes.length) continue;
        if (_nodes[node].isCameraOrLight) continue;
        if (path != 'translation' && path != 'rotation' && path != 'scale') {
          continue;
        }
        int? cursor = node;
        while (cursor != null && skeletal.add(cursor)) {
          cursor = _nodes[cursor].parent;
        }
      }
    }
    if (skeletal.isEmpty) {
      for (var i = 0; i < _nodes.length; i++) {
        skeletal.add(i);
      }
    }
    return skeletal;
  }

  SourceSkeleton _buildSkeleton(
    List<_RawSkin> skins,
    Set<int> skeletalNodes,
    bool sourceWasGlb,
  ) {
    final children = <int, List<int>>{};
    for (final node in _nodes) {
      children[node.index] = [...node.children]..sort();
    }
    final roots = <int>[
      for (final node in _nodes)
        if (skeletalNodes.contains(node.index) &&
            (node.parent == null || !skeletalNodes.contains(node.parent)))
          node.index,
    ]..sort();

    final joints = <SourceJoint>[];
    final idByNode = <int, String>{};
    final usedPaths = <String>{};
    final pathByNode = <int, String>{};

    void visit(int nodeIndex, String? parentId, String? parentPath) {
      final node = _nodes[nodeIndex];
      final id = 'node_$nodeIndex';
      var path = parentPath == null ? node.name : '$parentPath/${node.name}';
      if (usedPaths.contains(path)) {
        path = '$path@$nodeIndex';
      }
      while (usedPaths.contains(path)) {
        path = '$path@$nodeIndex';
      }
      usedPaths.add(path);
      idByNode[nodeIndex] = id;
      pathByNode[nodeIndex] = path;
      joints.add(
        SourceJoint(
          id: id,
          name: node.name,
          path: path,
          parentId: parentId,
          restTranslation: node.translation,
          restRotation: node.rotation,
          restScale: node.scale,
          isSkinJoint: skins.any((skin) => skin.jointNodes.contains(nodeIndex)),
          tags: const <String>['gltf'],
          metadata: Map<String, Object?>.unmodifiable(<String, Object?>{
            'gltfNodeIndex': nodeIndex,
          }),
        ),
      );
      for (final child in children[nodeIndex] ?? const <int>[]) {
        if (skeletalNodes.contains(child)) {
          visit(child, id, path);
        }
      }
    }

    for (final root in roots) {
      visit(root, null, null);
    }

    final sourceSkins = <SourceSkin>[];
    for (final rawSkin in skins) {
      sourceSkins.add(
        SourceSkin(
          name: rawSkin.name,
          jointIds: List<String>.unmodifiable(
            rawSkin.jointNodes.map((node) => idByNode[node]!),
          ),
          inverseBindMatrices: rawSkin.inverseBindMatrices,
        ),
      );
    }
    return SourceSkeleton(
      name: options.sourceId,
      joints: List<SourceJoint>.unmodifiable(joints),
      skins: List<SourceSkin>.unmodifiable(sourceSkins),
      metadata: Map<String, Object?>.unmodifiable(<String, Object?>{
        'format': sourceWasGlb ? 'glb' : 'gltf',
        'nodeCount': _nodes.length,
        'jointNodeIndices': <int>[...skeletalNodes]..sort(),
      }),
    );
  }

  List<SourceTake> _parseAnimations(Set<int> skeletalNodes) {
    final rawAnimations =
        optionalList(_document, 'animations', r'$') ?? const <Object?>[];
    final takes = <SourceTake>[];
    final usedIds = <String>{};
    for (var a = 0; a < rawAnimations.length; a++) {
      final path = 'animations[$a]';
      final animation = requireMap(rawAnimations[a], path);
      final rawName = optionalString(animation, 'name', path);
      final name = (rawName == null || rawName.isEmpty)
          ? 'animation_$a'
          : rawName;
      var id = name;
      if (!usedIds.add(id)) {
        id = '$name#$a';
        while (!usedIds.add(id)) {
          id = '$id#$a';
        }
      }
      final rawChannels = optionalList(animation, 'channels', path);
      final rawSamplers = optionalList(animation, 'samplers', path);
      if (rawChannels == null || rawSamplers == null) {
        fail(
          'gltf.invalid_animation',
          '$path must contain both "channels" and "samplers" arrays.',
          fieldPath: path,
        );
      }
      final samplers = <Map<String, Object?>>[];
      for (var s = 0; s < rawSamplers.length; s++) {
        samplers.add(requireMap(rawSamplers[s], '$path.samplers[$s]'));
      }
      final tracks = <SourceTrack>[];
      final seenTargets = <String>{};
      final takeReport = <Map<String, Object?>>[];
      var maxTime = 0.0;
      var keySlot = 0;
      for (var c = 0; c < rawChannels.length; c++) {
        final channelPath = '$path.channels[$c]';
        final channel = requireMap(rawChannels[c], channelPath);
        final target = requireMapField(channel, 'target', channelPath);
        final targetPath = optionalString(
          target,
          'path',
          '$channelPath.target',
        );
        if (targetPath == null) {
          fail(
            'gltf.invalid_channel',
            '$channelPath.target.path is required.',
            fieldPath: '$channelPath.target.path',
          );
        }
        final node = optionalNullableInt(target, 'node', '$channelPath.target');
        String nodeName = '<none>';
        if (node != null) {
          if (node < 0 || node >= _nodes.length) {
            fail(
              'gltf.broken_hierarchy',
              '$channelPath.target.node references missing node $node.',
              fieldPath: '$channelPath.target.node',
            );
          }
          nodeName = _nodes[node].name;
        }
        final isSkeletalTarget =
            node != null &&
            skeletalNodes.contains(node) &&
            const <String>{
              'translation',
              'rotation',
              'scale',
            }.contains(targetPath);
        if (!isSkeletalTarget) {
          final reason = targetPath == 'weights'
              ? 'morph_weights'
              : targetPath != 'translation' &&
                    targetPath != 'rotation' &&
                    targetPath != 'scale'
              ? 'unsupported_path'
              : node == null
              ? 'no_target_node'
              : !skeletalNodes.contains(node)
              ? 'non_skeletal_node'
              : 'unsupported_path';
          final report = <String, Object?>{
            'animation': name,
            'animationIndex': a,
            'channelIndex': c,
            'node': node,
            'nodeName': nodeName,
            'path': targetPath,
            'reason': reason,
          };
          takeReport.add(report);
          _nonSkeletalChannels.add(report);
          if (isSkeletalTarget == false &&
              node != null &&
              skeletalNodes.contains(node) &&
              targetPath != 'weights') {
            fail(
              'gltf.unsupported_channel',
              'Skeletal channel targets node "$nodeName" with unsupported '
                  'path "$targetPath".',
              nodeId: 'node_$node',
              fieldPath: '$channelPath.target.path',
            );
          }
          final samplerLast = _tryInputLastTime(channel, samplers, channelPath);
          if (samplerLast != null && samplerLast > maxTime) {
            maxTime = samplerLast;
          }
          continue;
        }
        if (node < 0) {
          fail(
            'gltf.broken_hierarchy',
            '$channelPath.target.node is out of range.',
            fieldPath: '$channelPath.target.node',
          );
        }
        final targetNode = node;
        final jointId = 'node_$targetNode';
        final channelKey = '$jointId:$targetPath';
        if (!seenTargets.add(channelKey)) {
          fail(
            'gltf.duplicate_channel',
            'Animation "$name" has duplicate $targetPath channels for node '
                '"${_nodes[targetNode].name}".',
            nodeId: jointId,
            fieldPath: channelPath,
          );
        }
        if (!_skeleton.joints.any((joint) => joint.id == jointId)) {
          fail(
            'gltf.broken_hierarchy',
            'Skeletal node $targetNode is missing from the built skeleton.',
            nodeId: jointId,
            fieldPath: channelPath,
          );
        }
        final samplerIndex = requireInt(
          channel['sampler'],
          '$channelPath.sampler',
        );
        if (samplerIndex < 0 || samplerIndex >= samplers.length) {
          fail(
            'gltf.invalid_channel',
            '$channelPath.sampler references missing sampler $samplerIndex.',
            fieldPath: '$channelPath.sampler',
          );
        }
        final samplerPath = '$path.samplers[$samplerIndex]';
        final sampler = samplers[samplerIndex];
        final interpolationName =
            optionalString(sampler, 'interpolation', samplerPath) ?? 'LINEAR';
        final MotionInterpolation interpolation;
        switch (interpolationName) {
          case 'STEP':
            interpolation = MotionInterpolation.step;
          case 'LINEAR':
            interpolation = MotionInterpolation.linear;
          case 'CUBICSPLINE':
            interpolation = MotionInterpolation.cubicSpline;
          default:
            fail(
              'gltf.unsupported_interpolation',
              'Sampler interpolation "$interpolationName" is not supported.',
              fieldPath: '$samplerPath.interpolation',
            );
        }
        final inputAccessor = requireInt(
          sampler['input'],
          '$samplerPath.input',
        );
        final outputAccessor = requireInt(
          sampler['output'],
          '$samplerPath.output',
        );
        if (inputAccessor < 0 || inputAccessor >= _accessors.length) {
          fail(
            'gltf.invalid_accessor',
            '$samplerPath.input references missing accessor $inputAccessor.',
            fieldPath: '$samplerPath.input',
          );
        }
        if (outputAccessor < 0 || outputAccessor >= _accessors.length) {
          fail(
            'gltf.invalid_accessor',
            '$samplerPath.output references missing accessor $outputAccessor.',
            fieldPath: '$samplerPath.output',
          );
        }
        final inputInfo = _accessors[inputAccessor];
        if (inputInfo.typeName != 'SCALAR') {
          fail(
            'gltf.invalid_accessor_type',
            '$samplerPath.input must be SCALAR, found ${inputInfo.typeName}.',
            fieldPath: '$samplerPath.input',
          );
        }
        if (inputInfo.count == 0) {
          fail(
            'gltf.empty_track',
            '$samplerPath.input has no key times.',
            fieldPath: '$samplerPath.input',
          );
        }
        final times = List<double>.unmodifiable(
          readAccessor(inputAccessor, '$samplerPath.input'),
        );
        for (var k = 0; k < times.length; k++) {
          if (!times[k].isFinite) {
            fail(
              'gltf.non_finite_value',
              'Key time $k is not finite.',
              fieldPath: '$samplerPath.input',
            );
          }
          if (times[k] < 0) {
            fail(
              'gltf.invalid_key_times',
              'Key time $k is negative (${times[k]}).',
              fieldPath: '$samplerPath.input',
            );
          }
          if (k > 0 && times[k] <= times[k - 1]) {
            fail(
              'gltf.invalid_key_times',
              'Key times must be strictly increasing: key $k (${times[k]}) '
                  'follows ${times[k - 1]}.',
              fieldPath: '$samplerPath.input',
            );
          }
        }
        final isRotation = targetPath == 'rotation';
        final expectedType = isRotation ? 'VEC4' : 'VEC3';
        final outputInfo = _accessors[outputAccessor];
        if (outputInfo.typeName != expectedType) {
          fail(
            'gltf.invalid_accessor_type',
            '$samplerPath.output for $targetPath must be $expectedType, found '
                '${outputInfo.typeName}.',
            fieldPath: '$samplerPath.output',
          );
        }
        final keyCount = times.length;
        final expectedOutputCount =
            interpolation == MotionInterpolation.cubicSpline
            ? keyCount * 3
            : keyCount;
        if (outputInfo.count < expectedOutputCount) {
          fail(
            'gltf.short_frame',
            '$samplerPath.output has ${outputInfo.count} frames, expected '
                '$expectedOutputCount for $keyCount keys.',
            fieldPath: '$samplerPath.output',
          );
        }
        if (outputInfo.count > expectedOutputCount) {
          fail(
            'gltf.mixed_sample_counts',
            '$samplerPath.output has ${outputInfo.count} frames, expected '
                '$expectedOutputCount for $keyCount keys.',
            fieldPath: '$samplerPath.output',
          );
        }
        var rawValues = readAccessor(outputAccessor, '$samplerPath.output');
        for (var v = 0; v < rawValues.length; v++) {
          if (!rawValues[v].isFinite) {
            fail(
              'gltf.non_finite_value',
              '$samplerPath.output value $v is not finite.',
              fieldPath: '$samplerPath.output',
            );
          }
        }
        if (isRotation) {
          rawValues = _normalizeRotations(
            rawValues,
            keyCount: keyCount,
            cubic: interpolation == MotionInterpolation.cubicSpline,
            fieldPath: '$samplerPath.output',
          );
        }
        final motionChannel = switch (targetPath) {
          'translation' => MotionChannel.translation,
          'rotation' => MotionChannel.rotation,
          _ => MotionChannel.scale,
        };
        tracks.add(
          SourceTrack(
            jointId: jointId,
            channel: motionChannel,
            interpolation: interpolation,
            times: times,
            values: rawValues,
            metadata: Map<String, Object?>.unmodifiable(<String, Object?>{
              'animationIndex': a,
              'channelIndex': c,
              'samplerIndex': samplerIndex,
              'keyCount': keyCount,
              'gltfInterpolation': interpolationName,
            }),
          ),
        );
        keySlot++;
        final last = times.last;
        if (last > maxTime) maxTime = last;
      }
      takes.add(
        SourceTake(
          id: id,
          name: name,
          duration: maxTime,
          sourceFps: 0,
          frameCount: 0,
          tracks: List<SourceTrack>.unmodifiable(tracks),
          metadata: Map<String, Object?>.unmodifiable(<String, Object?>{
            'animationIndex': a,
            'channelCount': rawChannels.length,
            'trackCount': tracks.length,
            'sourceFps': 0,
            'frameCount': 0,
            'nonSkeletalChannels': List<Map<String, Object?>>.unmodifiable(
              takeReport,
            ),
            'keySlotCount': keySlot,
          }),
        ),
      );
    }
    return takes;
  }

  double? _tryInputLastTime(
    Map<String, Object?> channel,
    List<Map<String, Object?>> samplers,
    String channelPath,
  ) {
    try {
      final samplerIndex = requireInt(
        channel['sampler'],
        '$channelPath.sampler',
      );
      if (samplerIndex < 0 || samplerIndex >= samplers.length) return null;
      final input = requireInt(
        samplers[samplerIndex]['input'],
        '$channelPath.sampler.input',
      );
      if (input < 0 || input >= _accessors.length) return null;
      final info = _accessors[input];
      if (info.typeName != 'SCALAR' || info.count == 0) return null;
      final times = readAccessor(input, '$channelPath.sampler.input');
      return times.last.isFinite ? times.last : null;
    } on SceneLocomotionException {
      return null;
    }
  }

  List<double> _normalizeRotations(
    List<double> values, {
    required int keyCount,
    required bool cubic,
    required String fieldPath,
  }) {
    final out = List<double>.of(values);
    final valueOffset = cubic ? 4 : 0;
    final stride = cubic ? 12 : 4;
    for (var key = 0; key < keyCount; key++) {
      final base = key * stride + valueOffset;
      final x = out[base];
      final y = out[base + 1];
      final z = out[base + 2];
      final w = out[base + 3];
      final normSq = x * x + y * y + z * z + w * w;
      if (!normSq.isFinite || normSq <= 1e-24) {
        fail(
          'gltf.invalid_rotation',
          'Rotation key $key has a zero-length quaternion at $fieldPath.',
          fieldPath: fieldPath,
        );
      }
      final inv = 1.0 / math.sqrt(normSq);
      out[base] = x * inv;
      out[base + 1] = y * inv;
      out[base + 2] = z * inv;
      out[base + 3] = w * inv;
    }
    return List<double>.unmodifiable(out);
  }

  List<SourceTake> _selectTakes(List<SourceTake> allTakes) {
    final requested = options.takeNames;
    if (requested.isEmpty) return allTakes;
    final available = allTakes.map((take) => take.id).toList(growable: false);
    final selected = <SourceTake>[];
    final chosen = <int>{};
    for (var i = 0; i < requested.length; i++) {
      final name = requested[i];
      final matches = <SourceTake>[
        for (final take in allTakes)
          if (take.id == name || take.name == name) take,
      ];
      if (matches.isEmpty) {
        fail(
          'gltf.nonexistent_take',
          'Requested take "$name" does not exist. Available takes: '
              '${available.isEmpty ? '<none>' : available.join(', ')}.',
          fieldPath: 'takeNames[$i]',
        );
      }
      if (matches.length > 1) {
        fail(
          'gltf.ambiguous_take',
          'Requested take "$name" matches ${matches.length} animations; use '
              'a unique take id.',
          fieldPath: 'takeNames[$i]',
        );
      }
      final take = matches.single;
      final index = allTakes.indexOf(take);
      if (!chosen.add(index)) {
        fail(
          'gltf.duplicate_take_selection',
          'Take "$name" was selected more than once.',
          fieldPath: 'takeNames[$i]',
        );
      }
      selected.add(take);
    }
    return selected;
  }

  Future<({Uint8List? bytes, String? name})> _attachCharacterBytes({
    required Map<String, Object?> metadata,
    required bool sourceWasGlb,
    required Uint8List? originalGlbBytes,
  }) async {
    final rawMeshes =
        optionalList(_document, 'meshes', r'$') ?? const <Object?>[];
    final rawSkins =
        optionalList(_document, 'skins', r'$') ?? const <Object?>[];
    final hasMesh = rawMeshes.isNotEmpty;
    final hasSkin = rawSkins.isNotEmpty;
    if (!hasMesh || !hasSkin) {
      metadata['characterGlbSource'] = 'none';
      metadata['characterGlbReason'] = !hasMesh ? 'no_mesh' : 'no_skin';
      return (bytes: null, name: null);
    }
    if (!options.includeCharacterBytes) {
      metadata['characterGlbSource'] = 'none';
      metadata['characterGlbReason'] = 'includeCharacterBytes_false';
      return (bytes: null, name: null);
    }
    final name = '${options.sourceId}.glb';
    if (sourceWasGlb && originalGlbBytes != null) {
      metadata['characterGlbSource'] = 'preserved_glb';
      return (bytes: Uint8List.fromList(originalGlbBytes), name: name);
    }
    final bundled = _bundleExternalGlb();
    metadata['characterGlbSource'] = 'bundled_external';
    final externalImages = <String>[];
    final rawImages =
        optionalList(_document, 'images', r'$') ?? const <Object?>[];
    for (var i = 0; i < rawImages.length; i++) {
      final image = requireMap(rawImages[i], 'images[$i]');
      final uri = optionalString(image, 'uri', 'images[$i]');
      if (uri != null && !uri.startsWith('data:')) {
        externalImages.add(uri);
      }
    }
    if (externalImages.isNotEmpty) {
      metadata['characterGlbExternalUris'] = List<String>.unmodifiable(
        externalImages,
      );
    }
    return (bytes: bundled, name: name);
  }

  Uint8List _bundleExternalGlb() {
    final rawViews =
        optionalList(_document, 'bufferViews', r'$') ?? const <Object?>[];
    final rawBuffers =
        optionalList(_document, 'buffers', r'$') ?? const <Object?>[];
    final builder = BytesBuilder(copy: false);
    final baseOffsets = List<int>.filled(rawBuffers.length, 0);
    for (var i = 0; i < rawBuffers.length; i++) {
      while (builder.length % 4 != 0) {
        builder.addByte(0);
      }
      baseOffsets[i] = builder.length;
      final declared = _bufferDeclaredLengths[i];
      final available = _buffers[i].length;
      final length = declared <= available ? declared : available;
      builder.add(Uint8List.sublistView(_buffers[i], 0, length));
    }
    final bin = builder.takeBytes();
    final newViews = <Map<String, Object?>>[];
    for (var i = 0; i < rawViews.length; i++) {
      final view = Map<String, Object?>.of(
        requireMap(rawViews[i], 'bufferViews[$i]'),
      );
      final buffer = requireInt(view['buffer'], 'bufferViews[$i].buffer');
      final offset = optionalInt(view, 'byteOffset', 'bufferViews[$i]', 0);
      view['buffer'] = 0;
      view['byteOffset'] = baseOffsets[buffer] + offset;
      newViews.add(view);
    }
    final json = Map<String, Object?>.of(_document);
    json['bufferViews'] = newViews;
    json['buffers'] = <Map<String, Object?>>[
      <String, Object?>{'byteLength': bin.length},
    ];
    return _encodeGlb(json, bin);
  }
}

final class _RawSkin {
  const _RawSkin({
    required this.name,
    required this.jointNodes,
    required this.inverseBindMatrices,
  });
  final String name;
  final List<int> jointNodes;
  final List<List<double>> inverseBindMatrices;
}

Uint8List _encodeGlb(Map<String, Object?> json, Uint8List bin) {
  final jsonBytes = utf8.encode(jsonEncode(json));
  List<int> pad(List<int> bytes, int fill) {
    final remainder = bytes.length % 4;
    if (remainder == 0) return bytes;
    return <int>[...bytes, for (var i = remainder; i < 4; i++) fill];
  }

  final jsonChunk = pad(jsonBytes, 0x20);
  final hasBin = bin.isNotEmpty;
  final binChunk = hasBin ? pad(bin, 0) : const <int>[];
  final total = 12 + 8 + jsonChunk.length + (hasBin ? 8 + binChunk.length : 0);
  final out = Uint8List(total);
  ByteData.sublistView(out, 0, 12)
    ..setUint32(0, 0x46546c67, Endian.little)
    ..setUint32(4, 2, Endian.little)
    ..setUint32(8, total, Endian.little);
  var offset = 12;
  ByteData.sublistView(out, offset, offset + 8)
    ..setUint32(0, jsonChunk.length, Endian.little)
    ..setUint32(4, 0x4e4f534a, Endian.little);
  offset += 8;
  out.setRange(offset, offset + jsonChunk.length, jsonChunk);
  offset += jsonChunk.length;
  if (hasBin) {
    ByteData.sublistView(out, offset, offset + 8)
      ..setUint32(0, binChunk.length, Endian.little)
      ..setUint32(4, 0x004e4942, Endian.little);
    offset += 8;
    out.setRange(offset, offset + binChunk.length, binChunk);
  }
  return out;
}
