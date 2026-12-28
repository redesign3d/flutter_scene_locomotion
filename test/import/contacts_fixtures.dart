/// Authored, redistributable contact-detection fixtures.
///
/// Every fixture constructs a canonical runtime [SkeletonDefinition] and a
/// [MotionClip] whose root/feet tracks are sampled from independent analytic
/// world-space trajectories. Ground-truth stance intervals, touchdown/toe-off
/// edges, stride and load counts come from those analytic labels, not from the
/// production detector.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/src/animation/motion_clip.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

/// One authored ground-truth stance interval for a side.
final class GroundTruthContact {
  const GroundTruthContact({
    required this.fullStart,
    required this.fullEnd,
    required this.clippedStart,
    required this.clippedEnd,
  });

  final double fullStart;
  final double fullEnd;
  final double clippedStart;
  final double clippedEnd;
}

/// Independently labelled fixture used by contact detector tests.
final class GaitFixture {
  const GaitFixture({
    required this.id,
    required this.description,
    required this.skeleton,
    required this.clip,
    required this.fps,
    required this.duration,
    required this.leftContacts,
    required this.rightContacts,
    required this.leftTouchdowns,
    required this.rightTouchdowns,
    required this.leftToeOffs,
    required this.rightToeOffs,
    required this.expectedStrideMetres,
    required this.expectedCycleLengthsLeft,
    required this.expectedCycleLengthsRight,
    required this.doubleSupportCenters,
    required this.flightCenters,
    required this.expectedSideOrder,
    this.speed,
    this.positionScale = 1,
    this.flatSupportOffsetSeconds = 0,
  });

  final String id;
  final String description;
  final SkeletonDefinition skeleton;
  final MotionClip clip;
  final double fps;
  final double duration;
  final List<GroundTruthContact> leftContacts;
  final List<GroundTruthContact> rightContacts;
  final List<double> leftTouchdowns;
  final List<double> rightTouchdowns;
  final List<double> leftToeOffs;
  final List<double> rightToeOffs;
  final double? expectedStrideMetres;
  final List<double> expectedCycleLengthsLeft;
  final List<double> expectedCycleLengthsRight;
  final List<double> doubleSupportCenters;
  final List<double> flightCenters;

  /// Expected alternating touchdown side labels in chronological order.
  final List<String> expectedSideOrder;
  final double? speed;
  final double positionScale;

  /// Expected offset from touchdown to flat support onset when heel and toe
  /// strike non-coincidentally (zero for the generic gait fixtures).
  final double flatSupportOffsetSeconds;
}

typedef _WorldPos = ({double x, double y, double z});

/// Public world-space foot-joint trajectory callback used by probe clips.
typedef ContactsWorldPosition = ({double x, double y, double z});

const double _hipsHeight = 0.95;

/// Shared eight-joint rig: root -> hips -> (foot -> heel, toe) per side.
///
/// [positionScale] scales every rest translation so fixtures can be authored
/// in non-metre clip units and normalised with
/// `ContactDetectionSettings.suppliedScaleMetresPerUnit`.
SkeletonDefinition contactsSkeleton({double positionScale = 1}) {
  List<double> v(double x, double y, double z) => <double>[
    x * positionScale,
    y * positionScale,
    z * positionScale,
  ];
  return SkeletonDefinition.build(
    joints: <SkeletonJointInput>[
      SkeletonJointInput(
        id: 'root',
        name: 'Root',
        path: 'Root',
        restTranslation: v(0, 0, 0),
        restRotation: const <double>[0, 0, 0, 1],
        restScale: const <double>[1, 1, 1],
        tags: const <String>['root'],
      ),
      SkeletonJointInput(
        id: 'hips',
        name: 'Hips',
        path: 'Root/Hips',
        parentId: 'root',
        restTranslation: v(0, _hipsHeight, 0),
        restRotation: const <double>[0, 0, 0, 1],
        restScale: const <double>[1, 1, 1],
        tags: const <String>['hips'],
      ),
      SkeletonJointInput(
        id: 'leftFoot',
        name: 'LeftFoot',
        path: 'Root/Hips/LeftFoot',
        parentId: 'hips',
        restTranslation: v(-0.1, -_hipsHeight, 0),
        restRotation: const <double>[0, 0, 0, 1],
        restScale: const <double>[1, 1, 1],
        tags: const <String>['left', 'foot'],
      ),
      SkeletonJointInput(
        id: 'leftHeel',
        name: 'LeftHeel',
        path: 'Root/Hips/LeftFoot/LeftHeel',
        parentId: 'leftFoot',
        restTranslation: v(0, 0, 0.05),
        restRotation: const <double>[0, 0, 0, 1],
        restScale: const <double>[1, 1, 1],
        tags: const <String>['left', 'heel'],
      ),
      SkeletonJointInput(
        id: 'leftToe',
        name: 'LeftToe',
        path: 'Root/Hips/LeftFoot/LeftToe',
        parentId: 'leftFoot',
        restTranslation: v(0, 0, -0.12),
        restRotation: const <double>[0, 0, 0, 1],
        restScale: const <double>[1, 1, 1],
        tags: const <String>['left', 'toe'],
      ),
      SkeletonJointInput(
        id: 'rightFoot',
        name: 'RightFoot',
        path: 'Root/Hips/RightFoot',
        parentId: 'hips',
        restTranslation: v(0.1, -_hipsHeight, 0),
        restRotation: const <double>[0, 0, 0, 1],
        restScale: const <double>[1, 1, 1],
        tags: const <String>['right', 'foot'],
      ),
      SkeletonJointInput(
        id: 'rightHeel',
        name: 'RightHeel',
        path: 'Root/Hips/RightFoot/RightHeel',
        parentId: 'rightFoot',
        restTranslation: v(0, 0, 0.05),
        restRotation: const <double>[0, 0, 0, 1],
        restScale: const <double>[1, 1, 1],
        tags: const <String>['right', 'heel'],
      ),
      SkeletonJointInput(
        id: 'rightToe',
        name: 'RightToe',
        path: 'Root/Hips/RightFoot/RightToe',
        parentId: 'rightFoot',
        restTranslation: v(0, 0, -0.12),
        restRotation: const <double>[0, 0, 0, 1],
        restScale: const <double>[1, 1, 1],
        tags: const <String>['right', 'toe'],
      ),
    ],
  );
}

