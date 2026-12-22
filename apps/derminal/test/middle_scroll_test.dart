import 'package:derminal/app_state.dart';
import 'package:derminal/middle_scroll.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

const _center = Offset(400, 300);
const _step = Duration(milliseconds: 100);
const _windows = TargetPlatformVariant({TargetPlatform.windows});

Widget _app(Widget body) => MaterialApp(
  builder: (_, child) => MiddleScroll(child: child!),
  home: Scaffold(body: body),
);

Future<TestGesture> _mouse(
  WidgetTester tester, [
  int buttons = kMiddleMouseButton,
]) => tester.startGesture(
  _center,
  kind: PointerDeviceKind.mouse,
  buttons: buttons,
);

Future<void> _move(WidgetTester tester, TestGesture mouse, double dy) async {
  await mouse.moveTo(_center + Offset(0, dy));
  await tester.pump();
  await tester.pump(_step);
}

Future<void> _wheel(WidgetTester tester, double dy) async {
  await tester.sendEventToBinding(
    PointerScrollEvent(
      kind: PointerDeviceKind.mouse,
      position: _center,
      scrollDelta: Offset(0, dy),
    ),
  );
  await tester.pump();
}

void main() {
  late ScrollController scroll;
  setUp(() {
    scroll = ScrollController();
    addTearDown(scroll.dispose);
  });

  Widget list() =>
      ListView(controller: scroll, children: const [SizedBox(height: 3000)]);

  testWidgets('middle drag scrolls continuously in both directions until up', (
    tester,
  ) async {
    await tester.pumpWidget(_app(list()));
    final mouse = await _mouse(tester);
    await _move(tester, mouse, 8);
    expect(scroll.offset, 0);
    await _move(tester, mouse, 50);
    final first = scroll.offset;
    expect(first, greaterThan(0));
    await tester.pump(_step);
    final second = scroll.offset;
    expect(second, greaterThan(first));
    await _move(tester, mouse, -50);
    expect(scroll.offset, lessThan(second));
    await mouse.up();
    final stopped = scroll.offset;
    await _move(tester, mouse, 90);
    expect(scroll.offset, stopped);
  }, variant: _windows);

  testWidgets('quick click follows hover and consumes the next click only', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      _app(GestureDetector(onTap: () => taps++, child: list())),
    );
    final mouse = await _mouse(tester);
    await mouse.up();
    await _move(tester, mouse, 70);
    final offset = scroll.offset;
    expect(offset, greaterThan(0));
    await (await _mouse(tester, kPrimaryButton)).up();
    await _move(tester, mouse, 120);
    expect(scroll.offset, offset);
    expect(taps, 0);
    await (await _mouse(tester, kPrimaryButton)).up();
    expect(taps, 1);
  });

  testWidgets('a stationary long press does not turn sticky', (tester) async {
    await tester.pumpWidget(_app(list()));
    final mouse = await _mouse(tester);
    await mouse.up(timeStamp: kLongPressTimeout);
    await _move(tester, mouse, 100);
    expect(scroll.offset, 0);
  });

  testWidgets(
    'targets the inner scroll view in a dialog, Escape keeps it open',
    (tester) async {
      final outer = ScrollController();
      addTearDown(outer.dispose);
      await tester.pumpWidget(_app(const SizedBox()));
      showDialog<void>(
        context: tester.element(find.byType(Scaffold)),
        builder: (_) => Dialog(
          child: SizedBox(
            height: 300,
            child: ListView(
              controller: outer,
              children: [
                SizedBox(
                  height: 300,
                  child: SingleChildScrollView(
                    controller: scroll,
                    child: const SizedBox(height: 1000),
                  ),
                ),
                const SizedBox(height: 600),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final mouse = await _mouse(tester);
      await mouse.up();
      await _move(tester, mouse, 60);
      final offset = scroll.offset;
      expect(offset, greaterThan(0));
      expect(outer.offset, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      expect(scroll.offset, offset);
    },
    variant: _windows,
  );

  testWidgets('left drag and touch keep their normal handlers', (tester) async {
    var dragged = false;
    await tester.pumpWidget(
      _app(GestureDetector(onPanStart: (_) => dragged = true, child: list())),
    );
    final mouse = await _mouse(tester, kPrimaryButton);
    await _move(tester, mouse, 80);
    await mouse.up();
    expect(dragged, isTrue);
    expect(scroll.offset, 0);
    await tester.dragFrom(_center, const Offset(0, -150));
    expect(scroll.offset, greaterThan(0));
  });

  testWidgets(
    'terminal scrollback and Escape stay local with mouse reporting',
    (tester) async {
      final output = <String>[];
      final terminal = Terminal()..onOutput = output.add;
      await tester.pumpWidget(
        _app(
          TerminalView(
            terminal,
            scrollController: scroll,
            hardwareKeyboardOnly: true,
            autofocus: true,
          ),
        ),
      );
      terminal.write('${'line\r\n' * 100}\x1b[?1000h\x1b[?1006h');
      await tester.pump();
      final bottom = scroll.offset;
      expect(bottom, greaterThan(0));
      await _wheel(tester, -80);
      final afterWheel = scroll.offset;
      expect(afterWheel, lessThan(bottom));
      final mouse = await _mouse(tester);
      await mouse.up();
      await _move(tester, mouse, -80);
      expect(output, isEmpty);
      expect(scroll.offset, lessThan(afterWheel));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(_step);
      expect(output, isEmpty);
    },
    variant: _windows,
  );

  testWidgets('alternate screen without tracking uses wheel arrow fallback', (
    tester,
  ) async {
    final output = <String>[];
    final terminal = Terminal()..onOutput = output.add;
    await tester.pumpWidget(
      _app(TerminalView(terminal, hardwareKeyboardOnly: true)),
    );
    terminal.write('\x1b[?1049h');
    await tester.pump();
    await _wheel(tester, -80);
    expect(output, isNotEmpty);
    expect(output, everyElement('\x1b[A'));
    output.clear();
    final mouse = await _mouse(tester);
    await _move(tester, mouse, 110);
    await mouse.up();
    expect(output, isNotEmpty);
    expect(output, everyElement('\x1b[B'));
  }, variant: _windows);

  for (final alternate in [false, true]) {
    testWidgets(
      'wheel and sticky middle report scrolling without history (alt: $alternate)',
      (tester) async {
        final output = <String>[];
        final session = TerminalSession(output.add, (_, _) {}, 1000, true);
        addTearDown(session.controller.dispose);
        await tester.pumpWidget(
          _app(TerminalView(session.terminal, hardwareKeyboardOnly: true)),
        );
        if (alternate) session.terminal.write('\x1b[?1049h');
        session.terminal.write('\x1b[?1002h\x1b[?1006h');
        await tester.pump();
        await _wheel(tester, -80);
        expect(output, isNotEmpty);
        expect(output, everyElement(startsWith('\x1b[<64;')));
        output.clear();
        final mouse = await _mouse(tester);
        await mouse.up();
        expect(output, isEmpty);
        await _move(tester, mouse, 110);
        expect(output, isNotEmpty);
        expect(output, everyElement(startsWith('\x1b[<65;')));
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      },
      variant: _windows,
    );
  }
}
