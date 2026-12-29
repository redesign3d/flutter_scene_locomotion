import 'dart:convert';
import 'dart:math';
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
    for (int i = 0; i < 30; i++) {
      player.step(.01);
      expect(player.matchStatus('search')['clip'], 'take');
      expect(player.matchStatus('search')['switches'], 1);
    }
    final first = player.playMontage('use');
    player.step(.01);
    expect(player.activeActions, 1);
    expect(player.matchStatus('search')['clip'], 'take');
    first.cancel();
    player.step(.02);
    expect(player.activeActions, 0);
    expect(player.matchStatus('search')['clip'], 'take');
    final second = player.playMontage('use');
    player.step(.01);
    expect(second.status, ActionStatus.playing);
    player.matchIntent('search', localVelocity: -V3.forward, locked: true);
    player.step(.01);
    expect(player.matchStatus('search')['clip'], 'take');
    second.release();
    for (int i = 0; i < 130; i++) {
      player.step(.01);
    }
    expect(second.finished, isTrue);
    expect(player.activeActions, 0);
    expect(player.matchStatus('search')['clip'], 'take');
    detach();
    player.dispose();
  });

  test('054 streamed consumer covers R6 eviction, late data and replay', () async {
    final fixture = LibraryFixture.build(ids: ['left', 'middle', 'right']);
    final source = ControlledByteSource(fixture.files);
    final payload = fixture.clips.map((c) => c.bytes.length).reduce(max);
    final charge = payload > 64 ? payload : 64;
    final library = await MotionLibrary.open(
      skeleton: fixture.skeleton,
      source: source,
      manifestPath: fixture.manifestPath,
      options: MotionLibraryOptions(maxResidentBytes: charge * 2),
    );
    final fallback = buildLibraryClip(fixture.skeleton, 'idle');
    final actor = streamedSearch(
      fixture.skeleton,
      fallback,
      [
        PoseSource(fixture.clip('left').clip, velocity: -V3.right),
        PoseSource(fixture.clip('right').clip, velocity: V3.right),
        PoseSource(fixture.clip('middle').clip, velocity: V3.forward),
      ],
      library,
    );
    source.hold = true;
    Future<void> settle() => Future<void>.delayed(Duration.zero);
    Future<void> loadNext(V3 intent, {bool fallbackPose = false}) async {
      actor.matchIntent('search', localVelocity: intent);
      actor.step(.02);
      await settle();
      expect(actor.matchStatus('search')['reason'], 'loading');
      if (fallbackPose) expect(actor.pose.translations[1], isPositive);
      expect(source.pending, hasLength(1));
      final pending = source.takePendingAt(0);
      source.completePending(pending);
      await settle();
      await settle();
      actor.step(.02);
    }

    await loadNext(-V3.right, fallbackPose: true);
    expect(actor.matchStatus('search')['clip'], 'left');
    await loadNext(V3.right);
    expect(actor.matchStatus('search')['clip'], 'right');

    actor.matchIntent('search', localVelocity: V3.forward);
    actor.step(.02);
    await settle();
    expect(actor.matchStatus('search')['reason'], 'loading');
    expect(actor.matchStatus('search')['clip'], 'right');
    final beforeTurn = actor.pose.translations[1];
    actor.step(.02);
    expect(actor.matchStatus('search')['clip'], 'right');
    expect(actor.pose.translations[1], greaterThan(beforeTurn));
    final turning = source.takePendingAt(0);
    source.completePending(turning);
    await settle();
    await settle();
    actor.step(.02);
    expect(actor.matchStatus('search')['clip'], 'middle');
    expect(library.stats.evictions, greaterThan(0));
    expect(library.stats.pinnedClipCount, lessThanOrEqualTo(1));
    expect(actor.inspect()['pins'], lessThanOrEqualTo(1));

    actor.matchIntent('search', localVelocity: -V3.right);
    actor.step(.02);
    await settle();
    expect(actor.matchStatus('search')['reason'], 'loading');
    expect(actor.matchStatus('search')['clip'], 'middle');
    final late = source.takePendingAt(0);
    final beforeLate = actor.pose.translations[1];
    actor.step(.02);
    expect(actor.matchStatus('search')['clip'], 'middle');
    expect(actor.pose.translations[1], greaterThan(beforeLate));
    source.completePending(late);
    await settle();
    await settle();
    actor.step(.02);
    expect(actor.matchStatus('search')['clip'], 'left');

    final checkpoint = jsonDecode(jsonEncode(actor.checkpoint()));
    List<Object> replay() {
      final rows = <Object>[];
      for (int i = 0; i < 6; i++) {
        actor.step(.02);
        final status = actor.matchStatus('search');
        rows.add([
          actor.snapshot().stepCount,
          status['clip'],
          status['switches'],
          actor.pose.translations[1],
        ]);
      }
      return rows;
    }

    final recorded = replay();
    actor.restore(checkpoint);
    final replayed = replay();
    expect(replayed.length, recorded.length);
    for (int i = 0; i < recorded.length; i++) {
      final a = recorded[i] as List, b = replayed[i] as List;
      expect(b[0], a[0]);
      expect(b[1], a[1]);
      expect(b[2], a[2]);
      expect(b[3], closeTo(a[3] as double, 1e-9));
    }
    final stats = library.stats;
    expect(stats.residentClipCount, lessThanOrEqualTo(2));
    expect(stats.residentBytes, lessThanOrEqualTo(stats.maxResidentBytes));
    expect(stats.pinnedClipCount, lessThanOrEqualTo(1));
    expect(stats.pendingRequestCount, 0);
    expect(stats.activeLoadCount, 0);
    expect(stats.peakResidentBytes, lessThanOrEqualTo(stats.maxResidentBytes));
    expect(source.pending, isEmpty);
    actor.dispose();
    library.dispose();
  });
}
