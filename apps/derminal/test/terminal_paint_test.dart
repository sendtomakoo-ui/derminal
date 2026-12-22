import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

List<Invocation> _drawText(TerminalViewState view) {
  final canvas = TestRecordingCanvas();
  view.renderTerminal.paint(TestRecordingPaintingContext(canvas), Offset.zero);
  return [
    for (final call in canvas.invocations)
      if (call.invocation.memberName == #drawParagraph) call.invocation,
  ];
}

void main() {
  testWidgets('streaming paints plain text by line, not by character', (
    tester,
  ) async {
    final terminal = Terminal();
    final key = GlobalKey<TerminalViewState>();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: TerminalView(terminal, key: key, readOnly: true),
      ),
    );
    final view = key.currentState!.renderTerminal;

    const line = 'frame 123: streaming terminal output';
    terminal.write('$line\r\n');
    await tester.pump();
    final first = _drawText(key.currentState!);
    expect(first.length, 1);
    final text = first.single.positionalArguments.first as ui.Paragraph;
    expect(
      text.maxIntrinsicWidth,
      closeTo(view.cellSize.width * line.length, .01),
    );

    terminal.write('next line');
    await tester.pump();
    final next = _drawText(key.currentState!);
    expect(next.length, 2);
    expect(next.first.positionalArguments.first, same(text));
  });

  testWidgets('editing text and changing the theme invalidate reused rows', (
    tester,
  ) async {
    final terminal = Terminal();
    final key = GlobalKey<TerminalViewState>();
    Future<void> show(TerminalTheme theme) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: TerminalView(terminal, key: key, theme: theme, readOnly: true),
      ),
    );
    ui.Paragraph row() =>
        _drawText(key.currentState!).single.positionalArguments.first
            as ui.Paragraph;

    await show(TerminalThemes.defaultTheme);
    terminal.write('first');
    await tester.pump();
    final original = row();
    terminal.write('\rother');
    await tester.pump();
    final edited = row();
    expect(edited, isNot(same(original)));
    await show(TerminalThemes.whiteOnBlack);
    expect(row(), isNot(same(edited)));
  });

  testWidgets('styling, wide glyphs and gaps keep their cell positions', (
    tester,
  ) async {
    final terminal = Terminal();
    final key = GlobalKey<TerminalViewState>();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: TerminalView(terminal, key: key, readOnly: true),
      ),
    );
    terminal.write('AB\x1b[31mC\x1b[0m\r\n界D\r\n\x1b[2CEF');
    await tester.pump();
    final view = key.currentState!;
    final width = view.renderTerminal.cellSize.width;
    final cells = _drawText(view)
        .map((call) => (call.positionalArguments.last as Offset).dx / width);
    expect(cells, [0, 1, 2, 0, 2, 2, 3]);
  });
}
