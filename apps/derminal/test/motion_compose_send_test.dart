import 'package:derminal/motion.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'motion_phone_pages_test.dart' show openPhone, settled;

void main() {
  for (final keyboard in [false, true]) {
    testWidgets(
      'Compose Send dismisses by activation source, keyboard=$keyboard',
      (tester) async {
        final app = await openPhone(tester, terminal: true);
        await settled(tester);
        await tester.tap(find.byTooltip('Compose text'));
        await settled(tester);
        await tester.enterText(find.byType(TextFormField), 'hello');
        final send = find.text('Send with Enter');
        final end = tester.getCenter(send).dy;
        if (keyboard) {
          Focus.of(tester.element(send)).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        } else {
          await tester.tap(send);
        }
        await tester.pump();
        expect(app.host.sent('input'), isNotEmpty);
        if (keyboard) {
          expect(send, findsNothing);
        } else {
          await tester.pump(Motion.page ~/ 2);
          expect(tester.getCenter(send).dy, greaterThan(end));
          await tester.pump(Motion.page ~/ 2);
        }
        await settled(tester);
        expect(send, findsNothing);
        expect(app.mobileTerminal, isTrue);
      },
    );
  }
}
