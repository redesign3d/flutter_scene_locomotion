/// Portable compressed motion payload codec and direct-to-pose decoder.
///
/// Codec id 2 stores pose tracks in a compact quantized body (section
/// `COMPRESSED`, id 9) while META/CURVES/MARKERS/CONTACTS/ROOT/STRINGS/DATA use
/// the canonical codec 1 layout. This library is portable Dart: it imports only
/// `dart:` core libraries and portable package targets, so the runtime library
/// can sample compressed `.motion` payloads without authoring dependencies.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../core/diagnostics.dart';
import '../serialization/motion_diagnostics.dart';
import '../serialization/motion_hash.dart';
import '../serialization/motion_json.dart';
import '../serialization/motion_limits.dart';
import '../skeleton/skeleton_definition.dart';
import 'motion_clip.dart';
import 'pose_buffer.dart';
import 'pose_math.dart';

/// Compression profile selected for a clip.
///
/// [lossless] stores retained keys as IEEE-754 `f64le` with no quantization and
/// only drops constant channels and numerically redundant interior keys.
/// [boundedLoss] removes redundant keys and stores translation, scale and
/// rotation keys as per-track bounded `u16`/`u32` fixed-point values, escalating
/// precision (or falling back to `f64`/original keys) until the configured world,
/// angular, scale and root budgets hold.
enum CompressionProfile { lossless, boundedLoss }

/// Error budgets and simplification switches for [MotionClipCompression].
final class CompressionSettings {
  const CompressionSettings({
    this.profile = CompressionProfile.boundedLoss,
    this.maxWristFootHeadErrorMetres = 0.003,
    this.maxOtherErrorMetres = 0.005,
    this.maxAngularErrorDegrees = 0.5,
    this.maxScaleError = 0.001,
    this.maxRootErrorMetresPerCycle = 0.001,
    this.removeConstantChannels = true,
    this.removeRedundantKeys = true,
  });

  final CompressionProfile profile;

  /// Maximum world-space position error at wrists, feet and head.
  final double maxWristFootHeadErrorMetres;

  /// Maximum world-space position error at every other non-root joint.
  final double maxOtherErrorMetres;

  /// Maximum local rotation error in degrees.
  final double maxAngularErrorDegrees;

  /// Maximum local scale component error.
  final double maxScaleError;

  /// Maximum root joint position error per clip cycle.
  final double maxRootErrorMetresPerCycle;

  /// Drop channels constant at the skeleton rest value and collapse other
  /// constant channels to a single exact key.
  final bool removeConstantChannels;

  /// Remove redundant interior keys and mandatory extrema from linear tracks.
  final bool removeRedundantKeys;
}

/// Format version and magic for the codec 2 compressed track body.
const List<int> _bodyMagic = <int>[0x53, 0x4c, 0x51, 0x31]; // 'SLQ1'
const int _bodyVersion = 1;
const int _bodyHeaderBytes = 32;

const int _quantF64 = 0;
const int _quantU16 = 1;
const int _quantU32 = 2;
const int _u16MaxCode = 65535;
const int _u32MaxCode = 4294967295;

const String _samplerStage = 'sampler';
const String _compressionStage = 'compression';

Never _compressionError(
  String code,
  String message, {
  String? resourceId,
  String? fieldPath,
}) {
  throw SceneLocomotionException(<Diagnostic>[
    Diagnostic(
      stage: _compressionStage,
      code: code,
      severity: DiagnosticSeverity.error,
      message: message,
      resourceId: resourceId,
      fieldPath: fieldPath,
    ),
  ], message: message);
}

void _validateSettings(CompressionSettings settings, {String? resourceId}) {
  void check(double value, String name) {
    if (!value.isFinite || value < 0) {
      _compressionError(
        'compression.invalid_settings',
        '$name must be finite and non-negative, got $value',
        resourceId: resourceId,
        fieldPath: name,
      );
    }
  }

  check(settings.maxWristFootHeadErrorMetres, 'maxWristFootHeadErrorMetres');
  check(settings.maxOtherErrorMetres, 'maxOtherErrorMetres');
  check(settings.maxAngularErrorDegrees, 'maxAngularErrorDegrees');
  check(settings.maxScaleError, 'maxScaleError');
  check(settings.maxRootErrorMetresPerCycle, 'maxRootErrorMetresPerCycle');
}

int _channelCode(MotionChannel channel) => switch (channel) {
  MotionChannel.translation => 0,
  MotionChannel.rotation => 1,
  MotionChannel.scale => 2,
};

MotionChannel _channelFromCode(int code) => switch (code) {
  0 => MotionChannel.translation,
  1 => MotionChannel.rotation,
  2 => MotionChannel.scale,
  _ => throw StateError('bad channel $code'),
};

int _interpolationCode(MotionInterpolation interpolation) =>
    switch (interpolation) {
      MotionInterpolation.constant => 0,
      MotionInterpolation.step => 1,
      MotionInterpolation.linear => 2,
      MotionInterpolation.cubicSpline => 3,
    };

MotionInterpolation _interpolationFromCode(int code) => switch (code) {
  0 => MotionInterpolation.constant,
  1 => MotionInterpolation.step,
  2 => MotionInterpolation.linear,
  3 => MotionInterpolation.cubicSpline,
  _ => throw StateError('bad interpolation $code'),
};

String _channelName(MotionChannel channel) => channel.name;

String _interpolationName(MotionInterpolation interpolation) =>
    interpolation.name;

bool _isEffectorJoint(SkeletonJoint joint) {
  const tokens = <String>[
    'wrist',
    'hand',
    'foot',
    'ankle',
    'toe',
    'head',
    'effector',
  ];
  final haystack = <String>[
    joint.id,
    joint.name,
    joint.path,
    ...joint.tags,
  ].map((value) => value.toLowerCase());
  for (final text in haystack) {
    for (final token in tokens) {
      if (text.contains(token)) return true;
    }
  }
  return false;
}

String? _jointId(SkeletonDefinition skeleton, int index) =>
    index >= 0 && index < skeleton.jointCount ? skeleton[index].id : null;

double _rotationAngleRadians(
  Float64List a,
  int aOffset,
  Float64List b,
  int bOffset,
) {
  final qa = Float64List(4);
  final qb = Float64List(4);
  quatNormalizeInto(a, aOffset, qa, 0);
  quatNormalizeInto(b, bOffset, qb, 0);
  final dot = qa[0] * qb[0] + qa[1] * qb[1] + qa[2] * qb[2] + qa[3] * qb[3];
  final sign = dot < 0 ? -1.0 : 1.0;
  var diff = 0.0;
  var sum = 0.0;
  for (var c = 0; c < 4; c++) {
    final other = qb[c] * sign;
    final d = qa[c] - other;
    final s = qa[c] + other;
    diff += d * d;
    sum += s * s;
  }
  return 4 * math.atan2(math.sqrt(diff), math.sqrt(sum));
}

bool _rotationEquivalent(
  double ax,
  double ay,
  double az,
  double aw,
  double bx,
  double by,
  double bz,
  double bw,
) {
  const eps = 1e-12;
  if ((ax - bx).abs() <= eps &&
      (ay - by).abs() <= eps &&
      (az - bz).abs() <= eps &&
      (aw - bw).abs() <= eps) {
    return true;
  }
  if ((ax + bx).abs() <= eps &&
      (ay + by).abs() <= eps &&
      (az + bz).abs() <= eps &&
      (aw + bw).abs() <= eps) {
    return true;
  }
  return false;
}

/// One parsed compressed track body record.
final class _BodyTrack {
  _BodyTrack({
    required this.jointIndex,
    required this.channel,
    required this.interpolation,
    required this.quantMode,
    required this.times,
    this.bounds,
    this.values64,
    this.codes16,
    this.codes32,
    this.originalKeyCount = -1,
  });

  final int jointIndex;
  final MotionChannel channel;
  final MotionInterpolation interpolation;
  final int quantMode;
  final Float64List times;
  final Float64List? bounds;
  final Float64List? values64;
  final Uint16List? codes16;
  final Uint32List? codes32;

  /// Key count before simplification (encoder bookkeeping only; -1 on parse).
  final int originalKeyCount;

  int get keyCount => times.length;
  int get componentCount => channel == MotionChannel.rotation ? 4 : 3;
  int get valueStride => interpolation == MotionInterpolation.cubicSpline
      ? componentCount * 3
      : componentCount;
  bool get isCubic => interpolation == MotionInterpolation.cubicSpline;

  int get precisionBits => switch (quantMode) {
    _quantF64 => 64,
    _quantU16 => 16,
    _quantU32 => 32,
    _ => 0,
  };

  String get storageName => switch (quantMode) {
    _quantF64 => 'f64',
    _quantU16 => 'u16',
    _quantU32 => 'u32',
    _ => 'unknown',
  };

  /// Flat value at `[key, index]` where `index` runs over [valueStride]
  /// (`[inTangents, value, outTangents]` per key for cubic splines).
  double flatValue(int key, int index) {
    final offset = key * valueStride + index;
    switch (quantMode) {
      case _quantF64:
        return values64![offset];
      case _quantU16:
        final component = index % componentCount;
        final bounds = this.bounds!;
        final min = bounds[component * 2];
        final max = bounds[component * 2 + 1];
        final code = codes16![offset];
        if (code == 0) return min;
        if (code == _u16MaxCode) return max;
        return min + (max - min) * (code / _u16MaxCode);
      case _quantU32:
        final component = index % componentCount;
        final bounds = this.bounds!;
        final min = bounds[component * 2];
        final max = bounds[component * 2 + 1];
        final code = codes32![offset];
        if (code == 0) return min;
        if (code == _u32MaxCode) return max;
        return min + (max - min) * (code / _u32MaxCode);
      default:
        throw StateError('Unsupported quant mode $quantMode');
    }
  }

  /// Value component at [key], skipping cubic tangents.
  double valueComponent(int key, int component) {
    final offset = isCubic ? componentCount : 0;
    return flatValue(key, offset + component);
  }
}

/// Parsed codec 2 compressed track body (`SLQ1`).
final class CompressedClipBody {
  CompressedClipBody._({
    required this.clipId,
    required this.skeletonFingerprint,
    required this.duration,
    required List<_BodyTrack> tracks,
  }) : _tracks = tracks;

  final String clipId;
  final String skeletonFingerprint;
  final double duration;
  final List<_BodyTrack> _tracks;

  int get trackCount => _tracks.length;

  int get quantizedTrackCount =>
      _tracks.where((track) => track.quantMode != _quantF64).length;

  int get f64TrackCount =>
      _tracks.where((track) => track.quantMode == _quantF64).length;

