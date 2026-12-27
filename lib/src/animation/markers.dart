/// Pure Dart utilities for motion markers and contact windows.
///
/// This library stays free of authoring and IO dependencies so both runtime
/// consumers and import tools can sort, validate, normalise and look up
/// [MotionMarker] / [ContactWindow] data deterministically.
library;

import '../core/diagnostics.dart';
import 'motion_clip.dart';

const String _stage = 'markers';

/// Metadata key holding a marker's normalized time in `[0, 1]`.
const String markerNormalizedTimeKey = 'normalizedTime';

/// Metadata key holding a marker's provenance string.
const String markerProvenanceKey = 'provenance';

/// Metadata key holding a semantic event name (`touchdown`, `toe_off`, ...).
const String markerEventKey = 'event';

/// Marker provenance for values derived by the contact detector.
const String markerProvenanceDetected = 'detected';

/// Marker provenance for values edited and authored on the clip.
const String markerProvenanceAuthored = 'authored';

/// Marker provenance for values supplied by an external sidecar override.
const String markerProvenanceOverride = 'override';

/// Marker provenance for values supplied directly through settings.
const String markerProvenanceSupplied = 'supplied';

/// Returns `time / duration` clamped to `[0, 1]` through validation.
///
/// [time] must be finite and in `[0, duration]`. Zero-duration clips have a
/// normalized time of `0` for the sole `0`-second sample.
double normalizedMarkerTime(double time, double duration) {
  if (!time.isFinite || time < 0) {
    throw _exception(
      'markers.invalid_time',
      'Marker time must be finite and non-negative, got $time.',
      fieldPath: 'time',
    );
  }
  if (!duration.isFinite || duration < 0) {
    throw _exception(
      'markers.invalid_duration',
      'Clip duration must be finite and non-negative, got $duration.',
      fieldPath: 'duration',
    );
  }
  if (duration == 0) {
    if (time != 0) {
      throw _exception(
        'markers.time_out_of_range',
        'A zero-duration clip only accepts a marker at time 0, got $time.',
        fieldPath: 'time',
      );
    }
    return 0;
  }
  if (time > duration) {
    throw _exception(
      'markers.time_out_of_range',
      'Marker time $time exceeds clip duration $duration.',
      fieldPath: 'time',
    );
  }
  final value = time / duration;
  return value < 0 ? 0 : (value > 1 ? 1 : value);
}

/// Returns a copy of [marker] whose metadata records its normalized time.
///
/// Other metadata entries (including provenance and event) are preserved.
MotionMarker withNormalizedMarkerTime(MotionMarker marker, double duration) {
  final normalized = normalizedMarkerTime(marker.time, duration);
  final metadata = Map<String, Object?>.of(marker.metadata);
  metadata[markerNormalizedTimeKey] = normalized;
  return MotionMarker(
    id: marker.id,
    time: marker.time,
    bone: marker.bone,
    side: marker.side,
    confidence: marker.confidence,
    metadata: Map<String, Object?>.unmodifiable(metadata),
  );
}

/// Copies [marker] with extra [metadata] entries merged over its metadata.
///
/// Existing keys not named in [metadata] are preserved; [metadata] wins for
/// matching keys. The returned map is unmodifiable.
MotionMarker withMarkerMetadata(
  MotionMarker marker,
  Map<String, Object?> metadata,
) {
  final merged = Map<String, Object?>.of(marker.metadata)..addAll(metadata);
  return MotionMarker(
    id: marker.id,
    time: marker.time,
    bone: marker.bone,
    side: marker.side,
    confidence: marker.confidence,
    metadata: Map<String, Object?>.unmodifiable(merged),
  );
}

/// Deterministic marker ordering: time, id, side, bone.
int compareMarkers(MotionMarker a, MotionMarker b) {
  var result = a.time.compareTo(b.time);
  if (result != 0) return result;
  result = a.id.compareTo(b.id);
  if (result != 0) return result;
  result = (a.side ?? '').compareTo(b.side ?? '');
  if (result != 0) return result;
  return (a.bone ?? '').compareTo(b.bone ?? '');
}

