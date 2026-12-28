import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter_scene/scene.dart' as fs;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'package:vector_math/vector_math.dart' show Vector3;
// The consumer depends on this package. A dev dependency back would form a cycle.
// ignore: avoid_relative_lib_imports
import '../../example/lib/scenarios/actions.dart';
// The consumer depends on this package. A dev dependency back would form a cycle.
// ignore: avoid_relative_lib_imports
import '../../example/lib/actor.dart';

// A second, slimmer mesh sharing the same rig and bind matrices. The CC0
// fixture has tightly packed float positions and axis-aligned face normals.
Uint8List _alternateModel(Uint8List original) {
  final data = ByteData.sublistView(original);
  final end = 20 + data.getUint32(12, Endian.little);
  final doc = jsonDecode(utf8.decode(original.sublist(20, end)));
  final binary = ByteData.sublistView(
    Uint8List.fromList(original.sublist(end)),
  );
  final modified = <int>{};
  for (final primitive in doc['meshes'][0]['primitives']) {
    final int index = primitive['attributes']['POSITION'];
    if (!modified.add(index)) continue;
    final a = doc['accessors'][index];
    final v = doc['bufferViews'][a['bufferView']];
    expect(a['componentType'], 5126);
    expect(v['byteStride'] ?? 12, 12);
    final int offset =
        8 + (v['byteOffset'] as int) + (a['byteOffset'] as int? ?? 0);
    for (int i = 0; i < a['count']; i++) {
      final x = offset + i * 12;
      binary.setFloat32(
        x,
        .8 * binary.getFloat32(x, Endian.little),
        Endian.little,
      );
    }
    for (final key in ['min', 'max']) {
      a[key][0] *= .8;
    }
  }
  doc['materials'][0]['pbrMetallicRoughness']['baseColorFactor'] = [
    .18,
    .52,
    .85,
    1,
  ];
  final json = utf8.encode(jsonEncode(doc));
  final padded = (json.length + 3) & ~3;
  final result = Uint8List(20 + padded + binary.lengthInBytes)
    ..setRange(0, 20, original)
    ..fillRange(20, 20 + padded, 32)
    ..setRange(20, 20 + json.length, json)
    ..setRange(
      20 + padded,
      20 + padded + binary.lengthInBytes,
      binary.buffer.asUint8List(),
    );
  ByteData.sublistView(result)
    ..setUint32(8, result.length, Endian.little)
    ..setUint32(12, padded, Endian.little);
  return result;
}

Future<Uint8List> render(
  fs.Scene scene,
  fs.PerspectiveCamera camera,
  String path,
) async {
  final recorder = ui.PictureRecorder();
  scene.render(
    camera,
    ui.Canvas(recorder),
    viewport: const ui.Rect.fromLTWH(0, 0, 480, 360),
    pixelRatio: 1,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(480, 360);
  picture.dispose();
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    await File(path).writeAsBytes(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    );
    final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    return Uint8List.fromList(
      rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes),
    );
  } finally {
    image.dispose();
  }
}

int diff(Uint8List a, Uint8List b) {
  int count = 0;
  for (var j = 0; j < a.length; j += 4) {
    for (int c = 0; c < 4; c++) {
      if ((a[j + c] - b[j + c]).abs() > 12) {
        count++;
        break;
      }
    }
  }
  return count;
}

