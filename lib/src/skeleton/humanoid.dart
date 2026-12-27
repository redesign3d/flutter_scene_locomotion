part of '../core/lifecycle.dart';

enum RigFamily { mixamo, ue4, ue5, rigify, vrm, custom, generic }

const _sides = ['left', 'right'];
const _limbs = [
  'UpperLeg',
  'LowerLeg',
  'Foot',
  'Toes',
  'Shoulder',
  'UpperArm',
  'LowerArm',
  'Hand',
];

Map<String, String> _aliases(RigFamily family) {
  final ue = family == RigFamily.ue4 || family == RigFamily.ue5;
  final def = family == RigFamily.rigify;
  final mix = family == RigFamily.mixamo;
  final aliases = <String, String>{};
  void add(String role, String name) {
    aliases[name] = role;
  }

  if (!ue && !def && !mix) return aliases;
  add(
    'hips',
    ue
        ? 'pelvis'
        : def
        ? 'DEF-spine'
        : 'Hips',
  );
  final count = family == RigFamily.ue5 ? 5 : 3;
  for (int i = 0; i < count; i++) {
    add(
      'spine$i',
      ue
          ? 'spine_0${i + 1}'
          : def
          ? 'DEF-spine.00${i + 1}'
          : i == 0
          ? 'Spine'
          : 'Spine$i',
    );
  }
  add(
    'neck',
    ue
        ? 'neck_01'
        : def
        ? 'DEF-spine.004'
        : 'Neck',
  );
  if (family == RigFamily.ue5 || def) {
    add('neck1', def ? 'DEF-spine.005' : 'neck_02');
  }
  add(
    'head',
    ue
        ? 'head'
        : def
        ? 'DEF-spine.006'
        : 'Head',
  );
  for (final side in _sides) {
    final s = side[0], prefix = side == 'left' ? 'Left' : 'Right';
    final names = ue
        ? [
            'thigh',
            'calf',
            'foot',
            'ball',
            'clavicle',
            'upperarm',
            'lowerarm',
            'hand',
          ]
        : def
        ? [
            'thigh',
            'shin',
            'foot',
            'toe',
            'shoulder',
            'upper_arm',
            'forearm',
            'hand',
          ]
        : [
            'UpLeg',
            'Leg',
            'Foot',
            'ToeBase',
            'Shoulder',
            'Arm',
            'ForeArm',
            'Hand',
          ];
    for (var i = 0; i < names.length; i++) {
      final name = names[i], role = '$side${_limbs[i]}';
      add(
        role,
        ue
            ? '${name}_$s'
            : def
            ? 'DEF-$name.${s.toUpperCase()}'
            : '$prefix$name',
      );
      if (mix) add(role, '$prefix${_limbs[i]}');
      if ((ue || def) && [0, 1, 5, 6].contains(i)) {
        add(
          '${role}Twist',
          ue ? '${name}_twist_01_$s' : 'DEF-$name.${s.toUpperCase()}.001',
        );
        if (family == RigFamily.ue5) {
          add('${role}Twist2', '${name}_twist_02_$s');
        }
      }
    }
    for (final finger in ['Thumb', 'Index', 'Middle', 'Ring', 'Pinky']) {
      final f = finger.toLowerCase();
      for (var i = 1; i <= 3; i++) {
        add(
          '${side}Hand$finger$i',
          ue
              ? '${f}_0${i}_$s'
              : def
              ? 'DEF-${f == 'thumb' ? f : 'f_$f'}.0$i.${s.toUpperCase()}'
              : '${prefix}Hand$finger$i',
        );
      }
    }
    if (ue) {
      add('${side}IkFoot', 'ik_foot_$s');
      add('${side}IkHand', 'ik_hand_$s');
    }
  }
  return aliases;
}

