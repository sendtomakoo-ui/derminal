import 'package:derminal/desktop.dart';
import 'package:derminal/protocol.dart';
import 'package:derminal/terminal_pane.dart';
import 'package:derminal/theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import 'client_fixture.dart';

/// Types the way the engine does: only a connected text client receives it.
Iterable<Object?> typed(WidgetTester tester, ClientHost host, String text) {
  final before = host.sent('input').length;
  if (tester.testTextInput.hasAnyClients) tester.testTextInput.enterText(text);
  return host.sent('input').skip(before).map((m) => '${m['sid']} ${m['data']}');
}

Json mine(String sid, [String title = 'Mine']) => item(sid, {
  'title': title,
  'controller': 'local',
  'controllerConnectionId': 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee',
});

void main() {
  setUp(() => preferences());

  Future<ClientHost> start(WidgetTester tester, {int count = 2}) async {
    final host = ClientHost();
    final app = host.app;
    addTearDown(app.dispose);
    app.retryNow();
    host.emit('sessions', {
      'items': [
        item(first),
        item(second),
        for (var i = 2; i < count; i++)
          item(newId(), {'title': 'Variable length ${'x' * (i % 4)} $i'}),
      ],
    });
    await tester.pump();
    for (final sid in app.sessions.keys) {
      app.select(sid);
    }
    app.select(first);
    await mount(
      tester,
      app,
      ListenableBuilder(
        listenable: app,
        builder: (context, _) => DesktopWorkspace(app: app),
      ),
    );
    return host;
  }

  testWidgets('pane state survives sidebar, split, swap and full screen', (
    tester,
  ) async {
    final app = (await start(tester)).app;
    final pane = find.byWidgetPredicate(
      (w) => w is TerminalPane && w.session.sid == first,
    );
    final state = tester.state(pane);
    await tester.tap(find.byTooltip('Hide sessions sidebar'));
    await tester.pump();
    expect(tester.state(pane), same(state));
    app.setSplit(second, vertical: true);
    await tester.pump();
    expect(tester.state(pane), same(state));
    app.setSplit(second, vertical: false);
    await tester.pump();
    expect(tester.state(pane), same(state));
    app.select(second);
    await tester.pump();
    expect(tester.state(pane), same(state));
    app.select(first);
    await tester.pump();
    await tester.tap(find.byTooltip('Full screen (F11)'));
    await tester.pump();
    expect(tester.state(pane), same(state));
  });

  testWidgets('scroll gap belongs to each session and is forgotten with it', (
    tester,
  ) async {
    final host = ClientHost();
    final app = host.app;
    addTearDown(app.dispose);
    app.retryNow();
    host.emit('sessions', {
      'items': [item(first), item(second)],
    });
    await tester.pump();
    app.saveScroll(first, 87);
    app.select(second);
    app.saveScroll(second, 25);
    app.select(first);
    expect(app.currentTerminal!.restoreGap, 87);
    app.setSplit(second, vertical: true);
    expect(app.terminalFor(second)!.restoreGap, 25);
    host.emit('session_removed', {'sid': first});
    host.emit('session_update', {'item': item(first)});
    await tester.pump();
    app.select(first);
    expect(app.currentTerminal!.restoreGap, isNull);
  });

  testWidgets('a hidden split keeps its scroll when selected in full screen', (
    tester,
  ) async {
    final app = (await start(tester)).app;
    app.setSplit(second, vertical: true);
    app.terminalFor(second)!.terminal.write('output\r\n' * 150);
    await tester.pumpAndSettle();
    ScrollPosition position() => tester
        .widget<TerminalView>(
          find.descendant(
            of: find.byWidgetPredicate(
              (w) => w is TerminalPane && w.session.sid == second,
            ),
            matching: find.byType(TerminalView),
          ),
        )
        .scrollController!
        .position;
    final original = position();
    original.jumpTo(original.maxScrollExtent - 165);
    await tester.pump();
    await tester.tap(find.byTooltip('Full screen (F11)'));
    await tester.pumpAndSettle();
    app.select(second);
    await tester.pumpAndSettle();
    expect(position().extentAfter, closeTo(165, 1));
  });

  testWidgets('selection reveals a distant tab and returns to the first', (
    tester,
  ) async {
    final app = (await start(tester, count: 30)).app;
    for (final sid in [app.tabs.last, app.tabs[11], first]) {
      app.select(sid);
      await tester.pumpAndSettle();
      final tab = find.descendant(
        of: find.byType(ReorderableListView),
        matching: find.text(app.current!.title),
      );
      expect(tab.hitTestable(), findsOneWidget);
    }
  });

  testWidgets(
    'palette highlights first, moves, resets on search, runs and cancels',
    (tester) async {
      final app = (await start(tester)).app;
      Future<void> open() async {
        await tester.tap(find.byTooltip('Command palette (Ctrl+K)'));
        await tester.pumpAndSettle();
      }

      Future<void> key(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      bool selected(String title) => tester
          .widget<ListTile>(find.widgetWithText(ListTile, title))
          .selected;
      await open();
      expect(selected('New session'), isTrue);
      await key(LogicalKeyboardKey.arrowDown);
      expect(selected('Find in terminal'), isTrue);
      await key(LogicalKeyboardKey.arrowUp);
      expect(selected('New session'), isTrue);
      await key(LogicalKeyboardKey.arrowUp);
      expect(selected('Settings'), isTrue);
      await tester.enterText(
        find.widgetWithText(TextField, 'Type a command'),
        ' ',
      );
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(ListTile, 'New session').hitTestable(),
        findsOneWidget,
      );
      await key(LogicalKeyboardKey.escape);
      expect(find.byType(Dialog), findsNothing);
      await open();
      await key(LogicalKeyboardKey.arrowDown);
      await tester.enterText(
        find.widgetWithText(TextField, 'Type a command'),
        'terminal font',
      );
      await tester.pumpAndSettle();
      expect(selected('Increase terminal font'), isTrue);
      await key(LogicalKeyboardKey.arrowDown);
      final size = app.fontSize;
      await key(LogicalKeyboardKey.enter);
      expect(app.fontSize, size - 1);
    },
  );

  testWidgets('palette renames the current session', (tester) async {
    final host = await start(tester);
    await tester.tap(find.byTooltip('Command palette (Ctrl+K)'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Type a command'),
      'rename',
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, host.app.current!.title),
      'Renamed',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final sent = host.sent('rename').single;
    expect((sent['sid'], sent['value']), (first, 'Renamed'));
  });

  testWidgets('narrow details button is not selected when panel hidden', (
    tester,
  ) async {
    await start(tester);
    await tester.tap(find.byTooltip('Session details'));
    await tester.pumpAndSettle();
    final button = find.byWidgetPredicate(
      (w) => w is ToolButton && w.label == 'Session details',
    );
    expect(tester.widget<ToolButton>(button).selected, isTrue);
    tester.view.physicalSize = const Size(950, 750);
    await tester.pumpAndSettle();
    expect(tester.widget<ToolButton>(button).selected, isFalse);
  });

  testWidgets('removing current selects the next tab or the previous at end', (
    tester,
  ) async {
    final host = await start(tester, count: 5);
    final app = host.app;
    final tabs = app.tabs.toList();
    app.select(tabs[3]);
    host.emit('session_removed', {'sid': tabs[3]});
    await tester.pump();
    expect(app.selected, tabs[4]);
    host.emit('session_removed', {'sid': tabs[4]});
    await tester.pump();
    expect(app.selected, tabs[2]);
  });

  testWidgets('missing launch target does not erase the saved selection', (
    tester,
  ) async {
    preferences({'selected': second});
    final host = ClientHost();
    addTearDown(host.app.dispose);
    await host.app.initialize();
    // Both a notification and a created reply can target a not-yet-listed SID.
    host.emit('created', {'sid': newId()});
    host.emit('sessions', {
      'items': [item(first), item(second)],
    });
    await tester.pump();
    expect(host.app.selected, second);
  });

  group('typing without clicking the terminal first', () {
    Future<ClientHost> open(WidgetTester tester) async {
      final host = await start(tester);
      host.emit('sessions', {
        'items': [mine(first, 'First'), mine(second, 'Second')],
      });
      await tester.pumpAndSettle();
      return host;
    }

    testWidgets('reaches the session shown at launch', (tester) async {
      final host = await open(tester);
      expect(typed(tester, host, 'a'), ['$first a']);
    });

    testWidgets('follows the selected session', (tester) async {
      final host = await open(tester);
      host.app.select(second);
      await tester.pumpAndSettle();
      expect(typed(tester, host, 'b'), ['$second b']);
    });

    testWidgets('reaches a resumed session once it can be controlled', (
      tester,
    ) async {
      final host = await open(tester);
      final resumed = newId();
      host.emit('session_update', {
        'item': item(resumed, {'title': 'Resumed'}),
      });
      host.emit('session_removed', {'sid': first});
      host.emit('created', {'sid': resumed});
      await tester.pumpAndSettle();
      host.emit('session_update', {'item': mine(resumed, 'Resumed')});
      await tester.pumpAndSettle();
      expect(typed(tester, host, 'c'), ['$resumed c']);
    });

    testWidgets('returns after leaving the session filter', (tester) async {
      final host = await open(tester);
      await tester.showKeyboard(find.byType(EditableText).first);
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pumpAndSettle();
      expect(typed(tester, host, 'd'), ['$first d']);
    });

    testWidgets('a session closed by the host leaves the filter alone', (
      tester,
    ) async {
      final host = await open(tester);
      final filter = find.byType(EditableText).first;
      await tester.showKeyboard(filter);
      host.emit('session_removed', {'sid': first});
      await tester.pumpAndSettle();
      expect(host.app.selected, second);
      expect(
        tester.widget<EditableText>(filter).focusNode.hasPrimaryFocus,
        isTrue,
      );
    });

    testWidgets('a session opened behind a dialog waits for it to close', (
      tester,
    ) async {
      final host = await open(tester);
      final field = FocusNode();
      addTearDown(field.dispose);
      final context = tester.element(find.byType(DesktopWorkspace));
      showDialog<void>(
        context: context,
        builder: (_) => Dialog(child: TextField(focusNode: field)),
      );
      await tester.pumpAndSettle();
      field.requestFocus();
      await tester.pump();
      host.app.select(second);
      await tester.pumpAndSettle();
      expect(field.hasPrimaryFocus, isTrue);
      Navigator.pop(context);
      await tester.pumpAndSettle();
      expect(typed(tester, host, 'e'), ['$second e']);
    });
  });
}
