import 'dart:convert';
import 'dart:typed_data';

import '../animation/motion_clip.dart';
import '../animation/motion_clip_decode.dart';
import '../skeleton/skeleton_definition.dart';
import 'motion_diagnostics.dart';
import 'motion_hash.dart';
import 'motion_json.dart';
import 'motion_limits.dart';
import 'motion_manifest.dart';

/// Magic bytes identifying a clip payload: ASCII `SLMOTION`.
const List<int> _magic = <int>[0x53, 0x4c, 0x4d, 0x4f, 0x54, 0x49, 0x4f, 0x4e];

const int _majorVersion = 1;
const int _minorVersion = 0;
const int _codecCanonical = 1;
const int _codecCompressed = 2;
const int _optionalSectionBit = 0x80000000;
const int _nullStringSentinel = 0xffffffff;
const int _wordBase = 0x100000000;

const int _sectionMeta = 1;
const int _sectionTracks = 2;
const int _sectionCurves = 3;
const int _sectionMarkers = 4;
const int _sectionContacts = 5;
const int _sectionRoot = 6;
const int _sectionStrings = 7;
const int _sectionData = 8;
const int _sectionCompressed = 9;

const List<int> _coreSectionOrder = <int>[
  _sectionMeta,
  _sectionTracks,
  _sectionCurves,
  _sectionMarkers,
  _sectionContacts,
  _sectionRoot,
  _sectionStrings,
  _sectionData,
];

const Map<int, String> _sectionNames = <int, String>{
  _sectionMeta: 'META',
  _sectionTracks: 'TRACKS',
  _sectionCurves: 'CURVES',
  _sectionMarkers: 'MARKERS',
  _sectionContacts: 'CONTACTS',
  _sectionRoot: 'ROOT',
  _sectionStrings: 'STRINGS',
  _sectionData: 'DATA',
  _sectionCompressed: 'COMPRESSED',
};

const Map<int, int> _sectionStrides = <int, int>{
  _sectionMeta: 0,
  _sectionTracks: motionClipTrackRecordBytes,
  _sectionCurves: motionClipCurveRecordBytes,
  _sectionMarkers: motionClipMarkerRecordBytes,
  _sectionContacts: motionClipContactRecordBytes,
  _sectionRoot: motionClipRootRecordBytes,
  _sectionStrings: 0,
  _sectionData: 0,
  _sectionCompressed: 0,
};

/// Versioned little-endian, animation-only clip payload codec.
///
/// The annotated layout, validation rules and extension/migration policy are
/// documented in `doc/formats/motion.md`. Encoding is deterministic: the same
/// [MotionClip] always produces identical bytes and the embedded content ID is
/// the SHA-256 digest of the payload with the 32-byte content ID field zeroed.
final class MotionClipCodec {
  MotionClipCodec._();

  static const int currentMajorVersion = _majorVersion;
  static const int currentMinorVersion = _minorVersion;
  static const int maxPayloadBytes = motionMaxPayloadBytes;

  /// Encodes [clip] into the canonical v1.0 little-endian payload.
  static Uint8List encode(MotionClip clip) {
    _validateClipForEncode(clip);
    final rootPolicy = _deriveRootPolicy(clip);
    final sourceTimebase = _deriveSourceTimebase(clip);
    final metadataReferences = _deriveMetadataReferences(clip);

    final metaMap = <String, Object?>{
      'id': clip.id,
      'skeletonFingerprint': clip.skeletonFingerprint,
      'duration': clip.duration,
      'units': _canonicalUnits(),
      'sourceTimebase': sourceTimebase,
      'rootPolicy': rootPolicy,
      'metadataReferences': metadataReferences,
      'metadata': clip.metadata,
    };
    final metaText = canonicalMotionJsonEncode(metaMap, fieldPath: r'$.meta');
    final metaBytes = Uint8List.fromList(utf8.encode(metaText));
    if (metaBytes.length > motionMaxMetadataBytes) {
      throwMotionFormatError(
        'motion.unsafe_size',
        'Clip metadata JSON is ${metaBytes.length} bytes; limit is '
            '$motionMaxMetadataBytes',
        fieldPath: r'$.meta',
      );
    }

    final dataBuilder = BytesBuilder(copy: false);
    final stringBuilder = BytesBuilder(copy: false);
    final stringCache = <String, _StringRef>{};

    _StringRef addString(String value) {
      final cached = stringCache[value];
      if (cached != null) return cached;
      final encoded = utf8.encode(value);
      if (encoded.length > motionMaxMetadataBytes ||
          stringBuilder.length + encoded.length > motionMaxMetadataBytes) {
        throwMotionFormatError(
          'motion.unsafe_size',
          'Clip string table exceeds the $motionMaxMetadataBytes byte limit',
          fieldPath: r'$.strings',
        );
      }
      final ref = _StringRef(stringBuilder.length, encoded.length);
      stringBuilder.add(encoded);
      stringCache[value] = ref;
      return ref;
    }

    final encodedTracks = <_EncodedTrack>[];
    for (var i = 0; i < clip.tracks.length; i++) {
      final track = clip.tracks[i];
      final channelCode = _channelCode(track.channel);
      final interpolationCode = _interpolationCode(track.interpolation);
      final componentCount = _componentCount(track.channel);
      final valueCount = track.values.length;
      final timeOffset = _appendFloat64(dataBuilder, track.times);
      final valueOffset = _appendFloat64(dataBuilder, track.values);
      encodedTracks.add(
        _EncodedTrack(
          track: track,
          channelCode: channelCode,
          interpolationCode: interpolationCode,
          componentCount: componentCount,
          valueCount: valueCount,
          timeOffset: timeOffset,
          timeLength: track.times.length * 8,
          valueOffset: valueOffset,
          valueLength: valueCount * 8,
        ),
      );
    }

    final encodedCurves = <_EncodedCurve>[];
    for (var i = 0; i < clip.curves.length; i++) {
      final curve = clip.curves[i];
      final interpolationCode = _interpolationCode(curve.interpolation);
      final idRef = addString(curve.id);
      final timeOffset = _appendFloat64(dataBuilder, curve.times);
      final valueOffset = _appendFloat64(dataBuilder, curve.values);
      encodedCurves.add(
        _EncodedCurve(
          curve: curve,
          interpolationCode: interpolationCode,
          id: idRef,
          valueCount: curve.values.length,
          timeOffset: timeOffset,
          timeLength: curve.times.length * 8,
          valueOffset: valueOffset,
          valueLength: curve.values.length * 8,
        ),
      );
    }

    final encodedMarkers = <_EncodedMarker>[];
    for (var i = 0; i < clip.markers.length; i++) {
      final marker = clip.markers[i];
      final idRef = addString(marker.id);
      final boneRef = marker.bone == null ? null : addString(marker.bone!);
      final sideRef = marker.side == null ? null : addString(marker.side!);
      final metadataText = canonicalMotionJsonEncode(
        marker.metadata,
        fieldPath: '\$.markers[$i].metadata',
      );
      final metadataRef = addString(metadataText);
      encodedMarkers.add(
        _EncodedMarker(
          marker: marker,
          id: idRef,
          bone: boneRef,
          side: sideRef,
          metadata: metadataRef,
        ),
      );
    }

    final encodedContacts = <_EncodedContact>[];
    for (var i = 0; i < clip.contactWindows.length; i++) {
      final contact = clip.contactWindows[i];
      encodedContacts.add(
        _EncodedContact(
          contact: contact,
          id: addString(contact.id),
          side: addString(contact.side),
        ),
      );
    }

    _EncodedRoot? encodedRoot;
    final rootTrack = clip.rootTrack;
    if (rootTrack != null) {
      final timeOffset = _appendFloat64(dataBuilder, rootTrack.times);
      final translationOffset = _appendFloat64(
        dataBuilder,
        rootTrack.translations,
      );
      final rotationOffset = _appendFloat64(dataBuilder, rootTrack.rotations);
      encodedRoot = _EncodedRoot(
        rootTrack: rootTrack,
        timeOffset: timeOffset,
        timeLength: rootTrack.times.length * 8,
        translationOffset: translationOffset,
        translationLength: rootTrack.translations.length * 8,
        rotationOffset: rotationOffset,
        rotationLength: rootTrack.rotations.length * 8,
      );
    }

    final dataBytes = dataBuilder.takeBytes();
    final stringBytes = stringBuilder.takeBytes();
    if (dataBytes.length > motionMaxPayloadBytes) {
      throwMotionFormatError(
        'motion.unsafe_size',
        'Clip data is ${dataBytes.length} bytes; limit is '
            '$motionMaxPayloadBytes',
        fieldPath: r'$.data',
      );
    }
    if (stringBytes.length > motionMaxMetadataBytes) {
      throwMotionFormatError(
        'motion.unsafe_size',
        'Clip string table is ${stringBytes.length} bytes; limit is '
            '$motionMaxMetadataBytes',
        fieldPath: r'$.strings',
      );
    }

    final lengths = <int, int>{
      _sectionMeta: metaBytes.length,
      _sectionTracks: encodedTracks.length * motionClipTrackRecordBytes,
      _sectionCurves: encodedCurves.length * motionClipCurveRecordBytes,
      _sectionMarkers: encodedMarkers.length * motionClipMarkerRecordBytes,
      _sectionContacts: encodedContacts.length * motionClipContactRecordBytes,
      _sectionRoot: encodedRoot == null ? 0 : motionClipRootRecordBytes,
      _sectionStrings: stringBytes.length,
      _sectionData: dataBytes.length,
    };
    final counts = <int, int>{
      _sectionMeta: 1,
      _sectionTracks: encodedTracks.length,
      _sectionCurves: encodedCurves.length,
      _sectionMarkers: encodedMarkers.length,
      _sectionContacts: encodedContacts.length,
      _sectionRoot: encodedRoot == null ? 0 : 1,
      _sectionStrings: stringBytes.length,
      _sectionData: dataBytes.length ~/ 8,
    };

    const sectionCount = 8;
    var cursor =
        motionClipHeaderBytes + sectionCount * motionClipSectionDescriptorBytes;
    final offsets = <int, int>{};
    for (final sectionId in _coreSectionOrder) {
      cursor = _align8(cursor);
      offsets[sectionId] = cursor;
      cursor += _align8(lengths[sectionId]!);
    }
    final totalLength = cursor;
    if (totalLength > motionMaxPayloadBytes) {
      throwMotionFormatError(
        'motion.unsafe_size',
        'Encoded clip is $totalLength bytes; limit is $motionMaxPayloadBytes',
        fieldPath: r'$',
      );
    }

    final out = Uint8List(totalLength);
    final view = ByteData.sublistView(out);
    out.setRange(0, _magic.length, _magic);
    view.setUint16(8, _majorVersion, Endian.little);
    view.setUint16(10, _minorVersion, Endian.little);
    view.setUint32(12, motionClipHeaderBytes, Endian.little);
    view.setUint32(16, encodedRoot == null ? 0 : 1, Endian.little);
    _writeUint64Le(view, 20, totalLength);
    view.setUint32(28, sectionCount, Endian.little);
    view.setUint32(32, motionClipHeaderBytes, Endian.little);
    view.setUint32(
      36,
      sectionCount * motionClipSectionDescriptorBytes,
      Endian.little,
    );
    // Content ID field (bytes 40..72) is filled after all other bytes exist.

    for (var i = 0; i < _coreSectionOrder.length; i++) {
      final sectionId = _coreSectionOrder[i];
      final descriptorOffset =
          motionClipHeaderBytes + i * motionClipSectionDescriptorBytes;
      view.setUint32(descriptorOffset, sectionId, Endian.little);
      view.setUint32(descriptorOffset + 4, _codecCanonical, Endian.little);
      view.setUint32(descriptorOffset + 8, 0, Endian.little);
      view.setUint32(descriptorOffset + 12, offsets[sectionId]!, Endian.little);
      view.setUint32(descriptorOffset + 16, lengths[sectionId]!, Endian.little);
      view.setUint32(descriptorOffset + 20, counts[sectionId]!, Endian.little);
      view.setUint32(
        descriptorOffset + 24,
        _sectionStrides[sectionId]!,
        Endian.little,
      );
      view.setUint32(descriptorOffset + 28, 0, Endian.little);
    }

    final metaOffset = offsets[_sectionMeta]!;
    out.setRange(metaOffset, metaOffset + metaBytes.length, metaBytes);
    final stringsOffset = offsets[_sectionStrings]!;
    out.setRange(
      stringsOffset,
      stringsOffset + stringBytes.length,
      stringBytes,
    );
    final dataOffset = offsets[_sectionData]!;
    out.setRange(dataOffset, dataOffset + dataBytes.length, dataBytes);

    final tracksOffset = offsets[_sectionTracks]!;
    for (var i = 0; i < encodedTracks.length; i++) {
      final encoded = encodedTracks[i];
      final recordOffset = tracksOffset + i * motionClipTrackRecordBytes;
      view.setUint32(recordOffset, encoded.track.jointIndex, Endian.little);
      view.setUint8(recordOffset + 4, encoded.channelCode);
      view.setUint8(recordOffset + 5, encoded.interpolationCode);
      view.setUint16(recordOffset + 6, 0, Endian.little);
      view.setUint32(
        recordOffset + 8,
        encoded.track.times.length,
        Endian.little,
      );
      view.setUint32(recordOffset + 12, encoded.valueCount, Endian.little);
      view.setUint32(recordOffset + 16, encoded.componentCount, Endian.little);
      view.setUint32(recordOffset + 20, _codecCanonical, Endian.little);
      view.setUint32(recordOffset + 24, _codecCanonical, Endian.little);
      view.setUint32(
        recordOffset + 28,
        dataOffset + encoded.timeOffset,
        Endian.little,
      );
      view.setUint32(recordOffset + 32, encoded.timeLength, Endian.little);
      view.setUint32(
        recordOffset + 36,
        dataOffset + encoded.valueOffset,
        Endian.little,
      );
      view.setUint32(recordOffset + 40, encoded.valueLength, Endian.little);
      view.setUint32(recordOffset + 44, 0, Endian.little);
    }

    final curvesOffset = offsets[_sectionCurves]!;
    for (var i = 0; i < encodedCurves.length; i++) {
      final encoded = encodedCurves[i];
      final recordOffset = curvesOffset + i * motionClipCurveRecordBytes;
      view.setUint32(
        recordOffset,
        stringsOffset + encoded.id.offset,
        Endian.little,
      );
      view.setUint32(recordOffset + 4, encoded.id.length, Endian.little);
      view.setUint8(recordOffset + 8, encoded.interpolationCode);
      view.setUint8(recordOffset + 9, 0);
      view.setUint8(recordOffset + 10, 0);
      view.setUint8(recordOffset + 11, 0);
      view.setUint32(
        recordOffset + 12,
        encoded.curve.times.length,
        Endian.little,
      );
      view.setUint32(recordOffset + 16, _codecCanonical, Endian.little);
      view.setUint32(recordOffset + 20, _codecCanonical, Endian.little);
      view.setUint32(
        recordOffset + 24,
        dataOffset + encoded.timeOffset,
        Endian.little,
      );
      view.setUint32(recordOffset + 28, encoded.timeLength, Endian.little);
      view.setUint32(
        recordOffset + 32,
        dataOffset + encoded.valueOffset,
        Endian.little,
      );
      view.setUint32(recordOffset + 36, encoded.valueLength, Endian.little);
    }

    final markersOffset = offsets[_sectionMarkers]!;
    for (var i = 0; i < encodedMarkers.length; i++) {
      final encoded = encodedMarkers[i];
      final recordOffset = markersOffset + i * motionClipMarkerRecordBytes;
      view.setUint32(
        recordOffset,
        stringsOffset + encoded.id.offset,
        Endian.little,
      );
      view.setUint32(recordOffset + 4, encoded.id.length, Endian.little);
      _writeOptionalString(view, recordOffset + 8, encoded.bone, stringsOffset);
      _writeOptionalString(
        view,
        recordOffset + 16,
        encoded.side,
        stringsOffset,
      );
      view.setFloat64(recordOffset + 24, encoded.marker.time, Endian.little);
      view.setFloat64(
        recordOffset + 32,
        encoded.marker.confidence,
        Endian.little,
      );
      view.setUint32(
        recordOffset + 40,
        stringsOffset + encoded.metadata.offset,
        Endian.little,
      );
      view.setUint32(recordOffset + 44, encoded.metadata.length, Endian.little);
    }

    final contactsOffset = offsets[_sectionContacts]!;
    for (var i = 0; i < encodedContacts.length; i++) {
      final encoded = encodedContacts[i];
      final recordOffset = contactsOffset + i * motionClipContactRecordBytes;
      view.setUint32(
        recordOffset,
        stringsOffset + encoded.id.offset,
        Endian.little,
      );
      view.setUint32(recordOffset + 4, encoded.id.length, Endian.little);
      view.setUint32(
        recordOffset + 8,
        stringsOffset + encoded.side.offset,
        Endian.little,
      );
      view.setUint32(recordOffset + 12, encoded.side.length, Endian.little);
      view.setFloat64(
        recordOffset + 16,
        encoded.contact.startTime,
        Endian.little,
      );
      view.setFloat64(
        recordOffset + 24,
        encoded.contact.endTime,
        Endian.little,
      );
      view.setUint8(recordOffset + 32, encoded.contact.loaded ? 1 : 0);
      for (var k = 33; k < 40; k++) {
        view.setUint8(recordOffset + k, 0);
      }
    }

    if (encodedRoot != null) {
      final recordOffset = offsets[_sectionRoot]!;
      view.setUint32(
        recordOffset,
        encodedRoot.rootTrack.jointIndex,
        Endian.little,
      );
      view.setUint32(recordOffset + 4, 0, Endian.little);
      view.setUint32(
        recordOffset + 8,
        encodedRoot.rootTrack.times.length,
        Endian.little,
      );
      view.setUint32(recordOffset + 12, _codecCanonical, Endian.little);
      view.setUint32(recordOffset + 16, _codecCanonical, Endian.little);
      view.setUint32(recordOffset + 20, _codecCanonical, Endian.little);
      view.setUint32(
        recordOffset + 24,
        dataOffset + encodedRoot.timeOffset,
        Endian.little,
      );
      view.setUint32(recordOffset + 28, encodedRoot.timeLength, Endian.little);
      view.setUint32(
        recordOffset + 32,
        dataOffset + encodedRoot.translationOffset,
        Endian.little,
      );
      view.setUint32(
        recordOffset + 36,
        encodedRoot.translationLength,
        Endian.little,
      );
      view.setUint32(
        recordOffset + 40,
        dataOffset + encodedRoot.rotationOffset,
        Endian.little,
      );
      view.setUint32(
        recordOffset + 44,
        encodedRoot.rotationLength,
        Endian.little,
      );
    }

    final digest = motionSha256BytesWithZeroedRange(out, 40, 32);
    out.setRange(40, 72, digest);
    return out;
  }

