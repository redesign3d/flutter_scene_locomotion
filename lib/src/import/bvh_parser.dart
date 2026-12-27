/// Pure-Dart BVH (Biovision Hierarchy) motion importer.
///
/// BVH files carry a joint hierarchy, joint offsets and Euler rotation channels
/// but no declared world axes or length unit. [BvhImportOptions.basis] is
/// therefore mandatory and its absence produces the structured
/// `bvh.missing_basis` diagnostic. BVH never supplies a skinned character, so
/// [SourceAsset.characterGlbBytes] is always `null`.
///
/// Euler channels are composed in their authored per-joint order into one
/// canonical quaternion rotation track per joint and converted into the same
/// [SourceAsset] representation as the glTF/FBX paths. With
/// `removeReferencePose: true` the first motion frame is treated as an explicit
/// calibration/T-pose reference: it becomes the skeleton rest pose and is
/// removed from the emitted tracks (remaining frames are rebased to `t = 0`).
library;

import 'dart:math' as math;

import '../animation/motion_clip.dart';
import '../core/diagnostics.dart';
import 'source_model.dart';

/// Options controlling BVH import.
final class BvhImportOptions {
  const BvhImportOptions({
    required this.sourceId,
    this.basis,
    this.removeReferencePose = false,
    this.radianChannels = false,
    this.metadata = const <String, Object?>{},
    this.takeNames = const <String>[],
  });

  final String sourceId;

  /// Declared source coordinate basis and unit scale. Required: BVH does not
  /// record axes or units.
  final SourceBasis? basis;

  /// When true, fold frame 0 into the rest pose and emit remaining frames.
  final bool removeReferencePose;

  /// Standard BVH uses degrees. Only opt in for nonstandard radian exports.
  final bool radianChannels;

  /// Optional source metadata echoed into asset and take metadata. A string
  /// `takeName` overrides the default [sourceId] take name.
  final Map<String, Object?> metadata;

  /// Optional take selection. The single BVH take is named from `takeName`
  /// metadata or [sourceId]; any other requested name fails with
  /// `bvh.nonexistent_take`.
  final List<String> takeNames;
}

/// Parses a BVH animation into the canonical source model.
final class BvhImporter {
  const BvhImporter._();

  static SourceAsset parse(
    String text, {
    BvhImportOptions options = const BvhImportOptions(sourceId: 'bvh'),
  }) {
    return _BvhParser(options).parse(text);
  }
}

final class _BvhChannel {
  const _BvhChannel({
    required this.raw,
    required this.isPosition,
    required this.axis,
  });
  final String raw;
  final bool isPosition;
  final int axis;
}

final class _BvhNode {
  _BvhNode({
    required this.parent,
    required this.name,
    required this.isEndSite,
    required this.offset,
  });

  final _BvhNode? parent;
  final String name;
  final bool isEndSite;
  List<double> offset;
  List<_BvhChannel> channels = <_BvhChannel>[];
  final List<_BvhNode> children = <_BvhNode>[];

  // Filled after parsing frames.
  late String id;
  late String path;
  String? parentId;
  List<double> restTranslation = const <double>[0, 0, 0];
  List<double> restRotation = const <double>[0, 0, 0, 1];
  List<double>? translationData;
  List<double>? rotationData;
  List<String> positionOrder = <String>[];
  List<String> rotationOrder = <String>[];
}

final class _BvhParser {
  _BvhParser(this.options);

  final BvhImportOptions options;
  final List<_BvhNode> _allNodes = <_BvhNode>[];

  Never fail(
    String code,
    String message, {
    String? nodeId,
    String? fieldPath,
    String? remediation,
  }) {
    throw SceneLocomotionException(<Diagnostic>[
      Diagnostic(
        stage: 'import',
        code: code,
        severity: DiagnosticSeverity.error,
        message: message,
        resourceId: options.sourceId,
        nodeId: nodeId,
        fieldPath: fieldPath,
        remediation: remediation,
      ),
    ], message: message);
  }

