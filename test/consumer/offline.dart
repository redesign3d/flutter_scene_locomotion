// The harness changes only these paths inside the disposable app.
// ignore: avoid_relative_lib_imports
import '../../example/lib/actor.dart';
// ignore: avoid_relative_lib_imports
import '../../example/lib/scenarios/actions.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'package:flutter_scene/scene.dart' as fs;
import 'package:vector_math/vector_math.dart' show Vector3;
import 'dart:ui' as ui;

class Source implements MotionByteSource {
  @override
  Future<Uint8List> load(String path) => File('bundle/$path').readAsBytes();
}

class Hinge extends PoseExtension {
  @override
  void evaluate(List<PoseView> sources, PoseBuffer output) {
    final t = sources.single.translations;
    output.setTranslation(0, t[0] + .25, t[1], t[2]);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('consuming application imports and renders real graph motion', (
    tester,
  ) async {
    await tester.runAsync(() async {
      fs.FlutterScene.ensureInitialized();
      final scene = fs.Scene();
      await fs.Scene.initializeStaticResources();
      final library = await MotionLibrary.openImported(
        source: Source(),
        manifestPath: 'library.json',
      );
      final model = await fs.Node.fromGlbBytes(
        await Source().load(library.characterAssetPath),
      );
      scene.add(model);
      final binding = FlutterSceneBinding.bind(
        modelRoot: model,
        skeleton: library.skeleton,
        scene: scene,
      );
      final g = AnimationGraph(
        id: 'consumer',
        output: 'speed',
        inputs: [Parameter('signed', ParameterKind.scalar, 0, min: -5, max: 5)],
        nodes: [
          Clip('idle', 'idle'),
          Clip('reverse', 'walk', rate: -1),
          Clip('walk', 'walk'),
          Clip('run', 'run'),
          BlendSpace1D('speed', 'signed', {
            'reverse': -2,
            'idle': 0,
            'walk': 2,
            'run': 5,
          }),
        ],
      );
      final plan = AnimationGraph.fromJson(
        jsonDecode(g.encode()),
      ).compile(skeleton: library.skeleton, library: library);
      final i = plan.createInstance(binding: binding);
      await library.preload(library.clipIds);
      final images = <Uint8List>[];
      for (final speed in [-2, 0, 2, 5]) {
        i.set('signed', speed);
        i.step(.25);
        expect(i.apply(), isTrue);
        final recorder = ui.PictureRecorder();
        scene.render(
          fs.PerspectiveCamera(
            fovRadiansY: .68,
            position: Vector3(1.9, 1.3, 3.8),
            target: Vector3(.1, .85, 0),
          ),
          ui.Canvas(recorder),
          viewport: const ui.Rect.fromLTWH(0, 0, 480, 360),
          pixelRatio: 1,
        );
        final picture = recorder.endRecording();
        final image = await picture.toImage(480, 360);
        final rgba = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        images.add(
          Uint8List.fromList(
            rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes),
          ),
        );
        image.dispose();
        picture.dispose();
      }
      expect(images.last, isNot(orderedEquals(images[1])));
      expect(binding.presentedCommitCount, 4);
      i.dispose();
      // A prop graph with a versioned, app-defined procedural node.
      final registry = GraphRegistry(
        nodes: {
          'hinge@1': ExtensionFactory(
            inputs: 1,
            fields: {},
            validate: (_, _) {},
            create: (_, _) => Hinge(),
          ),
        },
      );
      final prop = AnimationGraph(
        id: 'prop',
        nodes: [
          Clip('idle', 'idle'),
          PoseNode('hinge', 'hinge@1', {
            'inputs': ['idle'],
          }),
        ],
        output: 'hinge',
      );
      final lever =
          AnimationGraph.fromJson(jsonDecode(prop.encode()), registry: registry)
              .compile(
                skeleton: library.skeleton,
                library: library,
                registry: registry,
              )
              .createInstance();
      lever.step(.1);
      final saved = lever.checkpoint();
      lever.step(.2);
      final x = lever.pose.translations[0];
      lever.restore(saved);
      lever.step(.2);
      expect(lever.pose.translations[0], x);
      lever.dispose();
      // The separate, skinned workshop supplies the jump take. Exercise the
      // serialized recipe in this clean consumer, including contact feedback.
      final bytes = File('fixtures/workshop/actor.glb').readAsBytesSync();
      final actor = await fs.Node.fromGlbBytes(bytes);
      final rig = actorRig(
        actor,
        List<String>.from(
          jsonDecode(File('fixtures/workshop/joints.json').readAsStringSync()),
        ),
      );
      final recipe = AnimationGraph.fromJson(
        jsonDecode(File('assets/graphs/workshop.json').readAsStringSync()),
      );
      final runner = recipe
          .compile(skeleton: rig, clips: workshopTakes(rig))
          .createInstance();
      final w = Workshop(runner);
      int launches = 0;
      runner.listen((e) {
        if (e.id == 'launch') launches++;
      });
      for (int tick = 0; tick < 1200; tick++) {
        w.script(tick);
      }
      expect(launches, 1);
      expect(w.activations, 1);
      runner.dispose();
      library.dispose();
      scene.dispose();
    });
  });
}
