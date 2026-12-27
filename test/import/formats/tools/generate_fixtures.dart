/// Deterministic generator for SL-011 GLB/glTF/BVH fixtures.
///
/// All fixture content is original synthetic data released under CC0-1.0. Run:
///   fvm dart run test/import/formats/tools/generate_fixtures.dart
/// Outputs binary/JSON/BVH fixtures plus `manifest.json` with SHA-256 hashes
/// under `test/import/formats/fixtures/`.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../../../tool/fixtures/sha256.dart';

const int _float = 5126;
const int _ushort = 5123;
const int _ubyte = 5121;
const int _arrayBuffer = 34962;
const int _elementArrayBuffer = 34963;

void main() {
  final root = File.fromUri(Platform.script).parent.parent;
  final outDir = Directory('${root.path}/fixtures')
    ..createSync(recursive: true);

  final equivalent = _buildEquivalentDocument();
  final glbBytes = _encodeGlb(equivalent.document, equivalent.bin);
  final externalJson = _withBufferUri(
    equivalent.document,
    'equivalent_external.bin',
  );
  final dataUriJson = _withBufferUri(
    equivalent.document,
    'data:application/octet-stream;base64,${base64Encode(equivalent.bin)}',
  );

  final fixtures = <Map<String, Object?>>[];
  void writeFixture(
    String id,
    String relativePath,
    List<int> bytes, {
    required String description,
    String format = '',
    Map<String, Object?> extra = const <String, Object?>{},
  }) {
    final file = File('${outDir.path}/$relativePath');
    file.writeAsBytesSync(bytes, flush: true);
    fixtures.add(<String, Object?>{
      'id': id,
      'path': 'fixtures/$relativePath',
      'sha256': sha256Hex(bytes),
      'bytes': bytes.length,
      'description': description,
      if (format.isNotEmpty) 'format': format,
      ...extra,
    });
  }

  writeFixture(
    'equivalent_glb',
    'equivalent_glb.glb',
    glbBytes,
    format: 'glb',
    description:
        'Skinned GLB with embedded BIN: 3-joint character (TRS + matrix node), '
        '2 skin joints in reversed palette order, mesh, Walk (shared sampler, '
        'byteStride, sparse rotation, STEP, non-skeletal CameraRig channel) and '
        'CubicTurn (CUBICSPLINE translation/rotation, independent time arrays).',
    extra: const <String, Object?>{
      'axes': '+X right, +Y up, -Z coordinate forward, facingOffsetRadians pi',
      'units': 'metre',
      'fps': 0,
      'takes': <String>['Walk', 'CubicTurn'],
      'durationsSeconds': <String, double>{'Walk': 0.5, 'CubicTurn': 1.0},
      'joints': <String>['Root', 'Hips', 'Spine'],
      'skinJointPalette': <String>['Spine', 'Hips'],
    },
  );
  writeFixture(
    'equivalent_external_gltf',
    'equivalent_external.gltf',
    utf8.encode(externalJson),
    format: 'gltf',
    description:
        'Same glTF document as equivalent_glb with buffers[0].uri '
        '"equivalent_external.bin" resolved through GltfImportOptions.',
    extra: const <String, Object?>{
      'bufferUri': 'equivalent_external.bin',
      'takes': <String>['Walk', 'CubicTurn'],
    },
  );
  writeFixture(
    'equivalent_external_bin',
    'equivalent_external.bin',
    equivalent.bin,
    format: 'bin',
    description: 'Binary buffer referenced by equivalent_external.gltf.',
  );
  writeFixture(
    'equivalent_data_uri_gltf',
    'equivalent_data_uri.gltf',
    utf8.encode(dataUriJson),
    format: 'gltf',
    description:
        'Same glTF document as equivalent_glb with buffers[0].uri as a '
        'base64 data URI.',
    extra: const <String, Object?>{
      'takes': <String>['Walk', 'CubicTurn'],
    },
  );

  // Failure fixtures derived from the equivalent document.
  final malformed = _deepCopyMap(equivalent.document);
  final buffer =
      (malformed['buffers'] as List<Object?>).first as Map<String, Object?>;
  buffer['byteLength'] = (buffer['byteLength'] as int) + 64;
  writeFixture(
    'malformed_buffer',
    'malformed_buffer.glb',
    _encodeGlb(malformed, equivalent.bin),
    format: 'glb',
    description: 'GLB buffer byteLength exceeds embedded BIN chunk length.',
  );

  final extension = _deepCopyMap(equivalent.document);
  extension['extensionsUsed'] = <String>[
    'KHR_animation_pointer',
    'EXT_test_required',
  ];
  extension['extensionsRequired'] = <String>[
    'KHR_animation_pointer',
    'EXT_test_required',
  ];
  writeFixture(
    'unknown_required_extension',
    'unknown_required_extension.glb',
    _encodeGlb(extension, equivalent.bin),
    format: 'glb',
    description: 'GLB requiring unsupported extensions.',
  );

  final broken = _deepCopyMap(equivalent.document);
  final nodes = broken['nodes'] as List<Object?>;
  (nodes[2] as Map<String, Object?>)['children'] = <int>[2];
  writeFixture(
    'broken_hierarchy',
    'broken_hierarchy.glb',
    _encodeGlb(broken, equivalent.bin),
    format: 'glb',
    description: 'Node 2 lists itself as a child (self-cycle).',
  );

  // Walk channels: channel 0 Hips translation output accessor index.
  final walkSamplers =
      ((equivalent.document['animations'] as List<Object?>).first
              as Map<String, Object?>)['samplers']
          as List<Object?>;
  final walkSampler0 = walkSamplers[0] as Map<String, Object?>;
  final walkOutputAccessorIndex = walkSampler0['output'] as int;
  final walkInputAccessorIndex = walkSampler0['input'] as int;

  final shortFrames = _deepCopyMap(equivalent.document);
  final shortAccessors = shortFrames['accessors'] as List<Object?>;
  (shortAccessors[walkOutputAccessorIndex] as Map<String, Object?>)['count'] =
      2;
  writeFixture(
    'short_frames',
    'short_frames.glb',
    _encodeGlb(shortFrames, equivalent.bin),
    format: 'glb',
    description:
        'Walk Hips translation output has 2 frames for 3 input keys '
        '(gltf.short_frame).',
  );

  final mixedCounts = _deepCopyMap(equivalent.document);
  final mixedAccessors = mixedCounts['accessors'] as List<Object?>;
  (mixedAccessors[walkInputAccessorIndex] as Map<String, Object?>)['count'] = 2;
  writeFixture(
    'mixed_sample_counts',
    'mixed_sample_counts.glb',
    _encodeGlb(mixedCounts, equivalent.bin),
    format: 'glb',
    description:
        'Walk Hips translation input has 2 times but output retains 3 frames '
        '(gltf.mixed_sample_counts).',
  );

  final badInterpolation = _deepCopyMap(equivalent.document);
  final badSamplers =
      ((badInterpolation['animations'] as List<Object?>).first
              as Map<String, Object?>)['samplers']
          as List<Object?>;
  (badSamplers[0] as Map<String, Object?>)['interpolation'] = 'BEZIER';
  writeFixture(
    'unsupported_interpolation',
    'unsupported_interpolation.glb',
    _encodeGlb(badInterpolation, equivalent.bin),
    format: 'glb',
    description: 'Walk sampler uses unsupported interpolation BEZIER.',
  );

  // BVH fixtures.
  writeFixture(
    'bvh_known',
    'bvh_known.bvh',
    utf8.encode(_bvhKnown()),
    format: 'bvh',
    description:
        '3-frame BVH chain Hips -> Spine -> End Site with known world '
        'coordinates; frame 0 is a zero-rotation reference/T-pose.',
    extra: const <String, Object?>{
      'units': 'declared by importer basis (metre fixture basis)',
      'fps': 2.0,
      'frames': 3,
      'durationSeconds': 1.0,
      'joints': <String>['Hips', 'Spine', 'End Site'],
      'knownWorldEndSite': <Object?>[
        <double>[0, 1.5, 0],
        <double>[0, 0, 0.5],
        <double>[0, 3.5, 0],
      ],
    },
  );

  final zxy = _bvhOrdered('ZXY');
  final xyz = _bvhOrdered('XYZ');
  writeFixture(
    'bvh_order_zxy',
    'bvh_order_zxy.bvh',
    utf8.encode(zxy.text),
    format: 'bvh',
    description:
        '4-frame BVH with Zrotation Xrotation Yrotation channel order; same '
        'local rotations as bvh_order_xyz.',
    extra: const <String, Object?>{
      'fps': 4.0,
      'frames': 4,
      'durationSeconds': 0.75,
      'rotationOrder': 'ZXY',
      'joints': <String>['Hips', 'Spine', 'End Site'],
    },
  );
  writeFixture(
    'bvh_order_xyz',
    'bvh_order_xyz.bvh',
    utf8.encode(xyz.text),
    format: 'bvh',
    description:
        '4-frame BVH with Xrotation Yrotation Zrotation channel order; '
        'equivalent motion to bvh_order_zxy.',
    extra: <String, Object?>{
      'fps': 4.0,
      'frames': 4,
      'durationSeconds': 0.75,
      'rotationOrder': 'XYZ',
      'joints': <String>['Hips', 'Spine', 'End Site'],
      'perFrameQuaternionsReference': zxy.quaternions,
    },
  );

  writeFixture(
    'bvh_malformed_hierarchy',
    'bvh_malformed_hierarchy.bvh',
    utf8.encode('''HIERARCHY
ROOT Hips
{
  OFFSET 0 0 0
  BOGUS
}
MOTION
Frames: 0
Frame Time: 0.1
'''),
    format: 'bvh',
    description: 'Unknown token BOGUS inside the joint body.',
  );
  writeFixture(
    'bvh_unsupported_channel',
    'bvh_unsupported_channel.bvh',
    utf8.encode('''HIERARCHY
ROOT Hips
{
  OFFSET 0 0 0
  CHANNELS 3 Zrotation Xrotation Wrotation
}
MOTION
Frames: 0
Frame Time: 0.1
'''),
    format: 'bvh',
    description: 'Joint declares unsupported Wrotation channel.',
  );
  writeFixture(
    'bvh_short_frame',
    'bvh_short_frame.bvh',
    utf8.encode('''HIERARCHY
ROOT Hips
{
  OFFSET 0 0 0
  CHANNELS 6 Xposition Yposition Zposition Zrotation Xrotation Yrotation
}
MOTION
Frames: 2
Frame Time: 0.5
0 0 0 0 0 0
1 0 0 0 0
'''),
    format: 'bvh',
    description: 'Second motion frame has 5 values for 6 channels.',
  );
  writeFixture(
    'bvh_frame_count_mismatch',
    'bvh_frame_count_mismatch.bvh',
    utf8.encode('''HIERARCHY
ROOT Hips
{
  OFFSET 0 0 0
  CHANNELS 3 Xposition Yposition Zposition
}
MOTION
Frames: 3
Frame Time: 0.1
0 0 0
'''),
    format: 'bvh',
    description: 'Frames declares 3 but only one frame line exists.',
  );
  writeFixture(
    'bvh_missing_motion',
    'bvh_missing_motion.bvh',
    utf8.encode('''HIERARCHY
ROOT Hips
{
  OFFSET 0 0 0
  CHANNELS 3 Xposition Yposition Zposition
}
'''),
    format: 'bvh',
    description: 'No MOTION section.',
  );
  writeFixture(
    'bvh_invalid_frame_time',
    'bvh_invalid_frame_time.bvh',
    utf8.encode('''HIERARCHY
ROOT Hips
{
  OFFSET 0 0 0
  CHANNELS 3 Xposition Yposition Zposition
}
MOTION
Frames: 1
Frame Time: 0
0 0 0
'''),
    format: 'bvh',
    description: 'Frame Time is zero.',
  );

  final manifest = <String, Object?>{
    'generator': 'test/import/formats/tools/generate_fixtures.dart',
    'rights':
        'CC0-1.0 original synthetic fixtures authored for this repository',
    'fixtures': fixtures,
    'failureCases': <Map<String, Object?>>[
      <String, Object?>{
        'id': 'gltf_malformed_buffer',
        'fixture': 'malformed_buffer.glb',
        'expectedCode': 'gltf.malformed_buffer',
      },
      <String, Object?>{
        'id': 'gltf_unknown_required_extension',
        'fixture': 'unknown_required_extension.glb',
        'expectedCode': 'gltf.unsupported_extension',
        'expectedNames': <String>['KHR_animation_pointer', 'EXT_test_required'],
      },
      <String, Object?>{
        'id': 'gltf_broken_hierarchy',
        'fixture': 'broken_hierarchy.glb',
        'expectedCode': 'gltf.broken_hierarchy',
      },
      <String, Object?>{
        'id': 'gltf_short_frames',
        'fixture': 'short_frames.glb',
        'expectedCode': 'gltf.short_frame',
      },
      <String, Object?>{
        'id': 'gltf_mixed_sample_counts',
        'fixture': 'mixed_sample_counts.glb',
        'expectedCode': 'gltf.mixed_sample_counts',
      },
      <String, Object?>{
        'id': 'gltf_unsupported_interpolation',
        'fixture': 'unsupported_interpolation.glb',
        'expectedCode': 'gltf.unsupported_interpolation',
      },
      <String, Object?>{
        'id': 'gltf_nonexistent_take',
        'fixture': 'equivalent_glb.glb',
        'options': <String, Object?>{
          'takeNames': <String>['MissingTake'],
        },
        'expectedCode': 'gltf.nonexistent_take',
      },
      <String, Object?>{
        'id': 'gltf_external_buffer_unavailable',
        'fixture': 'equivalent_external.gltf',
        'options': <String, Object?>{'resolveExternal': null},
        'expectedCode': 'gltf.external_buffer_unavailable',
      },
      <String, Object?>{
        'id': 'bvh_missing_basis',
        'fixture': 'bvh_known.bvh',
        'options': <String, Object?>{'basis': null},
        'expectedCode': 'bvh.missing_basis',
      },
      <String, Object?>{
        'id': 'bvh_malformed_hierarchy',
        'fixture': 'bvh_malformed_hierarchy.bvh',
        'expectedCode': 'bvh.malformed_hierarchy',
      },
      <String, Object?>{
        'id': 'bvh_unsupported_channel',
        'fixture': 'bvh_unsupported_channel.bvh',
        'expectedCode': 'bvh.unsupported_channel',
      },
      <String, Object?>{
        'id': 'bvh_short_frame',
        'fixture': 'bvh_short_frame.bvh',
        'expectedCode': 'bvh.short_frame',
      },
      <String, Object?>{
        'id': 'bvh_frame_count_mismatch',
        'fixture': 'bvh_frame_count_mismatch.bvh',
        'expectedCode': 'bvh.invalid_frame_count',
      },
      <String, Object?>{
        'id': 'bvh_missing_motion',
        'fixture': 'bvh_missing_motion.bvh',
        'expectedCode': 'bvh.missing_motion',
      },
      <String, Object?>{
        'id': 'bvh_invalid_frame_time',
        'fixture': 'bvh_invalid_frame_time.bvh',
        'expectedCode': 'bvh.invalid_frame_time',
      },
      <String, Object?>{
        'id': 'bvh_nonexistent_take',
        'fixture': 'bvh_known.bvh',
        'options': <String, Object?>{
          'takeNames': <String>['MissingTake'],
        },
        'expectedCode': 'bvh.nonexistent_take',
      },
    ],
  };
  final manifestFile = File('${root.path}/manifest.json');
  manifestFile.writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(manifest)}\n',
    flush: true,
  );
  stdout.writeln(
    'Wrote ${fixtures.length} fixtures to ${outDir.path} and '
    '${manifestFile.path}',
  );
}