double _smoothstep(double u) => u * u * (3 - 2 * u);

List<double> _keyTimes(double duration, double fps) {
  final frames = (duration * fps).round();
  final times = <double>[];
  for (var i = 0; i <= frames; i++) {
    times.add(i / fps);
  }
  return times;
}

/// Builds a clip from explicit world-space landmark trajectories. Used by
/// threshold probes and the heel/toe flat-support fixture.
MotionClip buildContactProbeClip({
  required String id,
  required double duration,
  double fps = 60,
  ContactsWorldPosition Function(double t)? rootWorld,
  ContactsWorldPosition Function(double t)? hipsWorld,
  required ContactsWorldPosition Function(double t) leftFootWorld,
  required ContactsWorldPosition Function(double t) rightFootWorld,
  ContactsWorldPosition Function(double t)? leftHeelWorld,
  ContactsWorldPosition Function(double t)? leftToeWorld,
  ContactsWorldPosition Function(double t)? rightHeelWorld,
  ContactsWorldPosition Function(double t)? rightToeWorld,
  Map<String, Object?> metadata = const <String, Object?>{
    'fixture': 'probe',
    'authored': true,
  },
}) {
  return _buildClip(
    id: id,
    skeleton: contactsSkeleton(),
    duration: duration,
    fps: fps,
    rootWorld: rootWorld ?? (t) => (x: 0, y: 0, z: 0),
    hipsWorld: hipsWorld,
    leftFootWorld: leftFootWorld,
    rightFootWorld: rightFootWorld,
    leftHeelWorld: leftHeelWorld,
    leftToeWorld: leftToeWorld,
    rightHeelWorld: rightHeelWorld,
    rightToeWorld: rightToeWorld,
    metadata: metadata,
  );
}

MotionClip _buildClip({
  required String id,
  required SkeletonDefinition skeleton,
  required double duration,
  required double fps,
  required _WorldPos Function(double t) rootWorld,
  _WorldPos Function(double t)? hipsWorld,
  required _WorldPos Function(double t) leftFootWorld,
  required _WorldPos Function(double t) rightFootWorld,
  _WorldPos Function(double t)? leftHeelWorld,
  _WorldPos Function(double t)? leftToeWorld,
  _WorldPos Function(double t)? rightHeelWorld,
  _WorldPos Function(double t)? rightToeWorld,
  double positionScale = 1,
  Map<String, Object?> metadata = const <String, Object?>{},
}) {
  final times = _keyTimes(duration, fps);
  final count = times.length;
  final rootIndex = skeleton.indexOfId('root')!;
  final hipsIndex = skeleton.indexOfId('hips')!;
  final leftFootIndex = skeleton.indexOfId('leftFoot')!;
  final rightFootIndex = skeleton.indexOfId('rightFoot')!;
  final jointValues = <int, Float64List>{
    rootIndex: Float64List(count * 3),
    leftFootIndex: Float64List(count * 3),
    rightFootIndex: Float64List(count * 3),
  };
  final hipsValues = hipsWorld == null ? null : Float64List(count * 3);
  if (hipsValues != null) jointValues[hipsIndex] = hipsValues;
  final heelToe = <int, ({_WorldPos Function(double t) world, int parent})>{}
    ..addEntries(
      <MapEntry<int, ({_WorldPos Function(double t) world, int parent})>>[
        if (leftHeelWorld != null)
          MapEntry(skeleton.indexOfId('leftHeel')!, (
            world: leftHeelWorld,
            parent: leftFootIndex,
          )),
        if (leftToeWorld != null)
          MapEntry(skeleton.indexOfId('leftToe')!, (
            world: leftToeWorld,
            parent: leftFootIndex,
          )),
        if (rightHeelWorld != null)
          MapEntry(skeleton.indexOfId('rightHeel')!, (
            world: rightHeelWorld,
            parent: rightFootIndex,
          )),
        if (rightToeWorld != null)
          MapEntry(skeleton.indexOfId('rightToe')!, (
            world: rightToeWorld,
            parent: rightFootIndex,
          )),
      ],
    );
  for (final joint in heelToe.keys) {
    jointValues[joint] = Float64List(count * 3);
  }
  for (var i = 0; i < count; i++) {
    final t = times[i];
    final root = rootWorld(t);
    final hips =
        hipsWorld?.call(t) ?? (x: root.x, y: root.y + _hipsHeight, z: root.z);
    final left = leftFootWorld(t);
    final right = rightFootWorld(t);
    void writeLocal(int joint, double localX, double localY, double localZ) {
      final values = jointValues[joint]!;
      values[i * 3] = localX * positionScale;
      values[i * 3 + 1] = localY * positionScale;
      values[i * 3 + 2] = localZ * positionScale;
    }

    writeLocal(rootIndex, root.x, root.y, root.z);
    if (hipsValues != null) {
      writeLocal(hipsIndex, hips.x - root.x, hips.y - root.y, hips.z - root.z);
    }
    writeLocal(
      leftFootIndex,
      left.x - hips.x,
      left.y - hips.y,
      left.z - hips.z,
    );
    writeLocal(
      rightFootIndex,
      right.x - hips.x,
      right.y - hips.y,
      right.z - hips.z,
    );
    for (final entry in heelToe.entries) {
      final world = entry.value.world(t);
      final parentWorld = entry.value.parent == leftFootIndex ? left : right;
      writeLocal(
        entry.key,
        world.x - parentWorld.x,
        world.y - parentWorld.y,
        world.z - parentWorld.z,
      );
    }
  }

  final tracks = <MotionTrack>[
    for (final entry in jointValues.entries)
      MotionTrack(
        jointIndex: entry.key,
        channel: MotionChannel.translation,
        interpolation: MotionInterpolation.linear,
        times: Float64List.fromList(times),
        values: entry.value,
      ),
  ]..sort((a, b) => a.jointIndex.compareTo(b.jointIndex));

  return MotionClip(
    id: id,
    skeletonFingerprint: skeleton.fingerprint,
    duration: duration,
    tracks: tracks,
    metadata: metadata,
  );
}

