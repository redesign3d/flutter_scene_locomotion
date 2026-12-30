# Your first character

[Locomotion](README.md) / Getting started

This example loads a supplied KayKit knight, samples the embedded walk and gives a graph sole control over the skeleton. The model stays in place. That lets you inspect the asset, binding and pose before adding any movement code.

## Bring the sample assets across

From the `motion_demo` folder created in [Installation](Installation.md), copy the model, its list of joint paths and the small example function that builds this particular rig.

```sh
mkdir -p assets/models
cp ../flutter_scene_locomotion/example/assets/models/knight.glb assets/models/
cp ../flutter_scene_locomotion/example/assets/models/paths.json assets/models/
cp ../flutter_scene_locomotion/example/lib/actor.dart lib/actor.dart
```

Find the top-level `flutter:` section near the bottom of `pubspec.yaml`. Add `assets:` alongside `uses-material-design:`, keeping just one of each key. If you already have an asset list, append the directory to it.

```yaml
flutter:
  uses-material-design: true
  assets:
    - assets/models/
```

The [rig helper](../../example/lib/actor.dart) reads rest transforms along the paths supplied for these [workshop assets](../../example/assets/models/README.md). It is example content. For a different model use its own mapping or the skeleton produced by the [importer](Importing-motion.md).

## Display the walk

Replace the entire contents of `lib/main.dart` with this file. Keep `actor.dart` alongside it.

```dart
import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_scene/scene.dart' as fs;
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart' as lm;
import 'package:vector_math/vector_math.dart' show Vector3;
import 'actor.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await fs.Scene.initializeStaticResources();
  final scene = fs.Scene();
  scene.directionalLight = fs.DirectionalLight(
    direction: Vector3(-.55, -1, -.38),
    intensity: 3,
  );

  final source = lm.FlutterAssetMotionByteSource();
  final model = await fs.Node.fromGlbBytes(
    await source.load('assets/models/knight.glb'),
  );
  // The KayKit GLB stores several alternative props in each hand.
  // Keep the slot joints in the rig and leave both hands empty.
  model.getChildByName('handslot.l')?.removeAll();
  model.getChildByName('handslot.r')?.removeAll();

  final paths = List<String>.from(
    jsonDecode(await rootBundle.loadString('assets/models/paths.json')),
  );
  final rig = actorRig(model, paths);
  final walk = model.findAnimationByName('Walking_A');
  if (walk == null) throw StateError('Expected the workshop walking take');
  final take = lm.EmbeddedAnimationAdapter.convertAnimation(
    modelRoot: model,
    skeleton: rig,
    animation: walk,
    id: 'walk',
    sampleRateHz: 30,
  );
  final plan = lm.AnimationGraph(
    id: 'first-walk',
    nodes: [lm.Clip('loop', take.id)],
    output: 'loop',
  ).compile(skeleton: rig, clips: [take]);

  final binding = lm.FlutterSceneBinding.bind(
    modelRoot: model,
    skeleton: rig,
    scene: scene,
  );
  scene.add(model);
  final player = plan.createInstance(binding: binding);
  runApp(MaterialApp(home: WalkView(scene, player)));
}

class WalkView extends StatefulWidget {
  const WalkView(this.scene, this.player, {super.key});
  final fs.Scene scene;
  final lm.AnimationInstance player;

  @override
  State<WalkView> createState() => _WalkViewState();
}

class _WalkViewState extends State<WalkView> {
  final camera = fs.PerspectiveCamera(
    position: Vector3(2, 1.8, 4),
    target: Vector3(0, 1.3, 0),
    fovRadiansY: .85,
    fovFar: 100,
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    body: fs.SceneView(
      widget.scene,
      camera: camera,
      onTick: (elapsed, seconds) {
        widget.player.update(seconds);
      },
    ),
  );

  @override
  void dispose() {
    widget.player.dispose();
    widget.scene.dispose();
    super.dispose();
  }
}
```

## Run in Chrome

From `motion_demo`, after saving both the manifest and the Dart files, run

```sh
flutter pub get
flutter run -d chrome
```

Look for a full-body knight walking in place. Watch the hands and feet alternate while the character stays centered. This example has no floor, controls or camera movement.

| First stride | Opposite foot forward |
| --- | --- |
| ![A knight mid-stride with one boot raised](../images/first-walk-1.png) | ![The same knight with arms and legs in the opposite phase](../images/first-walk-2.png) |

*Captured in Chrome using Flutter 3.50.4 and Flutter Scene 0.25.1.*

If Flutter cannot load an asset, check that the paths start at the app's `assets/models/` directory and restart the app after editing the manifest. If you see several swords or a warning about overlapping shields, check the two `removeAll()` calls. They detach only the optional props in this model's hand slots. Removing the slots themselves would break the joint paths in `paths.json`.

## What is happening?

The GLB contains an engine animation named `Walking_A`. The adapter converts it once. The graph refers to the converted clip by its new ID `walk`. The output node is named `loop`. These three names identify different things.

The scene binding writes joint transforms. `update` consumes elapsed seconds in fixed steps and presents the pose. Try selecting `Idle` or `Running_A` instead of `Walking_A` and restarting. A change of pose with a stationary root is expected. For displacement, continue to [Movement and collision](Movement-and-collision.md).

For a route that can close during loading, handle exceptions during setup and release partially created resources. This example creates its single scene before mounting the app. A shared scene stays with its host when the character is removed.

---

← [Installation](Installation.md) · [Core concepts](Core-concepts.md) →