Map<String, Object?> _deepCopyMap(Map<String, Object?> value) {
  return jsonDecode(jsonEncode(value)) as Map<String, Object?>;
}

String _withBufferUri(Map<String, Object?> document, String uri) {
  final copy = _deepCopyMap(document);
  final buffers = copy['buffers'] as List<Object?>;
  (buffers.first as Map<String, Object?>)['uri'] = uri;
  return jsonEncode(copy);
}

final class _EquivalentDocument {
  const _EquivalentDocument({required this.document, required this.bin});
  final Map<String, Object?> document;
  final Uint8List bin;
}

final class _BinBuilder {
  final BytesBuilder _builder = BytesBuilder(copy: false);
  final List<Map<String, Object?>> bufferViews = <Map<String, Object?>>[];
  final List<Map<String, Object?>> accessors = <Map<String, Object?>>[];

  int get length => _builder.length;

  void _align(int alignment) {
    while (_builder.length % alignment != 0) {
      _builder.addByte(0);
    }
  }

  int addView(
    List<int> bytes, {
    int alignment = 4,
    int? byteStride,
    int? target,
  }) {
    _align(alignment);
    final offset = _builder.length;
    _builder.add(bytes);
    final view = <String, Object?>{
      'buffer': 0,
      'byteOffset': offset,
      'byteLength': bytes.length,
      'target': ?target,
      'byteStride': ?byteStride,
    };
    bufferViews.add(view);
    return bufferViews.length - 1;
  }