List<GroundTruthContact> _uniformContacts(
  double duration,
  double cyclePeriod,
  double phase,
  double stanceFraction,
) {
  final contacts = <GroundTruthContact>[];
  final stance = stanceFraction * cyclePeriod;
  final maxCycle = (duration / cyclePeriod).ceil() + 2;
  for (var k = -2; k <= maxCycle; k++) {
    final tLand = (k - phase) * cyclePeriod;
    final tOff = tLand + stance;
    final clippedStart = math.max(0.0, tLand);
    final clippedEnd = math.min(duration, tOff);
    if (clippedEnd - clippedStart > 1e-9) {
      contacts.add(
        GroundTruthContact(
          fullStart: tLand,
          fullEnd: tOff,
          clippedStart: clippedStart,
          clippedEnd: clippedEnd,
        ),
      );
    }
  }
  contacts.sort((a, b) => a.clippedStart.compareTo(b.clippedStart));
  return contacts;
}

List<GroundTruthContact> _scheduledContacts(
  List<({double start, double end})> schedule,
  double duration,
) {
  final contacts = <GroundTruthContact>[];
  for (final interval in schedule) {
    if (interval.end <= 0 || interval.start >= duration) continue;
    final clippedStart = math.max(0.0, interval.start);
    final clippedEnd = math.min(duration, interval.end);
    if (clippedEnd - clippedStart > 1e-9) {
      contacts.add(
        GroundTruthContact(
          fullStart: interval.start,
          fullEnd: interval.end,
          clippedStart: clippedStart,
          clippedEnd: clippedEnd,
        ),
      );
    }
  }
  contacts.sort((a, b) => a.clippedStart.compareTo(b.clippedStart));
  return contacts;
}

List<double> _internalStarts(
  List<GroundTruthContact> contacts,
  double duration,
) {
  final starts = <double>[
    for (final contact in contacts)
      if (contact.fullStart >= -1e-9 && contact.fullStart < duration - 1e-9)
        contact.fullStart < 0 ? 0.0 : contact.fullStart,
  ]..sort();
  return starts;
}

List<double> _internalEnds(List<GroundTruthContact> contacts, double duration) {
  final ends = <double>[
    for (final contact in contacts)
      if (contact.fullEnd > 1e-9 && contact.fullEnd <= duration + 1e-9)
        math.min(contact.fullEnd, duration),
  ]..sort();
  return ends;
}

List<double> _deltas(List<double> times) => <double>[
  for (var i = 1; i < times.length; i++) times[i] - times[i - 1],
];

List<double> _overlapCenters(
  List<GroundTruthContact> left,
  List<GroundTruthContact> right,
) {
  final centers = <double>[];
  for (final a in left) {
    for (final b in right) {
      final start = math.max(a.clippedStart, b.clippedStart);
      final end = math.min(a.clippedEnd, b.clippedEnd);
      if (end - start > 1e-6) centers.add((start + end) / 2);
    }
  }
  centers.sort();
  return centers;
}

List<double> _flightCenters(
  List<GroundTruthContact> left,
  List<GroundTruthContact> right,
  double duration,
) {
  final intervals = <({double start, double end})>[
    for (final c in left) (start: c.clippedStart, end: c.clippedEnd),
    for (final c in right) (start: c.clippedStart, end: c.clippedEnd),
  ]..sort((a, b) => a.start.compareTo(b.start));
  final merged = <({double start, double end})>[];
  for (final interval in intervals) {
    if (merged.isNotEmpty && interval.start <= merged.last.end + 1e-9) {
      final previous = merged.removeLast();
      merged.add((
        start: previous.start,
        end: math.max(previous.end, interval.end),
      ));
    } else {
      merged.add(interval);
    }
  }
  final centers = <double>[];
  var cursor = 0.0;
  for (final interval in merged) {
    if (interval.start - cursor > 1e-3) {
      centers.add((cursor + interval.start) / 2);
    }
    if (interval.end > cursor) cursor = interval.end;
  }
  if (duration - cursor > 1e-3) {
    centers.add((cursor + duration) / 2);
  }
  return centers;
}

List<String> _sideOrder(
  List<double> leftTouchdowns,
  List<double> rightTouchdowns,
) {
  final combined =
      <({double time, String side})>[
        for (final t in leftTouchdowns) (time: t, side: 'left'),
        for (final t in rightTouchdowns) (time: t, side: 'right'),
      ]..sort((a, b) {
        final byTime = a.time.compareTo(b.time);
        if (byTime != 0) return byTime;
        return a.side.compareTo(b.side);
      });
  return <String>[for (final entry in combined) entry.side];
}

