/// Shared helpers for SL-010 FBX bridge tests.
///
/// Independent reference math used by assertions (basis conversion, forward
/// kinematics, GLB inspection) lives here in the test layer and never replaces
/// production code. Reference Blender evaluation runs
/// `tool/blender/reference_evaluate.py` in a separate Blender process.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_hash.dart';

final String repositoryRoot = Directory.current.absolute.path;
final String fixturesDirectory = '$repositoryRoot/test/import/fbx/fixtures';
final String referenceScriptPath =
    '$repositoryRoot/tool/blender/reference_evaluate.py';
final String artifactsDirectory =
    '$repositoryRoot/docs/verification/artifacts/SL-010';

// The cross-version suite needs two real, specific Blender distributions.
// BLENDER_BIN also selects the primary binary for single-version CLI tests.
final String blender42Path =
    Platform.environment['BLENDER_42_BIN'] ??
    Platform.environment['BLENDER_BIN'] ??
    '/Applications/Blender.app/Contents/MacOS/Blender';
final String blender53Path =
    Platform.environment['BLENDER_53_BIN'] ??
    '/Applications/Blender 2.app/Contents/MacOS/Blender';

/// Fails clearly when a required real local Blender binary is absent.
void requireBlenderBinary(String path) {
  if (!File(path).existsSync()) {
    fail(
      'SL-010 tests require a real local Blender binary at "$path". '
      'Set BLENDER_42_BIN to Blender 4.2.2 and BLENDER_53_BIN to 5.3.0.',
    );
  }
}

String fixturePath(String fileName) => '$fixturesDirectory/$fileName';

Map<String, Object?> loadFixtureManifest() {
  final raw = File('$fixturesDirectory/manifest.json').readAsStringSync();
  return (jsonDecode(raw) as Map).cast<String, Object?>();
}

Map<String, Object?> fixtureEntry(String id) {
  final manifest = loadFixtureManifest();
  final fixtures = manifest['fixtures']! as List;
  for (final entry in fixtures) {
    final map = (entry as Map).cast<String, Object?>();
    if (map['id'] == id) return map;
  }
  fail('Fixture "$id" missing from manifest.json');
}

Map<String, Object?> fixtureAction(String fixtureId, String actionName) {
  final fixture = fixtureEntry(fixtureId);
  final actions = fixture['actions']! as List;
  for (final entry in actions) {
    final map = (entry as Map).cast<String, Object?>();
    if (map['name'] == actionName) return map;
  }
  fail('Action "$actionName" missing from fixture "$fixtureId" manifest');
}

Future<Diagnostic> captureDiagnostic(
  Future<Object?> Function() action,
  String expectedCode, {
  String? containsText,
}) async {
  try {
    final result = await action();
    fail('Expected SceneLocomotionException "$expectedCode" but got $result');
  } on SceneLocomotionException catch (error) {
    final matches = error.diagnostics
        .where((diagnostic) => diagnostic.code == expectedCode)
        .toList();
    expect(
      matches,
      isNotEmpty,
      reason:
          'Expected diagnostic $expectedCode; got '
          '${error.diagnostics.map((d) => d.code).toList()}: $error',
    );
    final diagnostic = matches.first;
    expect(diagnostic.stage, 'import.fbx');
    expect(diagnostic.severity, DiagnosticSeverity.error);
    if (containsText != null) {
      expect(
        '${diagnostic.message} ${diagnostic.remediation ?? ''}',
        contains(containsText),
      );
    }
    return diagnostic;
  }
}

// ---------------------------------------------------------------------------
// Quaternion / basis / FK reference math (test-side independent calculation).
// ---------------------------------------------------------------------------

List<double> quatNormalize(List<double> q) {
  final norm = math.sqrt(q.fold<double>(0, (sum, v) => sum + v * v));
  if (norm <= 0) return <double>[0, 0, 0, 1];
  return <double>[q[0] / norm, q[1] / norm, q[2] / norm, q[3] / norm];
}

List<double> quatMultiply(List<double> a, List<double> b) {
  final ax = a[0], ay = a[1], az = a[2], aw = a[3];
  final bx = b[0], by = b[1], bz = b[2], bw = b[3];
  return <double>[
    aw * bx + ax * bw + ay * bz - az * by,
    aw * by - ax * bz + ay * bw + az * bx,
    aw * bz + ax * by - ay * bx + az * bw,
    aw * bw - ax * bx - ay * by - az * bz,
  ];
}

List<double> quatConjugate(List<double> q) => <double>[
  -q[0],
  -q[1],
  -q[2],
  q[3],
];