  int addAccessor(Map<String, Object?> fields) {
    accessors.add(fields);
    return accessors.length - 1;
  }

  int addFloats(
    List<double> values, {
    required String type,
    required int count,
    int alignment = 4,
    int? byteStride,
    int? accessorByteOffset,
    int? target,
    List<double>? min,
    List<double>? max,
    Map<String, Object?>? sparse,
  }) {
    final raw = Float32List.fromList(values).buffer.asUint8List();
    final prefix = accessorByteOffset ?? 0;
    List<int> payload = raw;
    if (prefix > 0 || byteStride != null) {
      final elementSize = raw.length ~/ count;
      final stride = byteStride ?? elementSize;
      final padded = BytesBuilder(copy: false);
      if (prefix > 0) padded.add(List<int>.filled(prefix, 0));
      for (var i = 0; i < count; i++) {
        padded.add(
          Uint8List.sublistView(raw, i * elementSize, (i + 1) * elementSize),
        );
        final pad = stride - elementSize;
        if (pad > 0) padded.add(List<int>.filled(pad, 0));
      }
      payload = padded.takeBytes();
    }
    final view = addView(
      payload,
      alignment: alignment,
      byteStride: byteStride,
      target: target,
    );
    return addAccessor(<String, Object?>{
      'bufferView': view,
      'byteOffset': accessorByteOffset ?? 0,
      'componentType': _float,
      'count': count,
      'type': type,
      'min': ?min,
      'max': ?max,
      'sparse': ?sparse,
    });
  }