GaitFixture _uniformGait({
  required String id,
  required String description,
  required double duration,
  double fps = 60,
  required double speed,
  double direction = -1,
  required double cyclePeriod,
  required double leftPhase,
  required double rightPhase,
  double leftStanceFraction = 0.6,
  double rightStanceFraction = 0.6,
  double lift = 0.15,
  double stanceHeight = 0,
  double positionScale = 1,
  bool inPlace = false,
  bool moveHips = false,
  double inPlaceSwingForward = 0.08,
  double leftX = -0.1,
  double rightX = 0.1,
}) {
  final skeleton = contactsSkeleton(positionScale: positionScale);
  double rootZ(double t) => inPlace ? 0 : direction * speed * t;
  _WorldPos footAt(
    double t,
    double sideX,
    double phase,
    double stanceFraction,
  ) {
    final cyclePos = t / cyclePeriod + phase;
    final k = cyclePos.floor();
    final p = cyclePos - k;
    final tLand = (k - phase) * cyclePeriod;
    if (p < stanceFraction) {
      final z = inPlace ? 0.0 : rootZ(tLand);
      return (x: sideX, y: stanceHeight, z: z);
    }
    final u = (p - stanceFraction) / (1 - stanceFraction);
    final y = stanceHeight + lift * math.sin(math.pi * u);
    if (inPlace) {
      final z = inPlaceSwingForward * math.sin(math.pi * u) * -direction;
      return (x: sideX, y: y, z: z);
    }
    final z0 = rootZ(tLand);
    final z1 = rootZ(tLand + cyclePeriod);
    final z = z0 + (z1 - z0) * _smoothstep(u);
    return (x: sideX, y: y, z: z);
  }

  final rootWorld = moveHips
      ? (double t) => (x: 0.0, y: 0.0, z: 0.0)
      : (double t) => (x: 0.0, y: 0.0, z: rootZ(t));
  final hipsWorld = moveHips
      ? (double t) => (x: 0.0, y: _hipsHeight, z: rootZ(t))
      : null;
  final clip = _buildClip(
    id: id,
    skeleton: skeleton,
    duration: duration,
    fps: fps,
    rootWorld: rootWorld,
    hipsWorld: hipsWorld,
    leftFootWorld: (t) => footAt(t, leftX, leftPhase, leftStanceFraction),
    rightFootWorld: (t) => footAt(t, rightX, rightPhase, rightStanceFraction),
    positionScale: positionScale,
    metadata: <String, Object?>{
      'fixture': id,
      'sourceFps': fps,
      'authored': true,
    },
  );
  final leftContacts = _uniformContacts(
    duration,
    cyclePeriod,
    leftPhase,
    leftStanceFraction,
  );
  final rightContacts = _uniformContacts(
    duration,
    cyclePeriod,
    rightPhase,
    rightStanceFraction,
  );
  final leftTouchdowns = _internalStarts(leftContacts, duration);
  final rightTouchdowns = _internalStarts(rightContacts, duration);
  final leftToeOffs = _internalEnds(leftContacts, duration);
  final rightToeOffs = _internalEnds(rightContacts, duration);
  final leftCycles = _deltas(leftTouchdowns);
  final rightCycles = _deltas(rightTouchdowns);
  final allCycles = <double>[...leftCycles, ...rightCycles];
  final meanCycle = allCycles.isEmpty
      ? null
      : allCycles.reduce((a, b) => a + b) / allCycles.length;
  return GaitFixture(
    id: id,
    description: description,
    skeleton: skeleton,
    clip: clip,
    fps: fps,
    duration: duration,
    leftContacts: leftContacts,
    rightContacts: rightContacts,
    leftTouchdowns: leftTouchdowns,
    rightTouchdowns: rightTouchdowns,
    leftToeOffs: leftToeOffs,
    rightToeOffs: rightToeOffs,
    expectedStrideMetres: inPlace || meanCycle == null
        ? null
        : speed * meanCycle,
    expectedCycleLengthsLeft: leftCycles,
    expectedCycleLengthsRight: rightCycles,
    doubleSupportCenters: _overlapCenters(leftContacts, rightContacts),
    flightCenters: _flightCenters(leftContacts, rightContacts, duration),
    expectedSideOrder: _sideOrder(leftTouchdowns, rightTouchdowns),
    speed: speed,
    positionScale: positionScale,
  );
}

GaitFixture _scheduledGait({
  required String id,
  required String description,
  required double duration,
  double fps = 60,
  required double speed,
  double direction = -1,
  required List<({double start, double end})> leftSchedule,
  required List<({double start, double end})> rightSchedule,
  double lift = 0.15,
  double leftX = -0.1,
  double rightX = 0.1,
}) {
  final skeleton = contactsSkeleton();
  double rootZ(double t) => direction * speed * t;
  _WorldPos footAt(
    double t,
    double sideX,
    List<({double start, double end})> schedule,
  ) {
    final sorted = List<({double start, double end})>.of(schedule)
      ..sort((a, b) => a.start.compareTo(b.start));
    for (final interval in sorted) {
      if (t >= interval.start && t < interval.end) {
        return (x: sideX, y: 0, z: rootZ(interval.start));
      }
    }
    ({double start, double end})? previous;
    ({double start, double end})? next;
    for (final interval in sorted) {
      if (interval.end <= t) previous = interval;
      if (interval.start > t) {
        next = interval;
        break;
      }
    }
    if (previous == null || next == null) {
      throw StateError('Schedule must include virtual intervals around clip.');
    }
    final u = (t - previous.end) / (next.start - previous.end);
    final z0 = rootZ(previous.start);
    final z1 = rootZ(next.start);
    return (
      x: sideX,
      y: lift * math.sin(math.pi * u),
      z: z0 + (z1 - z0) * _smoothstep(u),
    );
  }

  final clip = _buildClip(
    id: id,
    skeleton: skeleton,
    duration: duration,
    fps: fps,
    rootWorld: (t) => (x: 0, y: 0, z: rootZ(t)),
    leftFootWorld: (t) => footAt(t, leftX, leftSchedule),
    rightFootWorld: (t) => footAt(t, rightX, rightSchedule),
    metadata: <String, Object?>{
      'fixture': id,
      'sourceFps': fps,
      'authored': true,
    },
  );
  final leftContacts = _scheduledContacts(leftSchedule, duration);
  final rightContacts = _scheduledContacts(rightSchedule, duration);
  final leftTouchdowns = _internalStarts(leftContacts, duration);
  final rightTouchdowns = _internalStarts(rightContacts, duration);
  final leftToeOffs = _internalEnds(leftContacts, duration);
  final rightToeOffs = _internalEnds(rightContacts, duration);
  final leftCycles = _deltas(leftTouchdowns);
  final rightCycles = _deltas(rightTouchdowns);
  final allCycles = <double>[...leftCycles, ...rightCycles];
  final meanCycle = allCycles.isEmpty
      ? null
      : allCycles.reduce((a, b) => a + b) / allCycles.length;
  return GaitFixture(
    id: id,
    description: description,
    skeleton: skeleton,
    clip: clip,
    fps: fps,
    duration: duration,
    leftContacts: leftContacts,
    rightContacts: rightContacts,
    leftTouchdowns: leftTouchdowns,
    rightTouchdowns: rightTouchdowns,
    leftToeOffs: leftToeOffs,
    rightToeOffs: rightToeOffs,
    expectedStrideMetres: meanCycle == null ? null : speed * meanCycle,
    expectedCycleLengthsLeft: leftCycles,
    expectedCycleLengthsRight: rightCycles,
    doubleSupportCenters: _overlapCenters(leftContacts, rightContacts),
    flightCenters: _flightCenters(leftContacts, rightContacts, duration),
    expectedSideOrder: _sideOrder(leftTouchdowns, rightTouchdowns),
    speed: speed,
  );
}