  /// Parses and structurally validates a compressed body. Does not require a
  /// skeleton; joint indices are range-checked in [decodeTracks].
  static CompressedClipBody parse(Uint8List bytes, {String? resourceId}) {
    if (bytes.length > motionMaxPayloadBytes) {
      throwMotionFormatError(
        'motion.unsafe_size',
        'Compressed body is ${bytes.length} bytes; limit is '
            '$motionMaxPayloadBytes',
        fieldPath: r'$.compressed',
        resourceId: resourceId,
      );
    }
    if (bytes.length < _bodyHeaderBytes) {
      throwMotionFormatError(
        'motion.truncated',
        'Compressed body is ${bytes.length} bytes; header requires '
            '$_bodyHeaderBytes',
        fieldPath: r'$.compressed',
        resourceId: resourceId,
      );
    }
    final reader = _BodyReader(bytes);
    Never fail(String code, String message, {String? fieldPath}) {
      throwMotionFormatError(
        code,
        message,
        fieldPath: fieldPath,
        resourceId: resourceId,
      );
    }

    final magic = reader.readBytes(4, r'$.compressed.magic');
    for (var i = 0; i < _bodyMagic.length; i++) {
      if (magic[i] != _bodyMagic[i]) {
        fail(
          'motion.invalid_descriptor',
          'Compressed body magic must be ASCII "SLQ1"',
          fieldPath: r'$.compressed.magic',
        );
      }
    }
    final version = reader.readU16(r'$.compressed.version');
    if (version != _bodyVersion) {
      fail(
        'motion.unsupported_version',
        'Unsupported compressed body version $version; supported '
            '$_bodyVersion',
        fieldPath: r'$.compressed.version',
      );
    }
    final reserved16 = reader.readU16(r'$.compressed.reserved');
    if (reserved16 != 0) {
      fail(
        'motion.invalid_descriptor',
        'Compressed body reserved field must be zero',
        fieldPath: r'$.compressed.reserved',
      );
    }
    final duration = reader.readF64(r'$.compressed.duration');
    if (!duration.isFinite || duration < 0) {
      fail(
        'motion.non_finite',
        'Compressed body duration must be finite and non-negative, got '
            '$duration',
        fieldPath: r'$.compressed.duration',
      );
    }
    final fingerprintLength = reader.readU32(
      r'$.compressed.skeletonFingerprintLength',
    );
    final clipIdLength = reader.readU32(r'$.compressed.clipIdLength');
    final trackCount = reader.readU32(r'$.compressed.trackCount');
    final reserved32 = reader.readU32(r'$.compressed.reserved');
    if (reserved32 != 0) {
      fail(
        'motion.invalid_descriptor',
        'Compressed body reserved word must be zero',
        fieldPath: r'$.compressed.reserved',
      );
    }
    if (fingerprintLength == 0 ||
        fingerprintLength > motionMaxFingerprintLength) {
      fail(
        'motion.invalid_descriptor',
        'Compressed body fingerprint length $fingerprintLength is outside '
            '1..$motionMaxFingerprintLength',
        fieldPath: r'$.compressed.skeletonFingerprintLength',
      );
    }
    if (clipIdLength == 0 || clipIdLength > motionMaxClipIdLength) {
      fail(
        'motion.invalid_descriptor',
        'Compressed body clip id length $clipIdLength is outside '
            '1..$motionMaxClipIdLength',
        fieldPath: r'$.compressed.clipIdLength',
      );
    }
    if (trackCount > motionMaxTrackRecords) {
      fail(
        'motion.unsafe_size',
        'Compressed body declares $trackCount tracks; limit is '
            '$motionMaxTrackRecords',
        fieldPath: r'$.compressed.trackCount',
      );
    }
    final fingerprint = reader.readUtf8(
      fingerprintLength,
      r'$.compressed.skeletonFingerprint',
    );
    final clipId = reader.readUtf8(clipIdLength, r'$.compressed.clipId');
    if (!_isPrintableId(fingerprint, motionMaxFingerprintLength) ||
        !_isPrintableId(clipId, motionMaxClipIdLength)) {
      fail(
        'motion.invalid_field',
        'Compressed body fingerprint and clip id must be printable strings',
        fieldPath: r'$.compressed',
      );
    }

    final tracks = <_BodyTrack>[];
    var previousJoint = -1;
    var previousChannel = -1;
    for (var i = 0; i < trackCount; i++) {
      final fieldPath = '\$.compressed.tracks[$i]';
      final jointIndex = reader.readU32('$fieldPath.jointIndex');
      final channelCode = reader.readU8('$fieldPath.channel');
      final interpolationCode = reader.readU8('$fieldPath.interpolation');
      final quantMode = reader.readU8('$fieldPath.quantMode');
      final flags = reader.readU8('$fieldPath.flags');
      final keyCount = reader.readU32('$fieldPath.keyCount');
      final valueStride = reader.readU32('$fieldPath.valueStride');
      if (flags != 0) {
        fail(
          'motion.invalid_descriptor',
          'Compressed track flags must be zero',
          fieldPath: '$fieldPath.flags',
        );
      }
      if (channelCode > 2 || interpolationCode > 3 || quantMode > 2) {
        fail(
          'motion.invalid_descriptor',
          'Unknown compressed track channel/interpolation/quant code',
          fieldPath: fieldPath,
        );
      }
      final channel = _channelFromCode(channelCode);
      final interpolation = _interpolationFromCode(interpolationCode);
      final componentCount = channel == MotionChannel.rotation ? 4 : 3;
      final expectedStride = interpolation == MotionInterpolation.cubicSpline
          ? componentCount * 3
          : componentCount;
      if (valueStride != expectedStride) {
        fail(
          'motion.invalid_descriptor',
          'Compressed track valueStride $valueStride does not match '
              '$expectedStride',
          fieldPath: '$fieldPath.valueStride',
        );
      }
      if (interpolation == MotionInterpolation.cubicSpline &&
          quantMode != _quantF64) {
        fail(
          'motion.invalid_descriptor',
          'Cubic spline tracks must use f64 storage',
          fieldPath: '$fieldPath.quantMode',
        );
      }
      if (keyCount == 0) {
        fail(
          'motion.invalid_descriptor',
          'Compressed track must contain at least one key',
          fieldPath: '$fieldPath.keyCount',
        );
      }
      if (keyCount > motionMaxTrackKeys) {
        fail(
          'motion.unsafe_size',
          'Compressed track declares $keyCount keys; limit is '
              '$motionMaxTrackKeys',
          fieldPath: '$fieldPath.keyCount',
        );
      }
      if ((duration == 0 && keyCount != 1) ||
          (interpolation == MotionInterpolation.constant && keyCount != 1)) {
        fail(
          'motion.invalid_descriptor',
          'Constant and zero-duration tracks require exactly one key',
          fieldPath: '$fieldPath.keyCount',
        );
      }
      if (jointIndex < previousJoint ||
          (jointIndex == previousJoint && channelCode <= previousChannel)) {
        fail(
          'motion.invalid_track_order',
          'Compressed tracks must be strictly sorted by jointIndex then '
              'channel',
          fieldPath: fieldPath,
        );
      }
      previousJoint = jointIndex;
      previousChannel = channelCode;

      Float64List? bounds;
      if (quantMode != _quantF64) {
        bounds = Float64List(componentCount * 2);
        for (var c = 0; c < componentCount; c++) {
          final min = reader.readF64('$fieldPath.bounds[$c].min');
          final max = reader.readF64('$fieldPath.bounds[$c].max');
          if (!min.isFinite || !max.isFinite) {
            fail(
              'motion.non_finite',
              'Compressed track bounds must be finite',
              fieldPath: '$fieldPath.bounds',
            );
          }
          if (min > max) {
            fail(
              'motion.invalid_descriptor',
              'Compressed track bound min $min exceeds max $max',
              fieldPath: '$fieldPath.bounds',
            );
          }
          bounds[c * 2] = min;
          bounds[c * 2 + 1] = max;
        }
      }
      final times = Float64List(keyCount);
      var previous = 0.0;
      for (var k = 0; k < keyCount; k++) {
        final time = reader.readF64('$fieldPath.times[$k]');
        if (!time.isFinite) {
          fail(
            'motion.non_finite',
            'Compressed track time must be finite',
            fieldPath: '$fieldPath.times[$k]',
          );
        }
        if (time < 0) {
          fail(
            'motion.invalid_times',
            'Compressed track time must be non-negative',
            fieldPath: '$fieldPath.times[$k]',
          );
        }
        if (k > 0 && !(time > previous)) {
          fail(
            'motion.invalid_times',
            'Compressed track times must be strictly increasing',
            fieldPath: '$fieldPath.times[$k]',
          );
        }
        previous = time;
        times[k] = time;
      }
      final valueCount = keyCount * expectedStride;
      final bytesPerValue = switch (quantMode) {
        _quantF64 => 8,
        _quantU16 => 2,
        _ => 4,
      };
      if (valueCount * bytesPerValue > reader.remaining) {
        fail(
          'motion.truncated',
          'Compressed track values extend past the end of the body',
          fieldPath: '$fieldPath.values',
        );
      }
      Float64List? values64;
      Uint16List? codes16;
      Uint32List? codes32;
      switch (quantMode) {
        case _quantF64:
          values64 = Float64List(valueCount);
          for (var v = 0; v < valueCount; v++) {
            final value = reader.readF64('$fieldPath.values[$v]');
            if (!value.isFinite) {
              fail(
                'motion.non_finite',
                'Compressed track value must be finite',
                fieldPath: '$fieldPath.values[$v]',
              );
            }
            values64[v] = value;
          }
        case _quantU16:
          codes16 = reader.readUint16List(valueCount, '$fieldPath.values');
        case _quantU32:
          codes32 = reader.readUint32List(valueCount, '$fieldPath.values');
      }
      tracks.add(
        _BodyTrack(
          jointIndex: jointIndex,
          channel: channel,
          interpolation: interpolation,
          quantMode: quantMode,
          times: times,
          bounds: bounds,
          values64: values64,
          codes16: codes16,
          codes32: codes32,
        ),
      );
    }
    if (reader.remaining != 0) {
      fail(
        'motion.invalid_range',
        'Compressed body has ${reader.remaining} trailing byte(s)',
        fieldPath: r'$.compressed',
      );
    }
    return CompressedClipBody._(
      clipId: clipId,
      skeletonFingerprint: fingerprint,
      duration: duration,
      tracks: tracks,
    );
  }

  /// Materializes dequantized pose tracks validated against [skeleton].
  List<MotionTrack> decodeTracks(
    SkeletonDefinition skeleton, {
    String? resourceId,
  }) {
    final id = resourceId ?? clipId;
    if (skeletonFingerprint != skeleton.fingerprint) {
      throwMotionFormatError(
        'motion.fingerprint_mismatch',
        'Compressed clip rig fingerprint "$skeletonFingerprint" does not match '
            'skeleton fingerprint "${skeleton.fingerprint}"',
        resourceId: id,
      );
    }
    final tracks = <MotionTrack>[];
    for (var i = 0; i < _tracks.length; i++) {
      final track = _tracks[i];
      if (track.jointIndex >= skeleton.jointCount) {
        throwMotionFormatError(
          'motion.invalid_joint_index',
          'Compressed track jointIndex ${track.jointIndex} is out of range for '
              '${skeleton.jointCount} joints',
          resourceId: id,
          fieldPath: '\$.tracks[$i].jointIndex',
        );
      }
      tracks.add(_materializeTrack(track));
    }
    return tracks;
  }

  /// Structural summary for `MotionClipCodec.inspect` (no skeleton required).
  List<Map<String, Object?>> describeTracks() {
    return <Map<String, Object?>>[
      for (final track in _tracks)
        <String, Object?>{
          'jointIndex': track.jointIndex,
          'channel': _channelName(track.channel),
          'interpolation': _interpolationName(track.interpolation),
          'keys': track.keyCount,
          'components': track.componentCount,
          'storage': track.storageName,
          'precisionBits': track.precisionBits,
        },
    ];
  }

  Map<String, Object?> inspectSummary() {
    return <String, Object?>{
      'clipId': clipId,
      'skeletonFingerprint': skeletonFingerprint,
      'duration': duration,
      'trackCount': trackCount,
      'quantizedTrackCount': quantizedTrackCount,
      'f64TrackCount': f64TrackCount,
    };
  }
}

MotionTrack _materializeTrack(_BodyTrack track) {
  final times = Float64List.fromList(track.times);
  final valueCount = track.keyCount * track.valueStride;
  final values = Float64List(valueCount);
  if (track.quantMode == _quantF64) {
    values.setAll(0, track.values64!);
  } else {
    for (var key = 0; key < track.keyCount; key++) {
      for (var index = 0; index < track.valueStride; index++) {
        values[key * track.valueStride + index] = track.flatValue(key, index);
      }
    }
    if (track.channel == MotionChannel.rotation) {
      for (var key = 0; key < track.keyCount; key++) {
        final offset = key * track.valueStride;
        quatNormalizeInto(values, offset, values, offset);
      }
    }
  }
  return MotionTrack(
    jointIndex: track.jointIndex,
    channel: track.channel,
    interpolation: track.interpolation,
    times: times.asUnmodifiableView(),
    values: values.asUnmodifiableView(),
  );
}

bool _isPrintableId(String value, int maxLength) {
  if (value.isEmpty || value.length > maxLength) return false;
  for (final code in value.codeUnits) {
    if (code < 0x20 || code == 0x7f) return false;
  }
  return true;
}

final class _BodyReader {
  _BodyReader(this.bytes) : view = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final ByteData view;
  int offset = 0;

  int get remaining => bytes.length - offset;

  Never _fail(String code, String message, String fieldPath) {
    throwMotionFormatError(code, message, fieldPath: fieldPath);
  }

  void _require(int count, String fieldPath) {
    if (count < 0 || count > remaining) {
      _fail(
        'motion.truncated',
        'Compressed body ended after $offset of ${bytes.length} byte(s)',
        fieldPath,
      );
    }
  }

  int readU8(String fieldPath) {
    _require(1, fieldPath);
    return bytes[offset++];
  }

  int readU16(String fieldPath) {
    _require(2, fieldPath);
    final value = view.getUint16(offset, Endian.little);
    offset += 2;
    return value;
  }

  int readU32(String fieldPath) {
    _require(4, fieldPath);
    final value = view.getUint32(offset, Endian.little);
    offset += 4;
    return value;
  }

  double readF64(String fieldPath) {
    _require(8, fieldPath);
    final value = view.getFloat64(offset, Endian.little);
    offset += 8;
    return value;
  }

  Uint8List readBytes(int count, String fieldPath) {
    _require(count, fieldPath);
    final slice = Uint8List.sublistView(bytes, offset, offset + count);
    offset += count;
    return slice;
  }

  String readUtf8(int count, String fieldPath) {
    final slice = readBytes(count, fieldPath);
    try {
      return utf8.decode(slice, allowMalformed: false);
    } on FormatException {
      _fail(
        'motion.invalid_utf8',
        'Compressed body string is not UTF-8',
        fieldPath,
      );
    }
  }

  Uint16List readUint16List(int count, String fieldPath) {
    final byteCount = count * 2;
    _require(byteCount, fieldPath);
    final out = Uint16List(count);
    for (var i = 0; i < count; i++) {
      out[i] = view.getUint16(offset + i * 2, Endian.little);
    }
    offset += byteCount;
    return out;
  }

  Uint32List readUint32List(int count, String fieldPath) {
    final byteCount = count * 4;
    _require(byteCount, fieldPath);
    final out = Uint32List(count);
    for (var i = 0; i < count; i++) {
      out[i] = view.getUint32(offset + i * 4, Endian.little);
    }
    offset += byteCount;
    return out;
  }
}

final class _BodyWriter {
  final BytesBuilder _builder = BytesBuilder(copy: false);
  final Uint8List _scratch = Uint8List(8);
  late final ByteData _scratchView = ByteData.sublistView(_scratch);

  void addU8(int value) {
    _builder.addByte(value & 0xff);
  }

  void addU16(int value) {
    _scratchView.setUint16(0, value, Endian.little);
    _builder.add(Uint8List.fromList(_scratch.sublist(0, 2)));
  }

  void addU32(int value) {
    _scratchView.setUint32(0, value, Endian.little);
    _builder.add(Uint8List.fromList(_scratch.sublist(0, 4)));
  }