  int addUshorts(List<int> values, {int count = 0, int? target}) {
    final raw = Uint16List.fromList(values).buffer.asUint8List();
    final view = addView(raw, alignment: 2, target: target);
    return addAccessor(<String, Object?>{
      'bufferView': view,
      'componentType': _ushort,
      'count': count == 0 ? values.length : count,
      'type': 'SCALAR',
    });
  }

  Uint8List takeBytes() => _builder.takeBytes();
}

_EquivalentDocument _buildEquivalentDocument() {
  final b = _BinBuilder();

  // Mesh geometry (minimal triangle).
  final positionAccessor = b.addFloats(
    <double>[-0.5, 0, 0, 0.5, 0, 0, 0, 1, 0],
    type: 'VEC3',
    count: 3,
    target: _arrayBuffer,
    min: <double>[-0.5, 0, 0],
    max: <double>[0.5, 1, 0],
  );
  final indexAccessor = b.addUshorts(<int>[
    0,
    1,
    2,
  ], target: _elementArrayBuffer);

  // Walk shared times [0, 0.25, 0.5].
  final walkTimes = b.addFloats(
    <double>[0, 0.25, 0.5],
    type: 'SCALAR',
    count: 3,
  );
  // Walk translation with byteStride 16 and accessor byteOffset 4.
  final walkTranslation = b.addFloats(
    <double>[0, 1, 0, 0.1, 1.05, 0.2, 0.2, 1.0, -0.1],
    type: 'VEC3',
    count: 3,
    byteStride: 16,
    accessorByteOffset: 4,
  );
  // Hips rotation sparse override: base identity, key 1 replaced by +90° Z.
  final rotationBase = b.addFloats(
    <double>[0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1],
    type: 'VEC4',
    count: 3,
  );
  final sparseIndicesView = b.addView(<int>[1], alignment: 1);
  final sin45 = math.sin(math.pi / 4);
  final cos45 = math.cos(math.pi / 4);
  b.addFloats(<double>[0, 0, sin45, cos45], type: 'VEC4', count: 1);
  // The sparse values accessor bytes live in its own view; locate it.
  final sparseValuesAccessor = b.accessors.length - 1;
  final sparseValuesBufferView =
      b.accessors[sparseValuesAccessor]['bufferView'] as int;
  final hipsRotationSparse = b.addAccessor(<String, Object?>{
    'bufferView': b.accessors[rotationBase]['bufferView'],
    'componentType': _float,
    'count': 3,
    'type': 'VEC4',
    'sparse': <String, Object?>{
      'count': 1,
      'indices': <String, Object?>{
        'bufferView': sparseIndicesView,
        'componentType': _ubyte,
      },
      'values': <String, Object?>{'bufferView': sparseValuesBufferView},
    },
  });

  final stepTimes = b.addFloats(<double>[0, 0.5], type: 'SCALAR', count: 2);
  final spineRotationStep = b.addFloats(
    <double>[0, 0, 0, 1, sin45, 0, 0, cos45],
    type: 'VEC4',
    count: 2,
  );
  final hipsScaleStep = b.addFloats(
    <double>[1, 1, 1, 1.5, 1, 1],
    type: 'VEC3',
    count: 2,
  );
  final cameraTranslation = b.addFloats(
    <double>[0, 0, 0, 5, 0, 0],
    type: 'VEC3',
    count: 2,
  );

  // CubicTurn inputs and outputs.
  final cubicHipsTimes = b.addFloats(
    <double>[0, 0.5, 1.0],
    type: 'SCALAR',
    count: 3,
  );
  final cubicHipsTranslation = b.addFloats(
    <double>[
      0,
      0,
      0,
      0,
      1,
      0,
      0.2,
      0,
      0,
      0.1,
      0.3,
      0,
      0.5,
      1.25,
      0.4,
      -0.1,
      0.2,
      0.3,
      0.2,
      0,
      0,
      1,
      1,
      0,
      0,
      0,
      0,
    ],
    type: 'VEC3',
    count: 9,
  );
  final cubicSpineTimes = b.addFloats(
    <double>[0, 0.25, 0.75, 1.0],
    type: 'SCALAR',
    count: 4,
  );
  final sin22_5 = math.sin(math.pi / 8);
  final cos22_5 = math.cos(math.pi / 8);
  final sin30 = math.sin(math.pi / 6);
  final cos30 = math.cos(math.pi / 6);
  final cubicSpineRotation = b.addFloats(
    <double>[
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      1,
      0,
      0,
      0.1,
      0,
      0,
      0,
      0.2,
      0,
      0,
      0,
      sin22_5,
      cos22_5,
      0,
      0.1,
      0,
      0,
      0.2,
      0,
      0,
      0,
      0,
      sin30,
      0,
      cos30,
      0,
      0,
      0.05,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      sin45,
      cos45,
      0,
      0,
      0,
      0,
    ],
    type: 'VEC4',
    count: 12,
  );

  // Skin inverse bind matrices for palette [Spine, Hips].
  final ibm = b.addFloats(
    <double>[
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
      -1,
      0,
      1,
    ],
    type: 'MAT4',
    count: 2,
  );

  final bin = b.takeBytes();
  final cos20 = math.cos(math.pi / 9);
  final sin20 = math.sin(math.pi / 9);
  final sin15 = math.sin(math.pi / 12);
  final cos15 = math.cos(math.pi / 12);

  final nodeCount = 5;
  final document = <String, Object?>{
    'asset': <String, Object?>{
      'version': '2.0',
      'generator': 'scene_locomotion SL-011 synthetic fixture',
    },
    'scene': 0,
    'scenes': <Object?>[
      <String, Object?>{
        'nodes': <int>[0, 3, 4],
      },
    ],
    'nodes': <Object?>[
      <String, Object?>{
        'name': 'Root',
        'children': <int>[1],
        'translation': <double>[0, 0, 0],
        'rotation': <double>[0, 0, 0, 1],
        'scale': <double>[1, 1, 1],
      },
      <String, Object?>{
        'name': 'Hips',
        'children': <int>[2],
        'translation': <double>[0, 1, 0],
        // Negative-sign equivalent quaternion (+15° about Y with sign flipped).
        'rotation': <double>[0, -sin15, 0, -cos15],
      },
      <String, Object?>{
        'name': 'Spine',
        'matrix': <double>[
          cos20,
          sin20,
          0,
          0,
          -sin20,
          cos20,
          0,
          0,
          0,
          0,
          1,
          0,
          0,
          0.5,
          0,
          1,
        ],
      },
      <String, Object?>{'name': 'Body', 'mesh': 0, 'skin': 0},
      <String, Object?>{
        'name': 'CameraRig',
        'translation': <double>[0, 0, 3],
      },
    ],
    'skins': <Object?>[
      <String, Object?>{
        'name': 'CharacterSkin',
        'joints': <int>[2, 1],
        'inverseBindMatrices': ibm,
        'skeleton': 0,
      },
    ],
    'meshes': <Object?>[
      <String, Object?>{
        'name': 'BodyMesh',
        'primitives': <Object?>[
          <String, Object?>{
            'attributes': <String, Object?>{'POSITION': positionAccessor},
            'indices': indexAccessor,
          },
        ],
      },
    ],
    'animations': <Object?>[
      <String, Object?>{
        'name': 'Walk',
        'samplers': <Object?>[
          <String, Object?>{
            'input': walkTimes,
            'output': walkTranslation,
            'interpolation': 'LINEAR',
          },
          <String, Object?>{
            'input': walkTimes,
            'output': hipsRotationSparse,
            'interpolation': 'LINEAR',
          },
          <String, Object?>{
            'input': stepTimes,
            'output': spineRotationStep,
            'interpolation': 'STEP',
          },
          <String, Object?>{
            'input': stepTimes,
            'output': hipsScaleStep,
            'interpolation': 'STEP',
          },
          <String, Object?>{
            'input': stepTimes,
            'output': cameraTranslation,
            'interpolation': 'LINEAR',
          },
        ],
        'channels': <Object?>[
          <String, Object?>{
            'sampler': 0,
            'target': <String, Object?>{'node': 1, 'path': 'translation'},
          },
          <String, Object?>{
            'sampler': 0,
            'target': <String, Object?>{'node': 2, 'path': 'translation'},
          },
          <String, Object?>{
            'sampler': 1,
            'target': <String, Object?>{'node': 1, 'path': 'rotation'},
          },
          <String, Object?>{
            'sampler': 2,
            'target': <String, Object?>{'node': 2, 'path': 'rotation'},
          },
          <String, Object?>{
            'sampler': 3,
            'target': <String, Object?>{'node': 1, 'path': 'scale'},
          },
          <String, Object?>{
            'sampler': 4,
            'target': <String, Object?>{'node': 4, 'path': 'translation'},
          },
        ],
      },
      <String, Object?>{
        'name': 'CubicTurn',
        'samplers': <Object?>[
          <String, Object?>{
            'input': cubicHipsTimes,
            'output': cubicHipsTranslation,
            'interpolation': 'CUBICSPLINE',
          },
          <String, Object?>{
            'input': cubicSpineTimes,
            'output': cubicSpineRotation,
            'interpolation': 'CUBICSPLINE',
          },
        ],
        'channels': <Object?>[
          <String, Object?>{
            'sampler': 0,
            'target': <String, Object?>{'node': 1, 'path': 'translation'},
          },
          <String, Object?>{
            'sampler': 1,
            'target': <String, Object?>{'node': 2, 'path': 'rotation'},
          },
        ],
      },
    ],
    'accessors': b.accessors,
    'bufferViews': b.bufferViews,
    'buffers': <Object?>[
      <String, Object?>{'byteLength': bin.length},
    ],
  };
  assert(nodeCount == (document['nodes'] as List<Object?>).length);
  return _EquivalentDocument(document: document, bin: bin);
}

