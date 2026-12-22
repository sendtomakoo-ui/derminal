import 'package:derminal/host_link.dart';
import 'package:derminal/protocol.dart';
import 'package:derminal/terminal_pane.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';
import 'motion_terminal_test.dart' show startPane;

Future<String> _open(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Compose text'));
  await tester.pumpAndSettle();
  return tester.widget<TextField>(find.byType(TextField)).controller!.text;
}

Future<void> _send(WidgetTester tester, String text) async {
  await _open(tester);
  await tester.enterText(find.byType(TextField), text);
  await tester.tap(find.text('Send with Enter'));
  await tester.pumpAndSettle();
  expect(find.byType(TextField), findsNothing);
}

Future<void> _close(WidgetTester tester) async {
  await tester.tapAt(const Offset(10, 10));
  await tester.pumpAndSettle();
}

class _Link extends ClientHost {
  bool dropped = false;

  @override
  void send(String type, [Json fields = const {}]) {
    if (dropped) throw const HostFailure('Connection closed.');
    super.send(type, fields);
  }
}

class _Reconnect extends ClientHost {
  _Link link = _Link();

  @override
  Future<({HostLink link, Json auth})> connect() => link.connect();
}

void main() {
  testWidgets('a rejected long Compose draft returns only in its own session', (
    tester,
  ) async {
    final host = await startPane(tester, mobile: true);
    final app = host.app;
    final draft = '${'字' * 20000}\r\nlast';
    await _send(tester, draft);
    final id = host.sent('input').single['id'];
    host.emit('sessions', {
      'items': [
        for (final sid in [first, second])
          item(sid, {'controllerConnectionId': app.connectionId}),
      ],
    });
    await tester.pump();
    app.select(second);
    host.emit('nack', {'id': id, 'reason': 'input_busy'});
    await tester.pumpAndSettle();
    expect(await _open(tester), isEmpty);
    await _close(tester);
    app.select(first);
    await tester.pumpAndSettle();
    expect(await _open(tester) == draft, isTrue);
    expect(host.sent('input'), hasLength(1));
  });

  testWidgets('an ack clears Compose and an unrelated nack cannot revive it', (
    tester,
  ) async {
    final host = await startPane(tester, mobile: true);
    await _send(tester, 'sent');
    host.emit('ack', {'id': host.sent('input').single['id']});
    host.app.input(first, 'x');
    host.emit('nack', {
      'id': host.sent('input').last['id'],
      'reason': 'input_busy',
    });
    await tester.pumpAndSettle();
    expect(await _open(tester), isEmpty);
  });

  testWidgets('late rejection never overwrites a newer draft', (tester) async {
    final host = await startPane(tester, mobile: true);
    await _send(tester, 'old');
    expect(await _open(tester), isEmpty);
    await tester.enterText(find.byType(TextField), 'new');
    host.emit('nack', {
      'id': host.sent('input').single['id'],
      'reason': 'input_busy',
    });
    await tester.pump();
    await _close(tester);
    expect(await _open(tester), 'new');
  });

  testWidgets(
    'disconnect keeps an unanswered draft with notice and no resend',
    (tester) async {
      preferences();
      final host = _Reconnect();
      final app = host.app;
      addTearDown(app.dispose);
      Future<void> connect() async {
        app.retryNow();
        await tester.pump();
        host.link.emit('sessions', {
          'items': [
            item(first, {'controllerConnectionId': app.connectionId}),
          ],
        });
        await tester.pumpAndSettle();
      }

      await connect();
      app.select(first);
      app.mobileTerminal = true;
      await mount(
        tester,
        app,
        ListenableBuilder(
          listenable: app,
          builder: (_, _) => TerminalPane(
            app: app,
            handle: app.currentTerminal!,
            session: app.current!,
            mobile: true,
            search: false,
            closeSearch: () {},
          ),
        ),
      );
      await _send(tester, 'unconfirmed');
      host.link.dropped = true;
      app.request('list');
      await tester.pump();
      expect(app.unconfirmed[first], 1);
      host.link = _Link();
      await connect();
      expect(find.textContaining('no confirmation'), findsOneWidget);
      expect(await _open(tester), 'unconfirmed');
      expect(host.link.sent('input'), isEmpty);
    },
  );
}