/// VRM 0.x/1.0 humanBones metadata resolved through the original glTF node
/// index to normalized path table. Node indices are not runtime joint indices.
Map<String, String> vrmBones(
  Map<String, dynamic> extension,
  Map<int, String> paths,
) {
  final bones = extension['humanoid']['humanBones'];
  final result = <String, String>{};
  for (final dynamic e
      in bones is List
          ? bones
          : (bones as Map).entries.map(
              (e) => {'bone': e.key, ...e.value as Map},
            )) {
    final String name = e['bone'];
    var key =
        const {
          'spine': 'spine0',
          'chest': 'spine1',
          'upperChest': 'spine2',
        }[name] ??
        name;
    for (final s in _sides) {
      for (final finger in ['Thumb', 'Index', 'Middle', 'Ring', 'Little']) {
        if (!name.startsWith('$s$finger')) continue;
        final part = name.substring(s.length + finger.length);
        final number =
            (finger == 'Thumb' && bones is! List
                    ? ['Metacarpal', 'Proximal', 'Distal']
                    : ['Proximal', 'Intermediate', 'Distal'])
                .indexOf(part) +
            1;
        if (number > 0) {
          key = '${s}Hand${finger == 'Little' ? 'Pinky' : finger}$number';
        }
      }
    }
    if (result.containsKey(key) || !paths.containsKey(e['node'])) {
      throw ArgumentError('invalid VRM $name');
    }
    result[key] = paths[e['node']]!;
  }
  return result;
}

final class HumanoidSkeleton {
  HumanoidSkeleton._(
    this.rig,
    this.family,
    this.basis,
    this.roles,
    this.confidence,
    this.calibration,
    this.effectors,
    this.warnings,
  );
  static const version = 1;
  final SkeletonDefinition rig;
  final RigFamily family;

