import 'package:derminal/app_state.dart';
import 'package:derminal/main.dart';
import 'package:derminal/motion.dart';
import 'package:derminal/terminal_pane.dart';
import 'package:derminal/theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import 'client_fixture.dart';

Future<ClientHost> _start(
  WidgetTester tester, {
  SidebarSide side = SidebarSide.left,
  MotionPreference preference = MotionPreference.system,
}) async {
  preferences();
  final host = ClientHost();
  final app = host.app;
  addTearDown(app.dispose);
  final owner = (await host.connect()).auth['connectionId'];
  app.retryNow();
  host.emit('sessions', {
    'items': [
      for (final sid in [first, second])
        item(sid, {'controllerConnectionId': owner}),
    ],
  });
  await tester.pump();
  app.applyTheme(
    app.themeSpec.copyWith(
      layout: app.themeSpec.layout.copyWith(sidebarSide: side),
    ),
  );
  app.setMotion(preference);
  app.select(first);
  app.setSplit(second, vertical: true);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1520, 820);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appProvider.overrideWithValue(app)],
      child: const DerminalApp(),
    ),
  );
  await tester.pump();
  await tester.tap(find.byType(TerminalView).first);
  // Let xterm's tap timer expire before measuring panel changes.
  await tester.pump(const Duration(milliseconds: 350));
  expect(host.sent('resize'), hasLength(2));
  host.messages.clear();
  return host;
}

void _finalSizes(ClientHost host) {
  final messages = host.sent('resize');
  expect(messages, hasLength(2));
  for (final sid in [first, second]) {
    final size = messages.singleWhere((m) => m['sid'] == sid);
    final terminal = host.app.terminalFor(sid)!.terminal;
    expect(
      (size['cols'], size['rows']),
      (terminal.viewWidth, terminal.viewHeight),
    );
  }
  host.messages.clear();
}

void main() {
  final pane = find.byType(TerminalPane).first;
  final sidebar = find.text('Sessions');
  const middle = Duration(milliseconds: 120);
  for (final side in SidebarSide.values) {
    testWidgets(
      '$side sidebar and details hold both grids until the last frame',
      (tester) async {
        final host = await _start(tester, side: side);
        final states = tester.stateList(find.byType(TerminalPane)).toList();
        final focus = FocusManager.instance.primaryFocus;
        expect(focus?.debugLabel, 'Terminal');
        final start = tester.getRect(pane);
        final x = tester.getTopLeft(sidebar).dx;
        await tester.tap(find.byTooltip('Hide sessions sidebar'));
        await tester.pump();
        await tester.pump(middle);
        final mid = tester.getRect(pane);
        expect(mid.size, start.size);
        expect(host.sent('resize'), isEmpty);
        final moving = tester.getTopLeft(sidebar).dx;
        if (side == SidebarSide.left) {
          expect(moving, lessThan(x));
          expect(mid.left, inExclusiveRange(0, start.left));
          expect(start.left - mid.left, closeTo(x - moving, .01));
        } else {
          expect(moving, greaterThan(x));
          expect(mid.left, start.left);
        }
        expect(FocusManager.instance.primaryFocus, same(focus));
        await tester.pump(const Duration(milliseconds: 130));
        await tester.pump();
        expect(sidebar, findsNothing);
        final expanded = tester.getRect(pane);
        expect(expanded.width, greaterThan(start.width));
        _finalSizes(host);
        await tester.tap(find.byTooltip('Session details'));
        await tester.pump();
        await tester.pump(middle);
        expect(tester.getRect(pane), expanded);
        expect(host.sent('resize'), isEmpty);
        final details = find.text('Session details');
        final partlyOpen = tester.getTopLeft(details).dx;
        await tester.pump(const Duration(milliseconds: 130));
        await tester.pump();
        expect(tester.getTopLeft(details).dx, lessThan(partlyOpen));
        expect(tester.getSize(pane).width, lessThan(expanded.width));
        _finalSizes(host);
        expect(
          tester.stateList(find.byType(TerminalPane)),
          orderedEquals(states),
        );
        expect(FocusManager.instance.primaryFocus, same(focus));
      },
    );
  }

  testWidgets('reversing a slide retraces it without a resize', (tester) async {
    final host = await _start(tester);
    final start = tester.getRect(pane);
    await tester.tap(find.byTooltip('Hide sessions sidebar'));
    await tester.pump();
    await tester.pump(middle);
    final mid = tester.getRect(pane);
    expect(mid.left, inExclusiveRange(0, start.left));
    await tester.tap(find.byTooltip('Show sessions sidebar'));
    await tester.pump();
    expect(tester.getRect(pane), mid);
    await tester.pump(const Duration(milliseconds: 40));
    expect(tester.getRect(pane).left, inExclusiveRange(mid.left, start.left));
    await tester.pump(Motion.panel);
    expect(tester.getRect(pane), start);
    expect(host.sent('resize'), isEmpty);
  });

  testWidgets('reduced motion snaps the grid and fades the stationary panel', (
    tester,
  ) async {
    final host = await _start(tester, preference: MotionPreference.reduced);
    final before = tester.getRect(sidebar);
    final width = tester.getSize(pane).width;
    await tester.tap(find.byTooltip('Hide sessions sidebar'));
    await tester.pump();
    final expanded = tester.getRect(pane);
    expect(expanded.width, greaterThan(width));
    _finalSizes(host);
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.getRect(sidebar), before);
    expect(tester.getRect(pane), expanded);
    final fades = tester.widgetList<FadeTransition>(
      find.ancestor(of: sidebar, matching: find.byType(FadeTransition)),
    );
    expect(fades.map((f) => f.opacity.value), contains(inExclusiveRange(0, 1)));
    await tester.pump(Motion.panel);
    expect(sidebar, findsNothing);
    expect(host.sent('resize'), isEmpty);
  });

  testWidgets('Full overrides the system reduced motion setting', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final host = await _start(tester, preference: MotionPreference.full);
    final start = tester.getRect(pane);
    await tester.tap(find.byTooltip('Hide sessions sidebar'));
    await tester.pump();
    await tester.pump(middle);
    expect(tester.getRect(pane).left, inExclusiveRange(0, start.left));
    expect(host.sent('resize'), isEmpty);
    await tester.pump(const Duration(milliseconds: 130));
    _finalSizes(host);
  });
}
