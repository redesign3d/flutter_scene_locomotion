import 'package:flutter_scene/scene.dart' as fs;
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:motion_workshop/scenarios/session.dart';
import 'package:motion_workshop/scenarios/showcase.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  fs.FlutterScene.ensureInitialized();
  testWidgets('Only a solved reach opens the workshop door across rewind', (tester) async {
    await fs.Scene.initializeStaticResources();
    final s = Session(await Showcase.load());
    addTearDown(s.dispose);
    void advance(int count) {
      for (var i = 0; i < count; i++) { s.step(); }
    }

    s.reset(Course.door);
    s.useSearch = false;
    advance(18);
    final restore = s.arena.checkpoint();
    final checkpoint = s.workshop.checkpoint(), tick = s.tick;
    void rewind() {
      restore();
      s.workshop.restore(checkpoint);
      s.tick = tick;
    }

    s.reach();
    advance(180);
    final activation = s.workshop.activationTick;
    expect(s.workshop.activations, 1);
    expect(activation, greaterThan(0));
    rewind();
    s.reach();
    advance(180);
    expect(s.workshop.activations, 1);
    expect(s.workshop.activationTick, activation);

    rewind();
    s.reach();
    advance(4);
    s.arena.cancelReach();
    advance(176);
    expect(s.workshop.activations, 0);

    rewind();
    final barrier = Solid('reach obstacle', const V3(-1,0,-.50), const V3(1,2,-.37));
    s.world.solids.add(barrier);
    s.warpDistance = 1.25;
    s.reach();
    advance(180);
    expect(s.workshop.handTicks, greaterThan(0));
    expect(s.workshop.activations, 0);
  });
}
