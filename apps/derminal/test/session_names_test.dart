import 'package:derminal/protocol.dart';
import 'package:derminal/session_names.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';

void main() {
  setUp(() => preferences());

  Future<ClientHost> open(
    WidgetTester tester,
    Json session, {
    List<String> capabilities = const ['session_names'],
    Size size = const Size(1100, 750),
  }) async {
    final host = ClientHost()..capabilities.addAll(capabilities);
    addTearDown(host.app.dispose);
    host.app.retryNow();
    host.emit('sessions', {
      'items': [session],
    });
    await mount(
      tester,
      host.app,
      const Scaffold(body: Text('home')),
      size: size,
    );
    renameSession(
      tester.element(find.text('home')),
      host.app,
      host.app.current!,
    );
    await tester.pumpAndSettle();
    return host;
  }

  for (final (choice, scope) in [
    (null, 'derminal'),
    ('Temporary', 'temporary'),
    ('Everywhere', 'claude'),
  ]) {
    testWidgets('${choice ?? 'the default'} sends the $scope scope', (
      tester,
    ) async {
      final host = await open(tester, item(first));
      await tester.enterText(find.byType(TextField), '  New name ');
      if (choice != null) await tester.tap(find.text(choice));
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(host.sent('rename').single, {
        't': 'rename',
        'sid': first,
        'value': 'New name',
        'scope': scope,
      });
    });
  }

  testWidgets('a name too long for the host says why Save is off', (
    tester,
  ) async {
    await open(tester, item(first));
    await tester.enterText(find.byType(TextField), '🚀' * 129);
    await tester.pump();
    expect(find.text('Use a shorter name'), findsOneWidget);
  });

  testWidgets('a temporary name shows the saved one and can be cleared', (
    tester,
  ) async {
    final host = await open(
      tester,
      item(first, {'title': 'For now', 'savedTitle': 'Kept'}),
    );
    expect(find.widgetWithText(TextField, 'For now'), findsOneWidget);
    expect(find.text('Saved name: Kept'), findsOneWidget);
    expect(groupSessions(host.app.sessions.values, 'kept'), isNotEmpty);
    await tester.tap(find.text('Use saved name'));
    await tester.pumpAndSettle();
    final sent = host.sent('rename').single;
    expect((sent['value'], sent['scope']), ('', 'temporary'));
  });

  testWidgets('only choices that can work are offered', (tester) async {
    await open(
      tester,
      item(first, {'status': 'completed', 'claudeSessionId': null}),
    );
    expect(find.text('Only in DERMINAL'), findsOneWidget);
    expect(find.text('Temporary'), findsNothing);
    expect(find.text('Everywhere'), findsNothing);
    await tester.enterText(find.byType(TextField), '   ');
    await tester.pump();
    final save = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(save.onPressed, isNull);
  });

  testWidgets('an older host gets the request it knows', (tester) async {
    final host = await open(tester, item(first), capabilities: const []);
    expect(find.text('Everywhere'), findsNothing);
    await tester.enterText(find.byType(TextField), 'Old host');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(host.sent('rename').single, {
      't': 'rename',
      'sid': first,
      'value': 'Old host',
    });
  });

  testWidgets('every choice fits a small phone with the keyboard open', (
    tester,
  ) async {
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await open(
      tester,
      item(first, {'savedTitle': 'Kept ' * 40}),
      size: const Size(320, 640),
    );
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Everywhere'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Everywhere'));
    expect(tester.takeException(), isNull);
  });

  test('a refused Claude rename says what to do', () {
    expect(
      hostReason('claude_name_unavailable'),
      isNot(hostReason('no such reason')),
    );
  });
}
