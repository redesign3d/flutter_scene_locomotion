import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

const handContactPhase = .82;
const speeds = {'walk': 1.5, 'jog': 3.0, 'run': 5.0, 'sprint': 8.0};
const strides = {
  'walk': 1.77,
  'jog': 2.2,
  'run': 2.79,
  'sprint': 3.25,
  'crouch': 1.2,
};
final roles = [
  'idle',
  'crouchedIdle',
  ...speeds.keys,
  ...LocomotionGraph.transients,
  for (final gait in strides.keys)
    for (final dir in LocomotionGraph.directions) '$gait.$dir',
];

AnimationGraph makeGraph({
  double moveThreshold = .08,
  double turnThreshold = 1.2,
}) {
  final base = LocomotionGraph.build(
    takes: {for (final role in roles) role: role},
    speeds: speeds,
    strides: strides,
    moveThreshold: moveThreshold,
    turnThreshold: turnThreshold,
  );
  return AnimationGraph(
    id: 'workshop',
    inputs: base.inputs,
    groups: base.groups,
    output: 'body',
    masks: {
      'arms': {'subtree': 'Spine'},
      'head': {
        'weights': {'Head': 1},
      },
      'right': {'subtree': 'RightUpperArm'},
    },
    nodes: [
      ...base.nodes,
      AnimationSlot('gesture', 'motion', mask: 'arms', group: 'upper'),
      Clip('breathing', 'breath'),
      for (final k in ['neutral', 'up', 'down', 'left', 'right'])
        Clip('aim.$k', 'aim.$k'),
      BlendSpace2D('look', 'aimYaw', 'aimPitch', {
        'aim.neutral': [0, 0],
        'aim.left': [-1, 0],
        'aim.right': [1, 0],
        'aim.up': [0, .7],
        'aim.down': [0, -.7],
      }),
      LayeredBlend('layered', 'gesture', [
        AdditiveLayer('breathing', mask: 'arms'),
        AdditiveLayer('look', mask: 'head'),
      ]),
      AnimationSlot(
        'face',
        'layered',
        mask: 'head',
        group: 'face',
        additive: true,
      ),
      AnimationSlot(
        'reaction',
        'face',
        mask: 'arms',
        group: 'reaction',
        additive: true,
      ),
      AnimationSlot('body', 'reaction', root: true),
    ],
    actions: [
      for (final k in ['wave', 'carry', 'nod', 'hit'])
        Montage(
          k,
          k == 'hit'
              ? 'reaction'
              : k == 'nod'
              ? 'face'
              : 'gesture',
          entry: 'play',
          tracks: {'main': k},
          sections: {
            'play': {'track': 'main', 'loops': k == 'carry' ? 8 : 1},
          },
        ),
      Montage(
        'interact',
        'body',
        entry: 'reach',
        tracks: {'arm': 'reach', 'hold': 'hold', 'release': 'release'},
        sections: {
          'reach': {
            'track': 'arm',
            'next': 'hold',
            'events': [
              {
                'id': 'interaction',
                'time': .12,
                'end': .94,
                'normalized': true,
              },
              {
                'id': 'hand',
                'time': handContactPhase,
                'normalized': true,
                'bone': 'RightLowerArm',
              },
            ],
          },
          'hold': {
            'track': 'hold',
            'loops': 3,
            'release': 'out',
            'next': 'out',
            'events': [
              {'id': 'grip', 'time': .5, 'normalized': true},
            ],
          },
          'out': {'track': 'release'},
        },
      ),
    ],
  );
}