  SourceAsset parse(String text) {
    final basis = options.basis;
    if (basis == null) {
      fail(
        'bvh.missing_basis',
        'BVH files do not declare coordinate axes or length units; supply '
            'BvhImportOptions.basis.',
        fieldPath: 'basis',
        remediation:
            'Declare right/up/forward axes, handedness and unitScaleMetres on '
            'BvhImportOptions.',
      );
    }
    basis.validate();
    final normalized = text
        .replaceFirst('\uFEFF', '')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    final lines = normalized.split('\n');
    var motionLine = -1;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].trim().toUpperCase() == 'MOTION') {
        motionLine = i;
        break;
      }
    }
    if (motionLine == -1) {
      fail(
        'bvh.missing_motion',
        'BVH file has no MOTION section.',
        fieldPath: 'MOTION',
      );
    }
    final hierarchyTokens = lines
        .sublist(0, motionLine)
        .join(' ')
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList(growable: false);
    _parseHierarchy(hierarchyTokens);
    if (_allNodes.isEmpty) {
      fail(
        'bvh.malformed_hierarchy',
        'BVH hierarchy contains no ROOT node.',
        fieldPath: 'HIERARCHY',
      );
    }
    final motion = _parseMotion(lines.sublist(motionLine + 1), totalChannels);
    _assignIdsAndPaths();
    _buildMotionData(motion, removeReferencePose: options.removeReferencePose);
    final takeId = takeName;
    if (options.takeNames.isNotEmpty &&
        !options.takeNames.contains(takeId) &&
        !options.takeNames.contains(options.sourceId)) {
      fail(
        'bvh.nonexistent_take',
        'Requested take "${options.takeNames.join(', ')}" does not exist. '
            'Available takes: $takeId.',
        fieldPath: 'takeNames',
      );
    }
    return _buildAsset(basis, motion, takeId);
  }

  String get takeName {
    final override = options.metadata['takeName'];
    if (override is String && override.isNotEmpty) return override;
    return options.sourceId;
  }

  int get totalChannels {
    var total = 0;
    for (final node in _allNodes) {
      total += node.channels.length;
    }
    return total;
  }

  void _parseHierarchy(List<String> tokens) {
    var cursor = 0;
    String nextToken(String context) {
      if (cursor >= tokens.length) {
        fail(
          'bvh.malformed_hierarchy',
          'Unexpected end of hierarchy while reading $context.',
          fieldPath: 'HIERARCHY',
        );
      }
      return tokens[cursor++];
    }

    void expectToken(String expected, String context) {
      final token = nextToken(context);
      if (token != expected) {
        fail(
          'bvh.malformed_hierarchy',
          'Expected "$expected" in $context, found "$token".',
          fieldPath: 'HIERARCHY',
        );
      }
    }

    List<double> readOffset(String context) {
      final values = <double>[];
      for (var i = 0; i < 3; i++) {
        final raw = nextToken(context);
        final value = double.tryParse(raw);
        if (value == null || !value.isFinite) {
          fail(
            'bvh.malformed_hierarchy',
            'OFFSET in $context has non-finite component "$raw".',
            fieldPath: 'HIERARCHY',
          );
        }
        values.add(value);
      }
      return List<double>.unmodifiable(values);
    }

    _BvhNode parseJoint(_BvhNode? parent, String name) {
      expectToken('{', 'joint "$name"');
      final node = _BvhNode(
        parent: parent,
        name: name,
        isEndSite: false,
        offset: const <double>[0, 0, 0],
      );
      _allNodes.add(node);
      var hasOffset = false;
      var hasChannels = false;
      final channels = <_BvhChannel>[];
      final children = <_BvhNode>[];
      while (true) {
        final token = nextToken('joint "$name"');
        if (token == '}') break;
        if (token == 'OFFSET') {
          if (hasOffset) {
            fail(
              'bvh.malformed_hierarchy',
              'Joint "$name" declares OFFSET more than once.',
              nodeId: name,
              fieldPath: 'HIERARCHY',
            );
          }
          hasOffset = true;
          node.offset = readOffset('joint "$name"');
        } else if (token == 'CHANNELS') {
          if (hasChannels) {
            fail(
              'bvh.malformed_hierarchy',
              'Joint "$name" declares CHANNELS more than once.',
              nodeId: name,
              fieldPath: 'HIERARCHY',
            );
          }
          hasChannels = true;
          final countToken = nextToken('CHANNELS of "$name"');
          final count = int.tryParse(countToken);
          if (count == null || count < 0) {
            fail(
              'bvh.malformed_hierarchy',
              'Invalid channel count "$countToken" on joint "$name".',
              nodeId: name,
              fieldPath: 'HIERARCHY',
            );
          }
          final seenAxes = <String>{};
          for (var c = 0; c < count; c++) {
            final raw = nextToken('CHANNELS of "$name"');
            final channel = _parseChannel(raw, name);
            final axisKey = '${channel.isPosition ? 'p' : 'r'}${channel.axis}';
            if (!seenAxes.add(axisKey)) {
              fail(
                'bvh.malformed_hierarchy',
                'Joint "$name" repeats channel "$raw".',
                nodeId: name,
                fieldPath: 'HIERARCHY',
              );
            }
            channels.add(channel);
          }
        } else if (token == 'JOINT') {
          final childName = nextToken('JOINT of "$name"');
          final child = parseJoint(node, childName);
          children.add(child);
        } else if (token == 'End') {
          expectToken('Site', 'End Site of "$name"');
          expectToken('{', 'End Site of "$name"');
          var endOffset = const <double>[0, 0, 0];
          var endHasOffset = false;
          while (true) {
            final endToken = nextToken('End Site of "$name"');
            if (endToken == '}') break;
            if (endToken != 'OFFSET') {
              fail(
                'bvh.malformed_hierarchy',
                'End Site may only contain OFFSET, found "$endToken".',
                nodeId: name,
                fieldPath: 'HIERARCHY',
              );
            }
            if (endHasOffset) {
              fail(
                'bvh.malformed_hierarchy',
                'End Site of "$name" declares OFFSET more than once.',
                nodeId: name,
                fieldPath: 'HIERARCHY',
              );
            }
            endHasOffset = true;
            endOffset = readOffset('End Site of "$name"');
          }
          final endNode = _BvhNode(
            parent: node,
            name: 'End Site',
            isEndSite: true,
            offset: endOffset,
          );
          _allNodes.add(endNode);
          children.add(endNode);
        } else {
          fail(
            'bvh.malformed_hierarchy',
            'Unexpected token "$token" in joint "$name".',
            nodeId: name,
            fieldPath: 'HIERARCHY',
          );
        }
      }
      if (!hasOffset) {
        fail(
          'bvh.malformed_hierarchy',
          'Joint "$name" is missing OFFSET.',
          nodeId: name,
          fieldPath: 'HIERARCHY',
        );
      }
      node.channels = List<_BvhChannel>.unmodifiable(channels);
      node.children.addAll(children);
      node.positionOrder = List<String>.unmodifiable(<String>[
        for (final channel in channels)
          if (channel.isPosition) channel.raw,
      ]);
      node.rotationOrder = List<String>.unmodifiable(<String>[
        for (final channel in channels)
          if (!channel.isPosition) channel.raw,
      ]);
      return node;
    }

    if (cursor < tokens.length && tokens[cursor].toUpperCase() == 'HIERARCHY') {
      cursor++;
    }
    while (cursor < tokens.length) {
      final token = nextToken('HIERARCHY');
      if (token.toUpperCase() != 'ROOT') {
        fail(
          'bvh.malformed_hierarchy',
          'Expected ROOT at top of hierarchy, found "$token".',
          fieldPath: 'HIERARCHY',
        );
      }
      final name = nextToken('ROOT name');
      if (name == '{' || name == '}') {
        fail(
          'bvh.malformed_hierarchy',
          'ROOT is missing a joint name.',
          fieldPath: 'HIERARCHY',
        );
      }
      parseJoint(null, name);
    }
  }

  _BvhChannel _parseChannel(String raw, String jointName) {
    final lower = raw.toLowerCase();
    final isPosition = lower.endsWith('position');
    final isRotation = lower.endsWith('rotation');
    if (!isPosition && !isRotation) {
      fail(
        'bvh.unsupported_channel',
        'Unsupported BVH channel "$raw" on joint "$jointName".',
        nodeId: jointName,
        fieldPath: 'HIERARCHY',
        remediation:
            'Only X/Y/Zposition and X/Y/Zrotation channels can be converted.',
      );
    }
    final axisToken = lower[0];
    final axis = switch (axisToken) {
      'x' => 0,
      'y' => 1,
      'z' => 2,
      _ => -1,
    };
    if (axis < 0 || lower.length != 9) {
      fail(
        'bvh.unsupported_channel',
        'Unsupported BVH channel "$raw" on joint "$jointName".',
        nodeId: jointName,
        fieldPath: 'HIERARCHY',
        remediation:
            'Only X/Y/Zposition and X/Y/Zrotation channels can be converted.',
      );
    }
    return _BvhChannel(raw: raw, isPosition: isPosition, axis: axis);
  }

  ({int declaredFrames, double frameTime, int frames, List<double> values})
  _parseMotion(List<String> rawLines, int channelCount) {
    final lines = rawLines
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
    if (lines.length < 2) {
      fail(
        'bvh.malformed_motion',
        'MOTION section must contain Frames and Frame Time lines.',
        fieldPath: 'MOTION',
      );
    }
    final framesMatch = RegExp(
      r'^Frames:\s*(\d+)\s*$',
      caseSensitive: false,
    ).firstMatch(lines[0]);
    if (framesMatch == null) {
      fail(
        'bvh.malformed_motion',
        'Expected "Frames: <count>", found "${lines[0]}".',
        fieldPath: 'MOTION.Frames',
      );
    }
    final declaredFrames = int.parse(framesMatch.group(1)!);
    final timeMatch = RegExp(
      r'^Frame\s+Time:\s*(\S+)\s*$',
      caseSensitive: false,
    ).firstMatch(lines[1]);
    if (timeMatch == null) {
      fail(
        'bvh.malformed_motion',
        'Expected "Frame Time: <seconds>", found "${lines[1]}".',
        fieldPath: 'MOTION.FrameTime',
      );
    }
    final frameTime = double.tryParse(timeMatch.group(1)!);
    if (frameTime == null || !frameTime.isFinite || frameTime <= 0) {
      fail(
        'bvh.invalid_frame_time',
        'Frame Time must be a positive finite number, found '
            '"${timeMatch.group(1)}".',
        fieldPath: 'MOTION.FrameTime',
      );
    }
    final frameLines = lines.sublist(2);
    if (frameLines.length != declaredFrames) {
      fail(
        'bvh.invalid_frame_count',
        'Frames declares $declaredFrames but ${frameLines.length} frame lines '
            'were found.',
        fieldPath: 'MOTION.Frames',
      );
    }
    if (declaredFrames > 0 && channelCount == 0) {
      fail(
        'bvh.malformed_motion',
        'Motion has $declaredFrames frames but the hierarchy declares no '
            'channels.',
        fieldPath: 'MOTION',
      );
    }
    final values = <double>[];
    for (var frame = 0; frame < frameLines.length; frame++) {
      final tokens = frameLines[frame]
          .split(RegExp(r'\s+'))
          .where((token) => token.isNotEmpty)
          .toList(growable: false);
      if (tokens.length < channelCount) {
        fail(
          'bvh.short_frame',
          'Frame $frame has ${tokens.length} values, expected $channelCount.',
          fieldPath: 'MOTION.frames[$frame]',
        );
      }
      if (tokens.length > channelCount) {
        fail(
          'bvh.malformed_motion',
          'Frame $frame has ${tokens.length} values, expected $channelCount.',
          fieldPath: 'MOTION.frames[$frame]',
        );
      }
      for (var i = 0; i < tokens.length; i++) {
        final value = double.tryParse(tokens[i]);
        if (value == null || !value.isFinite) {
          fail(
            'bvh.non_finite_value',
            'Frame $frame value $i is not finite ("${tokens[i]}").',
            fieldPath: 'MOTION.frames[$frame]',
          );
        }
        values.add(value);
      }
    }
    return (
      declaredFrames: declaredFrames,
      frameTime: frameTime,
      frames: frameLines.length,
      values: values,
    );
  }

  void _assignIdsAndPaths() {
    final usedPaths = <String>{};
    void assign(_BvhNode node, _BvhNode? parent, String? parentPath) {
      final id = 'bvh_${_indexOfNode(node)}';
      node.id = id;
      node.parentId = parent?.id;
      var path = parentPath == null ? node.name : '$parentPath/${node.name}';
      if (usedPaths.contains(path)) {
        final suffix = _indexOfNode(node);
        path = '$path@$suffix';
        while (usedPaths.contains(path)) {
          path = '$path@$suffix';
        }
      }
      usedPaths.add(path);
      node.path = path;
      for (final child in node.children) {
        assign(child, node, path);
      }
    }

    for (final node in _allNodes) {
      if (node.isEndSite) continue;
      if (node.parent == null) {
        assign(node, null, null);
      }
    }
  }

  int _indexOfNode(_BvhNode target) {
    for (var i = 0; i < _allNodes.length; i++) {
      if (identical(_allNodes[i], target)) return i;
    }
    return -1;
  }

  void _buildMotionData(
    ({int declaredFrames, double frameTime, int frames, List<double> values})
    motion, {
    required bool removeReferencePose,
  }) {
    final channelsByNode = <_BvhNode, List<List<double>>>{};
    for (final node in _allNodes) {
      if (node.channels.isEmpty) continue;
      channelsByNode[node] = <List<double>>[
        for (var c = 0; c < node.channels.length; c++)
          List<double>.filled(motion.frames, 0),
      ];
    }
    var slot = 0;
    for (var frame = 0; frame < motion.frames; frame++) {
      for (final node in _allNodes) {
        final channels = node.channels;
        if (channels.isEmpty) continue;
        final data = channelsByNode[node]!;
        for (var c = 0; c < channels.length; c++) {
          data[c][frame] = motion.values[slot++];
        }
      }
    }
    final firstEmitted = removeReferencePose ? 1 : 0;
    final emittedFrames = motion.frames <= firstEmitted
        ? 0
        : motion.frames - firstEmitted;
    for (final node in _allNodes) {
      final channels = node.channels;
      if (channels.isEmpty) {
        node.restTranslation = List<double>.unmodifiable(node.offset);
        node.restRotation = const <double>[0, 0, 0, 1];
        continue;
      }
      final hasPosition = channels.any((channel) => channel.isPosition);
      final hasRotation = channels.any((channel) => !channel.isPosition);
      final translations = <List<double>>[];
      final rotations = <List<double>>[];
      for (var frame = 0; frame < motion.frames; frame++) {
        final trs = _frameTrs(node, [
          for (final values in channelsByNode[node]!) values[frame],
        ]);
        translations.add(trs.translation);
        rotations.add(trs.rotation);
      }
      if (removeReferencePose && motion.frames > 0) {
        node.restTranslation = List<double>.unmodifiable(translations[0]);
        node.restRotation = List<double>.unmodifiable(rotations[0]);
      } else {
        node.restTranslation = List<double>.unmodifiable(node.offset);
        node.restRotation = const <double>[0, 0, 0, 1];
      }
      if (emittedFrames == 0) continue;
      if (hasPosition) {
        node.translationData = List<double>.unmodifiable(<double>[
          for (var frame = firstEmitted; frame < motion.frames; frame++)
            ...translations[frame],
        ]);
      }
      if (hasRotation) {
        node.rotationData = List<double>.unmodifiable(<double>[
          for (var frame = firstEmitted; frame < motion.frames; frame++)
            ...rotations[frame],
        ]);
      }
    }
  }

  ({List<double> translation, List<double> rotation}) _frameTrs(
    _BvhNode node,
    List<double>? channelValues,
  ) {
    final translation = <double>[...node.offset];
    var q = const <double>[0, 0, 0, 1];
    if (channelValues != null) {
      for (var c = 0; c < node.channels.length; c++) {
        final channel = node.channels[c];
        final value = channelValues[c];
        if (channel.isPosition) {
          translation[channel.axis] = value;
        } else {
          final axisVector = switch (channel.axis) {
            0 => const <double>[1, 0, 0],
            1 => const <double>[0, 1, 0],
            _ => const <double>[0, 0, 1],
          };
          q = _quatMultiply(
            q,
            _quatFromAxisAngle(
              axisVector,
              options.radianChannels ? value : value * math.pi / 180,
            ),
          );
        }
      }
    }
    return (
      translation: List<double>.unmodifiable(translation),
      rotation: List<double>.unmodifiable(q),
    );
  }

  SourceAsset _buildAsset(
    SourceBasis basis,
    ({int declaredFrames, double frameTime, int frames, List<double> values})
    motion,
    String takeId,
  ) {
    final joints = <SourceJoint>[];
    for (final node in _allNodes) {
      final metadata = <String, Object?>{
        'bvhJointName': node.name,
        'endSite': node.isEndSite,
        'offset': node.offset,
        if (!node.isEndSite)
          'channels': <String>[
            for (final channel in node.channels) channel.raw,
          ],
        if (!node.isEndSite && node.positionOrder.isNotEmpty)
          'positionOrder': node.positionOrder,
        if (!node.isEndSite && node.rotationOrder.isNotEmpty)
          'rotationOrder': node.rotationOrder,
      };
      joints.add(
        SourceJoint(
          id: node.id,
          name: node.name,
          path: node.path,
          parentId: node.parentId,
          restTranslation: node.restTranslation,
          restRotation: node.restRotation,
          restScale: const <double>[1, 1, 1],
          isSkinJoint: !node.isEndSite,
          tags: node.isEndSite
              ? const <String>['bvh', 'bvh.end_site']
              : const <String>['bvh'],
          metadata: Map<String, Object?>.unmodifiable(metadata),
        ),
      );
    }
    final skeleton = SourceSkeleton(
      name: options.sourceId,
      joints: List<SourceJoint>.unmodifiable(joints),
      metadata: Map<String, Object?>.unmodifiable(<String, Object?>{
        'format': 'bvh',
        'sourceId': options.sourceId,
        'jointCount': _allNodes.where((node) => !node.isEndSite).length,
        'endSiteCount': _allNodes.where((node) => node.isEndSite).length,
        'channelCount': totalChannels,
      }),
    );

    final emittedFrames = motion.frames == 0
        ? 0
        : motion.frames - (options.removeReferencePose ? 1 : 0);
    final frameCount = emittedFrames < 0 ? 0 : emittedFrames;
    final times = List<double>.unmodifiable(<double>[
      for (var i = 0; i < frameCount; i++) i * motion.frameTime,
    ]);
    final tracks = <SourceTrack>[];
    for (final node in _allNodes) {
      if (node.translationData != null) {
        tracks.add(
          SourceTrack(
            jointId: node.id,
            channel: MotionChannel.translation,
            interpolation: MotionInterpolation.linear,
            times: times,
            values: node.translationData!,
            metadata: Map<String, Object?>.unmodifiable(<String, Object?>{
              'bvhJointName': node.name,
              'channelOrder': node.positionOrder,
              'sourceFps': 1.0 / motion.frameTime,
            }),
          ),
        );
      }
      if (node.rotationData != null) {
        tracks.add(
          SourceTrack(
            jointId: node.id,
            channel: MotionChannel.rotation,
            interpolation: MotionInterpolation.linear,
            times: times,
            values: node.rotationData!,
            metadata: Map<String, Object?>.unmodifiable(<String, Object?>{
              'bvhJointName': node.name,
              'channelOrder': node.rotationOrder,
              'eulerOrder': node.rotationOrder
                  .map((raw) => raw[0].toUpperCase())
                  .join(),
              'sourceFps': 1.0 / motion.frameTime,
            }),
          ),
        );
      }
    }
    final duration = frameCount == 0
        ? 0.0
        : (frameCount - 1) * motion.frameTime;
    final sourceMetadata = options.metadata.isEmpty
        ? const <String, Object?>{}
        : Map<String, Object?>.unmodifiable(options.metadata);
    final take = SourceTake(
      id: takeId,
      name: takeId,
      duration: duration,
      sourceFps: 1.0 / motion.frameTime,
      frameCount: frameCount,
      tracks: List<SourceTrack>.unmodifiable(tracks),
      sourceSkeleton: null,
      metadata: Map<String, Object?>.unmodifiable(<String, Object?>{
        'frameTime': motion.frameTime,
        'declaredFrames': motion.declaredFrames,
        'sourceFrameCount': motion.frames,
        'sourceFps': 1.0 / motion.frameTime,
        'removeReferencePose': options.removeReferencePose,
        'hasReferencePose': options.removeReferencePose && motion.frames > 0,
        if (sourceMetadata.isNotEmpty) 'sourceMetadata': sourceMetadata,
      }),
    );
    return SourceAsset(
      format: SourceFormat.bvh,
      basis: basis,
      skeleton: skeleton,
      takes: List<SourceTake>.unmodifiable(<SourceTake>[take]),
      characterGlbBytes: null,
      characterGlbName: null,
      metadata: Map<String, Object?>.unmodifiable(<String, Object?>{
        'format': 'bvh',
        'sourceId': options.sourceId,
        'basisDeclared': true,
        'frameTime': motion.frameTime,
        'sourceFps': 1.0 / motion.frameTime,
        'frameCount': frameCount,
        'declaredFrames': motion.declaredFrames,
        'channelCount': totalChannels,
        'jointCount': skeleton.joints.length,
        'endSiteCount': _allNodes.where((node) => node.isEndSite).length,
        'removeReferencePose': options.removeReferencePose,
        'characterGlbReason': 'bvh_has_no_mesh',
        if (sourceMetadata.isNotEmpty) 'sourceMetadata': sourceMetadata,
      }),
    );
  }
}

List<double> _quatMultiply(List<double> a, List<double> b) {
  final ax = a[0], ay = a[1], az = a[2], aw = a[3];
  final bx = b[0], by = b[1], bz = b[2], bw = b[3];
  return <double>[
    aw * bx + ax * bw + ay * bz - az * by,
    aw * by - ax * bz + ay * bw + az * bx,
    aw * bz + ax * by - ay * bx + az * bw,
    aw * bw - ax * bx - ay * by - az * bz,
  ];
}

List<double> _quatFromAxisAngle(List<double> axis, double radians) {
  final half = radians * 0.5;
  final s = math.sin(half);
  return <double>[axis[0] * s, axis[1] * s, axis[2] * s, math.cos(half)];
}
