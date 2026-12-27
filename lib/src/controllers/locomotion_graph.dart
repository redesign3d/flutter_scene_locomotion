part of '../core/lifecycle.dart';

/// Data-only recipe. Keys map semantic roles to independently supplied takes.
class LocomotionGraph {
  static const transients = [
    'startLeft',
    'startRight',
    'stopLeft',
    'stopRight',
    'turnLeft',
    'turnRight',
    'pivotLeft',
    'pivotRight',
    'reverseLeft',
    'reverseRight',
    'anticipate',
    'takeoff',
    'takeoffMoving',
    'rise',
    'apex',
    'fall',
    'land',
    'heavyLand',
    'accelerate',
    'decelerate',
  ];
  static const directions = [
    'forward',
    'rightForward',
    'right',
    'rightBack',
    'back',
    'leftBack',
    'left',
    'leftForward',
  ];
  static AnimationGraph build({
    required Map<String, String> takes,
    required Map<String, double> speeds,
    required Map<String, double> strides,
    List<String> markers = const ['left', 'right'],
    double turnThreshold = 1.2,
    double hardImpact = 6,
    double moveThreshold = .08,
  }) {
    String take(String role) =>
        takes[role] ?? _bad('takes.$role', 'missing motion');
    final nodes = <PoseNode>[Clip('idle', take('idle'))];
    final points = <String, double>{'idle': 0};
    for (final e in speeds.entries) {
      nodes.add(Clip(e.key, take(e.key), sync: 'feet', stride: strides[e.key]));
      points[e.key] = _positive(e.value, e.key);
    }
    nodes.add(BlendSpace1D('speedGraph', 'speed', points, filter: .055));
    for (final stance in ['aim', 'crouch']) {
      final coords = <String, List<double>>{};
      final idle = stance == 'aim' ? 'idle' : 'crouchedIdle';
      if (stance != 'aim') nodes.add(Clip(idle, take(idle)));
      coords[idle] = [0, 0];
      for (final gait in (stance == 'aim' ? speeds.keys : ['crouch'])) {
        final speed = gait == 'crouch' ? 1.0 : speeds[gait]!;
        for (var j = 0; j < directions.length; j++) {
          final role = '$gait.${directions[j]}';
          nodes.add(
            Clip(role, take(role), sync: 'feet', stride: strides[gait]),
          );
          coords[role] = [speed * sin(j * pi / 4), speed * cos(j * pi / 4)];
        }
      }
      nodes.add(
        BlendSpace2D(
          '${stance}Graph',
          'localRight',
          'localForward',
          coords,
          filter: .05,
        ),
      );
    }
    nodes.addAll([
      BlendByBool(
        'upright',
        'aiming',
        'speedGraph',
        'aimGraph',
        fade: .16,
        easing: 'smooth',
      ),
      BlendByBool('gait', 'crouching', 'upright', 'crouchGraph', fade: .15),
    ]);
    for (final k in transients) {
      nodes.add(
        Clip(
          k,
          take(k),
          mode: 'hold',
          events: [
            if (k.startsWith('takeoff'))
              {'id': 'launch', 'time': .24, 'normalized': true},
            if (k == 'land' || k == 'heavyLand')
              {'id': 'landing', 'time': .04, 'normalized': true},
          ],
        ),
      );
    }
    final states = {'move': 'gait', for (final k in transients) k: k};
    final ground = [
      'move',
      ...transients.where(
        (s) => ![
          'anticipate',
          'takeoff',
          'takeoffMoving',
          'rise',
          'apex',
          'fall',
        ].contains(s),
      ),
    ];
    GraphData cmp(String key, String op, Object value) => {
      op: [key, value],
    };
    GraphData yes(String k) => cmp(k, 'eq', true);
    GraphData no(String k) => cmp(k, 'eq', false);
    GraphData all(List<GraphData> parts) => {'all': parts};
    final moving = cmp('speed', 'gt', moveThreshold);
    final edges = <Transition>[
      Transition(
        'jump',
        'ground',
        'anticipate',
        priority: 100,
        interrupt: 'destination',
        force: true,
        when: all([
          yes('grounded'),
          yes('clearance'),
          {'trigger': 'jump'},
        ]),
        fade: .06,
      ),
      Transition(
        'drop',
        'ground',
        'fall',
        priority: 95,
        interrupt: 'destination',
        force: true,
        when: no('grounded'),
        inertia: const InertialBlend(.1),
      ),
      Transition(
        'jumpMoving',
        'anticipate',
        'takeoffMoving',
        exit: .9,
        when: moving,
        priority: 5,
        fade: .04,
      ),
      Transition('jumpStand', 'anticipate', 'takeoff', exit: .9, fade: .04),
      for (final k in ['takeoff', 'takeoffMoving'])
        Transition('$k.rise', k, 'rise', exit: .78, fade: .08),
      Transition(
        'top',
        'rise',
        'apex',
        when: cmp('verticalVelocity', 'le', .35),
        fade: .08,
      ),
      Transition(
        'down',
        'apex',
        'fall',
        when: cmp('verticalVelocity', 'lt', -.35),
        fade: .08,
      ),
      for (final k in ['rise', 'apex', 'fall']) ...[
        Transition(
          '$k.heavy',
          k,
          'heavyLand',
          priority: 90,
          interrupt: 'destination',
          when: all([yes('grounded'), cmp('impact', 'ge', hardImpact)]),
          inertia: const InertialBlend(.11),
        ),
        Transition(
          '$k.land',
          k,
          'land',
          priority: 89,
          interrupt: 'destination',
          when: yes('grounded'),
          inertia: const InertialBlend(.09),
        ),
      ],
      for (final k in ['land', 'heavyLand'])
        Transition(
          '$k.recover',
          k,
          'move',
          minTime: .09,
          when: moving,
          inertia: const InertialBlend(.15),
        ),
      for (final left in [true, false]) ...[
        for (final role in ['start', 'stop', 'turn', 'pivot', 'reverse'])
          Transition(
            '$role.$left',
            'move',
            '$role${left ? "Left" : "Right"}',
            when: all([
              if (role == 'start' || role == 'stop') ...[
                cmp('leftNext', 'eq', left),
                cmp('speed', role == 'start' ? 'rise' : 'fall', moveThreshold),
              ] else ...[
                cmp('turnRate', left ? 'lt' : 'ge', 0),
                cmp('speed', role == 'turn' ? 'le' : 'gt', moveThreshold),
                cmp(
                  'turnRate',
                  left ? 'lt' : 'gt',
                  left ? -turnThreshold : turnThreshold,
                ),
                if (role != 'turn') cmp('reversing', 'eq', role == 'reverse'),
                no('aiming'),
              ],
            ]),
            cooldown: .35,
            inertia: const InertialBlend(.11),
          ),
      ],
      for (final up in [true, false])
        Transition(
          'accel.$up',
          'move',
          up ? 'accelerate' : 'decelerate',
          priority: -2,
          minTime: .1,
          cooldown: .5,
          when: all([
            moving,
            cmp('acceleration', up ? 'gt' : 'lt', up ? 3 : -3),
          ]),
          fade: .1,
        ),
      for (final k in ground.skip(1))
        Transition('$k.done', k, 'move', exit: .86, fade: .14),
    ];
    nodes.add(
      StateMachine(
        'motion',
        'ground',
        states,
        edges,
        parents: {for (final k in ground) k: 'ground'},
        initial: {'ground': 'move'},
        resume: ['move'],
      ),
    );
    return AnimationGraph(
      id: 'locomotion',
      output: 'motion',
      nodes: nodes,
      groups: [
        SyncGroup(
          'feet',
          markers: markers,
          distance: true,
          strideScale: 'strideScale',
        ),
      ],
      inputs: [
        for (final k in [
          'speed',
          'localRight',
          'localForward',
          'turnRate',
          'acceleration',
          'verticalVelocity',
          'impact',
          'aimYaw',
          'aimPitch',
        ])
          Parameter(
            k,
            ParameterKind.scalar,
            0,
            min: ['speed', 'impact'].contains(k) ? 0 : -1000,
            max: 1000,
            clamp: true,
          ),
        Parameter(
          'strideScale',
          ParameterKind.scalar,
          1,
          min: .5,
          max: 1.5,
          clamp: true,
        ),
        for (final k in [
          'clearance',
          'grounded',
          'leftNext',
          'aiming',
          'crouching',
          'reversing',
        ])
          Parameter(
            k,
            ParameterKind.boolean,
            ['clearance', 'grounded', 'leftNext'].contains(k),
          ),
        Parameter('jump', ParameterKind.trigger, false, lifetime: .12),
        Parameter(
          'stance',
          ParameterKind.choice,
          'stand',
          choices: ['stand', 'crouch'],
        ),
        Parameter(
          'movementMode',
          ParameterKind.choice,
          'walk',
          choices: ['walk', 'air', 'swim'],
        ),
      ],
    );
  }
}

