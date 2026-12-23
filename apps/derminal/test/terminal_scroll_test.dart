import 'package:derminal/app_state.dart';
import 'package:derminal/middle_scroll.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

const _windows = TargetPlatformVariant({TargetPlatform.windows});
const _alt = '\x1b[?1049h';
const _main = '\x1b[?1049l';
const _tracking = '\x1b[?1000h\x1b[?1006h';

Future<TerminalViewState> _open(WidgetTester tester, Terminal terminal) async {
  await tester.pumpWidget(
    MaterialApp(
      home: MiddleScroll(
        child: Padding(
          padding: const EdgeInsets.only(left: 150, top: 130),
          child: TerminalView(terminal, hardwareKeyboardOnly: true),
        ),
      ),
    ),
  );
  return tester.state<TerminalViewState>(find.byType(TerminalView));
}

Offset _point(TerminalViewState view) {
  final render = view.renderTerminal;
  return render.localToGlobal(
    Offset(render.cellSize.width * 2.5, render.lineHeight * 1.5),
  );
}

Future<void> _wheel(
  WidgetTester tester,
  TerminalViewState view,
  double lines,
) async {
  await tester.sendEventToBinding(
    PointerScrollEvent(
      kind: PointerDeviceKind.mouse,
      position: _point(view),
      scrollDelta: Offset(0, view.renderTerminal.lineHeight * lines),
    ),
  );
  await tester.pump();
}

void main() {
  final output = <String>[];
  late Terminal terminal;
  Terminal session() {
    final handle = TerminalSession(output.add, (_, _) {}, 1000, true);
    addTearDown(handle.controller.dispose);
    return handle.terminal;
  }

  setUp(() {
    output.clear();
    terminal = session();
  });

  testWidgets('one wheel step in a new alternate screen sends one report', (
    tester,
  ) async {
    final view = await _open(tester, terminal);
    terminal.write(_alt);
    await tester.pump();
    await _wheel(tester, view, 200);
    expect(output, hasLength(200));
    output.clear();
    terminal.write(_main);
    await tester.pump();
    terminal.write(_alt);
    await tester.pump();
    await _wheel(tester, view, 1);
    expect(output.length, 1);
    expect(output.single, '\x1b[B');
  }, variant: _windows);

  testWidgets('replacing the terminal clears even a fractional scroll offset', (
    tester,
  ) async {
    final view = await _open(tester, terminal..write(_alt));
    await _wheel(tester, view, 200.75);
    output.clear();
    final next = await _open(tester, session()..write(_alt));
    await _wheel(tester, next, .5);
    expect(output.length, 0);
    await _wheel(tester, next, .5);
    expect(output, ['\x1b[B']);
  }, variant: _windows);

  testWidgets('wheel coordinates are local to the inset terminal', (
    tester,
  ) async {
    final view = await _open(tester, terminal..write('$_alt$_tracking'));
    await _wheel(tester, view, 1);
    expect(output, ['\x1b[<65;3;2M']);
  }, variant: _windows);

  for (final utf in [false, true]) {
    test('legacy mouse coordinates are one-based on both axes (UTF: $utf)', () {
      terminal.write('\x1b[?1000h${utf ? '\x1b[?1005h' : ''}');
      terminal.mouseInput(
        TerminalMouseButton.left,
        TerminalMouseButtonState.down,
        const CellOffset(0, 0),
      );
      expect(output.single.codeUnits, [27, 91, 77, 32, 33, 33]);
    });
  }

  testWidgets(
    'mouse clicks use screen rows but selection uses scrollback rows',
    (tester) async {
      final view = await _open(tester, terminal);
      terminal.write('${'line\r\n' * 200}$_tracking');
      await tester.pump();
      final point = _point(view);
      final render = view.renderTerminal;
      expect(
        render.getCellOffset(render.globalToLocal(point)).y,
        greaterThan(100),
      );
      final click = await tester.startGesture(
        point,
        kind: PointerDeviceKind.mouse,
      );
      await click.up();
      await tester.pump(kDoubleTapTimeout);
      expect(output, ['\x1b[<0;3;2M', '\x1b[<0;3;2m']);
    },
    variant: _windows,
  );

  for (final alt in [false, true]) {
    testWidgets(
      'a click near the bottom of a row reports that row (tall alt: $alt)',
      (tester) async {
        final view = await _open(tester, terminal);
        terminal.write('${alt ? _alt : 'line\r\n' * 200}$_tracking');
        if (alt) terminal.resize(terminal.viewWidth, 60);
        await tester.pump();
        await tester.pump();
        final render = view.renderTerminal;
        // The rows sit against the bottom edge, so part of a line shows on top.
        expect(render.size.height % render.lineHeight, greaterThan(2));
        final last = render.getOffset(
          CellOffset(2, terminal.buffer.lines.length - 1),
        );
        expect(last.dy, inInclusiveRange(0, render.size.height));
        final click = await tester.startGesture(
          render.localToGlobal(last + const Offset(1, -1)),
          kind: PointerDeviceKind.mouse,
        );
        await click.up();
        await tester.pump(kDoubleTapTimeout);
        final row = terminal.viewHeight - 1;
        expect(output, ['\x1b[<0;3;${row}M', '\x1b[<0;3;${row}m']);
      },
      variant: _windows,
    );
  }

  for (final alt in [false, true]) {
    testWidgets(
      'far middle drag cannot flood reports after a delayed tick (alt: $alt)',
      (tester) async {
        final view = await _open(
          tester,
          terminal..write('${alt ? _alt : ''}$_tracking'),
        );
        final mouse = await tester.startGesture(
          _point(view),
          kind: PointerDeviceKind.mouse,
          buttons: kMiddleMouseButton,
        );
        await mouse.moveBy(const Offset(0, 8000));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await mouse.up();
        expect(output.length, inInclusiveRange(1, 12));
        expect(output, everyElement(startsWith('\x1b[<65;')));
      },
      variant: _windows,
    );
  }
}
