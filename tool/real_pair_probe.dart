import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:args/args.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/core/lifecycle.dart';
import 'package:flutter_scene_locomotion/src/import/fbx_bridge.dart';
import 'package:flutter_scene_locomotion/src/import/normalize.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'fixtures/sha256.dart';

/// Source FBX basis measured against the committed runtime convention
/// (+X right, +Y up, -Z forward) in artifacts/world/036-profiles.json.
const _fbxBasis = SourceBasis(
  rightAxis: '-X',
  upAxis: '+Z',
  forwardAxis: '-Y',
  rightHanded: true,
  unitScaleMetres: 1,
);

const _clips = [
  'walking.fbx',
  'running.fbx',
  'left turn.fbx',
  'stand to cover.fbx',
  'cover to stand.fbx',
  'jumping up.fbx',
];

const _weights = {
  'leftLowerArmTwist': .5,
  'rightLowerArmTwist': .5,
  'leftUpperArmTwist': .5,
  'rightUpperArmTwist': .5,
  'spine0': .6,
  'spine1': .8,
  'spine2': 1.0,
  'spine3': 1.2,
  'spine4': 1.4,
};

const _rate = 120.0;
const _contactSpeed = 0.15;
const _contactHeightBand = 0.04;
const _contactMinSamples = 10;

double _round(double value, [int digits = 6]) {
  final scale = math.pow(10, digits);
  return (value * scale).roundToDouble() / scale;
}

double _wrapPi(double a) {
  while (a > math.pi) {
    a -= 2 * math.pi;
  }
  while (a <= -math.pi) {
    a += 2 * math.pi;
  }
  return a;
}

double _wrapDeg(double a) => _wrapPi(a * math.pi / 180) * 180 / math.pi;

String _basename(String path) => path.split(Platform.pathSeparator).last;

List<double> _grid(double duration, double hz) {
  final times = <double>[];
  for (var k = 0; ; k++) {
    final t = k / hz;
    if (t >= duration) {
      times.add(duration);
      break;
    }
    times.add(t);
  }
  return times;
}

const _requiredRoles = <String>[
  'hips',
  'leftUpperLeg',
  'leftLowerLeg',
  'leftFoot',
  'rightUpperLeg',
  'rightLowerLeg',
  'rightFoot',
  'leftUpperArm',
  'leftLowerArm',
  'leftHand',
  'rightUpperArm',
  'rightLowerArm',
  'rightHand',
];

Object? _readJsonFile(String path, String label) {
  final file = File(path);
  if (!file.existsSync()) {
    throw StateError('$label file not found: "$path".');
  }
  try {
    return jsonDecode(file.readAsStringSync());
  } catch (error) {
    throw StateError('$label file "$path" is not valid JSON: $error');
  }
}

List<String> _parseClipNames(String? raw) {
  final names = raw == null
      ? List<String>.from(_clips)
      : raw.split(',').map((value) => value.trim()).toList();
  if (names.isEmpty || names.any((name) => name.isEmpty)) {
    throw StateError(
      '--clips must be a comma-separated list of non-empty file names.',
    );
  }
  final seen = <String>{};
  for (final name in names) {
    if (!name.toLowerCase().endsWith('.fbx') ||
        name.length <= 4 ||
        name.contains(':') ||
        name.contains('/') ||
        name.contains('\\')) {
      throw StateError(
        'Clip name "$name" must be a file name relative to the clip '
        'directory, not a path.',
      );
    }
    if (!seen.add(name)) {
      throw StateError('Clip name "$name" is listed more than once.');
    }
  }
  return names;
}

void _validateSourceClips(String sourceDir, List<String> clipNames) {
  final directory = Directory(sourceDir);
  if (!directory.existsSync()) {
    throw StateError(
      'Source clip directory does not exist: "$sourceDir". Required clips: '
      '${clipNames.join(', ')}.',
    );
  }
  final missing = clipNames
      .where((name) => !File('$sourceDir/$name').existsSync())
      .toList();
  if (missing.isEmpty) return;
  final available =
      directory
          .listSync()
          .whereType<File>()
          .map((file) => _basename(file.path))
          .where((name) => name.toLowerCase().endsWith('.fbx'))
          .toList()
        ..sort();
  throw StateError(
    'Missing required source clip(s) in "$sourceDir": ${missing.join(', ')}. '
    'Required clip names: ${clipNames.join(', ')}. Available FBX files: '
    '${available.isEmpty ? '(none)' : available.join(', ')}. Pass --clips '
    '<name1,name2,...> to override the required clip file list.',
  );
}

List<double> _readVector(
  Object? value,
  int length,
  String label, {
  bool positive = false,
}) {
  if (value is! List || value.length != length) {
    throw StateError('$label must be an array of $length numbers.');
  }
  final result = <double>[];
  for (final item in value) {
    if (item is! num || !item.toDouble().isFinite) {
      throw StateError('$label must contain only finite numbers.');
    }
    final number = item.toDouble();
    if (positive && number <= 0) {
      throw StateError('$label values must be positive.');
    }
    result.add(number);
  }
  return result;
}

