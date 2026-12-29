part of '../core/lifecycle.dart';

enum TravelPolicy { preserve, proportional }

/// Compile once per calibrated pair. The optional cache belongs to the caller.
final class SkeletonRetargeter {
  factory SkeletonRetargeter(
    HumanoidSkeleton source,
    HumanoidSkeleton target, {
    TravelPolicy travel = TravelPolicy.preserve,
    Map<String, double> weights = const {},
    Map<String, SkeletonRetargeter>? cache,
  }) {
    final key = jsonEncode([
      source.report(),
      target.report(),
      travel.name,
      weights,
    ]);
    if (cache?[key] != null) return cache![key]!;
    final result = SkeletonRetargeter._(
      source,
      target,
      travel,
      Map.unmodifiable(weights),
    );
    cache?[key] = result;
    return result;
  }
  SkeletonRetargeter._(this.source, this.target, this.travel, this.weights)
    : _a = source.reference(),
      _b = target.reference() {
    _change = target.basis.inverse * source.basis;
    final from = source.roles, to = target.roles;
    for (final role in to.keys) {
      if (from.containsKey(role)) {
        _pairs[to[role]!] = from[role]!;
      }
    }
    for (final s in _sides) {
      for (final arm in [true, false]) {
        final names =
            (arm
                    ? ['UpperArm', 'LowerArm', 'Hand']
                    : ['UpperLeg', 'LowerLeg', 'Foot'])
                .map((k) => '$s$k')
                .toList();
        if (!source.supports(names) || !target.supports(names)) continue;
        double length(PoseBuffer p, HumanoidSkeleton profile) {
          final a = profile
              .limb(s, arm: arm)
              .map((j) => p.frame(j).position)
              .toList();
          return (a[0] - a[1]).length + (a[1] - a[2]).length;
        }

        final ratio = length(_b, target) / length(_a, source);
        if (!ratio.isFinite || ratio <= 0) {
          throw ArgumentError('invalid limb length');
        }
        _ratios[names.last] = ratio;
      }
    }
    final legs = _ratios.entries
        .where((e) => e.key.endsWith('Foot'))
        .map((e) => e.value);
    size = legs.isEmpty ? 1 : legs.reduce((a, b) => a + b) / legs.length;
    if (_pairs.isEmpty) throw ArgumentError('no common roles');
    List<int> spine(HumanoidSkeleton p) =>
        (p.roles.keys.where((s) => s.startsWith('spine')).toList()..sort())
            .map((k) => p[k])
            .toList();
    _spineA = spine(source);
    _spineB = spine(target);
    if (weights.values.any((w) => !w.isFinite || w < 0) ||
        weights.keys.any((k) => !to.containsKey(k))) {
      throw ArgumentError('invalid remap weights');
    }
  }
  final HumanoidSkeleton source, target;
  final TravelPolicy travel;
  final Map<String, double> weights;
  final PoseBuffer _a, _b;
  final _pairs = <int, int>{}, _ratios = <String, double>{};
  late final List<int> _spineA, _spineB;
  late final Rotation _change;
  late final double size;
  Map<String, double> get chainScales => Map.unmodifiable(_ratios);
  double get travelScale => travel == TravelPolicy.proportional ? size : 1;
  V3 displacement(V3 src) => _change.rotate(src) * travelScale;
  BoneMask mask(BoneMask value) {
    if (value.fingerprint != source.rig.fingerprint) {
      throw ArgumentError('foreign mask');
    }
    return BoneMask._(
      target.rig.fingerprint,
      List.generate(
        target.rig.jointCount,
        (i) => _pairs.containsKey(i) ? value.weights[_pairs[i]!] : 0.0,
      ),
    );
  }

