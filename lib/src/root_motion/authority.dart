part of '../core/lifecycle.dart';

enum MotionOwner { host, extracted, controller }

/// The host always has the final say. Motion is local at the start of the step.
class RootAuthority {
  const RootAuthority({
    this.horizontal = MotionOwner.host,
    this.vertical = MotionOwner.host,
    this.yaw = MotionOwner.host,
  });
  final MotionOwner horizontal, vertical, yaw;

  /// Use the extracted components for a custom host sweep. The built-in
  /// controller consumes only channels explicitly owned by the controller.
  RootMotionDelta extracted(RootMotionDelta animation) => RootMotionDelta(
    x: horizontal == MotionOwner.extracted ? animation.x : 0,
    z: horizontal == MotionOwner.extracted ? animation.z : 0,
    y: vertical == MotionOwner.extracted ? animation.y : 0,
    yaw: yaw == MotionOwner.extracted ? animation.yaw : 0,
  );
  RootMotionDelta select(RootMotionDelta animation, RootMotionDelta input) =>
      RootMotionDelta(
        x: horizontal == MotionOwner.controller ? animation.x : input.x,
        z: horizontal == MotionOwner.controller ? animation.z : input.z,
        y: vertical == MotionOwner.controller ? animation.y : input.y,
        yaw: yaw == MotionOwner.controller ? animation.yaw : input.yaw,
      );
}

extension RootTrajectory on RootMotionDelta {
  V3 get translation => V3(x, y, z);
  RootMotionDelta followedBy(RootMotionDelta next) {
    final v = translation + next.translation.turn(yaw);
    return RootMotionDelta(x: v.x, y: v.y, z: v.z, yaw: yaw + next.yaw);
  }

  RootMotionDelta get inverse {
    final v = (-translation).turn(-yaw);
    return RootMotionDelta(x: v.x, y: v.y, z: v.z, yaw: -yaw);
  }

  RootMotionDelta repeat(int count) {
    var r = const RootMotionDelta(), base = count < 0 ? inverse : this;
    var n = count.abs();
    while (n > 0) {
      if (n.isOdd) r = r.followedBy(base);
      base = base.followedBy(base);
      n = n ~/ 2;
    }
    return r;
  }

  Placement place(Placement actor) =>
      actor * Placement(translation, Rotation.heading(yaw));
}

extension RootIntervals on MotionClip {
  RootMotionDelta movement(
    double from,
    double to, {
    double start = 0,
    double? length,
  }) {
    final len = length ?? duration - start;
    if (len <= 0 ||
        start < 0 ||
        start + len > duration + 1e-8 ||
        ![from, to, start, len].every((v) => v.isFinite)) {
      throw ArgumentError('invalid root interval');
    }
    return _rootDelta(this, start, len, from, to);
  }
}

extension ProposalCancellation on AnimationInstance {
  /// Invalidates a late host response and restores pre-proposal clocks.
  void reject(MotionProposal token) {
    if (!identical(token, _pending)) {
      throw StateError('stale or foreign proposal');
    }
    _r.load(token._saved!, rollback: true);
    _pending = null;
  }
}

RootMotionDelta _weightedRoot(
  RootMotionDelta delta,
  Float64List influence,
  int i,
) {
  return RootMotionDelta(
    x: delta.x * influence[i],
    z: delta.z * influence[i],
    y: delta.y * influence[i + 1],
    yaw: delta.yaw * influence[i + 2],
  );
}

const _rootAxes = ['horizontal', 'vertical', 'yaw'];