List<Map<String, dynamic>> _validateTargetRows(
  Object? decoded,
  String sourcePath,
) {
  if (decoded is! List) {
    throw StateError(
      'Target rig rows "$sourcePath" must be a JSON array of '
      '{"name", "parent", "position", "rotation", "scale"} objects.',
    );
  }
  final rows = <Map<String, dynamic>>[];
  final names = <String>{};
  for (var i = 0; i < decoded.length; i++) {
    final raw = decoded[i];
    if (raw is! Map) {
      throw StateError('Target rig row $i must be a JSON object.');
    }
    final row = raw.cast<String, dynamic>();
    final name = row['name'];
    if (name is! String || name.trim().isEmpty) {
      throw StateError('Target rig row $i must have a non-empty "name".');
    }
    if (!names.add(name)) {
      throw StateError('Target rig row $i repeats joint name "$name".');
    }
    rows.add(row);
  }
  if (rows.isEmpty) {
    throw StateError('Target rig rows "$sourcePath" contain no joints.');
  }
  final availableNames = names.toList()..sort();
  final parentByName = <String, String?>{};
  for (var i = 0; i < rows.length; i++) {
    final row = rows[i];
    final name = row['name'] as String;
    final parent = row['parent'];
    if (parent != null && (parent is! String || !names.contains(parent))) {
      throw StateError(
        'Target rig row $i "$name" has parent "$parent", which is not a '
        'target joint name. Available joint names: ${availableNames.join(', ')}.',
      );
    }
    parentByName[name] = parent as String?;
    _readVector(row['position'], 3, 'Target joint "$name" position');
    _readVector(row['rotation'], 4, 'Target joint "$name" rotation');
    _readVector(row['scale'], 3, 'Target joint "$name" scale', positive: true);
  }
  for (final name in names) {
    final seen = <String>{};
    String? cursor = name;
    while (cursor != null) {
      if (!seen.add(cursor)) {
        throw StateError(
          'Target rig hierarchy contains a cycle at joint "$cursor".',
        );
      }
      cursor = parentByName[cursor];
    }
  }
  return rows;
}

Map<String, String> _jointPaths(List<Map<String, dynamic>> rows) {
  final parents = {
    for (final row in rows) row['name'] as String: row['parent'] as String?,
  };
  final paths = <String, String>{};
  String path(String name) => paths[name] ??= parents[name] == null
      ? name
      : '${path(parents[name]!)}/$name';
  for (final row in rows) {
    path(row['name'] as String);
  }
  return paths;
}

SkeletonDefinition _targetRig(
  List<Map<String, dynamic>> rows,
  Map<String, String> paths,
  double scale,
) {
  return SkeletonDefinition.build(
    joints: [
      for (final row in rows)
        SkeletonJointInput(
          id: row['name'] as String,
          name: row['name'] as String,
          path: paths[row['name']]!,
          parentId: row['parent'] as String?,
          restTranslation: [
            for (final value in _readVector(
              row['position'],
              3,
              'Target joint "${row['name']}" position',
            ))
              value * scale,
          ],
          restRotation: _readVector(
            row['rotation'],
            4,
            'Target joint "${row['name']}" rotation',
          ),
          restScale: _readVector(
            row['scale'],
            3,
            'Target joint "${row['name']}" scale',
            positive: true,
          ),
        ),
    ],
  );
}

Map<String, String> _roleOverrides(
  Object? decoded,
  String label,
  SkeletonDefinition rig,
) {
  final available = rig.joints.map((joint) => joint.name).toList()..sort();
  if (decoded is! Map) {
    throw StateError(
      '$label role map must be a JSON object mapping semantic role names to '
      'exact joint paths or unique bone names. Available joint names: '
      '${available.join(', ')}.',
    );
  }
  Object? mapping = decoded;
  if (decoded.containsKey('roles') && decoded['roles'] is Map) {
    mapping = decoded['roles'];
  }
  final result = <String, String>{};
  for (final entry in (mapping as Map).entries) {
    final role = entry.key;
    final target = entry.value;
    if (role is! String) {
      throw StateError('$label role map keys must be non-empty role names.');
    }
    if (role.trim().isEmpty) {
      throw StateError('$label role map keys must be non-empty role names.');
    }
    if (target is! String) {
      throw StateError(
        '$label role map entry "$role" must name a joint path or bone name.',
      );
    }
    if (target.trim().isEmpty) {
      throw StateError(
        '$label role map entry "$role" must name a joint path or bone name.',
      );
    }
    final byPath = rig.joints.where((joint) => joint.path == target).toList();
    final matches = byPath.isNotEmpty
        ? byPath
        : rig.joints
              .where((joint) => joint.id == target || joint.name == target)
              .toList();
    if (matches.isEmpty) {
      throw StateError(
        '$label role map entry "$role" references "$target", which is not a '
        'joint in this rig. Available joint names: '
        '${available.join(', ')}.',
      );
    }
    if (matches.length > 1) {
      final paths = matches.map((joint) => joint.path).toList()..sort();
      throw StateError(
        '$label role map entry "$role" matches multiple joints for '
        '"$target": ${paths.join(', ')}. Use the exact joint path.',
      );
    }
    result[role] = matches.single.path;
  }
  return result;
}

HumanoidSkeleton _resolveHumanoid(
  SkeletonDefinition rig,
  RigFamily family,
  Map<String, String> overrides,
  String label,
  String roleMapFlag,
) {
  try {
    return HumanoidSkeleton.resolve(rig, family, overrides: overrides);
  } catch (error) {
    final available = rig.joints.map((joint) => joint.name).toList()..sort();
    throw StateError(
      '$label humanoid role mapping failed for profile family '
      '"${family.name}": $error. Required roles: ${_requiredRoles.join(', ')}. '
      'Available joint names: ${available.join(', ')}. Supply explicit '
      '$roleMapFlag <roles.json> entries {"role": "jointPathOrBoneName"}.',
    );
  }
}

