/// Minimal portable rig profiles and naming data for Epic B import.
///
/// A [RigProfile] maps source bone base names to canonical semantic runtime
/// joint ids. Profiles are pure data and portable: this library imports no IO
/// or authoring code so it can be used from the runtime skeleton layer.
///
/// Resolution order is owned by the importer: exact full path first, explicit
/// alias/override second, profile mapping third. This file only implements the
/// third step: namespace stripping (`mixamorig:`, `mixamorig1:`, ...) followed
/// by exact alias matching. Case or separator variants are reported as
/// uncertain candidates with a lower confidence so callers require an authored
/// override instead of guessing.
library;

/// One canonical joint rule inside a [RigProfile].
final class RigJointRule {
  const RigJointRule({
    required this.id,
    required this.name,
    required this.parentId,
    required this.aliases,
    this.required = false,
    this.tags = const <String>[],
  });

  /// Canonical runtime joint id (for example `leftUpperArm`).
  final String id;

  /// Canonical runtime display name (for example `LeftUpperArm`).
  final String name;

  /// Canonical parent id, or `null` for a profile root joint.
  final String? parentId;

  /// Source base names accepted for this joint (for example Mixamo `LeftArm`).
  final List<String> aliases;

  /// Whether a skeleton normalized with this profile must provide the joint.
  final bool required;

  /// Semantic tags attached to the canonical runtime joint.
  final List<String> tags;
}

/// How a raw source name matched a profile joint.
enum ProfileMatchKind {
  /// Exact base-name match without namespace stripping.
  exact,

  /// Exact base-name match after stripping a namespace prefix (`mixamorig:`).
  namespaceStripped,

  /// Case/separator-insensitive candidate; callers require an authored map.
  uncertain,
}

/// Result of matching one source display name against a [RigProfile].
final class ProfileNameMatch {
  const ProfileNameMatch({
    required this.rule,
    required this.kind,
    required this.confidence,
    required this.baseName,
    required this.strippedNamespace,
  });

  final RigJointRule rule;
  final ProfileMatchKind kind;

  /// Match confidence in `0..1`. Exact profile aliases are `1`, namespace
  /// stripped aliases `0.98`; uncertain candidates are below the authored-map
  /// threshold at `0.7`.
  final double confidence;

  /// Source name after namespace stripping.
  final String baseName;

  /// Whether a namespace prefix was removed.
  final bool strippedNamespace;
}

/// Immutable rig profile: canonical joints, parent rules and source aliases.
final class RigProfile {
  const RigProfile({required this.name, required this.joints});

  final String name;
  final List<RigJointRule> joints;

  RigJointRule? byId(String id) {
    for (final rule in joints) {
      if (rule.id == id) return rule;
    }
    return null;
  }

  /// Whether [id] is a required joint of this profile.
  bool isRequired(String id) => byId(id)?.required ?? false;

  /// Canonical display path built from canonical names (`Hips/Spine/Spine1`).
  String canonicalDisplayPath(String id) {
    final rule = byId(id);
    if (rule == null) return id;
    final segments = <String>[rule.name];
    var parent = rule.parentId;
    var guard = 0;
    while (parent != null && guard < joints.length) {
      final parentRule = byId(parent);
      if (parentRule == null) break;
      segments.add(parentRule.name);
      parent = parentRule.parentId;
      guard++;
    }
    return segments.reversed.join('/');
  }

  /// Exact profile match for [rawSourceName], ignoring namespace prefixes.
  ///
  /// Returns `null` when no exact alias matches. Use [matchUncertain] for
  /// lower-confidence case/separator candidates.
  ProfileNameMatch? matchName(String rawSourceName) {
    final stripped = stripSourceNamespace(rawSourceName);
    final strippedNamespace = stripped != rawSourceName;
    final base = stripped;
    final exact = _exactRule(base);
    if (exact != null) {
      return ProfileNameMatch(
        rule: exact,
        kind: strippedNamespace
            ? ProfileMatchKind.namespaceStripped
            : ProfileMatchKind.exact,
        confidence: strippedNamespace ? 0.98 : 1.0,
        baseName: base,
        strippedNamespace: strippedNamespace,
      );
    }
    return null;
  }

