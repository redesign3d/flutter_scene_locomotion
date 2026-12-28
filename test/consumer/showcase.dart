// Copied verbatim apart from relative imports into the disposable Flutter host.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter_scene/scene.dart' as fs;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
// ignore: avoid_relative_lib_imports
import '../../example/lib/scenarios/showcase.dart';
// ignore: avoid_relative_lib_imports
import '../../example/lib/scenarios/session.dart';

Future<int> capture(Session session, String? file) async {
  final recorder = ui.PictureRecorder();
  session.show.scene.render(
    session.orbit.camera,
    ui.Canvas(recorder),
    viewport: const ui.Rect.fromLTWH(0, 0, 480, 360),
    pixelRatio: 1,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(480, 360);
  picture.dispose();
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    if (file != null) {
      await File(file).writeAsBytes(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
    }
    final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    int hash = 13;
    for (int k = 0; k < rgba.lengthInBytes; k += 52) {
      hash = (hash * 31 + rgba.getUint32(k)) & 0x3fffffff;
    }
    return hash;
  } finally {
    image.dispose();
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    '053 renderer, gameplay, IK, action layers, matching, recovery and rig switch',
    (tester) async {
      await tester.runAsync(() async {
        // A wireless iOS host may have no VM service. Persist a small result
        // inside this disposable app only, after every assertion has passed.
        final receipt = Platform.isIOS
            ? File(
                '${Directory.systemTemp.parent.path}/Documents/showcase.json',
              )
            : null;
        if (receipt != null && receipt.existsSync()) receipt.deleteSync();
        fs.FlutterScene.ensureInitialized();
        await fs.Scene.initializeStaticResources();
        const output = String.fromEnvironment('SHOWCASE_OUTPUT');
        final record = output.isNotEmpty;
        final tracks = <Object>[];
        for (final body in [Body.standard, Body.tall]) {
          final show = await Showcase.load(body: body), session = Session(show);
          try {
            for (final course in [
              Course.tour,
              if (body == Body.standard) Course.changes,
            ]) {
              for (final search in [true, if (body == Body.standard) false]) {
                session.reset(course);
                session.useSearch = search;
                final label =
                    '${course.name}-${body.name}-${search ? "search" : "authored"}';
                final folder = '$output/$label';
                if (record) Directory(folder).createSync(recursive: true);
                int hits = 0, steps = 0, layered = 0, frames = 0;
                final unique = <int>{}, physical = <String>{};
                final timeline = <Object>[];
                final clips = <String>{};
                for (int i = 0; i < (course == Course.tour ? 1560 : 960); i++) {
                  session.step();
                  final status = session.player.matchStatus('search');
                  if (status['clip'] != null) {
                    hits++;
                    clips.add(status['clip']);
                    if (session.arena.motor.velocity.flat.length > .65) {
                      expect(status['clip'], isNot('idle'));
                    }
                  }
                  if (session.arena.contacts.any((c) => c.supported)) steps++;
                  if (session.player.activeActions > 0) layered++;
                  physical.add(session.arena.physics.mode.name);
                  if (i % 4 == 3) {
                    session.present(1 / 30);
                    if (record || i % 120 == 3) {
                      final name = frames.toString().padLeft(4, '0');
                      unique.add(
                        await capture(
                          session,
                          record ? '$folder/$name.png' : null,
                        ),
                      );
                      frames++;
                    }
                    timeline.add([
                      i,
                      session.arena.actor.position.xyz,
                      status['clip'],
                      status['time'],
                      status['reason'],
                      status['cost'],
                      session.arena.physics.mode.name,
                      for (final c in session.arena.contacts)
                        [
                          c.side,
                          c.weight,
                          c.error,
                          c.point.xyz,
                          c.hit?.id,
                          c.transfer,
                        ],
                    ]);
                  }
                }
                final row = {
                  'case': label,
                  'clips': clips.toList(),
                  'hashes': unique.length,
                  'frames': frames,
                  'matches': hits,
                  'ik': steps,
                  'layered': layered,
                  'modes': physical.toList(),
                };
                // ignore: avoid_print
                print('SHOWCASE_RESULT ${jsonEncode(row)}');
                tracks.add({...row, 'timeline': timeline});
                expect(unique.length, greaterThan(3));
                expect(steps, isPositive);
                if (course == Course.tour) {
                  expect(layered, isPositive);
                  expect(
                    physical,
                    containsAll([
                      'animated',
                      'falling',
                      'resting',
                      'recovering',
                    ]),
                  );
                }
                if (search) {
                  expect(clips.any((k) => k.startsWith('walk')), isTrue);
                }
                expect(hits, search ? isPositive : isZero);
              }
            }
            session.reset(Course.play);
            session.debug(true);
            for (int i = 0; i < 8; i++) {
              session.step();
            }
            final tick = session.player.stepCount;
            session.present(1 / 30, frame: session.player.debugger![1]);
            expect(session.player.stepCount, tick);
            session.debug(false);
          } finally {
            session.dispose();
          }
        }
        if (receipt != null) {
          receipt.writeAsStringSync(
            jsonEncode([
              for (final row in tracks.cast<Map<String, Object>>())
                Map.of(row)..remove('timeline'),
            ]),
            flush: true,
          );
        }
        if (record) {
          File('$output/showcase.json').writeAsStringSync(jsonEncode(tracks));
        }
      });
    },
    timeout: const Timeout(Duration(minutes: 6)),
  );
}