void _requireRoles(HumanoidSkeleton rig, String label, String roleMapFlag) {
  final missing = _requiredRoles
      .where((role) => !rig.roles.containsKey(role))
      .toList();
  if (missing.isEmpty) return;
  final available = rig.rig.joints.map((joint) => joint.name).toList()..sort();
  throw StateError(
    '$label rig is missing required humanoid role(s): ${missing.join(', ')}. '
    'Required roles: ${_requiredRoles.join(', ')}. Profile family: '
    '${rig.family.name}. Available joint names: ${available.join(', ')}. '
    'Map them with $roleMapFlag <roles.json>, for example '
    '{"${missing.first}": "<jointPathOrBoneName>"}.',
  );
}

Map<String, Rotation> _calibrateArmsToSource(
  HumanoidSkeleton source,
  HumanoidSkeleton target,
) {
  final calibration = <String, Rotation>{};
  final pose = target.reference();
  final sourceRest = source.report()['rest'] as Map<String, dynamic>;
  for (final side in ['left', 'right']) {
    for (final pair in [
      ['UpperArm', 'LowerArm'],
      ['LowerArm', 'Hand'],
    ]) {
      final role = '$side${pair[0]}';
      final childRole = '$side${pair[1]}';
      final joint = target[role], child = target[childRole];
      final parent = target.rig.joints[joint].parent;
      final current = pose.frame(child).position - pose.frame(joint).position;
      final from = sourceRest[role] as List;
      final to = sourceRest[childRole] as List;
      final desiredRuntime = V3(
        (to[0] as num).toDouble() - (from[0] as num).toDouble(),
        (to[1] as num).toDouble() - (from[1] as num).toDouble(),
        (to[2] as num).toDouble() - (from[2] as num).toDouble(),
      );
      final desired = target.basis.inverse.rotate(desiredRuntime);
      final turn = Rotation.between(current, desired);
      final local =
          pose.frame(parent).rotation.inverse *
          (turn * pose.frame(joint).rotation);
      calibration[role] = local;
      pose.orient(joint, local);
    }
  }
  return calibration;
}

double _limbLength(
  HumanoidSkeleton h,
  PoseBuffer p,
  String side, {
  required bool arm,
}) {
  final a = h.limb(side, arm: arm).map((j) => p.frame(j).position).toList();
  return (a[0] - a[1]).length + (a[1] - a[2]).length;
}

V3 _bodyRightAxis(HumanoidSkeleton h, PoseBuffer p) {
  final left = p.frame(h['leftUpperLeg']).position;
  final right = p.frame(h['rightUpperLeg']).position;
  return (right - left).unit(V3.right);
}

double _armBelowHorizontalDeg(HumanoidSkeleton h, PoseBuffer p, String side) {
  final shoulder = p.frame(h['${side}UpperArm']).position;
  final hand = p.frame(h['${side}Hand']).position;
  final v = (hand - shoulder).unit(V3(0, -1, 0));
  return math.asin((-v.y).clamp(-1.0, 1.0)) * 180 / math.pi;
}

double _wristTwistDeg(
  List<V3> forearm,
  List<V3> hand,
  List<Rotation> handRotation,
  Rotation restHand,
  int index,
) {
  final delta = handRotation[index] * restHand.inverse;
  final axis = (hand[index] - forearm[index]).unit(V3(0, 1, 0));
  final twist = 2 * math.atan2(delta.vector.dot(axis), delta.w);
  return _wrapPi(twist) * 180 / math.pi;
}

List<double> _twistCurve(
  List<V3> forearm,
  List<V3> hand,
  List<Rotation> handRotation,
  Rotation restHand,
) => [
  for (int i = 0; i < handRotation.length; i++)
    _wristTwistDeg(forearm, hand, handRotation, restHand, i),
];

Map<String, Object> _curveStats(
  List<double> source,
  List<double> target,
  List<Rotation> sourceRot,
  List<Rotation> targetRot,
) {
  var sourceMax = 0.0, targetMax = 0.0;
  var sourceSum = 0.0, targetSum = 0.0;
  var sourceRotMax = 0.0, targetRotMax = 0.0, mismatchMax = 0.0;
  var over45 = 0, over90 = 0;
  for (int i = 1; i < source.length; i++) {
    final sourceStep = _wrapDeg(source[i] - source[i - 1]).abs();
    final targetStep = _wrapDeg(target[i] - target[i - 1]).abs();
    final sourceRotStep = sourceRot[i] * sourceRot[i - 1].inverse;
    final targetRotStep = targetRot[i] * targetRot[i - 1].inverse;
    final sourceAngle = sourceRotStep.angle * 180 / math.pi;
    final targetAngle = targetRotStep.angle * 180 / math.pi;
    sourceRotMax = math.max(sourceRotMax, sourceAngle);
    targetRotMax = math.max(targetRotMax, targetAngle);
    mismatchMax = math.max(
      mismatchMax,
      (targetRotStep * sourceRotStep.inverse).angle * 180 / math.pi,
    );
    sourceMax = math.max(sourceMax, sourceStep);
    targetMax = math.max(targetMax, targetStep);
    sourceSum += sourceStep;
    targetSum += targetStep;
    if (targetStep > 45) over45++;
    if (targetStep > 90) over90++;
  }
  return {
    'sourceMaxWristRollStepDeg': _round(sourceMax, 4),
    'targetMaxWristRollStepDeg': _round(targetMax, 4),
    'sourceMeanAbsWristStepDeg': _round(sourceSum / (source.length - 1), 4),
    'targetMeanAbsWristStepDeg': _round(targetSum / (target.length - 1), 4),
    'sourceMaxHandOrientationStepDeg': _round(sourceRotMax, 4),
    'targetMaxHandOrientationStepDeg': _round(targetRotMax, 4),
    'handOrientationStepMismatchDeg': _round(mismatchMax, 6),
    'targetWristStepExcessDeg': _round(targetMax - sourceMax, 4),
    'targetWristStepsOver45Deg': over45,
    'targetWristStepsOver90Deg': over90,
    'discontinuity':
        over90 > 0 || mismatchMax > 0.01 || targetMax > sourceMax + 20,
  };
}