  /// Encodes [clip] as a codec 2 compressed payload: the canonical codec 1
  /// shell (META/TRACKS/CURVES/MARKERS/CONTACTS/ROOT/STRINGS/DATA with empty
  /// tracks) plus a `COMPRESSED` section (id 9, codec 2).
  ///
  /// Pose tracks are simplified and quantized by [MotionClipCompression] until
  /// [settings] world, angular, scale and root budgets hold. [decode] and
  /// [inspect] transparently accept both codec 1 and codec 2 payloads; the
  /// content ID remains the SHA-256 digest of the complete payload with the
  /// 32-byte header content-ID field treated as zero.
  static Uint8List encodeCompressed(
    MotionClip clip, {
    required SkeletonDefinition skeleton,
    CompressionSettings settings = const CompressionSettings(),
  }) {
    _validateClipForEncode(clip);
    if (clip.skeletonFingerprint != skeleton.fingerprint) {
      throwMotionFormatError(
        'motion.fingerprint_mismatch',
        'Clip rig fingerprint "${clip.skeletonFingerprint}" does not match '
            'skeleton fingerprint "${skeleton.fingerprint}"',
        resourceId: clip.id,
      );
    }
    final body = MotionClipCompression.encodeBody(
      clip: clip,
      skeleton: skeleton,
      settings: settings,
    ).bodyBytes;
    final shell = encode(
      MotionClip(
        id: clip.id,
        skeletonFingerprint: clip.skeletonFingerprint,
        duration: clip.duration,
        tracks: const <MotionTrack>[],
        curves: clip.curves,
        markers: clip.markers,
        contactWindows: clip.contactWindows,
        rootTrack: clip.rootTrack,
        metadata: clip.metadata,
      ),
    );
    return _assembleCompressedPayload(shell, body);
  }

