import 'package:flutter/services.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

/// Feed from a Focus node, pointer deltas and an optional analog stick.
class CharacterDevices {
  final keys = <LogicalKeyboardKey>{};
  V3 stick = V3.zero;
  double yaw = 0;
  bool crouched = false, sprint = false, strafe = false, jump = false;
  double turn = 0;
  bool _jumpQueued = false;
  void queueJump() => _jumpQueued = true;
  void key(KeyEvent event) {
    final key = event.logicalKey;
    if (event is KeyUpEvent) {
      keys.remove(key);
      return;
    }
    if (event is KeyDownEvent &&
        keys.add(key) &&
        key == LogicalKeyboardKey.keyC) {
      crouched = !crouched;
    }
  }

  void pointer(double dx) {
    yaw += dx * .005;
  }

  void focus(bool focused) {
    if (!focused) {
      keys.clear();
      stick = V3.zero;
      turn = 0;
      crouched = false;
      sprint = strafe = jump = _jumpQueued = false;
    }
  }

  void reset() {
    focus(false);
    yaw = turn = 0;
    strafe = sprint = jump = false;
  }

  CharacterInput read() {
    double held(LogicalKeyboardKey k) => keys.contains(k) ? 1 : 0;
    final keyboard = V3(
      held(LogicalKeyboardKey.keyD) - held(LogicalKeyboardKey.keyA),
      0,
      held(LogicalKeyboardKey.keyS) - held(LogicalKeyboardKey.keyW),
    );
    final requestedJump = _jumpQueued;
    _jumpQueued = false;
    return CharacterInput(
      move: (keyboard + stick).limit(1),
      camera: yaw,
      look: yaw,
      turn:
          turn +
          (held(LogicalKeyboardKey.keyE) - held(LogicalKeyboardKey.keyZ)) * 2,
      aim: strafe || keys.contains(LogicalKeyboardKey.keyQ),
      sprint: sprint || keys.contains(LogicalKeyboardKey.shiftLeft),
      jump: requestedJump || jump || keys.contains(LogicalKeyboardKey.space),
      crouch: crouched,
    );
  }
}
