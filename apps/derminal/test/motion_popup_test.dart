import 'package:derminal/motion.dart';
import 'package:derminal/session_tools.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';

void main() {
  Future<void> start(WidgetTester tester, MotionPreference preference) async {
    preferences();
    final host = ClientHost();
    final app = host.app;
    addTearDown(app.dispose);
    app.retryNow();
    host.emit('sessions', {
      'items': [item(first)],
    });
    await tester.pump();
    await tester.pumpWidget(
      Motion(
        preference: preference,
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: SessionActions(app: app, session: app.current!),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  double menu(WidgetTester tester) =>
      ModalRoute.of(tester.element(find.text('Rename')))!.animation!.value;

  testWidgets('session menu opens from the button and settles', (tester) async {
    await start(tester, MotionPreference.full);
    final anchor = tester.getRect(find.byIcon(Icons.more_horiz));
    await tester.tap(find.byTooltip('Session actions'));
    await tester.pump();
    await tester.pump(Motion.menu ~/ 4);
    expect(menu(tester), inExclusiveRange(0, 1));
    await tester.pump(Motion.menu * 3 ~/ 4);
    expect(menu(tester), 1);
    expect(tester.getTopLeft(find.text('Rename')).dx, closeTo(anchor.left, 40));
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('reduced session menu opens without growth', (tester) async {
    await start(tester, MotionPreference.reduced);
    await tester.tap(find.byTooltip('Session actions'));
    await tester.pump();
    expect(menu(tester), 1);
  });

  testWidgets('activating a focused session menu is instant', (tester) async {
    await start(tester, MotionPreference.full);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(menu(tester), 1);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
  });
}
