import 'package:derminal/app_state.dart';
import 'package:derminal/main.dart';
import 'package:derminal/mobile.dart';
import 'package:derminal/protocol.dart';
import 'package:derminal/session_tools.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';

void main() {
  setUp(() => preferences());

  test('all live statuses require confirmation before close', () {
    for (final status in SessionStatus.values) {
      expect(status.needsCloseConfirmation, status.isLive, reason: status.name);
    }
  });

  testWidgets('phone filters disconnected sessions separately', (tester) async {
    final app = AppState(desktop: false)
      ..status = LinkStatus.online
      ..gotSessions = true;
    addTearDown(app.dispose);
    app.sessions[first] = Session.fromJson(item(first));
    app.sessions[second] = Session.fromJson(
      item(second, {'status': 'disconnected'}),
    );
    await mount(
      tester,
      app,
      MobileWorkspace(app: app),
      size: const Size(360, 640),
    );
    final chip = find.widgetWithText(FilterChip, 'Disconnected');
    expect(chip, findsOneWidget);
    await tester.ensureVisible(chip);
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(find.text('First'), findsNothing);
    expect(find.text('Second'), findsOneWidget);
  });

  for (final group in [false, true]) {
    testWidgets(
      '${group ? 'group' : 'title'} accepts host limit and closes cleanly',
      (tester) async {
        final host = ClientHost();
        final app = host.app;
        addTearDown(app.dispose);
        app.retryNow();
        host.emit('sessions', {
          'items': [item(first)],
        });
        await mount(tester, app, const Scaffold(body: Text('home')));
        editSession(
          tester.element(find.text('home')),
          app,
          app.current!,
          group: group,
        );
        await tester.pumpAndSettle();
        final name = 'x' * (group ? 128 : 256);
        await tester.enterText(find.byType(TextField), name);
        await tester.pump();
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(host.sent(group ? 'set_group' : 'rename').single['value'], name);
      },
    );
  }

  testWidgets('runtime refreshes only the live value once a second', (
    tester,
  ) async {
    final app = AppState(desktop: true);
    addTearDown(app.dispose);
    final session = Session.fromJson(
      item(first, {
        'startedAt': DateTime.now()
            .subtract(const Duration(seconds: 8))
            .toIso8601String(),
      }),
    );
    await mount(
      tester,
      app,
      Scaffold(
        body: SessionDetails(app: app, session: session),
      ),
    );
    final field = find.byWidgetPredicate(
      (w) => w is SelectableText && RegExp(r'^\d+s$').hasMatch(w.data!),
    );
    final label = tester.widget(find.text('Runtime'));
    final value = tester.widget(field);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(tester.widget(field), isNot(same(value)));
    expect(tester.widget(find.text('Runtime')), same(label));
  });

  testWidgets('messages queue in order with no duplicate while pending', (
    tester,
  ) async {
    final host = ClientHost();
    final app = host.app;
    addTearDown(app.dispose);
    app.retryNow();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appProvider.overrideWithValue(app)],
        child: const DerminalApp(),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> error(String code) async {
      host.emit('error', {'reason': code});
      await tester.pump();
      await tester.pumpAndSettle();
    }

    await error('local_only');
    await error('read_only');
    await error('local_only');
    expect(find.text(hostReason('local_only')), findsOneWidget);
    final messenger = tester.state<ScaffoldMessengerState>(
      find.byType(ScaffoldMessenger),
    );
    messenger.removeCurrentSnackBar();
    await tester.pumpAndSettle();
    expect(find.text(hostReason('read_only')), findsOneWidget);
    messenger.removeCurrentSnackBar();
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });
}