List<double> quatRotate(List<double> q, List<double> v) {
  final normalized = quatNormalize(q);
  final tx = 2 * (normalized[1] * v[2] - normalized[2] * v[1]);
  final ty = 2 * (normalized[2] * v[0] - normalized[0] * v[2]);
  final tz = 2 * (normalized[0] * v[1] - normalized[1] * v[0]);
  return <double>[
    v[0] + normalized[3] * tx + (normalized[1] * tz - normalized[2] * ty),
    v[1] + normalized[3] * ty + (normalized[2] * tx - normalized[0] * tz),
    v[2] + normalized[3] * tz + (normalized[0] * ty - normalized[1] * tx),
  ];
}

List<double> quatSlerp(List<double> a, List<double> b, double t) {
  var start = quatNormalize(a);
  var end = quatNormalize(b);
  var dot =
      start[0] * end[0] +
      start[1] * end[1] +
      start[2] * end[2] +
      start[3] * end[3];
  if (dot < 0) {
    dot = -dot;
    end = <double>[-end[0], -end[1], -end[2], -end[3]];
  }
  if (dot > 0.9995) {
    return quatNormalize(<double>[
      start[0] + (end[0] - start[0]) * t,
      start[1] + (end[1] - start[1]) * t,
      start[2] + (end[2] - start[2]) * t,
      start[3] + (end[3] - start[3]) * t,
    ]);
  }
  final theta0 = math.acos(dot.clamp(-1.0, 1.0));
  final sinTheta0 = math.sin(theta0);
  final theta = theta0 * t;
  final s0 = math.sin(theta0 - theta) / sinTheta0;
  final s1 = math.sin(theta) / sinTheta0;
  return quatNormalize(<double>[
    s0 * start[0] + s1 * end[0],
    s0 * start[1] + s1 * end[1],
    s0 * start[2] + s1 * end[2],
    s0 * start[3] + s1 * end[3],
  ]);
}

double quatAngleDegrees(List<double> a, List<double> b) {
  final normalizedA = quatNormalize(a);
  final normalizedB = quatNormalize(b);
  final dot =
      (normalizedA[0] * normalizedB[0] +
              normalizedA[1] * normalizedB[1] +
              normalizedA[2] * normalizedB[2] +
              normalizedA[3] * normalizedB[3])
          .abs()
          .clamp(-1.0, 1.0);
  return 2 * math.acos(dot) * 180 / math.pi;
}

List<double> _axisVector(String axis) {
  final sign = axis.startsWith('-') ? -1.0 : 1.0;
  switch (axis.substring(1)) {
    case 'X':
      return <double>[sign, 0, 0];
    case 'Y':
      return <double>[0, sign, 0];
    case 'Z':
      return <double>[0, 0, sign];
  }
  throw ArgumentError('Invalid axis "$axis"');
}

List<double> _quaternionFromRotationMatrix(List<List<double>> m) {
  final trace = m[0][0] + m[1][1] + m[2][2];
  if (trace > 0) {
    final s = math.sqrt(trace + 1.0) * 2;
    return quatNormalize(<double>[
      (m[2][1] - m[1][2]) / s,
      (m[0][2] - m[2][0]) / s,
      (m[1][0] - m[0][1]) / s,
      0.25 * s,
    ]);
  }
  if (m[0][0] > m[1][1] && m[0][0] > m[2][2]) {
    final s = math.sqrt(1.0 + m[0][0] - m[1][1] - m[2][2]) * 2;
    return quatNormalize(<double>[
      0.25 * s,
      (m[0][1] + m[1][0]) / s,
      (m[0][2] + m[2][0]) / s,
      (m[2][1] - m[1][2]) / s,
    ]);
  }
  if (m[1][1] > m[2][2]) {
    final s = math.sqrt(1.0 + m[1][1] - m[0][0] - m[2][2]) * 2;
    return quatNormalize(<double>[
      (m[0][1] + m[1][0]) / s,
      0.25 * s,
      (m[1][2] + m[2][1]) / s,
      (m[0][2] - m[2][0]) / s,
    ]);
  }
  final s = math.sqrt(1.0 + m[2][2] - m[0][0] - m[1][1]) * 2;
  return quatNormalize(<double>[
    (m[0][2] + m[2][0]) / s,
    (m[1][2] + m[2][1]) / s,
    0.25 * s,
    (m[1][0] - m[0][1]) / s,
  ]);
}

