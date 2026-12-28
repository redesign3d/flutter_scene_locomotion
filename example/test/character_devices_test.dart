import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

import 'package:motion_workshop/input/character_input.dart';

void main() {
  test('analog motion retains magnitude and queued jump lasts one step', () {
    final devices = CharacterDevices()
      ..stick = const V3(.3, 0, -.4)
      ..queueJump();
    final first = devices.read(), second = devices.read();
    expect(first.move.length, closeTo(.5, 1e-8));
    expect(first.jump, isTrue);
    expect(second.jump, isFalse);
    devices
      ..sprint = true
      ..strafe = true
      ..jump = true
      ..queueJump()
      ..focus(false);
    expect(devices.read().move.length, 0);
    expect(devices.read().jump, isFalse);
    expect(devices.read().sprint, isFalse);
    expect(devices.read().aim, isFalse);
  });
}
