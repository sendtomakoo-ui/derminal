import 'package:derminal/motion.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import 'motion_terminal_test.dart' show above, startPane;

void main() {
  testWidgets('search leaves the first history row readable without resizing', (
    tester,
  ) async {
    final search = ValueNotifier(false);
    final host = await startPane(tester, search: search);
    final handle = host.app.currentTerminal!;
    handle.terminal.write('needle\r\n${'row\r\n' * 80}needle');
    await tester.pump(Motion.viewFade);
    final view = find.byType(TerminalView);
    final rect = tester.getRect(view);
    final bar = find.byTooltip('Close search');
    search.value = true;
    await tester.pump();
    await tester.pump(Motion.fade ~/ 2);
    expect(above<Opacity>(tester, bar).opacity, inExclusiveRange(0, 1));
    await tester.pump(Motion.fade ~/ 2);
    expect(above<Opacity>(tester, bar).opacity, 1);
    expect(tester.getCenter(bar).dy, lessThan(rect.center.dy));

    await tester.enterText(find.byType(TextField), 'needle');
    await tester.pump(const Duration(milliseconds: 160));
    await tester.pumpAndSettle();
    expect(find.text('2/2'), findsOneWidget);
    await tester.tap(find.byTooltip('Previous match'));
    await tester.pump();
    expect(handle.controller.highlights.single.range!.begin.y, 0);
    expect(tester.widget<TerminalView>(view).scrollController!.offset, 0);
    expect(tester.getCenter(bar).dy, greaterThan(rect.center.dy));
    expect(tester.getRect(view), rect);

    await tester.tap(find.byTooltip('Next match'));
    await tester.pump();
    expect(tester.getCenter(bar).dy, lessThan(rect.center.dy));
    search.value = false;
    await tester.pump();
    await tester.pump(Motion.fade);
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    expect(tester.getRect(view), rect);
    expect(host.sent('resize'), isEmpty);
    expect(tester.binding.transientCallbackCount, 0);
  });
}