/// Converts source-basis vectors and rotations into the runtime basis.
final class BasisConverter {
  BasisConverter(SourceBasis basis)
    : unitScale = basis.unitScaleMetres,
      _right = _axisVector(basis.rightAxis),
      _up = _axisVector(basis.upAxis),
      _forward = _axisVector(basis.forwardAxis) {
    final columns = <List<double>>[
      _convertAxis(<double>[1, 0, 0]),
      _convertAxis(<double>[0, 1, 0]),
      _convertAxis(<double>[0, 0, 1]),
    ];
    final matrix = <List<double>>[
      <double>[columns[0][0], columns[1][0], columns[2][0]],
      <double>[columns[0][1], columns[1][1], columns[2][1]],
      <double>[columns[0][2], columns[1][2], columns[2][2]],
    ];
    basisRotation = _quaternionFromRotationMatrix(matrix);
  }

  final double unitScale;
  final List<double> _right;
  final List<double> _up;
  final List<double> _forward;
  late final List<double> basisRotation;

  double _dot(List<double> a, List<double> b) =>
      a[0] * b[0] + a[1] * b[1] + a[2] * b[2];

  List<double> _convertAxis(List<double> v) {
    return <double>[_dot(v, _right), _dot(v, _up), -_dot(v, _forward)];
  }

  List<double> vector(List<double> source) {
    final converted = _convertAxis(source);
    return <double>[
      converted[0] * unitScale,
      converted[1] * unitScale,
      converted[2] * unitScale,
    ];
  }

  List<double> quaternion(List<double> source) {
    return quatNormalize(
      quatMultiply(
        quatMultiply(basisRotation, quatNormalize(source)),
        quatConjugate(basisRotation),
      ),
    );
  }
}

final class WorldJointTransform {
  const WorldJointTransform({
    required this.position,
    required this.rotation,
    required this.scale,
  });

  final List<double> position;
  final List<double> rotation;
  final List<double> scale;
}

List<double> _sampleTrackValues(SourceTrack track, double time) {
  final components = track.channel == MotionChannel.rotation ? 4 : 3;
  final times = track.times;
  final values = track.values;
  List<double> readKey(int index) =>
      values.sublist(index * components, (index + 1) * components);
  if (times.length == 1 || time <= times.first) return readKey(0);
  if (time >= times.last) return readKey(times.length - 1);
  var index = 0;
  while (index + 1 < times.length && times[index + 1] <= time + 1e-9) {
    index++;
  }
  if ((time - times[index]).abs() <= 1e-9) return readKey(index);
  if (index + 1 >= times.length) return readKey(times.length - 1);
  final startTime = times[index];
  final endTime = times[index + 1];
  final alpha = ((time - startTime) / (endTime - startTime)).clamp(0.0, 1.0);
  final startValue = readKey(index);
  final endValue = readKey(index + 1);
  if (track.channel == MotionChannel.rotation) {
    return quatSlerp(startValue, endValue, alpha);
  }
  return <double>[
    for (var i = 0; i < components; i++)
      startValue[i] + (endValue[i] - startValue[i]) * alpha,
  ];
}

/// Evaluates world transforms of [take] at [time] using the canonical source
/// model tracks, converting source-basis local TRS into the runtime basis.
Map<String, WorldJointTransform> evaluateTakeWorldRuntime({
  required SourceAsset asset,
  required SourceTake take,
  required double time,
}) {
  final skeleton = take.sourceSkeleton ?? asset.skeleton;
  final converter = BasisConverter(asset.basis);
  final tracks = <String, Map<MotionChannel, SourceTrack>>{};
  for (final track in take.tracks) {
    tracks.putIfAbsent(
      track.jointId,
      () => <MotionChannel, SourceTrack>{},
    )[track.channel] = track;
  }
  final world = <String, WorldJointTransform>{};
  for (final joint in skeleton.joints) {
    final jointTracks = tracks[joint.id];
    if (jointTracks == null) {
      fail('Take "${take.id}" has no tracks for joint "${joint.id}"');
    }
    final translation = converter.vector(
      _sampleTrackValues(jointTracks[MotionChannel.translation]!, time),
    );
    final rotation = converter.quaternion(
      _sampleTrackValues(jointTracks[MotionChannel.rotation]!, time),
    );
    final scale = _sampleTrackValues(jointTracks[MotionChannel.scale]!, time);
    final parent = joint.parentId == null ? null : world[joint.parentId!];
    final List<double> position;
    final List<double> worldRotation;
    if (parent == null) {
      position = translation;
      worldRotation = rotation;
    } else {
      final rotated = quatRotate(parent.rotation, translation);
      position = <double>[
        parent.position[0] + rotated[0],
        parent.position[1] + rotated[1],
        parent.position[2] + rotated[2],
      ];
      worldRotation = quatNormalize(quatMultiply(parent.rotation, rotation));
    }
    for (final value in <double>[...position, ...worldRotation, ...scale]) {
      expect(
        value.isFinite,
        isTrue,
        reason: 'non-finite FK value for ${joint.id}',
      );
    }
    world[joint.id] = WorldJointTransform(
      position: position,
      rotation: worldRotation,
      scale: scale,
    );
  }
  return world;
}

