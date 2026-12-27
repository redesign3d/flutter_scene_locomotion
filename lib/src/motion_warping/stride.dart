part of '../core/lifecycle.dart';

enum GaitDecision { play, stop, switchGait }

class StrideWarp {
  StrideWarp({
    required this.stride,
    required this.duration,
    this.rate = 1,
    this.minRate = .82,
    this.maxRate = 1.18,
    this.minReach = .65,
    this.maxReach = 1.35,
    this.response = 14,
  }) {
    if ([
          stride,
          duration,
          rate,
          minRate,
          maxRate,
          minReach,
          maxReach,
          response,
        ].any((v) => v <= 0 || !v.isFinite) ||
        minRate > maxRate ||
        minReach > maxReach) {
      throw ArgumentError('invalid stride settings');
    }
  }
  final double stride,
      duration,
      rate,
      minRate,
      maxRate,
      minReach,
      maxReach,
      response;
  double get nominal => stride * rate / duration;
  double cadence = 0, spatial = 1, yaw = 0;
  GaitDecision decision = GaitDecision.stop;
  void reset() {
    cadence = 0;
    spatial = 1;
    yaw = 0;
    decision = GaitDecision.stop;
  }

  void update(
    double dt,
    V3 actualLocal, {
    double authoredHeading = 0,
    bool strafe = false,
  }) {
    _stepTime(dt);
    final ratio = actualLocal.flat.length / nominal;
    final k = _damping(response, dt);
    if (ratio < .001) {
      reset();
      return;
    }
    decision = ratio < minReach * minRate || ratio > maxReach * maxRate
        ? GaitDecision.switchGait
        : GaitDecision.play;
    final limited = ratio.clamp(minReach * minRate, maxReach * maxRate);
    final desired = sqrt(limited).clamp(minRate, maxRate);
    spatial += (limited / desired - spatial) * k;
    spatial = spatial.clamp(
      max(minReach, limited / maxRate),
      min(maxReach, limited / minRate),
    );
    cadence = rate * limited / spatial;
    // Directional clips already contain strafe/backward movement. Only warp
    // residual intent, never rotate an intentional backpedal into a half turn.
    final residual = _angle(actualLocal.heading - authoredHeading);
    yaw +=
        _angle(
          residual.clamp(strafe ? -.45 : -1.35, strafe ? 0.45 : 1.35) - yaw,
        ) *
        k;
  }

  void orient(PoseBuffer pose, HumanoidSkeleton rig, {bool strafe = false}) {
    final pelvis = rig['hips'], spine = rig.roles['spine0'];
    final amount = yaw * (strafe ? 0.25 : .55);
    pose.orientWorld(
      pelvis,
      Rotation.heading(amount) * pose.frame(pelvis).rotation,
      const Placement(),
    );
    if (spine != null) {
      pose.orientWorld(
        spine,
        Rotation.heading(-amount * (strafe ? 1 : .6)) *
            pose.frame(spine).rotation,
        const Placement(),
      );
    }
  }

  V3 swing(V3 foot, V3 hip) {
    final d = foot - hip, axis = V3.forward.turn(yaw), turned = d.turn(yaw);
    return hip + turned + axis * ((spatial - 1) * turned.dot(axis));
  }

  void Function() checkpoint() {
    final c = cadence, s = spatial, y = yaw, d = decision;
    return () {
      cadence = c;
      spatial = s;
      yaw = y;
      decision = d;
    };
  }
}