  /// Model to canonical basis.
  final Rotation basis;
  final Map<String, int> roles;
  final Map<String, double> confidence;
  final Map<String, Rotation> calibration;
  final Map<String, (String, V3)> effectors;
  final List<String> warnings;
  factory HumanoidSkeleton.resolve(
    SkeletonDefinition rig,
    RigFamily family, {
    Rotation basis = Rotation.identity,
    Map<String, String> overrides = const {},
    Map<String, List<String>> chains = const {},
    Map<String, Rotation> calibration = const {},
    Map<String, (String, V3)> effectors = const {},
  }) {
    final aliases = _aliases(family),
        map = <String, int>{},
        quality = <String, double>{},
        issues = <String>[];
    // Quinn exports processed through Mixamo retain UE corrective helpers
    // but rename primary limbs. Detect this hybrid by both families of names.
    if (family == RigFamily.ue5 &&
        rig.joints.any((j) => j.name == 'Hips') &&
        rig.joints.any((j) => j.name == 'lowerarm_twist_02_l')) {
      aliases.addAll(_aliases(RigFamily.mixamo));
      aliases.addAll({
        'Spine3': 'spine3',
        'Spine4': 'spine4',
        'Neck1': 'neck1',
      });
      issues.add('UE5 with Mixamo primary labels');
    }
    void assign(String role, int index, double confidence) {
      if (map.containsKey(role) || map.containsValue(index)) {
        throw ArgumentError(
          'ambiguous $role at ${rig.joints[index].path}, supply explicit paths',
        );
      }
      map[role] = index;
      quality[role] = confidence;
    }

    for (final e in overrides.entries) {
      assign(e.key, _joint(rig, e.value), 1);
    }
    for (final j in rig.joints) {
      final name = j.name.split(':').last;
      final role = aliases[name];
      if (role != null && !overrides.containsKey(role)) {
        assign(role, j.index, name == j.name ? 1 : .98);
      }
    }
    void parent(String parent, String child) {
      if (!map.containsKey(child) || !map.containsKey(parent)) return;
      int i = rig.joints[map[child]!].parent;
      // Blender's deform-only hierarchy omits control parents. Allow
      // independent roots only at the shoulder and limb attachments.
      if (family == RigFamily.rigify &&
          i < 0 &&
          ['UpperArm', 'UpperLeg', 'Shoulder'].any(child.endsWith)) {
        return;
      }
      while (i >= 0 && i != map[parent]) {
        i = rig.joints[i].parent;
      }
      if (i < 0) throw ArgumentError('$child must descend from $parent');
    }

    void chain(List<String> labels) {
      String? previous;
      for (final role in labels.where(map.containsKey)) {
        if (previous != null) parent(previous, role);
        previous = role;
      }
    }

    for (final e in chains.entries) {
      for (var i = 0; i < e.value.length; i++) {
        assign('${e.key}$i', _joint(rig, e.value[i]), 1);
      }
      chain([for (var i = 0; i < e.value.length; i++) '${e.key}$i']);
    }
    if (map.isEmpty ||
        (family != RigFamily.generic && !map.containsKey('hips'))) {
      throw ArgumentError(
        'unresolved pelvis or empty mapping, specify overrides',
      );
    }
    final rest = PoseBuffer(rig);
    for (final i in map.values) {
      rest.frame(i);
    }
    chain([
      'hips',
      ...(map.keys.where((s) => s.startsWith('spine')).toList()..sort()),
      'neck',
      'neck1',
      'head',
    ]);
    for (final side in _sides) {
      chain([
        'hips',
        '${side}UpperLeg',
        '${side}LowerLeg',
        '${side}Foot',
        '${side}Toes',
      ]);
      chain([
        'hips',
        'spine0',
        '${side}Shoulder',
        '${side}UpperArm',
        '${side}LowerArm',
        '${side}Hand',
      ]);
      for (final part in ['LowerLeg', 'LowerArm']) {
        if (!map.containsKey('$side$part') && family != RigFamily.generic) {
          issues.add('map $side$part by path to enable IK');
        }
        if ([RigFamily.ue4, RigFamily.ue5, RigFamily.rigify].contains(family) &&
            !map.containsKey('$side${part}Twist')) {
          issues.add('missing optional $side${part}Twist');
        }
      }
    }
    for (final e in effectors.entries) {
      if (!map.containsKey(e.value.$1) || map.containsKey(e.key)) {
        throw ArgumentError('bad virtual joint ${e.key}');
      }
    }
    if (!map.keys.toSet().containsAll(calibration.keys)) {
      throw ArgumentError('unknown calibration joint');
    }
    return HumanoidSkeleton._(
      rig,
      family,
      basis.unit,
      Map.unmodifiable(map),
      Map.unmodifiable(quality),
      Map.unmodifiable(calibration),
      Map.unmodifiable(effectors),
      List.unmodifiable(issues),
    );
  }
  int operator [](String role) =>
      roles[role] ?? (throw ArgumentError('unmapped $role'));
  bool supports(Iterable<String> required) => required.every(roles.containsKey);
  List<int> limb(String side, {bool arm = false}) {
    final keys = arm
        ? ['UpperArm', 'LowerArm', 'Hand']
        : ['UpperLeg', 'LowerLeg', 'Foot'];
    return keys.map((p) => this['$side$p']).toList();
  }

  PoseBuffer reference() {
    final p = PoseBuffer(rig);
    for (final e in calibration.entries) {
      p.orient(this[e.key], e.value);
    }
    return p;
  }

  Placement landmark(String role, PoseBuffer pose) {
    final e = effectors[role];
    return e == null
        ? pose.frame(this[role])
        : pose.frame(this[e.$1]) * Placement(e.$2);
  }

  GraphData report() {
    final rest = reference();
    return {
      'profile': family.name,
      'version': version,
      'rig': rig.fingerprint,
      'basis': basis.xyzw,
      'paths': {for (final e in roles.entries) e.key: rig.joints[e.value].path},
      'confidence': confidence,
      'warnings': warnings,
      'rest': {
        for (final k in [...roles.keys, ...effectors.keys])
          k: basis.rotate(landmark(k, rest).position).xyz,
      },
      'calibration': {for (final e in calibration.entries) e.key: e.value.xyzw},
      'capabilities': {
        for (final s in _sides)
          for (final a in [true, false])
            '$s${a ? 'Arm' : 'Leg'}IK': supports(
              (a
                      ? ['UpperArm', 'LowerArm', 'Hand']
                      : ['UpperLeg', 'LowerLeg', 'Foot'])
                  .map((k) => '$s$k'),
            ),
      },
    };
  }
}
