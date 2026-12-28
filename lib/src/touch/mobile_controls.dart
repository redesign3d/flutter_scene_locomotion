import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';

import 'touch_capability.dart';

/// Whether the current platform is likely to support direct touch input.
bool get supportsCharacterTouchControls =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS ||
    (kIsWeb && browserHasTouch);

/// Optional touch overlay for a character viewport. Add it as a Stack child.
///
/// [onMove] receives right/down axes in [-1, 1] and a sprint flag; [onLook]
/// receives logical pixel deltas. [onJump] is edge-triggered. Set [focused]
/// false on viewport focus loss; the next interaction calls [onFocusRequested]
/// and is otherwise ignored. Held input clears on focus loss, pointer cancel,
/// disable, disposal, or app deactivation.
class MobileCharacterControls extends StatefulWidget {
  const MobileCharacterControls({
    super.key,
    required this.onMove,
    required this.onLook,
    required this.onJump,
    this.onCrouch,
    this.onAim,
    this.onFocusRequested,
    this.enabled = true,
    this.focused = true,
  });

  final void Function(Offset move, bool sprint) onMove;
  final ValueChanged<Offset> onLook;
  final VoidCallback onJump;
  final ValueChanged<bool>? onCrouch;
  final ValueChanged<bool>? onAim;
  final VoidCallback? onFocusRequested;
  final bool enabled, focused;

  @override
  State<MobileCharacterControls> createState() =>
      _MobileCharacterControlsState();
}

