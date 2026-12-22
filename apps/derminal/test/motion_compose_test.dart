import 'package:derminal/motion.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'motion_terminal_test.dart' show startPane, above;

void main() {
  final send = find.text('Send with Enter');
  for (final reduced in [false, true]) {
    testWidgets(
      'compose enters and retraces without resizing, reduced=$reduced',
      (tester) async {
        final host = await startPane(tester, mobile: true, reduced: reduced);
        await tester.tap(find.byTooltip('Compose text'));
        await tester.pump();
        await tester.pump(Motion.page ~/ 4);
        final y = tester.getCenter(send).dy;
        if (reduced) {
          expect(above<Opacity>(tester, send).opacity, inExclusiveRange(0, 1));
        }
        await tester.pump(Motion.page);
        final end = tester.getCenter(send).dy;
        expect(end, reduced ? y : lessThan(y));
        await tester.tapAt(const Offset(10, 10));
        await tester.pump();
        await tester.pump(Motion.page ~/ 2);
        expect(tester.getCenter(send).dy, reduced ? end : greaterThan(end));
        await tester.pumpAndSettle();
        expect(send, findsNothing);
        expect(host.sent('resize').length, lessThanOrEqualTo(1));
        expect(tester.binding.transientCallbackCount, 0);
      },
    );
  }
  testWidgets('partial drag springs back; drag dismissal preserves draft', (
    tester,
  ) async {
    final host = await startPane(tester, mobile: true);
    final open = find.byTooltip('Compose text');
    await tester.tap(open);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'draft');
    final handle =
        tester.getTopLeft(find.text('Compose text')) - const Offset(0, 32);
    final start = tester.getCenter(send).dy;
    final drag = await tester.startGesture(handle);
    await drag.moveBy(const Offset(0, 25));
    await drag.moveBy(const Offset(0, 40));
    await tester.pump();
    final offset = tester.getCenter(send).dy;
    expect(offset, greaterThan(start));
    await drag.up();
    await tester.pump();
    await tester.pump(Motion.sheetRelease ~/ 10);
    expect(tester.getCenter(send).dy, inExclusiveRange(start, offset));
    await tester.pumpAndSettle();
    expect(tester.getCenter(send).dy, start);
    await tester.dragFrom(handle, const Offset(0, 310));
    await tester.pumpAndSettle();
    expect(send, findsNothing);
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.text('draft'), findsOneWidget);
    expect(host.sent('input'), isEmpty);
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