  /// Decodes and validates [bytes], then constructs a [MotionClip] bound to
  /// [skeleton]'s fingerprint and joint indices. When loading from a catalog,
  /// pass [expectedEntry] to reject stale or swapped well-formed payloads.
  static MotionClip decode(
    Uint8List bytes, {
    required SkeletonDefinition skeleton,
    MotionClipEntry? expectedEntry,
  }) {
    Never mismatch(String field) => throwMotionFormatError(
      'motion.manifest_mismatch',
      'Clip payload does not match the manifest entry ($field).',
      fieldPath: field,
      resourceId: expectedEntry?.id,
      remediation: 'Load the manifest and clip from the same import.',
    );

    if (expectedEntry != null && bytes.length != expectedEntry.byteLength) {
      mismatch('byteLength');
    }
    final parsed = _parsePayload(bytes);
    if (parsed.skeletonFingerprint != skeleton.fingerprint) {
      throwMotionFormatError(
        'motion.fingerprint_mismatch',
        'Clip rig fingerprint "${parsed.skeletonFingerprint}" does not match '
            'skeleton fingerprint "${skeleton.fingerprint}"',
        resourceId: parsed.id,
        remediation: 'Load motion authored for this skeleton or retarget it.',
      );
    }
    if (expectedEntry != null) {
      if (parsed.id != expectedEntry.id) mismatch('id');
      if (parsed.duration != expectedEntry.duration) mismatch('duration');
      if (parsed.contentId != expectedEntry.contentId) mismatch('contentId');
    }
    final jointCount = skeleton.jointCount;
    if (parsed.compressedBody == null) {
      for (final track in parsed.tracks) {
        if (track.jointIndex >= jointCount) {
          throwMotionFormatError(
            'motion.invalid_joint_index',
            'Track jointIndex ${track.jointIndex} is out of range for '
                '$jointCount joints',
            resourceId: parsed.id,
            fieldPath: r'$.tracks.jointIndex',
          );
        }
      }
    }
    final root = parsed.rootTrack;
    if (root != null && root.jointIndex >= jointCount) {
      throwMotionFormatError(
        'motion.invalid_joint_index',
        'Root track jointIndex ${root.jointIndex} is out of range for '
            '$jointCount joints',
        resourceId: parsed.id,
        fieldPath: r'$.rootTrack.jointIndex',
      );
    }

    final view = ByteData.sublistView(bytes);
    final compressedBody = parsed.compressedBody;
    final tracks = compressedBody != null
        ? compressedBody.decodeTracks(skeleton, resourceId: parsed.id)
        : <MotionTrack>[
            for (final track in parsed.tracks)
              MotionTrack(
                jointIndex: track.jointIndex,
                channel: _channelFromCode(track.channelCode),
                interpolation: _interpolationFromCode(track.interpolationCode),
                times: _readFloat64s(view, track.timeOffset, track.keyCount),
                values: _readFloat64s(
                  view,
                  track.valueOffset,
                  track.valueCount,
                ),
              ),
          ];
    final curves = <ScalarCurve>[
      for (final curve in parsed.curves)
        ScalarCurve(
          id: curve.id,
          interpolation: _interpolationFromCode(curve.interpolationCode),
          times: _readFloat64s(view, curve.timeOffset, curve.timeCount),
          values: _readFloat64s(view, curve.valueOffset, curve.valueCount),
        ),
    ];
    final markers = <MotionMarker>[
      for (final marker in parsed.markers)
        MotionMarker(
          id: marker.id,
          time: marker.time,
          bone: marker.bone,
          side: marker.side,
          confidence: marker.confidence,
          metadata: freezeMotionMetadata(marker.metadata),
        ),
    ];
    final contacts = <ContactWindow>[
      for (final contact in parsed.contacts)
        ContactWindow(
          id: contact.id,
          side: contact.side,
          startTime: contact.startTime,
          endTime: contact.endTime,
          loaded: contact.loaded,
        ),
    ];
    RootMotionTrack? rootTrack;
    if (root != null) {
      rootTrack = RootMotionTrack(
        jointIndex: root.jointIndex,
        times: _readFloat64s(view, root.timeOffset, root.keyCount),
        translations: _readFloat64s(
          view,
          root.translationOffset,
          root.keyCount * 3,
        ),
        rotations: _readFloat64s(view, root.rotationOffset, root.keyCount * 4),
      );
    }
    return MotionClip(
      id: parsed.id,
      skeletonFingerprint: parsed.skeletonFingerprint,
      duration: parsed.duration,
      tracks: List<MotionTrack>.unmodifiable(tracks),
      curves: List<ScalarCurve>.unmodifiable(curves),
      markers: List<MotionMarker>.unmodifiable(markers),
      contactWindows: List<ContactWindow>.unmodifiable(contacts),
      rootTrack: rootTrack,
      metadata: parsed.metadata,
    );
  }

  /// Reads and validates a payload from a byte source without requiring the
  /// caller to pre-allocate a combined buffer.
  static Future<MotionClip> decodeFromSource(
    Future<Uint8List> Function() readBytes, {
    required SkeletonDefinition skeleton,
  }) async {
    final bytes = await readBytes();
    return decode(bytes, skeleton: skeleton);
  }

  /// Validates [bytes] and returns a human-readable inspection map without a
  /// [SkeletonDefinition]. Joint indices are only range-checked against the
  /// skeleton later in [decode].
  static Map<String, Object?> inspect(Uint8List bytes) {
    final parsed = _parsePayload(bytes);
    final compressedBody = parsed.compressedBody;
    final sections = <Object?>[];
    for (final section in parsed.allSections) {
      final isCore = _sectionNames.containsKey(section.id);
      sections.add(<String, Object?>{
        'id': section.id,
        'name': isCore
            ? _sectionNames[section.id]
            : 'optional:0x${section.id.toRadixString(16)}',
        'codec': section.codec,
        'offset': section.offset,
        'length': section.length,
        'count': section.count,
        'stride': section.stride,
        'known': isCore,
      });
    }
    return <String, Object?>{
      'format': 'scene_locomotion.motion_clip',
      'magic': 'SLMOTION',
      'major': _majorVersion,
      'minor': _minorVersion,
      'codec': compressedBody == null ? _codecCanonical : _codecCompressed,
      'contentId': parsed.contentId,
      'byteLength': bytes.length,
      'id': parsed.id,
      'skeletonFingerprint': parsed.skeletonFingerprint,
      'duration': parsed.duration,
      'units': parsed.units,
      'sourceTimebase': parsed.sourceTimebase,
      'rootPolicy': parsed.rootPolicy,
      'metadataReferences': parsed.metadataReferences,
      'metadata': parsed.metadata,
      if (compressedBody != null) 'compressed': compressedBody.inspectSummary(),
      'counts': <String, Object?>{
        'sections': parsed.allSections.length,
        'tracks': compressedBody == null
            ? parsed.tracks.length
            : compressedBody.trackCount,
        'curves': parsed.curves.length,
        'markers': parsed.markers.length,
        'contactWindows': parsed.contacts.length,
        'hasRootTrack': parsed.rootTrack != null,
      },
      'sections': sections,
      'tracks': compressedBody != null
          ? compressedBody.describeTracks()
          : <Object?>[
              for (final track in parsed.tracks)
                <String, Object?>{
                  'jointIndex': track.jointIndex,
                  'channel': _channelName(track.channelCode),
                  'interpolation': _interpolationName(track.interpolationCode),
                  'keys': track.keyCount,
                  'components': track.componentCount,
                },
            ],
      'rootTrack': parsed.rootTrack == null
          ? null
          : <String, Object?>{
              'jointIndex': parsed.rootTrack!.jointIndex,
              'keys': parsed.rootTrack!.keyCount,
            },
    };
  }
}

/// Rebuilds a canonical 9-section codec 2 payload around the codec 1 shell
/// sections (ids 1..8, with TRACKS empty) and the compressed body (id 9).
Uint8List _assembleCompressedPayload(Uint8List shell, Uint8List body) {
  final shellView = ByteData.sublistView(shell);
  final shellFlags = shellView.getUint32(16, Endian.little);
  final shellSections = shellView.getUint32(28, Endian.little);
  if (shellSections != _coreSectionOrder.length) {
    throwMotionFormatError(
      'motion.invalid_header',
      'Canonical shell must contain ${_coreSectionOrder.length} sections',
      fieldPath: r'$.sectionCount',
    );
  }
  final tableOffset = shellView.getUint32(32, Endian.little);
  final tableBytes = shellView.getUint32(36, Endian.little);
  if (tableOffset != motionClipHeaderBytes ||
      tableBytes != shellSections * motionClipSectionDescriptorBytes) {
    throwMotionFormatError(
      'motion.invalid_header',
      'Canonical shell section table is malformed',
      fieldPath: r'$.sectionTable',
    );
  }
  const sectionCount = 9;
  const tableSize = sectionCount * motionClipSectionDescriptorBytes;
  final bodies = <Uint8List>[];
  final descriptors = <List<int>>[];
  for (var i = 0; i < shellSections; i++) {
    final base = tableOffset + i * motionClipSectionDescriptorBytes;
    final id = shellView.getUint32(base, Endian.little);
    final codec = shellView.getUint32(base + 4, Endian.little);
    final flags = shellView.getUint32(base + 8, Endian.little);
    final offset = shellView.getUint32(base + 12, Endian.little);
    final length = shellView.getUint32(base + 16, Endian.little);
    final count = shellView.getUint32(base + 20, Endian.little);
    final stride = shellView.getUint32(base + 24, Endian.little);
    final reserved = shellView.getUint32(base + 28, Endian.little);
    if (flags != 0 || reserved != 0) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Canonical shell section descriptor flags must be zero',
        fieldPath: '\$.sections[$i]',
      );
    }
    bodies.add(Uint8List.sublistView(shell, offset, offset + length));
    descriptors.add(<int>[id, codec, offset, length, count, stride]);
  }
  bodies.add(body);
  descriptors.add(<int>[
    _sectionCompressed,
    _codecCompressed,
    0,
    body.length,
    body.length,
    0,
  ]);

  var cursor = motionClipHeaderBytes + tableSize;
  final offsets = <int>[];
  for (final descriptor in descriptors) {
    cursor = _align8(cursor);
    offsets.add(cursor);
    cursor += _align8(descriptor[3]);
  }
  final totalLength = cursor;
  if (totalLength > motionMaxPayloadBytes) {
    throwMotionFormatError(
      'motion.unsafe_size',
      'Encoded compressed clip is $totalLength bytes; limit is '
          '$motionMaxPayloadBytes',
      fieldPath: r'$',
    );
  }
  // Shell section bytes embed absolute payload offsets into STRINGS and DATA;
  // relocate them for the 9-section layout (the table grew by 32 bytes).
  final shellOffsets = <int, int>{
    for (final descriptor in descriptors)
      if (descriptor[0] >= _sectionMeta && descriptor[0] <= _sectionData)
        descriptor[0]: descriptor[2],
  };
  final newOffsets = <int, int>{
    for (var i = 0; i < descriptors.length; i++) descriptors[i][0]: offsets[i],
  };
  final stringDelta =
      newOffsets[_sectionStrings]! - shellOffsets[_sectionStrings]!;
  final dataDelta = newOffsets[_sectionData]! - shellOffsets[_sectionData]!;
  for (var i = 0; i < bodies.length; i++) {
    final id = descriptors[i][0];
    if (id != _sectionCurves &&
        id != _sectionMarkers &&
        id != _sectionContacts &&
        id != _sectionRoot) {
      continue;
    }
    final copy = Uint8List.fromList(bodies[i]);
    final copyView = ByteData.sublistView(copy);
    void shift(int byteOffset, int delta) {
      if (delta == 0) return;
      copyView.setUint32(
        byteOffset,
        copyView.getUint32(byteOffset, Endian.little) + delta,
        Endian.little,
      );
    }

    if (id == _sectionCurves) {
      for (var r = 0; r < descriptors[i][4]; r++) {
        final base = r * motionClipCurveRecordBytes;
        shift(base, stringDelta);
        shift(base + 24, dataDelta);
        shift(base + 32, dataDelta);
      }
    } else if (id == _sectionMarkers) {
      for (var r = 0; r < descriptors[i][4]; r++) {
        final base = r * motionClipMarkerRecordBytes;
        shift(base, stringDelta);
        if (copyView.getUint32(base + 12, Endian.little) != 0xffffffff) {
          shift(base + 8, stringDelta);
        }
        if (copyView.getUint32(base + 20, Endian.little) != 0xffffffff) {
          shift(base + 16, stringDelta);
        }
        shift(base + 40, stringDelta);
      }
    } else if (id == _sectionContacts) {
      for (var r = 0; r < descriptors[i][4]; r++) {
        final base = r * motionClipContactRecordBytes;
        shift(base, stringDelta);
        shift(base + 8, stringDelta);
      }
    } else if (id == _sectionRoot && descriptors[i][4] == 1) {
      shift(24, dataDelta);
      shift(32, dataDelta);
      shift(40, dataDelta);
    }
    bodies[i] = copy;
  }
  final out = Uint8List(totalLength);
  final view = ByteData.sublistView(out);
  out.setRange(0, _magic.length, _magic);
  view.setUint16(8, _majorVersion, Endian.little);
  view.setUint16(10, _minorVersion, Endian.little);
  view.setUint32(12, motionClipHeaderBytes, Endian.little);
  view.setUint32(16, shellFlags, Endian.little);
  _writeUint64Le(view, 20, totalLength);
  view.setUint32(28, sectionCount, Endian.little);
  view.setUint32(32, motionClipHeaderBytes, Endian.little);
  view.setUint32(36, tableSize, Endian.little);
  for (var i = 0; i < sectionCount; i++) {
    final descriptor = descriptors[i];
    final offset = offsets[i];
    final base = motionClipHeaderBytes + i * motionClipSectionDescriptorBytes;
    view.setUint32(base, descriptor[0], Endian.little);
    view.setUint32(base + 4, descriptor[1], Endian.little);
    view.setUint32(base + 8, 0, Endian.little);
    view.setUint32(base + 12, offset, Endian.little);
    view.setUint32(base + 16, descriptor[3], Endian.little);
    view.setUint32(base + 20, descriptor[4], Endian.little);
    view.setUint32(base + 24, descriptor[5], Endian.little);
    view.setUint32(base + 28, 0, Endian.little);
    out.setRange(offset, offset + bodies[i].length, bodies[i]);
  }
  final digest = motionSha256BytesWithZeroedRange(out, 40, 32);
  out.setRange(40, 72, digest);
  return out;
}

