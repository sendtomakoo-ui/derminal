import 'package:derminal/motion.dart';
import 'package:derminal/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import 'motion_phone_pages_test.dart' show openPhone, settled;

Finder _key(String name) => find.byWidgetPredicate(
  (widget) => widget is Tooltip && widget.message == name,
);

Future<void> _tap(WidgetTester tester, String name) async {
  await tester.ensureVisible(_key(name));
  await tester.pump();
  await tester.tap(_key(name));
  await tester.pump();
}

void main() {
  for (final reduced in [false, true]) {
    testWidgets(
      'deck holds the grid and sends only its final resize, reduced=$reduced',
      (tester) async {
        final app = await openPhone(tester, terminal: true, reduced: reduced);
        await settled(tester);
        await tester.pump(Motion.panel);
        final view = find.byType(TerminalView);
        final openY = tester.getTopLeft(_key('Hide terminal keyboard')).dy;
        for (final show in [false, true]) {
          final before = tester.getSize(view);
          app.host.messages.clear();
          await _tap(
            tester,
            show ? 'Show terminal keyboard' : 'Hide terminal keyboard',
          );
          await tester.pump(Motion.panel ~/ 2);
          final toggle = _key(
            show ? 'Hide terminal keyboard' : 'Show terminal keyboard',
          );
          final y = tester.getTopLeft(toggle).dy;
          expect(y, reduced ? equals(openY) : greaterThan(openY));
          expect(tester.getSize(view), before);
          expect(app.host.sent('resize'), isEmpty);
          await tester.pump(Motion.panel ~/ 2);
          // The first tick past the duration commits layout; then the mobile
          // viewport debounce runs against that final size.
          await tester.pump(const Duration(milliseconds: 1));
          await tester.pump(Motion.panel);
          await settled(tester);
          final terminal = tester.state<TerminalViewState>(view).renderTerminal;
          final size = app.host.sent('resize').single;
          expect(size['cols'], terminal.size.width ~/ terminal.cellSize.width);
          expect(
            size['rows'],
            terminal.size.height ~/ terminal.cellSize.height,
          );
          expect(tester.getSize(view), isNot(before));
        }
      },
    );
  }

  testWidgets('an interrupted hide returns to the same grid with no resize', (
    tester,
  ) async {
    final app = await openPhone(tester, terminal: true);
    await settled(tester);
    await tester.pump(Motion.panel);
    app.host.messages.clear();
    await _tap(tester, 'Hide terminal keyboard');
    await tester.pump(Motion.panel ~/ 2);
    await _tap(tester, 'Show terminal keyboard');
    await settled(tester);
    await tester.pump(Motion.panel);
    expect(app.host.sent('resize'), isEmpty);
  });

  testWidgets(
    'High Contrast distinguishes armed and locked by shape and speech; layers fade',
    (tester) async {
      await openPhone(
        tester,
        terminal: true,
        theme: ThemeSpec.builtIns.firstWhere(
          (spec) => spec.name == 'High Contrast',
        ),
      );
      await settled(tester);
      Border edge() =>
          (tester
                          .widget<DecoratedBox>(
                            find.byKey(const ValueKey('Control indicator')),
                          )
                          .decoration
                      as BoxDecoration)
                  .border!
              as Border;
      String value() => tester
          .getSemantics(find.bySemanticsLabel('Control'))
          .getSemanticsData()
          .value;
      await _tap(tester, 'Control');
      expect(value(), 'One-shot');
      expect(edge().isUniform, isTrue);
      await _tap(tester, 'Lock armed modifiers');
      expect(value(), 'Locked');
      expect(edge().isUniform, isFalse);
      expect(edge().bottom.width, greaterThan(0));
      await _tap(tester, 'Expand terminal keyboard');
      await settled(tester);
      await _tap(tester, 'Navigation');
      await tester.pump(Motion.fade ~/ 2);
      final fade = find
          .ancestor(of: _key('Home'), matching: find.byType(FadeTransition))
          .first;
      expect(
        tester.widget<FadeTransition>(fade).opacity.value,
        inExclusiveRange(0, 1),
      );
      await tester.pump(Motion.fade ~/ 2);
      await settled(tester);
      expect(tester.widget<FadeTransition>(fade).opacity.value, 1);
    },
  );
}
