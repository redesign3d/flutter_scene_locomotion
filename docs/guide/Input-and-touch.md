# Input and touch

[Locomotion](README.md) / Guides

Keep a small input state per viewport. Keyboard, stick and replay can each produce the same `CharacterInput`. The motor consumes that input at the simulation rate. Widgets and key events can arrive at any time.

## Route intent into the motor

Store the current stick direction, sprint flag and camera heading. Treat a short jump press as a queued request that survives until an accepted step. The motor queues a jump on a false-to-true edge. Consume a queued tap once and supply `jump: false` after release so the next press can register. A held button stays down until released.

```dart
final input = CharacterInput(
  move: V3(stickX, 0, stickY),
  camera: cameraHeadingRadians,
  sprint: sprintHeld,
  jump: jumpRequested,
);
```

A screen stick points right and down. Its upward direction is negative Y, which maps to forward −Z. Keep analog magnitude. With the default camera frame, the motor rotates the input into world space. Rotating it again in the widget doubles the camera heading.

## Add a mobile overlay

Import `package:flutter_scene_locomotion/flutter_controls.dart` separately. In a Flutter `Stack`, place the controls above the viewport. The host below owns `viewportFocus` and the input variables. The callbacks are application functions.

```dart
if (supportsCharacterTouchControls)
  MobileCharacterControls(
    focused: viewportFocus.hasFocus,
    onFocusRequested: () => viewportFocus.requestFocus(),
    onMove: (axes, sprint) {
      stickX = axes.dx;
      stickY = axes.dy;
      sprintHeld = sprint;
    },
    onLook: rotateCamera,
    onJump: requestJump,
  ),
```

Rebuild the controls when the focus node changes. The first touch after losing focus requests focus. Clear keyboard state, queued edges and app-owned stick values on deactivation. The overlay clears its own held input on cancellation, loss of focus and disposal. A second viewport should have its own focus and device state.

## Diagnose an input mismatch

If releasing a key leaves the character moving, click another window while holding it and inspect the focus-loss path. If turning the camera changes speed, log stick length before and after the heading transform. If a quick tap vanishes on a slow frame, look for a queue cleared before a pending simulation step succeeds.

See the [workshop controls](../../example/lib/main.dart), [mobile overlay](../../lib/flutter_controls.dart) and Flutter Scene's [picking and input guide](https://fscene.dev/guides/picking-and-input/).

---

← [Movement and collision](Movement-and-collision.md) · [Contacts and IK](Contacts-and-IK.md) →
