/// Immutable motion clips and per-player pose sampling.
///
/// A [MotionClip] is reusable animation data: stable id, skeleton fingerprint,
/// duration, sorted TRS tracks, scalar control curves, contact windows, markers
/// and an optional root track. Sampling never writes to a scene and never
/// mutates the clip; every [ClipSampler] owns its clock, loop count, playback
/// direction and per-track search cursor, so two players of the same source at
/// unrelated times and rates do not disturb each other.
///
/// Time and playback conventions (also covered by `docs/verification/SL-005.md`):
/// * `localTime` is always inside `[0, duration]` for `duration > 0` and `0`
///   for zero-duration clips.
/// * `direction` is `+1` for forward playback and `-1` for reverse playback;
///   it is the sign of the last non-zero effective advance velocity and only
///   [reset] restores the `+1` default. [seek] leaves it unchanged.
/// * `loopCount` is the signed number of completed wraps in looping playback:
///   `unwrappedTime == loopCount * duration + localTime`. A forward wrap past
///   `duration` increments it, a reverse wrap below `0` decrements it.
///   [reset] and [seek] reset it to `0`; clamped one-shots never change it.
/// * [ClipSampler.advance] with `rate == 0` is a pause: time, loop count and
///   direction are untouched. `reverse: true` or a negative `rate` reverses the
///   effective velocity. Negative `deltaSeconds` is rejected.
/// * [ClipSampler.sampleAt] does not change the clock. Times inside
///   `[0, duration]` are sampled directly (including the exact endpoints);
///   times outside that range wrap modulo `duration` (so negative times sample
///   the corresponding earlier phase). With `duration == 0` every time samples
///   the single-key value.
/// * Zero-duration clips are allowed only with single-key tracks, curves and
///   root tracks; sampling them returns the single key and advancing keeps
///   `localTime == 0` and `loopCount == 0`.
/// * A [MotionInterpolation.constant] track must contain exactly one key; a
///   single-key track of any interpolation mode returns that key at all times.
library;

import 'dart:typed_data';

import '../core/diagnostics.dart';
import '../skeleton/skeleton_definition.dart';
import 'pose_buffer.dart';
import 'pose_math.dart';

/// Interpolation applied between keys of a track or scalar curve.
///
/// [constant] carries exactly one key whose value is returned at all times.
/// [step] holds the previous key value (glTF `STEP`). [linear] linearly
/// interpolates translations/scales and spherical-linearly (shortest arc)
/// interpolates rotations. [cubicSpline] is glTF `CUBICSPLINE` with
/// time-scaled Hermite tangents; rotations are normalized after evaluation.
enum MotionInterpolation { constant, step, linear, cubicSpline }

/// TRS channel targeted by a [MotionTrack].
enum MotionChannel { translation, rotation, scale }

/// One joint channel sampled from key times.
///
/// [times] are strictly increasing seconds. [values] is flattened keys: each
/// key stores [componentCount] values (3 for translation/scale, 4 for
/// rotation), except [MotionInterpolation.cubicSpline], which stores
/// `[inTangent, value, outTangent]` per key ([componentCount] components each).
/// Tangents are glTF time-derivatives multiplied by the segment duration during
/// evaluation.
final class MotionTrack {
  const MotionTrack({
    required this.jointIndex,
    required this.channel,
    required this.interpolation,
    required this.times,
    required this.values,
  });

  /// Runtime joint index in the target skeleton.
  final int jointIndex;
  final MotionChannel channel;
  final MotionInterpolation interpolation;
  final Float64List times;
  final Float64List values;

  /// Number of components per key value: 3 for translation/scale, 4 for
  /// rotation.
  int get componentCount => channel == MotionChannel.rotation ? 4 : 3;

  /// Number of keys in [times].
  int get keyCount => times.length;

  /// Number of stored values per key: `componentCount * 3` for cubic splines,
  /// otherwise [componentCount].
  int get valueStride => interpolation == MotionInterpolation.cubicSpline
      ? componentCount * 3
      : componentCount;
}

/// Scalar control curve (for example a gameplay parameter driver).
///
/// Layout matches [MotionTrack] with one component per key: [values] holds one
/// value per key, or `[inTangent, value, outTangent]` per key for
/// [MotionInterpolation.cubicSpline].
final class ScalarCurve {
  const ScalarCurve({
    required this.id,
    required this.interpolation,
    required this.times,
    required this.values,
  });

  final String id;
  final MotionInterpolation interpolation;
  final Float64List times;
  final Float64List values;
}

/// Timed marker authored on a clip.
final class MotionMarker {
  const MotionMarker({
    required this.id,
    required this.time,
    this.bone,
    this.side,
    this.confidence = 1,
    this.metadata = const <String, Object?>{},
  });

  final String id;
  final double time;
  final String? bone;
  final String? side;
  final double confidence;
  final Map<String, Object?> metadata;
}

