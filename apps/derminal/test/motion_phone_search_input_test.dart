import 'package:derminal/motion.dart';
import 'package:derminal/terminal_keyboard.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';
import 'motion_terminal_test.dart' show startPane;

void main() {
  testWidgets('phone search keeps its IME when the deck or terminal changes', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(720, 400);
    addTearDown(tester.view.reset);
    final search = ValueNotifier(true);
    final host = await startPane(tester, mobile: true, search: search);
    final field = find.byType(TextField);
    final state = tester.state(field);
    const editing = TextEditingValue(
      text: 'searching',
      selection: TextSelection(baseOffset: 6, extentOffset: 8),
      composing: TextRange(start: 4, end: 9),
    );
    await tester.showKeyboard(field);
    tester.testTextInput.updateEditingValue(editing);
    await tester.pump();
    Future<void> check({required bool deck}) async {
      await tester.pump();
      await tester.pump();
      await tester.pump(Motion.panel);
      await tester.pump(Motion.panel);
      expect(
        find.byType(TerminalKeyboard),
        deck ? findsOneWidget : findsNothing,
      );
      expect(tester.state(field), same(state));
      final input = tester.widget<TextField>(field);
      expect(input.controller!.value, editing);
      expect(input.focusNode!.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);
      expect(host.sent('resize').length, lessThanOrEqualTo(1));
      host.messages.clear();
    }

    await check(deck: true);
    tester.view.physicalSize = const Size(720, 140);
    await check(deck: false);
    tester.view.physicalSize = const Size(720, 400);
    await check(deck: true);
    for (final control in [false, true]) {
      host.emit('sessions', {
        'items': [
          item(first, {
            if (control) 'controllerConnectionId': host.app.connectionId,
          }),
        ],
      });
      await check(deck: control);
    }
    host.app.currentTerminal!.reset(0);
    host.emit('sessions', {
      'items': [
        item(first, {'controllerConnectionId': host.app.connectionId}),
      ],
    });
    await check(deck: true);
    search.value = false;
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
  });
}