String _bvhKnown() {
  final halfPi = math.pi / 2;
  String fmt(double value) => value.toStringAsFixed(15);
  String makeFrame(
    List<double> pos,
    List<double> hipsRot,
    List<double> spineRot,
  ) {
    return <double>[...pos, ...hipsRot, ...spineRot].map(fmt).join(' ');
  }

  return '''HIERARCHY
ROOT Hips
{
  OFFSET 0 0 0
  CHANNELS 6 Xposition Yposition Zposition Zrotation Xrotation Yrotation
  JOINT Spine
  {
    OFFSET 0 1 0
    CHANNELS 3 Zrotation Xrotation Yrotation
    End Site
    {
      OFFSET 0 0.5 0
    }
  }
}
MOTION
Frames: 3
Frame Time: 0.5
${makeFrame(<double>[0, 0, 0], <double>[0, 0, 0], <double>[0, 0, 0])}
${makeFrame(<double>[1, 0, 0], <double>[halfPi, 0, 0], <double>[0, halfPi, 0])}
${makeFrame(<double>[0, 2, 0], <double>[0, 0, halfPi], <double>[0, 0, 0])}
''';
}

final class _BvhOrderedResult {
  const _BvhOrderedResult({required this.text, required this.quaternions});
  final String text;
  final List<List<double>> quaternions;
}