  void addF64(double value) {
    _scratchView.setFloat64(0, value, Endian.little);
    _builder.add(Uint8List.fromList(_scratch));
  }

  void addBytes(List<int> value) {
    _builder.add(value);
  }

  void addF64List(Float64List values) {
    final out = Uint8List(values.length * 8);
    final view = ByteData.sublistView(out);
    for (var i = 0; i < values.length; i++) {
      view.setFloat64(i * 8, values[i], Endian.little);
    }
    _builder.add(out);
  }

  void addUint16List(Uint16List values) {
    final out = Uint8List(values.length * 2);
    final view = ByteData.sublistView(out);
    for (var i = 0; i < values.length; i++) {
      view.setUint16(i * 2, values[i], Endian.little);
    }
    _builder.add(out);
  }

  void addUint32List(Uint32List values) {
    final out = Uint8List(values.length * 4);
    final view = ByteData.sublistView(out);
    for (var i = 0; i < values.length; i++) {
      view.setUint32(i * 4, values[i], Endian.little);
    }
    _builder.add(out);
  }

  Uint8List takeBytes() => _builder.takeBytes();
}

Uint8List _encodeBodyBytes({
  required String clipId,
  required String skeletonFingerprint,
  required double duration,
  required List<_BodyTrack> tracks,
}) {
  final writer = _BodyWriter();
  writer.addBytes(_bodyMagic);
  writer.addU16(_bodyVersion);
  writer.addU16(0);
  writer.addF64(duration);
  final fingerprintBytes = utf8.encode(skeletonFingerprint);
  final clipIdBytes = utf8.encode(clipId);
  writer.addU32(fingerprintBytes.length);
  writer.addU32(clipIdBytes.length);
  writer.addU32(tracks.length);
  writer.addU32(0);
  writer.addBytes(fingerprintBytes);
  writer.addBytes(clipIdBytes);
  for (final track in tracks) {
    writer.addU32(track.jointIndex);
    writer.addU8(_channelCode(track.channel));
    writer.addU8(_interpolationCode(track.interpolation));
    writer.addU8(track.quantMode);
    writer.addU8(0);
    writer.addU32(track.keyCount);
    writer.addU32(track.valueStride);
    if (track.quantMode != _quantF64) {
      writer.addF64List(track.bounds!);
    }
    writer.addF64List(track.times);
    switch (track.quantMode) {
      case _quantF64:
        writer.addF64List(track.values64!);
      case _quantU16:
        writer.addUint16List(track.codes16!);
      case _quantU32:
        writer.addUint32List(track.codes32!);
    }
  }
  return writer.takeBytes();
}

const int _envelopeMeta = 1;
const int _envelopeTracks = 2;
const int _envelopeCurves = 3;
const int _envelopeMarkers = 4;
const int _envelopeContacts = 5;
const int _envelopeRoot = 6;
const int _envelopeStrings = 7;
const int _envelopeData = 8;
const int _envelopeCompressed = 9;
const int _optionalSectionBit = 0x80000000;

final class _EnvelopeSection {
  const _EnvelopeSection({
    required this.id,
    required this.codec,
    required this.offset,
    required this.length,
    required this.count,
    required this.stride,
  });

  final int id;
  final int codec;
  final int offset;
  final int length;
  final int count;
  final int stride;
}

String _envelopeSectionName(int id) => switch (id) {
  _envelopeMeta => 'META',
  _envelopeTracks => 'TRACKS',
  _envelopeCurves => 'CURVES',
  _envelopeMarkers => 'MARKERS',
  _envelopeContacts => 'CONTACTS',
  _envelopeRoot => 'ROOT',
  _envelopeStrings => 'STRINGS',
  _envelopeData => 'DATA',
  _envelopeCompressed => 'COMPRESSED',
  _ => 'section',
};

int _envelopeExpectedStride(int id) => switch (id) {
  _envelopeTracks => motionClipTrackRecordBytes,
  _envelopeCurves => motionClipCurveRecordBytes,
  _envelopeMarkers => motionClipMarkerRecordBytes,
  _envelopeContacts => motionClipContactRecordBytes,
  _envelopeRoot => motionClipRootRecordBytes,
  _ => 0,
};

void _validateEnvelopeRecordSection(
  _EnvelopeSection section, {
  required int limit,
  required int recordBytes,
  required String name,
}) {
  if (section.count > limit) {
    throwMotionFormatError(
      'motion.unsafe_size',
      '$name section declares ${section.count} records; limit is $limit',
      fieldPath: '\$.sections.${section.id}',
    );
  }
  if (section.length != section.count * recordBytes) {
    throwMotionFormatError(
      'motion.invalid_descriptor',
      '$name section length ${section.length} does not match '
          '${section.count} * $recordBytes',
      fieldPath: '\$.sections.${section.id}',
    );
  }
}

bool _hasControlCharacter(String value) {
  for (final unit in value.codeUnits) {
    if (unit < 0x20 || unit == 0x7f) return true;
  }
  return false;
}

Map<String, Object?> _envelopeStringKeyedMap(Object? raw, String fieldPath) {
  if (raw is! Map) {
    throwMotionFormatError(
      'motion.invalid_metadata',
      'Expected a JSON object',
      fieldPath: fieldPath,
    );
  }
  final out = <String, Object?>{};
  for (final entry in raw.entries) {
    if (entry.key is! String) {
      throwMotionFormatError(
        'motion.invalid_metadata',
        'JSON object keys must be strings',
        fieldPath: fieldPath,
      );
    }
    out[entry.key as String] = entry.value;
  }
  return out;
}

String _envelopeRequiredMetaString(
  Map<String, Object?> meta,
  String key, {
  required bool allowEmpty,
  required int maxLength,
}) {
  final value = meta[key];
  if (value is! String || (!allowEmpty && value.isEmpty)) {
    throwMotionFormatError(
      'motion.invalid_metadata',
      'META.$key must be a non-empty string',
      fieldPath: '\$.meta.$key',
    );
  }
  if (value.length > maxLength || _hasControlCharacter(value)) {
    throwMotionFormatError(
      'motion.invalid_metadata',
      'META.$key must be a printable string of at most $maxLength characters',
      fieldPath: '\$.meta.$key',
    );
  }
  return value;
}

void _rejectEnvelopeRequiredExtensions(Object? raw) {
  if (raw == null) return;
  if (raw is! List) {
    throwMotionFormatError(
      'motion.invalid_metadata',
      'requiredExtensions must be a list of strings',
      fieldPath: r'$.meta.requiredExtensions',
    );
  }
  // v1.0/codec-2 supports no required extensions, so any valid entry is
  // rejected immediately (matching MotionClipCodec's parser).
  if (raw.isEmpty) return;
  final extension = raw[0];
  if (extension is! String || extension.isEmpty) {
    throwMotionFormatError(
      'motion.invalid_metadata',
      'requiredExtensions entries must be non-empty strings',
      fieldPath: r'$.meta.requiredExtensions[0]',
    );
  }
  throwMotionFormatError(
    'motion.unsupported_required_extension',
    'Clip requires unsupported extension "$extension"',
    fieldPath: r'$.meta.requiredExtensions[0]',
    remediation: 'Upgrade the reader or re-export without this extension.',
  );
}

void _validateEnvelopeUnits(Object? raw) {
  final map = _envelopeStringKeyedMap(raw, r'$.meta.units');
  validateMotionJsonValue(map, fieldPath: r'$.meta.units');
  if (map['time'] != 'seconds' ||
      map['length'] != 'metres' ||
      map['angle'] != 'radians') {
    throwMotionFormatError(
      'motion.invalid_metadata',
      'Only canonical units (seconds, metres, radians) are supported',
      fieldPath: r'$.meta.units',
    );
  }
}

Map<String, Object?> _parseEnvelopeSourceTimebase(Object? raw) {
  final map = _envelopeStringKeyedMap(raw, r'$.meta.sourceTimebase');
  validateMotionJsonValue(map, fieldPath: r'$.meta.sourceTimebase');
  final kind = map['kind'];
  if (kind is! String ||
      (kind != 'seconds' && kind != 'frames' && kind != 'ticks')) {
    throwMotionFormatError(
      'motion.invalid_metadata',
      'sourceTimebase.kind must be "seconds", "frames" or "ticks"',
      fieldPath: r'$.meta.sourceTimebase.kind',
    );
  }
  if (kind == 'frames') {
    final fps = map['fps'];
    if (fps is! num || !fps.isFinite || fps <= 0) {
      throwMotionFormatError(
        'motion.invalid_metadata',
        'Frame timebases require a positive finite fps',
        fieldPath: r'$.meta.sourceTimebase.fps',
      );
    }
  }
  if (kind == 'ticks') {
    final ticks = map['ticksPerSecond'];
    if (ticks is! num || !ticks.isFinite || ticks <= 0) {
      throwMotionFormatError(
        'motion.invalid_metadata',
        'Tick timebases require a positive finite ticksPerSecond',
        fieldPath: r'$.meta.sourceTimebase.ticksPerSecond',
      );
    }
  }
  return map;
}

bool _looksLikeEnvelopePlatformPath(String value) {
  if (value.isEmpty) return false;
  if (value.startsWith('/') || value.startsWith('\\')) return true;
  if (value.length >= 2 &&
      value.codeUnitAt(1) == 0x3a &&
      ((value.codeUnitAt(0) >= 0x41 && value.codeUnitAt(0) <= 0x5a) ||
          (value.codeUnitAt(0) >= 0x61 && value.codeUnitAt(0) <= 0x7a))) {
    return true;
  }
  return value.contains('\\');
}

void _validateEnvelopeReferenceValue(Object? value, String fieldPath) {
  if (value is String) {
    if (_looksLikeEnvelopePlatformPath(value)) {
      throwMotionFormatError(
        'motion.invalid_path',
        'Metadata reference "${value.replaceAll('\n', ' ')}" must be a '
            'relative platform-neutral reference',
        fieldPath: fieldPath,
        remediation: 'Reference manifest-relative paths or content hashes.',
      );
    }
    return;
  }
  if (value is List) {
    for (var i = 0; i < value.length; i++) {
      _validateEnvelopeReferenceValue(value[i], '$fieldPath[$i]');
    }
    return;
  }
  if (value is Map) {
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is! String || _hasControlCharacter(key)) {
        throwMotionFormatError(
          'motion.invalid_metadata',
          'Metadata reference object keys must be printable strings',
          fieldPath: fieldPath,
        );
      }
      _validateEnvelopeReferenceValue(entry.value, '$fieldPath.$key');
    }
  }
}

Map<String, Object?> _parseEnvelopeMetadataReferences(Object? raw) {
  if (raw == null) return const <String, Object?>{};
  final map = _envelopeStringKeyedMap(raw, r'$.meta.metadataReferences');
  validateMotionJsonValue(map, fieldPath: r'$.meta.metadataReferences');
  for (final entry in map.entries) {
    if (entry.key.isEmpty || _hasControlCharacter(entry.key)) {
      throwMotionFormatError(
        'motion.invalid_metadata',
        'Metadata reference names must be non-empty printable strings',
        fieldPath: '\$.meta.metadataReferences.${entry.key}',
      );
    }
    _validateEnvelopeReferenceValue(
      entry.value,
      '\$.meta.metadataReferences.${entry.key}',
    );
  }
  return map;
}

Map<String, Object?> _parseEnvelopeMetadata(Object? raw) {
  if (raw == null) return const <String, Object?>{};
  final map = _envelopeStringKeyedMap(raw, r'$.meta.metadata');
  validateMotionJsonValue(map, fieldPath: r'$.meta.metadata');
  return map;
}

void _validateEnvelopeMetaConsistency(
  Map<String, Object?> metadata,
  String rootPolicy,
  Map<String, Object?> sourceTimebase,
  Map<String, Object?> metadataReferences,
) {
  if (metadata.containsKey('rootPolicy')) {
    final value = metadata['rootPolicy'];
    if (value is! String || value != rootPolicy) {
      throwMotionFormatError(
        'motion.invalid_metadata',
        'metadata.rootPolicy must match META rootPolicy',
        fieldPath: r'$.meta.metadata.rootPolicy',
      );
    }
  }
  if (metadata.containsKey('sourceTimebase')) {
    final value = metadata['sourceTimebase'];
    if (canonicalMotionJsonEncode(
          value,
          fieldPath: r'$.meta.metadata.sourceTimebase',
        ) !=
        canonicalMotionJsonEncode(sourceTimebase)) {
      throwMotionFormatError(
        'motion.invalid_metadata',
        'metadata.sourceTimebase must match META sourceTimebase',
        fieldPath: r'$.meta.metadata.sourceTimebase',
      );
    }
  }
  if (metadata.containsKey('metadataReferences')) {
    final value = metadata['metadataReferences'];
    if (canonicalMotionJsonEncode(
          value,
          fieldPath: r'$.meta.metadata.metadataReferences',
        ) !=
        canonicalMotionJsonEncode(metadataReferences)) {
      throwMotionFormatError(
        'motion.invalid_metadata',
        'metadata.metadataReferences must match META metadataReferences',
        fieldPath: r'$.meta.metadata.metadataReferences',
      );
    }
  }
}

