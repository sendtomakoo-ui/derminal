import 'package:derminal/desktop.dart';
import 'package:derminal/motion.dart';
import 'package:derminal/terminal_pane.dart';
import 'package:derminal/theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import 'client_fixture.dart';

Future<ClientHost> _start(
  WidgetTester tester, {
  bool split = false,
  bool approval = false,
  MotionPreference motion = MotionPreference.full,
  Size size = const Size(1520, 820),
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
        item(sid, {
          'controllerConnectionId': owner,
          if (approval && sid == first) 'status': 'approval',
        }),
    ],
  });
  await tester.pump();
  app.select(first);
  if (split) app.setSplit(second, vertical: true);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    Motion(
      preference: motion,
      child: ListenableBuilder(
        listenable: app,
        builder: (_, _) => MaterialApp(
          theme: derminalTheme(desktop: true, spec: app.themeSpec),
          themeAnimationDuration: Duration.zero,
          home: DesktopWorkspace(app: app, manageWindow: false),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  host.messages.clear();
  return host;
}

Finder _line(String name) => find.byKey(ValueKey('$name-signal'));

void main() {
  final panes = find.byType(TerminalPane);
  testWidgets(
    'panel intent survives key release; typing does not swallow clicks',
    (tester) async {
      await _start(tester);
      final start = tester.getRect(panes);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      tester
          .widget<ToolButton>(
            find.byWidgetPredicate(
              (w) => w is ToolButton && w.label == 'Hide sessions sidebar',
            ),
          )
          .onPressed!();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(find.text('Sessions'), findsNothing);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      await tester.tap(find.byTooltip('Show sessions sidebar'));
      await tester.pump();
      await tester.pump(Motion.panel ~/ 2);
      expect(tester.getRect(panes).left, inExclusiveRange(6, start.left));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      await tester.pump(Motion.panel);
      expect(tester.getRect(panes), start);
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
    },
  );

  testWidgets(
    'details snap across the breakpoint and grip shows keyboard focus',
    (tester) async {
      final app = (await _start(tester, split: true)).app;
      await tester.tap(find.byTooltip('Session details'));
      await tester.pumpAndSettle();
      final start = tester.getRect(panes.last);
      tester.view.physicalSize = const Size(1039, 820);
      await tester.pump();
      expect(find.text('Session details'), findsNothing);
      tester.view.physicalSize = const Size(1520, 820);
      await tester.pump();
      expect(tester.getRect(panes.last), start);
      final grip = find.byKey(const ValueKey('split-grip'));
      Focus.of(tester.element(grip)).requestFocus();
      await tester.pump();
      await tester.pump();
      expect(tester.widget<ColoredBox>(grip).color, app.themeSpec.primary);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(tester.getRect(panes.last).width, lessThan(start.width));
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
    },
  );
  testWidgets('card gutters, grip and signals fit every desktop layout', (
    tester,
  ) async {
    final app = (await _start(
      tester,
      split: true,
      approval: true,
      size: const Size(760, 460),
    )).app;
    for (final spec in ThemeSpec.builtIns) {
      for (final side in SidebarSide.values) {
        for (final style in HeaderStyle.values) {
          app.applyTheme(
            spec.copyWith(
              layout: spec.layout.copyWith(
                sidebarSide: side,
                headerStyle: style,
              ),
            ),
          );
          await tester.pump();
          final gutter = ['Compact Pro', 'High Contrast'].contains(spec.name)
              ? 0
              : 6;
          final a = tester.getRect(panes.first);
          final b = tester.getRect(panes.last);
          expect(a.left, (side == SidebarSide.left ? 226 : 0) + gutter);
          expect(b.right, (side == SidebarSide.left ? 760 : 534) - gutter);
          expect(b.left - a.right, 6);
          final card = tester.widget<ClipRRect>(
            find
                .ancestor(of: panes.first, matching: find.byType(ClipRRect))
                .first,
          );
          expect(card.borderRadius, BorderRadius.circular(spec.cornerRadius));
          for (final name in ['tab', 'pane', 'row']) {
            final line = _line(name);
            expect(tester.getSize(line).shortestSide, 2);
            expect(tester.widget<ColoredBox>(line).color, spec.warning);
          }
          expect(tester.takeException(), isNull);
        }
      }
    }
    await tester.tap(find.byType(TerminalView).last);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(panes.last).contains(tester.getCenter(_line('pane'))),
      isTrue,
    );
    expect(
      tester.widget<ColoredBox>(_line('pane')).color,
      app.themeSpec.primary,
    );
    expect(tester.binding.transientCallbackCount, 0);
  });
}
