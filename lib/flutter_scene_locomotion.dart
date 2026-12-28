import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';

export 'src/animation/motion_clip.dart';
export 'src/animation/motion_library.dart' hide PlaybackLoad;
export 'src/animation/pose_buffer.dart';
export 'src/animation/pose_math.dart';
export 'src/core/diagnostics.dart';
export 'src/core/lifecycle.dart';
export 'src/flutter_scene/asset_source.dart';
export 'src/flutter_scene/embedded_animation_adapter.dart';
export 'src/flutter_scene/flutter_scene_binding.dart';
export 'src/serialization/motion_clip_codec.dart';
export 'src/serialization/motion_manifest.dart';
export 'src/skeleton/skeleton_definition.dart';

/// A full two-step cycle. Start both cycles on left heel strike.
typedef Gait = ({String name, double strideMetres, double stanceFraction});

/// Distance-synchronised locomotion on one instance of a skinned model.
/// Supply in-place clips. Physics owns displacement, yaw and ballistic height.
/// Call [advance] per physics step and [apply] once before drawing.
final class LocomotionMixer {
  LocomotionMixer(
    Node model, {
    required String idle,
    required this.walk,
    required this.run,
    required String jump,
    required this.takeoffSeconds,
    required this.touchdownSeconds,
    this.walkSpeed = 1.5,
    this.runSpeed = 4,
  }) {
    for (final gait in [walk, run]) {
      if (!gait.strideMetres.isFinite ||
          gait.strideMetres <= 0 ||
          !(gait.stanceFraction > 0 && gait.stanceFraction < 1)) {
        throw ArgumentError.value(gait);
      }
    }
    if (!(runSpeed > walkSpeed && walkSpeed > 0 && runSpeed.isFinite) ||
        {idle, walk.name, run.name, jump}.length != 4) {
      throw ArgumentError(
        'Expected distinct clips and increasing positive speeds',
      );
    }
    _idle = _bind(model, idle);
    _walk = _bind(model, walk.name);
    _run = _bind(model, run.name);
    _jump = _bind(model, jump);
    if (!(takeoffSeconds > 0 &&
        touchdownSeconds > takeoffSeconds &&
        touchdownSeconds < _jump.duration)) {
      throw ArgumentError('Jump events must be ordered within the clip');
    }
  }

  final Gait walk, run;
  final double walkSpeed, runSpeed, takeoffSeconds, touchdownSeconds;
  final _player = AnimationPlayer();
  late final _Track _idle, _walk, _run, _jump;

  _Track _bind(Node model, String name) {
    final animation = model.findAnimationByName(name);
    if (animation == null || animation.endTime <= 0) {
      throw StateError('Missing or empty animation "$name"');
    }
    return _Track(
      _player.createAnimationClip(animation, model),
      animation.endTime,
    );
  }

  double _idleTime = 0, _phase = 0, _moving = 0, _running = 0;
  double _jumpTime = 0, _jumpWeight = 0;
  bool _inAir = false;
  double get phase => _phase;

  void reset() {
    _idleTime = _phase = _moving = _running = _jumpTime = _jumpWeight = 0;
    _inAir = false;
  }

  static double _ease(double value) {
    final x = value.clamp(0.0, 1.0);
    return x * x * (3 - 2 * x);
  }

  /// [anticipation] goes from 0 to 1 before launch. While airborne,
  /// [flight] runs from 0 through .5 at the apex to 1 at ground contact.
  /// A drop without takeoff starts in the falling half of the clip.
  void advance(
    double dt, {
    required double speed,
    double anticipation = 0,
    double? flight,
  }) {
    if (!dt.isFinite ||
        dt <= 0 ||
        !speed.isFinite ||
        speed < 0 ||
        !anticipation.isFinite ||
        (flight != null && !flight.isFinite)) {
      throw ArgumentError('Invalid locomotion step');
    }
    _idleTime = (_idleTime + dt) % _idle.duration;
    final runTarget = _ease((speed - walkSpeed) / (runSpeed - walkSpeed));
    _running += (runTarget - _running) * (1 - math.exp(-dt * 20));
    final moveTarget = math.min(1.0, speed / walkSpeed);
    _moving += (moveTarget - _moving) * (1 - math.exp(-dt * 24));
    final stride =
        walk.strideMetres + (run.strideMetres - walk.strideMetres) * _running;
    // At low analog speeds the idle blend shortens the effective stride.
    // Keep an actual stepping cadence instead of sliding in slow motion.
    if (flight == null) {
      _phase = (_phase + dt * speed / (stride * math.max(.4, moveTarget))) % 1;
    }
    if (anticipation > 0) {
      _jumpTime = takeoffSeconds * anticipation.clamp(0.0, 1.0);
      _jumpWeight = _ease(anticipation);
    } else if (flight != null) {
      _jumpTime =
          takeoffSeconds +
          (touchdownSeconds - takeoffSeconds) * flight.clamp(0.0, 1.0);
      _jumpWeight = math.min(1.0, _jumpWeight + dt * 10);
    } else if (_inAir || _jumpWeight > 0) {
      // A sprint resumes faster than a standing jump. Preserve the impact
      // compression before giving control back to the gait.
      if (_inAir) _jumpTime = touchdownSeconds;
      _jumpTime = math.min(_jump.duration, _jumpTime + dt * (1 + .9 * _moving));
      final t =
          (_jumpTime - touchdownSeconds) / (_jump.duration - touchdownSeconds);
      _jumpWeight = math.min(_jumpWeight, 1 - _ease((t - .18) / .82));
    }
    _inAir = flight != null;
  }

  bool planted({required bool left}) {
    if (_inAir) return false;
    if (_jumpWeight > .5 || _moving < .15) return true;
    final stance =
        walk.stanceFraction +
        (run.stanceFraction - walk.stanceFraction) * _running;
    return (_phase + (left ? 0 : .5)) % 1 < stance;
  }

  /// Evaluate synchronously so post-animation IK and contacts see the same
  /// frame. The independent player cannot be advanced again by SceneView.
  void apply() {
    // Carry part of the launch stride through a moving jump. Both feet
    // converge for a stationary jump, a sprint retains its leading knee.
    final jump = _jumpWeight * (1 - .34 * _running);
    final base = 1 - jump;
    _idle.set(_idleTime, base * (1 - _moving));
    _walk.set(_phase * _walk.duration, base * _moving * (1 - _running));
    _run.set(_phase * _run.duration, base * _moving * _running);
    _jump.set(_jumpTime, jump);
    _player.update(0);
  }
}

final class _Track {
  _Track(this.clip, this.duration);
  final AnimationClip clip;
  final double duration;
  void set(double time, double weight) {
    clip.weight = weight;
    if (weight > 0) clip.seek(time);
  }
}
