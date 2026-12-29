part of '../core/lifecycle.dart';

enum WarpOutcome { reached, limited, obstructed, cancelled }

enum FacingPolicy { keep, match, facePoint }

class WarpWindow {
  WarpWindow(
    this.name,
    this.start,
    this.end, {
    this.section,
    this.priority = 0,
    this.x = true,
    this.y = false,
    this.z = true,
    this.facing = FacingPolicy.match,
    this.maxTranslation = 2,
    this.maxRotation = pi,
    this.effector,
    this.socket = const Placement(),
    this.snapshot = false,
    this.smooth = true,
  }) {
    if (name.isEmpty ||
        start < 0 ||
        end <= start ||
        maxTranslation < 0 ||
        maxRotation < 0) {
      throw ArgumentError('invalid warp window');
    }
  }
  final String name;
  final String? section, effector;
  final int priority;
  final double start, end, maxTranslation, maxRotation;
  final bool x, y, z, snapshot, smooth;
  final FacingPolicy facing;

  /// Desired effector transform relative to the predicted actor at the marker.
  final Placement socket;
  double fraction(double t) {
    final a = ((t - start) / (end - start)).clamp(0.0, 1.0);
    return smooth ? a * a * (3 - 2 * a) : a;
  }
}

typedef WarpResult = ({
  String name,
  WarpOutcome outcome,
  double metres,
  double radians,
});

/// Call propose with the current slice and remaining authored root *after*
/// that slice. Split at section and window boundaries. Resolve after collision.
class MotionWarp {
  MotionWarp(List<WarpWindow> windows) : windows = List.unmodifiable(windows) {
    if (windows.map((e) => e.name).toSet().length != windows.length) {
      throw ArgumentError('duplicate window id');
    }
  }
  final List<WarpWindow> windows;
  WarpWindow? _active;
  Placement? _target;
  bool _finish = false, _blocked = false, _clamped = false;
  double _used = 0, _turned = 0;
  String? get active => _active?.name;
  final results = <WarpResult>[];
  final _closed = <String>{};
  void _close(
    WarpOutcome result, [
    double distance = double.infinity,
    double angle = pi,
  ]) {
    if (_active == null) return;
    results.add((
      name: _active!.name,
      outcome: result,
      metres: distance,
      radians: angle,
    ));
    _closed.add(_active!.name);
    _active = null;
    _target = null;
    _used = 0;
    _turned = 0;
    _blocked = false;
    _finish = false;
    _clamped = false;
  }

  bool _valid(Placement p) =>
      p.position.x.isFinite &&
      p.position.y.isFinite &&
      p.position.z.isFinite &&
      p.rotation.x.isFinite &&
      p.rotation.y.isFinite &&
      p.rotation.z.isFinite &&
      p.rotation.w.isFinite &&
      (p.rotation.x * p.rotation.x +
                  p.rotation.y * p.rotation.y +
                  p.rotation.z * p.rotation.z +
                  p.rotation.w * p.rotation.w -
                  1)
              .abs() <=
          1e-4 &&
      p.scale.isFinite &&
      p.scale > 0;

  /// Keep the window and its correction budget when a proposed step stalls.
  void Function() checkpoint() {
    final active = _active, target = _target;
    final finish = _finish, blocked = _blocked, clamped = _clamped;
    final used = _used, turned = _turned;
    final closed = Set<String>.of(_closed);
    final outcomes = List<WarpResult>.of(results);
    return () {
      _active = active;
      _target = target;
      _finish = finish;
      _blocked = blocked;
      _clamped = clamped;
      _used = used;
      _turned = turned;
      _closed
        ..clear()
        ..addAll(closed);
      results
        ..clear()
        ..addAll(outcomes);
    };
  }

  void cancel() => _close(WarpOutcome.cancelled);
  void reset() {
    cancel();
    _closed.clear();
  }

