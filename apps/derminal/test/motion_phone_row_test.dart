import 'package:derminal/motion.dart';
import 'package:derminal/session_tools.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';
import 'motion_phone_pages_test.dart' show openPhone, settled;

void main() {
  final line = find.byKey(const ValueKey('row-signal'));
  final title = find.descendant(
    of: find.byType(SessionList),
    matching: find.text('First'),
  );

  for (final reduced in [false, true]) {
    testWidgets(
      'Back shows the selected phone row without shifting it, reduced=$reduced',
      (tester) async {
        final app = await openPhone(tester, reduced: reduced);
        await settled(tester);
        final before = tester.getTopLeft(title);
        expect(line, findsNothing);
        await tester.tap(title);
        await tester.pump();
        await tester.pump(Motion.page ~/ 2);
        expect(line, findsOneWidget);
        expect(tester.getTopLeft(title), before);
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump();
        await tester.pump(Motion.page ~/ 2);
        await settled(tester);
        expect(app.mobileTerminal, isFalse);
        expect(app.selected, first);
        expect(tester.getTopLeft(title), before);
        expect(tester.getSize(line).width, 2);
        expect(
          tester.getRect(line).center.dy,
          inInclusiveRange(
            tester.getTopLeft(title).dy,
            tester.getTopLeft(find.text('Second')).dy,
          ),
        );
        expect(tester.widget<ColoredBox>(line).color, app.themeSpec.primary);
        app.update(first, state: 'approval');
        await tester.pump();
        expect(tester.widget<ColoredBox>(line).color, app.themeSpec.warning);
        expect(tester.getTopLeft(title).dx, before.dx);
        await settled(tester);
      },
    );
  }

  testWidgets('keyboard selection leaves one signal on the last opened row', (
    tester,
  ) async {
    final app = await openPhone(tester);
    await settled(tester);
    app.select(second, openOnMobile: false);
    await tester.pump();
    final previous = tester.getTopLeft(line);
    Focus.of(tester.element(title)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(app.selected, first);
    expect(app.mobileTerminal, isTrue);
    // Apply the nested navigator's post-frame pop notification.
    await tester.pump();
    await tester.binding.handlePopRoute();
    await settled(tester);
    expect(app.mobileTerminal, isFalse);
    expect(line, findsOneWidget);
    expect(tester.getTopLeft(line).dy, lessThan(previous.dy));
  });
}
