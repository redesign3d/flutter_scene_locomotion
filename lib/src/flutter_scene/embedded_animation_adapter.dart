/// Converts embedded glTF/GLB animation takes into reusable [MotionClip] data.
///
/// The adapter samples each engine [Animation] through the public Flutter
/// Scene animation API ([AnimationPlayer] + [AnimationClip]) on a private
/// scratch node tree, so it never touches the visible model's transforms,
/// never registers clips on the visible node and never reads engine resolver
/// internals. The visible model's [Node.parsedAnimations], legacy
/// [LocomotionMixer] playback and compatibility `AnimationClip` users stay
/// available: conversion only reads [Node.parsedAnimations] and the target
/// node names named by each channel.
///
/// Sampling starts from a uniform grid at [sampleRateHz] (default 120 Hz)
/// with the exact end time included, then adaptively refines any interval
/// where the engine midpoint differs from the linear/slerp blend of its
/// neighbours beyond the adapter budgets (2e-5 m translation and scale,
/// 3e-5 rad rotation, depth 12). Converted tracks are linear keys that match
/// the engine's evaluation at every emitted key and stay within the 0.1 mm /
/// 0.05 degree budgets between keys for the fixture takes (including
/// piecewise-linear corners and cubic splines). Step discontinuities are
/// refined to the depth limit around the jump.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';

import '../animation/motion_clip.dart';
import '../core/diagnostics.dart';
import '../skeleton/skeleton_definition.dart';

const String _adapterStage = 'embedded_adapter';

/// Default resampling rate for embedded animation conversion.
const int kEmbeddedAdapterSampleRateHz = 120;

/// Public conversion adapter from embedded GLB/glTF [Animation] takes to
/// [MotionClip]s usable by the runtime and [MotionLibrary] consumers.
final class EmbeddedAnimationAdapter {
  const EmbeddedAnimationAdapter._();

