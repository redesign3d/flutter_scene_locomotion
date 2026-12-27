part of '../core/lifecycle.dart';

/// Presentation fidelity. Simulation, events, gameplay constraints and
/// animation time continue to advance at every tier.
enum QualityTier { full, reduced, offscreen }

/// Per-tier budgets. A zero stride holds purely visual tracks indefinitely.
/// New players and the first frame after discontinuities always sample fully.
class QualitySettings {
  const QualitySettings({
    this.evaluationStride = 1,
    this.interpolate = true,
    this.visualIK = true,
    this.secondaryMotion = true,
    this.diagnostics = true,
    this.present = true,
  });
  final int evaluationStride;
  final bool interpolate, visualIK, secondaryMotion, diagnostics, present;
}

/// Caller-defined screen or world thresholds. Distances are in metres,
/// projected sizes are in pixels. Supply one measure at a time to [observe].
/// Thresholds use independent hysteresis and a shared minimum dwell time.
///
/// Include every joint a gameplay constraint or simulation reads in
/// [requiredJoints]. The policy expands their ancestor closure. Root joints
/// and bones named by animation events are always included. Opaque extension
/// nodes or streamed assets conservatively keep all tracks live.
class CharacterQuality {
  CharacterQuality(
    this.rig, {
    Iterable<JointHandle> requiredJoints = const [],
    this.reduceAt = 12,
    this.hideAt = 50,
    this.distanceHysteresis = 1,
    this.reduceBelow = 160,
    this.hideBelow = 12,
    this.pixelHysteresis = 4,
    this.minimumDwell = .18,
    this.reduced = const QualitySettings(
      evaluationStride: 3,
      visualIK: false,
      secondaryMotion: false,
    ),
    this.offscreen = const QualitySettings(
      evaluationStride: 0,
      visualIK: false,
      secondaryMotion: false,
      present: false,
      diagnostics: false,
      interpolate: false,
    ),
    this.visualIKPass,
    this.secondaryPass,
  }) : _required = Uint8List(rig.jointCount),
       _display = PoseBuffer(rig),
       _history = PoseBuffer(rig),
       _from = PoseBuffer(rig) {
    for (final value in [
      reduceAt,
      hideAt,
      distanceHysteresis,
      reduceBelow,
      hideBelow,
      pixelHysteresis,
      minimumDwell,
    ]) {
      if (!value.isFinite || value < 0) {
        throw ArgumentError('Invalid quality threshold');
      }
    }
    if (reduceAt <= distanceHysteresis ||
        hideAt - reduceAt <= 2 * distanceHysteresis ||
        hideBelow <= pixelHysteresis ||
        reduceBelow - hideBelow <= 2 * pixelHysteresis ||
        reduced.evaluationStride < 1 ||
        offscreen.evaluationStride < 0) {
      throw ArgumentError('Overlapping quality thresholds or invalid stride');
    }
    for (final j in rig.joints) {
      if (j.parent < 0) _require(j.index);
    }
    for (final handle in requiredJoints) {
      if (handle._rig != rig.fingerprint) throw ArgumentError('Foreign joint');
      _require(handle.index);
    }
  }

  final SkeletonDefinition rig;
  final QualitySettings reduced, offscreen;
  final double reduceAt,
      hideAt,
      distanceHysteresis,
      reduceBelow,
      hideBelow,
      pixelHysteresis,
      minimumDwell;

  /// Optional presentation-only callbacks. Their output never feeds gameplay.
  final void Function(PoseBuffer)? visualIKPass, secondaryPass;
  final Uint8List _required;
  final PoseBuffer _display, _history, _from;
  Expando<_HeldSample> _held = Expando();
  AnimationInstance? _owner;
  QualityTier _tier = QualityTier.full;
  double _age = 0;
  bool _cut = true, _fullSample = true, _haveHistory = false, _current = false;
  int _phase = 0,
      _frame = 0,
      _commits = 0,
      _fullFrames = 0,
      _tracks = 0,
      _joints = 0,
      _switches = 0;
  String _reason = 'default';
  double? _measure;
  QualityTier get tier => _tier;
  QualitySettings get settings => switch (_tier) {
    QualityTier.full => const QualitySettings(),
    QualityTier.reduced => reduced,
    QualityTier.offscreen => offscreen,
  };
  bool get visualIK => settings.visualIK;
  bool get secondaryMotion => settings.secondaryMotion;
  bool isRequired(int joint) => _required[joint] != 0;
  int get commits => _commits;
  GraphData get statistics => {
    'tier': tier.name,
    'policy': _reason,
    'measure': _measure,
    'switches': _switches,
    'fullSample': _fullSample,
    'cut': _current,
    'frames': _frame,
    'fullFrames': _fullFrames,
    'commits': _commits,
    'tracks': _tracks,
    'joints': _joints,
    'stride': settings.evaluationStride,
    'required': [
      for (int i = 0; i < rig.jointCount; i++)
        if (isRequired(i)) i,
    ],
  };

  void _includeFeatures(FeatureSchema schema) {
    for (final j in schema.joints) {
      _require(j);
    }
    for (final e in schema.mirror.entries) {
      if (isRequired(e.key)) _require(e.value);
    }
  }

  void _require(int j) {
    for (; j >= 0 && _required[j] == 0; j = rig[j].parent) {
      _required[j] = 1;
    }
  }