class _Window {
  _Window(this.start, this.end)
    : startTime = start / _rate,
      endTime = end / _rate;
  final int start, end;
  final double startTime, endTime;
  int get length => end - start + 1;
  int get mid => (start + end) ~/ 2;
  double get midTime => mid / _rate;
  double get duration => (end - start) / _rate;
}

List<_Window> _footWindows(List<V3> foot) {
  final speeds = List<double>.filled(foot.length, 0);
  for (int i = 1; i < foot.length; i++) {
    final s = (foot[i] - foot[i - 1]).length * _rate;
    speeds[i] = math.max(speeds[i], s);
    speeds[i - 1] = math.max(speeds[i - 1], s);
  }
  final minY = foot.map((p) => p.y).reduce(math.min);
  final runs = <_Window>[];
  int? start;
  for (int i = 0; i < foot.length; i++) {
    final contact =
        speeds[i] <= _contactSpeed && foot[i].y <= minY + _contactHeightBand;
    if (contact) {
      start ??= i;
    } else if (start != null) {
      if (i - start >= _contactMinSamples) runs.add(_Window(start, i - 1));
      start = null;
    }
  }
  if (start != null && foot.length - start >= _contactMinSamples) {
    runs.add(_Window(start, foot.length - 1));
  }
  runs.sort((a, b) => b.length.compareTo(a.length));
  return runs.take(2).toList();
}

V3 _poleAt(V3 root, V3 joint, V3 end, int index, {required V3 fallback}) {
  final d = end - root;
  final denom = d.dot(d);
  final t = denom < 1e-12 ? 0.0 : (joint - root).dot(d) / denom;
  final bend = joint - (root + d * t);
  return joint + (bend.length < 1e-4 ? fallback : bend.unit()) * .8;
}