  /// Converts one embedded [animation] on [modelRoot] into a [MotionClip]
  /// targeting [skeleton] with id [id].
  ///
  /// Channels are matched to scene nodes by the engine's own name-based
  /// lookup ([Node.getChildByName]) and then to skeleton joints by full scene
  /// path. Only translation, rotation and scale channels of mapped joints are
  /// converted; channels on non-skeletal nodes, lights, materials, morph
  /// weights and animation pointers are ignored. Missing channels are omitted
  /// from [MotionClip.tracks] so the sampler keeps the skeleton reference for
  /// them.
  static MotionClip convertAnimation({
    required Node modelRoot,
    required SkeletonDefinition skeleton,
    required Animation animation,
    required String id,
    int sampleRateHz = kEmbeddedAdapterSampleRateHz,
  }) {
    if (!sampleRateHz.isFinite || sampleRateHz <= 0) {
      throw SceneLocomotionException(<Diagnostic>[
        Diagnostic(
          stage: _adapterStage,
          code: 'adapter.invalid_sample_rate',
          severity: DiagnosticSeverity.error,
          message:
              'Sample rate must be finite and positive, got $sampleRateHz.',
          resourceId: id,
          fieldPath: 'sampleRateHz',
          remediation: 'Pass a positive sample rate such as 120.',
        ),
      ], message: 'Invalid embedded adapter sample rate.');
    }
    final nodeToJoint = _mapNodesToJoints(modelRoot, skeleton);
    final scratchRoot = Node(name: _scratchRootName(animation));
    final scratchByName = <String, Node>{};
    final channelTargets = <_ChannelTarget>[];
    final seenTargets = <String>{};

    for (final channel in animation.channels) {
      final bindTarget = channel.bindTarget;
      final property = bindTarget.property.name;
      final MotionChannel? motionChannel;
      switch (property) {
        case 'translation':
          motionChannel = MotionChannel.translation;
        case 'rotation':
          motionChannel = MotionChannel.rotation;
        case 'scale':
          motionChannel = MotionChannel.scale;
        default:
          motionChannel = null;
      }
      if (motionChannel == null) continue;
      final nodeName = bindTarget.nodeName;
      final node = modelRoot.getChildByName(nodeName);
      if (node == null) continue;
      final jointIndex = nodeToJoint[node];
      if (jointIndex == null) continue;
      final key = '$jointIndex:${motionChannel.index}';
      if (!seenTargets.add(key)) continue;
      scratchByName.putIfAbsent(nodeName, () {
        final scratch = Node(name: nodeName);
        scratchRoot.add(scratch);
        return scratch;
      });
      channelTargets.add(
        _ChannelTarget(
          jointIndex: jointIndex,
          channel: motionChannel,
          scratchNode: scratchByName[nodeName]!,
        ),
      );
    }

    final duration = animation.endTime;
    if (channelTargets.isEmpty || !duration.isFinite || duration <= 0) {
      final empty = MotionClip(
        id: id,
        skeletonFingerprint: skeleton.fingerprint,
        duration: duration.isFinite && duration > 0 ? duration : 0,
        metadata: <String, Object?>{
          'source': 'embeddedAnimation',
          'animationName': animation.name,
          'sampleRateHz': sampleRateHz,
          'keyCount': 0,
          'convertedTracks': 0,
        },
      );
      validateMotionClip(empty, skeleton: skeleton);
      return empty;
    }

    channelTargets.sort((a, b) {
      final byJoint = a.jointIndex.compareTo(b.jointIndex);
      if (byJoint != 0) return byJoint;
      return a.channel.index.compareTo(b.channel.index);
    });

    final componentOffsets = <int>[];
    var totalComponents = 0;
    for (final target in channelTargets) {
      componentOffsets.add(totalComponents);
      totalComponents += target.channel == MotionChannel.rotation ? 4 : 3;
    }

    final player = AnimationPlayer();
    final clip = player.createAnimationClip(animation, scratchRoot);
    clip.weight = 1;
    Float64List evaluate(double time) {
      clip.seek(time);
      player.update(0);
      final values = Float64List(totalComponents);
      for (var t = 0; t < channelTargets.length; t++) {
        final target = channelTargets[t];
        final offset = componentOffsets[t];
        switch (target.channel) {
          case MotionChannel.translation:
            final p = target.scratchNode.position;
            values[offset] = p.x;
            values[offset + 1] = p.y;
            values[offset + 2] = p.z;
          case MotionChannel.rotation:
            final r = target.scratchNode.rotation;
            final norm = math.sqrt(
              r.x * r.x + r.y * r.y + r.z * r.z + r.w * r.w,
            );
            final sign = norm > 1e-12 ? 1.0 / norm : 1.0;
            values[offset] = r.x * sign;
            values[offset + 1] = r.y * sign;
            values[offset + 2] = r.z * sign;
            values[offset + 3] = r.w * sign;
          case MotionChannel.scale:
            final s = target.scratchNode.scale;
            values[offset] = s.x;
            values[offset + 1] = s.y;
            values[offset + 2] = s.z;
        }
      }
      return values;
    }

    // Uniform base grid at the requested rate. Keys are additionally refined
    // where a midpoint differs from the linear/slerp blend of its neighbours
    // (piecewise-linear key corners, cubic curvature, step edges), so the
    // resampled linear tracks stay inside the adapter budgets.
    final steps = math.max(1, (duration * sampleRateHz).ceil());
    final initialTimes = Float64List(steps + 1);
    for (var i = 0; i <= steps; i++) {
      initialTimes[i] = duration * i / steps;
    }
    initialTimes[steps] = duration;
    final initialPoints = <_SamplePoint>[
      for (final time in initialTimes) _SamplePoint(time, evaluate(time)),
    ];

    bool exceedsTolerance(Float64List a, Float64List mid, Float64List b) {
      for (var t = 0; t < channelTargets.length; t++) {
        final offset = componentOffsets[t];
        if (channelTargets[t].channel == MotionChannel.rotation) {
          final qa = <double>[
            a[offset],
            a[offset + 1],
            a[offset + 2],
            a[offset + 3],
          ];
          final qb = <double>[
            b[offset],
            b[offset + 1],
            b[offset + 2],
            b[offset + 3],
          ];
          final blended = _slerpMid(qa, qb);
          final qm = <double>[
            mid[offset],
            mid[offset + 1],
            mid[offset + 2],
            mid[offset + 3],
          ];
          if (_rotationAngle(qm, blended) > _adapterRotationTolerance) {
            return true;
          }
        } else {
          final tolerance = channelTargets[t].channel == MotionChannel.scale
              ? _adapterScaleTolerance
              : _adapterTranslationTolerance;
          for (var c = 0; c < 3; c++) {
            final blend = (a[offset + c] + b[offset + c]) * 0.5;
            if ((mid[offset + c] - blend).abs() > tolerance) return true;
          }
        }
      }
      return false;
    }

    List<_SamplePoint> refine(_SamplePoint a, _SamplePoint b, int depth) {
      final midTime = (a.time + b.time) * 0.5;
      if (midTime <= a.time || midTime >= b.time || depth >= _adapterMaxDepth) {
        return <_SamplePoint>[a, b];
      }
      final midValues = evaluate(midTime);
      if (!exceedsTolerance(a.values, midValues, b.values)) {
        return <_SamplePoint>[a, b];
      }
      final mid = _SamplePoint(midTime, midValues);
      final left = refine(a, mid, depth + 1);
      final right = refine(mid, b, depth + 1);
      return <_SamplePoint>[...left, ...right.skip(1)];
    }

    final samples = <_SamplePoint>[initialPoints.first];
    for (var i = 1; i < initialPoints.length; i++) {
      samples.addAll(refine(initialPoints[i - 1], initialPoints[i], 0).skip(1));
    }
    final keyCount = samples.length;
    final times = Float64List.fromList(<double>[
      for (final sample in samples) sample.time,
    ]);
    final valueArrays = <Float64List>[];
    for (var t = 0; t < channelTargets.length; t++) {
      final components = channelTargets[t].channel == MotionChannel.rotation
          ? 4
          : 3;
      final offset = componentOffsets[t];
      final values = Float64List(keyCount * components);
      final previous = Float64List(4);
      var havePrevious = false;
      for (var key = 0; key < keyCount; key++) {
        final source = samples[key].values;
        if (channelTargets[t].channel == MotionChannel.rotation) {
          var qx = source[offset];
          var qy = source[offset + 1];
          var qz = source[offset + 2];
          var qw = source[offset + 3];
          if (havePrevious) {
            final dot =
                qx * previous[0] +
                qy * previous[1] +
                qz * previous[2] +
                qw * previous[3];
            if (dot < 0) {
              qx = -qx;
              qy = -qy;
              qz = -qz;
              qw = -qw;
            }
          }
          previous[0] = qx;
          previous[1] = qy;
          previous[2] = qz;
          previous[3] = qw;
          havePrevious = true;
          values[key * 4] = qx;
          values[key * 4 + 1] = qy;
          values[key * 4 + 2] = qz;
          values[key * 4 + 3] = qw;
        } else {
          values[key * 3] = source[offset];
          values[key * 3 + 1] = source[offset + 1];
          values[key * 3 + 2] = source[offset + 2];
        }
      }
      valueArrays.add(values);
    }

    final tracks = <MotionTrack>[
      for (var t = 0; t < channelTargets.length; t++)
        MotionTrack(
          jointIndex: channelTargets[t].jointIndex,
          channel: channelTargets[t].channel,
          interpolation: MotionInterpolation.linear,
          times: times,
          values: valueArrays[t],
        ),
    ];
    final result = MotionClip(
      id: id,
      skeletonFingerprint: skeleton.fingerprint,
      duration: duration,
      tracks: List<MotionTrack>.unmodifiable(tracks),
      metadata: <String, Object?>{
        'source': 'embeddedAnimation',
        'animationName': animation.name,
        'sampleRateHz': sampleRateHz,
        'keyCount': keyCount,
        'convertedTracks': tracks.length,
        'refinedKeys': keyCount - initialPoints.length,
      },
    );
    validateMotionClip(result, skeleton: skeleton);
    return result;
  }

