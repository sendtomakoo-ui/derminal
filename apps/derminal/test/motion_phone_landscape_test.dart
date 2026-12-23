import 'package:derminal/motion.dart';
import 'package:derminal/terminal_pane.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import 'motion_phone_pages_test.dart' show openPhone, settled;

void main() {
  testWidgets(
    'interrupting a keyboard fade keeps the original safe area and grid',
    (tester) async {
      final app = await openPhone(tester, terminal: true);
      tester.view.physicalSize = const Size(800, 400);
      tester.view.viewPadding = const FakeViewPadding(bottom: 24);
      tester.view.padding = const FakeViewPadding(bottom: 24);
      await settled(tester);
      await tester.pump(Motion.panel);
      app.host.messages.clear();
      final view = find.byType(TerminalView);
      final before = tester.getRect(view);
      tester.view.viewInsets = const FakeViewPadding(bottom: 180);
      tester.view.resetPadding();
      await tester.pump();
      await tester.pump(Motion.fade ~/ 2);
      expect(tester.getRect(view), before);
      tester.view.resetViewInsets();
      tester.view.padding = const FakeViewPadding(bottom: 24);
      await tester.pump();
      await tester.pump(Motion.fade);
      await tester.pump(Motion.panel);
      await settled(tester);
      expect(tester.getRect(view), before);
      expect(app.host.sent('resize'), isEmpty);
    },
  );

  for (final reduced in [false, true]) {
    testWidgets(
      'landscape bars fade without reflowing the grid, reduced=$reduced',
      (tester) async {
        final app = await openPhone(tester, terminal: true, reduced: reduced);
        tester.view.physicalSize = const Size(800, 400);
        await settled(tester);
        await tester.pump(Motion.panel);
        final view = find.byType(TerminalView);
        final pane = find.byType(TerminalPane);
        final state = tester.state(pane);
        final focus = tester.widget<TerminalView>(view).focusNode!;
        focus.requestFocus();
        await tester.pump();
        final bar = find.byTooltip('Session details');
        final position = tester.getCenter(bar);
        double opacity() => tester
            .widget<FadeTransition>(
              find
                  .ancestor(of: bar, matching: find.byType(FadeTransition))
                  .first,
            )
            .opacity
            .value;
        for (final editing in [true, false]) {
          app.host.messages.clear();
          final before = tester.getRect(view);
          tester.view.viewInsets = FakeViewPadding(bottom: editing ? 180 : 0);
          await tester.pump();
          await tester.pump(Motion.fade ~/ 2);
          expect(bar, findsOneWidget);
          expect(opacity(), inExclusiveRange(0, 1));
          expect(tester.getCenter(bar), position);
          expect(tester.getRect(view), before);
          expect(app.host.sent('resize'), isEmpty);
          expect(tester.state(pane), same(state));
          expect(focus.hasFocus, isTrue);
          // Commit on the tick past the duration, then let the resize debounce run.
          await tester.pump(Motion.fade ~/ 2 + const Duration(milliseconds: 1));
          await tester.pump(Motion.panel);
          await settled(tester);
          if (editing) {
            expect(bar, findsNothing);
          } else {
            expect(opacity(), 1);
          }
          expect(tester.state(pane), same(state));
          expect(focus.hasFocus, isTrue);
          expect(tester.getRect(view), isNot(before));
          final render = tester.state<TerminalViewState>(view).renderTerminal;
          expect(
            app.host.sent('resize').single['rows'],
            render.size.height ~/ render.cellSize.height,
          );
        }
      },
    );
  }
}