/// Authored, sampled local keyframes for the redistributable articulated rig.
/// No runtime controller code participates in evaluating these tracks.
List<MotionClip> workshopTakes(SkeletonDefinition rig) {
  final result = <MotionClip>[];
  for (final role in [
    ...roles,
    'wave',
    'nod',
    'hit',
    'carry',
    'reach',
    'hold',
    'release',
    'breath',
    for (final k in ['neutral', 'up', 'down', 'left', 'right']) 'aim.$k',
  ]) {
    final gait = role.split('.').first;
    final cycle = strides.containsKey(gait);
    final index = LocomotionGraph.directions.indexOf(role.split('.').last);
    final heading = max(0, index) * pi / 4;
    final turn =
        role.startsWith('turn') ||
        role.startsWith('pivot') ||
        role.startsWith('reverse');
    final crouch = role.startsWith('crouch');
    final jump = [
      'anticipate',
      'takeoff',
      'takeoffMoving',
      'rise',
      'apex',
      'fall',
      'land',
      'heavyLand',
    ].contains(role);
    final base = roles.contains(role);
    final starts = role.startsWith('start');
    final stops = role.startsWith('stop');
    final left = role.endsWith('Left');
    final duration = cycle
        ? strides[gait]! / (speeds[gait] ?? 1)
        : switch (role) {
            'breath' => 2.6,
            'wave' => 1.25,
            'idle' || 'crouchedIdle' => 2.0,
            'anticipate' => .18,
            'takeoff' || 'takeoffMoving' => .22,
            'hold' => .32,
            'hit' => .26,
            _ => .55,
          };
    final frames = (duration * 60).ceil();
    final times = Float64List.fromList(
      List.generate(frames + 1, (i) => duration * i / frames)..last = duration,
    );
    final tracks = <MotionTrack>[];
    void rotation(String name, double Function(double) angle, {int axis = 0}) {
      final i = rig.resolveName(name);
      final values = Float64List(times.length * 4);
      final q = Float64List(4);
      for (int j = 0; j < times.length; j++) {
        final a = angle(j / frames) * .5;
        q[axis] = sin(a);
        q[3] = cos(a);
        quatMultiplyInto(rig[i].restRotation, 0, q, 0, values, j * 4);
      }
      tracks.add(
        MotionTrack(
          jointIndex: i,
          channel: MotionChannel.rotation,
          interpolation: MotionInterpolation.linear,
          times: times,
          values: values,
        ),
      );
    }

    double reach(double t) => role == 'reach'
        ? min(1.0, t / handContactPhase)
        : role == 'release'
        ? 1 - t
        : 1;
    if (base) {
      final hips = rig.resolveName('Hips');
      final pos = Float64List(times.length * 3);
      final stride = strides[gait] ?? 0;
      double swing(double t) => cycle
          ? cos(2 * pi * t) * stride * .24
          : starts || stops || turn
          ? (left ? 1 : -1) * .52 * sin(t * pi)
          : role == 'accelerate' || role == 'decelerate'
          ? 0.47 * cos(t * 2 * pi)
          : 0;
      double bend(double t) => crouch
          ? 0.65
          : jump
          ? switch (role) {
              'anticipate' => t * .65,
              'takeoff' || 'takeoffMoving' => (1 - t) * .65,
              'land' ||
              'heavyLand' => sin(pi * t) * (role == 'land' ? 0.55 : .95),
              'fall' => .19,
              _ => .35,
            }
          : 0;
      for (var j = 0; j < times.length; j++) {
        final t = j / frames, b = bend(t);
        pos.setAll(j * 3, rig[hips].restTranslation);
        pos[3 * j] += (turn || starts || stops)
            ? 0.065 * sin(t * pi) * (left ? 1 : -1)
            : 0;
        pos[3 * j + 1] +=
            (cycle ? 0.035 * sin(2 * pi * t).abs() : .006 * sin(2 * pi * t)) -
            .78 * (1 - cos(b));
      }
      tracks.add(
        MotionTrack(
          jointIndex: hips,
          channel: MotionChannel.translation,
          interpolation: MotionInterpolation.linear,
          times: times,
          values: pos,
        ),
      );
      rotation(
        'Hips',
        (t) => turn
            ? (left ? 1 : -1) *
                  (role.startsWith('reverse') ? 1.2 : .66) *
                  sin(t * pi)
            : heading,
        axis: 1,
      );
      rotation('Spine', (t) => -heading, axis: 1);
      rotation(
        'Chest',
        (t) => crouch
            ? -.32
            : role == 'accelerate'
            ? -.36 * sin(pi * t)
            : role == 'decelerate'
            ? 0.25 * sin(pi * t)
            : -.03 * stride,
      );
      for (final side in ['Left', 'Right']) {
        final sign = side == 'Left' ? 1.0 : -1.0;
        rotation(
          '${side}UpperLeg',
          (t) =>
              swing(t) * sign +
              bend(t) +
              (role == 'takeoffMoving' ? 0.52 * sign * t : 0),
        );
        rotation(
          '${side}LowerLeg',
          (t) =>
              -2 * bend(t) -
              (cycle ? max(0.0, -sign * sin(2 * pi * t)) * stride * .29 : 0),
        );
        rotation('${side}Foot', (t) => bend(t) - sign * swing(t) * .5);
        rotation(
          '${side}UpperArm',
          (t) => -swing(t) * sign * .8 + (jump ? -.52 * sin(pi * t) : 0),
          axis: 2,
        );
      }
    } else if (role == 'breath') {
      rotation('Chest', (t) => .04 * sin(2 * pi * t));
    } else if (role.startsWith('aim.')) {
      rotation(
        'Head',
        (t) => switch (role) {
          'aim.left' => 1,
          'aim.right' => -1,
          'aim.up' => .7,
          'aim.down' => -.7,
          _ => 0,
        },
        axis: role.endsWith('left') || role.endsWith('right') ? 1 : 0,
      );
    } else if (role == 'hit') {
      rotation('Spine', (t) => -.48 * sin(pi * t));
    } else if (role == 'nod') {
      rotation('Head', (t) => .32 * sin(pi * t));
    } else {
      rotation(
        'RightUpperArm',
        (t) => role == 'wave'
            ? -2.25 * min(1.0, sin(pi * t) * 3)
            : -1.3 * reach(t),
        axis: 2,
      );
      rotation(
        'RightLowerArm',
        (t) => role == 'wave' ? 0.52 * cos(6 * pi * t) : -.45 * reach(t),
        axis: 1,
      );
      if (role == 'carry') rotation('LeftUpperArm', (t) => 1.3, axis: 2);
    }
    tracks.sort(
      (a, b) => a.jointIndex == b.jointIndex
          ? a.channel.index.compareTo(b.channel.index)
          : a.jointIndex.compareTo(b.jointIndex),
    );
    result.add(
      MotionClip(
        id: role,
        skeletonFingerprint: rig.fingerprint,
        duration: duration,
        tracks: tracks,
        markers: [
          if (cycle)
            for (final side in ['left', 'right'])
              MotionMarker(
                id: side,
                time: side == 'left' ? 0 : .5 * duration,
                bone: side == 'left' ? 'LeftFoot' : 'RightFoot',
              ),
        ],
        contactWindows: [
          if (cycle)
            for (final side in ['left', 'right'])
              ContactWindow(
                id: side,
                side: side,
                startTime: side == 'left' ? 0 : .5 * duration,
                endTime:
                    (side == 'left' ? 0 : .5) * duration +
                    (gait == 'walk' ? 0.58 : .36) * duration,
                loaded: true,
              ),
        ],
      ),
    );
  }
  return result;
}