// ---------------------------------------------------------------------------
// Independent Blender reference evaluator.
// ---------------------------------------------------------------------------

Future<Map<String, Object?>> runReferenceEvaluation({
  required String executable,
  required String sourcePath,
  required String armatureName,
  required String rawActionName,
  required List<double> times,
}) async {
  final temp = await Directory.systemTemp.createTemp('sl_fbx_ref_');
  try {
    final requestPath = '${temp.path}/request.json';
    final outPath = '${temp.path}/result.json';
    await File(requestPath).writeAsString(
      jsonEncode(<String, Object?>{
        'input': sourcePath,
        'armature': armatureName,
        'action': rawActionName,
        'times': times,
      }),
    );
    final process = await Process.start(executable, <String>[
      '--background',
      '--factory-startup',
      '--disable-autoexec',
      '--python-exit-code',
      '1',
      '--python',
      referenceScriptPath,
      '--',
      '--request',
      requestPath,
      '--out',
      outPath,
    ], workingDirectory: temp.path);
    final stdoutFuture = process.stdout.transform(utf8.decoder).join();
    final stderrFuture = process.stderr.transform(utf8.decoder).join();
    final exitCode = await process.exitCode;
    await stdoutFuture;
    final stderr = await stderrFuture;
    final outFile = File(outPath);
    if (!outFile.existsSync()) {
      throw StateError(
        'Reference evaluator exited with $exitCode without JSON: $stderr',
      );
    }
    final decoded = (jsonDecode(outFile.readAsStringSync()) as Map)
        .cast<String, Object?>();
    if (decoded['ok'] != true) {
      throw StateError('Reference evaluator failed: ${decoded['error']}');
    }
    return decoded;
  } finally {
    await temp.delete(recursive: true);
  }
}

// ---------------------------------------------------------------------------
// Minimal GLB inspection (JSON + binary accessors) for character export tests.
// ---------------------------------------------------------------------------

final class ParsedGlb {
  ParsedGlb({
    required this.bytes,
    required this.json,
    required this.binaryChunk,
  });

  final Uint8List bytes;
  final Map<String, Object?> json;
  final Uint8List binaryChunk;

  List<Map<String, Object?>> get nodes => _mapList(json['nodes']);
  List<Map<String, Object?>> get meshes => _mapList(json['meshes']);
  List<Map<String, Object?>> get materials => _mapList(json['materials']);
  List<Map<String, Object?>> get skins => _mapList(json['skins']);
  List<Map<String, Object?>> get accessors => _mapList(json['accessors']);
  List<Map<String, Object?>> get bufferViews => _mapList(json['bufferViews']);
  List<Object?> get animations =>
      (json['animations'] as List?) ?? const <Object?>[];

  static List<Map<String, Object?>> _mapList(Object? value) {
    if (value is! List) return const <Map<String, Object?>>[];
    return value
        .map((entry) => (entry as Map).cast<String, Object?>())
        .toList(growable: false);
  }

  List<double> readFloatAccessor(int accessorIndex) {
    final accessor = accessors[accessorIndex];
    final view = bufferViews[accessor['bufferView']! as int];
    final componentType = accessor['componentType']! as int;
    expect(componentType, 5126, reason: 'expected FLOAT accessor');
    final type = accessor['type']! as String;
    final components = switch (type) {
      'SCALAR' => 1,
      'VEC2' => 2,
      'VEC3' => 3,
      'VEC4' => 4,
      'MAT4' => 16,
      _ => throw StateError('Unsupported accessor type $type'),
    };
    final count = accessor['count']! as int;
    final accessorOffset = (accessor['byteOffset'] as int?) ?? 0;
    final viewOffset = (view['byteOffset'] as int?) ?? 0;
    final stride = (view['byteStride'] as int?) ?? components * 4;
    final byteData = ByteData.sublistView(binaryChunk);
    final values = <double>[];
    for (var element = 0; element < count; element++) {
      final base = viewOffset + accessorOffset + element * stride;
      for (var component = 0; component < components; component++) {
        values.add(byteData.getFloat32(base + component * 4, Endian.little));
      }
    }
    return values;
  }

