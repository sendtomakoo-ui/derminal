import 'package:derminal/motion.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import 'motion_terminal_test.dart' show above, startPane;

void main() {
  testWidgets(
    'phone search clears every covered row and exits on the same edge',
    (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final search = ValueNotifier(true);
      final host = await startPane(
        tester,
        mobile: true,
        search: search,
        reduced: true,
      );
      final handle = host.app.currentTerminal!;
      handle.terminal.write('${'needle\r\n' * 12}${'row\r\n' * 50}');
      await tester.pump(Motion.viewFade);
      final field = find.byType(TextField);
      final view = find.byType(TerminalView);
      final rect = tester.getRect(view);
      final bar = find
          .ancestor(of: field, matching: find.byType(SingleChildScrollView))
          .first;
      final height = tester.getSize(bar).height;
      final row = tester
          .state<TerminalViewState>(view)
          .renderTerminal
          .lineHeight;
      final padding = tester.widget<TerminalView>(view).padding!.top;
      final firstClear = ((height - padding) / row).ceil();
      expect(firstClear, inInclusiveRange(3, 11));
      await tester.enterText(field, 'needle');
      await tester.pump(Motion.viewFade);
      await tester.pumpAndSettle();
      for (var i = 11; i >= 0; i--) {
        expect(handle.controller.highlights.single.range!.begin.y, i);
        expect(
          tester.getTopLeft(bar).dy,
          i < firstClear ? rect.bottom - height : rect.top,
        );
        if (i == 0) break;
        await tester.tap(find.byTooltip('Previous match'));
        await tester.pump();
      }
      final position = tester.getTopLeft(bar);
      await tester.tap(find.byTooltip('Close search'));
      await tester.pump();
      await tester.pump(Motion.fade ~/ 2);
      expect(above<Opacity>(tester, field).opacity, inExclusiveRange(0, 1));
      expect(tester.getTopLeft(bar), position);
      await tester.pump(Motion.fade);
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(host.sent('resize'), isEmpty);
      expect(tester.binding.transientCallbackCount, 0);
    },
  );

  testWidgets(
    'only covered hits at scroll origin override the cursor, preserving IME',
    (tester) async {
      final search = ValueNotifier(true);
      final host = await startPane(tester, search: search);
      final terminal = host.app.currentTerminal!.terminal;
      terminal.write(
        'needle\r\nneedle\r\n${'row\r\n' * 6}needle\r\n${'row\r\n' * 80}',
      );
      await tester.pump(Motion.viewFade);
      final view = find.byType(TerminalView);
      final scroll = tester.widget<TerminalView>(view).scrollController!;
      final rect = tester.getRect(view);
      final field = find.byType(TextField);
      final state = tester.state(field);
      const value = TextEditingValue(
        text: 'needle',
        selection: TextSelection(baseOffset: 2, extentOffset: 5),
        composing: TextRange(start: 1, end: 6),
      );
      await tester.showKeyboard(field);
      tester.testTextInput.updateEditingValue(value);
      await tester.pump(Motion.viewFade);
      await tester.pumpAndSettle();
      void check({required bool below}) {
        final y = tester.getCenter(field).dy;
        expect(
          y,
          below ? greaterThan(rect.center.dy) : lessThan(rect.center.dy),
        );
        expect(tester.state(field), same(state));
        final input = tester.widget<TextField>(field);
        expect(input.controller!.value, value);
        expect(input.focusNode!.hasFocus, isTrue);
        expect(tester.testTextInput.isVisible, isTrue);
        expect(tester.getRect(view), rect);
        expect(host.sent('resize'), isEmpty);
      }

      expect(scroll.offset, 0);
      expect(find.text('3/3'), findsOneWidget);
      check(below: false);
      await tester.tap(find.byTooltip('Previous match'));
      await tester.pump();
      expect(find.text('2/3'), findsOneWidget);
      check(below: true);
      scroll.jumpTo(10);
      await tester.pump();
      check(below: false);
      scroll.jumpTo(0);
      await tester.pump();
      check(below: true);
      terminal.write('\x1b[1;1H');
      await tester.pump(Motion.viewFade);
      check(below: true);
      terminal.write('\x1b[999;1Hmore\r\n');
      await tester.pump(Motion.viewFade);
      await tester.pump(const Duration(milliseconds: 550));
      expect(find.text('2/3'), findsOneWidget);
      check(below: true);
      await tester.tap(find.byTooltip('Next match'));
      await tester.pump();
      check(below: false);
      search.value = false;
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
    },
  );

  testWidgets('a short pane keeps the cursor placement if neither edge fits', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 70);
    addTearDown(tester.view.reset);
    final search = ValueNotifier(true);
    final host = await startPane(tester, search: search);
    host.app.currentTerminal!.terminal.write('needle\r\n${'row\r\n' * 50}');
    await tester.pump(Motion.viewFade);
    final field = find.byType(TextField);
    final before = tester.getTopLeft(field);
    await tester.enterText(field, 'needle');
    await tester.pump(Motion.viewFade);
    await tester.pumpAndSettle();
    expect(find.text('1/1'), findsOneWidget);
    expect(tester.getTopLeft(field), before);
    expect(host.sent('resize'), isEmpty);
    search.value = false;
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('search leaves the first history row readable without resizing', (
    tester,
  ) async {
    final search = ValueNotifier(false);
    final host = await startPane(tester, search: search);
    final handle = host.app.currentTerminal!;
    handle.terminal.write('needle\r\n${'row\r\n' * 80}needle');
    await tester.pump(Motion.viewFade);
    final view = find.byType(TerminalView);
    final rect = tester.getRect(view);
    final bar = find.byTooltip('Close search');
    search.value = true;
    await tester.pump();
    await tester.pump(Motion.fade ~/ 2);
    expect(above<Opacity>(tester, bar).opacity, inExclusiveRange(0, 1));
    await tester.pump(Motion.fade ~/ 2);
    expect(above<Opacity>(tester, bar).opacity, 1);
    expect(tester.getCenter(bar).dy, lessThan(rect.center.dy));

    await tester.enterText(find.byType(TextField), 'needle');
    await tester.pump(const Duration(milliseconds: 160));
    await tester.pumpAndSettle();
    expect(find.text('2/2'), findsOneWidget);
    await tester.tap(find.byTooltip('Previous match'));
    await tester.pump();
    expect(handle.controller.highlights.single.range!.begin.y, 0);
    expect(tester.widget<TerminalView>(view).scrollController!.offset, 0);
    expect(tester.getCenter(bar).dy, greaterThan(rect.center.dy));
    expect(tester.getRect(view), rect);

    final y = tester.getCenter(bar).dy;
    await tester.tap(bar);
    await tester.pump();
    await tester.pump(Motion.fade ~/ 2);
    expect(above<Opacity>(tester, bar).opacity, inExclusiveRange(0, 1));
    expect(tester.getCenter(bar).dy, inInclusiveRange(y, y + Motion.offset));
    await tester.pump(Motion.fade);
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    expect(tester.getRect(view), rect);
    expect(host.sent('resize'), isEmpty);
    expect(tester.binding.transientCallbackCount, 0);
  });
}