  /// Case/separator-insensitive candidate for [rawSourceName], if any.
  ///
  /// Such a match is never applied automatically: callers report it as an
  /// uncertain correspondence that requires an authored explicit mapping.
  ProfileNameMatch? matchUncertain(String rawSourceName) {
    final base = stripSourceNamespace(rawSourceName);
    final normalized = normalizeProfileName(base);
    if (normalized.isEmpty) return null;
    RigJointRule? found;
    for (final rule in joints) {
      if (normalizeProfileName(rule.name) == normalized ||
          normalizeProfileName(rule.id) == normalized) {
        if (found != null && found.id != rule.id) return null;
        found = rule;
        continue;
      }
      for (final alias in rule.aliases) {
        if (normalizeProfileName(alias) == normalized) {
          if (found != null && found.id != rule.id) return null;
          found = rule;
        }
      }
    }
    if (found == null) return null;
    return ProfileNameMatch(
      rule: found,
      kind: ProfileMatchKind.uncertain,
      confidence: 0.7,
      baseName: base,
      strippedNamespace: base != rawSourceName,
    );
  }

  RigJointRule? _exactRule(String baseName) {
    if (baseName.isEmpty) return null;
    for (final rule in joints) {
      if (rule.id == baseName || rule.name == baseName) return rule;
      for (final alias in rule.aliases) {
        if (alias == baseName) return rule;
      }
    }
    return null;
  }

  static RigProfile? byName(String name) {
    final key = name.trim().toLowerCase();
    if (key == mixamoProfile.name) return mixamoProfile;
    if (key == genericProfile.name) return genericProfile;
    return null;
  }

  static List<String> get builtInNames => const <String>['mixamo', 'generic'];
}

/// Removes leading namespace segments (`mixamorig:`, `mixamorig1:`, ...).
String stripSourceNamespace(String name) {
  var current = name;
  while (true) {
    final colon = current.indexOf(':');
    if (colon <= 0) break;
    final prefix = current.substring(0, colon);
    if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(prefix)) break;
    final rest = current.substring(colon + 1);
    if (rest.isEmpty) break;
    current = rest;
  }
  return current;
}

/// Conservative normalization used only for uncertain candidate detection.
String normalizeProfileName(String name) {
  final buffer = StringBuffer();
  for (final code in name.toLowerCase().codeUnits) {
    final char = String.fromCharCode(code);
    if (char == '_' || char == '-' || char == ' ' || char == '.') continue;
    buffer.write(char);
  }
  return buffer.toString();
}

const List<String> _leftFingerAliases = <String>[
  'Thumb',
  'Index',
  'Middle',
  'Ring',
  'Pinky',
];