void _validateClipForEncode(MotionClip clip) {
  _validateIdString(clip.id, r'$.id', 'Clip id', code: 'motion.invalid_field');
  if (clip.skeletonFingerprint.isEmpty ||
      clip.skeletonFingerprint.length > motionMaxFingerprintLength ||
      _hasControl(clip.skeletonFingerprint)) {
    throwMotionFormatError(
      'motion.invalid_field',
      'skeletonFingerprint must be a printable string of at most '
          '$motionMaxFingerprintLength characters',
      fieldPath: r'$.skeletonFingerprint',
    );
  }
  if (!clip.duration.isFinite || clip.duration < 0) {
    throwMotionFormatError(
      'motion.non_finite',
      'Clip duration must be finite and non-negative',
      fieldPath: r'$.duration',
    );
  }
  validateMotionJsonValue(clip.metadata, fieldPath: r'$.metadata');
  _checkRecordLimit(
    clip.tracks.length,
    motionMaxTrackRecords,
    r'$.tracks',
    'Track',
  );
  _checkRecordLimit(
    clip.curves.length,
    motionMaxCurveRecords,
    r'$.curves',
    'Scalar curve',
  );
  _checkRecordLimit(
    clip.markers.length,
    motionMaxMarkerRecords,
    r'$.markers',
    'Marker',
  );
  _checkRecordLimit(
    clip.contactWindows.length,
    motionMaxContactRecords,
    r'$.contactWindows',
    'Contact window',
  );

  final zeroDuration = clip.duration == 0;
  var previousJoint = -1;
  var previousChannel = -1;
  for (var i = 0; i < clip.tracks.length; i++) {
    final track = clip.tracks[i];
    final path = '\$.tracks[$i]';
    final jointIndex = track.jointIndex;
    if (jointIndex < 0 || jointIndex > 0xffffffff) {
      throwMotionFormatError(
        'motion.invalid_track',
        'Track jointIndex $jointIndex is not a valid u32',
        fieldPath: '$path.jointIndex',
      );
    }
    final channel = _channelCode(track.channel);
    if (jointIndex < previousJoint ||
        (jointIndex == previousJoint && channel <= previousChannel)) {
      throwMotionFormatError(
        'motion.invalid_track_order',
        'Tracks must be strictly sorted by jointIndex then channel with no '
            'duplicate channel per joint',
        fieldPath: path,
      );
    }
    previousJoint = jointIndex;
    previousChannel = channel;
    final componentCount = _componentCount(track.channel);
    final multiplier = track.interpolation == MotionInterpolation.cubicSpline
        ? 3
        : 1;
    _checkKeyLimit(track.times.length, '$path.times', 'Track');
    final expectedValues = track.times.length * componentCount * multiplier;
    _validateTimes(track.times, '$path.times', allowEmpty: false);
    _validateKeyShape(
      track.times.length,
      track.interpolation,
      zeroDuration: zeroDuration,
      fieldPath: path,
    );
    if (track.values.length != expectedValues) {
      throwMotionFormatError(
        'motion.invalid_length',
        'Track values length ${track.values.length} does not match '
            '$expectedValues expected for ${track.times.length} key(s)',
        fieldPath: '$path.values',
      );
    }
    _validateFiniteValues(track.values, '$path.values');
  }

  for (var i = 0; i < clip.curves.length; i++) {
    final curve = clip.curves[i];
    final path = '\$.curves[$i]';
    _validateIdString(
      curve.id,
      '$path.id',
      'Scalar curve id',
      code: 'motion.invalid_field',
    );
    _interpolationCode(curve.interpolation);
    _checkKeyLimit(curve.times.length, '$path.times', 'Scalar curve');
    _validateTimes(curve.times, '$path.times', allowEmpty: false);
    _validateKeyShape(
      curve.times.length,
      curve.interpolation,
      zeroDuration: zeroDuration,
      fieldPath: path,
    );
    final multiplier = curve.interpolation == MotionInterpolation.cubicSpline
        ? 3
        : 1;
    final expectedValues = curve.times.length * multiplier;
    if (curve.values.length != expectedValues) {
      throwMotionFormatError(
        'motion.invalid_length',
        'Scalar curve values length ${curve.values.length} does not match '
            '$expectedValues expected for ${curve.times.length} key(s)',
        fieldPath: '$path.values',
      );
    }
    _validateFiniteValues(curve.values, '$path.values');
  }

  for (var i = 0; i < clip.markers.length; i++) {
    final marker = clip.markers[i];
    final path = '\$.markers[$i]';
    _validateIdString(
      marker.id,
      '$path.id',
      'Marker id',
      code: 'motion.invalid_field',
    );
    if (!marker.time.isFinite || !marker.confidence.isFinite) {
      throwMotionFormatError(
        'motion.non_finite',
        'Marker time and confidence must be finite',
        fieldPath: path,
      );
    }
    if (marker.time < 0) {
      throwMotionFormatError(
        'motion.invalid_range',
        'Marker time must be non-negative',
        fieldPath: '$path.time',
      );
    }
    validateMotionJsonValue(marker.metadata, fieldPath: '$path.metadata');
  }

  for (var i = 0; i < clip.contactWindows.length; i++) {
    final contact = clip.contactWindows[i];
    final path = '\$.contactWindows[$i]';
    _validateIdString(
      contact.id,
      '$path.id',
      'Contact window id',
      code: 'motion.invalid_field',
    );
    _validateContactTimes(contact.startTime, contact.endTime, path);
  }

  final rootTrack = clip.rootTrack;
  if (rootTrack != null) {
    if (rootTrack.jointIndex < 0 || rootTrack.jointIndex > 0xffffffff) {
      throwMotionFormatError(
        'motion.invalid_track',
        'Root track jointIndex ${rootTrack.jointIndex} is not a valid u32',
        fieldPath: r'$.rootTrack.jointIndex',
      );
    }
    _checkKeyLimit(rootTrack.times.length, r'$.rootTrack.times', 'Root track');
    _validateTimes(rootTrack.times, r'$.rootTrack.times', allowEmpty: false);
    if (zeroDuration && rootTrack.times.length != 1) {
      throwMotionFormatError(
        'motion.invalid_length',
        'Zero-duration clips allow only a single-key root track',
        fieldPath: r'$.rootTrack.times',
      );
    }
    if (rootTrack.translations.length != rootTrack.times.length * 3) {
      throwMotionFormatError(
        'motion.invalid_length',
        'Root translations length must be keys * 3',
        fieldPath: r'$.rootTrack.translations',
      );
    }
    if (rootTrack.rotations.length != rootTrack.times.length * 4) {
      throwMotionFormatError(
        'motion.invalid_length',
        'Root rotations length must be keys * 4',
        fieldPath: r'$.rootTrack.rotations',
      );
    }
    _validateFiniteValues(rootTrack.translations, r'$.rootTrack.translations');
    _validateFiniteValues(rootTrack.rotations, r'$.rootTrack.rotations');
  }

  // Preflight total data bytes before building buffers.
  var dataBytes = 0;
  void addBytes(int value) {
    dataBytes += value;
    if (dataBytes > motionMaxPayloadBytes) {
      throwMotionFormatError(
        'motion.unsafe_size',
        'Clip data exceeds the $motionMaxPayloadBytes byte limit',
        fieldPath: r'$.data',
      );
    }
  }

  for (final track in clip.tracks) {
    addBytes((track.times.length + track.values.length) * 8);
  }
  for (final curve in clip.curves) {
    addBytes((curve.times.length + curve.values.length) * 8);
  }
  if (rootTrack != null) {
    addBytes(
      (rootTrack.times.length +
              rootTrack.translations.length +
              rootTrack.rotations.length) *
          8,
    );
  }
}

void _validateTimes(
  Float64List times,
  String fieldPath, {
  required bool allowEmpty,
}) {
  if (!allowEmpty && times.isEmpty) {
    throwMotionFormatError(
      'motion.invalid_times',
      'Key times must contain at least one key',
      fieldPath: fieldPath,
    );
  }
  var previous = 0.0;
  for (var i = 0; i < times.length; i++) {
    final value = times[i];
    if (!value.isFinite) {
      throwMotionFormatError(
        'motion.non_finite',
        'Non-finite key time at index $i',
        fieldPath: '$fieldPath[$i]',
      );
    }
    if (value < 0) {
      throwMotionFormatError(
        'motion.invalid_times',
        'Key time must be non-negative (index $i: $value)',
        fieldPath: '$fieldPath[$i]',
      );
    }
    if (i > 0 && !(value > previous)) {
      throwMotionFormatError(
        'motion.invalid_times',
        'Key times must be strictly increasing (index $i: $value <= $previous)',
        fieldPath: '$fieldPath[$i]',
      );
    }
    previous = value;
  }
}