  List<int> readIntegerAccessor(int accessorIndex) {
    final accessor = accessors[accessorIndex];
    final view = bufferViews[accessor['bufferView']! as int];
    final componentType = accessor['componentType']! as int;
    final componentSize = switch (componentType) {
      5121 => 1,
      5123 => 2,
      5125 => 4,
      5126 => 4,
      _ => throw StateError('Unsupported accessor component $componentType'),
    };
    final type = accessor['type']! as String;
    final components = switch (type) {
      'SCALAR' => 1,
      'VEC3' => 3,
      'VEC4' => 4,
      _ => throw StateError('Unsupported accessor type $type'),
    };
    final count = accessor['count']! as int;
    final accessorOffset = (accessor['byteOffset'] as int?) ?? 0;
    final viewOffset = (view['byteOffset'] as int?) ?? 0;
    final stride = (view['byteStride'] as int?) ?? components * componentSize;
    final byteData = ByteData.sublistView(binaryChunk);
    final values = <int>[];
    for (var element = 0; element < count; element++) {
      final base = viewOffset + accessorOffset + element * stride;
      for (var component = 0; component < components; component++) {
        final offset = base + component * componentSize;
        switch (componentType) {
          case 5121:
            values.add(byteData.getUint8(offset));
          case 5123:
            values.add(byteData.getUint16(offset, Endian.little));
          case 5125:
            values.add(byteData.getUint32(offset, Endian.little));
          case 5126:
            values.add(byteData.getFloat32(offset, Endian.little).round());
        }
      }
    }
    return values;
  }
}

ParsedGlb parseGlb(Uint8List bytes) {
  expect(bytes.length >= 20, isTrue, reason: 'GLB too small');
  expect(String.fromCharCodes(bytes.sublist(0, 4)), 'glTF');
  final header = ByteData.sublistView(bytes);
  expect(header.getUint32(4, Endian.little), 2);
  expect(header.getUint32(8, Endian.little), bytes.length);
  final jsonLength = header.getUint32(12, Endian.little);
  expect(header.getUint32(16, Endian.little), 0x4e4f534a); // JSON
  final jsonText = utf8.decode(
    bytes.sublist(20, 20 + jsonLength),
    allowMalformed: false,
  );
  final json = (jsonDecode(jsonText) as Map).cast<String, Object?>();
  Uint8List binaryChunk = Uint8List(0);
  final binStart = 20 + jsonLength;
  if (binStart + 8 <= bytes.length) {
    final binLength = header.getUint32(binStart, Endian.little);
    final binType = header.getUint32(binStart + 4, Endian.little);
    expect(binType, 0x004e4942); // BIN
    binaryChunk = Uint8List.sublistView(
      bytes,
      binStart + 8,
      binStart + 8 + binLength,
    );
  }
  return ParsedGlb(bytes: bytes, json: json, binaryChunk: binaryChunk);
}

// ---------------------------------------------------------------------------
// Minimal binary FBX tree reader for fixture metadata verification
// (PreRotation/PostRotation/RotationActive properties on FBX Model nodes).
// ---------------------------------------------------------------------------

final class FbxProperty {
  const FbxProperty(this.tag, this.value);

  final String tag;
  final Object? value;
}

final class FbxNode {
  const FbxNode(this.name, this.properties, this.children);

  final String name;
  final List<FbxProperty> properties;
  final List<FbxNode> children;
}

final class ParsedFbx {
  const ParsedFbx(this.magic, this.version, this.nodes);

  final List<int> magic;
  final int version;
  final List<FbxNode> nodes;
}

