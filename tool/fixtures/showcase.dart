import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import '../../test/world/replay.dart';
import '../../test/world/skin.dart';

/// Offline generator, run from the repository root with
/// flutter test tool/fixtures/showcase.dart
void main() {
  test('write CC0 skinned workshop rigs with matching inverse binds', () {
    final dir = Directory('example/assets/models')..createSync(recursive: true);
    for (final ratio in [1.0, 1.25]) {
      final rig = workshopRig(ratio);
      File('${dir.path}/actor-$ratio.glb').writeAsBytesSync(skin(rig));
      File(
        '${dir.path}/paths.json',
      ).writeAsStringSync(jsonEncode([for (final j in rig.joints) j.path]));
    }
  });
}