_BvhOrderedResult _bvhOrdered(String rotationOrder) {
  // Per-frame target local rotations are authored in ZXY order:
  // q = qZ * qX * qY. For the XYZ file the equivalent intrinsic X/Y/Z angles
  // are solved from the same rotation matrix (R = Rx * Ry * Rz).
  final zxyAngles = <List<double>>[
    <double>[0.35, -0.2, 0.15],
    <double>[-0.4, 0.5, -0.25],
    <double>[0.6, 0.1, 0.45],
    <double>[-0.15, -0.55, 0.3],
  ];
  final spineZxy = <List<double>>[
    <double>[0.15, 0.25, -0.1],
    <double>[-0.2, 0.35, 0.2],
    <double>[0.3, -0.15, 0.25],
    <double>[-0.1, 0.4, -0.3],
  ];
  final rootTranslations = <List<double>>[
    <double>[0, 0, 0],
    <double>[0.5, 0, 0.25],
    <double>[1, 0, 0.5],
    <double>[0.25, 0, 0.75],
  ];
  final quaternions = <List<double>>[];
  final lines = <String>[];
  String fmt(double value) => value.toString();
  final orderChars = rotationOrder.split('');
  for (var frame = 0; frame < 4; frame++) {
    final hipsTarget = _qFromEulerZxy(zxyAngles[frame]);
    final spineTarget = _qFromEulerZxy(spineZxy[frame]);
    quaternions.add(hipsTarget);
    List<double> hipsEuler;
    List<double> spineEuler;
    if (rotationOrder == 'ZXY') {
      hipsEuler = <double>[
        zxyAngles[frame][0],
        zxyAngles[frame][1],
        zxyAngles[frame][2],
      ];
      spineEuler = <double>[
        spineZxy[frame][0],
        spineZxy[frame][1],
        spineZxy[frame][2],
      ];
    } else {
      hipsEuler = _eulerXyzFromQuat(hipsTarget);
      spineEuler = _eulerXyzFromQuat(spineTarget);
      final check = _qFromEuler(
        'XYZ',
        hipsEuler[0],
        hipsEuler[1],
        hipsEuler[2],
      );
      assert(_quatDot(check, hipsTarget) > 1 - 1e-9);
    }
    final values = <double>[
      ...rootTranslations[frame],
      ...hipsEuler,
      ...spineEuler,
    ];
    lines.add(values.map(fmt).join(' '));
  }
  assert(orderChars.length == 3);
  final rotationHeader = rotationOrder
      .split('')
      .map((axis) => '${axis}rotation')
      .join(' ');
  return _BvhOrderedResult(
    text:
        '''HIERARCHY
ROOT Hips
{
  OFFSET 0 0 0
  CHANNELS 6 Xposition Yposition Zposition $rotationHeader
  JOINT Spine
  {
    OFFSET 0 1 0
    CHANNELS 3 $rotationHeader
    End Site
    {
      OFFSET 0 0.5 0
    }
  }
}
MOTION
Frames: 4
Frame Time: 0.25
${lines.join('\n')}
''',
    quaternions: quaternions,
  );
}

