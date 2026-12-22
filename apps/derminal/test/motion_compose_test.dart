import 'package:derminal/motion.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'motion_terminal_test.dart' show startPane;

void main() {
  final send = find.text('Send with Enter');
  testWidgets('Compose retraces on barrier dismissal and stops animating', (
    tester,
  ) async {
    await startPane(tester, mobile: true);
    await tester.tap(find.byTooltip('Compose text'));
    await tester.pumpAndSettle();
    final end = tester.getCenter(send).dy;
    await tester.tapAt(const Offset(10, 10));
    await tester.pump();
    await tester.pump(Motion.page ~/ 2);
    expect(tester.getCenter(send).dy, greaterThan(end));
    await tester.pumpAndSettle();
    expect(send, findsNothing);
    expect(tester.binding.transientCallbackCount, 0);
  });
  testWidgets('keyboard opens Compose in a single frame', (tester) async {
    await startPane(tester, mobile: true);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(find.byTooltip('Compose text'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(ModalRoute.of(tester.element(send))!.animation!.value, 1);
  });
}