List<RigJointRule> _mixamoJoints() {
  const sideTags = <String>['humanoid'];
  final rules = <RigJointRule>[
    const RigJointRule(
      id: 'hips',
      name: 'Hips',
      parentId: null,
      aliases: <String>['Hips'],
      required: true,
      tags: <String>['humanoid', 'root'],
    ),
    const RigJointRule(
      id: 'spine',
      name: 'Spine',
      parentId: 'hips',
      aliases: <String>['Spine'],
      required: true,
      tags: sideTags,
    ),
    const RigJointRule(
      id: 'spine1',
      name: 'Spine1',
      parentId: 'spine',
      aliases: <String>['Spine1'],
      required: true,
      tags: sideTags,
    ),
    const RigJointRule(
      id: 'spine2',
      name: 'Spine2',
      parentId: 'spine1',
      aliases: <String>['Spine2'],
      required: true,
      tags: sideTags,
    ),
    const RigJointRule(
      id: 'neck',
      name: 'Neck',
      parentId: 'spine2',
      aliases: <String>['Neck'],
      required: true,
      tags: sideTags,
    ),
    const RigJointRule(
      id: 'head',
      name: 'Head',
      parentId: 'neck',
      aliases: <String>['Head'],
      required: true,
      tags: sideTags,
    ),
    const RigJointRule(
      id: 'headTopEnd',
      name: 'HeadTopEnd',
      parentId: 'head',
      aliases: <String>['HeadTop_End', 'HeadTopEnd'],
      tags: <String>['humanoid', 'tip'],
    ),
  ];
  for (final side in <String>['left', 'right']) {
    final cap = side == 'left' ? 'Left' : 'Right';
    final sideTag = 'side:$side';
    rules.addAll(<RigJointRule>[
      RigJointRule(
        id: '${side}Shoulder',
        name: '${cap}Shoulder',
        parentId: 'spine2',
        aliases: <String>['${cap}Shoulder'],
        required: true,
        tags: <String>['humanoid', 'limb:arm', sideTag],
      ),
      RigJointRule(
        id: '${side}UpperArm',
        name: '${cap}UpperArm',
        parentId: '${side}Shoulder',
        aliases: <String>['${cap}Arm'],
        required: true,
        tags: <String>['humanoid', 'limb:arm', sideTag],
      ),
      RigJointRule(
        id: '${side}LowerArm',
        name: '${cap}LowerArm',
        parentId: '${side}UpperArm',
        aliases: <String>['${cap}ForeArm'],
        required: true,
        tags: <String>['humanoid', 'limb:arm', sideTag],
      ),
      RigJointRule(
        id: '${side}Hand',
        name: '${cap}Hand',
        parentId: '${side}LowerArm',
        aliases: <String>['${cap}Hand'],
        required: true,
        tags: <String>['humanoid', 'limb:arm', 'tip', sideTag],
      ),
    ]);
    for (final finger in _leftFingerAliases) {
      var parent = '${side}Hand';
      for (var segment = 1; segment <= 3; segment++) {
        final id = '${side}Hand$finger$segment';
        rules.add(
          RigJointRule(
            id: id,
            name: '${cap}Hand$finger$segment',
            parentId: parent,
            aliases: <String>['${cap}Hand$finger$segment'],
            tags: <String>['humanoid', 'limb:finger', sideTag],
          ),
        );
        parent = id;
      }
    }
    rules.addAll(<RigJointRule>[
      RigJointRule(
        id: '${side}UpperLeg',
        name: '${cap}UpperLeg',
        parentId: 'hips',
        aliases: <String>['${cap}UpLeg'],
        required: true,
        tags: <String>['humanoid', 'limb:leg', sideTag],
      ),
      RigJointRule(
        id: '${side}LowerLeg',
        name: '${cap}LowerLeg',
        parentId: '${side}UpperLeg',
        aliases: <String>['${cap}Leg'],
        required: true,
        tags: <String>['humanoid', 'limb:leg', sideTag],
      ),
      RigJointRule(
        id: '${side}Foot',
        name: '${cap}Foot',
        parentId: '${side}LowerLeg',
        aliases: <String>['${cap}Foot'],
        required: true,
        tags: <String>['humanoid', 'limb:leg', 'tip', sideTag],
      ),
      RigJointRule(
        id: '${side}ToeBase',
        name: '${cap}ToeBase',
        parentId: '${side}Foot',
        aliases: <String>['${cap}ToeBase'],
        tags: <String>['humanoid', 'limb:leg', 'tip', sideTag],
      ),
      RigJointRule(
        id: '${side}ToeEnd',
        name: '${cap}ToeEnd',
        parentId: '${side}ToeBase',
        aliases: <String>['${cap}Toe_End', '${cap}ToeEnd'],
        tags: <String>['humanoid', 'limb:leg', 'tip', sideTag],
      ),
    ]);
  }
  return List<RigJointRule>.unmodifiable(rules);
}

/// Minimal Mixamo humanoid naming profile for Epic B.
final RigProfile mixamoProfile = RigProfile(
  name: 'mixamo',
  joints: _mixamoJoints(),
);

/// Pass-through profile: no semantic mapping or required bones.
final RigProfile genericProfile = const RigProfile(
  name: 'generic',
  joints: <RigJointRule>[],
);
