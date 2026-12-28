// Opt-in local validation. All user motion stays under the ignored build tree.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart' as fs;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

import '../test/graph/renderer_check.dart' show render, diff;

const directory = 'build/private-motion';

class _Files implements MotionByteSource {
  @override
  Future<Uint8List> load(String path) =>
      File('$directory/bundle/$path').readAsBytes();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('local four-take import and graph playback', (tester) async {
    await tester.runAsync(() async {
      fs.FlutterScene.ensureInitialized();
      final scene = fs.Scene();
      await fs.Scene.initializeStaticResources();
      final source = _Files();
      final library = await MotionLibrary.openImported(
        source: source,
        manifestPath: 'library.json',
      );
      final root = await fs.Node.fromGlbBytes(
        await source.load(library.characterAssetPath),
      );
      final camera = fs.PerspectiveCamera(
        fovRadiansY: .77,
        position: Vector3(1.05, 1.08, 3.55),
        target: Vector3(0, 1.06, 0),
      );
      final dir = Directory('$directory/frames')..createSync(recursive: true);
      final empty = await render(scene, camera, '$directory/empty.png');
      final rig = library.skeleton;
      final binding = FlutterSceneBinding.bind(
        modelRoot: root,
        skeleton: rig,
        scene: scene,
      );
      scene.add(root);
      final roles = ['stand', 'walk', 'turn', 'jump'];
      final graph = AnimationGraph(
        id: 'local',
        nodes: [
          for (final role in roles)
            Clip(role, role, mode: role == 'walk' ? 'loop' : 'hold'),
          StateMachine(
            'body',
            'stand',
            {for (final role in roles) role: role},
            [
              Transition(
                'standUp',
                'stand',
                'walk',
                exit: .98,
                inertia: const InertialBlend(.28),
              ),
              Transition(
                'pivot',
                'walk',
                'turn',
                exit: 1.9,
                inertia: const InertialBlend(.26),
              ),
              Transition(
                'jump',
                'turn',
                'jump',
                exit: .91,
                inertia: const InertialBlend(.22),
              ),
              Transition(
                'back',
                'jump',
                'walk',
                exit: .94,
                inertia: const InertialBlend(.22),
              ),
            ],
          ),
        ],
        output: 'body',
      );
      await library.preload(roles);
      final player = graph
          .compile(skeleton: rig, library: library)
          .createInstance(binding: binding);
      final log = <Object>[], states = <String>{};
      player.listen((e) {
        if (e.kind == 'enter') {
          states.add(e.id);
          log.add(e.toJson());
        }
      });
      final peaks = <String, int>{};
      final heights = <String, List<double>>{};
      Uint8List? first;
      for (int f = 0; f < 390; f++) {
        for (int j = 0; j < 4; j++) {
          player.step(1 / 120);
          // Hip-local +Y should stay in the upper hemisphere even at
          // a near-180 degree yaw reversal followed by the jump.
          final q = player.pose.rotations;
          final up = 1 - 2 * (q[0] * q[0] + q[2] * q[2]);
          expect(
            up,
            greaterThan(.5),
            reason: 'hip inversion at tick ${4 * f + j}',
          );
        }
        player.apply();
        final image = await render(
          scene,
          camera,
          '${dir.path}/${f.toString().padLeft(4, "0")}.png',
        );
        first ??= image;
        final String name = player.inspect()['nodes']['body']['state'];
        final changed = diff(first, image);
        if (changed > (peaks[name] ?? 0)) peaks[name] = changed;
        final foreground = diff(empty, image);
        expect(foreground, greaterThan(256), reason: 'frame $f ($name)');
        final hips = player.pose.translations.sublist(0, 3);
        (heights[name] ??= []).add(hips[1]);
        expect(hips[2].abs(), lessThan(.25), reason: 'in-place frame $f');
        log.add({
          'frame': f,
          'state': name,
          'pixels': foreground,
          'changed': changed,
          'hips': hips,
          'orientation': player.pose.rotations.sublist(0, 4),
        });
      }
      File('$directory/playback.json').writeAsStringSync(jsonEncode(log));
      expect(states, containsAll(roles));
      for (final k in roles) {
        expect(peaks[k], greaterThan(256));
      }
      // These bounds are specific to the four supplied Y Bot takes.
      expect(heights['walk'], everyElement(inInclusiveRange(.85, 1.1)));
      expect(heights['stand']!.first, lessThan(.2));
      expect(heights['stand']!.last, greaterThan(.9));
      expect(heights['jump'], contains(greaterThan(1.2)));
      expect(binding.presentedCommitCount, 390);
      player.dispose();
      library.dispose();
      scene.dispose();
    });
  }, timeout: const Timeout(Duration(minutes: 4)));
}
