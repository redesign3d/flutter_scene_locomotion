import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'touch_capability.dart';

// Material icon glyphs retained without importing the deprecated material library.
const _crouchIcon = IconData(0xe03d, fontFamily: 'MaterialIcons');
const _aimIcon = IconData(0xe2dc, fontFamily: 'MaterialIcons');
const _jumpIcon = IconData(0xe0a0, fontFamily: 'MaterialIcons');
const _touchIcon = IconData(0xf453, fontFamily: 'MaterialIcons');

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
        (oldWidget.focused && !widget.focused)) {
      reset();
    }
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

    return _ControlButton(
      icon: icon,
      label: label,
      active: active,
      size: size,
      enabled: widget.enabled && widget.focused && foreground,
      press: press,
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
                    if (accept() && lookPointer == null) {
                      setState(() => lookPointer = e.pointer);
                    }
                  },
                  onPointerMove: (e) {
                    if (e.pointer == lookPointer) widget.onLook(e.delta);
                  },
                  onPointerUp: (e) {
                    if (e.pointer == lookPointer) {
                      setState(() => lookPointer = null);
                    }
                  },
                  onPointerCancel: (e) {
                    if (e.pointer == lookPointer) {
                      setState(() => lookPointer = null);
                    }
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
                      Icon(_touchIcon, color: Color(0xffffffff), size: 23),
                      Text(
                        'LOOK',
                        style: TextStyle(
                          color: Color(0xffffffff),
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
                          _crouchIcon,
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
                          _aimIcon,
                          'Toggle aim',
                          () {
                            setState(() => aim = !aim);
                            widget.onAim!(aim);
                          },
                          active: aim,
                          size: buttonSize,
                        ),
                      button(
                        _jumpIcon,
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

class _ControlButton extends StatefulWidget {
  const _ControlButton({
    required this.icon,
    required this.label,
    required this.press,
    required this.enabled,
    required this.size,
    this.active,
  });

  final IconData icon;
  final String label;
  final VoidCallback press;
  final bool enabled;
  final double size;
  final bool? active;

  @override
  State<_ControlButton> createState() => _ControlButtonState();
}

class _ControlButtonState extends State<_ControlButton> {
  final FocusNode _focusNode = FocusNode();
  bool _focused = false, _hovered = false;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  void _syncFocus() {
    if (!mounted) return;
    final focused = widget.enabled && _focusNode.hasFocus;
    if (focused != _focused) setState(() => _focused = focused);
  }

  @override
  void didUpdateWidget(covariant _ControlButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      _focused = false;
      if (_focusNode.hasFocus) _focusNode.unfocus();
    }
  }

  void _tap() {
    widget.press();
    _syncFocus();
  }

  KeyEventResult _activate(FocusNode node, KeyEvent event) {
    const keys = [
      SingleActivator(LogicalKeyboardKey.enter),
      SingleActivator(LogicalKeyboardKey.numpadEnter),
      SingleActivator(LogicalKeyboardKey.space),
    ];
    if (!keys.any((key) => key.accepts(event, HardwareKeyboard.instance))) {
      return KeyEventResult.ignored;
    }
    // Consume repeats too, so WidgetsApp cannot reactivate a held button.
    if (event is KeyDownEvent) _tap();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.active == true;
    final focused = widget.enabled && _focused;
    final highlighted = focused || _hovered;
    return Semantics(
      button: true,
      label: widget.label,
      toggled: widget.active,
      focused: widget.enabled ? focused : null,
      onFocus: widget.enabled ? _focusNode.requestFocus : null,
      onTap: _tap,
      child: ExcludeSemantics(
        child: Focus(
          focusNode: _focusNode,
          canRequestFocus: widget.enabled,
          onKeyEvent: _activate,
          onFocusChange: (focused) => setState(
            () => _focused = focused && widget.enabled,
          ),
          child: MouseRegion(
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _tap,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: active
                      ? const Color(0xdd298d87)
                      : const Color(0xbb253b4a),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: highlighted
                        ? const Color(0xffffffff)
                        : const Color(0xaaffffff),
                    width: focused ? 3 : (_hovered ? 2 : 1),
                  ),
                  boxShadow: [
                    const BoxShadow(
                      color: Color(0x33000000),
                      blurRadius: 4,
                      offset: Offset(0, 2),
                    ),
                    if (focused)
                      const BoxShadow(
                        color: Color(0xcc94e8d8),
                        blurRadius: 6,
                        spreadRadius: 2,
                      ),
                  ],
                ),
                child: SizedBox(
                  width: widget.size,
                  height: widget.size,
                  child: Icon(widget.icon, color: const Color(0xffffffff)),
                ),
              ),
            ),
          ),
        ),
      ),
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
        ..color = const Color(0xffffffff)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_StickPainter oldDelegate) => oldDelegate.stick != stick;
}