/// Normal forward walk: 3 cycles of 1.0 s at 1.4 m/s (stride 1.4 m),
/// 60% stance with double support.
GaitFixture buildWalkFixture() => _uniformGait(
  id: 'walk_forward',
  description: 'Forward walk 1.4 m/s, T=1.0 s, stance 0.60, lift 0.15 m',
  duration: 3.0,
  speed: 1.4,
  cyclePeriod: 1.0,
  leftPhase: 0.1,
  rightPhase: 0.6,
  leftStanceFraction: 0.6,
  rightStanceFraction: 0.6,
  lift: 0.15,
);

/// Forward run: 3 cycles of 0.8 s at 3.0 m/s (stride 2.4 m), 32% stance with
/// airborne gaps between steps.
GaitFixture buildRunFixture() => _uniformGait(
  id: 'run_forward',
  description: 'Forward run 3.0 m/s, T=0.8 s, stance 0.32, lift 0.25 m',
  duration: 2.4,
  speed: 3.0,
  cyclePeriod: 0.8,
  leftPhase: 0.15,
  rightPhase: 0.65,
  leftStanceFraction: 0.32,
  rightStanceFraction: 0.32,
  lift: 0.25,
);

/// Backward walk: 3 cycles of 1.2 s at 1.1 m/s (stride 1.32 m).
GaitFixture buildBackwardFixture() => _uniformGait(
  id: 'walk_backward',
  description: 'Backward walk 1.1 m/s, T=1.2 s, stance 0.62, lift 0.15 m',
  duration: 3.6,
  speed: 1.1,
  direction: 1,
  cyclePeriod: 1.2,
  leftPhase: 0.1,
  rightPhase: 0.55,
  leftStanceFraction: 0.62,
  rightStanceFraction: 0.62,
  lift: 0.15,
  leftX: 0.1,
  rightX: -0.1,
);

/// Shuffle: 4 quick cycles of 0.5 s at 0.6 m/s (stride 0.3 m), low lift.
GaitFixture buildShuffleFixture() => _uniformGait(
  id: 'shuffle_forward',
  description: 'Shuffle 0.6 m/s, T=0.5 s, stance 0.55, lift 0.12 m',
  duration: 2.0,
  speed: 0.6,
  cyclePeriod: 0.5,
  leftPhase: 0.12,
  rightPhase: 0.62,
  leftStanceFraction: 0.55,
  rightStanceFraction: 0.55,
  lift: 0.12,
);

/// Walk rephased so left stance straddles time zero (contact crosses zero).
GaitFixture buildRotatedWalkFixture() => _uniformGait(
  id: 'walk_rotated_start',
  description: 'Forward walk rephased with left contact crossing time zero',
  duration: 3.0,
  speed: 1.4,
  cyclePeriod: 1.0,
  leftPhase: 0.4,
  rightPhase: 0.9,
  leftStanceFraction: 0.6,
  rightStanceFraction: 0.6,
  lift: 0.15,
);

/// Walk with feet hovering at 0.042 m above an explicit ground plane, used to
/// exercise low-confidence flagging.
GaitFixture buildLowConfidenceFixture() => _uniformGait(
  id: 'walk_low_confidence',
  description: 'Forward walk hovering 0.042 m above ground (marginal height)',
  duration: 3.0,
  speed: 1.4,
  cyclePeriod: 1.0,
  leftPhase: 0.1,
  rightPhase: 0.6,
  leftStanceFraction: 0.6,
  rightStanceFraction: 0.6,
  lift: 0.15,
  stanceHeight: 0.042,
);

/// Walk-performing in-place clip: alternating steps with zero root travel.
GaitFixture buildInPlaceFixture() => _uniformGait(
  id: 'walk_in_place',
  description: 'In-place stepping gait with stationary root',
  duration: 3.0,
  speed: 1.4,
  cyclePeriod: 1.0,
  leftPhase: 0.1,
  rightPhase: 0.6,
  leftStanceFraction: 0.6,
  rightStanceFraction: 0.6,
  lift: 0.15,
  inPlace: true,
);

/// Walk whose horizontal travel is carried by the hips joint while the skeleton
/// root stays at the origin; auto motion-joint selection must fall back to hips.
GaitFixture buildHipsDrivenWalkFixture() => _uniformGait(
  id: 'walk_hips_motion',
  description: 'Forward walk with hip-carried travel and static root',
  duration: 3.0,
  speed: 1.4,
  cyclePeriod: 1.0,
  leftPhase: 0.1,
  rightPhase: 0.6,
  leftStanceFraction: 0.6,
  rightStanceFraction: 0.6,
  lift: 0.15,
  moveHips: true,
);