/// Project actual resolved displacement into actor axes. Positive heading
/// rotates local -Z toward +X. The host supplies support and clearance.
class MovementInputs {
  double _speed = 0, _heading = 0, _down = 0, _sign = 1;
  double get heading => _heading;

  /// Save beside the graph checkpoint when the host uses this input adapter.
  GraphData checkpoint() => {
    'speed': _speed,
    'heading': _heading,
    'down': _down,
    'sign': _sign,
  };
  void restore(GraphData state) {
    final speed = _positive(state['speed'], 'speed', zero: true),
        heading = _num(state['heading'], 'heading'),
        down = _positive(state['down'], 'down', zero: true),
        sign = _num(state['sign'], 'sign');
    if (sign.abs() != 1) _bad('sign', 'expected signed turn direction');
    _speed = speed;
    _heading = heading;
    _down = down;
    _sign = sign;
  }

  void submit(
    AnimationInstance instance, {
    required double dt,
    required double dx,
    required double dz,
    required double vertical,
    required bool grounded,
    double? aimHeading,
    bool crouch = false,
    bool canStand = true,
    bool clearance = true,
    bool jump = false,
    double? facing,
    double? turnRate,
    bool? leftNext,
  }) {
    _positive(dt, 'dt');
    final speed = sqrt(dx * dx + dz * dz) / dt;
    final dir = speed > 1e-6 ? atan2(dx, -dz) : _heading;
    final target = aimHeading ?? facing ?? dir;
    double diff = _angle(target - _heading);
    if ((diff.abs() - pi).abs() < 1e-7) diff = _sign * pi;
    if (diff.abs() > 1e-7) _sign = diff.sign;
    final reversing = diff.abs() > 2.45;
    _heading = target;
    final right = (cos(target) * dx + sin(target) * dz) / dt,
        forward = (sin(target) * dx - cos(target) * dz) / dt;
    final low = crouch || !canStand;
    final values = <String, Object>{
      'speed': speed,
      'turnRate': turnRate ?? diff / dt,
      'reversing': reversing,
      'verticalVelocity': vertical,
      'grounded': grounded,
      'aiming': aimHeading != null,
      'localRight': right,
      'localForward': forward,
      'jump': jump,
      'clearance': clearance,
      'crouching': low,
      'stance': low ? 'crouch' : 'stand',
      'movementMode': grounded ? 'walk' : 'air',
      'acceleration': (speed - _speed) / dt,
      'leftNext': leftNext ?? !instance.planted('left'),
      'impact': _down,
      'strideScale': (.6 + .4 * speed / 1.5).clamp(.6, 1.0),
    };
    values.forEach(instance.set);
    _down = grounded ? 0 : max(0, -vertical);
    _speed = speed;
  }
}
