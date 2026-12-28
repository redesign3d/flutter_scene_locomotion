import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_scene/scene.dart' as fs;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'package:vector_math/vector_math.dart' show Vector3;
import '../test/world/replay.dart';
import '../test/world/skin.dart';
import '../test/graph/renderer_check.dart' show render, diff;
// The consumer depends on this package. A dependency back creates a cycle.
// ignore: avoid_relative_lib_imports
import '../example/lib/scenarios/gameplay.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    '045 skinned gameplay on both builds with independent bind matrices',
    (tester) async {
      await tester.runAsync(() async {
        fs.FlutterScene.ensureInitialized();
        await fs.Scene.initializeStaticResources();
        for (final ratio in [1.0, 1.25]) {
          final dir = Directory('build/world-evidence/actor-$ratio')
            ..createSync(recursive: true);
          final rig = workshopRig(ratio), scene = fs.Scene();
          final camera = fs.PerspectiveCamera(
            fovRadiansY: .98,
            position: ratio == 1
                ? Vector3(1.3, 1.4, -3.6)
                : Vector3(3.9, 1.35, -.3),
            target: Vector3(0, 1.45, 0),
          );
          final empty = await render(scene, camera, '${dir.path}/empty.png');
          final node = await fs.Node.fromGlbBytes(skin(rig));
          scene.add(node);
          final bind = FlutterSceneBinding.bind(
            modelRoot: node,
            skeleton: rig,
            scene: scene,
          );
          final game = Playground(
            compileWorkshop(rig).createInstance(binding: bind),
            practiceWorld(),
          );
          final counts = <int>[];
          for (int tick = 0; tick < 1560; tick++) {
            playStep(game, tick);
            if (tick % 4 != 3) continue;
            final p = game.actor.position;
            node.position = Vector3(0, p.y, 0);
            final rotation = node.rotation, q = game.actor.rotation;
            rotation.setValues(q.x, q.y, q.z, q.w);
            node.rotation = rotation;
            expect(game.instance.apply(), isTrue);
            final image = await render(
              scene,
              camera,
              '${dir.path}/${counts.length.toString().padLeft(4, '0')}.png',
            );
            counts.add(diff(empty, image));
          }
          expect(counts.reduce(min), greaterThan(150));
          File('build/world-evidence/045-gpu-$ratio.json').writeAsStringSync(
            jsonEncode({'ratio': ratio, 'hz': 30, 'pixels': counts}),
          );
          game.dispose();
        }
      });
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