void _validateKeyShape(
  int keyCount,
  MotionInterpolation interpolation, {
  required bool zeroDuration,
  required String fieldPath,
}) {
  if (keyCount == 0) {
    throwMotionFormatError(
      'motion.invalid_times',
      'Channels must contain at least one key',
      fieldPath: '$fieldPath.times',
    );
  }
  if (zeroDuration && keyCount != 1) {
    throwMotionFormatError(
      'motion.invalid_length',
      'Zero-duration clips allow only single-key tracks and curves',
      fieldPath: '$fieldPath.times',
    );
  }
  if (interpolation == MotionInterpolation.constant && keyCount != 1) {
    throwMotionFormatError(
      'motion.invalid_length',
      'Constant tracks and curves must contain exactly one key',
      fieldPath: '$fieldPath.interpolation',
    );
  }
}

void _validateFiniteValues(Float64List values, String fieldPath) {
  for (var i = 0; i < values.length; i++) {
    if (!values[i].isFinite) {
      throwMotionFormatError(
        'motion.non_finite',
        'Non-finite value at index $i',
        fieldPath: '$fieldPath[$i]',
      );
    }
  }
}

void _validateContactTimes(double start, double end, String fieldPath) {
  if (!start.isFinite || !end.isFinite) {
    throwMotionFormatError(
      'motion.non_finite',
      'Contact window times must be finite',
      fieldPath: fieldPath,
    );
  }
  if (start < 0 || end < start) {
    throwMotionFormatError(
      'motion.invalid_range',
      'Contact window must satisfy 0 <= start <= end ($start, $end)',
      fieldPath: fieldPath,
    );
  }
}

int _align8(int value) => (value + 7) & ~7;

int _appendFloat64(BytesBuilder builder, Float64List values) {
  final offset = builder.length;
  final bytes = Uint8List(values.length * 8);
  final view = ByteData.sublistView(bytes);
  for (var i = 0; i < values.length; i++) {
    view.setFloat64(i * 8, values[i], Endian.little);
  }
  builder.add(bytes);
  return offset;
}

Float64List _readFloat64s(ByteData view, int offset, int count) {
  final out = Float64List(count);
  for (var i = 0; i < count; i++) {
    out[i] = view.getFloat64(offset + i * 8, Endian.little);
  }
  return out.asUnmodifiableView();
}

void _writeOptionalString(
  ByteData view,
  int offset,
  _StringRef? ref,
  int stringsSectionOffset,
) {
  if (ref == null) {
    view.setUint32(offset, 0, Endian.little);
    view.setUint32(offset + 4, _nullStringSentinel, Endian.little);
  } else {
    view.setUint32(offset, stringsSectionOffset + ref.offset, Endian.little);
    view.setUint32(offset + 4, ref.length, Endian.little);
  }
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
  _ => throwMotionFormatError(
    'motion.invalid_descriptor',
    'Unknown channel code $code',
  ),
};

String _channelName(int code) => switch (code) {
  0 => 'translation',
  1 => 'rotation',
  2 => 'scale',
  _ => 'unknown',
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
  _ => throwMotionFormatError(
    'motion.invalid_descriptor',
    'Unknown interpolation code $code',
  ),
};

String _interpolationName(int code) => switch (code) {
  0 => 'constant',
  1 => 'step',
  2 => 'linear',
  3 => 'cubicSpline',
  _ => 'unknown',
};

int _componentCount(MotionChannel channel) =>
    channel == MotionChannel.rotation ? 4 : 3;

bool _hasControl(String value) {
  for (final unit in value.codeUnits) {
    if (unit < 0x20 || unit == 0x7f) return true;
  }
  return false;
}

Map<String, Object?> _canonicalUnits() => <String, Object?>{
  'time': 'seconds',
  'length': 'metres',
  'angle': 'radians',
};

String _deriveRootPolicy(MotionClip clip) {
  final String policy;
  if (!clip.metadata.containsKey('rootPolicy')) {
    policy = clip.rootTrack == null ? 'inPlace' : 'rootTrack';
  } else {
    final raw = clip.metadata['rootPolicy'];
    if (raw is! String || (raw != 'inPlace' && raw != 'rootTrack')) {
      throwMotionFormatError(
        'motion.invalid_root_policy',
        'metadata.rootPolicy must be "inPlace" or "rootTrack"',
        fieldPath: r'$.metadata.rootPolicy',
      );
    }
    policy = raw;
  }
  if (clip.rootTrack != null && policy != 'rootTrack') {
    throwMotionFormatError(
      'motion.invalid_root_policy',
      'A clip with a root track must declare rootPolicy "rootTrack"',
      fieldPath: r'$.metadata.rootPolicy',
    );
  }
  if (clip.rootTrack == null && policy != 'inPlace') {
    throwMotionFormatError(
      'motion.invalid_root_policy',
      'A clip without a root track must declare rootPolicy "inPlace"',
      fieldPath: r'$.metadata.rootPolicy',
    );
  }
  return policy;
}

Map<String, Object?> _deriveSourceTimebase(MotionClip clip) {
  if (!clip.metadata.containsKey('sourceTimebase')) {
    return <String, Object?>{'kind': 'seconds'};
  }
  final map = _asStringKeyedMap(
    clip.metadata['sourceTimebase'],
    r'$.metadata.sourceTimebase',
  );
  _validateSourceTimebase(map, r'$.metadata.sourceTimebase');
  return map;
}

Map<String, Object?> _deriveMetadataReferences(MotionClip clip) {
  if (!clip.metadata.containsKey('metadataReferences')) {
    return <String, Object?>{};
  }
  final map = _asStringKeyedMap(
    clip.metadata['metadataReferences'],
    r'$.metadata.metadataReferences',
  );
  _validateMetadataReferences(map, r'$.metadata.metadataReferences');
  return map;
}

Map<String, Object?> _asStringKeyedMap(Object? raw, String fieldPath) {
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

void _validateSourceTimebase(Map<String, Object?> value, String fieldPath) {
  validateMotionJsonValue(value, fieldPath: fieldPath);
  final kind = value['kind'];
  if (kind is! String ||
      (kind != 'seconds' && kind != 'frames' && kind != 'ticks')) {
    throwMotionFormatError(
      'motion.invalid_metadata',
      'sourceTimebase.kind must be "seconds", "frames" or "ticks"',
      fieldPath: '$fieldPath.kind',
    );
  }
  if (kind == 'frames') {
    final fps = value['fps'];
    if (fps is! num || !fps.isFinite || fps <= 0) {
      throwMotionFormatError(
        'motion.invalid_metadata',
        'Frame timebases require a positive finite fps',
        fieldPath: '$fieldPath.fps',
      );
    }
  }
  if (kind == 'ticks') {
    final ticks = value['ticksPerSecond'];
    if (ticks is! num || !ticks.isFinite || ticks <= 0) {
      throwMotionFormatError(
        'motion.invalid_metadata',
        'Tick timebases require a positive finite ticksPerSecond',
        fieldPath: '$fieldPath.ticksPerSecond',
      );
    }
  }
}

void _validateMetadataReferences(Map<String, Object?> value, String fieldPath) {
  validateMotionJsonValue(value, fieldPath: fieldPath);
  for (final entry in value.entries) {
    if (entry.key.isEmpty || _hasControl(entry.key)) {
      throwMotionFormatError(
        'motion.invalid_metadata',
        'Metadata reference names must be non-empty printable strings',
        fieldPath: '$fieldPath.${entry.key}',
      );
    }
    _validateReferenceValue(entry.value, '$fieldPath.${entry.key}');
  }
}

void _validateReferenceValue(Object? value, String fieldPath) {
  if (value is String) {
    if (_looksLikePlatformPath(value)) {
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
      _validateReferenceValue(value[i], '$fieldPath[$i]');
    }
    return;
  }
  if (value is Map) {
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is! String || _hasControl(key)) {
        throwMotionFormatError(
          'motion.invalid_metadata',
          'Metadata reference object keys must be printable strings',
          fieldPath: fieldPath,
        );
      }
      _validateReferenceValue(entry.value, '$fieldPath.$key');
    }
  }
}