List<double> _axisQuat(String axis, double radians) {
  final half = radians * 0.5;
  final s = math.sin(half);
  final c = math.cos(half);
  return switch (axis) {
    'X' => <double>[s, 0, 0, c],
    'Y' => <double>[0, s, 0, c],
    _ => <double>[0, 0, s, c],
  };
}

List<double> _qMul(List<double> a, List<double> b) {
  final ax = a[0], ay = a[1], az = a[2], aw = a[3];
  final bx = b[0], by = b[1], bz = b[2], bw = b[3];
  return <double>[
    aw * bx + ax * bw + ay * bz - az * by,
    aw * by - ax * bz + ay * bw + az * bx,
    aw * bz + ax * by - ay * bx + az * bw,
    aw * bw - ax * bx - ay * by - az * bz,
  ];
}

List<double> _qFromEuler(String order, double x, double y, double z) {
  final angles = <String, double>{'X': x, 'Y': y, 'Z': z};
  var q = <double>[0, 0, 0, 1];
  for (final axis in order.split('')) {
    q = _qMul(q, _axisQuat(axis, angles[axis]!));
  }
  return q;
}

List<double> _qFromEulerZxy(List<double> angles) =>
    _qFromEuler('ZXY', angles[1], angles[2], angles[0]);

double _quatDot(List<double> a, List<double> b) =>
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];

