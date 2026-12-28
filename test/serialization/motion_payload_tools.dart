import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/src/serialization/motion_hash.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_limits.dart';

/// Test-only payload surgery helpers. Production code never imports this file.
Uint8List resealPayload(Uint8List bytes) {
  final copy = Uint8List.fromList(bytes);
  copy.fillRange(40, 72, 0);
  final digest = motionSha256BytesWithZeroedRange(copy, 40, 32);
  copy.setRange(40, 72, digest);
  return copy;
}

Uint8List mutatePayload(
  Uint8List source,
  void Function(ByteData view, Uint8List bytes) mutate, {
  bool reseal = true,
}) {
  final copy = Uint8List.fromList(source);
  mutate(ByteData.sublistView(copy), copy);
  return reseal ? resealPayload(copy) : copy;
}

final class SectionRecord {
  const SectionRecord({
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

List<SectionRecord> readSections(Uint8List bytes) {
  final view = ByteData.sublistView(bytes);
  final tableOffset = view.getUint32(32, Endian.little);
  final count = view.getUint32(28, Endian.little);
  return <SectionRecord>[
    for (var i = 0; i < count; i++)
      SectionRecord(
        id: view.getUint32(tableOffset + i * 32, Endian.little),
        codec: view.getUint32(tableOffset + i * 32 + 4, Endian.little),
        offset: view.getUint32(tableOffset + i * 32 + 12, Endian.little),
        length: view.getUint32(tableOffset + i * 32 + 16, Endian.little),
        count: view.getUint32(tableOffset + i * 32 + 20, Endian.little),
        stride: view.getUint32(tableOffset + i * 32 + 24, Endian.little),
      ),
  ];
}

SectionRecord sectionById(Uint8List bytes, int id) =>
    readSections(bytes).firstWhere((section) => section.id == id);

Uint8List sectionBytes(Uint8List bytes, int id) {
  final section = sectionById(bytes, id);
  return Uint8List.sublistView(
    bytes,
    section.offset,
    section.offset + section.length,
  );
}

final class ExtraSection {
  const ExtraSection({
    required this.id,
    required this.codec,
    required this.bytes,
    required this.count,
    required this.stride,
  });

  final int id;
  final int codec;
  final Uint8List bytes;
  final int count;
  final int stride;
}

/// Rebuilds a payload with replaced section bodies and optional extra sections,
/// preserving header flags and version, then reseals the content ID.
Uint8List rebuildPayload(
  Uint8List source, {
  Map<int, Uint8List> replacedSections = const <int, Uint8List>{},
  List<ExtraSection> extraSections = const <ExtraSection>[],
}) {
  final sourceView = ByteData.sublistView(source);
  final flags = sourceView.getUint32(16, Endian.little);
  final existing = readSections(source);
  final oldOffsets = <int, int>{
    for (final section in existing)
      if (section.id & 0x80000000 == 0) section.id: section.offset,
  };
  final descriptors = <SectionRecord>[];
  final bodies = <int, Uint8List>{};
  for (final section in existing) {
    if (section.id & 0x80000000 != 0) continue;
    final body =
        replacedSections[section.id] ??
        Uint8List.sublistView(
          source,
          section.offset,
          section.offset + section.length,
        );
    final count = switch (section.id) {
      1 => 1,
      2 || 3 || 4 || 5 || 6 => body.length ~/ section.stride,
      7 => body.length,
      8 => body.length ~/ 8,
      _ => section.count,
    };
    descriptors.add(
      SectionRecord(
        id: section.id,
        codec: section.codec,
        offset: 0,
        length: body.length,
        count: count,
        stride: section.stride,
      ),
    );
    bodies[section.id] = Uint8List.fromList(body);
  }
  for (final extra in extraSections) {
    descriptors.add(
      SectionRecord(
        id: extra.id,
        codec: extra.codec,
        offset: 0,
        length: extra.bytes.length,
        count: extra.count,
        stride: extra.stride,
      ),
    );
    bodies[extra.id] = Uint8List.fromList(extra.bytes);
  }

  const headerBytes = motionClipHeaderBytes;
  final sectionCount = descriptors.length;
  var cursor = headerBytes + sectionCount * 32;
  final offsets = <int>[];
  for (final descriptor in descriptors) {
    cursor = (cursor + 7) & ~7;
    offsets.add(cursor);
    cursor += (descriptor.length + 7) & ~7;
  }
  final totalLength = cursor;
  final newOffsets = <int, int>{
    for (var i = 0; i < descriptors.length; i++) descriptors[i].id: offsets[i],
  };
  final deltaStrings = (newOffsets[7] ?? 0) - (oldOffsets[7] ?? 0);
  final deltaData = (newOffsets[8] ?? 0) - (oldOffsets[8] ?? 0);
  void addOffset(ByteData bodyView, int offset, int delta) {
    if (delta == 0) return;
    bodyView.setUint32(
      offset,
      bodyView.getUint32(offset, Endian.little) + delta,
      Endian.little,
    );
  }

  for (final id in <int>[2, 3, 4, 5, 6]) {
    if (replacedSections.containsKey(id)) continue;
    final body = bodies[id];
    if (body == null) continue;
    final bodyView = ByteData.sublistView(body);
    switch (id) {
      case 2:
        for (var o = 0; o + 48 <= body.length; o += 48) {
          addOffset(bodyView, o + 28, deltaData);
          addOffset(bodyView, o + 36, deltaData);
        }
      case 3:
        for (var o = 0; o + 40 <= body.length; o += 40) {
          addOffset(bodyView, o, deltaStrings);
          addOffset(bodyView, o + 24, deltaData);
          addOffset(bodyView, o + 32, deltaData);
        }
      case 4:
        for (var o = 0; o + 48 <= body.length; o += 48) {
          addOffset(bodyView, o, deltaStrings);
          if (bodyView.getUint32(o + 12, Endian.little) != 0xffffffff) {
            addOffset(bodyView, o + 8, deltaStrings);
          }
          if (bodyView.getUint32(o + 20, Endian.little) != 0xffffffff) {
            addOffset(bodyView, o + 16, deltaStrings);
          }
          addOffset(bodyView, o + 40, deltaStrings);
        }
      case 5:
        for (var o = 0; o + 40 <= body.length; o += 40) {
          addOffset(bodyView, o, deltaStrings);
          addOffset(bodyView, o + 8, deltaStrings);
        }
      case 6:
        for (var o = 0; o + 48 <= body.length; o += 48) {
          addOffset(bodyView, o + 24, deltaData);
          addOffset(bodyView, o + 32, deltaData);
          addOffset(bodyView, o + 40, deltaData);
        }
    }
  }

  final out = Uint8List(totalLength);
  final view = ByteData.sublistView(out);
  out.setRange(0, 8, source.sublist(0, 8));
  view.setUint16(8, sourceView.getUint16(8, Endian.little), Endian.little);
  view.setUint16(10, sourceView.getUint16(10, Endian.little), Endian.little);
  view.setUint32(12, headerBytes, Endian.little);
  view.setUint32(16, flags, Endian.little);
  view.setUint32(20, totalLength, Endian.little);
  view.setUint32(24, 0, Endian.little);
  view.setUint32(28, sectionCount, Endian.little);
  view.setUint32(32, headerBytes, Endian.little);
  view.setUint32(36, sectionCount * 32, Endian.little);
  for (var i = 0; i < sectionCount; i++) {
    final descriptor = descriptors[i];
    final base = headerBytes + i * 32;
    view.setUint32(base, descriptor.id, Endian.little);
    view.setUint32(base + 4, descriptor.codec, Endian.little);
    view.setUint32(base + 8, 0, Endian.little);
    view.setUint32(base + 12, offsets[i], Endian.little);
    view.setUint32(base + 16, descriptor.length, Endian.little);
    view.setUint32(base + 20, descriptor.count, Endian.little);
    view.setUint32(base + 24, descriptor.stride, Endian.little);
    view.setUint32(base + 28, 0, Endian.little);
    final body = bodies[descriptor.id]!;
    out.setRange(offsets[i], offsets[i] + body.length, body);
  }
  return resealPayload(out);
}

Uint8List replaceMetaJson(
  Uint8List source,
  void Function(Map<String, Object?> meta) mutate,
) {
  final meta =
      (jsonDecode(utf8.decode(sectionBytes(source, 1)))
              as Map<Object?, Object?>)
          .cast<String, Object?>();
  mutate(meta);
  final encoded = Uint8List.fromList(utf8.encode(jsonEncode(meta)));
  return rebuildPayload(source, replacedSections: <int, Uint8List>{1: encoded});
}
