import 'package:derminal/desktop.dart';
import 'package:derminal/protocol.dart';
import 'package:derminal/terminal_pane.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';

void main() {
  late ClientHost host;
  late String resumed;
  setUp(() {
    preferences();
    host = ClientHost();
    resumed = newId();
  });

  Future<void> start(WidgetTester tester, List<Json> items) async {
    addTearDown(host.app.dispose);
    host.app.retryNow();
    host.emit('sessions', {'items': items});
    await tester.pump();
  }

  Json conversation(String sid, String status) => item(sid, {
    'title': sid == resumed ? 'Resumed' : 'Old $sid',
    'claudeSessionId': first,
    'status': status,
  });

  for (final removeFirst in [true, false]) {
    testWidgets(
      'resume replaces both exited panes and tabs (remove first: $removeFirst)',
      (tester) async {
        final app = host.app;
        await start(tester, [
          conversation(first, 'completed'),
          conversation(second, 'error'),
        ]);
        app.select(second);
        app.select(first);
        app.setSplit(second, vertical: true);
        await mount(
          tester,
          app,
          ListenableBuilder(
            listenable: app,
            builder: (_, _) => DesktopWorkspace(app: app),
          ),
        );
        expect(find.byType(TerminalPane), findsNWidgets(2));
        await tester.tap(find.text('Resume conversation').first);
        await tester.pump();
        final request = host.sent('resume').single;
        expect(request['claudeSessionId'], first);

        Future<void> removeExited() async {
          for (final sid in [first, second]) {
            host.emit('session_removed', {'sid': sid});
            await tester.pump();
            expect(app.terminalFor(sid), isNull);
            expect(app.tabs, isNot(contains(sid)));
          }
        }

        if (removeFirst) await removeExited();
        host.emit('session_update', {'item': conversation(resumed, 'running')});
        host.emit('created', {'id': request['id'], 'sid': resumed});
        await tester.pump();
        if (!removeFirst) await removeExited();
        await tester.pumpAndSettle();
        expect(app.selected, resumed);
        expect(app.split, isNull);
        expect(app.tabs, [resumed]);
        expect(
          tester.widget<TerminalPane>(find.byType(TerminalPane)).session.sid,
          resumed,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'remote resume leaves an open phone draft readable and never sends it to the new session',
    (tester) async {
      final app = host.app;
      await start(tester, [
        {
          ...conversation(first, 'running'),
          'controllerConnectionId': (await host.connect()).auth['connectionId'],
        },
      ]);
      app.mobileTerminal = true;
      await mount(
        tester,
        app,
        Scaffold(
          body: ListenableBuilder(
            listenable: app,
            builder: (_, _) {
              final session = app.current;
              if (session == null) return const SizedBox.shrink();
              return TerminalPane(
                key: ValueKey(session.sid),
                app: app,
                session: session,
                handle: app.currentTerminal!,
                mobile: true,
                search: false,
                closeSearch: () {},
              );
            },
          ),
        ),
        size: const Size(420, 820),
      );
      await tester.tap(find.byTooltip('Compose text'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'unfinished message');
      host.emit('session_update', {'item': conversation(first, 'completed')});
      await tester.pump();
      host.emit('session_update', {'item': conversation(resumed, 'running')});
      host.emit('session_removed', {'sid': first});
      await tester.pumpAndSettle();
      expect(find.byType(TerminalPane), findsNothing);
      expect(find.text('unfinished message'), findsOneWidget);
      await tester.tap(find.text('Send with Enter'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Session control changed'), findsOneWidget);
      expect(find.text('unfinished message'), findsOneWidget);
      expect(host.sent('input'), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
