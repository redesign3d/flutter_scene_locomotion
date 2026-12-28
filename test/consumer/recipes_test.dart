import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
// ignore: avoid_relative_lib_imports
import '../../example/lib/recipes.dart';
import '../library/library_test_support.dart';

void main() {
  test('053 consumer recipes execute against public entry points', () {
    final rig = buildLibrarySkeleton(),
        idle = buildLibraryClip(rig, 'idle'),
        wave = buildLibraryClip(rig, 'wave', targetY: 2);
    final actor = playOne(rig, idle)..step(.1);
    expect(actor.pose.translations[1], closeTo(.1, 1e-6));
    actor.dispose();
    final prop = gate(rig, idle, wave)
      ..set('key', true)
      ..set('distance', 1.0)
      ..step(.2);
    expect(prop.inspect()['nodes']['gate']['state'], 'open');
    prop.dispose();
    final chain = tail(rig, ['root', 'spine'])..step(.1);
    final save = chain.checkpoint();
    chain.step(.1);
    final angle = chain.pose.rotations[1];
    expect(angle.abs(), isPositive);
    chain.restore(save);
    chain.step(.1);
    expect(chain.pose.rotations[1], angle);
    chain.dispose();
    final player = layeredSearch(
      rig,
      idle,
      [PoseSource(buildLibraryClip(rig, 'take'), velocity: V3.forward)],
      wave,
      'spine',
    );
    final detach = routeFootsteps(player, (_, _) {});
    player.matchIntent('search', localVelocity: V3.forward);
    player.playMontage('use');
    player.step(.01);
    expect(player.activeActions, 1);
    expect(player.matchStatus('search')['clip'], 'take');
    detach();
    player.dispose();
  });
}