/// Parses and validates a codec 2 payload envelope with the same header,
/// section-table, META/body consistency and TRACKS-emptiness rules as
/// `MotionClipCodec.decode`, then returns the parsed compressed body.
///
/// The direct decoder does not need curve/marker/contact payloads, but it must
/// reject any envelope/META/body inconsistency that full decoding rejects:
/// content ID, version, limits, section ranges/overlaps, required sections,
/// per-section codec/stride/count checks, TRACKS empty requirement, META
/// required fields/consistency and body clip id/fingerprint/duration equality.
CompressedClipBody _parseCompressedEnvelope(Uint8List payload) {
  if (payload.length > motionMaxPayloadBytes) {
    throwMotionFormatError(
      'motion.unsafe_size',
      'Clip payload is ${payload.length} bytes; limit is '
          '$motionMaxPayloadBytes',
      fieldPath: r'$',
    );
  }
  if (payload.length < motionClipHeaderBytes) {
    throwMotionFormatError(
      'motion.truncated',
      'Clip payload is ${payload.length} bytes; header requires '
          '$motionClipHeaderBytes',
      fieldPath: r'$',
    );
  }
  const magic = <int>[0x53, 0x4c, 0x4d, 0x4f, 0x54, 0x49, 0x4f, 0x4e];
  for (var i = 0; i < magic.length; i++) {
    if (payload[i] != magic[i]) {
      throwMotionFormatError(
        'motion.bad_magic',
        'Clip payload magic does not match ASCII "SLMOTION"',
        fieldPath: r'$.magic',
      );
    }
  }
  final view = ByteData.sublistView(payload);
  final major = view.getUint16(8, Endian.little);
  final minor = view.getUint16(10, Endian.little);
  if (major != 1 || minor > 0) {
    throwMotionFormatError(
      'motion.unsupported_version',
      'Unsupported clip format version $major.$minor',
      fieldPath: r'$.version',
    );
  }
  if (view.getUint32(12, Endian.little) != motionClipHeaderBytes) {
    throwMotionFormatError(
      'motion.invalid_header',
      'headerBytes must be $motionClipHeaderBytes',
      fieldPath: r'$.headerBytes',
    );
  }
  final flags = view.getUint32(16, Endian.little);
  if ((flags & ~1) != 0) {
    throwMotionFormatError(
      'motion.unsupported_required_feature',
      'Unsupported required clip flags 0x${flags.toRadixString(16)}',
      fieldPath: r'$.flags',
    );
  }
  final rootFlag = (flags & 1) != 0;
  final totalLow = view.getUint32(20, Endian.little);
  final totalHigh = view.getUint32(24, Endian.little);
  if (totalHigh != 0 || totalLow > motionMaxPayloadBytes) {
    throwMotionFormatError(
      'motion.unsafe_size',
      'Declared clip length exceeds the $motionMaxPayloadBytes byte limit',
      fieldPath: r'$.totalLength',
    );
  }
  if (totalLow > payload.length) {
    throwMotionFormatError(
      'motion.truncated',
      'Clip declares $totalLow bytes but only ${payload.length} are present',
      fieldPath: r'$.totalLength',
    );
  }
  if (totalLow < payload.length) {
    throwMotionFormatError(
      'motion.invalid_range',
      'Clip declares $totalLow bytes but ${payload.length} were supplied',
      fieldPath: r'$.totalLength',
    );
  }
  final sectionCount = view.getUint32(28, Endian.little);
  if (sectionCount == 0 || sectionCount > motionMaxSectionCount) {
    throwMotionFormatError(
      'motion.invalid_header',
      'sectionCount $sectionCount is outside 1..$motionMaxSectionCount',
      fieldPath: r'$.sectionCount',
    );
  }
  final tableOffset = view.getUint32(32, Endian.little);
  final tableBytes = view.getUint32(36, Endian.little);
  if (tableOffset != motionClipHeaderBytes ||
      tableBytes != sectionCount * motionClipSectionDescriptorBytes) {
    throwMotionFormatError(
      'motion.invalid_header',
      'Section table must start at $motionClipHeaderBytes with '
          '$motionClipSectionDescriptorBytes bytes per section',
      fieldPath: r'$.sectionTable',
    );
  }
  final tableEnd = tableOffset + tableBytes;
  if (tableEnd > totalLow) {
    throwMotionFormatError(
      'motion.invalid_range',
      'Section table ends at $tableEnd beyond payload length $totalLow',
      fieldPath: r'$.sectionTable',
    );
  }
  final storedContentId = motionHex(payload.sublist(40, 72));
  final computedContentId = motionSha256HexWithZeroedRange(payload, 40, 32);
  if (storedContentId != computedContentId) {
    throwMotionFormatError(
      'motion.checksum_mismatch',
      'Clip content ID mismatch: header $storedContentId, computed '
          '$computedContentId',
      fieldPath: r'$.contentId',
      remediation:
          'The payload is corrupted or was modified without '
          'resealing its content ID.',
    );
  }

  final allSections = <_EnvelopeSection>[];
  final sections = <int, _EnvelopeSection>{};
  for (var i = 0; i < sectionCount; i++) {
    final base = tableOffset + i * motionClipSectionDescriptorBytes;
    final id = view.getUint32(base, Endian.little);
    final codec = view.getUint32(base + 4, Endian.little);
    final sectionFlags = view.getUint32(base + 8, Endian.little);
    final offset = view.getUint32(base + 12, Endian.little);
    final length = view.getUint32(base + 16, Endian.little);
    final count = view.getUint32(base + 20, Endian.little);
    final stride = view.getUint32(base + 24, Endian.little);
    final reserved = view.getUint32(base + 28, Endian.little);
    if (sectionFlags != 0 || reserved != 0) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Section descriptor flags and reserved fields must be zero',
        fieldPath: '\$.sections[$i]',
      );
    }
    if (offset < tableEnd ||
        offset > totalLow ||
        (offset & 7) != 0 ||
        length > totalLow - offset) {
      throwMotionFormatError(
        'motion.invalid_range',
        'Section $id range [$offset, +$length) is outside the payload or '
            'misaligned',
        fieldPath: '\$.sections[$i]',
      );
    }
    final known = id >= _envelopeMeta && id <= _envelopeCompressed;
    if (!known) {
      if ((id & _optionalSectionBit) == 0) {
        throwMotionFormatError(
          'motion.unsupported_required_feature',
          'Unknown required section id $id',
          fieldPath: '\$.sections[$i]',
          remediation: 'Upgrade the reader or remove the required section.',
        );
      }
      allSections.add(
        _EnvelopeSection(
          id: id,
          codec: codec,
          offset: offset,
          length: length,
          count: count,
          stride: stride,
        ),
      );
      continue;
    }
    if (sections.containsKey(id)) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Duplicate section id $id',
        fieldPath: '\$.sections[$i]',
      );
    }
    final expectedCodec = id == _envelopeCompressed ? 2 : 1;
    if (codec != expectedCodec) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Unsupported codec $codec for section ${_envelopeSectionName(id)}',
        fieldPath: '\$.sections[$i].codec',
      );
    }
    final expectedStride = _envelopeExpectedStride(id);
    if (stride != expectedStride) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Section ${_envelopeSectionName(id)} stride $stride must be '
            '$expectedStride',
        fieldPath: '\$.sections[$i].stride',
      );
    }
    final info = _EnvelopeSection(
      id: id,
      codec: codec,
      offset: offset,
      length: length,
      count: count,
      stride: stride,
    );
    switch (id) {
      case _envelopeMeta:
        if (count != 1 || length == 0 || length > motionMaxMetadataBytes) {
          throwMotionFormatError(
            'motion.invalid_descriptor',
            'META section count/length are invalid',
            fieldPath: '\$.sections[$i]',
          );
        }
      case _envelopeTracks:
        _validateEnvelopeRecordSection(
          info,
          limit: motionMaxTrackRecords,
          recordBytes: motionClipTrackRecordBytes,
          name: 'TRACKS',
        );
      case _envelopeCurves:
        _validateEnvelopeRecordSection(
          info,
          limit: motionMaxCurveRecords,
          recordBytes: motionClipCurveRecordBytes,
          name: 'CURVES',
        );
      case _envelopeMarkers:
        _validateEnvelopeRecordSection(
          info,
          limit: motionMaxMarkerRecords,
          recordBytes: motionClipMarkerRecordBytes,
          name: 'MARKERS',
        );
      case _envelopeContacts:
        _validateEnvelopeRecordSection(
          info,
          limit: motionMaxContactRecords,
          recordBytes: motionClipContactRecordBytes,
          name: 'CONTACTS',
        );
      case _envelopeRoot:
        if (count > 1 ||
            length != count * motionClipRootRecordBytes ||
            (count == 1) != rootFlag) {
          throwMotionFormatError(
            'motion.invalid_descriptor',
            'ROOT section count/flags are inconsistent',
            fieldPath: '\$.sections[$i]',
          );
        }
      case _envelopeStrings:
        if (count != length || length > motionMaxMetadataBytes) {
          throwMotionFormatError(
            'motion.invalid_descriptor',
            'STRINGS section count/length are invalid',
            fieldPath: '\$.sections[$i]',
          );
        }
      case _envelopeData:
        if ((length & 7) != 0 || count != length ~/ 8) {
          throwMotionFormatError(
            'motion.invalid_descriptor',
            'DATA section must contain f64 elements and count == length / 8',
            fieldPath: '\$.sections[$i]',
          );
        }
      case _envelopeCompressed:
        if (count != length || length < 32 || length > motionMaxPayloadBytes) {
          throwMotionFormatError(
            'motion.invalid_descriptor',
            'COMPRESSED section count must equal its byte length and be at '
                'least 32 bytes',
            fieldPath: '\$.sections[$i]',
          );
        }
    }
    sections[id] = info;
    allSections.add(info);
  }
  for (var id = _envelopeMeta; id <= _envelopeData; id++) {
    if (!sections.containsKey(id)) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Missing required section ${_envelopeSectionName(id)}',
        fieldPath: r'$.sections',
      );
    }
  }
  final nonEmpty = allSections.where((section) => section.length > 0).toList()
    ..sort((a, b) => a.offset.compareTo(b.offset));
  for (var i = 1; i < nonEmpty.length; i++) {
    if (nonEmpty[i].offset < nonEmpty[i - 1].offset + nonEmpty[i - 1].length) {
      throwMotionFormatError(
        'motion.invalid_range',
        'Sections overlap at offset ${nonEmpty[i].offset}',
        fieldPath: r'$.sections',
      );
    }
  }

  final metaSection = sections[_envelopeMeta]!;
  final metaBytes = Uint8List.sublistView(
    payload,
    metaSection.offset,
    metaSection.offset + metaSection.length,
  );
  final String metaText;
  try {
    metaText = utf8.decode(metaBytes, allowMalformed: false);
  } on FormatException {
    throwMotionFormatError(
      'motion.invalid_utf8',
      'META section is not valid UTF-8',
      fieldPath: r'$.meta',
    );
  }
  final decodedMeta = decodeMotionJsonString(
    metaText,
    code: 'motion.invalid_json',
    fieldPath: r'$.meta',
  );
  final meta = _envelopeStringKeyedMap(decodedMeta, r'$.meta');
  if (meta.containsKey('requiredExtensions')) {
    _rejectEnvelopeRequiredExtensions(meta['requiredExtensions']);
  }
  final metaId = _envelopeRequiredMetaString(
    meta,
    'id',
    allowEmpty: false,
    maxLength: motionMaxClipIdLength,
  );
  final metaFingerprint = _envelopeRequiredMetaString(
    meta,
    'skeletonFingerprint',
    allowEmpty: false,
    maxLength: motionMaxFingerprintLength,
  );
  final rawDuration = meta['duration'];
  if (rawDuration is! num) {
    throwMotionFormatError(
      'motion.invalid_metadata',
      'META duration must be a number',
      fieldPath: r'$.meta.duration',
    );
  }
  final metaDuration = rawDuration.toDouble();
  if (!metaDuration.isFinite || metaDuration < 0) {
    throwMotionFormatError(
      'motion.non_finite',
      'META duration must be finite and non-negative',
      fieldPath: r'$.meta.duration',
    );
  }
  _validateEnvelopeUnits(meta['units']);
  final sourceTimebase = _parseEnvelopeSourceTimebase(meta['sourceTimebase']);
  final rootPolicy = _envelopeRequiredMetaString(
    meta,
    'rootPolicy',
    allowEmpty: false,
    maxLength: motionMaxClipIdLength,
  );
  if (rootPolicy != 'inPlace' && rootPolicy != 'rootTrack') {
    throwMotionFormatError(
      'motion.invalid_root_policy',
      'META rootPolicy must be "inPlace" or "rootTrack"',
      fieldPath: r'$.meta.rootPolicy',
    );
  }
  final metadataReferences = _parseEnvelopeMetadataReferences(
    meta['metadataReferences'],
  );
  final metadata = _parseEnvelopeMetadata(meta['metadata']);
  _validateEnvelopeMetaConsistency(
    metadata,
    rootPolicy,
    sourceTimebase,
    metadataReferences,
  );
  final hasRoot = sections[_envelopeRoot]!.count == 1;
  if (hasRoot && rootPolicy != 'rootTrack') {
    throwMotionFormatError(
      'motion.invalid_root_policy',
      'ROOT section present but rootPolicy is "$rootPolicy"',
      fieldPath: r'$.meta.rootPolicy',
    );
  }
  if (!hasRoot && rootPolicy != 'inPlace') {
    throwMotionFormatError(
      'motion.invalid_root_policy',
      'ROOT section missing but rootPolicy is "$rootPolicy"',
      fieldPath: r'$.meta.rootPolicy',
    );
  }

  final compressed = sections[_envelopeCompressed];
  if (compressed == null) {
    throwMotionFormatError(
      'motion.not_compressed',
      'Payload has no codec 2 COMPRESSED section',
      fieldPath: r'$.sections',
    );
  }
  if (sections[_envelopeTracks]!.count != 0) {
    throwMotionFormatError(
      'motion.invalid_descriptor',
      'TRACKS section must be empty when a COMPRESSED section is present',
      fieldPath: r'$.sections',
      resourceId: metaId,
    );
  }
  final bodyBytes = Uint8List.sublistView(
    payload,
    compressed.offset,
    compressed.offset + compressed.length,
  );
  final body = CompressedClipBody.parse(bodyBytes, resourceId: metaId);
  if (body.clipId != metaId ||
      body.skeletonFingerprint != metaFingerprint ||
      body.duration != metaDuration) {
    throwMotionFormatError(
      'motion.invalid_field',
      'COMPRESSED body metadata does not match META clip id, fingerprint or '
          'duration',
      fieldPath: r'$.sections.COMPRESSED',
      resourceId: metaId,
    );
  }
  return body;
}

