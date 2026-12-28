import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/decode.dart' as decode;
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip_decode.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_library.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/flutter_scene/asset_source.dart';
import 'package:flutter_scene_locomotion/src/import/compress.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_clip_codec.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_hash.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_manifest.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import '../../benchmarks/compression/corpus.dart';
import '../serialization/motion_fixtures.dart';

String _exceptionCode(void Function() body) {
  try {
    body();
  } on SceneLocomotionException catch (error) {
    expect(error.diagnostics, isNotEmpty);
    return error.diagnostics.first.code;
  }
  fail('Expected SceneLocomotionException');
}

Map<String, Object?> _inspectSections(Uint8List bytes) {
  final view = ByteData.sublistView(bytes);
  final count = view.getUint32(28, Endian.little);
  final table = view.getUint32(32, Endian.little);
  final sections = <String, Object?>{};
  for (var i = 0; i < count; i++) {
    final base = table + i * 32;
    final id = view.getUint32(base, Endian.little);
    sections['$id'] = <String, int>{
      'codec': view.getUint32(base + 4, Endian.little),
      'flags': view.getUint32(base + 8, Endian.little),
      'offset': view.getUint32(base + 12, Endian.little),
      'length': view.getUint32(base + 16, Endian.little),
      'count': view.getUint32(base + 20, Endian.little),
      'stride': view.getUint32(base + 24, Endian.little),
      'reserved': view.getUint32(base + 28, Endian.little),
    };
  }
  return <String, Object?>{
    'flags': view.getUint32(16, Endian.little),
    'sectionCount': count,
    'tableOffset': table,
    'tableBytes': view.getUint32(36, Endian.little),
    'totalLength': view.getUint32(20, Endian.little),
    'sections': sections,
  };
}

Uint8List _reseal(Uint8List bytes) {
  final copy = Uint8List.fromList(bytes);
  copy.fillRange(40, 72, 0);
  copy.setRange(40, 72, motionSha256BytesWithZeroedRange(copy, 40, 32));
  return copy;
}

int _compressedBodyOffset(Uint8List payload) {
  final view = ByteData.sublistView(payload);
  final count = view.getUint32(28, Endian.little);
  final table = view.getUint32(32, Endian.little);
  for (var i = 0; i < count; i++) {
    final base = table + i * 32;
    if (view.getUint32(base, Endian.little) == 9) {
      return view.getUint32(base + 12, Endian.little);
    }
  }
  throw StateError('no COMPRESSED section');
}

double _quatAngleDegrees(Float64List a, int ao, Float64List b, int bo) {
  double norm(Float64List v, int o) => math.sqrt(
    v[o] * v[o] +
        v[o + 1] * v[o + 1] +
        v[o + 2] * v[o + 2] +
        v[o + 3] * v[o + 3],
  );
  final na = norm(a, ao);
  final nb = norm(b, bo);
  final ax = a[ao] / na, ay = a[ao + 1] / na, az = a[ao + 2] / na;
  final aw = a[ao + 3] / na;
  var bx = b[bo] / nb, by = b[bo + 1] / nb, bz = b[bo + 2] / nb;
  var bw = b[bo + 3] / nb;
  if (ax * bx + ay * by + az * bz + aw * bw < 0) {
    bx = -bx;
    by = -by;
    bz = -bz;
    bw = -bw;
  }
  final dx = ax - bx, dy = ay - by, dz = az - bz, dw = aw - bw;
  final sx = ax + bx, sy = ay + by, sz = az + bz, sw = aw + bw;
  final diff = math.sqrt(dx * dx + dy * dy + dz * dz + dw * dw);
  final sum = math.sqrt(sx * sx + sy * sy + sz * sz + sw * sw);
  return 4 * math.atan2(diff, sum) * 180 / math.pi;
}

void _expectPosePariy(
  PoseBuffer a,
  PoseBuffer b,
  SkeletonDefinition skeleton, {
  double translation = 1e-12,
  double scale = 1e-12,
  double angleDegrees = 1e-6,
}) {
  for (var j = 0; j < skeleton.jointCount; j++) {
    for (var c = 0; c < 3; c++) {
      expect(
        (a.translations[j * 3 + c] - b.translations[j * 3 + c]).abs(),
        lessThanOrEqualTo(translation),
        reason: 'translation j=$j c=$c',
      );
      expect(
        (a.scales[j * 3 + c] - b.scales[j * 3 + c]).abs(),
        lessThanOrEqualTo(scale),
        reason: 'scale j=$j c=$c',
      );
    }
    expect(
      _quatAngleDegrees(a.rotations, j * 4, b.rotations, j * 4),
      lessThanOrEqualTo(angleDegrees),
      reason: 'rotation j=$j',
    );
  }
}

int _lastTrackRecordOffset(Uint8List payload) {
  final bodyOffset = _compressedBodyOffset(payload);
  final view = ByteData.sublistView(payload);
  final fpLen = view.getUint32(bodyOffset + 16, Endian.little);
  final idLen = view.getUint32(bodyOffset + 20, Endian.little);
  final trackCount = view.getUint32(bodyOffset + 24, Endian.little);
  var offset = bodyOffset + 32 + fpLen + idLen;
  var last = offset;
  for (var i = 0; i < trackCount; i++) {
    last = offset;
    final channel = payload[offset + 4];
    final interpolation = payload[offset + 5];
    final quant = payload[offset + 6];
    final keyCount = view.getUint32(offset + 8, Endian.little);
    final valueStride = view.getUint32(offset + 12, Endian.little);
    final components = channel == 1 ? 4 : 3;
    offset += 16;
    if (quant != 0) offset += components * 2 * 8;
    offset += keyCount * 8;
    final values = keyCount * valueStride;
    offset += values * (quant == 0 ? 8 : (quant == 1 ? 2 : 4));
    expect(interpolation, lessThanOrEqualTo(3));
  }
  return last;
}

