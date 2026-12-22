import 'package:derminal/app_state.dart';
import 'package:derminal/desktop.dart';
import 'package:derminal/motion.dart';
import 'package:derminal/protocol.dart';
import 'package:derminal/session_tools.dart';
import 'package:derminal/terminal_pane.dart';
import 'package:derminal/theme.dart';
import 'package:flutter/gestures.dart';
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
  testWidgets('search captures shortcut origin before the keys are released', (
    tester,
  ) async {
    await _start(tester);
    for (final open in [true, false]) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      final pane = tester.widget<TerminalPane>(panes);
      expect(pane.search, open);
      expect(pane.instantSearch, isTrue);
    }
    await tester.tap(find.byTooltip('Find in terminal (Ctrl+Shift+F)'));
    await tester.pump();
    expect(tester.widget<TerminalPane>(panes).instantSearch, isFalse);
  });
  Finder tab(String title) => find.descendant(
    of: find.byType(ReorderableListView),
    matching: find.text(title),
  );
  Finder row(String title) =>
      find.descendant(of: find.byType(SessionList), matching: find.text(title));
  double left(WidgetTester tester, Finder finder) =>
      tester.getTopLeft(finder).dx;
  double opacity(WidgetTester tester, Finder child) => tester
      .widgetList<FadeTransition>(
        find.ancestor(of: child, matching: find.byType(FadeTransition)),
      )
      .fold(1.0, (a, f) => a * f.opacity.value);

  testWidgets(
    'palette opens in one frame from click and shortcut; arrows jump',
    (tester) async {
      await _start(tester);
      for (final click in [true, false]) {
        if (click) {
          await tester.tap(find.byTooltip('Command palette (Ctrl+K)'));
        } else {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        }
        await tester.pump();
        final dialog = find.byType(Dialog);
        expect(ModalRoute.of(tester.element(dialog))!.animation!.value, 1);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(
          tester
              .widget<ListTile>(
                find.widgetWithText(ListTile, 'Find in terminal'),
              )
              .selected,
          isTrue,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(dialog, findsNothing);
        await tester.pumpAndSettle();
      }
      expect(tester.binding.transientCallbackCount, 0);
    },
  );

  for (final reduced in [false, true]) {
    testWidgets(
      'title hover fades, press releases and new pairing pulses once, reduced=$reduced',
      (tester) async {
        final host = await _start(
          tester,
          motion: reduced ? MotionPreference.reduced : MotionPreference.full,
        );
        final button = find.byTooltip('Settings');
        final pointer = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await pointer.addPointer();
        addTearDown(pointer.removePointer);
        final target = tester.getCenter(button);
        await pointer.moveTo(target);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        final hover = find.byKey(const ValueKey('title-hover'));
        expect(
          tester.widgetList<FadeTransition>(hover).map((f) => f.opacity.value),
          contains(inExclusiveRange(0, 1)),
        );
        await tester.pump(const Duration(milliseconds: 51));
        expect(
          tester.widgetList<FadeTransition>(hover).map((f) => f.opacity.value),
          contains(1),
        );
        double scale(Finder finder) => tester
            .widgetList<ScaleTransition>(
              find.ancestor(of: finder, matching: find.byType(ScaleTransition)),
            )
            .fold(1.0, (a, f) => a * f.scale.value);
        final icon = find.descendant(
          of: button,
          matching: find.byIcon(Icons.settings_outlined),
        );
        await pointer.down(target);
        await tester.pump();
        await tester.pump(Motion.press ~/ 2);
        expect(
          scale(icon),
          reduced ? equals(1) : inExclusiveRange(Motion.pressScale, 1),
        );
        await pointer.cancel();
        await tester.pumpAndSettle();
        expect(scale(icon), 1);
        host.emit('pair_pending', {'requestId': first});
        await tester.pump(); // Deliver the host event before the first tick.
        await tester.pump();
        await tester.pump(Motion.fade ~/ 2);
        final pairing = find.text('Pairing requests (1)');
        expect(opacity(tester, pairing), inExclusiveRange(0, 1));
        expect(scale(pairing), reduced ? equals(1) : greaterThan(1));
        expect(pairing.hitTestable(), findsOneWidget);
        await tester.pump(Motion.panel);
        expect(scale(pairing), 1);
        expect(opacity(tester, pairing), 1);
        host.emit('pair_pending', {'requestId': second});
        await tester.pump();
        await tester.pump(Motion.fade ~/ 2);
        expect(scale(find.text('Pairing requests (2)')), 1);
        await tester.pumpAndSettle();
        expect(tester.binding.transientCallbackCount, 0);
      },
    );
  }

  testWidgets(
    'status and empty views cross-fade without moving in reduced motion',
    (tester) async {
      final host = await _start(tester, motion: MotionPreference.reduced);
      host.emit('settings', {'remoteListening': false});
      await tester.pump(); // Deliver the host event before the first tick.
      await tester.pump();
      await tester.pump(Motion.fade ~/ 2);
      final remote = find.text('Not listening on Tailscale');
      final old = find.text('Tailscale status unavailable');
      expect(opacity(tester, remote), inExclusiveRange(0, 1));
      expect(opacity(tester, old), inExclusiveRange(0, 1));
      await tester.pump(Motion.fade);
      expect(old, findsNothing);
      host.emit('session_removed', {'sid': first});
      await tester.pumpAndSettle();
      final empty = find.text('No terminal open');
      expect(empty, findsOneWidget);
      host.app.status = LinkStatus.connecting;
      host.app.resizeSplit(.5);
      await tester.pump();
      await tester.pump(Motion.viewFade ~/ 2);
      final connecting = find.text('Connecting to the host');
      expect(opacity(tester, empty), inExclusiveRange(0, 1));
      expect(opacity(tester, connecting), inExclusiveRange(0, 1));
      final position = tester.getCenter(connecting);
      await tester.pump(Motion.viewFade);
      expect(tester.getCenter(connecting), position);
      expect(empty, findsNothing);
      host.app.status = LinkStatus.stopped;
      host.app.resizeSplit(.5);
      await tester.pump();
      await tester.pump(Motion.viewFade ~/ 2);
      expect(opacity(tester, connecting), inExclusiveRange(0, 1));
      await tester.pump(Motion.viewFade);
      expect(connecting, findsNothing);
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
    },
  );

  Future<void> chooseSplit(WidgetTester tester, {bool vertical = true}) async {
    await tester.tap(
      find.byTooltip(vertical ? 'Split into columns' : 'Split into rows'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SimpleDialogOption, 'Second'));
    await tester.pump();
  }

  void finalSizes(ClientHost host, List<String> ids) {
    final changes = host.sent('resize');
    expect(changes, hasLength(ids.length));
    for (final id in ids) {
      final message = changes.singleWhere((m) => m['sid'] == id);
      final terminal = host.app.terminalFor(id)!.terminal;
      expect(
        (message['cols'], message['rows']),
        (terminal.viewWidth, terminal.viewHeight),
      );
    }
    host.messages.clear();
  }

  for (final vertical in [true, false]) {
    for (final reduced in [true, false]) {
      testWidgets(
        'split holds both grids until open and close finish, vertical=$vertical reduced=$reduced',
        (tester) async {
          final host = await _start(
            tester,
            motion: reduced ? MotionPreference.reduced : MotionPreference.full,
          );
          await tester.tap(find.byType(TerminalView));
          await tester.pumpAndSettle();
          final state = tester.state(panes);
          final focus = FocusManager.instance.primaryFocus;
          final original = tester.getRect(panes);
          final duration = reduced ? Motion.fade : Motion.panel;
          double position() => vertical
              ? tester.getTopLeft(panes.last).dx
              : tester.getTopLeft(panes.last).dy;
          await chooseSplit(tester, vertical: vertical);
          await tester.pump(duration ~/ 2);
          expect(host.sent('resize'), isEmpty);
          expect(tester.getRect(panes.first), original);
          final moving = position();
          if (reduced) {
            expect(opacity(tester, panes.last), inExclusiveRange(0, 1));
          }
          await tester.pump(duration ~/ 2 + const Duration(milliseconds: 1));
          await tester.pump();
          final end = position();
          expect(moving, reduced ? equals(end) : greaterThan(end));
          finalSizes(host, [first, second]);
          await tester.pumpAndSettle();
          expect(tester.state(panes.first), same(state));
          expect(FocusManager.instance.primaryFocus, same(focus));
          final splitRect = tester.getRect(panes.first);
          await tester.tap(find.byTooltip('Remove split pane'));
          await tester.pump();
          await tester.pump(duration ~/ 2);
          expect(position(), closeTo(moving, .1));
          expect(tester.getRect(panes.first), splitRect);
          expect(host.sent('resize'), isEmpty);
          await tester.pump(duration ~/ 2 + const Duration(milliseconds: 1));
          await tester.pump();
          expect(panes, findsOneWidget);
          expect(tester.getRect(panes), original);
          finalSizes(host, [first]);
          await tester.pumpAndSettle();
          expect(host.sent('resize'), isEmpty);
          expect(tester.state(panes), same(state));
          expect(FocusManager.instance.primaryFocus, same(focus));
          expect(tester.binding.transientCallbackCount, 0);
        },
      );
    }
  }

  testWidgets('reversing a split during entry never rewraps the grid', (
    tester,
  ) async {
    final host = await _start(tester);
    await chooseSplit(tester);
    await tester.pump(Motion.panel ~/ 2);
    final middle = tester.getRect(panes.last);
    tester
        .widget<ToolButton>(
          find.byWidgetPredicate(
            (w) => w is ToolButton && w.label == 'Remove split pane',
          ),
        )
        .onPressed!();
    await tester.pump();
    expect(tester.getRect(panes.last), middle);
    await tester.pump(Motion.panel ~/ 4);
    expect(tester.getRect(panes.last).left, greaterThan(middle.left));
    await tester.pump(Motion.panel);
    expect(panes, findsOneWidget);
    expect(host.sent('resize'), isEmpty);
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('keyboard chooser and split changes take one frame', (
    tester,
  ) async {
    final host = await _start(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    void activate(String label) => tester
        .widget<ToolButton>(
          find.byWidgetPredicate((w) => w is ToolButton && w.label == label),
        )
        .onPressed!();
    activate('Split into columns');
    await tester.pump();
    final option = find.widgetWithText(SimpleDialogOption, 'Second');
    expect(ModalRoute.of(tester.element(option))!.animation!.value, 1);
    tester.widget<SimpleDialogOption>(option).onPressed!();
    await tester.pump();
    finalSizes(host, [first, second]);
    activate('Remove split pane');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(panes, findsOneWidget);
    finalSizes(host, [first]);
  });
  for (final reduced in [false, true]) {
    testWidgets(
      'new tab fades, rows and neighbors follow clicks, reduced=$reduced',
      (tester) async {
        final host = await _start(
          tester,
          motion: reduced ? MotionPreference.reduced : MotionPreference.full,
        );
        final line = _line('row');
        final start = tester.getCenter(line).dy;
        await tester.tap(row('Second'));
        await tester.pump();
        final x = left(tester, tab('Second'));
        await tester.pump(Motion.fade ~/ 2);
        expect(opacity(tester, tab('Second')), inExclusiveRange(0, 1));
        await tester.pump(Motion.tab ~/ 4);
        final middle = tester.getCenter(line).dy;
        await tester.pump(Motion.tab);
        final end = tester.getCenter(line).dy;
        expect(middle, reduced ? equals(end) : inExclusiveRange(start, end));
        final previous = left(tester, tab('Second'));
        expect(x - previous, reduced ? 0 : 8);
        host.emit('session_removed', {'sid': first});
        await tester.pump();
        await tester.pump(Motion.tab ~/ 2);
        final moving = left(tester, tab('Second'));
        await tester.pump(Motion.tab);
        final finalX = left(tester, tab('Second'));
        expect(
          moving,
          reduced ? equals(finalX) : inExclusiveRange(finalX, previous),
        );
        await tester.pumpAndSettle();
        expect(tester.binding.transientCallbackCount, 0);
      },
    );
  }
  testWidgets(
    'tab glide retargets, shortcuts jump, lazy scrolling and reorder keep alignment',
    (tester) async {
      final host = await _start(tester);
      final app = host.app;
      app.select(second);
      app.select(first);
      await tester.pumpAndSettle();
      final line = _line('tab');
      final x = left(tester, line);
      await tester.tap(tab('Second'));
      await tester.pump();
      await tester.pump(Motion.tab ~/ 2);
      final mid = left(tester, line);
      expect(mid, inExclusiveRange(x, left(tester, tab('Second')) - 26));
      await tester.tap(tab('First'));
      await tester.pump();
      expect(left(tester, line), closeTo(mid, .1));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(app.selected, second);
      final inset = left(tester, tab('Second')) - left(tester, line);
      expect(inset, closeTo(26, .1));
      for (var i = 0; i < 18; i++) {
        final id = newId();
        host.emit('session_update', {
          'item': item(id, {'title': 'Long tab $i'}),
        });
        await tester.pump();
        app.select(id);
      }
      await tester.pumpAndSettle();
      app.select(app.tabs[11]);
      await tester.pumpAndSettle();
      void aligned() => expect(
        left(tester, tab(app.current!.title)) - left(tester, line),
        closeTo(inset, .1),
      );
      aligned();
      await tester.drag(find.byType(ReorderableListView), const Offset(-55, 0));
      await tester.pumpAndSettle();
      aligned();
      app.reorder(11, 9);
      await tester.pumpAndSettle();
      aligned();
      expect(tester.binding.transientCallbackCount, 0);
    },
  );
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