  void _bind(AnimationInstance instance) {
    if (_owner != null && !identical(instance, _owner)) {
      throw StateError('Quality policy already attached');
    }
    rig.requireCompatible(instance.graph.skeleton);
    final p = instance.graph._plan;
    void include(dynamic events) {
      if (events == null) return;
      for (final e in events) {
        if (e['bone'] != null) _require(_joint(rig, e['bone']));
      }
    }

    if (p.library != null || p.order.any((n) => n.factory != null)) {
      _required.fillRange(0, rig.jointCount, 1);
    }
    for (final n in p.order) {
      if (n.type == 'clip') include(n.d['events']);
    }
    for (final a in p.actions.values) {
      for (final s in a.sections.values) {
        include(s.d['events']);
      }
    }
    for (final c in p.clips.values) {
      for (final m in c.markers) {
        if (m.bone != null) _require(_joint(rig, m.bone!));
      }
    }
    for (final search in instance._r.matchers.values) {
      _includeFeatures(search.database.schema);
    }
    _owner = instance;
    teleport();
  }

  /// Update just before simulation. Frustum loss is immediate. A camera cut
  /// bypasses dwell and hysteresis and invalidates visual interpolation.
  void observe({
    required double dt,
    double? distance,
    double? projectedSize,
    bool visible = true,
    bool cameraCut = false,
  }) {
    _positive(dt, 'quality.dt', zero: true);
    if ((distance == null) == (projectedSize == null)) {
      throw ArgumentError('Specify either distance or projectedSize');
    }
    _measure = _positive(
      distance ?? projectedSize,
      'quality.measure',
      zero: true,
    );
    final pixels = distance == null;
    _reason = visible ? (pixels ? 'pixels' : 'distance') : 'culled';
    _age += dt;
    final x = pixels ? -_measure! : _measure!;
    final a = pixels ? -reduceBelow : reduceAt,
        b = pixels ? -hideBelow : hideAt;
    final h = cameraCut || _cut
        ? 0.0
        : (pixels ? pixelHysteresis : distanceHysteresis);
    final next = !visible || x >= b + (tier == QualityTier.offscreen ? -h : h)
        ? QualityTier.offscreen
        : x >= a + (tier == QualityTier.full ? h : -h)
        ? QualityTier.reduced
        : QualityTier.full;
    final returning = tier == QualityTier.offscreen && next != tier;
    if (next != tier &&
        (_cut || cameraCut || !visible || returning || _age >= minimumDwell)) {
      _tier = next;
      _age = 0;
      _phase = 0;
      _switches++;
      if (returning) teleport();
    }
    if (cameraCut) teleport();
  }

  /// Clear presentation history after a discontinuity. Work totals persist.
  void teleport() {
    _cut = true;
    _haveHistory = false;
    _current = true;
    _held = Expando();
    _phase = 0;
  }

  void _begin() {
    _fullSample = _phase == 0 || _cut;
    _current = _cut;
  }

  void _sample(ClipSampler sampler, PoseBuffer out, double t) {
    if (tier == QualityTier.full || settings.evaluationStride == 1) {
      sampler.sampleAt(out, t);
      return;
    }
    final h = _held[sampler] ??= _HeldSample(rig);
    if (_fullSample || h.frame < _frame - 1) {
      sampler.sampleAt(h.pose, t);
    } else {
      sampler.sampleAt(h.pose, t, enabledJoints: _required);
    }
    h.frame = _frame;
    out.copyFrom(h.pose);
  }

  void _finish() {
    _tracks += _owner!.sampledTracks;
    _joints += _owner!.sampledJoints;
    _frame++;
    if (_fullSample) {
      _fullFrames++;
      if (_haveHistory) _from.copyFrom(_history);
    }
    _cut = false;
    final stride = settings.evaluationStride;
    _phase = stride == 0 ? 1 : (_phase + 1) % stride;
  }

  bool _commit(PoseBinding binding, double alpha) {
    if (!alpha.isFinite || alpha < 0 || alpha > 1) {
      _bad('alpha', 'out of range');
    }
    if (!settings.present) return false;
    final a = _owner!;
    final stride = settings.evaluationStride;
    if (_current || !settings.interpolate) alpha = 1;
    if (alpha != 1) {
      _mix(_display, [(a._previous, 1 - alpha), (a._pose, alpha)], full: true);
    } else {
      _display.copyFrom(a._pose);
    }
    if (_haveHistory &&
        !_current &&
        settings.interpolate &&
        stride > 1 &&
        _phase != 0) {
      final t = _phase / stride;
      _mix(_history, [(_from, 1 - t), (_display, t)], full: true);
      for (int j = 0; j < rig.jointCount; j++) {
        if (_required[j] != 0) continue;
        final xyz = 3 * j, q = 4 * j;
        _display.translations.setRange(
          xyz,
          xyz + 3,
          _history.translations,
          xyz,
        );
        _display.rotations.setRange(q, q + 4, _history.rotations, q);
        _display.scales.setRange(xyz, xyz + 3, _history.scales, xyz);
      }
    }
    _history.copyFrom(_display);
    if (!_haveHistory) _from.copyFrom(_display);
    _haveHistory = true;
    if (visualIK) visualIKPass?.call(_display);
    if (secondaryMotion) secondaryPass?.call(_display);
    binding.commitPose(_display);
    _commits++;
    return true;
  }
}

final class _HeldSample {
  _HeldSample(SkeletonDefinition rig) : pose = PoseBuffer(rig);
  final PoseBuffer pose;
  int frame = -2;
}