  RootMotionDelta propose(
    Placement actor,
    RootMotionDelta authored,
    RootMotionDelta remaining,
    double from,
    double to,
    Map<String, Placement> targets, {
    String? section,
  }) {
    if (to <= from) throw ArgumentError('warp playback must advance');
    final matches =
        windows
            .where(
              (w) =>
                  w.section == section &&
                  w.start < to &&
                  w.end > from &&
                  !_closed.contains(w.name),
            )
            .toList()
          ..sort(
            (a, b) => a.priority == b.priority
                ? a.name.compareTo(b.name)
                : b.priority.compareTo(a.priority),
          );
    final win = matches.firstOrNull;
    if (_active != win) cancel();
    if (win == null) return authored;
    final candidate = win.snapshot && _target != null
        ? _target
        : targets[win.name];
    final target = candidate != null && _valid(candidate) ? candidate : null;
    if (target == null) {
      if (_active != null || to >= win.end) {
        _active = win;
        cancel();
      }
      return authored;
    }
    _active = win;
    _target = target;
    _finish = to >= win.end - 1e-8;
    final after = authored.place(actor), end = remaining.place(after);
    final a = win.fraction(from),
        share = ((win.fraction(to) - a) / max(1e-12, 1 - a)).clamp(0.0, 1.0);
    final desiredYaw = switch (win.facing) {
      FacingPolicy.match =>
        target.rotation.heading - win.socket.rotation.heading,
      FacingPolicy.keep => end.rotation.heading,
      FacingPolicy.facePoint => (target.position - end.position).heading,
    };
    final turn = _angle(desiredYaw - end.rotation.heading) * share;
    final bound = max(0.0, win.maxRotation - _turned),
        change = turn.clamp(-bound, bound);
    final rotated = Placement(
      after.position,
      Rotation.heading(after.rotation.heading + change),
      actor.scale,
    );
    final future = remaining.place(rotated) * win.socket;
    final offset = target.position - future.position;
    final required =
        V3(win.x ? offset.x : 0, win.y ? offset.y : 0, win.z ? offset.z : 0) *
        share;
    final correction = required.limit(max(0.0, win.maxTranslation - _used));
    _clamped =
        _clamped ||
        (correction - required).length > 1e-7 ||
        (change - turn).abs() > 1e-7;
    _used += correction.length;
    _turned += change.abs();
    final p = actor.local(after.position + correction);
    return RootMotionDelta(x: p.x, y: p.y, z: p.z, yaw: authored.yaw + change);
  }

  WarpResult? resolve(
    Placement accepted, {
    bool obstructed = false,
    PoseBuffer? pose,
    HumanoidSkeleton? rig,
  }) {
    final w = _active;
    if (w == null) return null;
    _blocked |= obstructed;
    final goal = _target!;
    var actual = accepted * w.socket;
    final key = w.effector;
    if (key != null) {
      if (pose == null || rig == null) {
        throw ArgumentError('missing effector pose');
      }
      final side = _sides.singleWhere(key.startsWith),
          leg = rig.limb(side, arm: key.endsWith('Hand'));
      final pole =
          pose.frame(leg[1], accepted).position +
          accepted.rotation.rotate(key.endsWith('Hand') ? -V3.up : V3.forward);
      if (!_blocked) {
        solveLimb(
          pose,
          leg,
          goal.position,
          pole: pole,
          parent: accepted,
          orientation: goal.rotation,
        );
      }
      actual = pose.frame(leg.last, accepted);
    }
    if (!_finish) return null;
    final d = goal.position - actual.position;
    final distance = key != null
        ? d.length
        : V3(w.x ? d.x : 0, w.y ? d.y : 0, w.z ? d.z : 0).length;
    final error = switch (w.facing) {
      FacingPolicy.keep => 0.0,
      FacingPolicy.match => (actual.rotation.inverse * goal.rotation).angle,
      FacingPolicy.facePoint => _angle(
        (goal.position - accepted.position).heading - accepted.rotation.heading,
      ).abs(),
    };
    final success = distance <= .02 && error <= pi / 90;
    _close(
      _blocked
          ? WarpOutcome.obstructed
          : success && !_clamped
          ? WarpOutcome.reached
          : WarpOutcome.limited,
      distance,
      error,
    );
    return results.last;
  }
}