/// Walk with non-coincident heel and toe contact: heel strikes first, toe
/// settles 0.06 s later (flat support onset), heel lifts before toe-off, and
/// the toe leaves the ground at the end of the 0.70 s contact interval.
GaitFixture buildHeelToeFlatSupportFixture() {
  const id = 'walk_heel_toe_flat';
  const duration = 2.0;
  const fps = 60.0;
  const cyclePeriod = 1.0;
  const stanceFraction = 0.70;
  const speed = 1.0;
  const flatOffset = 0.06;
  const leftPhase = 0.9;
  const rightPhase = 0.4;
  final skeleton = contactsSkeleton();
  double rootZ(double t) => -speed * t;
  double horizontalZ(double t, double phase) {
    final cyclePos = t / cyclePeriod + phase;
    final k = cyclePos.floor();
    final p = cyclePos - k;
    final tLand = (k - phase) * cyclePeriod;
    if (p < stanceFraction) return rootZ(tLand);
    final u = (p - stanceFraction) / (1 - stanceFraction);
    final z0 = rootZ(tLand);
    final z1 = rootZ(tLand + cyclePeriod);
    return z0 + (z1 - z0) * _smoothstep(u);
  }

  double heelHeight(double phase, double t) {
    final cyclePos = t / cyclePeriod + phase;
    final p = cyclePos - cyclePos.floor();
    if (p < 0.62) return 0;
    if (p < 0.70) return 0.12 * (p - 0.62) / 0.08;
    if (p < 0.90) return 0.12;
    return 0.12 * (1.0 - p) / 0.10;
  }

  double toeHeight(double phase, double t) {
    final cyclePos = t / cyclePeriod + phase;
    final p = cyclePos - cyclePos.floor();
    if (p < 0.12) return 0.10 * (1.0 - p / 0.12);
    if (p < 0.70) return 0;
    if (p < 0.85) return 0.10 * (p - 0.70) / 0.15;
    return 0.10;
  }

  final clip = _buildClip(
    id: id,
    skeleton: skeleton,
    duration: duration,
    fps: fps,
    rootWorld: (t) => (x: 0, y: 0, z: rootZ(t)),
    leftFootWorld: (t) => (x: -0.1, y: 0, z: horizontalZ(t, leftPhase)),
    rightFootWorld: (t) => (x: 0.1, y: 0, z: horizontalZ(t, rightPhase)),
    leftHeelWorld: (t) => (
      x: -0.1,
      y: heelHeight(leftPhase, t),
      z: horizontalZ(t, leftPhase) + 0.05,
    ),
    leftToeWorld: (t) => (
      x: -0.1,
      y: toeHeight(leftPhase, t),
      z: horizontalZ(t, leftPhase) - 0.12,
    ),
    rightHeelWorld: (t) => (
      x: 0.1,
      y: heelHeight(rightPhase, t),
      z: horizontalZ(t, rightPhase) + 0.05,
    ),
    rightToeWorld: (t) => (
      x: 0.1,
      y: toeHeight(rightPhase, t),
      z: horizontalZ(t, rightPhase) - 0.12,
    ),
    metadata: const <String, Object?>{
      'fixture': id,
      'sourceFps': fps,
      'authored': true,
      'flatSupportOffsetSeconds': flatOffset,
    },
  );
  final leftContacts = _uniformContacts(
    duration,
    cyclePeriod,
    leftPhase,
    stanceFraction,
  );
  final rightContacts = _uniformContacts(
    duration,
    cyclePeriod,
    rightPhase,
    stanceFraction,
  );
  final leftTouchdowns = _internalStarts(leftContacts, duration);
  final rightTouchdowns = _internalStarts(rightContacts, duration);
  final leftToeOffs = _internalEnds(leftContacts, duration);
  final rightToeOffs = _internalEnds(rightContacts, duration);
  final leftCycles = _deltas(leftTouchdowns);
  final rightCycles = _deltas(rightTouchdowns);
  final allCycles = <double>[...leftCycles, ...rightCycles];
  final meanCycle = allCycles.isEmpty
      ? null
      : allCycles.reduce((a, b) => a + b) / allCycles.length;
  return GaitFixture(
    id: id,
    description: 'Walk with heel strike before flat support and toe-off',
    skeleton: skeleton,
    clip: clip,
    fps: fps,
    duration: duration,
    leftContacts: leftContacts,
    rightContacts: rightContacts,
    leftTouchdowns: leftTouchdowns,
    rightTouchdowns: rightTouchdowns,
    leftToeOffs: leftToeOffs,
    rightToeOffs: rightToeOffs,
    expectedStrideMetres: meanCycle == null ? null : speed * meanCycle,
    expectedCycleLengthsLeft: leftCycles,
    expectedCycleLengthsRight: rightCycles,
    doubleSupportCenters: _overlapCenters(leftContacts, rightContacts),
    flightCenters: _flightCenters(leftContacts, rightContacts, duration),
    expectedSideOrder: _sideOrder(leftTouchdowns, rightTouchdowns),
    speed: speed,
    flatSupportOffsetSeconds: flatOffset,
  );
}

/// Walk in centimetre-scale clip units; detector must scale to metres using
/// `suppliedScaleMetresPerUnit: 0.01`.
GaitFixture buildScaledWalkFixture() => _uniformGait(
  id: 'walk_scaled_cm',
  description: 'Forward walk authored at 100 units/m (centimetres)',
  duration: 3.0,
  speed: 1.4,
  cyclePeriod: 1.0,
  leftPhase: 0.1,
  rightPhase: 0.6,
  leftStanceFraction: 0.6,
  rightStanceFraction: 0.6,
  lift: 0.15,
  positionScale: 100,
);

/// Irregular, asymmetric scheduling: different left/right cadence and stance
/// durations with more than one cycle per side.
GaitFixture buildIrregularAsymmetricFixture() => _scheduledGait(
  id: 'walk_irregular_asymmetric',
  description: 'Irregular/asymmetric forward walk 1.2 m/s, varying cycles',
  duration: 4.0,
  speed: 1.2,
  leftSchedule: const <({double start, double end})>[
    (start: -0.8, end: -0.2),
    (start: 0.2, end: 0.8),
    (start: 1.05, end: 1.6),
    (start: 1.95, end: 2.5),
    (start: 2.85, end: 3.4),
    (start: 4.1, end: 4.6),
  ],
  rightSchedule: const <({double start, double end})>[
    (start: -0.5, end: -0.05),
    (start: 0.55, end: 1.0),
    (start: 1.4, end: 1.95),
    (start: 2.35, end: 2.9),
    (start: 3.3, end: 3.8),
    (start: 4.15, end: 4.7),
  ],
  lift: 0.15,
);

