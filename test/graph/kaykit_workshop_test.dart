import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart' as fs;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

// ignore: avoid_relative_lib_imports
import '../../example/lib/actor.dart';
// ignore: avoid_relative_lib_imports
import '../../example/lib/scenarios/showcase.dart';
// ignore: avoid_relative_lib_imports
import '../../example/lib/scenarios/actions.dart';
// ignore: avoid_relative_lib_imports
import '../../example/lib/scenarios/gameplay.dart';

// Strip GPU resources for the headless test while keeping the exact nodes and
// animation channels. The device integration test loads the unmodified GLBs.
Uint8List animationOnly(Uint8List bytes) {
  final header = ByteData.sublistView(bytes);
  final jsonLength = header.getUint32(12, Endian.little);
  final doc =
      jsonDecode(utf8.decode(bytes.sublist(20, 20 + jsonLength))) as Map;
  for (final node in doc['nodes'] as List) {
    node.remove('mesh');
    node.remove('skin');
  }
  for (final key in [
    'meshes',
    'skins',
    'images',
    'textures',
    'materials',
    'samplers',
  ]) {
    doc.remove(key);
  }
  final jsonBytes = utf8.encode(jsonEncode(doc));
  final paddedLength = (jsonBytes.length + 3) & ~3;
  final tail = bytes.sublist(20 + jsonLength);
  final out = Uint8List(20 + paddedLength + tail.length);
  final data = ByteData.sublistView(out);
  out.setRange(0, 4, ascii.encode('glTF'));
  data.setUint32(4, 2, Endian.little);
  data.setUint32(8, out.length, Endian.little);
  data.setUint32(12, paddedLength, Endian.little);
  out.setRange(16, 20, ascii.encode('JSON'));
  out.setRange(20, 20 + jsonBytes.length, jsonBytes);
  out.fillRange(20 + jsonBytes.length, 20 + paddedLength, 32);
  out.setRange(20 + paddedLength, out.length, tail);
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final paths = List<String>.from(
    jsonDecode(File('example/assets/models/paths.json').readAsStringSync()),
  );
  for (final name in ['knight', 'barbarian']) {
    test('$name binds the real rig and embedded locomotion', () async {
      final model = await fs.Node.fromGlbBytes(
        animationOnly(
          File('example/assets/models/$name.glb').readAsBytesSync(),
        ),
      );
      final rig = actorRig(model, paths);
      final clips = workshopImportedTakes(model, rig);
      for (final id in [
        'idle',
        'walk',
        'walk.back',
        'run',
        'run.left',
        'takeoff',
      ]) {
        final clip = clips.singleWhere((c) => c.id == id);
        expect(clip.tracks, isNotEmpty);
        expect(clip.metadata['source'], 'embeddedAnimation');
      }
      if (name == 'knight') {
        final alternate = await fs.Node.fromGlbBytes(
          animationOnly(
            File('example/assets/models/barbarian.glb').readAsBytesSync(),
          ),
        );
        final target = actorRig(alternate, paths);
        final retarget = SkeletonRetargeter(
          workshopProfile(rig),
          workshopProfile(target),
        );
        final input = PoseBuffer(rig), output = PoseBuffer(target);
        final walk = clips.singleWhere((c) => c.id == 'walk');
        ClipSampler(walk, skeleton: rig).sampleAt(input, walk.duration * .25);
        retarget.apply(input, output);
        expect(output.rotations.every((x) => x.isFinite), isTrue);
      }
      final forward = clips.singleWhere((c) => c.id == 'walk');
      final backward = clips.singleWhere((c) => c.id == 'walk.back');
      expect(forward.markers.first.id, 'left');
      expect(backward.markers.first.id, 'right');
      expect(backward.contactWindows.first.side, 'right');
      final instance = makeGraph()
          .compile(skeleton: rig, clips: clips)
          .createInstance();
      final workshop = Workshop(instance);
      final before = List<double>.of(instance.pose.rotations);
      for (var i = 0; i < 60; i++) {
        workshop.step(1.5, 0);
      }
      expect(instance.pose.rotations.every((x) => x.isFinite), isTrue);
      expect(
        List.generate(
          before.length,
          (i) => (before[i] - instance.pose.rotations[i]).abs(),
        ).reduce((a, b) => a > b ? a : b),
        greaterThan(.01),
      );
      final arena = Playground(instance, practiceWorld());
      arena.fall(const V3(1, 0, 0));
      arena.advance(const CharacterInput());
      workshop.detach();
      arena.dispose();
    });
  }
}