/// Returns an unmodifiable copy sorted with [compareMarkers].
List<MotionMarker> sortMarkers(Iterable<MotionMarker> markers) {
  final sorted = List<MotionMarker>.of(markers)..sort(compareMarkers);
  return List<MotionMarker>.unmodifiable(sorted);
}

/// Deterministic contact-window ordering: start time, end time, side, id.
int compareContactWindows(ContactWindow a, ContactWindow b) {
  var result = a.startTime.compareTo(b.startTime);
  if (result != 0) return result;
  result = a.endTime.compareTo(b.endTime);
  if (result != 0) return result;
  result = a.side.compareTo(b.side);
  if (result != 0) return result;
  return a.id.compareTo(b.id);
}

/// Returns an unmodifiable copy sorted with [compareContactWindows].
List<ContactWindow> sortContactWindows(Iterable<ContactWindow> windows) {
  final sorted = List<ContactWindow>.of(windows)..sort(compareContactWindows);
  return List<ContactWindow>.unmodifiable(sorted);
}

/// Validates markers and returns structured diagnostics (empty when valid).
///
/// Checks non-empty unique ids, finite non-negative times, finite confidence
/// in `[0, 1]`, optional [duration] bounds and a finite `normalizedTime`
/// metadata entry consistent with `time / duration` when present.
List<Diagnostic> validateMarkers(
  Iterable<MotionMarker> markers, {
  double? duration,
  String stage = _stage,
}) {
  final diagnostics = <Diagnostic>[];
  if (duration != null && (!duration.isFinite || duration < 0)) {
    diagnostics.add(
      Diagnostic(
        stage: stage,
        code: 'markers.invalid_duration',
        severity: DiagnosticSeverity.error,
        message:
            'Clip duration must be finite and non-negative, got $duration.',
        fieldPath: 'duration',
      ),
    );
  }
  final ids = <String>{};
  var index = 0;
  for (final marker in markers) {
    final base = 'markers[$index]';
    if (marker.id.isEmpty) {
      diagnostics.add(
        Diagnostic(
          stage: stage,
          code: 'markers.invalid_id',
          severity: DiagnosticSeverity.error,
          message: 'Marker at $base has an empty id.',
          fieldPath: '$base.id',
        ),
      );
    } else if (!ids.add(marker.id)) {
      diagnostics.add(
        Diagnostic(
          stage: stage,
          code: 'markers.duplicate_id',
          severity: DiagnosticSeverity.error,
          message: 'Duplicate marker id "${marker.id}".',
          resourceId: marker.id,
          fieldPath: '$base.id',
        ),
      );
    }
    if (!marker.time.isFinite || marker.time < 0) {
      diagnostics.add(
        Diagnostic(
          stage: stage,
          code: 'markers.invalid_time',
          severity: DiagnosticSeverity.error,
          message:
              'Marker "${marker.id}" time must be finite and non-negative, '
              'got ${marker.time}.',
          resourceId: marker.id,
          fieldPath: '$base.time',
        ),
      );
    } else if (duration != null &&
        duration.isFinite &&
        duration >= 0 &&
        marker.time > duration + 1e-9) {
      diagnostics.add(
        Diagnostic(
          stage: stage,
          code: 'markers.time_out_of_range',
          severity: DiagnosticSeverity.error,
          message:
              'Marker "${marker.id}" time ${marker.time} exceeds clip duration '
              '$duration.',
          resourceId: marker.id,
          fieldPath: '$base.time',
        ),
      );
    }
    if (!marker.confidence.isFinite ||
        marker.confidence < 0 ||
        marker.confidence > 1) {
      diagnostics.add(
        Diagnostic(
          stage: stage,
          code: 'markers.invalid_confidence',
          severity: DiagnosticSeverity.error,
          message:
              'Marker "${marker.id}" confidence must be finite in [0, 1], got '
              '${marker.confidence}.',
          resourceId: marker.id,
          fieldPath: '$base.confidence',
        ),
      );
    }
    final normalizedValue = marker.metadata[markerNormalizedTimeKey];
    if (normalizedValue != null) {
      if (normalizedValue is! num || !normalizedValue.isFinite) {
        diagnostics.add(
          Diagnostic(
            stage: stage,
            code: 'markers.invalid_normalized_time',
            severity: DiagnosticSeverity.error,
            message:
                'Marker "${marker.id}" normalizedTime metadata must be a '
                'finite number, got $normalizedValue.',
            resourceId: marker.id,
            fieldPath: '$base.metadata.$markerNormalizedTimeKey',
          ),
        );
      } else {
        final normalized = normalizedValue.toDouble();
        if (normalized < 0 || normalized > 1) {
          diagnostics.add(
            Diagnostic(
              stage: stage,
              code: 'markers.invalid_normalized_time',
              severity: DiagnosticSeverity.error,
              message:
                  'Marker "${marker.id}" normalizedTime must be in [0, 1], got '
                  '$normalized.',
              resourceId: marker.id,
              fieldPath: '$base.metadata.$markerNormalizedTimeKey',
            ),
          );
        } else if (duration != null &&
            duration.isFinite &&
            duration >= 0 &&
            marker.time.isFinite &&
            marker.time >= 0 &&
            marker.time <= duration + 1e-9) {
          final expected = duration == 0 ? 0.0 : marker.time / duration;
          if ((normalized - expected).abs() > 1e-6) {
            diagnostics.add(
              Diagnostic(
                stage: stage,
                code: 'markers.inconsistent_normalized_time',
                severity: DiagnosticSeverity.error,
                message:
                    'Marker "${marker.id}" normalizedTime $normalized does not '
                    'match time/duration $expected.',
                resourceId: marker.id,
                fieldPath: '$base.metadata.$markerNormalizedTimeKey',
              ),
            );
          }
        }
      }
    }
    index++;
  }
  return diagnostics;
}