  /// Anchor positions and poles are in the target component frame. Unmapped
  /// joints retain their target-local calibration, including accessory offsets.
  Map<String, SolveResult> apply(
    PoseBuffer input,
    PoseBuffer output, {
    Map<String, V3> anchors = const {},
    Map<String, V3> poles = const {},
  }) {
    if (input.skeleton.fingerprint != source.rig.fingerprint ||
        output.skeleton.fingerprint != target.rig.fingerprint ||
        identical(input, output)) {
      throw ArgumentError('wrong rig or aliased poses');
    }
    output.copyFrom(_b);
    Rotation delta(int i) =>
        _change *
        input.frame(i).rotation *
        _a.frame(i).rotation.inverse *
        _change.inverse;
    final spine = _spineA.isNotEmpty && _spineB.isNotEmpty;
    final total = _spineB.fold(
      0.0,
      (a, j) => a + (weights[_role(target, j)] ?? 1),
    );
    var sum = 0.0;
    for (final j in target.rig.joints) {
      final i = j.index, k = _pairs[i];
      if (spine && _spineB.contains(i)) {
        if (total <= 0) throw ArgumentError('zero spine weight');
        sum += (weights[_role(target, i)] ?? 1) / total;
        final t = min(sum, 1.0) * _spineA.length;
        final n = t.floor();
        Rotation sample(int n) =>
            delta(n == 0 ? source['hips'] : _spineA[n - 1]);
        final d = sample(n).mix(sample(min(n + 1, _spineA.length)), t - n);
        output.orientWorld(i, d * _b.frame(i).rotation, const Placement());
      } else if (k != null) {
        output.orientWorld(
          i,
          delta(k) * _b.frame(i).rotation,
          const Placement(),
        );
        if (i == target.roles['hips']) {
          final diff = _change.rotate(
            input.frame(k).position - _a.frame(k).position,
          );
          output.moveWorld(
            i,
            _b.frame(i).position +
                diff.flat * travelScale +
                V3.up * (diff.y * size),
            const Placement(),
          );
        }
      }
    }
    for (final e in weights.entries.where((e) => e.key.contains('Twist'))) {
      final parent = e.key.split('Twist').first;
      final index = target[parent], twist = target[e.key];
      final axis = (_b.frame(twist).position - _b.frame(index).position).unit();
      final d = output.frame(index).rotation * _b.frame(index).rotation.inverse;
      final projection = axis * d.vector.dot(axis);
      if (projection.length < 1e-8) continue;
      final spin = Rotation(projection.x, projection.y, projection.z, d.w).unit;
      final saved = {
        for (final j in target.rig.joints[index].children)
          if (j != twist) j: output.frame(j).rotation,
        for (final j in target.rig.joints[twist].children)
          j: output.frame(j).rotation,
      };
      output.orientWorld(
        twist,
        spin.scaled(e.value - 1) * output.frame(twist).rotation,
        const Placement(),
      );
      for (final j in saved.entries) {
        output.orientWorld(j.key, j.value, const Placement());
      }
    }
    final results = <String, SolveResult>{};
    for (final e in anchors.entries) {
      final side = _sides.singleWhere((s) => e.key.startsWith(s)),
          arm = e.key.endsWith('Hand');
      final ids = target.limb(side, arm: arm);
      final pole =
          poles[e.key] ??
          output.frame(ids[1]).position +
              target.basis.inverse.rotate(V3.forward) * (arm ? -1 : 1);
      results[e.key] = solveLimb(output, ids, e.value, pole: pole);
    }
    return results;
  }