/// Symmetric vertical jump: both feet planted [0,0.45] and [1.15,1.6], airborne
/// between. Non-locomotion; must produce no locomotion markers.
GaitFixture buildJumpFixture() {
  const duration = 1.6;
  const fps = 60.0;
  const takeoff = 0.45;
  const landing = 1.15;
  const apexHeight = 0.35;
  final skeleton = contactsSkeleton();
  double footY(double t) {
    if (t <= takeoff || t >= landing) return 0;
    final u = (t - takeoff) / (landing - takeoff);
    return apexHeight * math.sin(math.pi * u);
  }

  final clip = _buildClip(
    id: 'jump_vertical',
    skeleton: skeleton,
    duration: duration,
    fps: fps,
    rootWorld: (t) => (x: 0, y: 0, z: 0),
    leftFootWorld: (t) => (x: -0.1, y: footY(t), z: 0),
    rightFootWorld: (t) => (x: 0.1, y: footY(t), z: 0),
    metadata: const <String, Object?>{
      'fixture': 'jump_vertical',
      'sourceFps': fps,
      'authored': true,
    },
  );
  const stanceIntervals = <({double start, double end})>[
    (start: 0.0, end: takeoff),
    (start: landing, end: duration),
  ];
  final leftContacts = _scheduledContacts(stanceIntervals, duration);
  final rightContacts = _scheduledContacts(stanceIntervals, duration);
  return GaitFixture(
    id: 'jump_vertical',
    description: 'Vertical jump: both feet grounded 0-0.45 s and 1.15-1.6 s',
    skeleton: skeleton,
    clip: clip,
    fps: fps,
    duration: duration,
    leftContacts: leftContacts,
    rightContacts: rightContacts,
    leftTouchdowns: const <double>[],
    rightTouchdowns: const <double>[],
    leftToeOffs: const <double>[],
    rightToeOffs: const <double>[],
    expectedStrideMetres: null,
    expectedCycleLengthsLeft: const <double>[],
    expectedCycleLengthsRight: const <double>[],
    doubleSupportCenters: const <double>[0.2, 1.4],
    flightCenters: const <double>[0.8],
    expectedSideOrder: const <String>[],
  );
}

/// Both feet near the ground but sliding forward at 1.2 m/s: must be flagged
/// `sliding` with no contact windows.
GaitFixture buildSlidingFixture() {
  const duration = 1.5;
  const fps = 60.0;
  const slideSpeed = 1.2;
  const height = 0.01;
  final skeleton = contactsSkeleton();
  final clip = _buildClip(
    id: 'slide_grounded',
    skeleton: skeleton,
    duration: duration,
    fps: fps,
    rootWorld: (t) => (x: 0, y: 0, z: -slideSpeed * t),
    leftFootWorld: (t) => (x: -0.1, y: height, z: -slideSpeed * t),
    rightFootWorld: (t) => (x: 0.1, y: height, z: -slideSpeed * t),
    metadata: const <String, Object?>{
      'fixture': 'slide_grounded',
      'sourceFps': fps,
      'authored': true,
    },
  );
  return GaitFixture(
    id: 'slide_grounded',
    description: 'Both feet low and sliding at 1.2 m/s for 1.5 s',
    skeleton: skeleton,
    clip: clip,
    fps: fps,
    duration: duration,
    leftContacts: const <GroundTruthContact>[],
    rightContacts: const <GroundTruthContact>[],
    leftTouchdowns: const <double>[],
    rightTouchdowns: const <double>[],
    leftToeOffs: const <double>[],
    rightToeOffs: const <double>[],
    expectedStrideMetres: null,
    expectedCycleLengthsLeft: const <double>[],
    expectedCycleLengthsRight: const <double>[],
    doubleSupportCenters: const <double>[],
    flightCenters: const <double>[],
    expectedSideOrder: const <String>[],
  );
}

/// Both feet planted for the whole clip with no travel: stationary idle.
GaitFixture buildStationaryFixture() {
  const duration = 2.0;
  const fps = 60.0;
  final skeleton = contactsSkeleton();
  final clip = _buildClip(
    id: 'idle_stationary',
    skeleton: skeleton,
    duration: duration,
    fps: fps,
    rootWorld: (t) => (x: 0, y: 0, z: 0),
    leftFootWorld: (t) => (x: -0.1, y: 0, z: 0),
    rightFootWorld: (t) => (x: 0.1, y: 0, z: 0),
    metadata: const <String, Object?>{
      'fixture': 'idle_stationary',
      'sourceFps': fps,
      'authored': true,
    },
  );
  const intervals = <({double start, double end})>[(start: 0.0, end: duration)];
  final contacts = _scheduledContacts(intervals, duration);
  return GaitFixture(
    id: 'idle_stationary',
    description: 'Stationary idle with both feet planted 2 s',
    skeleton: skeleton,
    clip: clip,
    fps: fps,
    duration: duration,
    leftContacts: contacts,
    rightContacts: contacts,
    leftTouchdowns: const <double>[],
    rightTouchdowns: const <double>[],
    leftToeOffs: const <double>[],
    rightToeOffs: const <double>[],
    expectedStrideMetres: null,
    expectedCycleLengthsLeft: const <double>[],
    expectedCycleLengthsRight: const <double>[],
    doubleSupportCenters: const <double>[1.0],
    flightCenters: const <double>[],
    expectedSideOrder: const <String>[],
  );
}

/// Square-ish contact pulse: y=0 inside [start, end], 0.2 outside with one
/// 60 fps ramp frame on each edge.
double _pulseHeight(double t, double start, double end) {
  const ramp = 1 / 60;
  if (t < start - ramp) return 0.2;
  if (t < start) return 0.2 * ((start - t) / ramp);
  if (t <= end) return 0;
  if (t <= end + ramp) return 0.2 * ((t - end) / ramp);
  return 0.2;
}

