import 'package:derminal/middle_scroll.dart';
import 'package:derminal/motion.dart';
import 'package:derminal/terminal_pane.dart';
import 'package:derminal/theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import 'client_fixture.dart';

Future<ClientHost> startPane(
  WidgetTester tester, {
  bool mobile = false,
  bool reduced = false,
  bool controlled = true,
  ValueNotifier<bool>? search,
  bool instant = false,
}) async {
  preferences();
  final host = ClientHost();
  final app = host.app;
  addTearDown(app.dispose);
  final owner = (await host.connect()).auth['connectionId'];
  app.retryNow();
  host.emit('sessions', {
    'items': [
      item(first, {if (controlled) 'controllerConnectionId': owner}),
    ],
  });
  await tester.pump();
  app.select(first);
  app.mobileTerminal = mobile;
  await tester.pumpWidget(
    Motion(
      preference: reduced ? MotionPreference.reduced : MotionPreference.full,
      child: MaterialApp(
        theme: derminalTheme(desktop: !mobile),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: Listenable.merge([app, search]),
            builder: (_, _) => TerminalPane(
              app: app,
              handle: app.currentTerminal!,
              session: app.current!,
              mobile: mobile,
              search: search?.value ?? false,
              instantSearch: instant,
              closeSearch: () {
                search?.value = false;
              },
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.pump(const Duration(milliseconds: 400));
  host.messages.clear();
  return host;
}

T above<T extends Widget>(WidgetTester tester, Finder finder) =>
    tester.widget<T>(find.ancestor(of: finder, matching: find.byType(T)).first);

void main() {
  for (final reduced in [false, true]) {
    testWidgets(
      'strips fade away from the cursor without resizing, reduced=$reduced',
      (tester) async {
        final search = ValueNotifier(false);
        final host = await startPane(tester, reduced: reduced, search: search);
        final terminal = find.byType(TerminalView);
        final rect = tester.getRect(terminal);
        final app = host.app;
        app.rejected[first] = 'Denied';
        search.value = true;
        await tester.pump();
        await tester.pump(Motion.fade ~/ 2);
        final input = find.textContaining('Denied');
        final bar = find.byTooltip('Close search');
        final y = tester.getTopLeft(input).dy;
        for (final f in [bar, input]) {
          expect(above<Opacity>(tester, f).opacity, inExclusiveRange(0, 1));
          expect(tester.getCenter(f).dy, greaterThan(rect.center.dy));
        }
        await tester.pump(Motion.fade ~/ 2);
        expect(above<Opacity>(tester, input).opacity, 1);
        expect(tester.getTopLeft(input).dy, reduced ? y : lessThan(y));
        // A redraw that passes through the other half moves nothing.
        final terminalModel = app.currentTerminal!.terminal;
        terminalModel.write('\x1b[999;1H');
        await tester.pump(Motion.viewFade ~/ 2);
        await tester.pump();
        expect(tester.getCenter(input).dy, greaterThan(rect.center.dy));
        terminalModel.write('\x1b[1;1H');
        await tester.pump(Motion.viewFade);
        expect(tester.getCenter(input).dy, greaterThan(rect.center.dy));
        terminalModel.write('\x1b[999;1H');
        await tester.pump(Motion.viewFade);
        await tester.pump();
        expect(tester.getCenter(input).dy, lessThan(rect.center.dy));
        app.rejected.clear();
        search.value = false;
        await tester.pump();
        await tester.pump(Motion.fade ~/ 2);
        expect(above<Opacity>(tester, input).opacity, inExclusiveRange(0, 1));
        await tester.pump(Motion.fade);
        expect(input, findsNothing);
        await tester.pumpAndSettle();
        expect(tester.getRect(terminal), rect);
        expect(host.sent('resize'), isEmpty);
        expect(tester.binding.transientCallbackCount, 0);
      },
    );
  }
  testWidgets('shortcut search opens and closes in one frame', (tester) async {
    final search = ValueNotifier(false);
    final host = await startPane(tester, search: search, instant: true);
    search.value = true;
    await tester.pump();
    final bar = find.byTooltip('Close search');
    expect(above<Opacity>(tester, bar).opacity, 1);
    search.value = false;
    await tester.pump();
    expect(bar, findsNothing);
    expect(host.sent('resize'), isEmpty);
  });
  testWidgets(
    'control fades in, approval pulses once and exit hides no output',
    (tester) async {
      final host = await startPane(tester, controlled: false);
      void status(String value) => host.emit('sessions', {
        'items': [
          item(first, {
            'controllerConnectionId': host.app.connectionId,
            'status': value,
          }),
        ],
      });
      status('approval');
      await tester.pump();
      await tester
          .pump(); // Deliver the host stream before timing the transition.
      await tester.pump(Motion.fade ~/ 2);
      final label = find.text('Approval');
      expect(
        above<FadeTransition>(tester, label).opacity.value,
        inExclusiveRange(0, 1),
      );
      final caution = derminalTheme().extension<DerminalTheme>()!.caution;
      final signal = find.byWidgetPredicate(
        (w) => w is ColoredBox && w.color == caution,
      );
      expect(
        above<FadeTransition>(tester, signal.first).opacity.value,
        inExclusiveRange(0, 1),
      );
      await tester.pump(Motion.fade);
      expect(above<Opacity>(tester, label).opacity, lessThan(1));
      await tester.pump(Motion.fade * 2);
      expect(above<Opacity>(tester, label).opacity, 1);
      status('completed');
      host.app.currentTerminal!.earlierOutputTrimmed = true;
      await tester.pumpAndSettle();
      final output = tester.getRect(find.byType(TerminalView));
      for (final notice in [
        find.textContaining('The session has completed.'),
        find.text('The host trimmed earlier output'),
      ]) {
        expect(tester.getRect(notice).overlaps(output), isFalse);
      }
      expect(tester.binding.transientCallbackCount, 0);
    },
  );
  testWidgets('pinch previews size without committing before release', (
    tester,
  ) async {
    final host = await startPane(tester, mobile: true);
    final size = host.app.fontSize;
    final center = tester.getCenter(find.byType(TerminalView));
    final a = await tester.startGesture(center - const Offset(100, 0));
    final b = await tester.startGesture(center + const Offset(100, 0));
    await a.moveBy(const Offset(-100, 0));
    await tester.pump();
    final preview = find.text('${(size * 1.5).round()} pt');
    expect(preview, findsOneWidget);
    expect(host.app.fontSize, size);
    expect(host.sent('resize'), isEmpty);
    await a.up();
    await b.up();
    await tester.pump();
    expect(preview, findsNothing);
    expect(host.app.fontSize, size * 1.5);
    await tester.pump(const Duration(milliseconds: 400));
  });
  testWidgets('middle marker fades at press and Escape cancels at once', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MiddleScroll(
            child: ListView(children: const [SizedBox(height: 1800)]),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(
      const Offset(200, 200),
      kind: PointerDeviceKind.mouse,
      buttons: kMiddleMouseButton,
    );
    await tester.pump();
    await tester.pump(Motion.hover ~/ 2);
    final marker = find.byIcon(Icons.unfold_more);
    expect(tester.getCenter(marker), const Offset(200, 200));
    double level() => above<FadeTransition>(tester, marker).opacity.value;
    expect(level(), inExclusiveRange(0, 1));
    await tester.pump(Motion.hover ~/ 2);
    expect(level(), 1);
    await gesture.up();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(level(), 0);
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
  });
}
