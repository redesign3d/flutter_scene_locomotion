import 'dart:convert';
import 'dart:math';

import 'package:material_ui/material_ui.dart' hide Animation, Clip;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_scene/scene.dart' as fs;
import 'package:scene_locomotion/scene_locomotion.dart';
import 'package:vector_math/vector_math.dart' show Vector3;
import 'actor.dart';
import 'input/character_input.dart';
import 'scenarios/gameplay.dart';
import 'scenarios/actions.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  fs.FlutterScene.ensureInitialized();
  final scene = fs.Scene();
  await fs.Scene.initializeStaticResources();
  final asset = await rootBundle.load('assets/actor.glb');
  final root = await fs.Node.fromGlbBytes(
    asset.buffer.asUint8List(asset.offsetInBytes, asset.lengthInBytes),
  );
  final rig = actorRig(
    root,
    List<String>.from(
      jsonDecode(await rootBundle.loadString('assets/joints.json')),
    ),
  );
  final graph = AnimationGraph.fromJson(
    jsonDecode(await rootBundle.loadString('assets/graphs/workshop.json')),
  );
  final binding = FlutterSceneBinding.bind(
    modelRoot: root,
    skeleton: rig,
    scene: scene,
  );
  scene.add(root);
  final instance = graph
      .compile(skeleton: rig, clips: workshopTakes(rig))
      .createInstance(binding: binding);
  runApp(
    MaterialApp(
      theme: ThemeData.dark(useMaterial3: true),
      home: Studio(scene, Workshop(instance), root),
    ),
  );
}

class Studio extends StatefulWidget {
  const Studio(this.scene, this.workshop, this.model, {super.key});
  final fs.Node model;
  final fs.Scene scene;
  final Workshop workshop;
  @override
  State<Studio> createState() => _StudioState();
}

class _StudioState extends State<Studio> with SingleTickerProviderStateMixin {
  late final Ticker ticker;
  final devices = CharacterDevices();
  final focus = FocusNode();
  late final arena = Playground(w.instance, practiceWorld());
  bool playing = false;
  void changeMode(bool next) {
    devices.reset();
    checkpoint = null;
    arena.teleport(const Placement());
    playing = next;
    if (playing) focus.requestFocus();
    final r = widget.model.rotation..setValues(0, 0, 0, 1);
    widget.model.rotation = r;
    widget.model.position = Vector3.zero();
    w.movement.restore(MovementInputs().checkpoint());
    w.action = null;
  }

  Duration? previous;
  double speed = 1.5, heading = 0, aim = 0, pitch = 0, carry = 0;
  bool scripted = true, slow = false, crouch = false, paused = false;
  Map<String, dynamic>? checkpoint;
  int jumpTicks = -1;
  late ({
    bool scripted,
    bool crouch,
    double speed,
    double heading,
    double aim,
    double pitch,
    int jumpTicks,
    double carry,
  })
  saved;
  Workshop get w => widget.workshop;
  final camera = fs.PerspectiveCamera(
    fovRadiansY: .72,
    position: Vector3(3.1, 1.35, .8),
    target: Vector3(1.5, 1.04, -2),
  );
  @override
  void initState() {
    super.initState();
    ticker = createTicker((now) {
      final dt = (now - (previous ?? now)).inMicroseconds / 1e6;
      previous = now;
      if (paused) return;
      carry += dt * (slow ? 0.25 : 1);
      for (int i = 0; i < 32 && carry >= 1 / 120; i++) {
        if (playing) {
          arena.advance(devices.read());
          final q = arena.actor.rotation;
          // The fixture includes a translated, scaled 30-degree model pivot.
          final pivot = const V3(1.5, .25, -2);
          final offset =
              pivot - q.rotate(pivot) + V3.up * (arena.actor.position.y * .75);
          widget.model.position = Vector3(offset.x, offset.y, offset.z);
          final r = widget.model.rotation..setValues(q.x, q.y, q.z, q.w);
          widget.model.rotation = r;
        } else if (scripted) {
          w.script(w.instance.stepCount % 1200);
        } else {
          final airborne = jumpTicks >= 28 && jumpTicks < 116;
          w.step(
            speed,
            heading,
            aim: aim,
            pitch: pitch,
            crouch: crouch,
            jump: jumpTicks == 0,
            grounded: !airborne,
            vertical: airborne ? 3.6 - (jumpTicks - 28) * 9.81 / 120 : 0,
          );
          if (jumpTicks >= 0 && ++jumpTicks >= 120) jumpTicks = -1;
        }
        carry -= 1 / 120;
      }
      w.instance.apply();
      setState(() {});
    })..start();
  }

  @override
  void dispose() {
    ticker.dispose();
    focus.dispose();
    w.detach();
    arena.dispose();
    widget.scene.dispose();
    super.dispose();
  }