/// Direct-to-pose decoder for codec 2 compressed motion payloads.
///
/// Construction validates the payload envelope, content ID, section table,
/// META/body metadata consistency, empty TRACKS requirement, compressed body
/// and skeleton fingerprint once. [sampleInto] writes one local-space pose directly
/// into the caller's [PoseBuffer] slots with a bounded seek cost: one binary
/// search per compressed track (`O(tracks * log keys)`), no full-clip expansion
/// and no per-sample allocation. Times follow [ClipSampler.sampleAt] wrapping
/// rules.
final class CompressedClipDecoder {
  factory CompressedClipDecoder(
    Uint8List payload, {
    required SkeletonDefinition skeleton,
  }) {
    final body = _parseCompressedEnvelope(payload);
    if (body.skeletonFingerprint != skeleton.fingerprint) {
      throwMotionFormatError(
        'motion.fingerprint_mismatch',
        'Compressed clip rig fingerprint "${body.skeletonFingerprint}" does '
            'not match skeleton fingerprint "${skeleton.fingerprint}"',
        resourceId: body.clipId,
      );
    }
    for (final track in body._tracks) {
      if (track.jointIndex >= skeleton.jointCount) {
        throwMotionFormatError(
          'motion.invalid_joint_index',
          'Compressed track jointIndex ${track.jointIndex} is out of range for '
              '${skeleton.jointCount} joints',
          resourceId: body.clipId,
        );
      }
    }
    return CompressedClipDecoder._(body, skeleton);
  }

  CompressedClipDecoder._(this._body, this.skeleton);

  final CompressedClipBody _body;
  final SkeletonDefinition skeleton;
  final Float64List _q0 = Float64List(4);
  final Float64List _q1 = Float64List(4);
  final Float64List _qOut = Float64List(4);
  final Float64List _hermite = Float64List(4);
  int _binarySearches = 0;

  String get clipId => _body.clipId;
  double get duration => _body.duration;
  String get skeletonFingerprint => _body.skeletonFingerprint;
  int get trackCount => _body.trackCount;
  CompressedClipBody get body => _body;

  /// Number of key-locator binary searches performed by [sampleInto].
  int get binarySearchCount => _binarySearches;

  /// Dequantizes the compressed tracks into standard [MotionTrack]s.
  List<MotionTrack> decodeTracks() => _body.decodeTracks(skeleton);

  double _resolveTime(double time) {
    final duration = _body.duration;
    if (duration == 0) return 0;
    if (time >= 0 && time <= duration) return time == 0 ? 0 : time;
    var wrapped = time % duration;
    if (wrapped < 0) wrapped += duration;
    if (wrapped >= duration) wrapped = 0;
    return wrapped == 0 ? 0 : wrapped;
  }

  /// Samples the compressed clip at [time] into [output].
  void sampleInto(PoseBuffer output, double time) {
    if (!time.isFinite) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _samplerStage,
          code: 'sampler.invalid_time',
          severity: DiagnosticSeverity.error,
          message: 'localTime must be finite, got $time.',
          fieldPath: 'localTime',
        ),
      ], message: 'Invalid localTime.');
    }
    if (output.skeleton.fingerprint != _body.skeletonFingerprint) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _samplerStage,
          code: 'sampler.skeleton_mismatch',
          severity: DiagnosticSeverity.error,
          message:
              'Compressed clip "${_body.clipId}" targets skeleton '
              '"${_body.skeletonFingerprint}" but the PoseBuffer uses '
              '"${output.skeleton.fingerprint}".',
          resourceId: _body.clipId,
        ),
      ], message: 'Skeleton mismatch for compressed clip.');
    }
    final resolved = _resolveTime(time);
    output.resetToReference();
    for (final track in _body._tracks) {
      _sampleTrack(track, output, resolved);
    }
  }

  int _locateKey(Float64List times, double time) {
    _binarySearches++;
    final n = times.length;
    if (n == 1) return time >= times[0] ? 0 : -1;
    if (time < times[0]) return -1;
    if (time == times[0]) return 0;
    if (time >= times[n - 1]) return n - 1;
    var lo = 0;
    var hi = n - 1;
    var result = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (times[mid] <= time) {
        result = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return result;
  }

  void _sampleTrack(_BodyTrack track, PoseBuffer output, double time) {
    final times = track.times;
    final n = times.length;
    if (track.interpolation == MotionInterpolation.constant || n == 1) {
      _writeKey(track, 0, output);
      return;
    }
    final k = _locateKey(times, time);
    if (k < 0) {
      _writeKey(track, 0, output);
      return;
    }
    if (k >= n - 1) {
      _writeKey(track, n - 1, output);
      return;
    }
    if (time == times[k]) {
      _writeKey(track, k, output);
      return;
    }
    switch (track.interpolation) {
      case MotionInterpolation.constant:
        _writeKey(track, 0, output);
      case MotionInterpolation.step:
        _writeKey(track, k, output);
      case MotionInterpolation.linear:
        _writeLinear(
          track,
          k,
          (time - times[k]) / (times[k + 1] - times[k]),
          output,
        );
      case MotionInterpolation.cubicSpline:
        _writeCubic(
          track,
          k,
          times[k + 1] - times[k],
          (time - times[k]) / (times[k + 1] - times[k]),
          output,
        );
    }
  }

  void _writeKey(_BodyTrack track, int key, PoseBuffer output) {
    final joint = track.jointIndex;
    if (track.channel == MotionChannel.rotation) {
      output.setRotation(
        joint,
        track.valueComponent(key, 0),
        track.valueComponent(key, 1),
        track.valueComponent(key, 2),
        track.valueComponent(key, 3),
      );
      return;
    }
    final x = track.valueComponent(key, 0);
    final y = track.valueComponent(key, 1);
    final z = track.valueComponent(key, 2);
    if (track.channel == MotionChannel.translation) {
      output.setTranslation(joint, x, y, z);
    } else {
      output.setScale(joint, x, y, z);
    }
  }

  void _writeLinear(_BodyTrack track, int key, double u, PoseBuffer output) {
    final joint = track.jointIndex;
    if (track.channel == MotionChannel.rotation) {
      for (var c = 0; c < 4; c++) {
        _q0[c] = track.flatValue(key, c);
        _q1[c] = track.flatValue(key + 1, c);
      }
      quatSlerpInto(_q0, 0, _q1, 0, u, _qOut, 0);
      output.setRotation(joint, _qOut[0], _qOut[1], _qOut[2], _qOut[3]);
      return;
    }
    final x0 = track.flatValue(key, 0);
    final y0 = track.flatValue(key, 1);
    final z0 = track.flatValue(key, 2);
    final x1 = track.flatValue(key + 1, 0);
    final y1 = track.flatValue(key + 1, 1);
    final z1 = track.flatValue(key + 1, 2);
    final x = x0 + (x1 - x0) * u;
    final y = y0 + (y1 - y0) * u;
    final z = z0 + (z1 - z0) * u;
    if (track.channel == MotionChannel.translation) {
      output.setTranslation(joint, x, y, z);
    } else {
      output.setScale(joint, x, y, z);
    }
  }

  double _cubicComponent(_BodyTrack track, int key, int component, double dt) {
    final count = track.componentCount;
    final v0 = track.flatValue(key, count + component);
    final out0 = track.flatValue(key, 2 * count + component);
    final v1 = track.flatValue(key + 1, count + component);
    final in1 = track.flatValue(key + 1, component);
    return _hermite[0] * v0 +
        dt * _hermite[1] * out0 +
        _hermite[2] * v1 +
        dt * _hermite[3] * in1;
  }

  void _writeCubic(
    _BodyTrack track,
    int key,
    double dt,
    double u,
    PoseBuffer output,
  ) {
    final u2 = u * u;
    final u3 = u2 * u;
    _hermite[0] = 2 * u3 - 3 * u2 + 1;
    _hermite[1] = u3 - 2 * u2 + u;
    _hermite[2] = -2 * u3 + 3 * u2;
    _hermite[3] = u3 - u2;
    final joint = track.jointIndex;
    if (track.channel == MotionChannel.rotation) {
      for (var c = 0; c < 4; c++) {
        _q0[c] = _cubicComponent(track, key, c, dt);
      }
      quatNormalizeInto(_q0, 0, _q1, 0);
      output.setRotation(joint, _q1[0], _q1[1], _q1[2], _q1[3]);
      return;
    }
    final x = _cubicComponent(track, key, 0, dt);
    final y = _cubicComponent(track, key, 1, dt);
    final z = _cubicComponent(track, key, 2, dt);
    if (track.channel == MotionChannel.translation) {
      output.setTranslation(joint, x, y, z);
    } else {
      output.setScale(joint, x, y, z);
    }
  }
}

/// Static facade for compressed payload decoding and inspection.
final class MotionClipDecode {
  MotionClipDecode._();

  /// Whether [payload] carries a codec 2 `COMPRESSED` section (structural scan
  /// only; full validation happens in [decode]).
  static bool isCompressedPayload(Uint8List payload) {
    if (payload.length < motionClipHeaderBytes) return false;
    for (var i = 0; i < 8; i++) {
      if (payload[i] !=
          const <int>[0x53, 0x4c, 0x4d, 0x4f, 0x54, 0x49, 0x4f, 0x4e][i]) {
        return false;
      }
    }
    final view = ByteData.sublistView(payload);
    final sectionCount = view.getUint32(28, Endian.little);
    final tableOffset = view.getUint32(32, Endian.little);
    final tableBytes = view.getUint32(36, Endian.little);
    if (sectionCount == 0 ||
        sectionCount > motionMaxSectionCount ||
        tableOffset != motionClipHeaderBytes ||
        tableBytes != sectionCount * motionClipSectionDescriptorBytes ||
        tableOffset + tableBytes > payload.length) {
      return false;
    }
    for (var i = 0; i < sectionCount; i++) {
      final base = tableOffset + i * motionClipSectionDescriptorBytes;
      if (view.getUint32(base, Endian.little) == 9) return true;
    }
    return false;
  }

  /// Validates [payload] and returns a reusable direct-to-pose decoder.
  static CompressedClipDecoder decode(
    Uint8List payload, {
    required SkeletonDefinition skeleton,
  }) => CompressedClipDecoder(payload, skeleton: skeleton);

  /// Cold convenience path: decodes [payload] and samples [time] into [output].
  /// Prefer retaining a [CompressedClipDecoder] for repeated sampling.
  static void sampleInto(
    PoseBuffer output,
    double time, {
    required Uint8List payload,
    required SkeletonDefinition skeleton,
  }) {
    CompressedClipDecoder(payload, skeleton: skeleton).sampleInto(output, time);
  }

  /// Reads the compressed body from a codec 2 payload after validating the
  /// same envelope, META/body consistency and TRACKS-emptiness rules as
  /// [MotionClipCodec.decode].
  static CompressedClipBody readBody(Uint8List payload) =>
      _parseCompressedEnvelope(payload);
}

// ---------------------------------------------------------------------------
// Analysis, error measurement and encoding decisions
// ---------------------------------------------------------------------------

/// Builds deterministic probe times covering endpoints, source key times,
/// between-key midpoints and a uniform sampling grid.
List<double> buildCompressionProbeTimes(
  MotionClip clip, {
  int samplesPerSecond = 120,
}) {
  final times = <double>{0.0, clip.duration};
  for (final track in clip.tracks) {
    for (final time in track.times) {
      times.add(time);
    }
    final ts = track.times;
    for (var i = 0; i + 1 < ts.length; i++) {
      times.add((ts[i] + ts[i + 1]) * 0.5);
    }
  }
  final duration = clip.duration;
  if (duration > 0 && samplesPerSecond > 0) {
    final count = (duration * samplesPerSecond).ceil();
    for (var i = 0; i <= count; i++) {
      final time = i / samplesPerSecond;
      if (time <= duration) times.add(time);
    }
  }
  final sorted = times.toList()..sort();
  return sorted;
}

/// Worst-case and RMS reconstruction errors of one clip against its source.
final class MotionClipErrorSummary {
  const MotionClipErrorSummary({
    required this.worstWorldErrorMetres,
    required this.peakErrorMetres,
    required this.rmsErrorMetres,
    required this.worstAngularErrorDegrees,
    required this.worstScaleError,
    required this.worstLocalTranslationErrorMetres,
    required this.worstEffectorErrorMetres,
    required this.worstOtherErrorMetres,
    required this.worstRootErrorMetres,
    required this.worstRootCycleErrorMetres,
    required this.worstRootTrackErrorMetres,
    required this.worstJointIndex,
    required this.worstJointId,
    required this.worstTimeSeconds,
    required this.worstAngularJointIndex,
    required this.worstAngularTimeSeconds,
    required this.worstScaleJointIndex,
    required this.worstScaleTimeSeconds,
    required this.maxWorldErrorPerJoint,
    required this.maxAngularErrorPerJointDegrees,
    required this.maxScaleErrorPerJoint,
    required this.probeCount,
  });