/// Slow vertical profile used to isolate height hysteresis enter/release.
MotionClip buildHeightHysteresisProbeClip() {
  double y(double t) {
    if (t <= 0.5) return 0;
    if (t <= 1.0) return 0.12 * (t - 0.5);
    if (t <= 1.5) return 0.06;
    if (t <= 2.0) return 0.06 + 0.08 * (t - 1.5);
    if (t <= 2.5) return 0.10;
    if (t <= 3.0) return 0.10 - 0.08 * (t - 2.5);
    if (t <= 3.5) return 0.06;
    if (t <= 4.0) return 0.06 - 0.04 * (t - 3.5);
    if (t <= 4.5) return 0.04;
    if (t <= 5.0) return 0.04 - 0.08 * (t - 4.5);
    return 0;
  }

  return buildContactProbeClip(
    id: 'probe_height_hysteresis',
    duration: 5.5,
    leftFootWorld: (t) => (x: -0.1, y: y(t), z: 0),
    rightFootWorld: (t) => (x: 0.1, y: 0.6, z: 0),
    metadata: const <String, Object?>{
      'fixture': 'probe_height_hysteresis',
      'authored': true,
    },
  );
}

/// Low foot translating horizontally at [speed] m/s.
MotionClip buildHorizontalSpeedProbeClip({double speed = 0.4}) {
  return buildContactProbeClip(
    id: 'probe_horizontal_speed',
    duration: 1.0,
    leftFootWorld: (t) => (x: -0.1, y: 0, z: -speed * t),
    rightFootWorld: (t) => (x: 0.1, y: 0.6, z: 0),
    metadata: const <String, Object?>{
      'fixture': 'probe_horizontal_speed',
      'authored': true,
    },
  );
}

/// Starts planted then rises at 0.8 m/s (above the 0.5 m/s vertical limit but
/// below the 0.07 m hysteresis release height until 0.2875 s).
MotionClip buildVerticalSpeedProbeClip() {
  double y(double t) => t <= 0.2 ? 0 : 0.8 * (t - 0.2);
  return buildContactProbeClip(
    id: 'probe_vertical_speed',
    duration: 0.6,
    leftFootWorld: (t) => (x: -0.1, y: y(t), z: 0),
    rightFootWorld: (t) => (x: 0.1, y: 0.6, z: 0),
    metadata: const <String, Object?>{
      'fixture': 'probe_vertical_speed',
      'authored': true,
    },
  );
}

/// Touches the ground briefly around t=0.5 s (about two 60 fps frames).
MotionClip buildMinDurationProbeClip() {
  const dt = 1 / 60;
  double y(double t) {
    if (t <= 28 * dt) return 0.2;
    if (t <= 30 * dt) return 0.2 * (1 - (t - 28 * dt) / (2 * dt));
    if (t <= 32 * dt) return 0.2 * ((t - 30 * dt) / (2 * dt));
    return 0.2;
  }

  return buildContactProbeClip(
    id: 'probe_min_duration',
    duration: 0.8,
    leftFootWorld: (t) => (x: -0.1, y: y(t), z: 0),
    rightFootWorld: (t) => (x: 0.1, y: 0.6, z: 0),
    metadata: const <String, Object?>{
      'fixture': 'probe_min_duration',
      'authored': true,
    },
  );
}

/// Two ground pulses separated by a 0.05 s candidate gap.
MotionClip buildMergeGapProbeClip() {
  const dt = 1 / 60;
  double y(double t) {
    final f = t / dt;
    if (f < 11) return 0.2;
    if (f < 12) return 0.2 * (1 - (f - 11));
    if (f < 24) return 0;
    if (f < 25) return 0.2 * (f - 24);
    if (f < 27) return 0.2;
    if (f < 28) return 0.2 * (1 - (f - 27));
    if (f < 40) return 0;
    if (f < 41) return 0.2 * (f - 40);
    return 0.2;
  }

  return buildContactProbeClip(
    id: 'probe_merge_gap',
    duration: 0.9,
    leftFootWorld: (t) => (x: -0.1, y: y(t), z: 0),
    rightFootWorld: (t) => (x: 0.1, y: 0.6, z: 0),
    metadata: const <String, Object?>{
      'fixture': 'probe_merge_gap',
      'authored': true,
    },
  );
}

/// Left contact [0.2,0.5] and right contact [0.25,0.55]: onsets differ by 0.05 s.
MotionClip buildSimultaneousOnsetProbeClip() {
  return buildContactProbeClip(
    id: 'probe_simultaneous_tolerance',
    duration: 1.0,
    leftFootWorld: (t) => (x: -0.1, y: _pulseHeight(t, 0.2, 0.5), z: 0),
    rightFootWorld: (t) => (x: 0.1, y: _pulseHeight(t, 0.25, 0.55), z: 0),
    metadata: const <String, Object?>{
      'fixture': 'probe_simultaneous_tolerance',
      'authored': true,
    },
  );
}

/// Single left contact [0.2,0.5] and single right contact [0.6,0.9] with a
/// moving root: locomotion with no matching pair to measure stride.
MotionClip buildSingleContactPerSideProbeClip() {
  double rootZ(double t) => -t;
  return buildContactProbeClip(
    id: 'probe_single_contact',
    duration: 1.0,
    rootWorld: (t) => (x: 0, y: 0, z: rootZ(t)),
    leftFootWorld: (t) => (x: -0.1, y: _pulseHeight(t, 0.2, 0.5), z: rootZ(t)),
    rightFootWorld: (t) => (x: 0.1, y: _pulseHeight(t, 0.6, 0.9), z: rootZ(t)),
    metadata: const <String, Object?>{
      'fixture': 'probe_single_contact',
      'authored': true,
    },
  );
}

/// Zero-duration single-key clip with both feet on the ground.
MotionClip buildZeroDurationProbeClip() {
  return buildContactProbeClip(
    id: 'probe_zero_duration',
    duration: 0,
    leftFootWorld: (t) => (x: -0.1, y: 0, z: 0),
    rightFootWorld: (t) => (x: 0.1, y: 0, z: 0),
    metadata: const <String, Object?>{
      'fixture': 'probe_zero_duration',
      'authored': true,
    },
  );
}
