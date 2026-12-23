import 'package:derminal/app_state.dart';
import 'package:derminal/mobile.dart';
import 'package:derminal/motion.dart';
import 'package:derminal/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import 'client_fixture.dart';
import 'motion_phone_pages_test.dart' show Phone, openPhone, settled;

double _fade(WidgetTester tester, Finder target) => tester
    .widget<FadeTransition>(
      find.ancestor(of: target, matching: find.byType(FadeTransition)).first,
    )
    .opacity
    .value;

void main() {
  testWidgets('phone approval bar leaves the last cursor row visible', (
    tester,
  ) async {
    final app = await openPhone(tester, terminal: true);
    await settled(tester);
    await tester.pump(Motion.panel);
    final terminal = app.currentTerminal!.terminal;
    terminal.write('\x1b[999;1H');
    await tester.pump(Motion.viewFade);
    app.update(first, state: 'approval');
    await tester.pump();
    await tester.pump(Motion.panel ~/ 2);
    final prompt = find.text('Answer the approval prompt.');
    final entering = tester.getTopLeft(prompt).dy;
    await settled(tester);
    expect(entering, lessThan(tester.getTopLeft(prompt).dy));
    expect(terminal.buffer.cursorY, terminal.viewHeight - 1);
    final view = find.byType(TerminalView);
    final grid = tester.getRect(view);
    final cursor = tester.state<TerminalViewState>(view).globalCursorRect;
    final row = Rect.fromLTRB(grid.left, cursor.top, grid.right, cursor.bottom);
    final bar = tester.getRect(
      find
          .ancestor(
            of: find.text('Answer the approval prompt.'),
            matching: find.byType(Material),
          )
          .first,
    );
    expect(grid.contains(row.center), isTrue);
    expect(
      bar.overlaps(row),
      isFalse,
      reason: 'approval $bar, cursor row $row',
    );
  });

  for (final reduced in [false, true]) {
    testWidgets('phone bars overlay the grid, reduced=$reduced', (
      tester,
    ) async {
      final app = await openPhone(tester, terminal: true, reduced: reduced);
      await settled(tester);
      await tester.pump(
        Motion.panel,
      ); // Flush the initial mobile grid debounce.
      expect(app.host.sent('resize'), hasLength(1));
      app.host.messages.clear();
      final view = find.byType(TerminalView);
      final size = tester.getSize(view);
      Future<void> check(Finder bar) async {
        await tester.pump();
        await tester.pump(Motion.panel ~/ 2);
        final y = tester.getTopLeft(bar).dy;
        if (reduced) expect(_fade(tester, bar), inExclusiveRange(0, 1));
        await tester.pump(Motion.panel ~/ 2);
        await settled(tester);
        expect(tester.getTopLeft(bar).dy, reduced ? equals(y) : lessThan(y));
        expect(tester.getSize(view), size);
        expect(app.host.sent('resize'), isEmpty);
      }

      app.update(first, state: 'approval');
      await check(find.text('Answer the approval prompt.'));
      app.update(first);
      await settled(tester);
      app.currentTerminal!.terminal.write('select me');
      await tester.pump();
      final render = tester.state<TerminalViewState>(view).renderTerminal;
      await tester.longPressAt(
        render.localToGlobal(
          render.getOffset(const CellOffset(1, 0)) +
              render.cellSize.center(Offset.zero),
        ),
      );
      await check(find.text('Select all'));
      app.currentTerminal!.controller.clearSelection();
      await settled(tester);
      expect(find.text('Select all'), findsNothing);
    });

    testWidgets(
      'pairing fades and the success logo respects reduced=$reduced',
      (tester) async {
        final app = await openPhone(
          tester,
          reduced: reduced,
          prepare: (app) => app.status = LinkStatus.unpaired,
        );
        app.change(() => app.pairing = true);
        await tester.pump();
        await tester.pump(Motion.viewFade ~/ 2);
        expect(
          _fade(tester, find.text('Pairing with the host')),
          inExclusiveRange(0, 1),
        );
        await settled(tester);
        app.change(() {
          app.pairing = false;
          app.status = LinkStatus.online;
        });
        await tester.pump();
        await tester.pump(Motion.viewFade ~/ 2);
        double scale() => tester
            .widget<Transform>(
              find
                  .ancestor(
                    of: find.byType(Wordmark).last,
                    matching: find.byType(Transform),
                  )
                  .first,
            )
            .transform
            .entry(0, 0);
        expect(scale(), reduced ? equals(1) : inExclusiveRange(.95, 1));
        await tester.pump(Motion.viewFade ~/ 2);
        await settled(tester);
        expect(scale(), 1);
        expect(find.text('Pairing with the host'), findsNothing);
      },
    );
  }

  testWidgets('read-only fades without replacing the view', (tester) async {
    final app = await openPhone(tester, terminal: true);
    final state = tester.state(find.byType(TerminalView));
    app.change(() => app.readOnly = true);
    await tester.pump();
    await tester.pump(Motion.fade ~/ 2);
    expect(
      _fade(tester, find.text('Read-only device')),
      inExclusiveRange(0, 1),
    );
    await settled(tester);
    expect(tester.state(find.byType(TerminalView)), same(state));
  });

  testWidgets('lock is instant, unlock fades away without retaining controls', (
    tester,
  ) async {
    final app = Phone()..locked = true;
    addTearDown(app.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: derminalTheme(desktop: false),
        home: ListenableBuilder(
          listenable: app,
          builder: (_, _) => PhoneLock(app: app),
        ),
      ),
    );
    expect(_fade(tester, find.text('Unlock')), 1);
    app.change(() => app.locked = false);
    await tester.pump();
    await tester.pump(Motion.viewFade ~/ 2);
    expect(_fade(tester, find.text('Unlock')), inExclusiveRange(0, 1));
    await settled(tester);
    expect(find.text('Unlock'), findsNothing);
  });
}