/// Validates markers and throws [SceneLocomotionException] when invalid.
void requireValidMarkers(
  Iterable<MotionMarker> markers, {
  double? duration,
  String stage = _stage,
}) {
  final diagnostics = validateMarkers(
    markers,
    duration: duration,
    stage: stage,
  );
  if (diagnostics.isNotEmpty) {
    throw SceneLocomotionException(
      diagnostics,
      message: 'Invalid motion markers.',
    );
  }
}

/// Validates contact windows and returns structured diagnostics.
///
/// Checks non-empty unique ids/sides, finite times, `0 <= startTime <=
/// endTime` and optional [duration] bounds.
List<Diagnostic> validateContactWindows(
  Iterable<ContactWindow> windows, {
  double? duration,
  String stage = _stage,
}) {
  final diagnostics = <Diagnostic>[];
  if (duration != null && (!duration.isFinite || duration < 0)) {
    diagnostics.add(
      Diagnostic(
        stage: stage,
        code: 'markers.invalid_duration',
        severity: DiagnosticSeverity.error,
        message:
            'Clip duration must be finite and non-negative, got $duration.',
        fieldPath: 'duration',
      ),
    );
  }
  final ids = <String>{};
  var index = 0;
  for (final window in windows) {
    final base = 'contactWindows[$index]';
    if (window.id.isEmpty) {
      diagnostics.add(
        Diagnostic(
          stage: stage,
          code: 'markers.invalid_id',
          severity: DiagnosticSeverity.error,
          message: 'Contact window at $base has an empty id.',
          fieldPath: '$base.id',
        ),
      );
    } else if (!ids.add(window.id)) {
      diagnostics.add(
        Diagnostic(
          stage: stage,
          code: 'markers.duplicate_id',
          severity: DiagnosticSeverity.error,
          message: 'Duplicate contact window id "${window.id}".',
          resourceId: window.id,
          fieldPath: '$base.id',
        ),
      );
    }
    if (window.side.isEmpty) {
      diagnostics.add(
        Diagnostic(
          stage: stage,
          code: 'markers.invalid_side',
          severity: DiagnosticSeverity.error,
          message: 'Contact window "${window.id}" has an empty side.',
          resourceId: window.id,
          fieldPath: '$base.side',
        ),
      );
    }
    if (!window.startTime.isFinite ||
        !window.endTime.isFinite ||
        window.startTime < 0 ||
        window.endTime < window.startTime) {
      diagnostics.add(
        Diagnostic(
          stage: stage,
          code: 'markers.invalid_window',
          severity: DiagnosticSeverity.error,
          message:
              'Contact window "${window.id}" must have finite non-negative '
              'times with startTime <= endTime, got [${window.startTime}, '
              '${window.endTime}].',
          resourceId: window.id,
          fieldPath: base,
        ),
      );
    } else if (duration != null &&
        duration.isFinite &&
        duration >= 0 &&
        window.endTime > duration + 1e-9) {
      diagnostics.add(
        Diagnostic(
          stage: stage,
          code: 'markers.window_out_of_range',
          severity: DiagnosticSeverity.error,
          message:
              'Contact window "${window.id}" ends at ${window.endTime}, past '
              'clip duration $duration.',
          resourceId: window.id,
          fieldPath: '$base.endTime',
        ),
      );
    }
    index++;
  }
  return diagnostics;
}