  /// Converts every embedded animation on [modelRoot] in declaration order.
  ///
  /// Clip ids use each animation's name; unnamed or duplicate names are
  /// disambiguated deterministically (`animation_<index>` / `name_<index>`)
  /// so clip ids stay unique without changing [Node.parsedAnimations].
  static List<MotionClip> convertAll({
    required Node modelRoot,
    required SkeletonDefinition skeleton,
    int sampleRateHz = kEmbeddedAdapterSampleRateHz,
  }) {
    final animations = modelRoot.parsedAnimations;
    final usedIds = <String>{};
    final clips = <MotionClip>[];
    for (var index = 0; index < animations.length; index++) {
      final animation = animations[index];
      final base = animation.name.isEmpty ? 'animation_$index' : animation.name;
      var id = base;
      if (!usedIds.add(id)) {
        var suffix = index;
        do {
          id = '${base}_$suffix';
          suffix += 1;
        } while (!usedIds.add(id));
      }
      clips.add(
        convertAnimation(
          modelRoot: modelRoot,
          skeleton: skeleton,
          animation: animation,
          id: id,
          sampleRateHz: sampleRateHz,
        ),
      );
    }
    return List<MotionClip>.unmodifiable(clips);
  }

  static String _scratchRootName(Animation animation) {
    var name = '__embedded_adapter_scratch__';
    final targetNames = <String>{
      for (final c in animation.channels) c.bindTarget.nodeName,
    };
    while (targetNames.contains(name)) {
      name = '_$name';
    }
    return name;
  }