  String? _role(HumanoidSkeleton p, int i) =>
      p.roles.entries.where((e) => e.value == i).firstOrNull?.key;
  MotionClip bake(
    MotionClip clip, {
    int hz = 120,
    Map<String, V3> Function(double)? anchors,
    void Function(double, Map<String, SolveResult>)? diagnostics,
  }) {
    validateMotionClip(clip, skeleton: source.rig);
    if (hz < 1 || hz > 1000) throw ArgumentError.value(hz);
    final sampler = ClipSampler(clip),
        input = PoseBuffer(source.rig),
        out = PoseBuffer(target.rig);
    final grid = <double>[];
    for (var k = 0; ; k++) {
      final t = k / hz;
      if (t >= clip.duration) {
        grid.add(clip.duration);
        break;
      }
      grid.add(t);
    }
    final count = grid.length;
    final times = Float64List.fromList(grid);
    final tracks = <MotionTrack>[];
    for (final j in target.rig.joints) {
      for (final c in [
        if (j.index == target.roles['hips']) MotionChannel.translation,
        MotionChannel.rotation,
      ]) {
        tracks.add(
          MotionTrack(
            jointIndex: j.index,
            channel: c,
            interpolation: MotionInterpolation.linear,
            times: times,
            values: Float64List(count * (c == MotionChannel.rotation ? 4 : 3)),
          ),
        );
      }
    }
    for (int n = 0; n < count; n++) {
      sampler.sampleAt(input, times[n]);
      final errors = apply(
        input,
        out,
        anchors: anchors?.call(times[n]) ?? const {},
      );
      diagnostics?.call(times[n], errors);
      for (final t in tracks) {
        final k = t.componentCount, i = n * k;
        final values = k == 4 ? out.rotations : out.translations;
        t.values.setRange(i, i + k, values, t.jointIndex * k);
        if (k == 4 &&
            i > 0 &&
            List.generate(
                  4,
                  (j) => t.values[i + j] * t.values[i + j - 4],
                ).reduce((a, b) => a + b) <
                0) {
          for (int j = 0; j < 4; j++) {
            t.values[i + j] *= -1;
          }
        }
      }
    }
    int? remap(int i) =>
        _pairs.entries.where((e) => e.value == i).firstOrNull?.key;
    String? name(String? id) {
      if (id == null) return null;
      final j = remap(_joint(source.rig, id));
      return j == null ? null : target.rig.joints[j].id;
    }

    final r = clip.rootTrack;
    final baked = MotionClip(
      id: clip.id,
      skeletonFingerprint: target.rig.fingerprint,
      duration: clip.duration,
      tracks: tracks,
      curves: clip.curves,
      markers: [
        for (final m in clip.markers)
          MotionMarker(
            id: m.id,
            time: m.time,
            bone: name(m.bone),
            side: m.side,
            confidence: m.confidence,
            metadata: m.metadata,
          ),
      ],
      contactWindows: clip.contactWindows,
      metadata: {
        ...clip.metadata,
        'sourceRig': source.rig.fingerprint,
        'travelScale': travelScale,
        if (clip.metadata['strideMetres'] is num)
          'strideMetres': (clip.metadata['strideMetres'] as num) * travelScale,
      },
      rootTrack: r == null
          ? null
          : RootMotionTrack(
              jointIndex: remap(r.jointIndex) ?? target['hips'],
              times: r.times,
              translations: Float64List.fromList([
                for (int i = 0; i < r.times.length; i++)
                  ...displacement(V3.read(r.translations, i * 3)).xyz,
              ]),
              rotations: Float64List.fromList([
                for (int i = 0; i < r.times.length; i++)
                  ...(_change *
                          Rotation.read(r.rotations, i * 4) *
                          _change.inverse)
                      .xyzw,
              ]),
            ),
    );
    validateMotionClip(baked, skeleton: target.rig);
    return baked;
  }
}

/// Solves a semantic three-landmark chain even when deform helpers intervene.
SolveResult solveLimb(
  PoseBuffer p,
  List<int> joints,
  V3 goal, {
  required V3 pole,
  Placement parent = const Placement(),
  Rotation? orientation,
  double weight = 1,
}) {
  final chain = <int>[joints.last];
  while (chain.last != joints.first) {
    final i = p.skeleton.joints[chain.last].parent;
    if (i < 0) throw ArgumentError('detached limb');
    chain.add(i);
  }
  if (chain.length == 3) {
    return TwoBoneIK(joints.first, joints[1], joints.last).solve(
      p,
      goal,
      pole: pole,
      parent: parent,
      orientation: orientation,
      weight: weight,
    );
  }
  final end = p.frame(joints.last, parent);
  final r = ChainIK(
    chain.reversed.toList(),
    iterations: 64,
  ).solve(p, end.position.mix(goal, weight), parent: parent, pole: pole);
  if (orientation != null) {
    p.orientWorld(joints.last, end.rotation.mix(orientation, weight), parent);
  }
  return r;
}
