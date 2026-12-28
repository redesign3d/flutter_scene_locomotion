import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/markers.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';

void main() {
  group('normalized marker times', () {
    test('computes normalized time inside [0, 1]', () {
      expect(normalizedMarkerTime(0, 2), 0);
      expect(normalizedMarkerTime(1, 2), 0.5);
      expect(normalizedMarkerTime(2, 2), 1);
      expect(normalizedMarkerTime(0, 0), 0);
    });

    test('rejects non-finite, negative and out-of-duration times', () {
      expect(
        () => normalizedMarkerTime(double.nan, 1),
        throwsA(isA<SceneLocomotionException>()),
      );
      expect(
        () => normalizedMarkerTime(-0.1, 1),
        throwsA(isA<SceneLocomotionException>()),
      );
      expect(
        () => normalizedMarkerTime(1.5, 1),
        throwsA(isA<SceneLocomotionException>()),
      );
      expect(
        () => normalizedMarkerTime(0.1, 0),
        throwsA(isA<SceneLocomotionException>()),
      );
    });

    test('withNormalizedMarkerTime adds metadata without dropping others', () {
      const marker = MotionMarker(
        id: 'step',
        time: 0.75,
        bone: 'leftFoot',
        side: 'left',
        confidence: 0.8,
        metadata: <String, Object?>{'provenance': 'authored', 'k': 1},
      );
      final normalized = withNormalizedMarkerTime(marker, 3.0);
      expect(
        (normalized.metadata[markerNormalizedTimeKey]! as num).toDouble(),
        closeTo(0.25, 1e-12),
      );
      expect(normalized.metadata['provenance'], 'authored');
      expect(normalized.metadata['k'], 1);
      expect(normalized.id, marker.id);
      expect(normalized.time, marker.time);
      expect(normalized.bone, marker.bone);
      expect(normalized.side, marker.side);
      expect(normalized.confidence, marker.confidence);
    });

    test('withMarkerMetadata merges keys with new values winning', () {
      const marker = MotionMarker(
        id: 'step',
        time: 1,
        metadata: <String, Object?>{'a': 1, 'b': 2},
      );
      final updated = withMarkerMetadata(marker, const <String, Object?>{
        'b': 3,
        'c': 4,
      });
      expect(updated.metadata, <String, Object?>{'a': 1, 'b': 3, 'c': 4});
      expect(marker.metadata['b'], 2);
    });
  });

  group('marker sorting and lookup', () {
    const markers = <MotionMarker>[
      MotionMarker(id: 'b', time: 0.5, side: 'right'),
      MotionMarker(id: 'a', time: 0.5, side: 'left'),
      MotionMarker(id: 'c', time: 0.1, side: 'left'),
      MotionMarker(id: 'd', time: 1.0, side: 'both'),
    ];

    test('sorts deterministically by time then id', () {
      final sorted = sortMarkers(markers);
      expect(sorted.map((marker) => marker.id).toList(), <String>[
        'c',
        'a',
        'b',
        'd',
      ]);
      expect(compareMarkers(markers[0], markers[1]), greaterThan(0));
      expect(() => sorted.add(markers[0]), throwsUnsupportedError);
    });

    test('finds marker by id and returns null when absent', () {
      expect(findMarkerById(markers, 'c')!.time, 0.1);
      expect(findMarkerById(markers, 'missing'), isNull);
      const duplicates = <MotionMarker>[
        MotionMarker(id: 'dup', time: 2),
        MotionMarker(id: 'dup', time: 1),
      ];
      // Lookup preserves iterable order: first match in the supplied order.
      expect(findMarkerById(duplicates, 'dup')!.time, 2);
    });

    test('range lookup honours endpoint inclusion', () {
      final defaultRange = markersInRange(markers, 0.5, 1.0);
      expect(defaultRange.map((marker) => marker.id).toList(), <String>['d']);
      final inclusive = markersInRange(markers, 0.5, 1.0, includeStart: true);
      expect(inclusive.map((marker) => marker.id).toList(), <String>[
        'a',
        'b',
        'd',
      ]);
      final openEnd = markersInRange(
        markers,
        0.5,
        1.0,
        includeStart: true,
        includeEnd: false,
      );
      expect(openEnd.map((marker) => marker.id).toList(), <String>['a', 'b']);
      expect(markersInRange(markers, 0.2, 0.4), isEmpty);
      expect(
        () => markersInRange(markers, 1.0, 0.5),
        throwsA(isA<SceneLocomotionException>()),
      );
      expect(
        () => markersInRange(markers, double.infinity, 1),
        throwsA(isA<SceneLocomotionException>()),
      );
    });
  });

  group('marker validation', () {
    test('accepts valid markers including normalized time', () {
      const markers = <MotionMarker>[
        MotionMarker(
          id: 'left_td',
          time: 0.5,
          side: 'left',
          confidence: 0.9,
          metadata: <String, Object?>{'normalizedTime': 0.25},
        ),
      ];
      expect(validateMarkers(markers, duration: 2.0), isEmpty);
      requireValidMarkers(markers, duration: 2.0);
    });

    test(
      'reports empty ids, duplicates, bad time, confidence and normalized',
      () {
        const markers = <MotionMarker>[
          MotionMarker(id: '', time: 0),
          MotionMarker(id: 'dup', time: 0.5),
          MotionMarker(id: 'dup', time: -1),
          MotionMarker(id: 'bad_conf', time: 0.5, confidence: 1.5),
          MotionMarker(
            id: 'bad_norm',
            time: 0.5,
            metadata: <String, Object?>{'normalizedTime': 0.9},
          ),
          MotionMarker(id: 'past_end', time: 3),
        ];
        final diagnostics = validateMarkers(markers, duration: 2.0);
        final codes = diagnostics.map((diagnostic) => diagnostic.code).toSet();
        expect(codes, contains('markers.invalid_id'));
        expect(codes, contains('markers.duplicate_id'));
        expect(codes, contains('markers.invalid_time'));
        expect(codes, contains('markers.invalid_confidence'));
        expect(codes, contains('markers.inconsistent_normalized_time'));
        expect(codes, contains('markers.time_out_of_range'));
        expect(
          () => requireValidMarkers(markers, duration: 2.0),
          throwsA(isA<SceneLocomotionException>()),
        );
      },
    );
  });

  group('contact window utilities', () {
    const windows = <ContactWindow>[
      ContactWindow(
        id: 'r1',
        side: 'right',
        startTime: 0.5,
        endTime: 1.0,
        loaded: true,
      ),
      ContactWindow(
        id: 'l1',
        side: 'left',
        startTime: 0.0,
        endTime: 0.6,
        loaded: true,
      ),
      ContactWindow(
        id: 'flight',
        side: 'both',
        startTime: 0.8,
        endTime: 1.2,
        loaded: false,
      ),
    ];

    test('sorts by start, end, side and id', () {
      final sorted = sortContactWindows(windows);
      expect(sorted.map((window) => window.id).toList(), <String>[
        'l1',
        'r1',
        'flight',
      ]);
      expect(() => sorted.add(windows[0]), throwsUnsupportedError);
    });

    test('looks up windows covering a time with optional filters', () {
      expect(contactWindowCovers(windows[0], 0.75), isTrue);
      expect(contactWindowCovers(windows[0], 1.1), isFalse);
      expect(contactWindowCovers(windows[0], double.nan), isFalse);
      final loaded = contactWindowsAt(windows, 0.55, loaded: true);
      expect(loaded.map((window) => window.id).toList(), <String>['l1', 'r1']);
      final leftOnly = contactWindowsAt(windows, 0.55, side: 'left');
      expect(leftOnly.single.id, 'l1');
      final flightAt = contactWindowsAt(windows, 0.9, loaded: false);
      expect(flightAt.single.id, 'flight');
    });

    test('validates windows', () {
      const invalid = <ContactWindow>[
        ContactWindow(
          id: '',
          side: 'left',
          startTime: 0,
          endTime: 1,
          loaded: true,
        ),
        ContactWindow(
          id: 'a',
          side: '',
          startTime: 0,
          endTime: 1,
          loaded: true,
        ),
        ContactWindow(
          id: 'b',
          side: 'left',
          startTime: 2,
          endTime: 1,
          loaded: true,
        ),
        ContactWindow(
          id: 'c',
          side: 'left',
          startTime: 0,
          endTime: 3,
          loaded: true,
        ),
        ContactWindow(
          id: 'b',
          side: 'left',
          startTime: 0,
          endTime: 0.5,
          loaded: true,
        ),
      ];
      final codes = validateContactWindows(
        invalid,
        duration: 2.0,
      ).map((diagnostic) => diagnostic.code).toSet();
      expect(codes, contains('markers.invalid_id'));
      expect(codes, contains('markers.invalid_side'));
      expect(codes, contains('markers.invalid_window'));
      expect(codes, contains('markers.window_out_of_range'));
      expect(codes, contains('markers.duplicate_id'));
      expect(
        () => requireValidContactWindows(invalid, duration: 2.0),
        throwsA(isA<SceneLocomotionException>()),
      );
    });
  });
}