Future<void> main(List<String> args) async {
  final parser = ArgParser()
    ..addOption(
      'blender',
      help: 'Blender executable. Defaults to BLENDER_BIN or the system installation.',
    )
    ..addOption(
      'target-scale',
      help: 'Target translation scale (default 1.15).',
    )
    ..addOption(
      'target-family',
      defaultsTo: 'ue5',
      allowed: RigFamily.values.map((f) => f.name).toList(),
    )
    ..addOption('target-roles', help: 'Target role map JSON file.')
    ..addOption('source-roles', help: 'Source role map JSON file.')
    ..addOption('clips', help: 'Comma-separated FBX filenames.')
    ..addFlag('help', abbr: 'h', negatable: false);
  final usage =
      'Usage: dart run tool/real_pair_probe.dart [options] '
      '<source-clip-dir> <target-rig-rows.json> <out.json> [blender] [target-scale]\n'
      '${parser.usage}';
  final ArgResults options;
  try {
    options = parser.parse(args);
  } on FormatException catch (error) {
    stderr.writeln('${error.message}\n$usage');
    exitCode = 64;
    return;
  }
  if (options.flag('help')) {
    stdout.writeln(usage);
    return;
  }
  final positional = options.rest;
  if (positional.length < 3 || positional.length > 5) {
    stderr.writeln(usage);
    exitCode = 64;
    return;
  }
  final sourceDir = positional[0];
  final targetRowsPath = positional[1];
  final output = positional[2];
  final blender =
      options.option('blender') ??
      (positional.length > 3
          ? positional[3]
          : Platform.environment['BLENDER_BIN']);
  final scale = double.tryParse(
    options.option('target-scale') ??
        (positional.length > 4 ? positional[4] : '1.15'),
  );
  if ((blender != null && blender.trim().isEmpty) ||
      scale == null ||
      !scale.isFinite ||
      scale <= 0) {
    stderr.writeln(
      'Supply a nonempty Blender executable and a positive, finite target scale.',
    );
    exitCode = 64;
    return;
  }
  final targetFamily = RigFamily.values.byName(
    options.option('target-family')!,
  );
  final sourceRolesPath = options.option('source-roles');
  final targetRolesPath = options.option('target-roles');
  final clipsRaw = options.option('clips');

  try {
    final clipNames = _parseClipNames(clipsRaw);
    _validateSourceClips(sourceDir, clipNames);
    final targetRows = _validateTargetRows(
      _readJsonFile(targetRowsPath, 'Target rig rows'),
      targetRowsPath,
    );
    final targetPaths = _jointPaths(targetRows);
    final targetRig = _targetRig(targetRows, targetPaths, scale);
    final targetRolesJson = targetRolesPath == null
        ? null
        : _readJsonFile(targetRolesPath, 'Target role map');
    final targetRoleOverrides = targetRolesJson == null
        ? <String, String>{}
        : _roleOverrides(targetRolesJson, 'Target', targetRig);
    final rawTarget = _resolveHumanoid(
      targetRig,
      targetFamily,
      targetRoleOverrides,
      'Target',
      '--target-roles',
    );
    _requireRoles(rawTarget, 'Target', '--target-roles');

    final sourceRolesJson = sourceRolesPath == null
        ? null
        : _readJsonFile(sourceRolesPath, 'Source role map');

    final firstPath = '$sourceDir/${clipNames.first}';
    final firstAsset = await BlenderFbxImporter.importFile(
      path: firstPath,
      id: _basename(firstPath),
      executable: blender,
      includeCharacter: false,
    );
    final sourceNorm = SkeletonNormalizer.normalizeSkeleton(
      source: firstAsset.skeleton,
      basis: _fbxBasis,
      profile: 'mixamo',
    );
    final sourceRoleOverrides = sourceRolesJson == null
        ? <String, String>{}
        : _roleOverrides(sourceRolesJson, 'Source', sourceNorm.definition);
    final source = _resolveHumanoid(
      sourceNorm.definition,
      RigFamily.mixamo,
      sourceRoleOverrides,
      'Source',
      '--source-roles',
    );
    _requireRoles(source, 'Source', '--source-roles');
    final calibration = _calibrateArmsToSource(source, rawTarget);
    final target = HumanoidSkeleton.resolve(
      targetRig,
      targetFamily,
      overrides: targetRoleOverrides,
      calibration: calibration,
    );

    final sourceRest = source.reference();
    final rawTargetRest = rawTarget.reference();
    final targetRest = target.reference();
    final sourceArm = _armBelowHorizontalDeg(source, sourceRest, 'left');
    final targetArm = _armBelowHorizontalDeg(rawTarget, rawTargetRest, 'left');
    final calibratedArm = _armBelowHorizontalDeg(target, targetRest, 'left');
    final sourceLeg = _limbLength(source, sourceRest, 'left', arm: false);
    final targetLeg = _limbLength(target, targetRest, 'left', arm: false);
    final legPercent = (targetLeg / sourceLeg - 1) * 100;
    if (legPercent < 20) {
      throw StateError('target legs only $legPercent% longer');
    }
    final sourceTwists = source.roles.keys
        .where((k) => k.contains('Twist'))
        .length;
    final targetTwists = target.roles.keys
        .where((k) => k.contains('Twist'))
        .length;
    final sourceSpines = source.roles.keys
        .where((k) => k.startsWith('spine'))
        .length;
    final targetSpines = target.roles.keys
        .where((k) => k.startsWith('spine'))
        .length;

    final rows = <Object>[];
    for (final name in clipNames) {
      final path = '$sourceDir/$name';
      final bytes = File(path).readAsBytesSync();
      final asset = await BlenderFbxImporter.importFile(
        path: path,
        id: name,
        executable: blender,
        includeCharacter: false,
      );
      if (asset.takes.isEmpty) {
        throw StateError(
          'No animation take in "$name". Export an animated skeleton with the matching action.',
        );
      }
      final normalized = SkeletonNormalizer.normalizeTake(
        take: asset.takes.first,
        sourceSkeleton: asset.skeleton,
        basis: _fbxBasis,
        profile: 'mixamo',
        target: sourceNorm,
      );
      final clip = normalized.clip;
      if (clip.skeletonFingerprint != source.rig.fingerprint) {
        throw StateError('fingerprint mismatch for $name');
      }
      final times = _grid(clip.duration, _rate);
      final sampleCount = times.length;
      final sampler = ClipSampler(clip);
      final keyRoles = <String>[
        'hips',
        for (final side in ['left', 'right']) ...[
          '${side}UpperLeg',
          '${side}LowerLeg',
          '${side}Foot',
          '${side}UpperArm',
          '${side}LowerArm',
          '${side}Hand',
        ],
      ];
      final targetRestLength = <int, double>{};
      for (final j in target.rig.joints) {
        final parent = j.parent;
        if (parent < 0) continue;
        final length =
            (targetRest.frame(j.index).position -
                    targetRest.frame(parent).position)
                .length;
        if (length > 1e-5) targetRestLength[j.index] = length;
      }

      Map<String, Object> policyMetrics(TravelPolicy policy) {
        final mapper = SkeletonRetargeter(
          source,
          target,
          travel: policy,
          weights: _weights,
        );
        final srcPose = source.reference();
        final out = target.reference();
        final srcMap = {for (final r in keyRoles) r: <V3>[]};
        final tgtMap = {for (final r in keyRoles) r: <V3>[]};
        final srcHandRot = {
          for (final s in ['left', 'right']) s: <Rotation>[],
        };
        final tgtHandRot = {
          for (final s in ['left', 'right']) s: <Rotation>[],
        };
        final srcRight = <V3>[], tgtRight = <V3>[];
        var maxDrift = 0.0;
        var worldXOrdering = true;
        var sideMismatchSamples = 0, sideComparedSamples = 0;
        for (int i = 0; i < sampleCount; i++) {
          sampler.sampleAt(srcPose, times[i]);
          mapper.apply(srcPose, out);
          for (final r in keyRoles) {
            srcMap[r]!.add(srcPose.frame(source[r]).position);
            tgtMap[r]!.add(out.frame(target[r]).position);
          }
          for (final s in ['left', 'right']) {
            srcHandRot[s]!.add(srcPose.frame(source['${s}Hand']).rotation);
            tgtHandRot[s]!.add(out.frame(target['${s}Hand']).rotation);
          }
          for (final entry in targetRestLength.entries) {
            final j = targetRig.joints[entry.key];
            final length =
                (out.frame(j.index).position - out.frame(j.parent).position)
                    .length;
            maxDrift = math.max(
              maxDrift,
              (length - entry.value).abs() / entry.value,
            );
          }
          final lf = tgtMap['leftFoot']![i], rf = tgtMap['rightFoot']![i];
          final lh = tgtMap['leftHand']![i], rh = tgtMap['rightHand']![i];
          if (!(lf.x < rf.x && lh.x < rh.x)) worldXOrdering = false;
          final sRight = _bodyRightAxis(source, srcPose);
          final tRight = _bodyRightAxis(target, out);
          srcRight.add(sRight);
          tgtRight.add(tRight);
          for (final pair in ['Foot', 'Hand']) {
            final sourceLateral =
                (srcMap['left$pair']![i] - srcMap['right$pair']![i]).dot(
                  sRight,
                );
            final targetLateral =
                (tgtMap['left$pair']![i] - tgtMap['right$pair']![i]).dot(
                  tRight,
                );
            if (sourceLateral.abs() >= 0.05) {
              sideComparedSamples++;
              if (targetLateral * sourceLateral <= 0) sideMismatchSamples++;
            }
          }
        }
        final sideOk = sideMismatchSamples == 0;
        double path(List<V3> p) {
          var d = 0.0;
          for (int i = 1; i < p.length; i++) {
            d += (p[i] - p[i - 1]).flat.length;
          }
          return d;
        }

        final sourceHip = srcMap['hips']!;
        final targetHip = tgtMap['hips']!;
        final sourcePath = path(sourceHip);
        final targetPath = path(targetHip);
        final sourceMinY = sourceHip.map((p) => p.y).reduce(math.min);
        final sourceMaxY = sourceHip.map((p) => p.y).reduce(math.max);
        final targetMinY = targetHip.map((p) => p.y).reduce(math.min);
        final targetMaxY = targetHip.map((p) => p.y).reduce(math.max);
        final targetRestY = targetRest.frame(target['hips']).position.y;
        final sourceRestY = sourceRest.frame(source['hips']).position.y;
        var heightTrack = 0.0;
        for (int i = 0; i < sampleCount; i++) {
          final expected =
              targetRestY + (sourceHip[i].y - sourceRestY) * mapper.size;
          heightTrack = math.max(
            heightTrack,
            (targetHip[i].y - expected).abs(),
          );
        }
        final metrics = <String, Object>{
          'travelPolicy': policy.name,
          'samples': sampleCount,
          'expectedTravelScale': _round(mapper.travelScale),
          'sourceHipPathM': _round(sourcePath),
          'targetHipPathM': _round(targetPath),
          'travelRatio': sourcePath < 1e-6
              ? 1.0
              : _round(targetPath / sourcePath),
          'sourceHipHeightRangeM': _round(sourceMaxY - sourceMinY),
          'targetHipHeightRangeM': _round(targetMaxY - targetMinY),
          'pelvisHeightTrackingMaxErrorM': _round(heightTrack, 8),
          'targetHipMinHeightM': _round(targetMinY),
          'targetHipMaxHeightM': _round(targetMaxY),
          'maxBoneLengthDriftPercent': _round(maxDrift * 100, 9),
          'leftRightWorldXOrderingAllSamples': worldXOrdering,
          'sideComparedSamples': sideComparedSamples,
          'sideMismatchSamples': sideMismatchSamples,
          'sidePreserved': sideOk,
        };
        return {
          'metrics': metrics,
          'srcMap': srcMap,
          'tgtMap': tgtMap,
          'srcHandRot': srcHandRot,
          'tgtHandRot': tgtHandRot,
          'mapper': mapper,
          'times': times,
          'maxDriftPercent': maxDrift * 100,
          'sourcePath': sourcePath,
          'targetPath': targetPath,
          'sourceMinY': sourceMinY,
          'sourceMaxY': sourceMaxY,
          'targetMinY': targetMinY,
          'targetMaxY': targetMaxY,
          'heightTrack': heightTrack,
          'sideOk': sideOk,
        };
      }

      final preserveData = policyMetrics(TravelPolicy.preserve);
      final propData = policyMetrics(TravelPolicy.proportional);
      final mapper = propData['mapper'] as SkeletonRetargeter;
      final srcMap = propData['srcMap'] as Map<String, List<V3>>;
      final tgtMap = propData['tgtMap'] as Map<String, List<V3>>;
      final srcHandRot = propData['srcHandRot'] as Map<String, List<Rotation>>;
      final tgtHandRot = propData['tgtHandRot'] as Map<String, List<Rotation>>;
      final srcTimes = propData['times'] as List<double>;

      final wrist = <String, Object>{};
      final wristCurves = <String, (List<double>, List<double>)>{};
      for (final side in ['left', 'right']) {
        final srcCurve = _twistCurve(
          srcMap['${side}LowerArm']!,
          srcMap['${side}Hand']!,
          srcHandRot[side]!,
          sourceRest.frame(source['${side}Hand']).rotation,
        );
        final tgtCurve = _twistCurve(
          tgtMap['${side}LowerArm']!,
          tgtMap['${side}Hand']!,
          tgtHandRot[side]!,
          targetRest.frame(target['${side}Hand']).rotation,
        );
        wristCurves[side] = (srcCurve, tgtCurve);
        wrist[side] = _curveStats(
          srcCurve,
          tgtCurve,
          srcHandRot[side]!,
          tgtHandRot[side]!,
        );
      }

      // Contact windows are measured from source world foot velocity/height and
      // solved against an anchor fixed from the unconstrained target at the
      // window midpoint. Only the proportional policy is anchored here because
      // A2c and the authored fixture cover both policies for contacts.
      final contacts = <Object>[];
      final solveSrc = source.reference();
      final solveOut = target.reference();
      for (final side in ['left', 'right']) {
        final sourceFoot = srcMap['${side}Foot']!;
        final targetFoot = tgtMap['${side}Foot']!;
        final runs = _footWindows(sourceFoot);
        for (final window in runs) {
          final anchor = targetFoot[window.mid];
          final pole = _poleAt(
            tgtMap['${side}UpperLeg']![window.mid],
            tgtMap['${side}LowerLeg']![window.mid],
            targetFoot[window.mid],
            window.mid,
            fallback: V3.forward,
          );
          var residualMax = 0.0, residualSum = 0.0, ikErrorMax = 0.0;
          var limited = 0;
          for (int i = window.start; i <= window.end; i++) {
            sampler.sampleAt(solveSrc, times[i]);
            final result = mapper.apply(
              solveSrc,
              solveOut,
              anchors: {'${side}Foot': anchor},
              poles: {'${side}Foot': pole},
            );
            final r = result['${side}Foot']!;
            final residual =
                (solveOut.frame(target['${side}Foot']).position - anchor)
                    .length;
            residualMax = math.max(residualMax, residual);
            residualSum += residual;
            ikErrorMax = math.max(ikErrorMax, r.error);
            if (r.limited) limited++;
          }
          var unconstrainedDrift = 0.0;
          for (int i = window.start; i <= window.end; i++) {
            unconstrainedDrift = math.max(
              unconstrainedDrift,
              (targetFoot[i] - anchor).length,
            );
          }
          contacts.add({
            'kind': '${side}FootContact',
            'policy': 'proportional',
            'startS': _round(window.startTime),
            'endS': _round(window.endTime),
            'durationS': _round(window.duration),
            'samples': window.length,
            'anchor': anchor.xyz.map((v) => _round(v)).toList(),
            'unconstrainedMaxDriftM': _round(unconstrainedDrift),
            'solvedMaxResidualM': _round(residualMax),
            'solvedMeanResidualM': _round(residualSum / window.length),
            'ikReportedMaxErrorM': _round(ikErrorMax),
            'limitedFrames': limited,
          });
        }
      }

      final handContacts = <Object>[];
      if (name.contains('cover')) {
        String? bestSide;
        var bestExtension = 0.0;
        var bestIndex = 0;
        for (final side in ['left', 'right']) {
          final armLength = _limbLength(source, sourceRest, side, arm: true);
          for (int i = 0; i < sampleCount; i++) {
            final d =
                (srcMap['${side}Hand']![i] - srcMap['${side}UpperArm']![i])
                    .length;
            final ratio = d / armLength;
            if (ratio > bestExtension) {
              bestExtension = ratio;
              bestSide = side;
              bestIndex = i;
            }
          }
        }
        if (bestSide != null && bestExtension >= 0.75) {
          final pad = (_rate * .15).round();
          final window = _Window(
            math.max(0, bestIndex - pad),
            math.min(sampleCount - 1, bestIndex + pad),
          );
          final side = bestSide;
          final anchor = tgtMap['${side}Hand']![bestIndex];
          final pole = _poleAt(
            tgtMap['${side}UpperArm']![bestIndex],
            tgtMap['${side}LowerArm']![bestIndex],
            tgtMap['${side}Hand']![bestIndex],
            bestIndex,
            fallback: V3(0, -1, 0),
          );
          var residualMax = 0.0, residualSum = 0.0, ikErrorMax = 0.0;
          var limited = 0;
          for (int i = window.start; i <= window.end; i++) {
            sampler.sampleAt(solveSrc, times[i]);
            final result = mapper.apply(
              solveSrc,
              solveOut,
              anchors: {'${side}Hand': anchor},
              poles: {'${side}Hand': pole},
            );
            final r = result['${side}Hand']!;
            final residual =
                (solveOut.frame(target['${side}Hand']).position - anchor)
                    .length;
            residualMax = math.max(residualMax, residual);
            residualSum += residual;
            ikErrorMax = math.max(ikErrorMax, r.error);
            if (r.limited) limited++;
          }
          var unconstrainedDrift = 0.0;
          for (int i = window.start; i <= window.end; i++) {
            unconstrainedDrift = math.max(
              unconstrainedDrift,
              (tgtMap['${side}Hand']![i] - anchor).length,
            );
          }
          handContacts.add({
            'kind': '${side}HandReach',
            'policy': 'proportional',
            'selection': 'peak target hand extension window in cover take',
            'peakExtensionRatio': _round(bestExtension, 4),
            'peakTimeS': _round(times[bestIndex]),
            'startS': _round(window.startTime),
            'endS': _round(window.endTime),
            'samples': window.length,
            'anchor': anchor.xyz.map((v) => _round(v)).toList(),
            'unconstrainedMaxDriftM': _round(unconstrainedDrift),
            'solvedMaxResidualM': _round(residualMax),
            'solvedMeanResidualM': _round(residualSum / window.length),
            'ikReportedMaxErrorM': _round(ikErrorMax),
            'limitedFrames': limited,
          });
        }
      }

      // Offline bake versus runtime at 120 Hz (before storage encoding).
      final baked = mapper.bake(clip, hz: 120);
      final runtimeSrc = source.reference();
      final runtimeOut = target.reference();
      final bakedPose = target.reference();
      final bakedSampler = ClipSampler(baked);
      var maxPosition = 0.0, maxAngle = 0.0;
      final bakeTimes = baked.tracks.first.times;
      final bakeCount = bakeTimes.length;
      for (final t in bakeTimes) {
        sampler.sampleAt(runtimeSrc, t);
        mapper.apply(runtimeSrc, runtimeOut);
        bakedSampler.sampleAt(bakedPose, t);
        for (final j in target.rig.joints) {
          final a = runtimeOut.frame(j.index);
          final b = bakedPose.frame(j.index);
          maxPosition = math.max(maxPosition, (a.position - b.position).length);
          maxAngle = math.max(
            maxAngle,
            (a.rotation.inverse * b.rotation).angle * 180 / math.pi,
          );
        }
      }

      // 30 Hz wrist, foot and stick-figure telemetry for independent review.
      final telemetry = <Object>[];
      final step = (_rate / 30).round();
      final indices = <int>[
        for (int i = 0; i < sampleCount; i += step) i,
        if ((sampleCount - 1) % step != 0) sampleCount - 1,
      ];
      final renderRoles = <String>[
        'hips',
        for (var spine = 0; spine < 5; spine++) 'spine$spine',
        'neck',
        'neck1',
        'head',
        for (final side in ['left', 'right']) ...[
          '${side}Shoulder',
          '${side}UpperArm',
          '${side}LowerArm',
          '${side}Hand',
          '${side}UpperLeg',
          '${side}LowerLeg',
          '${side}Foot',
          '${side}Toes',
        ],
      ];
      final sourceRender = renderRoles.where(source.roles.containsKey).toList();
      final targetRender = renderRoles.where(target.roles.containsKey).toList();
      final renderSrc = source.reference();
      final renderOut = target.reference();
      Map<String, List<double>> jointMap(
        HumanoidSkeleton rig,
        PoseBuffer pose,
        List<String> roles,
        List<double> Function(V3) xyz,
      ) => {
        for (final role in roles) role: xyz(pose.frame(rig[role]).position),
      };
      for (final i in indices) {
        List<double> xyz(V3 p) => p.xyz.map((v) => _round(v, 5)).toList();
        sampler.sampleAt(renderSrc, times[i]);
        mapper.apply(renderSrc, renderOut);
        telemetry.add({
          'tS': _round(srcTimes[i], 4),
          'leftWristRollSourceDeg': _round(wristCurves['left']!.$1[i], 3),
          'leftWristRollTargetDeg': _round(wristCurves['left']!.$2[i], 3),
          'rightWristRollSourceDeg': _round(wristCurves['right']!.$1[i], 3),
          'rightWristRollTargetDeg': _round(wristCurves['right']!.$2[i], 3),
          'leftFootSource': xyz(srcMap['leftFoot']![i]),
          'leftFootTarget': xyz(tgtMap['leftFoot']![i]),
          'rightFootSource': xyz(srcMap['rightFoot']![i]),
          'rightFootTarget': xyz(tgtMap['rightFoot']![i]),
          'sourceJoints': jointMap(source, renderSrc, sourceRender, xyz),
          'targetJoints': jointMap(target, renderOut, targetRender, xyz),
        });
      }

      rows.add({
        'clip': name,
        'bytes': bytes.length,
        'sha256': sha256Hex(bytes),
        'durationS': _round(clip.duration),
        'takeId': normalized.id,
        'classification': normalized.classification.name,
        'sourceFrameCount': asset.takes.first.frameCount,
        'normalizedSamples120Hz': sampleCount,
        'sourceRig': source.rig.fingerprint,
        'targetRig': target.rig.fingerprint,
        'bakedTargetFingerprint': baked.skeletonFingerprint,
        'chainScales': {
          for (final e in mapper.chainScales.entries) e.key: _round(e.value),
        },
        'policies': {
          'preserve': preserveData['metrics'],
          'proportional': propData['metrics'],
        },
        'wristRoll': wrist,
        'contacts': contacts,
        'handContacts': handContacts,
        'bakeRuntime': {
          'hz': 120,
          'samples': bakeCount,
          'maxPositionErrorM': _round(maxPosition, 9),
          'maxRotationErrorDeg': _round(maxAngle, 9),
        },
        'telemetry30Hz': telemetry,
      });
    }

    final report = {
      'tool': 'tool/real_pair_probe.dart',
      'sourceBasis': {
        'rightAxis': _fbxBasis.rightAxis,
        'upAxis': _fbxBasis.upAxis,
        'forwardAxis': _fbxBasis.forwardAxis,
        'rightHanded': _fbxBasis.rightHanded,
        'unitScaleMetres': _fbxBasis.unitScaleMetres,
      },
      'requiredRoles': _requiredRoles,
      'requiredClips': clipNames,
      'roleMappings': {
        'source': {
          for (final role in _requiredRoles)
            role: source.rig.joints[source[role]].path,
        },
        'target': {
          for (final role in _requiredRoles)
            role: target.rig.joints[target[role]].path,
        },
      },
      'source': {
        'family': source.family.name,
        'rig': source.rig.fingerprint,
        'armBelowHorizontalDeg': _round(sourceArm, 4),
        'restPose': sourceArm < 15 ? 'T' : 'A',
        'legLengthM': _round(sourceLeg),
        'spines': sourceSpines,
        'twists': sourceTwists,
        'fingerprintNote': 'normalized from ${clipNames.first}',
      },
      'target': {
        'family': target.family.name,
        'rig': target.rig.fingerprint,
        'armBelowHorizontalDeg': _round(targetArm, 4),
        'restPose': targetArm < 15 ? 'T' : 'A',
        'legLengthM': _round(targetLeg),
        'legDifferencePercent': _round(legPercent),
        'spines': targetSpines,
        'twists': targetTwists,
        'restTranslationScaleApplied': scale,
        'calibration': {
          for (final e in calibration.entries) e.key: e.value.xyzw,
        },
        'calibratedArmBelowHorizontalDeg': _round(calibratedArm, 4),
        'warnings': target.warnings,
      },
      'weights': _weights,
      'clips': rows,
    };
    File(output).writeAsStringSync(jsonEncode(report));
    stdout.writeln(
      jsonEncode({
        'sourceRig': source.rig.fingerprint,
        'targetRig': target.rig.fingerprint,
        'sourceArmDeg': _round(sourceArm, 2),
        'targetArmDeg': _round(targetArm, 2),
        'legDifferencePercent': _round(legPercent, 2),
        'clips': rows.length,
      }),
    );
  } catch (error) {
    stderr.writeln('real_pair_probe: $error');
    exitCode = 2;
  }
}
