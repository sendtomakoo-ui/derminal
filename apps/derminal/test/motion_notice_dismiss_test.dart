import 'package:derminal/motion.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';
import 'motion_terminal_test.dart' show above, startPane;

void main() {
  testWidgets(
    'Enter dismisses an input notice instantly; the next click fades',
    (tester) async {
      final host = await startPane(tester);
      final button = find.byTooltip('Dismiss input notice');
      Future<void> reject() async {
        host.app.input(first, 'x');
        host.emit('nack', {
          'id': host.sent('input').last['id'],
          'reason': 'input_busy',
        });
        await tester.pumpAndSettle();
        expect(button, findsOneWidget);
        expect(above<Opacity>(tester, button).opacity, 1);
      }

      await reject();
      final focus = Focus.of(tester.element(find.byIcon(Icons.close)));
      focus.requestFocus();
      await tester.pump();
      expect(focus.hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(host.app.rejected, isEmpty);
      expect(button, findsNothing);
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);

      await reject();
      await tester.tap(button);
      await tester.pump();
      await tester.pump(Motion.fade ~/ 2);
      expect(above<Opacity>(tester, button).opacity, inExclusiveRange(0, 1));
      await tester.pump(Motion.fade);
      expect(button, findsNothing);
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
    },
  );
}