class Workshop {
  Workshop(this.instance) {
    detach = instance.listen((e) {
      if (e.kind == 'point' || e.kind == 'begin' || e.kind == 'end') {
        last = e.id;
        location = e.transform?.sublist(12, 15);
        if (e.id == 'hand' && e.kind == 'point') {
          handTicks++;
          if (!targetBlocked && (canActivate?.call() ?? true)) {
            // Game-level validity check: a blocked target must not respond.
            activations++;
            activationTick = instance.stepCount;
          }
        }
        if (e.id == 'left' || e.id == 'right') {
          foot = e.id;
          footTime = instance.elapsedSeconds;
        }
      }
    });
  }
  late final void Function() detach;
  final AnimationInstance instance;
  final movement = MovementInputs();
  int activations = 0;

  /// Whether the interaction target accepts contact this run.
  bool targetBlocked = false;

  /// The gameplay host can require a solved contact before toggling a prop.
  bool Function()? canActivate;

  /// Hand point events seen and the tick of the last valid prop response.
  int handTicks = 0, activationTick = -1;
  String last = '', foot = '';
  double footTime = -1;
  List<double>? location;
  ActionHandle? action;
  GraphData checkpoint() => {
    'graph': instance.checkpoint(),
    'input': movement.checkpoint(),
    'activations': activations,
    'targetBlocked': targetBlocked,
    'handTicks': handTicks,
    'activationTick': activationTick,
    'last': last,
    'foot': foot,
    'footTime': footTime,
    'point': location,
    'id': action?.id,
  };

  void restore(GraphData saved) {
    instance.restore(saved['graph']);
    movement.restore(saved['input']);
    activations = saved['activations'];
    targetBlocked = saved['targetBlocked'];
    handTicks = saved['handTicks'];
    activationTick = saved['activationTick'];
    last = saved['last'];
    foot = saved['foot'];
    footTime = saved['footTime'];
    location = saved['point'] == null
        ? null
        : List<double>.from(saved['point']);
    action = saved['id'] == null ? null : instance.action(saved['id']);
  }

  void play(String name) {
    action = instance.playMontage(
      name,
      exclusive: name == 'interact',
      priority: name == 'interact' ? 10 : 2,
    );
  }

  void step(
    double speed,
    double heading, {
    double aim = 0,
    double pitch = 0,
    bool crouch = false,
    bool jump = false,
    bool grounded = true,
    double vertical = 0,
    bool strafe = true,
  }) {
    const dt = 1 / 120;
    movement.submit(
      instance,
      dt: dt,
      dx: sin(heading) * speed * dt,
      dz: -cos(heading) * speed * dt,
      aimHeading: strafe ? 0 : null,
      crouch: crouch,
      jump: jump,
      grounded: grounded,
      vertical: vertical,
    );
    instance.set('aimYaw', aim);
    instance.set('aimPitch', pitch);
    instance.step(dt, distance: speed * dt);
  }

  void script(int tick) {
    final t = tick / 120;
    switch (tick) {
      case 60:
        play('wave');
      case 280:
        play('carry');
      case 315:
        play('hit');
      case 390:
        play('interact');
      case 415:
        action?.cancel();
      case 510:
        play('interact');
      case 720:
        action?.release();
    }
    step(
      t < 1
          ? 0
          : t < 2
          ? t - 1
          : t < 6
          ? 1.5
          : t < 8
          ? 5
          : 3,
      2 * pi * t / 4,
      aim: sin(t * 3),
      pitch: .5 * sin(2 * t),
      crouch: t > 2 && t < 3,
      jump: tick == 930,
      grounded: tick < 960 || tick >= 1040,
      vertical: tick < 960 ? 0 : 4 - (tick - 960) / 10,
    );
  }
}
