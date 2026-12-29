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

Future<Uint8List> captureScene(fs.Scene scene) async {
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
  try {
    final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    return Uint8List.fromList(
      rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes),
    );
  } finally {
    image.dispose();
    picture.dispose();
  }
}

double maxPoseDifference(List<double> a, List<double> b) {
  var worst = 0.0;
  for (var i = 0; i < a.length; i++) {
    final delta = (a[i] - b[i]).abs();
    if (delta > worst) worst = delta;
  }
  return worst;
}

int changedPixels(Uint8List a, Uint8List b) {
  if (a.length != b.length) throw StateError('image size mismatch');
  var changed = 0;
  for (var i = 0; i < a.length; i += 4) {
    if ((a[i] - b[i]).abs() > 8 ||
        (a[i + 1] - b[i + 1]).abs() > 8 ||
        (a[i + 2] - b[i + 2]).abs() > 8 ||
        (a[i + 3] - b[i + 3]).abs() > 8) {
      changed++;
    }
  }
  return changed;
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
      expect(library.clipIds, ['idle', 'jump', 'run', 'walk']);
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
        images.add(await captureScene(scene));
      }
      final idleRunChanged = changedPixels(images[1], images[3]);
      expect(idleRunChanged, greaterThan(100));
      expect(images.last, isNot(orderedEquals(images[1])));
      expect(binding.presentedCommitCount, 4);
      final commitsBeforeBadReplacement = binding.commitCount;
      // An invalid replacement reports the exact mismatch and leaves the
      // rendered running instance intact and usable.
      final badPlan = AnimationGraph(
        id: 'consumer',
        output: 'idle',
        inputs: [
          Parameter('signed', ParameterKind.scalar, 0, min: -5, max: 5),
          Parameter('extra', ParameterKind.boolean, false),
        ],
        nodes: [Clip('idle', 'idle')],
      ).compile(skeleton: library.skeleton, library: library);
      final checkpointBefore = i.checkpoint();
      SceneLocomotionException? rejection;
      try {
        i.replaceGraph(badPlan);
      } catch (error) {
        if (error is SceneLocomotionException) {
          rejection = error;
        } else {
          rethrow;
        }
      }
      expect(rejection, isNotNull);
      final diagnostic = rejection!.diagnostics.single;
      expect(diagnostic.stage, 'graph');
      expect(diagnostic.code, 'invalid_graph_field');
      expect(diagnostic.fieldPath, 'replacement');
      expect(diagnostic.severity, DiagnosticSeverity.error);
      expect(
        diagnostic.message,
        contains('incompatible graph or parameter layout'),
      );
      expect(jsonEncode(i.checkpoint()), jsonEncode(checkpointBefore));
      expect(binding.commitCount, commitsBeforeBadReplacement);
      final intact = await captureScene(scene);
      final intactChanged = changedPixels(intact, images.last);
      expect(intactChanged, 0);
      expect(binding.commitCount, commitsBeforeBadReplacement);
      i.set('signed', -2);
      i.step(.25);
      expect(i.apply(), isTrue);
      expect(binding.commitCount, commitsBeforeBadReplacement + 1);
      final continued = await captureScene(scene);
      final continuedChanged = changedPixels(continued, intact);
      expect(continuedChanged, greaterThan(idleRunChanged ~/ 2));
      // ignore: avoid_print
      print(
        'CONSUMER_BAD_REPLACEMENT ${diagnostic.stage}/${diagnostic.code}/'
        '${diagnostic.fieldPath} intactChanged=$intactChanged '
        'continuedChanged=$continuedChanged idleRunChanged=$idleRunChanged',
      );
      i.dispose();
      // An unfamiliar serialized state graph uses the additional animation-only
      // jump source on the same skinned mesh without touching engine source.
      final unfamiliar = AnimationGraph(
        id: 'unfamiliar',
        output: 'machine',
        inputs: [Parameter('gate', ParameterKind.boolean, false)],
        nodes: [
          Clip('base', 'idle'),
          Clip('jump', 'jump', rate: 1.25),
          StateMachine(
            'machine',
            'rest',
            {'rest': 'base', 'play': 'jump'},
            [
              Transition(
                'go',
                'rest',
                'play',
                when: {
                  'eq': ['gate', true],
                },
              ),
            ],
          ),
        ],
      );
      final unfamiliarBinding = FlutterSceneBinding.bind(
        modelRoot: model,
        skeleton: library.skeleton,
        scene: scene,
      );
      final unfamiliarInstance =
          AnimationGraph.fromJson(jsonDecode(unfamiliar.encode()))
              .compile(skeleton: library.skeleton, library: library)
              .createInstance(binding: unfamiliarBinding);
      unfamiliarInstance.step(.2);
      expect(unfamiliarInstance.apply(), isTrue);
      final restTrace = unfamiliarInstance.inspect();
      expect(restTrace['nodes']['machine']['state'], 'rest');
      expect(restTrace['samples'], contains('base'));
      final restPose = <double>[
        ...unfamiliarInstance.pose.translations,
        ...unfamiliarInstance.pose.rotations,
      ];
      final restImage = await captureScene(scene);
      final restCommits = unfamiliarBinding.commitCount;
      unfamiliarInstance.set('gate', true);
      unfamiliarInstance.step(.25);
      final unfamiliarTrace = unfamiliarInstance.inspect();
      expect(unfamiliarTrace['nodes']['machine']['state'], 'play');
      expect(unfamiliarTrace['samples'], contains('jump'));
      expect(
        unfamiliarInstance.pose.rotations.every((x) => x.isFinite),
        isTrue,
      );
      final jumpPose = <double>[
        ...unfamiliarInstance.pose.translations,
        ...unfamiliarInstance.pose.rotations,
      ];
      expect(jumpPose, isNot(orderedEquals(restPose)));
      final poseDelta = maxPoseDifference(jumpPose, restPose);
      expect(poseDelta, greaterThan(.05));
      expect(unfamiliarInstance.apply(), isTrue);
      expect(unfamiliarBinding.commitCount, restCommits + 1);
      final jumpImage = await captureScene(scene);
      final jumpChanged = changedPixels(jumpImage, restImage);
      expect(jumpChanged, greaterThan(idleRunChanged * 4));
      // ignore: avoid_print
      print(
        'CONSUMER_JUMP_RENDER changedPixels=$jumpChanged '
        'poseDelta=$poseDelta poseValues=${jumpPose.length}',
      );
      unfamiliarInstance.dispose();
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