  final double worstWorldErrorMetres;
  final double peakErrorMetres;
  final double rmsErrorMetres;
  final double worstAngularErrorDegrees;
  final double worstScaleError;
  final double worstLocalTranslationErrorMetres;
  final double worstEffectorErrorMetres;
  final double worstOtherErrorMetres;
  final double worstRootErrorMetres;
  final double worstRootCycleErrorMetres;
  final double worstRootTrackErrorMetres;
  final int? worstJointIndex;
  final String? worstJointId;
  final double? worstTimeSeconds;
  final int? worstAngularJointIndex;
  final double? worstAngularTimeSeconds;
  final int? worstScaleJointIndex;
  final double? worstScaleTimeSeconds;
  final List<double> maxWorldErrorPerJoint;
  final List<double> maxAngularErrorPerJointDegrees;
  final List<double> maxScaleErrorPerJoint;
  final int probeCount;

  /// Joints whose local or world error exceeds [settings] against [skeleton].
  List<int> violatingJoints(
    CompressionSettings settings,
    SkeletonDefinition skeleton,
  ) {
    final violated = <int>{};
    final roots = skeleton.roots.toSet();
    for (var j = 0; j < skeleton.jointCount; j++) {
      final limit = roots.contains(j)
          ? settings.maxRootErrorMetresPerCycle
          : (_isEffectorJoint(skeleton[j])
                ? settings.maxWristFootHeadErrorMetres
                : settings.maxOtherErrorMetres);
      if (maxWorldErrorPerJoint[j] > limit ||
          maxAngularErrorPerJointDegrees[j] > settings.maxAngularErrorDegrees ||
          maxScaleErrorPerJoint[j] > settings.maxScaleError) {
        violated.add(j);
      }
    }
    if (worstRootCycleErrorMetres > settings.maxRootErrorMetresPerCycle) {
      violated.addAll(skeleton.roots);
    }
    final sorted = violated.toList()..sort();
    return sorted;
  }

  /// Whether every world, angular, scale, root-cycle and root-track budget
  /// holds.
  bool withinBudgets(
    CompressionSettings settings,
    SkeletonDefinition skeleton,
  ) {
    if (worstRootTrackErrorMetres > settings.maxRootErrorMetresPerCycle) {
      return false;
    }
    return violatingJoints(settings, skeleton).isEmpty;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'worstWorldErrorMetres': worstWorldErrorMetres,
    'peakErrorMetres': peakErrorMetres,
    'rmsErrorMetres': rmsErrorMetres,
    'worstJoint': worstJointId,
    'worstJointIndex': worstJointIndex,
    'worstTimeSeconds': worstTimeSeconds,
    'worstAngularErrorDegrees': worstAngularErrorDegrees,
    'worstAngularJointIndex': worstAngularJointIndex,
    'worstAngularTimeSeconds': worstAngularTimeSeconds,
    'worstScaleError': worstScaleError,
    'worstScaleJointIndex': worstScaleJointIndex,
    'worstScaleTimeSeconds': worstScaleTimeSeconds,
    'worstLocalTranslationErrorMetres': worstLocalTranslationErrorMetres,
    'worstEffectorErrorMetres': worstEffectorErrorMetres,
    'worstOtherErrorMetres': worstOtherErrorMetres,
    'worstRootErrorMetres': worstRootErrorMetres,
    'worstRootCycleErrorMetres': worstRootCycleErrorMetres,
    'worstRootTrackErrorMetres': worstRootTrackErrorMetres,
    'probeCount': probeCount,
  };
}

void _computeWorldPositions(
  PoseBuffer pose,
  SkeletonDefinition skeleton,
  Float64List matrices,
  Float64List temp,
) {
  for (var j = 0; j < skeleton.jointCount; j++) {
    composeTrsMatrixInto(
      pose.translations,
      j * 3,
      pose.rotations,
      j * 4,
      pose.scales,
      j * 3,
      temp,
      0,
    );
    final parent = skeleton[j].parent;
    if (parent < 0) {
      matrices.setRange(j * 16, j * 16 + 16, temp);
    } else {
      multiplyMatrix4Into(matrices, parent * 16, temp, 0, matrices, j * 16);
    }
  }
}

/// Evaluates [original] against [reconstructed] over a dense probe set using
/// production sampling ([ClipSampler]) and forward kinematics.
MotionClipErrorSummary evaluateMotionClipErrors({
  required MotionClip original,
  required MotionClip reconstructed,
  required SkeletonDefinition skeleton,
  List<double>? probeTimes,
  int samplesPerSecond = 120,
}) {
  if (original.skeletonFingerprint != skeleton.fingerprint ||
      reconstructed.skeletonFingerprint != skeleton.fingerprint) {
    _compressionError(
      'compression.skeleton_mismatch',
      'Both clips must target skeleton "${skeleton.fingerprint}".',
      resourceId: original.id,
    );
  }
  final probes =
      probeTimes ??
      buildCompressionProbeTimes(original, samplesPerSecond: samplesPerSecond);
  final samplerA = ClipSampler(original, skeleton: skeleton);
  final samplerB = ClipSampler(reconstructed, skeleton: skeleton);
  final poseA = PoseBuffer(skeleton);
  final poseB = PoseBuffer(skeleton);
  final matsA = Float64List(skeleton.jointCount * 16);
  final matsB = Float64List(skeleton.jointCount * 16);
  final temp = Float64List(16);
  final jointCount = skeleton.jointCount;
  final effector = List<bool>.generate(
    jointCount,
    (j) => _isEffectorJoint(skeleton[j]),
  );
  final roots = skeleton.roots.toSet();
  final maxWorld = List<double>.filled(jointCount, 0);
  final maxAngular = List<double>.filled(jointCount, 0);
  final maxScale = List<double>.filled(jointCount, 0);
  final rootStartA = <int, List<double>>{};
  final rootStartB = <int, List<double>>{};
  final rootEndA = <int, List<double>>{};
  final rootEndB = <int, List<double>>{};

  var worstWorld = 0.0;
  var worstEffector = 0.0;
  var worstOther = 0.0;
  var worstRoot = 0.0;
  var worstLocalTranslation = 0.0;
  int? worstJoint;
  double? worstTime;
  var worstAngular = 0.0;
  int? worstAngularJoint;
  double? worstAngularTime;
  var worstScale = 0.0;
  int? worstScaleJoint;
  double? worstScaleTime;
  var sumSquares = 0.0;
  var sampleCount = 0;

  for (final time in probes) {
    samplerA.sampleAt(poseA, time);
    samplerB.sampleAt(poseB, time);
    _computeWorldPositions(poseA, skeleton, matsA, temp);
    _computeWorldPositions(poseB, skeleton, matsB, temp);
    for (var j = 0; j < jointCount; j++) {
      final a = j * 16 + 12;
      final b = a;
      final dx = matsA[a] - matsB[b];
      final dy = matsA[a + 1] - matsB[b + 1];
      final dz = matsA[a + 2] - matsB[b + 2];
      final distance = math.sqrt(dx * dx + dy * dy + dz * dz);
      if (distance > maxWorld[j]) maxWorld[j] = distance;
      if (distance > worstWorld) {
        worstWorld = distance;
        worstJoint = j;
        worstTime = time;
      }
      if (effector[j] && distance > worstEffector) {
        worstEffector = distance;
      }
      if (!effector[j] && !roots.contains(j) && distance > worstOther) {
        worstOther = distance;
      }
      if (roots.contains(j)) {
        if (distance > worstRoot) worstRoot = distance;
        if (time == 0) {
          rootStartA[j] = <double>[matsA[a], matsA[a + 1], matsA[a + 2]];
          rootStartB[j] = <double>[matsB[b], matsB[b + 1], matsB[b + 2]];
        }
        if (time == original.duration) {
          rootEndA[j] = <double>[matsA[a], matsA[a + 1], matsA[a + 2]];
          rootEndB[j] = <double>[matsB[b], matsB[b + 1], matsB[b + 2]];
        }
      }
      final localTranslation = math
          .sqrt(
            math.pow(poseA.translations[j * 3] - poseB.translations[j * 3], 2) +
                math.pow(
                  poseA.translations[j * 3 + 1] - poseB.translations[j * 3 + 1],
                  2,
                ) +
                math.pow(
                  poseA.translations[j * 3 + 2] - poseB.translations[j * 3 + 2],
                  2,
                ),
          )
          .toDouble();
      if (localTranslation > worstLocalTranslation) {
        worstLocalTranslation = localTranslation;
      }
      final angleDegrees =
          _rotationAngleRadians(
            poseA.rotations,
            j * 4,
            poseB.rotations,
            j * 4,
          ) *
          (180 / math.pi);
      if (angleDegrees > maxAngular[j]) maxAngular[j] = angleDegrees;
      if (angleDegrees > worstAngular) {
        worstAngular = angleDegrees;
        worstAngularJoint = j;
        worstAngularTime = time;
      }
      var scaleError = 0.0;
      for (var c = 0; c < 3; c++) {
        final diff = (poseA.scales[j * 3 + c] - poseB.scales[j * 3 + c]).abs();
        if (diff > scaleError) scaleError = diff;
      }
      if (scaleError > maxScale[j]) maxScale[j] = scaleError;
      if (scaleError > worstScale) {
        worstScale = scaleError;
        worstScaleJoint = j;
        worstScaleTime = time;
      }
      sumSquares += distance * distance;
      sampleCount++;
    }
  }

  var worstRootCycle = 0.0;
  for (final root in roots) {
    final a0 = rootStartA[root];
    final a1 = rootEndA[root];
    final b0 = rootStartB[root];
    final b1 = rootEndB[root];
    if (a0 == null || a1 == null || b0 == null || b1 == null) continue;
    for (var c = 0; c < 3; c++) {
      final expected = a1[c] - a0[c];
      final actual = b1[c] - b0[c];
      final diff = (actual - expected).abs();
      if (diff > worstRootCycle) worstRootCycle = diff;
    }
  }

  var worstRootTrack = 0.0;
  final originalRoot = original.rootTrack;
  final reconstructedRoot = reconstructed.rootTrack;
  if (originalRoot != null && reconstructedRoot != null) {
    final count = math.min(
      originalRoot.translations.length ~/ 3,
      reconstructedRoot.translations.length ~/ 3,
    );
    for (var k = 0; k < count; k++) {
      final dx =
          originalRoot.translations[k * 3] -
          reconstructedRoot.translations[k * 3];
      final dy =
          originalRoot.translations[k * 3 + 1] -
          reconstructedRoot.translations[k * 3 + 1];
      final dz =
          originalRoot.translations[k * 3 + 2] -
          reconstructedRoot.translations[k * 3 + 2];
      final distance = math.sqrt(dx * dx + dy * dy + dz * dz);
      if (distance > worstRootTrack) worstRootTrack = distance;
    }
  } else if ((originalRoot == null) != (reconstructedRoot == null)) {
    worstRootTrack = double.infinity;
  }

  final rms = sampleCount == 0
      ? 0.0
      : math.sqrt(sumSquares / sampleCount).toDouble();
  return MotionClipErrorSummary(
    worstWorldErrorMetres: worstWorld,
    peakErrorMetres: worstWorld,
    rmsErrorMetres: rms,
    worstAngularErrorDegrees: worstAngular,
    worstScaleError: worstScale,
    worstLocalTranslationErrorMetres: worstLocalTranslation,
    worstEffectorErrorMetres: worstEffector,
    worstOtherErrorMetres: worstOther,
    worstRootErrorMetres: worstRoot,
    worstRootCycleErrorMetres: worstRootCycle,
    worstRootTrackErrorMetres: worstRootTrack,
    worstJointIndex: worstJoint,
    worstJointId: worstJoint == null ? null : _jointId(skeleton, worstJoint),
    worstTimeSeconds: worstTime,
    worstAngularJointIndex: worstAngularJoint,
    worstAngularTimeSeconds: worstAngularTime,
    worstScaleJointIndex: worstScaleJoint,
    worstScaleTimeSeconds: worstScaleTime,
    maxWorldErrorPerJoint: List<double>.unmodifiable(maxWorld),
    maxAngularErrorPerJointDegrees: List<double>.unmodifiable(maxAngular),
    maxScaleErrorPerJoint: List<double>.unmodifiable(maxScale),
    probeCount: probes.length,
  );
}

/// Per-track summary produced by encoding or read from a compressed body.
final class CompressedTrackSummary {
  const CompressedTrackSummary({
    required this.jointIndex,
    required this.jointId,
    required this.channel,
    required this.interpolation,
    required this.originalKeys,
    required this.retainedKeys,
    required this.storage,
    required this.precisionBits,
    required this.omitted,
  });

  final int jointIndex;
  final String? jointId;
  final String channel;
  final String interpolation;
  final int originalKeys;
  final int retainedKeys;
  final String storage;
  final int precisionBits;
  final bool omitted;

  Map<String, Object?> toJson() => <String, Object?>{
    'jointIndex': jointIndex,
    'jointId': jointId,
    'channel': channel,
    'interpolation': interpolation,
    'originalKeys': originalKeys,
    'retainedKeys': retainedKeys,
    'storage': storage,
    'precisionBits': precisionBits,
    'omitted': omitted,
  };
}