// A single-frame reset can disappear between 30 Hz captures. Present every
// 120 Hz simulation pose through the same skin, camera and render target as
// the unanimated control, including the first frame after each interruption.
Future<void> _interruptions(
  fs.Scene scene,
  fs.PerspectiveCamera camera,
  fs.Node root,
  SkeletonDefinition rig,
  List<MotionClip> takes,
  Uint8List empty,
  String dir,
) async {
  final binding = FlutterSceneBinding.bind(
    modelRoot: root,
    skeleton: rig,
    scene: scene,
  );
  binding.resetToRest();
  final bind = await render(scene, camera, '$dir/rest.png');
  expect(diff(empty, bind), greaterThan(256));
  final noise = diff(bind, await render(scene, camera, '$dir/rest-repeat.png'));
  const commands = {12: 'run', 54: 'stop', 60: 'react', 70: 'recover'};
  const states = ['walk', 'run', 'stop', 'react', 'recover'];
  final player = AnimationGraph(
    id: 'interrupt',
    output: 'motion',
    inputs: [
      for (final k in commands.values)
        Parameter(k, ParameterKind.trigger, false),
    ],
    nodes: [
      Clip('walk', 'walk'),
      Clip(
        'run',
        'run',
        events: [
          {'id': 'ghost', 'time': .36},
        ],
      ),
      Clip('stop', 'stopLeft'),
      Clip('low', 'crouch.right'),
      Clip('hit', 'hit'),
      LayeredBlend('react', 'low', [AdditiveLayer('hit')]),
      Clip('recover', 'jog'),
      StateMachine(
        'motion',
        'walk',
        {for (final k in states) k: k},
        [
          for (int j = 1; j < states.length; j++)
            Transition(
              'to.${states[j]}',
              states[j - 1],
              states[j],
              when: {'trigger': states[j]},
              fade: j == 1 ? 1 : .15,
              inertia: j == 2 || j == 3 ? const InertialBlend(.15) : null,
            ),
        ],
      ),
    ],
  ).compile(skeleton: rig, clips: takes).createInstance(binding: binding);
  final entries = <String>[], changes = <int>[];
  player.listen((e) {
    if (e.kind == 'enter') entries.add(e.id);
    expect(e.id, isNot('ghost'));
  });
  Directory('$dir/interruption').createSync(recursive: true);
  for (int tick = 0; tick < 120; tick++) {
    if (commands[tick] case final String target) player.trigger(target);
    player.step(1 / 120);
    if (tick >= 54) expect(player.inspect()['samples'], isNot(contains('run')));
    player.apply();
    final frame = await render(
      scene,
      camera,
      '$dir/interruption/${tick.toString().padLeft(4, "0")}.png',
    );
    expect(diff(empty, frame), greaterThan(256));
    final delta = diff(bind, frame);
    expect(delta, greaterThan(32 + noise), reason: 'rest pose at tick $tick');
    changes.add(delta);
  }
  expect(entries, states);
  player.dispose();
  File('$dir/023-visible.json').writeAsStringSync(
    jsonEncode({
      'hz': 120,
      'commands': commands.map((k, v) => MapEntry(k.toString(), v)),
      'states': entries,
      'restRepeat': noise,
      'changedFromRest': changes,
    }),
  );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    '028/035 scripted gameplay, live model replacement and articulated playback',
    (tester) async {
      await tester.runAsync(() async {
        fs.FlutterScene.ensureInitialized();
        final scene = fs.Scene();
        await fs.Scene.initializeStaticResources();
        expect(fs.Scene.isReadyToRender, true);
        final camera = fs.PerspectiveCamera(
          fovRadiansY: .72,
          position: Vector3(3.1, 1.35, .8),
          target: Vector3(1.5, 1.04, -2),
        );
        const dir = 'build/graph-evidence';
        Directory('$dir/movie').createSync(recursive: true);
        final empty = await render(scene, camera, '$dir/empty.png');
        final bytes = File(
          'test/fixtures/workshop/actor.glb',
        ).readAsBytesSync();
        final root = await fs.Node.fromGlbBytes(bytes);
        final rig = actorRig(
          root,
          List<String>.from(
            jsonDecode(
              File('test/fixtures/workshop/joints.json').readAsStringSync(),
            ),
          ),
        );
        final takes = workshopTakes(rig);
        final graph = AnimationGraph.fromJson(
          jsonDecode(
            File('example/assets/graphs/workshop.json').readAsStringSync(),
          ),
        );
        expect(graph.encode(), makeGraph().encode());
        final plan = graph.compile(skeleton: rig, clips: takes);
        final actorNode = fs.Node(name: 'Actor')..add(root);
        scene.add(actorNode);
        await _interruptions(scene, camera, root, rig, takes, empty, dir);
        final binding = FlutterSceneBinding.bind(
          modelRoot: root,
          skeleton: rig,
          scene: scene,
        );
        final instance = plan.createInstance(binding: binding, id: 'demo');
        final demo = Workshop(instance), log = <Object>[], states = <String>{};
        instance.listen((e) {
          if (e.kind != 'update') log.add(e.toJson());
          if (e.kind == 'enter') states.add(e.id);
        });
        Uint8List? first;
        int maximum = 0, frames = 0;
        for (int tick = 0; tick < 1200; tick++) {
          demo.script(tick);
          if (tick == 450) expect(demo.activations, 0);
          if (tick % 4 != 3) continue;
          instance.apply();
          final pixels = await render(
            scene,
            camera,
            '$dir/movie/${frames.toString().padLeft(4, "0")}.png',
          );
          expect(diff(empty, pixels), greaterThan(256));
          first ??= pixels;
          final d = diff(first, pixels);
          if (d > maximum) maximum = d;
          frames++;
        }
        expect(maximum, greaterThan(256));
        expect(demo.activations, 1);
        expect(
          states,
          containsAll([
            'anticipate',
            'takeoffMoving',
            'rise',
            'apex',
            'fall',
            'land',
          ]),
        );
        final beforeSwap = await render(scene, camera, '$dir/before-swap.png');
        final other = await fs.Node.fromGlbBytes(_alternateModel(bytes));
        actorNode.remove(root);
        actorNode.add(other);
        binding.rebind(other);
        instance.apply();
        final frame = await render(scene, camera, '$dir/rebound.png');
        expect(diff(empty, frame), greaterThan(256));
        final meshDifference = diff(beforeSwap, frame);
        expect(meshDifference, greaterThan(256));
        final activations = demo.activations;
        final reference = jsonEncode(log);
        final expected = instance.pose.rotations.toList();
        log.clear();
        demo.detach();
        instance.reset();
        final replay = Workshop(instance);
        int repeated = 0;
        for (int tick = 0; tick < 1200; tick++) {
          replay.script(tick);
          if (tick == 450) expect(replay.activations, 0);
          if (tick % 40 != 39) continue;
          instance.apply();
          final image = await render(scene, camera, '$dir/second-$tick.png');
          expect(diff(empty, image), greaterThan(256));
          repeated++;
        }
        expect(replay.activations, 1);
        expect(jsonEncode(log), reference);
        expect(instance.pose.rotations, expected);
        instance.dispose();
        final embedded = EmbeddedAnimationAdapter.convertAll(
          modelRoot: other,
          skeleton: rig,
        );
        final walk = embedded.firstWhere((c) => c.id == 'Walk');
        final compressed = MotionClipCodec.decode(
          MotionClipCodec.encodeCompressed(walk, skeleton: rig),
          skeleton: rig,
        );
        final side = fs.PerspectiveCamera(
          fovRadiansY: .72,
          position: Vector3(4.6, 1.35, -2.4),
          target: Vector3(1.5, 1.04, -2),
        );
        final comparison = <int>[];
        final originals = <Uint8List>[];
        for (final take in [walk, compressed]) {
          final folder = identical(take, walk) ? 'original' : 'codec2';
          Directory('$dir/$folder').createSync(recursive: true);
          final b = FlutterSceneBinding.bind(
            modelRoot: other,
            skeleton: rig,
            scene: scene,
          );
          final actor = AnimationGraph(
            id: 'codec',
            output: 'play',
            nodes: [Clip('play', take.id)],
          ).compile(skeleton: rig, clips: [take]).createInstance(binding: b);
          for (int j = 0; j < 90; j++) {
            actor.step(1 / 30);
            actor.apply();
            final image = await render(
              scene,
              side,
              '$dir/$folder/${j.toString().padLeft(4, "0")}.png',
            );
            expect(diff(empty, image), greaterThan(256));
            if (identical(take, walk)) {
              originals.add(image);
            } else {
              comparison.add(diff(originals[j], image));
            }
          }
          actor.dispose();
        }
        expect(comparison, hasLength(90));
        expect(diff(originals.first, originals[14]), greaterThan(256));
        File('$dir/workshop.json').writeAsStringSync(
          jsonEncode({
            'frames': frames,
            'maxDelta': maximum,
            'compressionPixelDeltas': comparison,
            'states': states.toList(),
            'takes': takes.length,
            'activations': activations,
            'secondMeshChangedPixels': meshDifference,
            'secondModelSamples': repeated,
            'secondModelActivations': replay.activations,
            'events': log,
          }),
        );
        scene.dispose();
      });
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
