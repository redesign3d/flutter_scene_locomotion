import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_clip_codec.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_hash.dart';

import 'motion_fixtures.dart';

SceneLocomotionException expectFormatError(
  void Function() body,
  String expectedCode,
) {
  try {
    body();
  } on SceneLocomotionException catch (error) {
    expect(error.diagnostics, isNotEmpty);
    expect(error.diagnostics.first.stage, 'serialization');
    expect(error.diagnostics.first.code, expectedCode);
    return error;
  }
  fail('Expected SceneLocomotionException with code $expectedCode');
}

void expectFloat64ListEqual(
  Float64List actual,
  Float64List expected,
  String label,
) {
  expect(actual.length, expected.length, reason: '$label length');
  for (var i = 0; i < expected.length; i++) {
    expect(actual[i], expected[i], reason: '$label[$i]');
  }
}

void expectClipsEqual(MotionClip actual, MotionClip expected) {
  expect(actual.id, expected.id);
  expect(actual.skeletonFingerprint, expected.skeletonFingerprint);
  expect(actual.duration, expected.duration);
  expect(actual.metadata, expected.metadata);
  expect(actual.tracks, hasLength(expected.tracks.length));
  for (var i = 0; i < expected.tracks.length; i++) {
    final a = actual.tracks[i];
    final e = expected.tracks[i];
    expect(a.jointIndex, e.jointIndex, reason: 'track[$i].jointIndex');
    expect(a.channel, e.channel, reason: 'track[$i].channel');
    expect(a.interpolation, e.interpolation, reason: 'track[$i].interp');
    expectFloat64ListEqual(a.times, e.times, 'track[$i].times');
    expectFloat64ListEqual(a.values, e.values, 'track[$i].values');
  }
  expect(actual.curves, hasLength(expected.curves.length));
  for (var i = 0; i < expected.curves.length; i++) {
    final a = actual.curves[i];
    final e = expected.curves[i];
    expect(a.id, e.id);
    expect(a.interpolation, e.interpolation);
    expectFloat64ListEqual(a.times, e.times, 'curve[$i].times');
    expectFloat64ListEqual(a.values, e.values, 'curve[$i].values');
  }
  expect(actual.markers, hasLength(expected.markers.length));
  for (var i = 0; i < expected.markers.length; i++) {
    final a = actual.markers[i];
    final e = expected.markers[i];
    expect(a.id, e.id);
    expect(a.time, e.time);
    expect(a.bone, e.bone, reason: 'marker[$i].bone');
    expect(a.side, e.side, reason: 'marker[$i].side');
    expect(a.confidence, e.confidence);
    expect(a.metadata, e.metadata, reason: 'marker[$i].metadata');
  }
  expect(actual.contactWindows, hasLength(expected.contactWindows.length));
  for (var i = 0; i < expected.contactWindows.length; i++) {
    final a = actual.contactWindows[i];
    final e = expected.contactWindows[i];
    expect(a.id, e.id);
    expect(a.side, e.side);
    expect(a.startTime, e.startTime);
    expect(a.endTime, e.endTime);
    expect(a.loaded, e.loaded);
  }
  final aRoot = actual.rootTrack;
  final eRoot = expected.rootTrack;
  if (eRoot == null) {
    expect(aRoot, isNull);
  } else {
    expect(aRoot, isNotNull);
    expect(aRoot!.jointIndex, eRoot.jointIndex);
    expectFloat64ListEqual(aRoot.times, eRoot.times, 'root.times');
    expectFloat64ListEqual(
      aRoot.translations,
      eRoot.translations,
      'root.translations',
    );
    expectFloat64ListEqual(aRoot.rotations, eRoot.rotations, 'root.rotations');
  }
}