/// Result of encoding one clip's compressed track body.
final class CompressedEncodeResult {
  const CompressedEncodeResult({
    required this.bodyBytes,
    required this.tracks,
    required this.originalKeyCount,
    required this.retainedKeyCount,
    required this.omittedChannelCount,
    required this.denseTrackCount,
    required this.f64TrackCount,
    required this.iterations,
    required this.errorSummary,
  });

  final Uint8List bodyBytes;
  final List<CompressedTrackSummary> tracks;
  final int originalKeyCount;
  final int retainedKeyCount;
  final int omittedChannelCount;
  final int denseTrackCount;
  final int f64TrackCount;
  final int iterations;
  final MotionClipErrorSummary errorSummary;
}

enum _PlanKind { omit, constant, cubic, linear, step }

final class _TrackPlan {
  _TrackPlan({
    required this.track,
    required this.kind,
    required this.mandatory,
    required this.forcedTimes,
  });

  final MotionTrack track;
  final _PlanKind kind;
  final List<bool> mandatory;
  final List<double> forcedTimes;
  int stage = 0;

  bool get fixed => kind == _PlanKind.omit || kind == _PlanKind.cubic;
  int get maxStage => kind == _PlanKind.cubic ? 0 : 3;
}

double _translationTolerance(CompressionSettings settings) =>
    math.min(
      settings.maxWristFootHeadErrorMetres,
      settings.maxOtherErrorMetres,
    ) *
    0.15;

double _angularToleranceDegrees(CompressionSettings settings) =>
    settings.maxAngularErrorDegrees * 0.1;

double _scaleTolerance(CompressionSettings settings) =>
    settings.maxScaleError * 0.1;

double _simplificationTolerance(
  MotionChannel channel,
  CompressionSettings settings,
) {
  if (settings.profile == CompressionProfile.lossless) return 1e-12;
  return switch (channel) {
    MotionChannel.translation => _translationTolerance(settings),
    MotionChannel.rotation =>
      _angularToleranceDegrees(settings) * math.pi / 180,
    MotionChannel.scale => _scaleTolerance(settings),
  };
}

bool _componentEqual(double a, double b) => a == b;

bool _keysEquivalent(MotionTrack track, int a, int b) {
  final stride = track.valueStride;
  final aOffset = a * stride;
  final bOffset = b * stride;
  if (track.channel == MotionChannel.rotation &&
      track.interpolation != MotionInterpolation.cubicSpline) {
    return _rotationEquivalent(
      track.values[aOffset],
      track.values[aOffset + 1],
      track.values[aOffset + 2],
      track.values[aOffset + 3],
      track.values[bOffset],
      track.values[bOffset + 1],
      track.values[bOffset + 2],
      track.values[bOffset + 3],
    );
  }
  for (var c = 0; c < stride; c++) {
    if (!_componentEqual(
      track.values[aOffset + c],
      track.values[bOffset + c],
    )) {
      return false;
    }
  }
  return true;
}

bool _trackIsExactlyConstant(MotionTrack track) {
  if (track.interpolation == MotionInterpolation.cubicSpline &&
      track.keyCount > 1) {
    return false;
  }
  if (track.interpolation == MotionInterpolation.constant ||
      track.keyCount <= 1) {
    return true;
  }
  for (var k = 1; k < track.keyCount; k++) {
    if (!_keysEquivalent(track, 0, k)) return false;
  }
  return true;
}

bool _channelEqualsRest(MotionTrack track, SkeletonDefinition skeleton) {
  final joint = skeleton[track.jointIndex];
  final count = track.componentCount;
  final offset = track.isCubic_ ? count : 0;
  final values = track.values;
  if (track.channel == MotionChannel.translation) {
    for (var c = 0; c < 3; c++) {
      if (values[offset + c] != joint.restTranslation[c]) return false;
    }
    return true;
  }
  if (track.channel == MotionChannel.scale) {
    for (var c = 0; c < 3; c++) {
      if (values[offset + c] != joint.restScale[c]) return false;
    }
    return true;
  }
  var same = true;
  var negated = true;
  for (var c = 0; c < 4; c++) {
    final rest = joint.restRotation[c];
    final value = values[offset + c];
    if (value != rest) same = false;
    if (value != -rest) negated = false;
  }
  return same || negated;
}

extension on MotionTrack {
  bool get isCubic_ => interpolation == MotionInterpolation.cubicSpline;
}

bool _isLocalExtremum(MotionTrack track, int index) {
  final times = track.times;
  if (index <= 0 || index >= times.length - 1) return false;
  final stride = track.valueStride;
  final values = track.values;
  if (track.channel == MotionChannel.rotation &&
      track.interpolation != MotionInterpolation.cubicSpline) {
    final prev = Float64List(4);
    final cur = Float64List(4);
    final next = Float64List(4);
    quatNormalizeInto(values, (index - 1) * stride, prev, 0);
    quatNormalizeInto(values, index * stride, cur, 0);
    quatNormalizeInto(values, (index + 1) * stride, next, 0);
    if (cur[0] * prev[0] +
            cur[1] * prev[1] +
            cur[2] * prev[2] +
            cur[3] * prev[3] <
        0) {
      for (var c = 0; c < 4; c++) {
        prev[c] = -prev[c];
      }
    }
    if (cur[0] * next[0] +
            cur[1] * next[1] +
            cur[2] * next[2] +
            cur[3] * next[3] <
        0) {
      for (var c = 0; c < 4; c++) {
        next[c] = -next[c];
      }
    }
    for (var c = 0; c < 4; c++) {
      final a = cur[c] - prev[c];
      final b = next[c] - cur[c];
      if (a != 0 && b != 0 && a.sign != b.sign) return true;
    }
    return false;
  }
  final components = track.componentCount;
  for (var c = 0; c < components; c++) {
    final prev = values[(index - 1) * stride + c];
    final cur = values[index * stride + c];
    final next = values[(index + 1) * stride + c];
    final a = cur - prev;
    final b = next - cur;
    if (a != 0 && b != 0 && a.sign != b.sign) return true;
  }
  return false;
}

bool _isForcedTime(double time, List<double> forcedTimes) {
  for (final forced in forcedTimes) {
    if ((forced - time).abs() <= 1e-9) return true;
  }
  return false;
}