ParsedFbx parseFbxBytes(List<int> input) {
  final bytes = Uint8List.fromList(input);
  expect(bytes.length, greaterThan(27));
  final header = ByteData.sublistView(bytes);
  final version = header.getUint32(23, Endian.little);
  final wide = version >= 7500;
  var offset = 27;

  List<FbxProperty> readProperties(int count) {
    final properties = <FbxProperty>[];
    final data = ByteData.sublistView(bytes);
    for (var i = 0; i < count; i++) {
      final tag = String.fromCharCode(bytes[offset]);
      offset += 1;
      switch (tag) {
        case 'Y':
          properties.add(
            FbxProperty(tag, data.getInt16(offset, Endian.little)),
          );
          offset += 2;
        case 'C':
          properties.add(FbxProperty(tag, bytes[offset]));
          offset += 1;
        case 'I':
          properties.add(
            FbxProperty(tag, data.getInt32(offset, Endian.little)),
          );
          offset += 4;
        case 'F':
          properties.add(
            FbxProperty(tag, data.getFloat32(offset, Endian.little)),
          );
          offset += 4;
        case 'D':
          properties.add(
            FbxProperty(tag, data.getFloat64(offset, Endian.little)),
          );
          offset += 8;
        case 'L':
          properties.add(
            FbxProperty(tag, data.getInt64(offset, Endian.little)),
          );
          offset += 8;
        case 'f':
        case 'd':
        case 'l':
        case 'i':
        case 'b':
          final countValues = data.getUint32(offset, Endian.little);
          final encoding = data.getUint32(offset + 4, Endian.little);
          final stored = data.getUint32(offset + 8, Endian.little);
          offset += 12;
          var raw = bytes.sublist(offset, offset + stored);
          offset += stored;
          if (encoding == 1) {
            raw = Uint8List.fromList(ZLibDecoder().convert(raw));
          }
          final rawData = ByteData.sublistView(raw);
          var rawOffset = 0;
          final values = <num>[];
          for (var j = 0; j < countValues; j++) {
            switch (tag) {
              case 'f':
                values.add(rawData.getFloat32(rawOffset, Endian.little));
                rawOffset += 4;
              case 'd':
                values.add(rawData.getFloat64(rawOffset, Endian.little));
                rawOffset += 8;
              case 'l':
                values.add(rawData.getInt64(rawOffset, Endian.little));
                rawOffset += 8;
              case 'i':
                values.add(rawData.getInt32(rawOffset, Endian.little));
                rawOffset += 4;
              case 'b':
                values.add(rawData.getInt8(rawOffset));
                rawOffset += 1;
            }
          }
          properties.add(FbxProperty(tag, values));
        case 'S':
        case 'R':
          final length = data.getUint32(offset, Endian.little);
          offset += 4;
          properties.add(
            FbxProperty(tag, bytes.sublist(offset, offset + length)),
          );
          offset += length;
        default:
          fail('Unsupported FBX property tag "$tag" at byte $offset');
      }
    }
    return properties;
  }

  FbxNode? readNode() {
    final data = ByteData.sublistView(bytes);
    late final int end;
    late final int propertyCount;
    if (wide) {
      end = data.getUint64(offset, Endian.little);
      propertyCount = data.getUint64(offset + 8, Endian.little);
      offset += 24;
    } else {
      end = data.getUint32(offset, Endian.little);
      propertyCount = data.getUint32(offset + 4, Endian.little);
      offset += 12;
    }
    final nameLength = bytes[offset];
    offset += 1;
    final name = String.fromCharCodes(
      bytes.sublist(offset, offset + nameLength),
    );
    offset += nameLength;
    if (end == 0) return null;
    final properties = readProperties(propertyCount);
    final children = <FbxNode>[];
    while (offset < end) {
      final child = readNode();
      if (child == null) break;
      children.add(child);
    }
    return FbxNode(name, properties, children);
  }

  final nodes = <FbxNode>[];
  while (offset < bytes.length) {
    final node = readNode();
    if (node == null) break;
    nodes.add(node);
  }
  return ParsedFbx(bytes.sublist(0, 23), version, nodes);
}

List<FbxNode> walkFbxNodes(List<FbxNode> nodes) {
  final result = <FbxNode>[];
  void visit(FbxNode node) {
    result.add(node);
    for (final child in node.children) {
      visit(child);
    }
  }

  for (final node in nodes) {
    visit(node);
  }
  return result;
}

String _fbxString(FbxProperty property) {
  final value = property.value;
  if (value is! List<int>) return '';
  final bytes = value;
  var end = bytes.indexOf(0);
  if (end < 0) end = bytes.length;
  return String.fromCharCodes(bytes.sublist(0, end));
}

/// Returns `modelName -> propertyName -> value` for Model Properties70 nodes.
///
/// Vector3D values are `List<double>` (3 components); bool values are `bool`.
Map<String, Map<String, Object?>> readFbxModelProperties(String path) {
  final parsed = parseFbxBytes(File(path).readAsBytesSync());
  final objects = parsed.nodes.where((node) => node.name == 'Objects');
  if (objects.isEmpty) return <String, Map<String, Object?>>{};
  final result = <String, Map<String, Object?>>{};
  for (final node in objects.first.children) {
    if (node.name != 'Model') continue;
    if (node.properties.length < 2) continue;
    final rawNameProperty = node.properties[1];
    // Object names are "Name\0\1Model"; strip the class suffix for matching.
    final raw = rawNameProperty.value;
    if (raw is! List<int>) continue;
    var classMarker = -1;
    for (var i = 0; i < raw.length - 1; i++) {
      if (raw[i] == 0 && raw[i + 1] == 1) {
        classMarker = i;
        break;
      }
    }
    final name = String.fromCharCodes(
      raw.sublist(0, classMarker < 0 ? raw.length : classMarker),
    );
    final properties = <String, Object?>{};
    for (final child in node.children) {
      if (child.name != 'Properties70') continue;
      for (final property in child.children) {
        if (property.name != 'P' || property.properties.length < 5) continue;
        final propertyName = _fbxString(property.properties[0]);
        final propertyType = _fbxString(property.properties[1]);
        if (propertyName.isEmpty) continue;
        if (propertyType == 'Vector3D') {
          final values = property.properties
              .sublist(4)
              .where((entry) => entry.value is num)
              .map((entry) => (entry.value! as num).toDouble())
              .toList(growable: false);
          if (values.length >= 3) {
            properties[propertyName] = values.sublist(0, 3);
          }
        } else if (propertyType == 'bool') {
          final value = property.properties[4].value;
          if (value is num) properties[propertyName] = value.toInt() != 0;
        }
      }
    }
    if (properties.isNotEmpty) result[name] = properties;
  }
  return result;
}

