import 'dart:math';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_scene/scene.dart' as fs;
import 'package:material_ui/material_ui.dart' hide Animation, Clip;
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'package:flutter_scene_locomotion/flutter_controls.dart';

import 'debug/inspector.dart';
import 'scenarios/gameplay.dart';
import 'scenarios/session.dart';
import 'scenarios/showcase.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  fs.FlutterScene.ensureInitialized();
  runApp(
    MaterialApp(
      title: 'Motion workshop',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xff46d8c4),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const WorkshopHost(),
    ),
  );
}

class WorkshopHost extends StatefulWidget {
  const WorkshopHost({super.key});
  @override
  State<WorkshopHost> createState() => _Host();
}

class _Host extends State<WorkshopHost> {
  late Future<Showcase> pending;
  Body selected = const bool.fromEnvironment('LOCAL_MOTION')
      ? Body.private
      : Body.standard;
  double move = .08, turn = 1.2;
  @override
  void initState() {
    super.initState();
    pending = load();
  }

  Future<Showcase> load() async {
    await fs.Scene.initializeStaticResources();
    return Showcase.load(body: selected, move: move, turn: turn);
  }

  void reload(Body body, double start, double rotation) {
    setState(() {
      selected = body;
      move = start;
      turn = rotation;
      pending = load();
    });
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Showcase>(
    future: pending,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text('Preparing the character and motion database…'),
              ],
            ),
          ),
        );
      }
      if (snapshot.hasError) {
        return Scaffold(
          body: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Could not load ${selected.label}',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    selected == Body.private
                        ? 'Generate the local walking bundle first. Run bash tool/verify_consumer.sh --demo-local from the checkout.'
                        : 'Check the actor and graph files in assets, enable Flutter GPU and restart.',
                  ),
                  const SizedBox(height: 12),
                  SelectableText(snapshot.error.toString()),
                  FilledButton(
                    onPressed: () => reload(Body.standard, .08, 1.2),
                    child: const Text('Use bundled rig'),
                  ),
                ],
              ),
            ),
          ),
        );
      }
      return Studio(
        snapshot.requireData,
        reload,
        move,
        turn,
        key: ObjectKey(snapshot.requireData),
      );
    },
  );
}

class Studio extends StatefulWidget {
  const Studio(this.show, this.reload, this.move, this.turn, {super.key});
  final Showcase show;
  final void Function(Body, double, double) reload;
  final double move, turn;
  @override
  State<Studio> createState() => _StudioState();
}

class _StudioState extends State<Studio> with SingleTickerProviderStateMixin {
  late final s = Session(widget.show);
  late final Ticker ticker;
  final focus = FocusNode();
  late double move = widget.move, turn = widget.turn;
  final layers = {
    OverlayLayer.skeleton,
    OverlayLayer.contacts,
    OverlayLayer.trajectory,
  };
  bool paused = false;
  bool touchExpanded = false;
  bool breakOnEvent = false, breakOnTransition = false;
  int? scrub;
  double rate = 1, carry = 0;
  Duration? previous;
  Placement actor = const Placement();
  GraphData? saved;
  String? failure;
  InspectionFrame? get frame {
    final d = s.player.debugger;
    if (d == null || d.length == 0) return null;
    return d[min(scrub ?? d.length - 1, d.length - 1)];
  }

  @override
  void initState() {
    super.initState();
    ticker = createTicker((now) {
      final dt = min(.25, (now - (previous ?? now)).inMicroseconds / 1e6);
      previous = now;
      if (paused) return;
      carry += dt * rate;
      try {
        while (carry >= Playground.dt) {
          s.step();
          carry -= Playground.dt;
          if ((breakOnEvent && s.player.events.isNotEmpty) ||
              (breakOnTransition &&
                  s.player.events.any((e) => e.kind == 'enter'))) {
            paused = true;
            break;
          }
        }
        draw(dt);
      } catch (e) {
        setState(() {
          failure = e.toString();
          paused = true;
        });
      }
    })..start();
  }

  void draw([double dt = 0]) {
    final f = frame;
    actor = s.present(dt, frame: scrub != null || s.source ? f : null);
    f?.copyPose(s.inspectionPose, source: s.source);
    setState(() {});
  }

  void update(VoidCallback command) {
    command();
    draw();
  }