void _evalLinearOriginal(MotionTrack track, double time, Float64List out) {
  final times = track.times;
  final n = times.length;
  final stride = track.valueStride;
  final values = track.values;
  if (time <= times[0]) {
    for (var c = 0; c < track.componentCount; c++) {
      out[c] = values[c];
    }
    return;
  }
  if (time >= times[n - 1]) {
    for (var c = 0; c < track.componentCount; c++) {
      out[c] = values[(n - 1) * stride + c];
    }
    return;
  }
  var lo = 0;
  var hi = n - 1;
  while (lo + 1 < hi) {
    final mid = (lo + hi) >> 1;
    if (times[mid] <= time) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  final u = (time - times[lo]) / (times[hi] - times[lo]);
  if (track.channel == MotionChannel.rotation) {
    quatSlerpInto(values, lo * stride, values, hi * stride, u, out, 0);
    return;
  }
  for (var c = 0; c < 3; c++) {
    final a = values[lo * stride + c];
    final b = values[hi * stride + c];
    out[c] = a + (b - a) * u;
  }
}

void _evalLinearCandidate(
  MotionTrack track,
  int startKey,
  int endKey,
  double time,
  Float64List out,
) {
  final times = track.times;
  final stride = track.valueStride;
  final values = track.values;
  final u = (time - times[startKey]) / (times[endKey] - times[startKey]);
  if (track.channel == MotionChannel.rotation) {
    quatSlerpInto(
      values,
      startKey * stride,
      values,
      endKey * stride,
      u,
      out,
      0,
    );
    return;
  }
  for (var c = 0; c < 3; c++) {
    final a = values[startKey * stride + c];
    final b = values[endKey * stride + c];
    out[c] = a + (b - a) * u;
  }
}

bool _segmentWithinTolerance(
  MotionTrack track,
  int startKey,
  int endKey,
  double valueTolerance,
  double angleToleranceRadians,
) {
  final times = track.times;
  final a = Float64List(4);
  final b = Float64List(4);
  bool check(double time) {
    _evalLinearOriginal(track, time, a);
    _evalLinearCandidate(track, startKey, endKey, time, b);
    if (track.channel == MotionChannel.rotation) {
      return _rotationAngleRadians(a, 0, b, 0) <= angleToleranceRadians;
    }
    for (var c = 0; c < 3; c++) {
      if ((a[c] - b[c]).abs() > valueTolerance) return false;
    }
    return true;
  }

  for (var k = startKey + 1; k < endKey; k++) {
    if (!check(times[k])) return false;
  }
  for (var k = startKey; k < endKey; k++) {
    if (!check((times[k] + times[k + 1]) * 0.5)) return false;
  }
  return true;
}

List<int> _reduceLinearKeys(
  MotionTrack track,
  List<bool> mandatory,
  double valueTolerance,
  double angleToleranceRadians,
) {
  final n = track.times.length;
  if (n <= 2) return <int>[for (var i = 0; i < n; i++) i];
  final kept = <int>[0];
  var start = 0;
  while (start < n - 1) {
    var limit = n - 1;
    for (var i = start + 1; i < n - 1; i++) {
      if (mandatory[i]) {
        limit = i;
        break;
      }
    }
    if (limit == start + 1) {
      kept.add(limit);
      start = limit;
      continue;
    }
    var best = start + 1;
    for (var end = start + 2; end <= limit; end++) {
      if (_segmentWithinTolerance(
        track,
        start,
        end,
        valueTolerance,
        angleToleranceRadians,
      )) {
        best = end;
      } else {
        break;
      }
    }
    kept.add(best);
    start = best;
  }
  return kept;
}

List<bool> _buildMandatoryLinear(MotionTrack track, List<double> forcedTimes) {
  final n = track.times.length;
  final mandatory = List<bool>.filled(n, false);
  mandatory[0] = true;
  mandatory[n - 1] = true;
  for (var i = 1; i < n - 1; i++) {
    if (_isForcedTime(track.times[i], forcedTimes) ||
        _isLocalExtremum(track, i)) {
      mandatory[i] = true;
    }
  }
  return mandatory;
}

List<int> _reduceStepKeys(MotionTrack track, List<double> forcedTimes) {
  final n = track.times.length;
  final kept = <int>[0];
  for (var k = 1; k < n - 1; k++) {
    if (_isForcedTime(track.times[k], forcedTimes) ||
        !_keysEquivalent(track, k - 1, k)) {
      kept.add(k);
    }
  }
  kept.add(n - 1);
  return kept;
}

Float64List _rotationCanonicalValues(MotionTrack track, List<int> keys) {
  final out = Float64List(keys.length * 4);
  final q = Float64List(4);
  final prev = Float64List(4);
  var havePrevious = false;
  for (var k = 0; k < keys.length; k++) {
    quatNormalizeInto(track.values, keys[k] * 4, q, 0);
    if (havePrevious) {
      final dot =
          q[0] * prev[0] + q[1] * prev[1] + q[2] * prev[2] + q[3] * prev[3];
      if (dot < 0) {
        for (var c = 0; c < 4; c++) {
          q[c] = -q[c];
        }
      }
    }
    out.setRange(k * 4, k * 4 + 4, q);
    prev.setAll(0, q);
    havePrevious = true;
  }
  return out;
}

int _autoQuantMode(
  MotionTrack track,
  Float64List values,
  int keyCount,
  CompressionSettings settings,
) {
  final componentCount = track.componentCount;
  final valueTol = track.channel == MotionChannel.scale
      ? _scaleTolerance(settings)
      : _translationTolerance(settings);
  final angleTolRadians = _angularToleranceDegrees(settings) * math.pi / 180;
  final componentTol = track.channel == MotionChannel.rotation
      ? angleTolRadians / 8
      : valueTol;
  var needU32 = false;
  for (var c = 0; c < componentCount; c++) {
    var min = double.infinity;
    var max = double.negativeInfinity;
    for (var k = 0; k < keyCount; k++) {
      final value = values[k * componentCount + c];
      if (value < min) min = value;
      if (value > max) max = value;
    }
    final span = max - min;
    if (span <= 0 || componentTol <= 0) continue;
    if (span > 2 * _u16MaxCode * componentTol) {
      if (span > 2 * _u32MaxCode * componentTol) return _quantF64;
      needU32 = true;
    }
  }
  return needU32 ? _quantU32 : _quantU16;
}

_BodyTrack _quantizeTrack({
  required int jointIndex,
  required MotionTrack track,
  required Float64List rawValues,
  required Float64List times,
  required int keyCount,
  required int mode,
  required int originalKeyCount,
}) {
  final componentCount = track.componentCount;
  final stride = componentCount;
  if (mode == _quantF64) {
    return _BodyTrack(
      jointIndex: jointIndex,
      channel: track.channel,
      interpolation: track.interpolation,
      quantMode: _quantF64,
      times: times,
      values64: Float64List.fromList(rawValues),
      originalKeyCount: originalKeyCount,
    );
  }
  Float64List source;
  if (track.channel == MotionChannel.rotation) {
    final keys = <int>[for (var k = 0; k < keyCount; k++) k];
    source = _rotationCanonicalValues(
      MotionTrack(
        jointIndex: jointIndex,
        channel: track.channel,
        interpolation: track.interpolation,
        times: times,
        values: rawValues,
      ),
      keys,
    );
  } else {
    source = rawValues;
  }
  final bounds = Float64List(componentCount * 2);
  for (var c = 0; c < componentCount; c++) {
    var min = double.infinity;
    var max = double.negativeInfinity;
    for (var k = 0; k < keyCount; k++) {
      final value = source[k * stride + c];
      if (value < min) min = value;
      if (value > max) max = value;
    }
    bounds[c * 2] = min;
    bounds[c * 2 + 1] = max;
  }
  if (mode == _quantU16) {
    final codes = Uint16List(keyCount * stride);
    for (var k = 0; k < keyCount; k++) {
      for (var c = 0; c < componentCount; c++) {
        final min = bounds[c * 2];
        final max = bounds[c * 2 + 1];
        final span = max - min;
        final value = source[k * stride + c];
        codes[k * stride + c] = span == 0
            ? 0
            : (((value - min) / span) * _u16MaxCode).round().clamp(
                0,
                _u16MaxCode,
              );
      }
    }
    return _BodyTrack(
      jointIndex: jointIndex,
      channel: track.channel,
      interpolation: track.interpolation,
      quantMode: _quantU16,
      times: times,
      bounds: bounds,
      codes16: codes,
      originalKeyCount: originalKeyCount,
    );
  }
  final codes = Uint32List(keyCount * stride);
  for (var k = 0; k < keyCount; k++) {
    for (var c = 0; c < componentCount; c++) {
      final min = bounds[c * 2];
      final max = bounds[c * 2 + 1];
      final span = max - min;
      final value = source[k * stride + c];
      codes[k * stride + c] = span == 0
          ? 0
          : (((value - min) / span) * _u32MaxCode).round().clamp(
              0,
              _u32MaxCode,
            );
    }
  }
  return _BodyTrack(
    jointIndex: jointIndex,
    channel: track.channel,
    interpolation: track.interpolation,
    quantMode: _quantU32,
    times: times,
    bounds: bounds,
    codes32: codes,
    originalKeyCount: originalKeyCount,
  );
}

_BodyTrack? _encodePlan(
  _TrackPlan plan,
  int stage,
  CompressionSettings settings,
) {
  final track = plan.track;
  switch (plan.kind) {
    case _PlanKind.omit:
      return null;
    case _PlanKind.constant:
      final times = Float64List.fromList(<double>[track.times[0]]);
      final valueStride = track.interpolation == MotionInterpolation.cubicSpline
          ? track.componentCount * 3
          : track.componentCount;
      final values = Float64List(valueStride);
      for (var c = 0; c < valueStride; c++) {
        values[c] = track.values[c];
      }
      return _BodyTrack(
        jointIndex: track.jointIndex,
        channel: track.channel,
        interpolation: track.interpolation,
        quantMode: _quantF64,
        times: times,
        values64: values,
        originalKeyCount: track.keyCount,
      );
    case _PlanKind.cubic:
      return _BodyTrack(
        jointIndex: track.jointIndex,
        channel: track.channel,
        interpolation: MotionInterpolation.cubicSpline,
        quantMode: _quantF64,
        times: Float64List.fromList(track.times),
        values64: Float64List.fromList(track.values),
        originalKeyCount: track.keyCount,
      );
    case _PlanKind.linear:
    case _PlanKind.step:
      final reduce = settings.removeRedundantKeys && stage < 3;
      final List<int> kept;
      if (plan.kind == _PlanKind.step) {
        kept = reduce
            ? _reduceStepKeys(track, plan.forcedTimes)
            : <int>[for (var i = 0; i < track.keyCount; i++) i];
      } else {
        if (reduce) {
          final valueTolerance = _simplificationTolerance(
            track.channel,
            settings,
          );
          final angleTolerance = track.channel == MotionChannel.rotation
              ? valueTolerance
              : _simplificationTolerance(MotionChannel.rotation, settings);
          kept = _reduceLinearKeys(
            track,
            plan.mandatory,
            valueTolerance,
            angleTolerance,
          );
        } else {
          kept = <int>[for (var i = 0; i < track.keyCount; i++) i];
        }
      }
      final times = Float64List.fromList(<double>[
        for (final index in kept) track.times[index],
      ]);
      final componentCount = track.componentCount;
      final rawValues = Float64List(kept.length * componentCount);
      for (var k = 0; k < kept.length; k++) {
        final sourceOffset = kept[k] * componentCount;
        for (var c = 0; c < componentCount; c++) {
          rawValues[k * componentCount + c] = track.values[sourceOffset + c];
        }
      }
      int mode;
      if (settings.profile == CompressionProfile.lossless) {
        mode = _quantF64;
      } else if (stage >= 2) {
        mode = _quantF64;
      } else {
        mode = _autoQuantMode(track, rawValues, kept.length, settings);
        // Dense floor applies when key reduction was attempted but could not
        // drop keys (a difficult/high-frequency track); disabling reduction
        // keeps the range-derived auto precision instead.
        final dense =
            plan.kind == _PlanKind.linear &&
            reduce &&
            track.keyCount > 2 &&
            kept.length == track.keyCount;
        if (stage == 0 && dense && mode == _quantU16) {
          mode = _quantU32;
        }
        if (stage >= 1 && mode == _quantU16) {
          mode = _quantU32;
        }
      }
      return _quantizeTrack(
        jointIndex: track.jointIndex,
        track: track,
        rawValues: rawValues,
        times: times,
        keyCount: kept.length,
        mode: mode,
        originalKeyCount: track.keyCount,
      );
  }
}

/// Deterministic compression engine shared by [MotionCompressor] and the
/// codec 2 serialization path.
final class MotionClipCompression {
  MotionClipCompression._();

  /// Encodes [clip]'s pose tracks into the codec 2 compressed body, escalating
  /// per-track precision or restoring original keys until every configured
  /// error budget holds.
  static CompressedEncodeResult encodeBody({
    required MotionClip clip,
    required SkeletonDefinition skeleton,
    CompressionSettings settings = const CompressionSettings(),
  }) {
    _validateSettings(settings, resourceId: clip.id);
    if (clip.skeletonFingerprint != skeleton.fingerprint) {
      _compressionError(
        'compression.skeleton_mismatch',
        'Clip "${clip.id}" targets skeleton "${clip.skeletonFingerprint}" but '
            'compression used "${skeleton.fingerprint}".',
        resourceId: clip.id,
      );
    }
    if (!clip.duration.isFinite || clip.duration < 0) {
      _compressionError(
        'compression.invalid_clip',
        'Clip duration must be finite and non-negative, got ${clip.duration}.',
        resourceId: clip.id,
      );
    }
    for (var i = 0; i < clip.tracks.length; i++) {
      final track = clip.tracks[i];
      if (track.jointIndex < 0 || track.jointIndex >= skeleton.jointCount) {
        _compressionError(
          'compression.invalid_clip',
          'Track $i jointIndex ${track.jointIndex} is out of range for '
              '${skeleton.jointCount} joints.',
          resourceId: clip.id,
        );
      }
    }

    final forcedTimes = <double>[
      for (final marker in clip.markers) marker.time,
      for (final window in clip.contactWindows) ...<double>[
        window.startTime,
        window.endTime,
      ],
    ];
    final plans = <_TrackPlan>[];
    for (final track in clip.tracks) {
      _PlanKind kind;
      List<double> planForcedTimes = const <double>[];
      if (_trackIsExactlyConstant(track)) {
        if (settings.removeConstantChannels) {
          kind = _channelEqualsRest(track, skeleton)
              ? _PlanKind.omit
              : _PlanKind.constant;
        } else if (track.interpolation == MotionInterpolation.constant ||
            track.keyCount <= 1) {
          kind = _PlanKind.constant;
        } else if (track.interpolation == MotionInterpolation.cubicSpline) {
          kind = _PlanKind.cubic;
          planForcedTimes = forcedTimes;
        } else if (track.interpolation == MotionInterpolation.step) {
          kind = _PlanKind.step;
          planForcedTimes = forcedTimes;
        } else {
          kind = _PlanKind.linear;
          planForcedTimes = forcedTimes;
        }
      } else if (track.interpolation == MotionInterpolation.cubicSpline) {
        kind = _PlanKind.cubic;
        planForcedTimes = forcedTimes;
      } else if (track.interpolation == MotionInterpolation.step) {
        kind = _PlanKind.step;
        planForcedTimes = forcedTimes;
      } else {
        kind = _PlanKind.linear;
        planForcedTimes = forcedTimes;
      }
      final mandatory = kind == _PlanKind.linear
          ? _buildMandatoryLinear(track, planForcedTimes)
          : <bool>[];
      plans.add(
        _TrackPlan(
          track: track,
          kind: kind,
          mandatory: mandatory,
          forcedTimes: planForcedTimes,
        ),
      );
    }

    final probes = buildCompressionProbeTimes(clip, samplesPerSecond: 120);
    final maxIterations = plans.length * 4 + 4;
    List<_BodyTrack> encoded = const <_BodyTrack>[];
    MotionClipErrorSummary summary;
    var iterations = 0;
    while (true) {
      iterations++;
      encoded = <_BodyTrack>[
        for (final plan in plans) ?_encodePlan(plan, plan.stage, settings),
      ];
      final reconstructed = MotionClip(
        id: clip.id,
        skeletonFingerprint: clip.skeletonFingerprint,
        duration: clip.duration,
        tracks: List<MotionTrack>.unmodifiable(<MotionTrack>[
          for (final track in encoded) _materializeTrack(track),
        ]),
        curves: clip.curves,
        markers: clip.markers,
        contactWindows: clip.contactWindows,
        rootTrack: clip.rootTrack,
        metadata: clip.metadata,
      );
      summary = evaluateMotionClipErrors(
        original: clip,
        reconstructed: reconstructed,
        skeleton: skeleton,
        probeTimes: probes,
      );
      final violated = summary.violatingJoints(settings, skeleton);
      final rootTrackBad =
          summary.worstRootTrackErrorMetres >
          settings.maxRootErrorMetresPerCycle;
      if (violated.isEmpty && !rootTrackBad) break;
      if (rootTrackBad) {
        _compressionError(
          'compression.budget_unreachable',
          'Root motion track error '
              '${summary.worstRootTrackErrorMetres} m exceeds '
              '${settings.maxRootErrorMetresPerCycle} m.',
          resourceId: clip.id,
        );
      }
      if (iterations >= maxIterations) {
        _compressionError(
          'compression.budget_unreachable',
          'Compression budgets cannot be met after $iterations iterations '
              '(worst ${summary.worstWorldErrorMetres} m at joint '
              '${summary.worstJointId} t=${summary.worstTimeSeconds} s).',
          resourceId: clip.id,
        );
      }
      var escalated = false;
      final affected = <int>{};
      for (final violatedJoint in violated) {
        var joint = violatedJoint;
        while (joint >= 0) {
          affected.add(joint);
          joint = skeleton[joint].parent;
        }
      }
      for (final plan in plans) {
        if (!affected.contains(plan.track.jointIndex)) continue;
        if (plan.stage < plan.maxStage) {
          plan.stage++;
          escalated = true;
        }
      }
      if (!escalated) {
        _compressionError(
          'compression.budget_unreachable',
          'Compression budgets cannot be met with the remaining track '
              'precision (worst ${summary.worstWorldErrorMetres} m at joint '
              '${summary.worstJointId} t=${summary.worstTimeSeconds} s).',
          resourceId: clip.id,
        );
      }
    }

    final bodyBytes = _encodeBodyBytes(
      clipId: clip.id,
      skeletonFingerprint: clip.skeletonFingerprint,
      duration: clip.duration,
      tracks: encoded,
    );
    final statsByKey = <String, _BodyTrack>{
      for (final track in encoded)
        '${track.jointIndex}:${_channelCode(track.channel)}': track,
    };
    final summaries = <CompressedTrackSummary>[];
    var originalKeyCount = 0;
    var retainedKeyCount = 0;
    var omittedCount = 0;
    var denseCount = 0;
    var f64Count = 0;
    for (final plan in plans) {
      final track = plan.track;
      originalKeyCount += track.keyCount;
      final bodyTrack =
          statsByKey['${track.jointIndex}:${_channelCode(track.channel)}'];
      final retained = bodyTrack?.keyCount ?? 0;
      retainedKeyCount += retained;
      final omitted = plan.kind == _PlanKind.omit;
      if (omitted) omittedCount++;
      if (plan.kind == _PlanKind.linear &&
          track.keyCount > 2 &&
          retained == track.keyCount) {
        denseCount++;
      }
      if (bodyTrack != null && bodyTrack.quantMode == _quantF64) {
        f64Count++;
      }
      summaries.add(
        CompressedTrackSummary(
          jointIndex: track.jointIndex,
          jointId: skeleton[track.jointIndex].id,
          channel: _channelName(track.channel),
          interpolation: _interpolationName(track.interpolation),
          originalKeys: track.keyCount,
          retainedKeys: retained,
          storage: bodyTrack?.storageName ?? 'omitted',
          precisionBits: bodyTrack?.precisionBits ?? 0,
          omitted: omitted,
        ),
      );
    }
    return CompressedEncodeResult(
      bodyBytes: bodyBytes,
      tracks: List<CompressedTrackSummary>.unmodifiable(summaries),
      originalKeyCount: originalKeyCount,
      retainedKeyCount: retainedKeyCount,
      omittedChannelCount: omittedCount,
      denseTrackCount: denseCount,
      f64TrackCount: f64Count,
      iterations: iterations,
      errorSummary: summary,
    );
  }
}