/// Foot/contact interval authored on a clip.
final class ContactWindow {
  const ContactWindow({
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

/// Optional extracted root motion sampled linearly (translation) and with
/// shortest-arc spherical interpolation (rotation).
final class RootMotionTrack {
  const RootMotionTrack({
    required this.jointIndex,
    required this.times,
    required this.translations,
    required this.rotations,
  });

  final int jointIndex;
  final Float64List times;

  /// Flattened `[x, y, z]` per key.
  final Float64List translations;

  /// Flattened `[x, y, z, w]` per key.
  final Float64List rotations;
}

/// Reusable, immutable motion clip.
///
/// The constructor is `const` and therefore does no validation. Call
/// [validateMotionClip] or construct a [ClipSampler] (which validates) before
/// sampling. [tracks] must be sorted strictly by `(jointIndex, channel.index)`
/// with at most one track per joint and channel.
final class MotionClip {
  const MotionClip({
    required this.id,
    required this.skeletonFingerprint,
    required this.duration,
    this.tracks = const <MotionTrack>[],
    this.curves = const <ScalarCurve>[],
    this.markers = const <MotionMarker>[],
    this.contactWindows = const <ContactWindow>[],
    this.rootTrack,
    this.metadata = const <String, Object?>{},
  });

  /// Stable clip identifier. Never used as a player identity.
  final String id;

  /// Skeleton fingerprint this clip samples into.
  final String skeletonFingerprint;

  /// Clip length in seconds; must be finite and non-negative.
  final double duration;

  /// Sorted by `(jointIndex, channel.index)`; no duplicate joint+channel.
  final List<MotionTrack> tracks;
  final List<ScalarCurve> curves;
  final List<MotionMarker> markers;
  final List<ContactWindow> contactWindows;

  /// Optional root motion data. Pose sampling uses [tracks] only; root motion
  /// is preserved here for extraction/controller layers.
  final RootMotionTrack? rootTrack;
  final Map<String, Object?> metadata;
}

/// Validates [clip] and throws [SceneLocomotionException] with structured
/// diagnostics for the first invalid data found.
///
/// [skeleton] is optional; when supplied, the clip fingerprint must match and
/// every target joint index must be inside the skeleton.
void validateMotionClip(MotionClip clip, {SkeletonDefinition? skeleton}) {
  final diagnostics = <Diagnostic>[];
  _collectClipDiagnostics(clip, skeleton, diagnostics);
  if (diagnostics.isNotEmpty) {
    throw SceneLocomotionException(
      diagnostics,
      message: 'Invalid motion clip "${clip.id}".',
    );
  }
}

/// Owns the playback clock and search cursor for one playing instance of a
/// [MotionClip].
final class ClipSampler {
  ClipSampler(this.clip, {SkeletonDefinition? skeleton})
    : _cursors = Int32List(clip.tracks.length) {
    validateMotionClip(clip, skeleton: skeleton);
    int prior = -1;
    for (final t in clip.tracks) {
      if (prior != t.jointIndex) _jointTotal++;
      prior = t.jointIndex;
    }
    _invalidateCursors();
  }

  /// Cursor sentinel: no key located yet since construction/reset/seek.
  static const int _cursorInvalid = -2;

  final MotionClip clip;
  final Int32List _cursors;
  int _jointTotal = 0, _sampledTracks = 0, _sampledJoints = 0;

  /// Distinct authored joints and channels evaluated by the latest pose sample.
  int get sampledJoints => _sampledJoints;
  int get sampledTracks => _sampledTracks;
  final Float64List _q0 = Float64List(4);
  final Float64List _q1 = Float64List(4);
  final Float64List _hermite = Float64List(4);

  double _localTime = 0;
  int _direction = 1;
  int _loopCount = 0;
  int _binarySearches = 0;
  int _cursorAdvances = 0;

  /// Current local sample time in `[0, duration]` (`0` when `duration == 0`).
  double get localTime => _localTime;

  /// `+1` for forward playback, `-1` for reverse playback.
  int get direction => _direction;

  /// Signed completed loop wraps; `unwrappedTime == loopCount * duration +
  /// localTime`.
  int get loopCount => _loopCount;

  /// Signed unwrapped playback time in seconds.
  double get unwrappedTime => _loopCount * clip.duration + _localTime;

  /// Number of key-locator binary searches performed since construction.
  ///
  /// Diagnostic counter used to verify that sequential playback advances the
  /// cached cursor while discontinuous seeks fall back to binary search.
  int get binarySearchCount => _binarySearches;

  /// Number of key-locator cursor advances performed since construction.
  int get cursorAdvanceCount => _cursorAdvances;

  /// Resets clock to `0`, loop count to `0`, direction to `+1` and invalidates
  /// the search cursor. Diagnostic counters are cumulative and not reset.
  void reset() {
    _localTime = 0;
    _direction = 1;
    _loopCount = 0;
    _invalidateCursors();
  }

  /// Sets [localTime] to [localTime] clamped to `[0, duration]`, resets
  /// [loopCount] to `0` and invalidates the search cursor so the next sample
  /// uses binary search. [direction] is preserved.
  void seek(double localTime) {
    _requireFinite(localTime, 'localTime', 'sampler.invalid_time');
    final duration = clip.duration;
    if (duration == 0) {
      _localTime = 0;
    } else {
      var value = localTime;
      if (value < 0) value = 0;
      if (value > duration) value = duration;
      _localTime = value == 0 ? 0 : value;
    }
    _loopCount = 0;
    _invalidateCursors();
  }

  /// Advances the clock by [deltaSeconds] scaled by [rate] and direction.
  ///
  /// The effective velocity is `deltaSeconds * rate * (reverse ? -1 : 1)`.
  /// `rate == 0` pauses (nothing changes). With `loop: true` time wraps into
  /// `[0, duration)` and [loopCount] tracks forward (`+`) and reverse (`-`)
  /// wraps. With `loop: false` time clamps to `[0, duration]` and [loopCount]
  /// is unchanged. Zero-duration clips stay at time `0`.
  void advance(
    double deltaSeconds, {
    double rate = 1,
    bool loop = true,
    bool reverse = false,
  }) {
    _requireFinite(deltaSeconds, 'deltaSeconds', 'sampler.invalid_advance');
    if (deltaSeconds < 0) {
      throw SceneLocomotionException(<Diagnostic>[
        const Diagnostic(
          stage: _samplerStage,
          code: 'sampler.invalid_advance',
          severity: DiagnosticSeverity.error,
          message:
              'deltaSeconds must be non-negative; use reverse or a '
              'negative rate for negative playback.',
          fieldPath: 'deltaSeconds',
        ),
      ], message: 'Invalid advance step.');
    }
    _requireFinite(rate, 'rate', 'sampler.invalid_advance');
    final velocity = deltaSeconds * rate * (reverse ? -1.0 : 1.0);
    if (!velocity.isFinite) {
      throw SceneLocomotionException(<Diagnostic>[
        const Diagnostic(
          stage: _samplerStage,
          code: 'sampler.invalid_advance',
          severity: DiagnosticSeverity.error,
          message: 'Effective advance velocity is not finite.',
          fieldPath: 'rate',
        ),
      ], message: 'Invalid advance step.');
    }
    if (velocity == 0) return;
    final nextDirection = velocity > 0 ? 1 : -1;
    final duration = clip.duration;
    if (duration == 0) {
      _direction = nextDirection;
      _localTime = 0;
      return;
    }
    if (!loop) {
      var next = _localTime + velocity;
      if (next < 0) next = 0;
      if (next > duration) next = duration;
      _direction = nextDirection;
      _localTime = next == 0 ? 0 : next;
      return;
    }
    final total = _loopCount * duration + _localTime + velocity;
    final quotient = total / duration;
    if (!quotient.isFinite || quotient.abs() > 9e15) {
      throw SceneLocomotionException(<Diagnostic>[
        const Diagnostic(
          stage: _samplerStage,
          code: 'sampler.time_overflow',
          severity: DiagnosticSeverity.error,
          message: 'Looped advance would exceed the supported loop count.',
          fieldPath: 'deltaSeconds',
        ),
      ], message: 'Invalid advance step.');
    }
    var nextLoop = quotient.floor();
    var nextLocal = total - nextLoop * duration;
    if (nextLocal < 0) nextLocal = 0;
    if (nextLocal >= duration) {
      nextLocal -= duration;
      nextLoop += 1;
    }
    if (nextLocal < 0) nextLocal = 0;
    // Commit clock, wrap count and direction together after validation.
    _direction = nextDirection;
    _loopCount = nextLoop;
    _localTime = nextLocal == 0 ? 0 : nextLocal;
  }

  /// Samples the whole clip at [localTime] into [output].
  ///
  /// Every joint channel starts from the skeleton reference and authored
  /// channel bits are reset first, then each track writes its joint channel,
  /// so sparse clips never keep stale output memory. The clock, loop count and
  /// direction are unchanged.
  void sampleInto(PoseBuffer output) {
    _checkOutput(output);
    _samplePose(output, _localTime);
  }

  /// Samples the clip at [localTime] into [output] without changing the clock.
  ///
  /// Times inside `[0, duration]` are sampled directly (exact endpoints
  /// included); other finite times wrap modulo `duration`. Sequential calls
  /// advance the cached per-track cursor; discontinuous jumps binary search.
  ///
  /// With [enabledJoints], update only nonzero joint indices in a previous
  /// sample of the same clip. The other channels and authored bits are held.
  void sampleAt(
    PoseBuffer output,
    double localTime, {
    Uint8List? enabledJoints,
  }) {
    _requireFinite(localTime, 'localTime', 'sampler.invalid_time');
    _checkOutput(output);
    final time = _resolveSampleTime(localTime);
    if (enabledJoints == null) {
      _samplePose(output, time);
      return;
    }
    if (enabledJoints.length != output.jointCount) {
      throw ArgumentError('Expected a flag per joint');
    }
    _sampledTracks = _sampledJoints = 0;
    int prior = -1;
    for (int i = 0; i < clip.tracks.length; i++) {
      final track = clip.tracks[i];
      if (enabledJoints[track.jointIndex] == 0) continue;
      _sampleTrack(track, i, output, time);
      _sampledTracks++;
      if (prior != track.jointIndex) _sampledJoints++;
      prior = track.jointIndex;
    }
  }

  /// Samples one [track] channel into [output] at [localTime] without changing
  /// the clock. Other joints and channels of [output] are left untouched.
  ///
  /// [track] must be one of [clip].tracks (which reuses its cursor) or a valid
  /// track for [output]'s skeleton (validated, binary searched).
  void sampleTrackInto(MotionTrack track, PoseBuffer output, double localTime) {
    _requireFinite(localTime, 'localTime', 'sampler.invalid_time');
    _checkOutput(output);
    final time = _resolveSampleTime(localTime);
    var trackIndex = -1;
    for (var i = 0; i < clip.tracks.length; i++) {
      if (identical(clip.tracks[i], track)) {
        trackIndex = i;
        break;
      }
    }
    if (trackIndex < 0) {
      final diagnostics = <Diagnostic>[];
      _collectTrackDiagnostics(
        track,
        'track',
        jointCount: output.jointCount,
        zeroDuration: clip.duration == 0,
        diagnostics: diagnostics,
        resourceId: clip.id,
      );
      if (diagnostics.isNotEmpty) {
        throw SceneLocomotionException(
          diagnostics,
          message: 'Invalid motion track.',
        );
      }
    }
    _sampleTrack(track, trackIndex, output, time);
  }

  /// Evaluates scalar control curve [curve] at [localTime] using the same time
  /// wrapping rules as [sampleAt]. Does not change the clock.
  double sampleCurve(ScalarCurve curve, double localTime) {
    _requireFinite(localTime, 'localTime', 'sampler.invalid_time');
    var known = false;
    for (final candidate in clip.curves) {
      if (identical(candidate, curve)) {
        known = true;
        break;
      }
    }
    if (!known) {
      final diagnostics = <Diagnostic>[];
      _collectCurveDiagnostics(
        curve,
        'curve',
        zeroDuration: clip.duration == 0,
        diagnostics: diagnostics,
        resourceId: clip.id,
      );
      if (diagnostics.isNotEmpty) {
        throw SceneLocomotionException(
          diagnostics,
          message: 'Invalid scalar curve.',
        );
      }
    }
    final time = _resolveSampleTime(localTime);
    final times = curve.times;
    final n = times.length;
    final values = curve.values;
    if (curve.interpolation == MotionInterpolation.constant || n == 1) {
      return curve.interpolation == MotionInterpolation.cubicSpline
          ? values[1]
          : values[0];
    }
    final k = _locateCurveKey(times, time);
    if (k < 0) {
      return curve.interpolation == MotionInterpolation.cubicSpline
          ? values[1]
          : values[0];
    }
    if (k >= n - 1) {
      final base =
          (n - 1) *
          (curve.interpolation == MotionInterpolation.cubicSpline ? 3 : 1);
      return curve.interpolation == MotionInterpolation.cubicSpline
          ? values[base + 1]
          : values[base];
    }
    if (time == times[k]) {
      final base =
          k * (curve.interpolation == MotionInterpolation.cubicSpline ? 3 : 1);
      return curve.interpolation == MotionInterpolation.cubicSpline
          ? values[base + 1]
          : values[base];
    }
    switch (curve.interpolation) {
      case MotionInterpolation.constant:
        return values[0];
      case MotionInterpolation.step:
        final base =
            k *
            (curve.interpolation == MotionInterpolation.cubicSpline ? 3 : 1);
        return values[base];
      case MotionInterpolation.linear:
        final v0 = values[k];
        final v1 = values[k + 1];
        final u = (time - times[k]) / (times[k + 1] - times[k]);
        return v0 + (v1 - v0) * u;
      case MotionInterpolation.cubicSpline:
        final dt = times[k + 1] - times[k];
        final u = (time - times[k]) / dt;
        _fillHermite(u);
        return _cubicComponent(values, k * 3, (k + 1) * 3, 0, 1, dt, _hermite);
    }
  }

  void _invalidateCursors() {
    _cursors.fillRange(0, _cursors.length, _cursorInvalid);
  }

  double _resolveSampleTime(double time) {
    final duration = clip.duration;
    if (duration == 0) return 0;
    if (time >= 0 && time <= duration) return time == 0 ? 0 : time;
    var wrapped = time % duration;
    if (wrapped < 0) wrapped += duration;
    if (wrapped >= duration) wrapped = 0;
    return wrapped == 0 ? 0 : wrapped;
  }

  void _checkOutput(PoseBuffer output) {
    final expected = clip.skeletonFingerprint;
    final actual = output.skeleton.fingerprint;
    if (actual != expected) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _samplerStage,
          code: 'sampler.skeleton_mismatch',
          severity: DiagnosticSeverity.error,
          message:
              'MotionClip "${clip.id}" targets skeleton "$expected" but the '
              'PoseBuffer uses "$actual".',
          resourceId: clip.id,
          remediation:
              'Sample into a PoseBuffer built from the matching skeleton or '
              'retarget the motion first.',
        ),
      ], message: 'Skeleton mismatch for clip "${clip.id}".');
    }
  }

  void _samplePose(PoseBuffer output, double time) {
    _sampledTracks = clip.tracks.length;
    _sampledJoints = _jointTotal;
    output.resetToReference();
    final tracks = clip.tracks;
    for (var i = 0; i < tracks.length; i++) {
      _sampleTrack(tracks[i], i, output, time);
    }
  }

  void _sampleTrack(
    MotionTrack track,
    int trackIndex,
    PoseBuffer output,
    double time,
  ) {
    if (track.jointIndex < 0 || track.jointIndex >= output.jointCount) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _samplerStage,
          code: 'sampler.joint_out_of_range',
          severity: DiagnosticSeverity.error,
          message:
              'Track target joint ${track.jointIndex} is out of range for a '
              'skeleton with ${output.jointCount} joint(s).',
          resourceId: clip.id,
          fieldPath: trackIndex >= 0 ? 'tracks[$trackIndex].jointIndex' : null,
        ),
      ], message: 'Track target joint out of range.');
    }
    final times = track.times;
    final n = times.length;
    if (track.interpolation == MotionInterpolation.constant || n == 1) {
      _writeKeyValue(track, 0, output);
      return;
    }
    final k = _locateKey(track, trackIndex, time);
    if (k < 0) {
      _writeKeyValue(track, 0, output);
      return;
    }
    if (k >= n - 1) {
      _writeKeyValue(track, n - 1, output);
      return;
    }
    if (time == times[k]) {
      _writeKeyValue(track, k, output);
      return;
    }
    switch (track.interpolation) {
      case MotionInterpolation.constant:
        _writeKeyValue(track, 0, output);
      case MotionInterpolation.step:
        _writeKeyValue(track, k, output);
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

  int _valueOffset(MotionTrack track, int key) {
    final componentCount = track.componentCount;
    final stride = track.interpolation == MotionInterpolation.cubicSpline
        ? componentCount * 3
        : componentCount;
    return key * stride +
        (track.interpolation == MotionInterpolation.cubicSpline
            ? componentCount
            : 0);
  }

  void _writeKeyValue(MotionTrack track, int key, PoseBuffer output) {
    final values = track.values;
    final offset = _valueOffset(track, key);
    final joint = track.jointIndex;
    switch (track.channel) {
      case MotionChannel.translation:
        output.setTranslation(
          joint,
          values[offset],
          values[offset + 1],
          values[offset + 2],
        );
      case MotionChannel.rotation:
        quatNormalizeInto(values, offset, _q0, 0);
        output.setRotation(joint, _q0[0], _q0[1], _q0[2], _q0[3]);
      case MotionChannel.scale:
        output.setScale(
          joint,
          values[offset],
          values[offset + 1],
          values[offset + 2],
        );
    }
  }

  void _writeLinear(MotionTrack track, int key, double u, PoseBuffer output) {
    final values = track.values;
    final joint = track.jointIndex;
    if (track.channel == MotionChannel.rotation) {
      final base0 = _valueOffset(track, key);
      final base1 = _valueOffset(track, key + 1);
      quatSlerpInto(values, base0, values, base1, u, _q0, 0);
      output.setRotation(joint, _q0[0], _q0[1], _q0[2], _q0[3]);
      return;
    }
    final base0 = _valueOffset(track, key);
    final base1 = _valueOffset(track, key + 1);
    final x = values[base0] + (values[base1] - values[base0]) * u;
    final y = values[base0 + 1] + (values[base1 + 1] - values[base0 + 1]) * u;
    final z = values[base0 + 2] + (values[base1 + 2] - values[base0 + 2]) * u;
    if (track.channel == MotionChannel.translation) {
      output.setTranslation(joint, x, y, z);
    } else {
      output.setScale(joint, x, y, z);
    }
  }

  void _writeCubic(
    MotionTrack track,
    int key,
    double dt,
    double u,
    PoseBuffer output,
  ) {
    final values = track.values;
    final componentCount = track.componentCount;
    final base0 = key * 3 * componentCount;
    final base1 = (key + 1) * 3 * componentCount;
    _fillHermite(u);
    final joint = track.jointIndex;
    if (track.channel == MotionChannel.rotation) {
      for (var c = 0; c < 4; c++) {
        _q0[c] = _cubicComponent(values, base0, base1, c, 4, dt, _hermite);
      }
      quatNormalizeInto(_q0, 0, _q1, 0);
      output.setRotation(joint, _q1[0], _q1[1], _q1[2], _q1[3]);
      return;
    }
    final x = _cubicComponent(values, base0, base1, 0, 3, dt, _hermite);
    final y = _cubicComponent(values, base0, base1, 1, 3, dt, _hermite);
    final z = _cubicComponent(values, base0, base1, 2, 3, dt, _hermite);
    if (track.channel == MotionChannel.translation) {
      output.setTranslation(joint, x, y, z);
    } else {
      output.setScale(joint, x, y, z);
    }
  }

  void _fillHermite(double u) {
    final u2 = u * u;
    final u3 = u2 * u;
    _hermite[0] = 2 * u3 - 3 * u2 + 1;
    _hermite[1] = u3 - 2 * u2 + u;
    _hermite[2] = -2 * u3 + 3 * u2;
    _hermite[3] = u3 - u2;
  }

  int _locateKey(MotionTrack track, int trackIndex, double time) {
    final times = track.times;
    final n = times.length;
    if (n == 1) return time >= times[0] ? 0 : -1;
    if (time < times[0]) {
      if (trackIndex >= 0) _cursors[trackIndex] = -1;
      return -1;
    }
    if (time == times[0]) {
      if (trackIndex >= 0) _cursors[trackIndex] = 0;
      return 0;
    }
    if (time >= times[n - 1]) {
      if (trackIndex >= 0) _cursors[trackIndex] = n - 1;
      return n - 1;
    }
    final cursor = trackIndex >= 0 ? _cursors[trackIndex] : _cursorInvalid;
    if (cursor >= 0 && cursor < n) {
      if (time == times[cursor]) return cursor;
      if (time > times[cursor]) {
        var k = cursor;
        while (k + 1 < n && times[k + 1] <= time) {
          k++;
          if (k - cursor > 8) {
            _binarySearches++;
            final found = _binarySearch(times, time);
            _cursors[trackIndex] = found;
            return found;
          }
        }
        _cursors[trackIndex] = k;
        _cursorAdvances++;
        return k;
      }
      var k = cursor;
      while (k >= 0 && times[k] > time) {
        k--;
        if (cursor - k > 8) {
          _binarySearches++;
          final found = _binarySearch(times, time);
          _cursors[trackIndex] = found;
          return found;
        }
      }
      _cursors[trackIndex] = k;
      _cursorAdvances++;
      return k;
    }
    _binarySearches++;
    final found = _binarySearch(times, time);
    if (trackIndex >= 0) _cursors[trackIndex] = found;
    return found;
  }

  static int _locateCurveKey(Float64List times, double time) {
    final n = times.length;
    if (time < times[0]) return -1;
    if (time >= times[n - 1]) return n - 1;
    return _binarySearch(times, time);
  }

  static int _binarySearch(Float64List times, double time) {
    var lo = 0;
    var hi = times.length - 1;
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
}

const String _samplerStage = 'sampler';

void _requireFinite(double value, String fieldPath, String code) {
  if (value.isFinite) return;
  throw SceneLocomotionException(<Diagnostic>[
    Diagnostic(
      stage: _samplerStage,
      code: code,
      severity: DiagnosticSeverity.error,
      message: '$fieldPath must be finite, got $value.',
      fieldPath: fieldPath,
    ),
  ], message: 'Invalid $fieldPath.');
}

double _cubicComponent(
  Float64List values,
  int base0,
  int base1,
  int component,
  int componentCount,
  double dt,
  Float64List hermite,
) {
  final v0 = values[base0 + componentCount + component];
  final out0 = values[base0 + 2 * componentCount + component];
  final v1 = values[base1 + componentCount + component];
  final in1 = values[base1 + component];
  return hermite[0] * v0 +
      dt * hermite[1] * out0 +
      hermite[2] * v1 +
      dt * hermite[3] * in1;
}

const String _validationStage = 'motion';

Diagnostic _diag(
  String code,
  String message, {
  required String resourceId,
  String? fieldPath,
  String? remediation,
}) {
  return Diagnostic(
    stage: _validationStage,
    code: code,
    severity: DiagnosticSeverity.error,
    message: message,
    resourceId: resourceId,
    fieldPath: fieldPath,
    remediation: remediation,
  );
}

void _collectClipDiagnostics(
  MotionClip clip,
  SkeletonDefinition? skeleton,
  List<Diagnostic> diagnostics,
) {
  final resourceId = clip.id;
  if (clip.id.isEmpty) {
    diagnostics.add(
      _diag(
        'motion.invalid_id',
        'MotionClip id must not be empty.',
        resourceId: resourceId,
        fieldPath: 'id',
        remediation: 'Assign a stable non-empty clip id.',
      ),
    );
  }
  if (clip.skeletonFingerprint.isEmpty) {
    diagnostics.add(
      _diag(
        'motion.invalid_fingerprint',
        'MotionClip skeletonFingerprint must not be empty.',
        resourceId: resourceId,
        fieldPath: 'skeletonFingerprint',
      ),
    );
  } else if (skeleton != null &&
      clip.skeletonFingerprint != skeleton.fingerprint) {
    diagnostics.add(
      _diag(
        'motion.skeleton_mismatch',
        'MotionClip "${clip.id}" targets skeleton '
            '"${clip.skeletonFingerprint}" but validation used '
            '"${skeleton.fingerprint}".',
        resourceId: resourceId,
        fieldPath: 'skeletonFingerprint',
        remediation: 'Retarget the clip or validate against its skeleton.',
      ),
    );
  }
  final duration = clip.duration;
  final durationValid = duration.isFinite && duration >= 0;
  if (!durationValid) {
    diagnostics.add(
      _diag(
        'motion.invalid_duration',
        'MotionClip duration must be finite and non-negative, got $duration.',
        resourceId: resourceId,
        fieldPath: 'duration',
      ),
    );
  }
  final zeroDuration = durationValid && duration == 0;
  final jointCount = skeleton?.jointCount;

  for (var i = 1; i < clip.tracks.length; i++) {
    final previous = clip.tracks[i - 1];
    final current = clip.tracks[i];
    if (current.jointIndex == previous.jointIndex &&
        current.channel == previous.channel) {
      diagnostics.add(
        _diag(
          'motion.duplicate_track',
          'Duplicate track for joint ${current.jointIndex} channel '
              '${current.channel.name} at tracks[$i].',
          resourceId: resourceId,
          fieldPath: 'tracks[$i]',
          remediation: 'Store at most one track per joint and channel.',
        ),
      );
    } else if (current.jointIndex < previous.jointIndex ||
        (current.jointIndex == previous.jointIndex &&
            current.channel.index < previous.channel.index)) {
      diagnostics.add(
        _diag(
          'motion.track_order',
          'Tracks must be sorted by jointIndex then channel; tracks[$i] '
              '(joint ${current.jointIndex}, ${current.channel.name}) follows '
              'tracks[${i - 1}] (joint ${previous.jointIndex}, '
              '${previous.channel.name}).',
          resourceId: resourceId,
          fieldPath: 'tracks[$i]',
          remediation: 'Sort tracks by jointIndex then MotionChannel order.',
        ),
      );
    }
  }

  for (var i = 0; i < clip.tracks.length; i++) {
    _collectTrackDiagnostics(
      clip.tracks[i],
      'tracks[$i]',
      jointCount: jointCount,
      zeroDuration: zeroDuration,
      diagnostics: diagnostics,
      resourceId: resourceId,
    );
  }
  for (var i = 0; i < clip.curves.length; i++) {
    _collectCurveDiagnostics(
      clip.curves[i],
      'curves[$i]',
      zeroDuration: zeroDuration,
      diagnostics: diagnostics,
      resourceId: resourceId,
    );
  }
  if (clip.rootTrack != null) {
    _collectRootTrackDiagnostics(
      clip.rootTrack!,
      'rootTrack',
      jointCount: jointCount,
      zeroDuration: zeroDuration,
      diagnostics: diagnostics,
      resourceId: resourceId,
    );
  }
  for (var i = 0; i < clip.markers.length; i++) {
    final marker = clip.markers[i];
    if (marker.id.isEmpty) {
      diagnostics.add(
        _diag(
          'motion.invalid_id',
          'Marker at markers[$i] has an empty id.',
          resourceId: resourceId,
          fieldPath: 'markers[$i].id',
        ),
      );
    }
    if (!marker.time.isFinite || marker.time < 0) {
      diagnostics.add(
        _diag(
          'motion.invalid_marker',
          'Marker "${marker.id}" time must be finite and non-negative, got '
              '${marker.time}.',
          resourceId: resourceId,
          fieldPath: 'markers[$i].time',
        ),
      );
    }
    if (!marker.confidence.isFinite) {
      diagnostics.add(
        _diag(
          'motion.invalid_marker',
          'Marker "${marker.id}" confidence must be finite, got '
              '${marker.confidence}.',
          resourceId: resourceId,
          fieldPath: 'markers[$i].confidence',
        ),
      );
    }
  }
  for (var i = 0; i < clip.contactWindows.length; i++) {
    final window = clip.contactWindows[i];
    if (window.id.isEmpty) {
      diagnostics.add(
        _diag(
          'motion.invalid_id',
          'Contact window at contactWindows[$i] has an empty id.',
          resourceId: resourceId,
          fieldPath: 'contactWindows[$i].id',
        ),
      );
    }
    if (!window.startTime.isFinite ||
        !window.endTime.isFinite ||
        window.startTime < 0 ||
        window.endTime < window.startTime) {
      diagnostics.add(
        _diag(
          'motion.invalid_contact_window',
          'Contact window "${window.id}" must have finite non-negative times '
              'with startTime <= endTime, got [${window.startTime}, '
              '${window.endTime}].',
          resourceId: resourceId,
          fieldPath: 'contactWindows[$i]',
        ),
      );
    }
  }
}

void _collectJointIndex(
  int jointIndex,
  String fieldPath,
  int? jointCount,
  List<Diagnostic> diagnostics,
  String resourceId,
) {
  if (jointIndex < 0 || (jointCount != null && jointIndex >= jointCount)) {
    final detail = jointCount == null
        ? 'jointIndex must be non-negative, got $jointIndex.'
        : 'jointIndex $jointIndex is out of range for a skeleton with '
              '$jointCount joint(s).';
    diagnostics.add(
      _diag(
        'motion.joint_out_of_range',
        detail,
        resourceId: resourceId,
        fieldPath: fieldPath,
        remediation: 'Target a runtime joint index that exists in the rig.',
      ),
    );
  }
}

void _collectTimeDiagnostics(
  Float64List times,
  String fieldPath,
  List<Diagnostic> diagnostics,
  String resourceId,
) {
  var reportedNonFinite = false;
  var reportedNegative = false;
  var reportedDuplicate = false;
  var reportedUnsorted = false;
  var havePrevious = false;
  var previous = 0.0;
  for (var i = 0; i < times.length; i++) {
    final time = times[i];
    if (!time.isFinite) {
      if (!reportedNonFinite) {
        diagnostics.add(
          _diag(
            'motion.nonfinite_time',
            'Time at $fieldPath[$i] is not finite ($time).',
            resourceId: resourceId,
            fieldPath: '$fieldPath[$i]',
          ),
        );
        reportedNonFinite = true;
      }
      havePrevious = false;
      continue;
    }
    if (time < 0 && !reportedNegative) {
      diagnostics.add(
        _diag(
          'motion.negative_time',
          'Key time at $fieldPath[$i] is negative ($time).',
          resourceId: resourceId,
          fieldPath: '$fieldPath[$i]',
          remediation: 'Author key times in non-negative seconds.',
        ),
      );
      reportedNegative = true;
    }
    if (havePrevious) {
      if (time == previous && !reportedDuplicate) {
        diagnostics.add(
          _diag(
            'motion.duplicate_time',
            'Duplicate key time $time at $fieldPath[$i].',
            resourceId: resourceId,
            fieldPath: '$fieldPath[$i]',
            remediation:
                'Key times must be strictly increasing; remove duplicate keys.',
          ),
        );
        reportedDuplicate = true;
      } else if (time < previous && !reportedUnsorted) {
        diagnostics.add(
          _diag(
            'motion.unsorted_time',
            'Key time $time at $fieldPath[$i] is smaller than the previous key '
                'time $previous.',
            resourceId: resourceId,
            fieldPath: '$fieldPath[$i]',
            remediation: 'Sort key times in strictly increasing order.',
          ),
        );
        reportedUnsorted = true;
      }
    }
    previous = time;
    havePrevious = true;
  }
}

void _collectFiniteValues(
  Float64List values,
  String fieldPath,
  List<Diagnostic> diagnostics,
  String resourceId,
) {
  for (var i = 0; i < values.length; i++) {
    if (!values[i].isFinite) {
      diagnostics.add(
        _diag(
          'motion.nonfinite_value',
          'Value at $fieldPath[$i] is not finite (${values[i]}).',
          resourceId: resourceId,
          fieldPath: '$fieldPath[$i]',
        ),
      );
      return;
    }
  }
}

void _collectTrackDiagnostics(
  MotionTrack track,
  String path, {
  required int? jointCount,
  required bool zeroDuration,
  required List<Diagnostic> diagnostics,
  required String resourceId,
}) {
  _collectJointIndex(
    track.jointIndex,
    '$path.jointIndex',
    jointCount,
    diagnostics,
    resourceId,
  );
  final n = track.times.length;
  if (n == 0) {
    diagnostics.add(
      _diag(
        'motion.empty_track',
        'Track at $path has no keys.',
        resourceId: resourceId,
        fieldPath: '$path.times',
        remediation:
            'Omit untracked channels instead of adding an empty track.',
      ),
    );
  }
  _collectTimeDiagnostics(track.times, '$path.times', diagnostics, resourceId);
  if (n > 0 && n != 1) {
    if (zeroDuration) {
      diagnostics.add(
        _diag(
          'motion.zero_duration_track',
          'Zero-duration clips allow only single-key tracks; $path has $n keys.',
          resourceId: resourceId,
          fieldPath: '$path.times',
        ),
      );
    } else if (track.interpolation == MotionInterpolation.constant) {
      diagnostics.add(
        _diag(
          'motion.invalid_constant_track',
          'Constant track at $path must have exactly one key, found $n.',
          resourceId: resourceId,
          fieldPath: '$path.interpolation',
        ),
      );
    }
  }
  final expected = n * track.valueStride;
  if (track.values.length != expected) {
    diagnostics.add(
      _diag(
        'motion.invalid_component_count',
        'Track at $path expects $expected value(s) ($n key(s) × '
            '${track.valueStride} stride) but has ${track.values.length}.',
        resourceId: resourceId,
        fieldPath: '$path.values',
      ),
    );
  }
  _collectFiniteValues(track.values, '$path.values', diagnostics, resourceId);
}

void _collectCurveDiagnostics(
  ScalarCurve curve,
  String path, {
  required bool zeroDuration,
  required List<Diagnostic> diagnostics,
  required String resourceId,
}) {
  if (curve.id.isEmpty) {
    diagnostics.add(
      _diag(
        'motion.invalid_id',
        'Scalar curve at $path has an empty id.',
        resourceId: resourceId,
        fieldPath: '$path.id',
      ),
    );
  }
  final n = curve.times.length;
  if (n == 0) {
    diagnostics.add(
      _diag(
        'motion.empty_track',
        'Scalar curve at $path has no keys.',
        resourceId: resourceId,
        fieldPath: '$path.times',
      ),
    );
  }
  _collectTimeDiagnostics(curve.times, '$path.times', diagnostics, resourceId);
  if (n > 0 && n != 1) {
    if (zeroDuration) {
      diagnostics.add(
        _diag(
          'motion.zero_duration_track',
          'Zero-duration clips allow only single-key curves; $path has $n keys.',
          resourceId: resourceId,
          fieldPath: '$path.times',
        ),
      );
    } else if (curve.interpolation == MotionInterpolation.constant) {
      diagnostics.add(
        _diag(
          'motion.invalid_constant_track',
          'Constant scalar curve at $path must have exactly one key, found $n.',
          resourceId: resourceId,
          fieldPath: '$path.interpolation',
        ),
      );
    }
  }
  final stride = curve.interpolation == MotionInterpolation.cubicSpline ? 3 : 1;
  final expected = n * stride;
  if (curve.values.length != expected) {
    diagnostics.add(
      _diag(
        'motion.invalid_component_count',
        'Scalar curve at $path expects $expected value(s) but has '
            '${curve.values.length}.',
        resourceId: resourceId,
        fieldPath: '$path.values',
      ),
    );
  }
  _collectFiniteValues(curve.values, '$path.values', diagnostics, resourceId);
}

void _collectRootTrackDiagnostics(
  RootMotionTrack root,
  String path, {
  required int? jointCount,
  required bool zeroDuration,
  required List<Diagnostic> diagnostics,
  required String resourceId,
}) {
  _collectJointIndex(
    root.jointIndex,
    '$path.jointIndex',
    jointCount,
    diagnostics,
    resourceId,
  );
  final n = root.times.length;
  if (n == 0) {
    diagnostics.add(
      _diag(
        'motion.empty_track',
        'Root motion track at $path has no keys.',
        resourceId: resourceId,
        fieldPath: '$path.times',
      ),
    );
  }
  _collectTimeDiagnostics(root.times, '$path.times', diagnostics, resourceId);
  if (n > 1 && zeroDuration) {
    diagnostics.add(
      _diag(
        'motion.zero_duration_track',
        'Zero-duration clips allow only a single-key root track; $path has '
            '$n keys.',
        resourceId: resourceId,
        fieldPath: '$path.times',
      ),
    );
  }
  if (root.translations.length != n * 3) {
    diagnostics.add(
      _diag(
        'motion.invalid_component_count',
        'Root motion translations at $path expect ${n * 3} value(s) but have '
            '${root.translations.length}.',
        resourceId: resourceId,
        fieldPath: '$path.translations',
      ),
    );
  }
  if (root.rotations.length != n * 4) {
    diagnostics.add(
      _diag(
        'motion.invalid_component_count',
        'Root motion rotations at $path expect ${n * 4} value(s) but have '
            '${root.rotations.length}.',
        resourceId: resourceId,
        fieldPath: '$path.rotations',
      ),
    );
  }
  _collectFiniteValues(
    root.translations,
    '$path.translations',
    diagnostics,
    resourceId,
  );
  _collectFiniteValues(
    root.rotations,
    '$path.rotations',
    diagnostics,
    resourceId,
  );
}
