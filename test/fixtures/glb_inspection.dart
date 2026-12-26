import 'dart:convert';
import 'dart:typed_data';

/// Minimal independent GLB container reader for fixture assertions.
final class GlbContents {
  GlbContents(this.json, this.binary);
  final Map<String, Object?> json;
  final Uint8List binary;
}

GlbContents readGlb(Uint8List bytes) {
  final view = ByteData.sublistView(bytes);
  if (bytes.length < 12) {
    throw FormatException('GLB shorter than header: ${bytes.length}');
  }
  final magic = view.getUint32(0, Endian.little);
  if (magic != 0x46546c67) {
    throw FormatException('Bad GLB magic 0x${magic.toRadixString(16)}');
  }
  final version = view.getUint32(4, Endian.little);
  if (version != 2) throw FormatException('Unsupported GLB version $version');
  final declaredLength = view.getUint32(8, Endian.little);
  if (declaredLength > bytes.length) {
    throw FormatException(
      'GLB declared length $declaredLength exceeds ${bytes.length} bytes',
    );
  }
  var offset = 12;
  Map<String, Object?>? json;
  Uint8List? binary;
  while (offset + 8 <= declaredLength) {
    final chunkLength = view.getUint32(offset, Endian.little);
    final chunkType = view.getUint32(offset + 4, Endian.little);
    offset += 8;
    if (offset + chunkLength > declaredLength) {
      throw FormatException('GLB chunk overruns declared length');
    }
    final chunk = bytes.sublist(offset, offset + chunkLength);
    if (chunkType == 0x4e4f534a) {
      json = (jsonDecode(utf8.decode(chunk)) as Map).cast<String, Object?>();
    } else if (chunkType == 0x004e4942) {
      binary = Uint8List.fromList(chunk);
    }
    offset += chunkLength;
  }
  if (json == null) throw FormatException('GLB missing JSON chunk');
  return GlbContents(json, binary ?? Uint8List(0));
}

List<Map<String, Object?>> glbMaps(Object? value) => [
  for (final entry in (value as List? ?? const []))
    (entry as Map).cast<String, Object?>(),
];

Map<String, Object?> glbMap(Object? value) =>
    (value as Map).cast<String, Object?>();

List<double> readFloatAccessor(GlbContents glb, int accessorIndex) {
  final accessor = glbMaps(glb.json['accessors'])[accessorIndex];
  final view = glbMaps(glb.json['bufferViews'])[accessor['bufferView'] as int];
  final componentType = accessor['componentType'] as int;
  if (componentType != 5126) {
    throw StateError('Expected FLOAT accessor, got $componentType');
  }
  final count = accessor['count'] as int;
  final components = switch (accessor['type']) {
    'SCALAR' => 1,
    'VEC2' => 2,
    'VEC3' => 3,
    'VEC4' => 4,
    'MAT4' => 16,
    final type => throw StateError('Unsupported accessor type $type'),
  };
  final offset =
      (view['byteOffset'] as int? ?? 0) + (accessor['byteOffset'] as int? ?? 0);
  final byteData = ByteData.sublistView(glb.binary);
  return [
    for (var i = 0; i < count * components; i++)
      byteData.getFloat32(offset + i * 4, Endian.little),
  ];
}

List<int> readUint8Accessor(GlbContents glb, int accessorIndex) {
  final accessor = glbMaps(glb.json['accessors'])[accessorIndex];
  final view = glbMaps(glb.json['bufferViews'])[accessor['bufferView'] as int];
  if (accessor['componentType'] != 5121) {
    throw StateError('Expected UNSIGNED_BYTE accessor');
  }
  final components = switch (accessor['type']) {
    'SCALAR' => 1,
    'VEC4' => 4,
    final type => throw StateError('Unsupported type $type'),
  };
  final count = accessor['count'] as int;
  final offset =
      (view['byteOffset'] as int? ?? 0) + (accessor['byteOffset'] as int? ?? 0);
  return [for (var i = 0; i < count * components; i++) glb.binary[offset + i]];
}

List<int> readUint16Accessor(GlbContents glb, int accessorIndex) {
  final accessor = glbMaps(glb.json['accessors'])[accessorIndex];
  final view = glbMaps(glb.json['bufferViews'])[accessor['bufferView'] as int];
  if (accessor['componentType'] != 5123) {
    throw StateError('Expected UNSIGNED_SHORT accessor');
  }
  if (accessor['type'] != 'SCALAR') throw StateError('Expected SCALAR');
  final count = accessor['count'] as int;
  final offset =
      (view['byteOffset'] as int? ?? 0) + (accessor['byteOffset'] as int? ?? 0);
  final data = ByteData.sublistView(glb.binary);
  return [
    for (var i = 0; i < count; i++)
      data.getUint16(offset + i * 2, Endian.little),
  ];
}