bool _looksLikePlatformPath(String value) {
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

// ---------------------------------------------------------------------------
// Payload parser
// ---------------------------------------------------------------------------

final class _ParsedClip {
  _ParsedClip({
    required this.contentId,
    required this.id,
    required this.skeletonFingerprint,
    required this.duration,
    required this.units,
    required this.sourceTimebase,
    required this.rootPolicy,
    required this.metadataReferences,
    required this.metadata,
    required this.allSections,
    required this.tracks,
    required this.curves,
    required this.markers,
    required this.contacts,
    required this.rootTrack,
    required this.compressedBody,
  });

  final String contentId;
  final String id;
  final String skeletonFingerprint;
  final double duration;
  final Map<String, Object?> units;
  final Map<String, Object?> sourceTimebase;
  final String rootPolicy;
  final Map<String, Object?> metadataReferences;
  final Map<String, Object?> metadata;
  final List<_SectionInfo> allSections;
  final List<_TrackInfo> tracks;
  final List<_CurveInfo> curves;
  final List<_MarkerInfo> markers;
  final List<_ContactInfo> contacts;
  final _RootInfo? rootTrack;
  final CompressedClipBody? compressedBody;
}

final class _SectionInfo {
  const _SectionInfo({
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

final class _TrackInfo {
  const _TrackInfo({
    required this.jointIndex,
    required this.channelCode,
    required this.interpolationCode,
    required this.keyCount,
    required this.valueCount,
    required this.componentCount,
    required this.timeOffset,
    required this.valueOffset,
  });

  final int jointIndex;
  final int channelCode;
  final int interpolationCode;
  final int keyCount;
  final int valueCount;
  final int componentCount;
  final int timeOffset;
  final int valueOffset;
}

final class _CurveInfo {
  const _CurveInfo({
    required this.id,
    required this.interpolationCode,
    required this.timeCount,
    required this.valueCount,
    required this.timeOffset,
    required this.valueOffset,
  });

  final String id;
  final int interpolationCode;
  final int timeCount;
  final int valueCount;
  final int timeOffset;
  final int valueOffset;
}

final class _MarkerInfo {
  const _MarkerInfo({
    required this.id,
    required this.bone,
    required this.side,
    required this.time,
    required this.confidence,
    required this.metadata,
  });

  final String id;
  final String? bone;
  final String? side;
  final double time;
  final double confidence;
  final Map<String, Object?> metadata;
}

final class _ContactInfo {
  const _ContactInfo({
    required this.id,
    required this.side,
    required this.startTime,
    required this.endTime,
    required this.loaded,
  });

  final String id;
  final String side;
  final double startTime;
  final double endTime;
  final bool loaded;
}

final class _RootInfo {
  const _RootInfo({
    required this.jointIndex,
    required this.keyCount,
    required this.timeOffset,
    required this.translationOffset,
    required this.rotationOffset,
  });

  final int jointIndex;
  final int keyCount;
  final int timeOffset;
  final int translationOffset;
  final int rotationOffset;
}

_ParsedClip _parsePayload(Uint8List bytes) {
  if (bytes.length > motionMaxPayloadBytes) {
    throwMotionFormatError(
      'motion.unsafe_size',
      'Clip payload is ${bytes.length} bytes; limit is $motionMaxPayloadBytes',
      fieldPath: r'$',
    );
  }
  if (bytes.length < motionClipHeaderBytes) {
    throwMotionFormatError(
      'motion.truncated',
      'Clip payload is ${bytes.length} bytes; header requires '
          '$motionClipHeaderBytes',
      fieldPath: r'$',
    );
  }
  final view = ByteData.sublistView(bytes);
  for (var i = 0; i < _magic.length; i++) {
    if (bytes[i] != _magic[i]) {
      throwMotionFormatError(
        'motion.bad_magic',
        'Clip payload magic does not match ASCII "SLMOTION"',
        fieldPath: r'$.magic',
      );
    }
  }
  final major = view.getUint16(8, Endian.little);
  final minor = view.getUint16(10, Endian.little);
  if (major != _majorVersion || minor > _minorVersion) {
    throwMotionFormatError(
      'motion.unsupported_version',
      'Unsupported clip format version $major.$minor; supported '
          '$_majorVersion.0..$_majorVersion.$_minorVersion',
      fieldPath: r'$.version',
      remediation: 'Upgrade the reader or re-export the clip.',
    );
  }
  final headerBytes = view.getUint32(12, Endian.little);
  if (headerBytes != motionClipHeaderBytes) {
    throwMotionFormatError(
      'motion.invalid_header',
      'headerBytes is $headerBytes; expected $motionClipHeaderBytes',
      fieldPath: r'$.headerBytes',
    );
  }
  final flags = view.getUint32(16, Endian.little);
  if ((flags & ~1) != 0) {
    throwMotionFormatError(
      'motion.unsupported_required_feature',
      'Unsupported required clip flags 0x${flags.toRadixString(16)}',
      fieldPath: r'$.flags',
      remediation: 'Upgrade the reader or re-export without unknown flags.',
    );
  }
  final rootFlag = (flags & 1) != 0;
  // Read the u64 little-endian totalLength as two u32 words; dart2js does not
  // support ByteData.getUint64. Any nonzero high word exceeds the byte limit.
  final totalLengthLow = view.getUint32(20, Endian.little);
  final totalLengthHigh = view.getUint32(24, Endian.little);
  if (totalLengthHigh != 0 || totalLengthLow > motionMaxPayloadBytes) {
    throwMotionFormatError(
      'motion.unsafe_size',
      'Declared clip length exceeds the $motionMaxPayloadBytes byte limit',
      fieldPath: r'$.totalLength',
    );
  }
  final totalLength = totalLengthLow;
  if (totalLength > bytes.length) {
    throwMotionFormatError(
      'motion.truncated',
      'Clip declares $totalLength bytes but only ${bytes.length} are present',
      fieldPath: r'$.totalLength',
    );
  }
  if (totalLength < bytes.length) {
    throwMotionFormatError(
      'motion.invalid_range',
      'Clip declares $totalLength bytes but ${bytes.length} were supplied',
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
  if (tableEnd > totalLength) {
    throwMotionFormatError(
      'motion.invalid_range',
      'Section table ends at $tableEnd beyond payload length $totalLength',
      fieldPath: r'$.sectionTable',
    );
  }
  final storedContentId = motionHex(bytes.sublist(40, 72));
  final computedContentId = motionSha256HexWithZeroedRange(bytes, 40, 32);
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

  final allSections = <_SectionInfo>[];
  final sections = <int, _SectionInfo>{};
  for (var i = 0; i < sectionCount; i++) {
    final descriptorOffset = tableOffset + i * motionClipSectionDescriptorBytes;
    final id = view.getUint32(descriptorOffset, Endian.little);
    final codec = view.getUint32(descriptorOffset + 4, Endian.little);
    final sectionFlags = view.getUint32(descriptorOffset + 8, Endian.little);
    final offset = view.getUint32(descriptorOffset + 12, Endian.little);
    final length = view.getUint32(descriptorOffset + 16, Endian.little);
    final count = view.getUint32(descriptorOffset + 20, Endian.little);
    final stride = view.getUint32(descriptorOffset + 24, Endian.little);
    final reserved = view.getUint32(descriptorOffset + 28, Endian.little);
    if (sectionFlags != 0 || reserved != 0) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Section descriptor flags and reserved fields must be zero',
        fieldPath: '\$.sections[$i]',
      );
    }
    if (offset < tableEnd ||
        offset > totalLength ||
        (offset & 7) != 0 ||
        length > totalLength - offset) {
      throwMotionFormatError(
        'motion.invalid_range',
        'Section $id range [$offset, +$length) is outside the payload or '
            'misaligned',
        fieldPath: '\$.sections[$i]',
      );
    }
    final isCore = _sectionNames.containsKey(id);
    if (!isCore) {
      if ((id & _optionalSectionBit) == 0) {
        throwMotionFormatError(
          'motion.unsupported_required_feature',
          'Unknown required section id $id',
          fieldPath: '\$.sections[$i]',
          remediation: 'Upgrade the reader or remove the required section.',
        );
      }
      allSections.add(
        _SectionInfo(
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
    final expectedCodec = id == _sectionCompressed
        ? _codecCompressed
        : _codecCanonical;
    if (codec != expectedCodec) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Unsupported codec $codec for section ${_sectionNames[id]}',
        fieldPath: '\$.sections[$i].codec',
      );
    }
    if (stride != _sectionStrides[id]) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Section ${_sectionNames[id]} stride $stride must be '
            '${_sectionStrides[id]}',
        fieldPath: '\$.sections[$i].stride',
      );
    }
    final info = _SectionInfo(
      id: id,
      codec: codec,
      offset: offset,
      length: length,
      count: count,
      stride: stride,
    );
    switch (id) {
      case _sectionMeta:
        if (count != 1 || length == 0 || length > motionMaxMetadataBytes) {
          throwMotionFormatError(
            'motion.invalid_descriptor',
            'META section count/length are invalid',
            fieldPath: '\$.sections[$i]',
          );
        }
      case _sectionTracks:
        _validateRecordSection(
          info,
          limit: motionMaxTrackRecords,
          recordBytes: motionClipTrackRecordBytes,
          name: _sectionNames[id]!,
        );
      case _sectionCurves:
        _validateRecordSection(
          info,
          limit: motionMaxCurveRecords,
          recordBytes: motionClipCurveRecordBytes,
          name: _sectionNames[id]!,
        );
      case _sectionMarkers:
        _validateRecordSection(
          info,
          limit: motionMaxMarkerRecords,
          recordBytes: motionClipMarkerRecordBytes,
          name: _sectionNames[id]!,
        );
      case _sectionContacts:
        _validateRecordSection(
          info,
          limit: motionMaxContactRecords,
          recordBytes: motionClipContactRecordBytes,
          name: _sectionNames[id]!,
        );
      case _sectionRoot:
        if (count > 1 ||
            length != count * motionClipRootRecordBytes ||
            (count == 1) != rootFlag) {
          throwMotionFormatError(
            'motion.invalid_descriptor',
            'ROOT section count/flags are inconsistent',
            fieldPath: '\$.sections[$i]',
          );
        }
      case _sectionStrings:
        if (count != length || length > motionMaxMetadataBytes) {
          throwMotionFormatError(
            'motion.invalid_descriptor',
            'STRINGS section count/length are invalid',
            fieldPath: '\$.sections[$i]',
          );
        }
      case _sectionData:
        if ((length & 7) != 0 || count != length ~/ 8) {
          throwMotionFormatError(
            'motion.invalid_descriptor',
            'DATA section must contain f64 elements and count == length / 8',
            fieldPath: '\$.sections[$i]',
          );
        }
      case _sectionCompressed:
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
  for (final id in _coreSectionOrder) {
    if (!sections.containsKey(id)) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Missing required section ${_sectionNames[id]}',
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

  final metaSection = sections[_sectionMeta]!;
  final metaBytes = Uint8List.sublistView(
    bytes,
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
  final meta = _asStringKeyedMap(decodedMeta, r'$.meta');
  if (meta.containsKey('requiredExtensions')) {
    _rejectRequiredExtensions(meta['requiredExtensions']);
  }
  final id = _requireMetaString(
    meta,
    'id',
    allowEmpty: false,
    maxLength: motionMaxClipIdLength,
  );
  final skeletonFingerprint = _requireMetaString(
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
  final duration = rawDuration.toDouble();
  if (!duration.isFinite || duration < 0) {
    throwMotionFormatError(
      'motion.non_finite',
      'META duration must be finite and non-negative',
      fieldPath: r'$.meta.duration',
    );
  }
  final units = _parseUnits(meta['units']);
  final sourceTimebase = _parseSourceTimebase(meta['sourceTimebase']);
  final rootPolicy = _requireMetaString(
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
  final metadataReferences = _parseMetadataReferences(
    meta['metadataReferences'],
  );
  final metadata = _parseMetadata(meta['metadata']);
  _validateMetaConsistency(
    meta,
    metadata,
    rootPolicy,
    sourceTimebase,
    metadataReferences,
  );

  final dataSection = sections[_sectionData]!;
  final stringsSection = sections[_sectionStrings]!;
  final dataEnd = dataSection.offset + dataSection.length;
  final stringsEnd = stringsSection.offset + stringsSection.length;

  void validateArrayRange(int offset, int length, String fieldPath) {
    if ((offset & 7) != 0 ||
        offset < dataSection.offset ||
        offset > dataEnd ||
        length > dataEnd - offset) {
      throwMotionFormatError(
        'motion.invalid_range',
        'Data range [$offset, +$length) is outside the DATA section or '
            'misaligned',
        fieldPath: fieldPath,
      );
    }
  }

  String readStringRef(int offset, int length, String fieldPath) {
    if (length == _nullStringSentinel) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Unexpected null string reference',
        fieldPath: fieldPath,
      );
    }
    if (offset < stringsSection.offset ||
        offset > stringsEnd ||
        length > stringsEnd - offset) {
      throwMotionFormatError(
        'motion.invalid_range',
        'String range [$offset, +$length) is outside the STRINGS section',
        fieldPath: fieldPath,
      );
    }
    try {
      return utf8.decode(
        Uint8List.sublistView(bytes, offset, offset + length),
        allowMalformed: false,
      );
    } on FormatException {
      throwMotionFormatError(
        'motion.invalid_utf8',
        'String reference is not valid UTF-8',
        fieldPath: fieldPath,
      );
    }
  }

  String? readOptionalString(int offset, int length, String fieldPath) {
    if (length == _nullStringSentinel) {
      if (offset != 0) {
        throwMotionFormatError(
          'motion.invalid_descriptor',
          'Null string references must use offset 0',
          fieldPath: fieldPath,
        );
      }
      return null;
    }
    return readStringRef(offset, length, fieldPath);
  }

  void validateFloatArray(
    int offset,
    int count,
    String fieldPath, {
    required bool requireIncreasing,
    required String label,
  }) {
    validateArrayRange(offset, count * 8, fieldPath);
    var previous = 0.0;
    for (var i = 0; i < count; i++) {
      final value = view.getFloat64(offset + i * 8, Endian.little);
      if (!value.isFinite) {
        throwMotionFormatError(
          'motion.non_finite',
          'Non-finite $label value at index $i',
          fieldPath: '$fieldPath[$i]',
        );
      }
      if (requireIncreasing && value < 0) {
        throwMotionFormatError(
          'motion.invalid_times',
          '$label must be non-negative at index $i',
          fieldPath: '$fieldPath[$i]',
        );
      }
      if (requireIncreasing && i > 0 && !(value > previous)) {
        throwMotionFormatError(
          'motion.invalid_times',
          '$label must be strictly increasing at index $i',
          fieldPath: '$fieldPath[$i]',
        );
      }
      previous = value;
    }
  }

  final tracks = <_TrackInfo>[];
  final trackSection = sections[_sectionTracks]!;
  var previousJoint = -1;
  var previousChannel = -1;
  for (var i = 0; i < trackSection.count; i++) {
    final record = trackSection.offset + i * motionClipTrackRecordBytes;
    final fieldPath = '\$.tracks[$i]';
    final jointIndex = view.getUint32(record, Endian.little);
    final channel = view.getUint8(record + 4);
    final interpolation = view.getUint8(record + 5);
    final reserved16 = view.getUint16(record + 6, Endian.little);
    final keyCount = view.getUint32(record + 8, Endian.little);
    final valueCount = view.getUint32(record + 12, Endian.little);
    final componentCount = view.getUint32(record + 16, Endian.little);
    final timeCodec = view.getUint32(record + 20, Endian.little);
    final valueCodec = view.getUint32(record + 24, Endian.little);
    final timeOffset = view.getUint32(record + 28, Endian.little);
    final timeLength = view.getUint32(record + 32, Endian.little);
    final valueOffset = view.getUint32(record + 36, Endian.little);
    final valueLength = view.getUint32(record + 40, Endian.little);
    final reserved = view.getUint32(record + 44, Endian.little);
    if (reserved16 != 0 || reserved != 0) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Track reserved fields must be zero',
        fieldPath: fieldPath,
      );
    }
    if (channel > 2) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Unknown channel code $channel',
        fieldPath: '$fieldPath.channel',
      );
    }
    if (interpolation > 3) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Unknown interpolation code $interpolation',
        fieldPath: '$fieldPath.interpolation',
      );
    }
    if (timeCodec != _codecCanonical || valueCodec != _codecCanonical) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Unsupported track codec ($timeCodec, $valueCodec)',
        fieldPath: fieldPath,
      );
    }
    final expectedComponents = channel == 1 ? 4 : 3;
    if (componentCount != expectedComponents) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Channel $channel requires $expectedComponents components, found '
            '$componentCount',
        fieldPath: '$fieldPath.componentCount',
      );
    }
    if (keyCount == 0) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Track must contain at least one key',
        fieldPath: fieldPath,
      );
    }
    if (keyCount > motionMaxTrackKeys) {
      throwMotionFormatError(
        'motion.unsafe_size',
        'Track declares $keyCount keys; limit is $motionMaxTrackKeys',
        fieldPath: fieldPath,
      );
    }
    if ((duration == 0 && keyCount != 1) ||
        (interpolation == 0 && keyCount != 1)) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Constant and zero-duration tracks require exactly one key',
        fieldPath: fieldPath,
      );
    }
    final multiplier = interpolation == 3 ? 3 : 1;
    final expectedValues = keyCount * componentCount * multiplier;
    if (valueCount != expectedValues) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Track valueCount $valueCount does not match $expectedValues expected',
        fieldPath: '$fieldPath.valueCount',
      );
    }
    if (timeLength != keyCount * 8 || valueLength != valueCount * 8) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Track byte lengths do not match element counts',
        fieldPath: fieldPath,
      );
    }
    if (jointIndex < previousJoint ||
        (jointIndex == previousJoint && channel <= previousChannel)) {
      throwMotionFormatError(
        'motion.invalid_track_order',
        'Tracks must be strictly sorted by jointIndex then channel',
        fieldPath: fieldPath,
      );
    }
    previousJoint = jointIndex;
    previousChannel = channel;
    validateFloatArray(
      timeOffset,
      keyCount,
      '$fieldPath.times',
      requireIncreasing: true,
      label: 'track time',
    );
    validateFloatArray(
      valueOffset,
      valueCount,
      '$fieldPath.values',
      requireIncreasing: false,
      label: 'track value',
    );
    tracks.add(
      _TrackInfo(
        jointIndex: jointIndex,
        channelCode: channel,
        interpolationCode: interpolation,
        keyCount: keyCount,
        valueCount: valueCount,
        componentCount: componentCount,
        timeOffset: timeOffset,
        valueOffset: valueOffset,
      ),
    );
  }

  final curves = <_CurveInfo>[];
  final curveSection = sections[_sectionCurves]!;
  for (var i = 0; i < curveSection.count; i++) {
    final record = curveSection.offset + i * motionClipCurveRecordBytes;
    final fieldPath = '\$.curves[$i]';
    final idOffset = view.getUint32(record, Endian.little);
    final idLength = view.getUint32(record + 4, Endian.little);
    final interpolation = view.getUint8(record + 8);
    final reserved = <int>[
      view.getUint8(record + 9),
      view.getUint8(record + 10),
      view.getUint8(record + 11),
    ];
    final keyCount = view.getUint32(record + 12, Endian.little);
    final timeCodec = view.getUint32(record + 16, Endian.little);
    final valueCodec = view.getUint32(record + 20, Endian.little);
    final timeOffset = view.getUint32(record + 24, Endian.little);
    final timeLength = view.getUint32(record + 28, Endian.little);
    final valueOffset = view.getUint32(record + 32, Endian.little);
    final valueLength = view.getUint32(record + 36, Endian.little);
    if (reserved.any((value) => value != 0)) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Curve reserved bytes must be zero',
        fieldPath: fieldPath,
      );
    }
    if (interpolation > 3) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Unknown interpolation code $interpolation',
        fieldPath: '$fieldPath.interpolation',
      );
    }
    if (timeCodec != _codecCanonical || valueCodec != _codecCanonical) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Unsupported curve codec ($timeCodec, $valueCodec)',
        fieldPath: fieldPath,
      );
    }
    if (keyCount == 0) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Scalar curve must contain at least one key',
        fieldPath: fieldPath,
      );
    }
    if (keyCount > motionMaxTrackKeys) {
      throwMotionFormatError(
        'motion.unsafe_size',
        'Scalar curve declares $keyCount keys; limit is $motionMaxTrackKeys',
        fieldPath: fieldPath,
      );
    }
    if ((duration == 0 && keyCount != 1) ||
        (interpolation == 0 && keyCount != 1)) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Constant and zero-duration curves require exactly one key',
        fieldPath: fieldPath,
      );
    }
    final multiplier = interpolation == 3 ? 3 : 1;
    final valueCount = keyCount * multiplier;
    if (timeLength != keyCount * 8 || valueLength != valueCount * 8) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Curve byte lengths do not match key counts',
        fieldPath: fieldPath,
      );
    }
    final id = readStringRef(idOffset, idLength, '$fieldPath.id');
    _validateIdString(
      id,
      '$fieldPath.id',
      'Scalar curve id',
      code: 'motion.invalid_descriptor',
    );
    validateFloatArray(
      timeOffset,
      keyCount,
      '$fieldPath.times',
      requireIncreasing: true,
      label: 'curve time',
    );
    validateFloatArray(
      valueOffset,
      valueCount,
      '$fieldPath.values',
      requireIncreasing: false,
      label: 'curve value',
    );
    curves.add(
      _CurveInfo(
        id: id,
        interpolationCode: interpolation,
        timeCount: keyCount,
        valueCount: valueCount,
        timeOffset: timeOffset,
        valueOffset: valueOffset,
      ),
    );
  }

  final markers = <_MarkerInfo>[];
  final markerSection = sections[_sectionMarkers]!;
  for (var i = 0; i < markerSection.count; i++) {
    final record = markerSection.offset + i * motionClipMarkerRecordBytes;
    final fieldPath = '\$.markers[$i]';
    final idOffset = view.getUint32(record, Endian.little);
    final idLength = view.getUint32(record + 4, Endian.little);
    final boneOffset = view.getUint32(record + 8, Endian.little);
    final boneLength = view.getUint32(record + 12, Endian.little);
    final sideOffset = view.getUint32(record + 16, Endian.little);
    final sideLength = view.getUint32(record + 20, Endian.little);
    final time = view.getFloat64(record + 24, Endian.little);
    final confidence = view.getFloat64(record + 32, Endian.little);
    final metadataOffset = view.getUint32(record + 40, Endian.little);
    final metadataLength = view.getUint32(record + 44, Endian.little);
    if (!time.isFinite || !confidence.isFinite) {
      throwMotionFormatError(
        'motion.non_finite',
        'Marker time and confidence must be finite',
        fieldPath: fieldPath,
      );
    }
    if (time < 0) {
      throwMotionFormatError(
        'motion.invalid_range',
        'Marker time must be non-negative',
        fieldPath: '$fieldPath.time',
      );
    }
    final id = readStringRef(idOffset, idLength, '$fieldPath.id');
    _validateIdString(
      id,
      '$fieldPath.id',
      'Marker id',
      code: 'motion.invalid_descriptor',
    );
    final bone = readOptionalString(boneOffset, boneLength, '$fieldPath.bone');
    final side = readOptionalString(sideOffset, sideLength, '$fieldPath.side');
    final metadataText = readStringRef(
      metadataOffset,
      metadataLength,
      '$fieldPath.metadata',
    );
    final decoded = decodeMotionJsonString(
      metadataText,
      code: 'motion.invalid_json',
      fieldPath: '$fieldPath.metadata',
    );
    final metadata = _asStringKeyedMap(decoded, '$fieldPath.metadata');
    validateMotionJsonValue(metadata, fieldPath: '$fieldPath.metadata');
    markers.add(
      _MarkerInfo(
        id: id,
        bone: bone,
        side: side,
        time: time,
        confidence: confidence,
        metadata: metadata,
      ),
    );
  }

  final contacts = <_ContactInfo>[];
  final contactSection = sections[_sectionContacts]!;
  for (var i = 0; i < contactSection.count; i++) {
    final record = contactSection.offset + i * motionClipContactRecordBytes;
    final fieldPath = '\$.contactWindows[$i]';
    final idOffset = view.getUint32(record, Endian.little);
    final idLength = view.getUint32(record + 4, Endian.little);
    final sideOffset = view.getUint32(record + 8, Endian.little);
    final sideLength = view.getUint32(record + 12, Endian.little);
    final startTime = view.getFloat64(record + 16, Endian.little);
    final endTime = view.getFloat64(record + 24, Endian.little);
    final loadedByte = view.getUint8(record + 32);
    for (var k = 33; k < 40; k++) {
      if (view.getUint8(record + k) != 0) {
        throwMotionFormatError(
          'motion.invalid_descriptor',
          'Contact window reserved bytes must be zero',
          fieldPath: fieldPath,
        );
      }
    }
    if (loadedByte != 0 && loadedByte != 1) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Contact loaded flag must be 0 or 1',
        fieldPath: '$fieldPath.loaded',
      );
    }
    _validateContactTimes(startTime, endTime, fieldPath);
    final id = readStringRef(idOffset, idLength, '$fieldPath.id');
    _validateIdString(
      id,
      '$fieldPath.id',
      'Contact window id',
      code: 'motion.invalid_descriptor',
    );
    final side = readStringRef(sideOffset, sideLength, '$fieldPath.side');
    contacts.add(
      _ContactInfo(
        id: id,
        side: side,
        startTime: startTime,
        endTime: endTime,
        loaded: loadedByte == 1,
      ),
    );
  }

  _RootInfo? rootTrack;
  final rootSection = sections[_sectionRoot]!;
  if (rootSection.count == 1) {
    const fieldPath = r'$.rootTrack';
    final record = rootSection.offset;
    final jointIndex = view.getUint32(record, Endian.little);
    final reserved = view.getUint32(record + 4, Endian.little);
    final keyCount = view.getUint32(record + 8, Endian.little);
    final timeCodec = view.getUint32(record + 12, Endian.little);
    final translationCodec = view.getUint32(record + 16, Endian.little);
    final rotationCodec = view.getUint32(record + 20, Endian.little);
    final timeOffset = view.getUint32(record + 24, Endian.little);
    final timeLength = view.getUint32(record + 28, Endian.little);
    final translationOffset = view.getUint32(record + 32, Endian.little);
    final translationLength = view.getUint32(record + 36, Endian.little);
    final rotationOffset = view.getUint32(record + 40, Endian.little);
    final rotationLength = view.getUint32(record + 44, Endian.little);
    if (reserved != 0) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Root track reserved field must be zero',
        fieldPath: fieldPath,
      );
    }
    if (timeCodec != _codecCanonical ||
        translationCodec != _codecCanonical ||
        rotationCodec != _codecCanonical) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Unsupported root track codec',
        fieldPath: fieldPath,
      );
    }
    if (keyCount == 0) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Root track must contain at least one key',
        fieldPath: fieldPath,
      );
    }
    if (keyCount > motionMaxTrackKeys) {
      throwMotionFormatError(
        'motion.unsafe_size',
        'Root track declares $keyCount keys; limit is $motionMaxTrackKeys',
        fieldPath: fieldPath,
      );
    }
    if (duration == 0 && keyCount != 1) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Zero-duration clips allow only a single-key root track',
        fieldPath: fieldPath,
      );
    }
    if (timeLength != keyCount * 8 ||
        translationLength != keyCount * 3 * 8 ||
        rotationLength != keyCount * 4 * 8) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'Root track byte lengths do not match key count',
        fieldPath: fieldPath,
      );
    }
    validateFloatArray(
      timeOffset,
      keyCount,
      '$fieldPath.times',
      requireIncreasing: true,
      label: 'root time',
    );
    validateFloatArray(
      translationOffset,
      keyCount * 3,
      '$fieldPath.translations',
      requireIncreasing: false,
      label: 'root translation',
    );
    validateFloatArray(
      rotationOffset,
      keyCount * 4,
      '$fieldPath.rotations',
      requireIncreasing: false,
      label: 'root rotation',
    );
    rootTrack = _RootInfo(
      jointIndex: jointIndex,
      keyCount: keyCount,
      timeOffset: timeOffset,
      translationOffset: translationOffset,
      rotationOffset: rotationOffset,
    );
  }
  if (rootTrack != null && rootPolicy != 'rootTrack') {
    throwMotionFormatError(
      'motion.invalid_root_policy',
      'ROOT section present but rootPolicy is "$rootPolicy"',
      fieldPath: r'$.meta.rootPolicy',
    );
  }
  if (rootTrack == null && rootPolicy != 'inPlace') {
    throwMotionFormatError(
      'motion.invalid_root_policy',
      'ROOT section missing but rootPolicy is "$rootPolicy"',
      fieldPath: r'$.meta.rootPolicy',
    );
  }

  CompressedClipBody? compressedBody;
  final compressedSection = sections[_sectionCompressed];
  if (compressedSection != null) {
    if (tracks.isNotEmpty) {
      throwMotionFormatError(
        'motion.invalid_descriptor',
        'TRACKS section must be empty when a COMPRESSED section is present',
        fieldPath: r'$.sections',
        resourceId: id,
      );
    }
    final bodyBytes = Uint8List.sublistView(
      bytes,
      compressedSection.offset,
      compressedSection.offset + compressedSection.length,
    );
    compressedBody = CompressedClipBody.parse(bodyBytes, resourceId: id);
    if (compressedBody.clipId != id ||
        compressedBody.skeletonFingerprint != skeletonFingerprint ||
        compressedBody.duration != duration) {
      throwMotionFormatError(
        'motion.invalid_field',
        'COMPRESSED body metadata does not match META clip id, fingerprint or '
            'duration',
        fieldPath: r'$.sections.COMPRESSED',
        resourceId: id,
      );
    }
  }

  return _ParsedClip(
    contentId: storedContentId,
    id: id,
    skeletonFingerprint: skeletonFingerprint,
    duration: duration,
    units: units,
    sourceTimebase: sourceTimebase,
    rootPolicy: rootPolicy,
    metadataReferences: metadataReferences,
    metadata: metadata,
    allSections: List<_SectionInfo>.unmodifiable(allSections),
    tracks: List<_TrackInfo>.unmodifiable(tracks),
    curves: List<_CurveInfo>.unmodifiable(curves),
    markers: List<_MarkerInfo>.unmodifiable(markers),
    contacts: List<_ContactInfo>.unmodifiable(contacts),
    rootTrack: rootTrack,
    compressedBody: compressedBody,
  );
}