void main() {
  group('MotionClipCodec round-trip', () {
    test('lossless round-trip of rich fixture across all sections', () {
      final rig = buildSerializationSkeleton();
      final clip = buildRichWalkClip(skeleton: rig);
      final bytes = MotionClipCodec.encode(clip);
      final decoded = MotionClipCodec.decode(bytes, skeleton: rig);
      // Decoded clip must satisfy SL-005 validation.
      validateMotionClip(decoded, skeleton: rig);
      expectClipsEqual(decoded, clip);
      expect(decoded.rootTrack, isNotNull);
      expect(decoded.markers[1].bone, isNull);
      expect(decoded.markers[1].side, isNull);
      expect(decoded.markers[2].bone, '');
      expect(decoded.markers[2].side, '');
      expect(decoded.metadata['rootPolicy'], 'rootTrack');
      expect(decoded.metadata['sourceTimebase'], <String, Object?>{
        'kind': 'frames',
        'fps': 30,
        'nativeStartFrame': 5,
      });
    });

    test('round-trips simple in-place and zero-duration fixtures', () {
      final rig = buildSerializationSkeleton();
      for (final clip in <MotionClip>[
        buildSimpleIdleClip(skeleton: rig),
        buildZeroDurationClip(skeleton: rig),
      ]) {
        final bytes = MotionClipCodec.encode(clip);
        final decoded = MotionClipCodec.decode(bytes, skeleton: rig);
        validateMotionClip(decoded, skeleton: rig);
        expectClipsEqual(decoded, clip);
        final info = MotionClipCodec.inspect(bytes);
        expect(info['id'], clip.id);
        expect(info['rootPolicy'], 'inPlace');
        expect(info['sourceTimebase'], <String, Object?>{'kind': 'seconds'});
        expect(
          (info['metadata'] as Map<String, Object?>)['rootPolicy'],
          isNull,
        );
        // Default META fields are not injected into decoded metadata.
        expect(decoded.metadata.containsKey('sourceTimebase'), isFalse);
      }
      final zeroBytes = MotionClipCodec.encode(
        buildZeroDurationClip(skeleton: rig),
      );
      final zeroDecoded = MotionClipCodec.decode(zeroBytes, skeleton: rig);
      final sampler = ClipSampler(zeroDecoded, skeleton: rig);
      final poseA = PoseBuffer(rig);
      final poseB = PoseBuffer(rig);
      sampler.sampleAt(poseA, 0);
      sampler.sampleAt(poseB, 5);
      expect(poseB.translations, orderedEquals(poseA.translations));
      expect(sampler.sampleCurve(zeroDecoded.curves.single, 5), 1.0);
    });

    test('lossless sampling stays within SL-004/SL-005 budgets', () {
      final rig = buildSerializationSkeleton();
      final original = buildRichWalkClip(skeleton: rig);
      final bytes = MotionClipCodec.encode(original);
      final decoded = MotionClipCodec.decode(bytes, skeleton: rig);
      const positionBudget = 1e-4; // metres
      const rotationBudget = 0.05 * math.pi / 180; // radians
      const scaleBudget = 1e-4;
      const quaternionNormBudget = 1e-5;
      var maxPositionDelta = 0.0;
      var maxRotationDelta = 0.0;
      var maxScaleDelta = 0.0;
      var maxQuaternionNormError = 0.0;
      const sampleTimes = <double>[
        0,
        0.1,
        0.25,
        0.5,
        0.75,
        1.0,
        1.25,
        1.5,
        1.75,
        1.999,
        2.0,
      ];
      for (final time in sampleTimes) {
        final sourceSampler = ClipSampler(original, skeleton: rig);
        final decodedSampler = ClipSampler(decoded, skeleton: rig);
        final sourcePose = PoseBuffer(rig);
        final decodedPose = PoseBuffer(rig);
        sourceSampler.sampleAt(sourcePose, time);
        decodedSampler.sampleAt(decodedPose, time);
        for (var joint = 0; joint < rig.jointCount; joint++) {
          for (var c = 0; c < 3; c++) {
            final tv = sourcePose.translations[joint * 3 + c];
            final dv = decodedPose.translations[joint * 3 + c];
            expect(tv.isFinite, isTrue);
            expect(dv.isFinite, isTrue);
            maxPositionDelta = math.max(maxPositionDelta, (tv - dv).abs());
            final ts = sourcePose.scales[joint * 3 + c];
            final ds = decodedPose.scales[joint * 3 + c];
            maxScaleDelta = math.max(maxScaleDelta, (ts - ds).abs());
          }
          final so = joint * 4;
          var sourceNorm = 0.0;
          var decodedNorm = 0.0;
          for (var c = 0; c < 4; c++) {
            final tv = sourcePose.rotations[so + c];
            final dv = decodedPose.rotations[so + c];
            expect(tv.isFinite, isTrue);
            expect(dv.isFinite, isTrue);
            sourceNorm += tv * tv;
            decodedNorm += dv * dv;
            maxRotationDelta = math.max(maxRotationDelta, (tv - dv).abs());
          }
          maxQuaternionNormError = math.max(
            maxQuaternionNormError,
            (math.sqrt(sourceNorm) - 1).abs(),
          );
          maxQuaternionNormError = math.max(
            maxQuaternionNormError,
            (math.sqrt(decodedNorm) - 1).abs(),
          );
        }
      }
      expect(maxPositionDelta, lessThanOrEqualTo(positionBudget));
      expect(maxRotationDelta, lessThanOrEqualTo(rotationBudget));
      expect(maxScaleDelta, lessThanOrEqualTo(scaleBudget));
      expect(maxQuaternionNormError, lessThanOrEqualTo(quaternionNormBudget));
      // Exact f64 round-trip makes the observed deltas zero.
      expect(maxPositionDelta, 0);
      expect(maxRotationDelta, 0);
      expect(maxScaleDelta, 0);

      final sourceSampler = ClipSampler(original, skeleton: rig);
      final decodedSampler = ClipSampler(decoded, skeleton: rig);
      for (var i = 0; i < original.curves.length; i++) {
        for (final time in <double>[0, 0.5, 1, 1.5, 2]) {
          expect(
            decodedSampler.sampleCurve(decoded.curves[i], time),
            sourceSampler.sampleCurve(original.curves[i], time),
          );
        }
      }
    });

    test('inspect reports metadata, sections and counts without skeleton', () {
      final rig = buildSerializationSkeleton();
      final bytes = MotionClipCodec.encode(buildRichWalkClip(skeleton: rig));
      final info = MotionClipCodec.inspect(bytes);
      expect(info['format'], 'scene_locomotion.motion_clip');
      expect(info['magic'], 'SLMOTION');
      expect(info['major'], 1);
      expect(info['minor'], 0);
      expect(info['id'], 'walk_rich');
      expect(info['skeletonFingerprint'], rig.fingerprint);
      expect(info['duration'], 2.0);
      expect(info['byteLength'], bytes.length);
      expect(info['contentId'], motionSha256HexWithZeroedRange(bytes, 40, 32));
      expect(info['rootPolicy'], 'rootTrack');
      expect(info['sourceTimebase'], <String, Object?>{
        'kind': 'frames',
        'fps': 30,
        'nativeStartFrame': 5,
      });
      expect(info['metadataReferences'], <String, Object?>{
        'source': 'sources/walk_rich.glb',
        'contacts': <String, Object?>{
          'sidecar': 'sidecars/walk_rich.contacts.json',
          'hash': 'sha256:deadbeef',
        },
      });
      expect(info['counts'], <String, Object?>{
        'sections': 8,
        'tracks': 5,
        'curves': 2,
        'markers': 3,
        'contactWindows': 2,
        'hasRootTrack': true,
      });
      final sections = (info['sections']! as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(sections.map((s) => s['name']), <String>[
        'META',
        'TRACKS',
        'CURVES',
        'MARKERS',
        'CONTACTS',
        'ROOT',
        'STRINGS',
        'DATA',
      ]);
      expect(sections.map((s) => s['id']), <int>[1, 2, 3, 4, 5, 6, 7, 8]);
      var paddedTotal = 72 + 256;
      var previousOffset = 72 + 256;
      for (final section in sections) {
        final offset = section['offset']! as int;
        final length = section['length']! as int;
        expect(offset % 8, 0);
        expect(offset, greaterThanOrEqualTo(previousOffset));
        expect(offset - previousOffset, lessThan(8));
        paddedTotal += (length + 7) & ~7;
        previousOffset = offset + ((length + 7) & ~7);
      }
      expect(paddedTotal, bytes.length);
      final tracks = (info['tracks']! as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(tracks, hasLength(5));
      expect(tracks[0]['channel'], 'translation');
      expect(tracks[0]['interpolation'], 'linear');
      expect(tracks[1]['channel'], 'rotation');
      expect(tracks[1]['interpolation'], 'cubicSpline');
      expect(tracks[1]['keys'], 4);
      expect(tracks[1]['components'], 4);
      expect(tracks[2]['interpolation'], 'step');
      expect(tracks[3]['interpolation'], 'constant');
      expect(tracks[4]['channel'], 'scale');
      expect(info['rootTrack'], <String, Object?>{'jointIndex': 0, 'keys': 3});
    });

    test(
      'encoding is deterministic and independent of map insertion order',
      () {
        final rig = buildSerializationSkeleton();
        final clip = buildRichWalkClip(skeleton: rig);
        final first = MotionClipCodec.encode(clip);
        final second = MotionClipCodec.encode(clip);
        expect(identical(first, second), isFalse);
        expect(first, orderedEquals(second));
        final decoded = MotionClipCodec.decode(first, skeleton: rig);
        expect(MotionClipCodec.encode(decoded), orderedEquals(first));

        final reorderedMetadata = <String, Object?>{
          for (final entry in clip.metadata.entries.toList().reversed)
            entry.key: entry.key == 'metadataReferences'
                ? <String, Object?>{
                    for (final nested
                        in (entry.value! as Map<String, Object?>).entries
                            .toList()
                            .reversed)
                      nested.key: nested.key == 'contacts'
                          ? <String, Object?>{
                              for (final inner
                                  in (nested.value! as Map<String, Object?>)
                                      .entries
                                      .toList()
                                      .reversed)
                                inner.key: inner.value,
                            }
                          : nested.value,
                  }
                : entry.key == 'nested'
                ? <String, Object?>{
                    for (final nested
                        in (entry.value! as Map<String, Object?>).entries
                            .toList()
                            .reversed)
                      nested.key: nested.value,
                  }
                : entry.value,
        };
        final reordered = buildRichWalkClip(
          skeleton: rig,
          metadataOverride: reorderedMetadata,
        );
        expect(MotionClipCodec.encode(reordered), orderedEquals(first));
      },
    );

    test('decodeFromSource reads once and decodes the same clip', () async {
      final rig = buildSerializationSkeleton();
      final clip = buildSimpleIdleClip(skeleton: rig);
      final bytes = MotionClipCodec.encode(clip);
      var reads = 0;
      final decoded = await MotionClipCodec.decodeFromSource(() async {
        reads++;
        return bytes;
      }, skeleton: rig);
      expect(reads, 1);
      expectClipsEqual(decoded, clip);

      var failingReads = 0;
      await expectLater(
        MotionClipCodec.decodeFromSource(() async {
          failingReads++;
          throw StateError('read failed');
        }, skeleton: rig),
        throwsA(isA<StateError>()),
      );
      expect(failingReads, 1);
    });
  });

  group('MotionClipCodec validation before construction', () {
    test('rejects wrong skeleton fingerprint', () {
      final rig = buildSerializationSkeleton();
      final other = buildOtherSerializationSkeleton();
      expect(other.fingerprint, isNot(rig.fingerprint));
      final bytes = MotionClipCodec.encode(buildRichWalkClip(skeleton: rig));
      expectFormatError(
        () => MotionClipCodec.decode(bytes, skeleton: other),
        'motion.fingerprint_mismatch',
      );
    });

    test('rejects invalid clip data before encoding', () {
      final rig = buildSerializationSkeleton();
      final base = buildRichWalkClip(skeleton: rig);

      MotionClip clone({
        List<MotionTrack>? tracks,
        List<ScalarCurve>? curves,
        List<MotionMarker>? markers,
        List<ContactWindow>? contacts,
        RootMotionTrack? rootTrack,
        double? duration,
        Map<String, Object?>? metadata,
        bool keepRoot = true,
      }) => MotionClip(
        id: base.id,
        skeletonFingerprint: base.skeletonFingerprint,
        duration: duration ?? base.duration,
        tracks: tracks ?? base.tracks,
        curves: curves ?? base.curves,
        markers: markers ?? base.markers,
        contactWindows: contacts ?? base.contactWindows,
        rootTrack: keepRoot ? (rootTrack ?? base.rootTrack) : null,
        metadata: metadata ?? base.metadata,
      );

      // Non-finite value.
      final nanValues = Float64List.fromList(base.tracks.first.values);
      nanValues[0] = double.nan;
      final nanTrack = MotionTrack(
        jointIndex: base.tracks.first.jointIndex,
        channel: base.tracks.first.channel,
        interpolation: base.tracks.first.interpolation,
        times: base.tracks.first.times,
        values: nanValues,
      );
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(tracks: <MotionTrack>[nanTrack, ...base.tracks.skip(1)]),
        ),
        'motion.non_finite',
      );

      // Wrong value count.
      final shortValues = Float64List.fromList(
        base.tracks.first.values.sublist(
          0,
          base.tracks.first.values.length - 1,
        ),
      );
      final shortTrack = MotionTrack(
        jointIndex: base.tracks.first.jointIndex,
        channel: base.tracks.first.channel,
        interpolation: base.tracks.first.interpolation,
        times: base.tracks.first.times,
        values: shortValues,
      );
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(tracks: <MotionTrack>[shortTrack, ...base.tracks.skip(1)]),
        ),
        'motion.invalid_length',
      );

      // Non-increasing times.
      final badTimes = Float64List.fromList(base.tracks.first.times);
      badTimes[2] = badTimes[1];
      final badTimeTrack = MotionTrack(
        jointIndex: base.tracks.first.jointIndex,
        channel: base.tracks.first.channel,
        interpolation: base.tracks.first.interpolation,
        times: badTimes,
        values: base.tracks.first.values,
      );
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(tracks: <MotionTrack>[badTimeTrack, ...base.tracks.skip(1)]),
        ),
        'motion.invalid_times',
      );

      // Negative times.
      final negativeTimes = Float64List.fromList(base.tracks.first.times);
      negativeTimes[0] = -0.1;
      final negativeTimeTrack = MotionTrack(
        jointIndex: base.tracks.first.jointIndex,
        channel: base.tracks.first.channel,
        interpolation: base.tracks.first.interpolation,
        times: negativeTimes,
        values: base.tracks.first.values,
      );
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(
            tracks: <MotionTrack>[negativeTimeTrack, ...base.tracks.skip(1)],
          ),
        ),
        'motion.invalid_times',
      );

      // Unsorted / duplicate tracks.
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(tracks: <MotionTrack>[base.tracks[1], base.tracks[0]]),
        ),
        'motion.invalid_track_order',
      );
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(tracks: <MotionTrack>[base.tracks[0], base.tracks[0]]),
        ),
        'motion.invalid_track_order',
      );

      // Empty track.
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(
            tracks: <MotionTrack>[
              MotionTrack(
                jointIndex: 0,
                channel: MotionChannel.translation,
                interpolation: MotionInterpolation.linear,
                times: Float64List(0),
                values: Float64List(0),
              ),
            ],
          ),
        ),
        'motion.invalid_times',
      );

      // Zero-duration clip with multi-key track.
      expectFormatError(
        () => MotionClipCodec.encode(
          MotionClip(
            id: 'zero_bad',
            skeletonFingerprint: rig.fingerprint,
            duration: 0,
            tracks: <MotionTrack>[base.tracks.first],
          ),
        ),
        'motion.invalid_length',
      );

      // Constant interpolation with multiple keys.
      final constMulti = MotionTrack(
        jointIndex: 0,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.constant,
        times: f64(<double>[0, 1]),
        values: f64(<double>[0, 0, 0, 0, 0, 0]),
      );
      expectFormatError(
        () => MotionClipCodec.encode(clone(tracks: <MotionTrack>[constMulti])),
        'motion.invalid_length',
      );

      // Scalar curve cubic values mismatch.
      final badCurve = ScalarCurve(
        id: 'bad',
        interpolation: MotionInterpolation.cubicSpline,
        times: f64(<double>[0, 1]),
        values: f64(<double>[0, 0]),
      );
      expectFormatError(
        () => MotionClipCodec.encode(clone(curves: <ScalarCurve>[badCurve])),
        'motion.invalid_length',
      );

      // Marker id/range errors.
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(markers: const <MotionMarker>[MotionMarker(id: '', time: 0)]),
        ),
        'motion.invalid_field',
      );
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(markers: const <MotionMarker>[MotionMarker(id: 'm', time: -1)]),
        ),
        'motion.invalid_range',
      );

      // Contact range errors.
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(
            contacts: const <ContactWindow>[
              ContactWindow(
                id: 'c',
                side: 'left',
                startTime: 1,
                endTime: 0.5,
                loaded: true,
              ),
            ],
          ),
        ),
        'motion.invalid_range',
      );

      // Root track length errors.
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(
            rootTrack: RootMotionTrack(
              jointIndex: 0,
              times: f64(<double>[0, 1]),
              translations: f64(<double>[0, 0, 0]),
              rotations: f64(<double>[0, 0, 0, 1, 0, 0, 0, 1]),
            ),
          ),
        ),
        'motion.invalid_length',
      );

      // Metadata shape / policy errors.
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(metadata: <String, Object?>{'rootPolicy': 'inPlace'}),
        ),
        'motion.invalid_root_policy',
      );
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(
            metadata: <String, Object?>{
              'rootPolicy': 'rootTrack',
              'sourceTimebase': <String, Object?>{'kind': 'frames'},
            },
          ),
        ),
        'motion.invalid_metadata',
      );
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(
            metadata: <String, Object?>{
              'rootPolicy': 'rootTrack',
              'metadataReferences': <String, Object?>{
                'source': '/Users/someone/capture.glb',
              },
            },
          ),
        ),
        'motion.invalid_path',
      );
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(
            metadata: <String, Object?>{
              'rootPolicy': 'rootTrack',
              'bad': double.infinity,
            },
          ),
        ),
        'motion.non_finite',
      );
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(
            duration: double.nan,
            keepRoot: false,
            metadata: const <String, Object?>{},
          ),
        ),
        'motion.non_finite',
      );
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(metadata: <String, Object?>{'rootPolicy': null}),
        ),
        'motion.invalid_root_policy',
      );
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(metadata: <String, Object?>{'sourceTimebase': null}),
        ),
        'motion.invalid_metadata',
      );
      expectFormatError(
        () => MotionClipCodec.encode(
          clone(metadata: <String, Object?>{'metadataReferences': null}),
        ),
        'motion.invalid_metadata',
      );
    });

    test('round-trips an empty clip boundary fixture', () {
      final rig = buildSerializationSkeleton();
      final clip = MotionClip(
        id: 'empty_clip',
        skeletonFingerprint: rig.fingerprint,
        duration: 0,
      );
      validateMotionClip(clip, skeleton: rig);
      final bytes = MotionClipCodec.encode(clip);
      final decoded = MotionClipCodec.decode(bytes, skeleton: rig);
      validateMotionClip(decoded, skeleton: rig);
      expectClipsEqual(decoded, clip);
      expect(MotionClipCodec.encode(decoded), orderedEquals(bytes));
      final info = MotionClipCodec.inspect(bytes);
      expect(info['counts'], <String, Object?>{
        'sections': 8,
        'tracks': 0,
        'curves': 0,
        'markers': 0,
        'contactWindows': 0,
        'hasRootTrack': false,
      });
    });
  });
}
