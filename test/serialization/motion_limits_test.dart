import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_clip_codec.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_limits.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'motion_fixtures.dart';
import 'motion_payload_tools.dart';

SceneLocomotionException _expectError(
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

void main() {
  late SkeletonDefinition rig;

  setUp(() {
    rig = buildSerializationSkeleton();
  });

  group('encoder and decoder limit parity', () {
    test('over-limit record counts fail at encode before producing bytes', () {
      final base = buildSimpleIdleClip(skeleton: rig);
      final track = base.tracks.single;
      final curve = ScalarCurve(
        id: 'curve',
        interpolation: MotionInterpolation.constant,
        times: f64(<double>[0]),
        values: f64(<double>[1]),
      );
      const marker = MotionMarker(id: 'marker', time: 0);
      const contact = ContactWindow(
        id: 'contact',
        side: 'left',
        startTime: 0,
        endTime: 1,
        loaded: true,
      );

      _expectError(
        () => MotionClipCodec.encode(
          MotionClip(
            id: 'too_many_tracks',
            skeletonFingerprint: rig.fingerprint,
            duration: 1,
            tracks: List<MotionTrack>.filled(motionMaxTrackRecords + 1, track),
          ),
        ),
        'motion.unsafe_size',
      );
      _expectError(
        () => MotionClipCodec.encode(
          MotionClip(
            id: 'too_many_curves',
            skeletonFingerprint: rig.fingerprint,
            duration: 1,
            curves: List<ScalarCurve>.filled(motionMaxCurveRecords + 1, curve),
          ),
        ),
        'motion.unsafe_size',
      );
      _expectError(
        () => MotionClipCodec.encode(
          MotionClip(
            id: 'too_many_markers',
            skeletonFingerprint: rig.fingerprint,
            duration: 1,
            markers: List<MotionMarker>.filled(
              motionMaxMarkerRecords + 1,
              marker,
            ),
          ),
        ),
        'motion.unsafe_size',
      );
      _expectError(
        () => MotionClipCodec.encode(
          MotionClip(
            id: 'too_many_contacts',
            skeletonFingerprint: rig.fingerprint,
            duration: 1,
            contactWindows: List<ContactWindow>.filled(
              motionMaxContactRecords + 1,
              contact,
            ),
          ),
        ),
        'motion.unsafe_size',
      );
    });

    test('decoder rejects the same over-limit section counts', () {
      final valid = MotionClipCodec.encode(buildRichWalkClip(skeleton: rig));
      final limits = <int, int>{
        2: motionMaxTrackRecords,
        3: motionMaxCurveRecords,
        4: motionMaxMarkerRecords,
        5: motionMaxContactRecords,
      };
      for (final entry in limits.entries) {
        final sectionId = entry.key;
        final descriptorOffset = 72 + (sectionId - 1) * 32;
        final forged = mutatePayload(
          valid,
          (view, bytes) => view.setUint32(
            descriptorOffset + 20,
            entry.value + 1,
            Endian.little,
          ),
        );
        _expectError(
          () => MotionClipCodec.inspect(forged),
          'motion.unsafe_size',
        );
        _expectError(
          () => MotionClipCodec.decode(forged, skeleton: rig),
          'motion.unsafe_size',
        );
      }
    });

    test('over-limit key counts fail at encode before producing bytes', () {
      final tooManyTimes = Float64List(motionMaxTrackKeys + 1);
      _expectError(
        () => MotionClipCodec.encode(
          MotionClip(
            id: 'too_many_track_keys',
            skeletonFingerprint: rig.fingerprint,
            duration: 1,
            tracks: <MotionTrack>[
              MotionTrack(
                jointIndex: 0,
                channel: MotionChannel.translation,
                interpolation: MotionInterpolation.linear,
                times: tooManyTimes,
                values: Float64List(0),
              ),
            ],
          ),
        ),
        'motion.unsafe_size',
      );
      _expectError(
        () => MotionClipCodec.encode(
          MotionClip(
            id: 'too_many_curve_keys',
            skeletonFingerprint: rig.fingerprint,
            duration: 1,
            curves: <ScalarCurve>[
              ScalarCurve(
                id: 'huge',
                interpolation: MotionInterpolation.linear,
                times: tooManyTimes,
                values: Float64List(0),
              ),
            ],
          ),
        ),
        'motion.unsafe_size',
      );
      _expectError(
        () => MotionClipCodec.encode(
          MotionClip(
            id: 'too_many_root_keys',
            skeletonFingerprint: rig.fingerprint,
            duration: 1,
            rootTrack: RootMotionTrack(
              jointIndex: 0,
              times: tooManyTimes,
              translations: Float64List(0),
              rotations: Float64List(0),
            ),
          ),
        ),
        'motion.unsafe_size',
      );
    });

    test('clip, curve, marker and contact ids share one 512-char limit', () {
      final maxId = 'x' * motionMaxClipIdLength;
      final overId = 'x' * (motionMaxClipIdLength + 1);
      final base = buildSimpleIdleClip(skeleton: rig);

      _expectError(
        () => MotionClipCodec.encode(
          MotionClip(
            id: overId,
            skeletonFingerprint: rig.fingerprint,
            duration: 1,
          ),
        ),
        'motion.invalid_field',
      );
      _expectError(
        () => MotionClipCodec.encode(
          MotionClip(
            id: base.id,
            skeletonFingerprint: rig.fingerprint,
            duration: 1,
            curves: <ScalarCurve>[
              ScalarCurve(
                id: overId,
                interpolation: MotionInterpolation.constant,
                times: f64(<double>[0]),
                values: f64(<double>[1]),
              ),
            ],
          ),
        ),
        'motion.invalid_field',
      );
      _expectError(
        () => MotionClipCodec.encode(
          MotionClip(
            id: base.id,
            skeletonFingerprint: rig.fingerprint,
            duration: 1,
            markers: <MotionMarker>[MotionMarker(id: overId, time: 0)],
          ),
        ),
        'motion.invalid_field',
      );
      _expectError(
        () => MotionClipCodec.encode(
          MotionClip(
            id: base.id,
            skeletonFingerprint: rig.fingerprint,
            duration: 1,
            contactWindows: <ContactWindow>[
              ContactWindow(
                id: overId,
                side: 'left',
                startTime: 0,
                endTime: 1,
                loaded: true,
              ),
            ],
          ),
        ),
        'motion.invalid_field',
      );

      final accepted = MotionClip(
        id: maxId,
        skeletonFingerprint: rig.fingerprint,
        duration: 1,
        curves: <ScalarCurve>[
          ScalarCurve(
            id: maxId,
            interpolation: MotionInterpolation.constant,
            times: f64(<double>[0]),
            values: f64(<double>[1]),
          ),
        ],
        markers: <MotionMarker>[MotionMarker(id: maxId, time: 0)],
        contactWindows: <ContactWindow>[
          ContactWindow(
            id: maxId,
            side: 'left',
            startTime: 0,
            endTime: 1,
            loaded: true,
          ),
        ],
      );
      final bytes = MotionClipCodec.encode(accepted);
      final decoded = MotionClipCodec.decode(bytes, skeleton: rig);
      expect(decoded.id, maxId);
      expect(decoded.curves.single.id, maxId);
      expect(decoded.markers.single.id, maxId);
      expect(decoded.contactWindows.single.id, maxId);
      expect(MotionClipCodec.encode(decoded), orderedEquals(bytes));
    });

    test('decoder enforces the same id bounds on forged payloads', () {
      final base = MotionClipCodec.encode(buildSimpleIdleClip(skeleton: rig));
      final forgedClipId = replaceMetaJson(base, (meta) {
        meta['id'] = 'x' * (motionMaxClipIdLength + 1);
      });
      _expectError(
        () => MotionClipCodec.inspect(forgedClipId),
        'motion.invalid_metadata',
      );
      _expectError(
        () => MotionClipCodec.decode(forgedClipId, skeleton: rig),
        'motion.invalid_metadata',
      );

      final maxId = 'x' * motionMaxClipIdLength;
      // Curve id followed immediately by marker id 'z': asking the curve
      // descriptor for 513 bytes yields 512 x's + 'z' (valid UTF-8, too long).
      final curveBytes = MotionClipCodec.encode(
        MotionClip(
          id: 'curve_bound',
          skeletonFingerprint: rig.fingerprint,
          duration: 1,
          curves: <ScalarCurve>[
            ScalarCurve(
              id: maxId,
              interpolation: MotionInterpolation.constant,
              times: f64(<double>[0]),
              values: f64(<double>[1]),
            ),
          ],
          markers: const <MotionMarker>[MotionMarker(id: 'z', time: 0)],
        ),
      );
      final curveSection = sectionById(curveBytes, 3);
      final forgedCurve = mutatePayload(
        curveBytes,
        (view, bytes) => view.setUint32(
          curveSection.offset + 4,
          motionMaxClipIdLength + 1,
          Endian.little,
        ),
      );
      _expectError(
        () => MotionClipCodec.inspect(forgedCurve),
        'motion.invalid_descriptor',
      );
      _expectError(
        () => MotionClipCodec.decode(forgedCurve, skeleton: rig),
        'motion.invalid_descriptor',
      );

      // Marker id followed by metadata '{...}'.
      final markerBytes = MotionClipCodec.encode(
        MotionClip(
          id: 'marker_bound',
          skeletonFingerprint: rig.fingerprint,
          duration: 1,
          markers: <MotionMarker>[MotionMarker(id: maxId, time: 0)],
        ),
      );
      final markerSection = sectionById(markerBytes, 4);
      final forgedMarker = mutatePayload(
        markerBytes,
        (view, bytes) => view.setUint32(
          markerSection.offset + 4,
          motionMaxClipIdLength + 1,
          Endian.little,
        ),
      );
      _expectError(
        () => MotionClipCodec.inspect(forgedMarker),
        'motion.invalid_descriptor',
      );
      _expectError(
        () => MotionClipCodec.decode(forgedMarker, skeleton: rig),
        'motion.invalid_descriptor',
      );

      // Contact id followed by side 'left'.
      final contactBytes = MotionClipCodec.encode(
        MotionClip(
          id: 'contact_bound',
          skeletonFingerprint: rig.fingerprint,
          duration: 1,
          contactWindows: <ContactWindow>[
            ContactWindow(
              id: maxId,
              side: 'left',
              startTime: 0,
              endTime: 1,
              loaded: true,
            ),
          ],
        ),
      );
      final contactSection = sectionById(contactBytes, 5);
      final forgedContact = mutatePayload(
        contactBytes,
        (view, bytes) => view.setUint32(
          contactSection.offset + 4,
          motionMaxClipIdLength + 1,
          Endian.little,
        ),
      );
      _expectError(
        () => MotionClipCodec.inspect(forgedContact),
        'motion.invalid_descriptor',
      );
      _expectError(
        () => MotionClipCodec.decode(forgedContact, skeleton: rig),
        'motion.invalid_descriptor',
      );
    });
  });
}