// ---------------------------------------------------------------------------
// Minimal matrix helpers (column-major 4x4) and GLB rest-pose extraction.
// ---------------------------------------------------------------------------

List<double> mat4Identity() => <double>[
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
];

List<double> mat4Multiply(List<double> a, List<double> b) {
  final out = List<double>.filled(16, 0);
  for (var column = 0; column < 4; column++) {
    for (var row = 0; row < 4; row++) {
      var sum = 0.0;
      for (var k = 0; k < 4; k++) {
        sum += a[k * 4 + row] * b[column * 4 + k];
      }
      out[column * 4 + row] = sum;
    }
  }
  return out;
}

List<double> mat4FromTrs(List<double> t, List<double> q, List<double> s) {
  final x = q[0], y = q[1], z = q[2], w = q[3];
  final r = <List<double>>[
    <double>[1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
    <double>[2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
    <double>[2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)],
  ];
  return <double>[
    r[0][0] * s[0],
    r[1][0] * s[0],
    r[2][0] * s[0],
    0,
    r[0][1] * s[1],
    r[1][1] * s[1],
    r[2][1] * s[1],
    0,
    r[0][2] * s[2],
    r[1][2] * s[2],
    r[2][2] * s[2],
    0,
    t[0],
    t[1],
    t[2],
    1,
  ];
}

List<double> _glbNodeLocalMatrix(ParsedGlb glb, int nodeIndex) {
  final node = glb.nodes[nodeIndex];
  final matrix = node['matrix'];
  if (matrix is List) {
    return matrix
        .map((entry) => (entry as num).toDouble())
        .toList(growable: false);
  }
  final translation =
      (node['translation'] as List?)
          ?.map((entry) => (entry as num).toDouble())
          .toList(growable: false) ??
      <double>[0, 0, 0];
  final rotation =
      (node['rotation'] as List?)
          ?.map((entry) => (entry as num).toDouble())
          .toList(growable: false) ??
      <double>[0, 0, 0, 1];
  final scale =
      (node['scale'] as List?)
          ?.map((entry) => (entry as num).toDouble())
          .toList(growable: false) ??
      <double>[1, 1, 1];
  return mat4FromTrs(translation, rotation, scale);
}

Map<int, int> _glbParentMap(ParsedGlb glb) {
  final parents = <int, int>{};
  for (var index = 0; index < glb.nodes.length; index++) {
    final children =
        (glb.nodes[index]['children'] as List?) ?? const <Object?>[];
    for (final child in children) {
      parents[child! as int] = index;
    }
  }
  return parents;
}

List<double> glbNodeWorldMatrix(ParsedGlb glb, int nodeIndex) {
  final parents = _glbParentMap(glb);
  final chain = <int>[];
  var current = nodeIndex;
  while (true) {
    chain.add(current);
    final parent = parents[current];
    if (parent == null) break;
    current = parent;
  }
  var world = mat4Identity();
  for (final index in chain.reversed) {
    world = mat4Multiply(world, _glbNodeLocalMatrix(glb, index));
  }
  return world;
}

List<List<double>> glbSkinInverseBindMatrices(ParsedGlb glb, int skinIndex) {
  final skin = glb.skins[skinIndex];
  final accessorIndex = skin['inverseBindMatrices'];
  if (accessorIndex is! int) return const <List<double>>[];
  final flattened = glb.readFloatAccessor(accessorIndex);
  final matrices = <List<double>>[];
  for (var i = 0; i < flattened.length; i += 16) {
    matrices.add(flattened.sublist(i, i + 16));
  }
  return matrices;
}

int? glbMeshNodeForSkin(ParsedGlb glb, int skinIndex) {
  for (var index = 0; index < glb.nodes.length; index++) {
    final node = glb.nodes[index];
    if (node['skin'] == skinIndex && node['mesh'] is int) return index;
  }
  return null;
}

List<double> mat4FromBasisConverter(BasisConverter converter) {
  final x = converter.vector(<double>[1, 0, 0]);
  final y = converter.vector(<double>[0, 1, 0]);
  final z = converter.vector(<double>[0, 0, 1]);
  return <double>[
    x[0],
    x[1],
    x[2],
    0,
    y[0],
    y[1],
    y[2],
    0,
    z[0],
    z[1],
    z[2],
    0,
    0,
    0,
    0,
    1,
  ];
}

double mat4MaxAbsDifference(List<double> a, List<double> b) {
  var worst = 0.0;
  for (var i = 0; i < 16; i++) {
    final delta = (a[i] - b[i]).abs();
    if (delta > worst) worst = delta;
  }
  return worst;
}

List<double> quatFromColumnMajorMatrix(List<double> matrix) {
  final columns = <List<double>>[];
  for (var column = 0; column < 3; column++) {
    final vector = <double>[
      matrix[column * 4],
      matrix[column * 4 + 1],
      matrix[column * 4 + 2],
    ];
    final norm = math.sqrt(
      vector[0] * vector[0] + vector[1] * vector[1] + vector[2] * vector[2],
    );
    columns.add(
      norm > 0
          ? <double>[vector[0] / norm, vector[1] / norm, vector[2] / norm]
          : <double>[0, 0, 0],
    );
  }
  final rotation = <List<double>>[
    <double>[columns[0][0], columns[1][0], columns[2][0]],
    <double>[columns[0][1], columns[1][1], columns[2][1]],
    <double>[columns[0][2], columns[1][2], columns[2][2]],
  ];
  return _quaternionFromRotationMatrix(rotation);
}

List<double> matrixTranslation(List<double> matrix) => <double>[
  matrix[12],
  matrix[13],
  matrix[14],
];

List<double> matrixScale(List<double> matrix) => <double>[
  math.sqrt(
    matrix[0] * matrix[0] + matrix[1] * matrix[1] + matrix[2] * matrix[2],
  ),
  math.sqrt(
    matrix[4] * matrix[4] + matrix[5] * matrix[5] + matrix[6] * matrix[6],
  ),
  math.sqrt(
    matrix[8] * matrix[8] + matrix[9] * matrix[9] + matrix[10] * matrix[10],
  ),
];

Future<String> writeExecutableScript(
  Directory directory,
  String name,
  String contents,
) async {
  final file = File('${directory.path}/$name');
  await file.writeAsString(contents);
  final chmod = await Process.run('chmod', <String>['+x', file.path]);
  expect(chmod.exitCode, 0, reason: 'chmod +x ${file.path}: ${chmod.stderr}');
  return file.path;
}

/// Shell probe double reporting [version] and bridge capabilities.
///
/// Used only for negative version-policy tests; it never substitutes for the
/// real Blender bridge tests.
String fakeProbeScript(String version) =>
    '''#!/bin/sh
out=""
prev=""
for arg in "\$@"; do
  if [ "\$prev" = "--out" ]; then out="\$arg"; fi
  prev="\$arg"
done
if [ -z "\$out" ]; then exit 2; fi
cat > "\$out" <<'JSON'
{"ok":true,"bridgeVersion":1,"blenderVersion":"$version","blenderVersionString":"$version (fake version probe)","blenderVersionTuple":[3,6,1],"pythonVersion":"0","fbxImporter":"import_scene.fbx","hasGltfExporter":true}
JSON
exit 0
''';

/// Shell wrapper forwarding probe calls to the real Blender binary and
/// recording the import working directory before running or stalling.
///
/// [importMode] is `'exec'` (forward the import to real Blender) or `'sleep'`
/// (replace the shell with a sleeping process so import-time timeout and
/// cancellation kill paths can be tested deterministically after a real
/// probe).
String blenderWrapperScript({
  required String realBlender,
  required String stateDirectory,
  required String importMode,
}) {
  final action = importMode == 'exec'
      ? 'exec "$realBlender" "\$@"'
      : 'exec sleep 30';
  return '''#!/bin/sh
is_probe=0
for arg in "\$@"; do
  if [ "\$arg" = "probe" ]; then is_probe=1; fi
done
if [ "\$is_probe" = "1" ]; then
  exec "$realBlender" "\$@"
fi
pwd > "$stateDirectory/cwd.txt"
printf 'started\\n' > "$stateDirectory/started.txt"
$action
''';
}

Future<void> waitForFile(
  String path, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!File(path).existsSync()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for marker file $path');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

// ---------------------------------------------------------------------------
// Artifact and hashing helpers.
// ---------------------------------------------------------------------------

void writeArtifact(String fileName, Map<String, Object?> payload) {
  final directory = Directory(artifactsDirectory);
  if (!directory.existsSync()) directory.createSync(recursive: true);
  final file = File('$artifactsDirectory/$fileName');
  file.writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(payload)}\n',
  );
}

String sha256OfFile(String path) =>
    motionSha256Hex(File(path).readAsBytesSync());