  Widget slider(
    String name,
    double v,
    double min,
    double max,
    ValueChanged<double> set,
  ) => Row(
    children: [
      SizedBox(width: 78, child: Text(name)),
      Expanded(
        child: Slider(
          value: v,
          min: min,
          max: max,
          onChanged: (v) => setState(() {
            scripted = false;
            set(v);
          }),
        ),
      ),
      Text(v.toStringAsFixed(2)),
    ],
  );
  @override
  Widget build(BuildContext context) {
    final h = w.action;
    final controls = ListView(
      padding: const EdgeInsets.all(18),
      children: [
        Text(
          'Motion workshop',
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        SwitchListTile(
          title: const Text('Character controls'),
          value: playing,
          onChanged: (v) => setState(() => changeMode(v)),
        ),
        if (playing) ...[
          const Text(
            'Drag the view to turn. Move with WASD, hold Shift to sprint or Q to strafe. Space jumps and C toggles crouch.',
          ),
          Text(
            '${arena.physics.mode.name}   ${arena.motor.velocity.flat.length.toStringAsFixed(2)} m/s   ${arena.effects.marks.length} footfalls',
          ),
          Wrap(
            children: [
              TextButton(
                onPressed: arena.free
                    ? () {
                        arena.fall(const V3(0, 0, 5));
                        focus.requestFocus();
                      }
                    : null,
                child: const Text('Fall'),
              ),
              TextButton(
                onPressed: arena.physics.mode == PhysicalMode.resting
                    ? () {
                        arena.physics.beginRecovery(
                          arena.world,
                          arena.actor,
                          arena.motor.hull(false),
                        );
                        focus.requestFocus();
                      }
                    : null,
                child: const Text('Get up'),
              ),
              TextButton(
                onPressed: () => changeMode(true),
                child: const Text('Respawn'),
              ),
            ],
          ),
        ] else ...[
          SwitchListTile(
            title: const Text('Scripted sequence'),
            value: scripted,
            onChanged: (v) => setState(() => scripted = v),
          ),
          slider('Speed', speed, 0, 8, (v) => speed = v),
          slider('Heading', heading, -pi, pi, (v) => heading = v),
          slider('Aim yaw', aim, -1, 1, (v) => aim = v),
          slider('Aim pitch', pitch, -.7, .7, (v) => pitch = v),
          Wrap(
            spacing: 6,
            children: [
              for (final k in ['wave', 'carry', 'nod', 'hit', 'interact'])
                FilledButton.tonal(onPressed: () => w.play(k), child: Text(k)),
              TextButton(
                onPressed: () => h?.cancel(),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: jumpTicks >= 0
                    ? null
                    : () => setState(() {
                        scripted = false;
                        jumpTicks = 0;
                      }),
                child: const Text('Jump'),
              ),
              TextButton(
                onPressed: () => h?.release(),
                child: const Text('Release'),
              ),
              TextButton(
                onPressed: () => setState(() {
                  crouch = !crouch;
                  scripted = false;
                }),
                child: Text(crouch ? 'Stand' : 'Crouch'),
              ),
              TextButton(
                onPressed: () => setState(() => slow = !slow),
                child: Text(slow ? '1×' : '¼×'),
              ),
              TextButton(
                onPressed: () => setState(() => paused = !paused),
                child: Text(paused ? 'Resume' : 'Pause'),
              ),
              TextButton(
                onPressed: () => setState(() {
                  checkpoint = w.checkpoint();
                  saved = (
                    scripted: scripted,
                    crouch: crouch,
                    speed: speed,
                    heading: heading,
                    aim: aim,
                    pitch: pitch,
                    jumpTicks: jumpTicks,
                    carry: carry,
                  );
                }),
                child: const Text('Save'),
              ),
              TextButton(
                onPressed: checkpoint == null
                    ? null
                    : () => setState(() {
                        w.restore(checkpoint!);
                        scripted = saved.scripted;
                        crouch = saved.crouch;
                        speed = saved.speed;
                        heading = saved.heading;
                        aim = saved.aim;
                        pitch = saved.pitch;
                        jumpTicks = saved.jumpTicks;
                        carry = saved.carry;
                        w.instance.apply();
                      }),
                child: const Text('Restore'),
              ),
            ],
          ),
        ],
        const Divider(),
        Text(
          '${h?.name ?? "No action"}  ${h?.section ?? ""}  ${h?.status.name ?? ""}  ${((h?.weight ?? 0) * 100).round()}%',
        ),
        Text(
          'Event  ${w.last}  ${w.location?.map((e) => e.toStringAsFixed(2)).join(", ") ?? ""}',
        ),
        Text(
          'Prop activations  ${w.activations}',
          style: TextStyle(
            color: w.activations.isOdd ? Colors.amber : Colors.grey,
          ),
        ),
      ],
    );
    final view = Stack(
      fit: StackFit.expand,
      children: [
        Focus(
          focusNode: focus,
          onFocusChange: devices.focus,
          onKeyEvent: (_, event) {
            if (!playing) return KeyEventResult.ignored;
            devices.key(event);
            return KeyEventResult.handled;
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => focus.requestFocus(),
            onPanUpdate: (d) => devices.pointer(d.delta.dx),
            child: CustomPaint(painter: _View(widget.scene, camera)),
          ),
        ),
        if (w.instance.elapsedSeconds - w.footTime < .18)
          Align(
            alignment: Alignment(w.foot == 'left' ? -.14 : .14, .78),
            child: const Icon(Icons.circle, size: 14, color: Colors.amber),
          ),
        Positioned(
          left: 22,
          bottom: 22,
          child: Icon(
            Icons.inventory_2,
            color: w.activations.isOdd ? Colors.amber : Colors.grey,
            size: 36,
          ),
        ),
      ],
    );
    return Scaffold(
      body: SafeArea(
        child: MediaQuery.sizeOf(context).width < 720
            ? Column(
                children: [
                  Expanded(child: view),
                  Expanded(child: controls),
                ],
              )
            : Row(
                children: [
                  Expanded(child: view),
                  SizedBox(width: 352, child: controls),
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
    scene.render(camera, canvas, viewport: Offset.zero & size, pixelRatio: 1);
  }

  @override
  bool shouldRepaint(_View oldDelegate) => true;
}