class _MobileCharacterControlsState extends State<MobileCharacterControls>
    with WidgetsBindingObserver {
  int? stickPointer, lookPointer;
  Offset stick = Offset.zero;
  bool crouch = false, aim = false, foreground = true;
  double radius = 48;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  bool accept() {
    if (!foreground || !widget.enabled) return false;
    if (!widget.focused) {
      widget.onFocusRequested?.call();
      return false;
    }
    return true;
  }

  void reset() {
    final hadStick = stickPointer != null || stick != Offset.zero;
    stickPointer = lookPointer = null;
    stick = Offset.zero;
    if (hadStick) widget.onMove(Offset.zero, false);
    if (crouch) widget.onCrouch?.call(false);
    if (aim) widget.onAim?.call(false);
    crouch = aim = false;
  }

  @override
  void didUpdateWidget(covariant MobileCharacterControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.enabled && !widget.enabled) ||
        (oldWidget.focused && !widget.focused))
      reset();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (!foreground) reset();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    reset();
    super.dispose();
  }

  void move(Offset local) {
    final delta = local - Offset(radius, radius);
    final distance = delta.distance;
    final raw = (distance / radius).clamp(0.0, 1.0);
    final amount = ((raw - .14) / .86).clamp(0.0, 1.0);
    final direction = distance > 0 ? delta / distance : Offset.zero;
    setState(() => stick = direction * raw);
    widget.onMove(direction * amount, amount >= .82);
  }

  void semanticMove(Offset direction) {
    if (!accept()) return;
    setState(() => stick = direction * .65);
    widget.onMove(direction * .6, false);
  }

  void endStick(int pointer) {
    if (pointer != stickPointer) return;
    stickPointer = null;
    setState(() => stick = Offset.zero);
    widget.onMove(Offset.zero, false);
  }

  Widget button(
    IconData icon,
    String label,
    VoidCallback action, {
    bool? active,
    double size = 52,
  }) {
    void press() {
      if (!accept()) return;
      HapticFeedback.selectionClick();
      action();
    }

    return Semantics(
      button: true,
      label: label,
      toggled: active,
      onTap: press,
      child: ExcludeSemantics(
        child: Material(
          color: active == true
              ? const Color(0xdd298d87)
              : const Color(0xbb253b4a),
          elevation: 3,
          shape: const CircleBorder(side: BorderSide(color: Color(0xaaffffff))),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: press,
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(icon, color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        radius = math.min(
          48,
          math.max(
            30,
            math.min(constraints.maxWidth, constraints.maxHeight) * .14,
          ),
        );
        final count =
            1 +
            (widget.onCrouch == null ? 0 : 1) +
            (widget.onAim == null ? 0 : 1);
        final vertical =
            constraints.maxWidth <
                radius * 2 + count * 52 + (count - 1) * 8 + 36 &&
            constraints.maxHeight >= count * 52 + (count - 1) * 8 + 24;
        final buttonSize = vertical
            ? 52.0
            : ((constraints.maxWidth - radius * 2 - 36 - (count - 1) * 8) /
                      count)
                  .clamp(44.0, 52.0);
        return Stack(
          children: [
            Positioned.fill(
              child: Semantics(
                container: true,
                label: 'Look around',
                hint: 'Drag to look, or use the directional actions',
                customSemanticsActions: {
                  const CustomSemanticsAction(label: 'Look left'): () {
                    if (accept()) widget.onLook(const Offset(-40, 0));
                  },
                  const CustomSemanticsAction(label: 'Look right'): () {
                    if (accept()) widget.onLook(const Offset(40, 0));
                  },
                  const CustomSemanticsAction(label: 'Look up'): () {
                    if (accept()) widget.onLook(const Offset(0, -40));
                  },
                  const CustomSemanticsAction(label: 'Look down'): () {
                    if (accept()) widget.onLook(const Offset(0, 40));
                  },
                },
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (e) {
                    if (accept() && lookPointer == null)
                      setState(() => lookPointer = e.pointer);
                  },
                  onPointerMove: (e) {
                    if (e.pointer == lookPointer) widget.onLook(e.delta);
                  },
                  onPointerUp: (e) {
                    if (e.pointer == lookPointer)
                      setState(() => lookPointer = null);
                  },
                  onPointerCancel: (e) {
                    if (e.pointer == lookPointer)
                      setState(() => lookPointer = null);
                  },
                ),
              ),
            ),
            IgnorePointer(
              child: Align(
                alignment: const Alignment(.70, .12),
                child: AnimatedOpacity(
                  opacity: lookPointer == null ? .5 : 1,
                  duration: const Duration(milliseconds: 100),
                  child: const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.touch_app_outlined,
                        color: Colors.white,
                        size: 23,
                      ),
                      Text(
                        'LOOK',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          letterSpacing: 1.2,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: Semantics(
                    label: 'Move joystick',
                    hint: 'Drag from the centre; outer ring runs',
                    customSemanticsActions: {
                      const CustomSemanticsAction(label: 'Move forward'): () =>
                          semanticMove(const Offset(0, -1)),
                      const CustomSemanticsAction(label: 'Move backward'): () =>
                          semanticMove(const Offset(0, 1)),
                      const CustomSemanticsAction(label: 'Move left'): () =>
                          semanticMove(const Offset(-1, 0)),
                      const CustomSemanticsAction(label: 'Move right'): () =>
                          semanticMove(const Offset(1, 0)),
                      const CustomSemanticsAction(label: 'Stop moving'): () =>
                          semanticMove(Offset.zero),
                    },
                    child: Listener(
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: (e) {
                        if (accept() && stickPointer == null) {
                          stickPointer = e.pointer;
                          HapticFeedback.selectionClick();
                          move(e.localPosition);
                        }
                      },
                      onPointerMove: (e) {
                        if (e.pointer == stickPointer) move(e.localPosition);
                      },
                      onPointerUp: (e) => endStick(e.pointer),
                      onPointerCancel: (e) => endStick(e.pointer),
                      child: SizedBox(
                        width: radius * 2,
                        height: radius * 2,
                        child: CustomPaint(painter: _StickPainter(stick)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Align(
                  alignment: Alignment.bottomRight,
                  child: Wrap(
                    direction: vertical ? Axis.vertical : Axis.horizontal,
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.end,
                    children: [
                      if (widget.onCrouch != null)
                        button(
                          Icons.accessibility_new,
                          'Toggle crouch',
                          () {
                            setState(() => crouch = !crouch);
                            widget.onCrouch!(crouch);
                          },
                          active: crouch,
                          size: buttonSize,
                        ),
                      if (widget.onAim != null)
                        button(
                          Icons.gps_fixed,
                          'Toggle aim',
                          () {
                            setState(() => aim = !aim);
                            widget.onAim!(aim);
                          },
                          active: aim,
                          size: buttonSize,
                        ),
                      button(
                        Icons.arrow_upward,
                        'Jump',
                        widget.onJump,
                        size: buttonSize,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _StickPainter extends CustomPainter {
  const _StickPainter(this.stick);
  final Offset stick;
  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero), r = size.shortestSide / 2;
    canvas.drawCircle(centre, r, Paint()..color = const Color(0xaa253b4a));
    canvas.drawCircle(
      centre,
      r - 1,
      Paint()
        ..color = const Color(0xaaffffff)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
    canvas.drawCircle(
      centre,
      r * .845,
      Paint()
        ..color = const Color(0x7794e8d8)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
    for (final angle in [0.0, math.pi / 2, math.pi, 3 * math.pi / 2]) {
      final direction = Offset(math.cos(angle), math.sin(angle));
      canvas.drawLine(
        centre + direction * r * .67,
        centre + direction * r * .76,
        Paint()
          ..color = const Color(0xbbffffff)
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round,
      );
    }
    final knob = centre + stick * r * .55;
    canvas.drawCircle(
      knob,
      r * .37,
      Paint()
        ..color = stick.distance >= .845
            ? const Color(0xff70decb)
            : const Color(0xffd5e7e8),
    );
    canvas.drawCircle(
      knob,
      r * .37,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_StickPainter oldDelegate) => oldDelegate.stick != stick;
}