void _validateRecordSection(
  _SectionInfo section, {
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

String _requireMetaString(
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
  if (value.length > maxLength || _hasControl(value)) {
    throwMotionFormatError(
      'motion.invalid_metadata',
      'META.$key must be a printable string of at most $maxLength characters',
      fieldPath: '\$.meta.$key',
    );
  }
  return value;
}

void _validateIdString(
  String value,
  String fieldPath,
  String label, {
  required String code,
}) {
  if (value.isEmpty ||
      value.length > motionMaxClipIdLength ||
      _hasControl(value)) {
    throwMotionFormatError(
      code,
      '$label must be a non-empty printable string of at most '
      '$motionMaxClipIdLength characters',
      fieldPath: fieldPath,
    );
  }
}

void _checkRecordLimit(int count, int limit, String fieldPath, String label) {
  if (count > limit) {
    throwMotionFormatError(
      'motion.unsafe_size',
      '$label count $count exceeds the $limit record limit',
      fieldPath: fieldPath,
    );
  }
}

void _checkKeyLimit(int count, String fieldPath, String label) {
  if (count > motionMaxTrackKeys) {
    throwMotionFormatError(
      'motion.unsafe_size',
      '$label declares $count keys; limit is $motionMaxTrackKeys',
      fieldPath: fieldPath,
    );
  }
}

void _writeUint64Le(ByteData view, int offset, int value) {
  final high = value ~/ _wordBase;
  final low = value - high * _wordBase;
  view.setUint32(offset, low, Endian.little);
  view.setUint32(offset + 4, high, Endian.little);
}

Map<String, Object?> _parseUnits(Object? raw) {
  final map = _asStringKeyedMap(raw, r'$.meta.units');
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
  return <String, Object?>{
    'time': 'seconds',
    'length': 'metres',
    'angle': 'radians',
  };
}

Map<String, Object?> _parseSourceTimebase(Object? raw) {
  final map = _asStringKeyedMap(raw, r'$.meta.sourceTimebase');
  _validateSourceTimebase(map, r'$.meta.sourceTimebase');
  return freezeMotionMetadata(map);
}

Map<String, Object?> _parseMetadataReferences(Object? raw) {
  if (raw == null) return const <String, Object?>{};
  final map = _asStringKeyedMap(raw, r'$.meta.metadataReferences');
  _validateMetadataReferences(map, r'$.meta.metadataReferences');
  return freezeMotionMetadata(map);
}

Map<String, Object?> _parseMetadata(Object? raw) {
  if (raw == null) return const <String, Object?>{};
  final map = _asStringKeyedMap(raw, r'$.meta.metadata');
  validateMotionJsonValue(map, fieldPath: r'$.meta.metadata');
  return freezeMotionMetadata(map);
}

void _validateMetaConsistency(
  Map<String, Object?> meta,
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

void _rejectRequiredExtensions(Object? raw) {
  if (raw == null) return;
  if (raw is! List) {
    throwMotionFormatError(
      'motion.invalid_metadata',
      'requiredExtensions must be a list of strings',
      fieldPath: r'$.meta.requiredExtensions',
    );
  }
  const supported = <String>{};
  for (var i = 0; i < raw.length; i++) {
    final extension = raw[i];
    if (extension is! String || extension.isEmpty) {
      throwMotionFormatError(
        'motion.invalid_metadata',
        'requiredExtensions entries must be non-empty strings',
        fieldPath: '\$.meta.requiredExtensions[$i]',
      );
    }
    if (!supported.contains(extension)) {
      throwMotionFormatError(
        'motion.unsupported_required_extension',
        'Clip requires unsupported extension "$extension"',
        fieldPath: '\$.meta.requiredExtensions[$i]',
        remediation: 'Upgrade the reader or re-export without this extension.',
      );
    }
  }
}

final class _StringRef {
  const _StringRef(this.offset, this.length);
  final int offset;
  final int length;
}

final class _EncodedTrack {
  const _EncodedTrack({
    required this.track,
    required this.channelCode,
    required this.interpolationCode,
    required this.componentCount,
    required this.valueCount,
    required this.timeOffset,
    required this.timeLength,
    required this.valueOffset,
    required this.valueLength,
  });

  final MotionTrack track;
  final int channelCode;
  final int interpolationCode;
  final int componentCount;
  final int valueCount;
  final int timeOffset;
  final int timeLength;
  final int valueOffset;
  final int valueLength;
}

final class _EncodedCurve {
  const _EncodedCurve({
    required this.curve,
    required this.interpolationCode,
    required this.id,
    required this.valueCount,
    required this.timeOffset,
    required this.timeLength,
    required this.valueOffset,
    required this.valueLength,
  });

  final ScalarCurve curve;
  final int interpolationCode;
  final _StringRef id;
  final int valueCount;
  final int timeOffset;
  final int timeLength;
  final int valueOffset;
  final int valueLength;
}

final class _EncodedMarker {
  const _EncodedMarker({
    required this.marker,
    required this.id,
    required this.bone,
    required this.side,
    required this.metadata,
  });

  final MotionMarker marker;
  final _StringRef id;
  final _StringRef? bone;
  final _StringRef? side;
  final _StringRef metadata;
}

final class _EncodedContact {
  const _EncodedContact({
    required this.contact,
    required this.id,
    required this.side,
  });

  final ContactWindow contact;
  final _StringRef id;
  final _StringRef side;
}

final class _EncodedRoot {
  const _EncodedRoot({
    required this.rootTrack,
    required this.timeOffset,
    required this.timeLength,
    required this.translationOffset,
    required this.translationLength,
    required this.rotationOffset,
    required this.rotationLength,
  });

  final RootMotionTrack rootTrack;
  final int timeOffset;
  final int timeLength;
  final int translationOffset;
  final int translationLength;
  final int rotationOffset;
  final int rotationLength;
}