Map<String, int> _sectionRange(Uint8List payload, int sectionId) {
  final layout = _inspectSections(payload);
  final sections = (layout['sections']! as Map)
      .cast<String, Map<String, int>>();
  final section = sections['$sectionId']!;
  return <String, int>{
    'offset': section['offset']!,
    'length': section['length']!,
  };
}

Uint8List _replaceMetaDuration(
  Uint8List payload, {
  required String from,
  required String to,
}) {
  expect(from.length, to.length, reason: 'same-length META replacement only');
  final range = _sectionRange(payload, 1);
  final metaBytes = Uint8List.fromList(
    payload.sublist(range['offset']!, range['offset']! + range['length']!),
  );
  final metaText = utf8.decode(metaBytes);
  expect(metaText, contains(from));
  final replaced = utf8.encode(metaText.replaceFirst(from, to));
  expect(replaced.length, range['length']);
  final copy = Uint8List.fromList(payload);
  copy.setRange(range['offset']!, range['offset']! + replaced.length, replaced);
  return _reseal(copy);
}

Uint8List _replaceBodyString(
  Uint8List payload, {
  required bool fingerprint,
  required String from,
  required String to,
}) {
  expect(from.length, to.length);
  final bodyOffset = _compressedBodyOffset(payload);
  final view = ByteData.sublistView(payload);
  final fpLen = view.getUint32(bodyOffset + 16, Endian.little);
  final idLen = view.getUint32(bodyOffset + 20, Endian.little);
  final offset = bodyOffset + 32 + (fingerprint ? 0 : fpLen);
  final text = utf8.decode(
    payload.sublist(offset, offset + (fingerprint ? fpLen : idLen)),
  );
  expect(text, from);
  final copy = Uint8List.fromList(payload);
  copy.setRange(offset, offset + to.length, utf8.encode(to));
  return _reseal(copy);
}

/// Rebuilds a codec 2 payload with a valid 48-byte non-empty TRACKS record so
/// envelope-level and full-decoder checks can both be exercised.
Uint8List _payloadWithNonEmptyTracks(Uint8List payload) {
  final view = ByteData.sublistView(payload);
  final flags = view.getUint32(16, Endian.little);
  final sectionCount = view.getUint32(28, Endian.little);
  final tableOffset = view.getUint32(32, Endian.little);
  final ids = <int>[];
  final descriptors = <List<int>>[];
  for (var i = 0; i < sectionCount; i++) {
    final base = tableOffset + i * 32;
    final id = view.getUint32(base, Endian.little);
    final codec = view.getUint32(base + 4, Endian.little);
    final offset = view.getUint32(base + 12, Endian.little);
    final length = view.getUint32(base + 16, Endian.little);
    final count = view.getUint32(base + 20, Endian.little);
    final stride = view.getUint32(base + 24, Endian.little);
    ids.add(id);
    descriptors.add(<int>[codec, offset, length, count, stride]);
  }
  const trackRecordBytes = 48;
  final bodies = <int, Uint8List>{
    for (var i = 0; i < ids.length; i++)
      ids[i]: ids[i] == 2
          ? Uint8List(trackRecordBytes)
          : Uint8List.fromList(
              payload.sublist(
                descriptors[i][1],
                descriptors[i][1] + descriptors[i][2],
              ),
            ),
  };
  var cursor = 72 + sectionCount * 32;
  final offsets = <int>[];
  for (final id in ids) {
    cursor = (cursor + 7) & ~7;
    offsets.add(cursor);
    final length = bodies[id]!.length;
    cursor += (length + 7) & ~7;
  }
  final totalLength = cursor;
  final newOffsetsById = <int, int>{
    for (var i = 0; i < ids.length; i++) ids[i]: offsets[i],
  };
  final oldOffsetsById = <int, int>{
    for (var i = 0; i < ids.length; i++) ids[i]: descriptors[i][1],
  };
  final stringDelta = newOffsetsById[7]! - oldOffsetsById[7]!;
  final dataDelta = newOffsetsById[8]! - oldOffsetsById[8]!;
  for (var i = 0; i < ids.length; i++) {
    final id = ids[i];
    if (id != 3 && id != 4 && id != 5 && id != 6) continue;
    final body = bodies[id]!;
    final bodyView = ByteData.sublistView(body);
    void shift(int byteOffset, int delta) {
      if (delta == 0) return;
      bodyView.setUint32(
        byteOffset,
        bodyView.getUint32(byteOffset, Endian.little) + delta,
        Endian.little,
      );
    }

    if (id == 3) {
      for (var r = 0; r < descriptors[i][3]; r++) {
        final base = r * 40;
        shift(base, stringDelta);
        shift(base + 24, dataDelta);
        shift(base + 32, dataDelta);
      }
    } else if (id == 4) {
      for (var r = 0; r < descriptors[i][3]; r++) {
        final base = r * 48;
        shift(base, stringDelta);
        if (bodyView.getUint32(base + 12, Endian.little) != 0xffffffff) {
          shift(base + 8, stringDelta);
        }
        if (bodyView.getUint32(base + 20, Endian.little) != 0xffffffff) {
          shift(base + 16, stringDelta);
        }
        shift(base + 40, stringDelta);
      }
    } else if (id == 5) {
      for (var r = 0; r < descriptors[i][3]; r++) {
        final base = r * 40;
        shift(base, stringDelta);
        shift(base + 8, stringDelta);
      }
    } else if (id == 6 && descriptors[i][3] == 1) {
      shift(24, dataDelta);
      shift(32, dataDelta);
      shift(40, dataDelta);
    }
  }
  final dataOffset = newOffsetsById[8]!;
  final track = ByteData.sublistView(bodies[2]!);
  track.setUint32(0, 0, Endian.little); // jointIndex
  track.setUint8(4, 0); // translation
  track.setUint8(5, 0); // constant (single key)
  track.setUint32(8, 1, Endian.little); // keyCount
  track.setUint32(12, 3, Endian.little); // valueCount
  track.setUint32(16, 3, Endian.little); // componentCount
  track.setUint32(20, 1, Endian.little); // timeCodec
  track.setUint32(24, 1, Endian.little); // valueCodec
  track.setUint32(28, dataOffset, Endian.little); // timeOffset
  track.setUint32(32, 8, Endian.little); // timeLength
  track.setUint32(36, dataOffset + 8, Endian.little); // valueOffset
  track.setUint32(40, 24, Endian.little); // valueLength

  final out = Uint8List(totalLength);
  final outView = ByteData.sublistView(out);
  out.setRange(0, 8, payload.sublist(0, 8));
  outView.setUint16(8, 1, Endian.little);
  outView.setUint16(10, 0, Endian.little);
  outView.setUint32(12, 72, Endian.little);
  outView.setUint32(16, flags, Endian.little);
  outView.setUint32(20, totalLength, Endian.little);
  outView.setUint32(24, 0, Endian.little);
  outView.setUint32(28, sectionCount, Endian.little);
  outView.setUint32(32, 72, Endian.little);
  outView.setUint32(36, sectionCount * 32, Endian.little);
  for (var i = 0; i < sectionCount; i++) {
    final id = ids[i];
    final base = 72 + i * 32;
    final length = bodies[id]!.length;
    outView.setUint32(base, id, Endian.little);
    outView.setUint32(base + 4, descriptors[i][0], Endian.little);
    outView.setUint32(base + 8, 0, Endian.little);
    outView.setUint32(base + 12, offsets[i], Endian.little);
    outView.setUint32(base + 16, length, Endian.little);
    outView.setUint32(
      base + 20,
      id == 2 ? 1 : descriptors[i][3],
      Endian.little,
    );
    outView.setUint32(base + 24, descriptors[i][4], Endian.little);
    outView.setUint32(base + 28, 0, Endian.little);
    out.setRange(offsets[i], offsets[i] + length, bodies[id]!);
  }
  return _reseal(out);
}