/// Validates contact windows and throws [SceneLocomotionException] if invalid.
void requireValidContactWindows(
  Iterable<ContactWindow> windows, {
  double? duration,
  String stage = _stage,
}) {
  final diagnostics = validateContactWindows(
    windows,
    duration: duration,
    stage: stage,
  );
  if (diagnostics.isNotEmpty) {
    throw SceneLocomotionException(
      diagnostics,
      message: 'Invalid contact windows.',
    );
  }
}

/// Returns the first marker with [id] in iterable order, or `null`.
///
/// The lookup preserves the supplied order; callers that need deterministic
/// ordering should pass markers from [sortMarkers] or sort first.
MotionMarker? findMarkerById(Iterable<MotionMarker> markers, String id) {
  for (final marker in markers) {
    if (marker.id == id) return marker;
  }
  return null;
}

/// Returns sorted markers inside `[start, end]` with configurable endpoint
/// inclusion. [includeStart] defaults to `false` and [includeEnd] to `true`,
/// matching the runtime marker-crossing interval `(previous, current]`.
List<MotionMarker> markersInRange(
  Iterable<MotionMarker> markers,
  double start,
  double end, {
  bool includeStart = false,
  bool includeEnd = true,
}) {
  if (!start.isFinite || !end.isFinite || end < start) {
    throw _exception(
      'markers.invalid_range',
      'Marker range must have finite start <= end, got [$start, $end].',
      fieldPath: 'range',
    );
  }
  final result = <MotionMarker>[];
  for (final marker in sortMarkers(markers)) {
    final time = marker.time;
    final afterStart = includeStart ? time >= start : time > start;
    final beforeEnd = includeEnd ? time <= end : time < end;
    if (afterStart && beforeEnd) result.add(marker);
  }
  return List<MotionMarker>.unmodifiable(result);
}

/// Whether [window] contains [time], inclusively at both endpoints.
bool contactWindowCovers(ContactWindow window, double time) =>
    time.isFinite && time >= window.startTime && time <= window.endTime;

/// Returns sorted windows covering [time], optionally filtered by [side] and
/// [loaded] state.
List<ContactWindow> contactWindowsAt(
  Iterable<ContactWindow> windows,
  double time, {
  String? side,
  bool? loaded,
}) {
  final result = <ContactWindow>[];
  for (final window in sortContactWindows(windows)) {
    if (side != null && window.side != side) continue;
    if (loaded != null && window.loaded != loaded) continue;
    if (contactWindowCovers(window, time)) result.add(window);
  }
  return List<ContactWindow>.unmodifiable(result);
}

SceneLocomotionException _exception(
  String code,
  String message, {
  String? fieldPath,
}) {
  return SceneLocomotionException(<Diagnostic>[
    Diagnostic(
      stage: _stage,
      code: code,
      severity: DiagnosticSeverity.error,
      message: message,
      fieldPath: fieldPath,
    ),
  ], message: message);
}