List<List<double>> _quatToMatrix(List<double> q) {
  final x = q[0], y = q[1], z = q[2], w = q[3];
  return <List<double>>[
    <double>[1 - 2 * (y * y + z * z), 2 * (x * y - w * z), 2 * (x * z + w * y)],
    <double>[2 * (x * y + w * z), 1 - 2 * (x * x + z * z), 2 * (y * z - w * x)],
    <double>[2 * (x * z - w * y), 2 * (y * z + w * x), 1 - 2 * (x * x + y * y)],
  ];
}

List<double> _eulerXyzFromQuat(List<double> q) {
  final m = _quatToMatrix(q);
  // R = Rx(a) * Ry(b) * Rz(c) with rows m[row][col].
  final sb = m[0][2].clamp(-1.0, 1.0).toDouble();
  final b = math.asin(sb);
  final cb = math.cos(b);
  if (cb.abs() > 1e-9) {
    final a = math.atan2(-m[1][2], m[2][2]);
    final c = math.atan2(-m[0][1], m[0][0]);
    return <double>[a, b, c];
  }
  return <double>[math.atan2(m[2][1], m[1][1]), b, 0];
}

Uint8List _encodeGlb(Map<String, Object?> json, List<int> binary) {
  final jsonBytes = utf8.encode(jsonEncode(json));
  List<int> pad(List<int> bytes, int fill) {
    final remainder = bytes.length % 4;
    if (remainder == 0) return bytes;
    return <int>[...bytes, for (var i = remainder; i < 4; i++) fill];
  }

  final jsonChunk = pad(jsonBytes, 0x20);
  final binChunk = pad(binary, 0);
  final total = 12 + 8 + jsonChunk.length + 8 + binChunk.length;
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
  ByteData.sublistView(out, offset, offset + 8)
    ..setUint32(0, binChunk.length, Endian.little)
    ..setUint32(4, 0x004e4942, Endian.little);
  offset += 8;
  out.setRange(offset, offset + binChunk.length, binChunk);
  return out;
}