  /// Maps scene nodes to runtime joint indices using the same path
  /// conventions as [FlutterSceneBinding]: paths relative to [modelRoot] and
  /// paths prefixed with [modelRoot]'s name.
  static Map<Node, int> _mapNodesToJoints(
    Node modelRoot,
    SkeletonDefinition skeleton,
  ) {
    final candidates = <String, List<Node>>{};
    void visit(Node node, List<String> segments) {
      final relative = segments.join('/');
      final names = <String>[
        relative,
        if (modelRoot.name.isNotEmpty) '${modelRoot.name}/$relative',
      ];
      for (final path in names) {
        final bucket = candidates.putIfAbsent(path, () => <Node>[]);
        if (!bucket.contains(node)) bucket.add(node);
      }
      for (final child in node.children) {
        visit(child, <String>[...segments, child.name]);
      }
    }

    for (final child in modelRoot.children) {
      visit(child, <String>[child.name]);
    }
    final mapping = skeleton.mapScenePaths(candidates.keys);
    final nodeToJoint = <Node, int>{};
    for (final entry in mapping.jointPaths.entries) {
      final matches = candidates[entry.value];
      if (matches == null || matches.length != 1) continue;
      nodeToJoint.putIfAbsent(matches.single, () => entry.key);
    }
    return nodeToJoint;
  }
}

const double _adapterTranslationTolerance = 2e-5;
const double _adapterRotationTolerance = 3e-5;
const double _adapterScaleTolerance = 2e-5;
const int _adapterMaxDepth = 12;

List<double> _slerpMid(List<double> a, List<double> b) {
  var dot = a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];
  var bx = b[0], by = b[1], bz = b[2], bw = b[3];
  if (dot < 0) {
    dot = -dot;
    bx = -bx;
    by = -by;
    bz = -bz;
    bw = -bw;
  }
  if (dot > 0.9995) {
    final x = a[0] + (bx - a[0]) * 0.5;
    final y = a[1] + (by - a[1]) * 0.5;
    final z = a[2] + (bz - a[2]) * 0.5;
    final w = a[3] + (bw - a[3]) * 0.5;
    final norm = math.sqrt(x * x + y * y + z * z + w * w);
    return norm > 1e-12
        ? <double>[x / norm, y / norm, z / norm, w / norm]
        : <double>[0, 0, 0, 1];
  }
  final theta = math.acos(dot.clamp(-1.0, 1.0));
  final sinTheta = math.sin(theta);
  final wa = math.sin((1 - 0.5) * theta) / sinTheta;
  final wb = math.sin(0.5 * theta) / sinTheta;
  return <double>[
    a[0] * wa + bx * wb,
    a[1] * wa + by * wb,
    a[2] * wa + bz * wb,
    a[3] * wa + bw * wb,
  ];
}

double _rotationAngle(List<double> a, List<double> b) {
  final dot = (a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3]).abs();
  final la = math.sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2] + a[3] * a[3]);
  final lb = math.sqrt(b[0] * b[0] + b[1] * b[1] + b[2] * b[2] + b[3] * b[3]);
  final cosine = la == 0 || lb == 0 ? 0.0 : (dot / (la * lb)).clamp(0.0, 1.0);
  return 2 * math.acos(cosine);
}

final class _SamplePoint {
  const _SamplePoint(this.time, this.values);
  final double time;
  final Float64List values;
}

final class _ChannelTarget {
  const _ChannelTarget({
    required this.jointIndex,
    required this.channel,
    required this.scratchNode,
  });

  final int jointIndex;
  final MotionChannel channel;
  final Node scratchNode;
}