void main() {
  late SkeletonDefinition skeleton;
  setUp(() => skeleton = buildCompressionSkeleton());

  test(
    'codec 2 layout, contentId, inspect and body metadata are well formed',
    () {
      final clip = buildWalkLoopClip(skeleton);
      final payload = MotionClipCodec.encodeCompressed(
        clip,
        skeleton: skeleton,
      );
      expect(
        MotionClipCodec.encodeCompressed(clip, skeleton: skeleton),
        payload,
      );
      expect(String.fromCharCodes(payload.sublist(0, 8)), 'SLMOTION');
      final view = ByteData.sublistView(payload);
      expect(view.getUint16(8, Endian.little), 1);
      expect(view.getUint16(10, Endian.little), 0);
      expect(view.getUint32(12, Endian.little), 72);
      expect(view.getUint32(16, Endian.little), 1); // root track flag preserved
      final layout = _inspectSections(payload);
      expect(layout['sectionCount'], 9);
      expect(layout['tableBytes'], 9 * 32);
      expect(layout['totalLength'], payload.length);
      final sections = (layout['sections']! as Map)
          .cast<String, Map<String, int>>();
      expect(sections.keys.toList(), <String>[
        '1', '2', '3', '4', '5', '6', '7', '8', '9', //
      ]);
      for (final entry in sections.entries) {
        final section = entry.value;
        expect(section['flags'], 0, reason: 'section ${entry.key} flags');
        expect(section['reserved'], 0, reason: 'section ${entry.key} reserved');
        expect(section['offset']! % 8, 0, reason: 'section ${entry.key} align');
        expect(section['codec'], entry.key == '9' ? 2 : 1);
        expect(
          section['offset']! + section['length']!,
          lessThanOrEqualTo(payload.length),
        );
      }
      expect(sections['2']!['count'], 0);
      expect(sections['2']!['length'], 0);
      expect(sections['9']!['stride'], 0);
      expect(sections['9']!['count'], sections['9']!['length']);
      expect(sections['9']!['length']!, lessThan(payload.length - 72 - 9 * 32));
      final ids = sections.values.map((section) => section['offset']!).toList();
      expect(ids, orderedEquals(List<int>.of(ids)..sort()));
      expect(
        String.fromCharCodes(
          payload.sublist(
            sections['9']!['offset']!,
            sections['9']!['offset']! + 4,
          ),
        ),
        'SLQ1',
      );
      expect(
        motionHex(payload.sublist(40, 72)),
        motionSha256HexWithZeroedRange(payload, 40, 32),
      );

      final info = MotionClipCodec.inspect(payload);
      expect(info['format'], 'scene_locomotion.motion_clip');
      expect(info['codec'], 2);
      expect(info['id'], 'walk_loop');
      expect(info['skeletonFingerprint'], skeleton.fingerprint);
      expect(info['rootPolicy'], 'rootTrack');
      expect(info['contentId'], motionHex(payload.sublist(40, 72)));
      expect(info['byteLength'], payload.length);
      final counts = (info['counts']! as Map).cast<String, Object?>();
      expect(counts['sections'], 9);
      expect(counts['tracks'], isA<int>());
      expect(counts['tracks']! as int, greaterThan(20));
      expect(counts['markers'], 3);
      expect(counts['contactWindows'], 2);
      expect(counts['hasRootTrack'], isTrue);
      final infoSections = (info['sections']! as List)
          .cast<Map<String, Object?>>();
      expect(infoSections.last['id'], 9);
      expect(infoSections.last['name'], 'COMPRESSED');
      expect(infoSections.last['codec'], 2);
      expect(infoSections.last['known'], isTrue);
      final compressed = (info['compressed']! as Map).cast<String, Object?>();
      expect(compressed['clipId'], 'walk_loop');
      expect(compressed['skeletonFingerprint'], skeleton.fingerprint);
      expect(compressed['duration'], clip.duration);
      expect(compressed['trackCount'], counts['tracks']);
      expect(compressed['quantizedTrackCount'], greaterThan(0));
      final tracks = (info['tracks']! as List).cast<Map<String, Object?>>();
      expect(tracks.length, counts['tracks']);
      final storage = tracks.map((track) => track['storage']).toSet();
      expect(storage, containsAll(<String>['u16', 'u32']));
      expect(
        tracks.first.keys,
        containsAll(<String>[
          'jointIndex',
          'channel',
          'interpolation',
          'keys',
          'components',
          'storage',
          'precisionBits',
        ]),
      );

      expect(MotionClipDecode.isCompressedPayload(payload), isTrue);
      final body = MotionClipDecode.readBody(payload);
      expect(body.clipId, 'walk_loop');
      expect(body.trackCount, tracks.length);
      expect(body.quantizedTrackCount, compressed['quantizedTrackCount']);
    },
  );

  test('codec 1 output stays byte-identical and inspect reports codec 1', () {
    final rig = buildSerializationSkeleton();
    final fixtureBytes = File(
      'test/serialization/fixtures/clips/walk_rich.motion',
    ).readAsBytesSync();
    final decoded = MotionClipCodec.decode(fixtureBytes, skeleton: rig);
    expect(MotionClipCodec.encode(decoded), orderedEquals(fixtureBytes));
    final info = MotionClipCodec.inspect(fixtureBytes);
    expect(info['codec'], 1);
    expect(info.containsKey('compressed'), isFalse);
    final counts = (info['counts']! as Map).cast<String, Object?>();
    expect(counts['sections'], 8);
    expect(MotionClipDecode.isCompressedPayload(fixtureBytes), isFalse);
    expect(
      _exceptionCode(() => CompressedClipDecoder(fixtureBytes, skeleton: rig)),
      'motion.not_compressed',
    );
    expect(
      _exceptionCode(() => MotionClipDecode.readBody(fixtureBytes)),
      'motion.not_compressed',
    );
  });

  test(
    'codec 2 round-trips curves, markers, contacts, root, metadata and cubic/step tracks',
    () {
      final rig = buildSerializationSkeleton();
      final original = buildRichWalkClip(skeleton: rig);
      for (final profile in CompressionProfile.values) {
        final result = MotionCompressor.compress(
          clip: original,
          skeleton: rig,
          settings: CompressionSettings(profile: profile),
        );
        final decoded = result.clip;
        expect(decoded.id, original.id);
        expect(decoded.duration, original.duration);
        expect(decoded.skeletonFingerprint, original.skeletonFingerprint);
        expect(decoded.metadata, original.metadata);
        expect(decoded.curves.length, original.curves.length);
        for (var i = 0; i < original.curves.length; i++) {
          expect(decoded.curves[i].id, original.curves[i].id);
          expect(
            decoded.curves[i].interpolation,
            original.curves[i].interpolation,
          );
          expect(decoded.curves[i].times, original.curves[i].times);
          expect(decoded.curves[i].values, original.curves[i].values);
        }
        expect(decoded.markers.length, original.markers.length);
        for (var i = 0; i < original.markers.length; i++) {
          expect(decoded.markers[i].id, original.markers[i].id);
          expect(decoded.markers[i].time, original.markers[i].time);
          expect(decoded.markers[i].bone, original.markers[i].bone);
          expect(decoded.markers[i].side, original.markers[i].side);
          expect(decoded.markers[i].confidence, original.markers[i].confidence);
          expect(decoded.markers[i].metadata, original.markers[i].metadata);
        }
        expect(decoded.contactWindows.length, original.contactWindows.length);
        for (var i = 0; i < original.contactWindows.length; i++) {
          expect(decoded.contactWindows[i].id, original.contactWindows[i].id);
          expect(
            decoded.contactWindows[i].side,
            original.contactWindows[i].side,
          );
          expect(
            decoded.contactWindows[i].startTime,
            original.contactWindows[i].startTime,
          );
          expect(
            decoded.contactWindows[i].endTime,
            original.contactWindows[i].endTime,
          );
          expect(
            decoded.contactWindows[i].loaded,
            original.contactWindows[i].loaded,
          );
        }
        expect(decoded.rootTrack, isNotNull);
        expect(decoded.rootTrack!.jointIndex, original.rootTrack!.jointIndex);
        expect(decoded.rootTrack!.times, original.rootTrack!.times);
        expect(
          decoded.rootTrack!.translations,
          original.rootTrack!.translations,
        );
        expect(decoded.rootTrack!.rotations, original.rootTrack!.rotations);

        final originalSampler = ClipSampler(original, skeleton: rig);
        final decodedSampler = ClipSampler(decoded, skeleton: rig);
        final poseA = PoseBuffer(rig);
        final poseB = PoseBuffer(rig);
        final probes = <double>[
          0, 0.125, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, //
        ];
        for (final time in probes) {
          originalSampler.sampleAt(poseA, time);
          decodedSampler.sampleAt(poseB, time);
          if (profile == CompressionProfile.lossless) {
            expect(
              result.report.worstWorldErrorMetres,
              lessThanOrEqualTo(1e-9),
            );
            _expectPosePariy(poseA, poseB, rig);
          } else {
            _expectPosePariy(
              poseA,
              poseB,
              rig,
              translation: 0.005,
              scale: 0.001,
              angleDegrees: 0.5,
            );
          }
        }
        // Cubic, step and constant interpolation kinds survive on retained
        // tracks, and cubic spline data is stored losslessly.
        final rotationCubic = decoded.tracks.firstWhere(
          (track) =>
              track.jointIndex == 0 && track.channel == MotionChannel.rotation,
        );
        expect(rotationCubic.interpolation, MotionInterpolation.cubicSpline);
        expect(rotationCubic.times, original.tracks[1].times);
        expect(rotationCubic.values, original.tracks[1].values);
        final stepTrack = decoded.tracks.firstWhere(
          (track) =>
              track.jointIndex == 1 &&
              track.channel == MotionChannel.translation,
        );
        expect(stepTrack.interpolation, MotionInterpolation.step);
        expect(stepTrack.times, original.tracks[2].times);
        for (var i = 0; i < stepTrack.values.length; i++) {
          expect(
            (stepTrack.values[i] - original.tracks[2].values[i]).abs(),
            lessThanOrEqualTo(1e-5),
            reason: 'step value $i',
          );
        }
        // The constant identity rotation on joint 2 equals the rest rotation
        // and is therefore omitted by constant-channel removal.
        expect(
          decoded.tracks.any(
            (track) =>
                track.jointIndex == 2 &&
                track.channel == MotionChannel.rotation,
          ),
          isFalse,
        );
        final scaleTrack = decoded.tracks.firstWhere(
          (track) =>
              track.jointIndex == 2 && track.channel == MotionChannel.scale,
        );
        expect(scaleTrack.interpolation, MotionInterpolation.linear);
        expect(scaleTrack.times, original.tracks[4].times);
        final decodedInfo = MotionClipCodec.inspect(result.payload);
        expect(decodedInfo['codec'], 2);
        expect((decodedInfo['counts']! as Map)['curves'], 2);
        expect((decodedInfo['counts']! as Map)['markers'], 3);
        expect((decodedInfo['counts']! as Map)['contactWindows'], 2);
        expect((decodedInfo['counts']! as Map)['hasRootTrack'], isTrue);

        // Keeping constant channels preserves the single-key constant track.
        final kept = MotionCompressor.compress(
          clip: original,
          skeleton: rig,
          settings: CompressionSettings(
            profile: profile,
            removeConstantChannels: false,
          ),
        );
        final constantRotation = kept.clip.tracks.firstWhere(
          (track) =>
              track.jointIndex == 2 && track.channel == MotionChannel.rotation,
        );
        expect(constantRotation.interpolation, MotionInterpolation.constant);
        expect(constantRotation.times, original.tracks[3].times);
        expect(constantRotation.values, original.tracks[3].values);
      }
    },
  );

  test('zero-duration and empty-track compressed clips decode and sample', () {
    final translation = MotionTrack(
      jointIndex: skeleton.indexOfId('hips')!,
      channel: MotionChannel.translation,
      interpolation: MotionInterpolation.linear,
      times: Float64List.fromList(<double>[0]),
      values: Float64List.fromList(<double>[0.1, 1.2, 0.05]),
    );
    final rotation = MotionTrack(
      jointIndex: skeleton.indexOfId('wrist_l')!,
      channel: MotionChannel.rotation,
      interpolation: MotionInterpolation.constant,
      times: Float64List.fromList(<double>[0]),
      values: Float64List.fromList(<double>[
        0,
        0,
        0.3826834323650898,
        0.9238795325112867,
      ]),
    );
    final zeroClip = MotionClip(
      id: 'zero_duration',
      skeletonFingerprint: skeleton.fingerprint,
      duration: 0,
      tracks: <MotionTrack>[translation, rotation],
    );
    final zeroResult = MotionCompressor.compress(
      clip: zeroClip,
      skeleton: skeleton,
    );
    expect(zeroResult.clip.duration, 0);
    expect(zeroResult.clip.tracks.length, 2);
    final zeroDecoder = CompressedClipDecoder(
      zeroResult.payload,
      skeleton: skeleton,
    );
    expect(zeroDecoder.duration, 0);
    final buffer = PoseBuffer(skeleton);
    for (final time in <double>[0, 4.25, -3.0]) {
      zeroDecoder.sampleInto(buffer, time);
      final hips = skeleton.indexOfId('hips')!;
      final wrist = skeleton.indexOfId('wrist_l')!;
      expect(buffer.translations.sublist(hips * 3, hips * 3 + 3), <double>[
        0.1,
        1.2,
        0.05,
      ]);
      expect(
        _quatAngleDegrees(buffer.rotations, wrist * 4, rotation.values, 0),
        lessThanOrEqualTo(1e-9),
      );
    }

    final emptyClip = MotionClip(
      id: 'empty_tracks',
      skeletonFingerprint: skeleton.fingerprint,
      duration: 1,
    );
    final emptyResult = MotionCompressor.compress(
      clip: emptyClip,
      skeleton: skeleton,
    );
    expect(emptyResult.clip.tracks, isEmpty);
    expect(emptyResult.report.originalKeyCount, 0);
    expect(emptyResult.report.retainedKeyCount, 0);
    final info = MotionClipCodec.inspect(emptyResult.payload);
    expect(info['codec'], 2);
    expect((info['counts']! as Map)['tracks'], 0);
    final emptyDecoder = CompressedClipDecoder(
      emptyResult.payload,
      skeleton: skeleton,
    );
    emptyDecoder.sampleInto(buffer, 0.5);
    final reference = PoseBuffer(skeleton);
    _expectPosePariy(buffer, reference, skeleton);
  });

  test('corrupted, mismatched and non-compressed payload diagnostics', () {
    final clip = buildWalkLoopClip(skeleton);
    final payload = MotionClipCodec.encodeCompressed(clip, skeleton: skeleton);
    final v1 = MotionClipCodec.encode(clip);
    final other = buildCompressionSkeleton(); // same topology distinct instance
    expect(other.fingerprint, skeleton.fingerprint);
    final otherRig = SkeletonDefinition.build(
      joints: <SkeletonJointInput>[
        for (final joint in skeleton.joints)
          SkeletonJointInput(
            id: joint.id,
            name: joint.name,
            path: joint.path,
            parentId: joint.parent < 0 ? null : skeleton[joint.parent].id,
            restTranslation: joint.id == 'hips'
                ? <double>[0, 1.1, 0]
                : joint.restTranslation,
            restRotation: joint.restRotation,
            restScale: joint.restScale,
            tags: joint.tags,
          ),
      ],
    );
    expect(
      _exceptionCode(() => MotionClipCodec.decode(payload, skeleton: otherRig)),
      'motion.fingerprint_mismatch',
    );
    expect(
      _exceptionCode(() => CompressedClipDecoder(payload, skeleton: otherRig)),
      'motion.fingerprint_mismatch',
    );

    // Corrupted byte in the compressed body without resealing.
    final bodyOffset = _compressedBodyOffset(payload);
    final corrupt = Uint8List.fromList(payload);
    corrupt[bodyOffset + 8] ^= 0x01;
    expect(
      _exceptionCode(() => MotionClipCodec.inspect(corrupt)),
      'motion.checksum_mismatch',
    );
    expect(
      _exceptionCode(() => MotionClipCodec.decode(corrupt, skeleton: skeleton)),
      'motion.checksum_mismatch',
    );
    expect(
      _exceptionCode(() => CompressedClipDecoder(corrupt, skeleton: skeleton)),
      'motion.checksum_mismatch',
    );

    // Resealed body corruption is caught structurally.
    final badMagic = Uint8List.fromList(payload);
    badMagic[bodyOffset] = 0x58; // 'X'
    expect(
      _exceptionCode(() => MotionClipCodec.inspect(_reseal(badMagic))),
      'motion.invalid_descriptor',
    );
    expect(
      _exceptionCode(
        () => CompressedClipDecoder(_reseal(badMagic), skeleton: skeleton),
      ),
      'motion.invalid_descriptor',
    );

    // Locate first track record in the body: header 28 + strings + track header.
    final view = ByteData.sublistView(payload);
    final fpLen = view.getUint32(bodyOffset + 16, Endian.little);
    final idLen = view.getUint32(bodyOffset + 20, Endian.little);
    final trackOffset = bodyOffset + 32 + fpLen + idLen;
    final badQuant = Uint8List.fromList(payload);
    badQuant[trackOffset + 6] = 7; // invalid quantMode
    expect(
      _exceptionCode(() => MotionClipCodec.inspect(_reseal(badQuant))),
      'motion.invalid_descriptor',
    );
    expect(
      _exceptionCode(
        () => CompressedClipDecoder(_reseal(badQuant), skeleton: skeleton),
      ),
      'motion.invalid_descriptor',
    );
    final badJoint = Uint8List.fromList(payload);
    final lastTrackOffset = _lastTrackRecordOffset(payload);
    ByteData.sublistView(
      badJoint,
    ).setUint32(lastTrackOffset, 99, Endian.little);
    final resealedJoint = _reseal(badJoint);
    expect(
      MotionClipCodec.inspect(resealedJoint)['id'],
      'walk_loop',
      reason: 'inspect does not require a skeleton',
    );
    expect(
      _exceptionCode(
        () => MotionClipCodec.decode(resealedJoint, skeleton: skeleton),
      ),
      'motion.invalid_joint_index',
    );
    expect(
      _exceptionCode(
        () => CompressedClipDecoder(resealedJoint, skeleton: skeleton),
      ),
      'motion.invalid_joint_index',
    );

    final truncated = Uint8List.sublistView(payload, 0, payload.length - 8);
    expect(
      _exceptionCode(() => MotionClipCodec.inspect(truncated)),
      'motion.truncated',
    );
    expect(
      _exceptionCode(
        () => CompressedClipDecoder(truncated, skeleton: skeleton),
      ),
      'motion.truncated',
    );

    final v1DecoderError = _exceptionCode(
      () => CompressedClipDecoder(v1, skeleton: skeleton),
    );
    expect(v1DecoderError, 'motion.not_compressed');
    expect(
      _exceptionCode(
        () => MotionClipCodec.encodeCompressed(clip, skeleton: otherRig),
      ),
      'motion.fingerprint_mismatch',
    );
  });

  test(
    'direct-to-pose decoder matches the decoded clip, wraps times and has bounded seek cost',
    () {
      final clip = buildWalkLoopClip(skeleton);
      final payload = MotionCompressor.encode(clip: clip, skeleton: skeleton);
      final decoded = MotionClipCodec.decode(payload, skeleton: skeleton);
      final decoder = MotionClipDecode.decode(payload, skeleton: skeleton);
      expect(decoder.clipId, clip.id);
      expect(decoder.duration, clip.duration);
      expect(decoder.trackCount, decoded.tracks.length);
      expect(decoder.binarySearchCount, 0);
      final sampler = ClipSampler(decoded, skeleton: skeleton);
      final poseDecoder = PoseBuffer(skeleton);
      final poseClip = PoseBuffer(skeleton);
      final times = <double>[
        0, 0.013, 0.25, 0.6, 1.0, 1.333, 1.999, 2.0, //
        2.35, // wraps to 0.35
        -0.4, // wraps to 1.6
        6.5, // wraps to 0.5
      ];
      var previousSearches = 0;
      for (final time in times) {
        decoder.sampleInto(poseDecoder, time);
        sampler.sampleAt(poseClip, time);
        _expectPosePariy(poseDecoder, poseClip, skeleton);
        final delta = decoder.binarySearchCount - previousSearches;
        expect(
          delta,
          lessThanOrEqualTo(decoder.trackCount),
          reason: 'seek cost grew faster than one binary search per track',
        );
        previousSearches = decoder.binarySearchCount;
      }
      expect(decoder.binarySearchCount, greaterThan(0));

      // Direct write into caller pose slots: poisoned values reset, omitted
      // channels stay unauthored, arrays are reused.
      final caller = PoseBuffer(skeleton);
      final translationsArray = caller.translations;
      caller.setTranslation(skeleton.indexOfId('spine')!, 99, 99, 99);
      final neck = skeleton.indexOfId('neck')!;
      final chest = skeleton.indexOfId('chest')!;
      caller.setRotation(neck, 1, 0, 0, 0);
      caller.setScale(chest, 9, 9, 9);
      decoder.sampleInto(caller, 0.5);
      expect(identical(caller.translations, translationsArray), isTrue);
      expect(caller.authoredChannels[neck] & PoseBuffer.rotationChannel, 0);
      expect(caller.authoredChannels[chest] & PoseBuffer.scaleChannel, 0);
      expect(caller.scales.sublist(chest * 3, chest * 3 + 3), <double>[
        1,
        1,
        1,
      ]);
      expect(caller.rotations.sublist(neck * 4, neck * 4 + 4), <double>[
        0,
        0,
        0,
        1,
      ]);
      final spine = skeleton.indexOfId('spine')!;
      expect(caller.translations[spine * 3], isNot(99));

      // MotionClipDecode.sampleInto cold convenience path and decode.dart export.
      final convenience = PoseBuffer(skeleton);
      decode.MotionClipDecode.sampleInto(
        convenience,
        0.5,
        payload: payload,
        skeleton: skeleton,
      );
      _expectPosePariy(convenience, caller, skeleton);
      expect(decode.MotionClipDecode.isCompressedPayload(payload), isTrue);
      const settings = decode.CompressionSettings(
        profile: decode.CompressionProfile.lossless,
      );
      expect(settings.profile, CompressionProfile.lossless);

      expect(
        _exceptionCode(() => decoder.sampleInto(caller, double.nan)),
        'sampler.invalid_time',
      );
      final wrongSkeleton = SkeletonDefinition.build(
        joints: const <SkeletonJointInput>[
          SkeletonJointInput(
            id: 'only',
            name: 'only',
            path: 'only',
            restTranslation: <double>[0, 0, 0],
            restRotation: <double>[0, 0, 0, 1],
            restScale: <double>[1, 1, 1],
          ),
        ],
      );
      expect(
        _exceptionCode(
          () => decoder.sampleInto(PoseBuffer(wrongSkeleton), 0.5),
        ),
        'sampler.skeleton_mismatch',
      );
    },
  );

  test(
    'direct decoder rejects the same envelope, META/body and TRACKS violations as full decode',
    () async {
      final clip = buildWalkLoopClip(skeleton);
      final payload = MotionClipCodec.encodeCompressed(
        clip,
        skeleton: skeleton,
      );

      // Mutated META duration vs COMPRESSED body duration.
      final badDuration = _replaceMetaDuration(
        payload,
        from: '"duration":2.0',
        to: '"duration":3.0',
      );
      expect(
        _exceptionCode(() => MotionClipCodec.inspect(badDuration)),
        'motion.invalid_field',
      );
      expect(
        _exceptionCode(
          () => MotionClipCodec.decode(badDuration, skeleton: skeleton),
        ),
        'motion.invalid_field',
      );
      expect(
        _exceptionCode(
          () => CompressedClipDecoder(badDuration, skeleton: skeleton),
        ),
        'motion.invalid_field',
      );
      expect(
        _exceptionCode(() => MotionClipDecode.readBody(badDuration)),
        'motion.invalid_field',
      );

      // Mutated COMPRESSED-body clip id vs META id.
      final badBodyId = _replaceBodyString(
        payload,
        fingerprint: false,
        from: 'walk_loop',
        to: 'walk_loox',
      );
      expect(
        _exceptionCode(
          () => MotionClipCodec.decode(badBodyId, skeleton: skeleton),
        ),
        'motion.invalid_field',
      );
      expect(
        _exceptionCode(
          () => CompressedClipDecoder(badBodyId, skeleton: skeleton),
        ),
        'motion.invalid_field',
      );
      expect(
        _exceptionCode(() => MotionClipDecode.readBody(badBodyId)),
        'motion.invalid_field',
      );

      // Mutated COMPRESSED-body skeleton fingerprint vs META fingerprint.
      final badBodyFingerprint = _replaceBodyString(
        payload,
        fingerprint: true,
        from: skeleton.fingerprint,
        to: 'skel-v1-0000000000000000',
      );
      expect(
        _exceptionCode(
          () => MotionClipCodec.decode(badBodyFingerprint, skeleton: skeleton),
        ),
        'motion.invalid_field',
      );
      expect(
        _exceptionCode(
          () => CompressedClipDecoder(badBodyFingerprint, skeleton: skeleton),
        ),
        'motion.invalid_field',
      );

      // Non-empty TRACKS section alongside COMPRESSED.
      final nonEmptyTracks = _payloadWithNonEmptyTracks(payload);
      expect(
        _exceptionCode(() => MotionClipCodec.inspect(nonEmptyTracks)),
        'motion.invalid_descriptor',
      );
      expect(
        _exceptionCode(
          () => MotionClipCodec.decode(nonEmptyTracks, skeleton: skeleton),
        ),
        'motion.invalid_descriptor',
      );
      expect(
        _exceptionCode(
          () => CompressedClipDecoder(nonEmptyTracks, skeleton: skeleton),
        ),
        'motion.invalid_descriptor',
      );
      expect(
        _exceptionCode(() => MotionClipDecode.readBody(nonEmptyTracks)),
        'motion.invalid_descriptor',
      );

      // META required-field / root-policy mutations fail identically.
      final badUnits = _replaceMetaDuration(
        payload,
        from: '"angle":"radians"',
        to: '"angle":"degrees"',
      );
      expect(
        _exceptionCode(
          () => MotionClipCodec.decode(badUnits, skeleton: skeleton),
        ),
        'motion.invalid_metadata',
      );
      expect(
        _exceptionCode(
          () => CompressedClipDecoder(badUnits, skeleton: skeleton),
        ),
        'motion.invalid_metadata',
      );
      final badPolicy = _replaceMetaDuration(
        payload,
        from: '"rootPolicy":"rootTrack"',
        to: '"rootPolicy":"rootTracx"',
      );
      expect(
        _exceptionCode(
          () => MotionClipCodec.decode(badPolicy, skeleton: skeleton),
        ),
        'motion.invalid_root_policy',
      );
      expect(
        _exceptionCode(
          () => CompressedClipDecoder(badPolicy, skeleton: skeleton),
        ),
        'motion.invalid_root_policy',
      );

      // decodeFromSource dispatches codec 2 payloads through the same path.
      final sourceDecoded = await MotionClipCodec.decodeFromSource(
        () async => payload,
        skeleton: skeleton,
      );
      final directDecoded = MotionClipCodec.decode(payload, skeleton: skeleton);
      expect(sourceDecoded.id, directDecoded.id);
      expect(sourceDecoded.duration, directDecoded.duration);
      expect(sourceDecoded.tracks.length, directDecoded.tracks.length);
      for (var i = 0; i < sourceDecoded.tracks.length; i++) {
        final a = sourceDecoded.tracks[i];
        final b = directDecoded.tracks[i];
        expect(a.jointIndex, b.jointIndex);
        expect(a.channel, b.channel);
        expect(a.interpolation, b.interpolation);
        expect(a.times, b.times);
        expect(a.values, b.values);
      }
      expect(sourceDecoded.markers.length, clip.markers.length);
      expect(sourceDecoded.contactWindows.length, clip.contactWindows.length);
      expect(sourceDecoded.rootTrack, isNotNull);
    },
  );

  test('MotionLibrary transparently loads codec 2 payloads', () async {
    final clip = buildWalkLoopClip(skeleton);
    final payload = MotionCompressor.encode(clip: clip, skeleton: skeleton);
    final contentId = MotionClipCodec.inspect(payload)['contentId'] as String;
    final manifest = MotionManifest(
      skeletonFingerprint: skeleton.fingerprint,
      clips: <MotionClipEntry>[
        MotionClipEntry(
          id: clip.id,
          path: 'clips/${clip.id}.motion',
          contentId: contentId,
          byteLength: payload.length,
          duration: clip.duration,
        ),
      ],
    );
    final source = MemoryMotionByteSource(<String, Uint8List>{
      'motions/manifest.json': Uint8List.fromList(
        utf8.encode(manifest.toJsonString()),
      ),
      'motions/clips/${clip.id}.motion': payload,
    });
    final library = await MotionLibrary.open(
      skeleton: skeleton,
      source: source,
      manifestPath: 'motions/manifest.json',
    );
    expect(library.clipIds, <String>[clip.id]);
    final lease = await library.acquire(clip.id);
    expect(lease.clip.id, clip.id);
    expect(lease.clip.duration, clip.duration);
    expect(lease.clip.skeletonFingerprint, skeleton.fingerprint);
    expect(lease.clip.markers.length, clip.markers.length);
    expect(lease.clip.contactWindows.length, clip.contactWindows.length);
    final decodedTracks = lease.clip.tracks.fold<int>(
      0,
      (n, track) => n + track.values.lengthInBytes + track.times.lengthInBytes,
    );
    expect(library.stats.pinnedBytes, greaterThanOrEqualTo(decodedTracks));
    expect(
      () => lease.clip.tracks.first.values[0] = 99,
      throwsUnsupportedError,
    );
    expect(() => lease.clip.rootTrack!.times[0] = 1, throwsUnsupportedError);
    expect(lease.clip.rootTrack, isNotNull);
    final decoder = CompressedClipDecoder(payload, skeleton: skeleton);
    final fromLibrary = PoseBuffer(skeleton);
    final fromDecoder = PoseBuffer(skeleton);
    ClipSampler(lease.clip, skeleton: skeleton).sampleAt(fromLibrary, 0.5);
    decoder.sampleInto(fromDecoder, 0.5);
    _expectPosePariy(fromLibrary, fromDecoder, skeleton);
    lease.release();
    library.dispose();
  });
}