  void select(Course course) {
    paused = false;
    breakOnEvent = breakOnTransition = false;
    scrub = null;
    carry = 0;
    rate = 1;
    saved = null;
    failure = null;
    s.reset(course);
    touchExpanded =
        supportsCharacterTouchControls &&
        !s.lab &&
        course != Course.tour &&
        course != Course.changes;
    if (!s.lab) focus.requestFocus();
    if (touchExpanded) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && touchExpanded) focus.requestFocus();
      });
    }
  }

  void singleStep() {
    paused = true;
    carry = 0;
    scrub = null;
    s.step();
    draw();
  }

  @override
  void dispose() {
    ticker.dispose();
    focus.dispose();
    s.dispose();
    super.dispose();
  }

  Widget title(String text) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 8),
    child: Text(text, style: Theme.of(context).textTheme.titleSmall),
  );
  Widget button(String text, VoidCallback? onTap) => TextButton(
    onPressed: onTap == null ? null : () => update(onTap),
    child: Text(text),
  );
  Widget toggle(String label, bool value, ValueChanged<bool> change) =>
      FilterChip(
        label: Text(label),
        selected: value,
        onSelected: (v) => update(() => change(v)),
      );
  Widget slider(
    String label,
    double value,
    double low,
    double high,
    ValueChanged<double> change,
  ) => Row(
    children: [
      SizedBox(width: 90, child: Text(label)),
      Expanded(
        child: Slider(
          value: value,
          min: low,
          max: high,
          onChanged: (n) => update(() => change(n)),
        ),
      ),
      SizedBox(
        width: 45,
        child: Text(value.toStringAsFixed(2), textAlign: TextAlign.end),
      ),
    ],
  );
  Widget hold(
    IconData icon,
    String name,
    VoidCallback begin,
    VoidCallback end,
  ) => Semantics(
    label: name,
    button: true,
    child: Listener(
      onPointerDown: (_) {
        focus.requestFocus();
        begin();
      },
      onPointerUp: (_) => end(),
      onPointerCancel: (_) => end(),
      child: Container(
        width: 50,
        height: 42,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(9),
          color: Colors.white12,
        ),
        child: Icon(icon),
      ),
    ),
  );
  Widget arrows() {
    final d = s.devices;
    Widget move(IconData icon, String name, V3 direction) =>
        hold(icon, name, () => d.stick = direction, () => d.stick = V3.zero);
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 4,
          children: [
            hold(
              Icons.rotate_left,
              'Turn left',
              () => d.turn = -2,
              () => d.turn = 0,
            ),
            move(Icons.arrow_upward, 'Forward', V3.forward),
            hold(
              Icons.rotate_right,
              'Turn right',
              () => d.turn = 2,
              () => d.turn = 0,
            ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 4,
          children: [
            move(Icons.arrow_back, 'Left', -V3.right),
            move(Icons.arrow_downward, 'Backward', -V3.forward),
            move(Icons.arrow_forward, 'Right', V3.right),
            hold(
              Icons.vertical_align_top,
              'Jump',
              () => d.jump = true,
              () => d.jump = false,
            ),
          ],
        ),
        Wrap(
          spacing: 4,
          children: [
            toggle('Sprint', d.sprint, (v) => d.sprint = v),
            toggle('Strafe', d.strafe, (v) => d.strafe = v),
            toggle('Crouch', d.crouched, (v) => d.crouched = v),
          ],
        ),
      ],
    );
  }

  Widget blend() {
    return Column(
      children: [
        toggle('Scripted sequence', s.autoBlend, (v) => s.autoBlend = v),
        slider('Speed', s.speed, 0, 8, (v) {
          s.autoBlend = false;
          s.speed = v;
        }),
        slider('Heading', s.heading, -pi, pi, (v) {
          s.autoBlend = false;
          s.heading = v;
        }),
        Wrap(
          spacing: 4,
          children: [
            toggle('Crouch', s.crouched, (v) {
              s.autoBlend = false;
              s.crouched = v;
            }),
            button(
              'Jump',
              s.jumpTicks >= 0
                  ? null
                  : () {
                      s.autoBlend = false;
                      s.jumpTicks = 0;
                    },
            ),
            button('Save', () {
              saved = {
                'workshop': s.workshop.checkpoint(),
                'step': s.tick,
                'auto': s.autoBlend,
                'jump': s.jumpTicks,
                'speed': s.speed,
                'heading': s.heading,
                'aim': s.aim,
                'pitch': s.pitch,
                'crouch': s.crouched,
                'carry': carry,
              };
            }),
            button(
              'Restore',
              saved == null
                  ? null
                  : () {
                      final c = saved!;
                      scrub = null;
                      s.workshop.restore(c['workshop']);
                      s.tick = c['step'];
                      s.autoBlend = c['auto'];
                      s.jumpTicks = c['jump'];
                      s.speed = c['speed'];
                      s.heading = c['heading'];
                      s.aim = c['aim'];
                      s.pitch = c['pitch'];
                      s.crouched = c['crouch'];
                      carry = c['carry'];
                      s.cut = true;
                    },
            ),
          ],
        ),
      ],
    );
  }

  Widget controls() {
    final w = s.workshop, a = s.arena, h = w.action;
    final q = s.player.quality;
    final match = s.player.matchStatus('search');
    return ListView(
      padding: const EdgeInsets.fromLTRB(19, 18, 19, 32),
      children: [
        Text(
          'Motion workshop',
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final course in Course.values)
              ChoiceChip(
                label: Text(course.title),
                selected: course == s.course,
                onSelected: (_) => update(() => select(course)),
              ),
          ],
        ),
        if (failure != null)
          Text(
            failure!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            FilledButton.tonal(
              onPressed: () => update(() {
                paused = !paused;
                scrub = null;
              }),
              child: Text(paused ? 'Resume' : 'Pause'),
            ),
            TextButton(onPressed: singleStep, child: const Text('Step')),
            button('Reset', () => select(s.course)),
            for (final n in [.25, .5, 1.0])
              ChoiceChip(
                label: Text(
                  '${n == 1
                      ? '1'
                      : n == .5
                      ? '½'
                      : '¼'}×',
                ),
                selected: n == rate,
                onSelected: (_) => update(() => rate = n),
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (s.course == Course.clips) ...[
          title('Motion library'),
          DropdownButton<String>(
            value: s.clip,
            isExpanded: true,
            items: [
              for (final clip in widget.show.clips)
                DropdownMenuItem(
                  value: clip.id,
                  child: Text(
                    '${clip.id}  ·  ${clip.duration.toStringAsFixed(2)} s',
                  ),
                ),
            ],
            onChanged: (v) => update(() => s.clip = v!),
          ),
        ] else if (s.lab)
          blend()
        else ...[
          if (s.course == Course.tour)
            const Text(
              'A 13-second loop with a jump, wall collision, layers, moving support, interaction, fall and recovery.',
            )
          else if (s.course == Course.changes)
            const Text(
              'Replay a start, S-turn, strafe, 90° turn, reversals and braking. Toggle motion matching to compare the same inputs.',
            )
          else ...[
            const Text(
              'Drag to orbit. WASD to move, Shift to sprint, Q to strafe, Space to jump, C to crouch and Z/E to turn.',
            ),
            const SizedBox(height: 8),
            arrows(),
          ],
          title('Locomotion'),
          Wrap(
            spacing: 5,
            children: [
              toggle('Motion matching', s.useSearch, (v) => s.useSearch = v),
              toggle('Foot IK', a.ikEnabled, (v) {
                a.feet.reset();
                a.ikEnabled = v;
              }),
              toggle('Stride', a.strideEnabled, (v) {
                a.stride.reset();
                a.strideEnabled = v;
              }),
            ],
          ),
          if (s.useSearch)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                "${match['clip'] ?? 'Authored'}  ·  ${match['reason'] ?? 'Waiting for motion'}  ·  ${match['switches'] ?? 0} ${match['switches'] == 1 ? 'switch' : 'switches'}",
              ),
            ),
          if (s.useSearch && match['candidates'] != null)
            ExpansionTile(
              title: const Text('Candidate costs'),
              children: [
                for (final candidate in match['candidates'])
                  ListTile(
                    dense: true,
                    title: Text(
                      "${candidate['clip']}  ·  ${candidate['time'].toStringAsFixed(2)} s",
                    ),
                    trailing: Text(candidate['cost'].toStringAsFixed(2)),
                    subtitle: Text(
                      [
                        for (final term in (candidate['terms'] as Map).entries)
                          if (term.value.abs() >= .01)
                            '${term.key} ${term.value.toStringAsFixed(2)}',
                      ].join('  ·  '),
                    ),
                  ),
              ],
            ),
          if (s.course != Course.tour) ...[
            Wrap(
              spacing: 4,
              children: [
                button('Fall', a.free ? s.fall : null),
                button(
                  'Get up',
                  a.physics.mode == PhysicalMode.resting ? s.recover : null,
                ),
                button('Reach switch', a.free ? s.reach : null),
              ],
            ),
            toggle(
              'Warp owns horizontal root and yaw',
              a.warpOwnsRoot,
              (v) => a.warpOwnsRoot = v,
            ),
            slider('Target (m)', s.warpDistance, .38, 1.3, (v) {
              s.warpDistance = v;
              s.socket = s.target;
            }),
          ],
        ],
        if (s.course != Course.clips) ...[
          title('Action slots'),
          Wrap(
            spacing: 4,
            children: [
              for (final k in ['wave', 'carry', 'nod', 'hit', 'interact'])
                button(k, () => w.play(k)),
              button('Cancel', h == null ? null : () => h.cancel()),
              button('Release', h == null ? null : () => h.release()),
            ],
          ),
          Text(
            '${h?.name ?? 'No action'}  ${h?.section ?? ''}  ${h?.status.name ?? ''}',
          ),
          slider('Aim yaw', s.aim, -1, 1, (v) {
            s.autoBlend = false;
            s.aim = v;
          }),
          slider('Aim pitch', s.pitch, -.7, .7, (v) {
            s.autoBlend = false;
            s.pitch = v;
          }),
        ],
        title('View'),
        Wrap(
          children: [
            for (final pair in [('Front', pi), ('Side', pi / 2), ('Rear', 0.0)])
              button(pair.$1, () {
                s.orbit.yaw = s.devices.yaw =
                    a.actor.rotation.heading + pair.$2;
              }),
          ],
        ),
        slider('Distance', s.orbit.radius, 2, 24, (v) => s.orbit.radius = v),
        toggle(
          'Distance LOD',
          q != null,
          (v) => s.player.quality = v ? s.quality : null,
        ),
        if (q != null)
          Text(
            '${q.tier.name} · ${q.statistics['joints']} samples · ${q.commits} commits',
          ),
        title('Inspection'),
        Wrap(
          spacing: 5,
          children: [
            toggle('Record', s.recording, (v) {
              scrub = null;
              s.debug(v);
            }),
            toggle('Break on event', breakOnEvent, (v) => breakOnEvent = v),
            toggle(
              'Break on transition',
              breakOnTransition,
              (v) => breakOnTransition = v,
            ),
          ],
        ),
        if (s.recording)
          Inspector(
            s,
            frame,
            scrub,
            (i) => update(() {
              scrub = i;
              paused = i != null;
            }),
            layers,
            () => draw(),
          ),
        title('Profile and transitions'),
        Wrap(
          spacing: 4,
          children: [
            for (final body in Body.values)
              ChoiceChip(
                label: Text(body.label),
                selected: body == widget.show.body,
                onSelected: (_) => widget.reload(body, move, turn),
              ),
          ],
        ),
        slider('Move (m/s)', move, .01, 1, (v) => move = v),
        slider('Turn (rad)', turn, .2, pi, (v) => turn = v),
        OutlinedButton(
          onPressed: () => widget.reload(widget.show.body, move, turn),
          child: const Text('Rebuild graph and reset'),
        ),
      ],
    );
  }

  Widget viewport() {
    final d = s.devices, a = s.arena, f = frame;
    return Stack(
      fit: StackFit.expand,
      children: [
        Focus(
          focusNode: focus,
          autofocus: true,
          onFocusChange: (focused) {
            d.focus(focused);
            setState(() {});
          },
          onKeyEvent: (_, event) {
            if (event is KeyDownEvent) {
              switch (event.logicalKey) {
                case LogicalKeyboardKey.keyP:
                  update(() {
                    paused = !paused;
                    scrub = null;
                  });
                  return KeyEventResult.handled;
                case LogicalKeyboardKey.period:
                  singleStep();
                  return KeyEventResult.handled;
                case LogicalKeyboardKey.keyR:
                  update(() => select(s.course));
                  return KeyEventResult.handled;
                case LogicalKeyboardKey.keyF:
                  if (!s.lab) s.fall();
                  return KeyEventResult.handled;
                case LogicalKeyboardKey.keyG:
                  if (!s.lab) s.recover();
                  return KeyEventResult.handled;
                case LogicalKeyboardKey.keyI:
                  if (!s.lab && a.free) s.reach();
                  return KeyEventResult.handled;
                case LogicalKeyboardKey.keyM:
                  update(() => s.useSearch = !s.useSearch);
                  return KeyEventResult.handled;
                case LogicalKeyboardKey.keyV:
                  update(() {
                    scrub = null;
                    s.debug(!s.recording);
                  });
                  return KeyEventResult.handled;
              }
            }
            if (s.lab ||
                s.course == Course.tour ||
                s.course == Course.changes) {
              return KeyEventResult.ignored;
            }
            d.key(event);
            return KeyEventResult.handled;
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: focus.requestFocus,
            onPanUpdate: (delta) => update(() {
              d.pointer(delta.delta.dx);
              s.orbit.yaw = d.yaw;
              s.orbit.tilt = (s.orbit.tilt + delta.delta.dy * .006).clamp(
                -.1,
                1.32,
              );
            }),
            child: ColoredBox(
              color: const Color(0xff1a2738),
              child: CustomPaint(
                painter: _View(widget.show.scene, s.orbit.camera),
                foregroundPainter: f == null
                    ? null
                    : OverlayPainter(s, f, actor, layers),
              ),
            ),
          ),
        ),
        if (supportsCharacterTouchControls &&
            !s.lab &&
            s.course != Course.tour &&
            s.course != Course.changes)
          MobileCharacterControls(
            focused: focus.hasFocus,
            onFocusRequested: focus.requestFocus,
            onMove: (move, sprint) {
              if (move != Offset.zero) focus.requestFocus();
              d.stick = V3(move.dx, 0, move.dy);
              d.sprint = sprint;
            },
            onLook: (delta) => update(() {
              focus.requestFocus();
              d.pointer(delta.dx);
              s.orbit.yaw = d.yaw;
              s.orbit.tilt = (s.orbit.tilt + delta.dy * .006).clamp(-.1, 1.32);
            }),
            onJump: () {
              focus.requestFocus();
              d.queueJump();
            },
            onCrouch: (value) => d.crouched = value,
            onAim: (value) => d.strafe = value,
          ),
        Positioned(
          top: 16,
          left: 16,
          right: 16,
          child: IgnorePointer(
            child: Align(
              alignment: Alignment.centerLeft,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Text(
                    '${s.course.title}   ·   ${s.arena.physics.mode.name}   ·   ${a.motor.velocity.flat.length.toStringAsFixed(2)} m/s\n'
                    '${a.motor.collision.floor?.id ?? 'Air'}   ·   ${a.effects.marks.length} footfalls   ·   ${s.workshop.activations} activations',
                  ),
                ),
              ),
            ),
          ),
        ),
        if (supportsCharacterTouchControls &&
            !s.lab &&
            s.course != Course.tour &&
            s.course != Course.changes)
          Positioned(
            top: 8,
            right: 8,
            child: IconButton.filledTonal(
              tooltip: touchExpanded
                  ? 'Show workshop controls'
                  : 'Expand player viewport',
              onPressed: () {
                setState(() => touchExpanded = !touchExpanded);
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) focus.requestFocus();
                });
              },
              icon: Icon(
                touchExpanded ? Icons.fullscreen_exit : Icons.fullscreen,
              ),
            ),
          ),
        if (s.player.quality?.tier == QualityTier.offscreen)
          const IgnorePointer(
            child: Center(
              child: Text(
                'Offscreen policy active. Zoom in to restore presentation.',
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 760;
    if (touchExpanded && supportsCharacterTouchControls) {
      return Scaffold(body: SafeArea(child: viewport()));
    }
    return Scaffold(
      body: SafeArea(
        child: Flex(
          direction: narrow ? Axis.vertical : Axis.horizontal,
          children: [
            Expanded(child: viewport()),
            if (narrow)
              Expanded(child: controls())
            else
              SizedBox(width: 368, child: controls()),
          ],
        ),
      ),
    );
  }
}

class _View extends CustomPainter {
  _View(this.scene, this.camera);
  final fs.Scene scene;
  final fs.PerspectiveCamera camera;
  @override
  void paint(Canvas canvas, Size size) {
    if (!size.isEmpty) {
      scene.render(camera, canvas, viewport: Offset.zero & size, pixelRatio: 1);
    }
  }

  @override
  bool shouldRepaint(_View oldDelegate) => true;
}
