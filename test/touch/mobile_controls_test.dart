import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/flutter_controls.dart';

Widget host(WidgetTester tester, Widget child) => MediaQuery(
  data: MediaQueryData.fromView(tester.view),
  child: DefaultTextStyle(
    style: const TextStyle(color: Color(0xffffffff)),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: Shortcuts(
        includeSemantics: false,
        shortcuts: WidgetsApp.defaultShortcuts,
        child: Actions(
          actions: WidgetsApp.defaultActions,
          child: FocusTraversalGroup(
            child: FocusScope(autofocus: true, child: child),
          ),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets(
    'stick and look track separate pointers and cancel independently',
    (tester) async {
      var move = Offset.zero, look = Offset.zero;
      var sprint = false, jumps = 0;
      await tester.pumpWidget(
        host(
          tester,
          MobileCharacterControls(
            onMove: (value, running) {
              move = value;
              sprint = running;
            },
            onLook: (value) => look += value,
            onJump: () => jumps++,
          ),
        ),
      );
      final stick = find.bySemanticsLabel('Move joystick');
      final centre = tester.getCenter(stick);
      final first = await tester.startGesture(centre, pointer: 1);
      await first.moveBy(const Offset(0, -45));
      expect(move.dy, lessThan(-.5));
      expect(sprint, isTrue);
      final second = await tester.startGesture(
        const Offset(500, 200),
        pointer: 2,
      );
      await second.moveBy(const Offset(30, 12));
      expect(look, const Offset(30, 12));
      expect(move.dy, lessThan(-.5));
      await second.cancel();
      await first.cancel();
      expect(move, Offset.zero);
      expect(sprint, isFalse);
      await tester.tap(find.bySemanticsLabel('Jump'));
      expect(jumps, 1);
    },
  );

  testWidgets('dead zone, lifecycle, disabling and compact layout', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 240);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var move = Offset.zero, crouch = false, aim = false;
    Widget controls(bool enabled) => host(
      tester,
      MobileCharacterControls(
        enabled: enabled,
        onMove: (value, _) => move = value,
        onLook: (_) {},
        onJump: () {},
        onCrouch: (value) => crouch = value,
        onAim: (value) => aim = value,
      ),
    );
    await tester.pumpWidget(controls(true));
    expect(tester.takeException(), isNull);
    await tester.tap(find.bySemanticsLabel('Toggle crouch'));
    await tester.tap(find.bySemanticsLabel('Toggle aim'));
    expect(crouch && aim, isTrue);
    final centre = tester.getCenter(find.bySemanticsLabel('Move joystick'));
    final gesture = await tester.startGesture(centre, pointer: 3);
    await gesture.moveBy(const Offset(2, 0));
    expect(move, Offset.zero);
    await gesture.moveBy(const Offset(25, 0));
    expect(move.dx, greaterThan(0));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(move, Offset.zero);
    expect(crouch || aim, isFalse);
    await gesture.up();
    await tester.pumpWidget(controls(false));
    expect(find.bySemanticsLabel('Jump'), findsNothing);
  });
  testWidgets('focus loss stops movement and look does not reach the scene', (
    tester,
  ) async {
    var move = Offset.zero, underlying = 0, requested = 0, looks = 0;
    Widget controls(bool focused) => host(
      tester,
      Stack(
        children: [
          Positioned.fill(
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (_) => underlying++,
            ),
          ),
          MobileCharacterControls(
            focused: focused,
            onFocusRequested: () => requested++,
            onMove: (value, _) => move = value,
            onLook: (_) => looks++,
            onJump: () {},
          ),
        ],
      ),
    );
    await tester.pumpWidget(controls(true));
    final drag = await tester.startGesture(const Offset(500, 200));
    await drag.moveBy(const Offset(20, 0));
    expect(looks, 1);
    expect(underlying, 0);
    await drag.up();
    final centre = tester.getCenter(find.bySemanticsLabel('Move joystick'));
    final stick = await tester.startGesture(centre);
    await stick.moveBy(const Offset(30, 0));
    expect(move.dx, greaterThan(0));
    await tester.pumpWidget(controls(false));
    expect(move, Offset.zero);
    await stick.moveBy(const Offset(5, 0));
    expect(move, Offset.zero);
    await stick.up();
    await tester.tapAt(const Offset(500, 200));
    expect(requested, 1);
    expect(underlying, 0);
    expect(looks, 1);
  });
  testWidgets('short viewport keeps joystick and actions apart', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 120);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var jumped = false;
    await tester.pumpWidget(
      host(
        tester,
        MobileCharacterControls(
          onMove: (_, _) {},
          onLook: (_) {},
          onJump: () => jumped = true,
          onCrouch: (_) {},
          onAim: (_) {},
        ),
      ),
    );
    final joystick = tester.getRect(find.bySemanticsLabel('Move joystick'));
    for (final label in ['Toggle crouch', 'Toggle aim', 'Jump']) {
      final rect = tester.getRect(find.bySemanticsLabel(label));
      expect(rect.overlaps(joystick), isFalse);
      expect(rect.right, lessThanOrEqualTo(320));
      expect(rect.bottom, lessThanOrEqualTo(120));
    }
    await tester.tap(find.bySemanticsLabel('Jump'));
    expect(jumped, isTrue);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'keyboard traversal activates controls once and clears focus on loss',
    (tester) async {
      var jumps = 0, requested = 0;
      var crouch = false;
      final external = FocusNode();
      addTearDown(external.dispose);
      Widget controls({bool focused = true}) => host(
        tester,
        Stack(
          children: [
            Positioned.fill(
              child: MobileCharacterControls(
                focused: focused,
                onFocusRequested: () => requested++,
                onMove: (_, _) {},
                onLook: (_) {},
                onJump: () => jumps++,
                onCrouch: (value) => crouch = value,
              ),
            ),
            Focus(
              focusNode: external,
              skipTraversal: true,
              child: const SizedBox(width: 1, height: 1),
            ),
          ],
        ),
      );
      BoxDecoration decoration(String label) =>
          tester
                  .widget<DecoratedBox>(
                    find
                        .descendant(
                          of: find.bySemanticsLabel(label),
                          matching: find.byType(DecoratedBox),
                        )
                        .first,
                  )
                  .decoration
              as BoxDecoration;
      BorderSide border(String label) =>
          (decoration(label).border as Border).top;
      String focusedLabel() {
        for (final label in ['Toggle crouch', 'Jump']) {
          if (border(label).width > 1) return label;
        }
        return '';
      }

      await tester.pumpWidget(controls());
      expect(focusedLabel(), isEmpty);
      expect(border('Jump').width, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(focusedLabel(), 'Toggle crouch');
      expect(border('Toggle crouch').width, 3);
      expect(decoration('Toggle crouch').boxShadow, hasLength(2));
      expect(border('Jump').width, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(focusedLabel(), 'Jump');
      Future<void> hold(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(key);
        await tester.sendKeyRepeatEvent(key);
        await tester.sendKeyUpEvent(key);
      }

      await hold(LogicalKeyboardKey.space);
      await tester.pump();
      expect(jumps, 1);
      await hold(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(jumps, 2);

      // Toggle controls still activate once through their focus shortcut.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(focusedLabel(), 'Toggle crouch');
      await hold(LogicalKeyboardKey.space);
      await tester.pump();
      expect(crouch, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(crouch, isFalse);

      // Keyboard focus loss removes the visible highlight and blocks activation.
      external.requestFocus();
      await tester.pump();
      await tester.pump();
      expect(focusedLabel(), isEmpty);
      expect(border('Toggle crouch').width, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(jumps, 2);
      expect(crouch, isFalse);

      // Widget focus loss also disables traversal and resets held toggles.
      await tester.pumpWidget(controls(focused: true));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(focusedLabel(), 'Toggle crouch');
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(crouch, isTrue);
      await tester.pumpWidget(controls(focused: false));
      await tester.pump();
      expect(crouch, isFalse);
      expect(focusedLabel(), isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(focusedLabel(), isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(jumps, 2);
      await tester.tap(find.bySemanticsLabel('Jump'));
      expect(jumps, 2);
      expect(requested, 1);
    },
  );
  testWidgets('screen reader directional actions move, stop and look', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    var move = Offset.zero, look = Offset.zero;
    await tester.pumpWidget(
      host(
        tester,
        MobileCharacterControls(
          onMove: (value, _) => move = value,
          onLook: (delta) => look += delta,
          onJump: () {},
        ),
      ),
    );
    void action(String label, String action) {
      tester.semantics.performAction(
        find.semantics.byLabel(label),
        SemanticsAction.customAction,
        args: CustomSemanticsAction.getIdentifier(
          CustomSemanticsAction(label: action),
        ),
      );
    }

    action('Move joystick', 'Move forward');
    expect(move.dy, lessThan(0));
    action('Move joystick', 'Stop moving');
    expect(move, Offset.zero);
    action('Look around', 'Look right');
    expect(look.dx, greaterThan(0));
    handle.dispose();
  });
}
