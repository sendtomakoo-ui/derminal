import 'package:derminal/protocol.dart';
import 'package:derminal/session_tools.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';

void main() {
  late ClientHost host;
  setUp(() {
    preferences();
    host = ClientHost();
  });

  Future<void> start(
    WidgetTester tester, [
    List<Json> sessions = const [],
  ]) async {
    addTearDown(host.app.dispose);
    host.app.retryNow();
    host.emit('sessions', {'items': sessions});
    await tester.pump();
    expect(host.app.online, isTrue);
  }

  for (final status in ['running', 'completed']) {
    testWidgets('PowerShell $status resumes in a shell only with support', (
      tester,
    ) async {
      final session = item(first, {
        'kind': 'powershell',
        'activity': 'powershell',
        'status': status,
      });
      final app = host.app;
      await start(tester, [session]);
      expect(app.current!.claudeSessionId, first);
      await mount(
        tester,
        app,
        Scaffold(
          body: SessionActions(app: app, session: app.current!),
        ),
      );
      Future<void> menu() async {
        await tester.tap(find.byTooltip('Session actions'));
        await tester.pumpAndSettle();
      }

      await menu();
      expect(find.text('Resume conversation'), findsNothing);
      await tester.tapAt(const Offset(900, 600));
      await tester.pumpAndSettle();
      host.emit('auth_ok', {
        ...(await host.connect()).auth,
        'capabilities': ['powershell_resume'],
      });
      await tester.pump();
      await menu();
      await tester.tap(find.text('Resume conversation'));
      await tester.pumpAndSettle();
      expect(
        host.sent('resume').single,
        containsPair('mode', 'powershellClaude'),
      );
      expect(host.sent('resume').single['claudeSessionId'], first);
      expect(host.sent('resume').single['cwd'], folder);
    });
  }

  testWidgets(
    'active Claude blocks discovery resume; shell approval alerts and metadata survive',
    (tester) async {
      host.capabilities.add('powershell_resume');
      final shell = item(second, {'kind': 'powershell', 'activity': 'claude'});
      await start(tester, [item(first), shell]);
      host.emit('session_update', {
        'item': {
          ...shell,
          'status': 'approval',
          'model': 'Model A',
          'usage': {'output': 314},
          'controller': 'remote',
          'controllerName': 'Office phone',
        },
      });
      await tester.pump();
      final app = host.app;
      expect(app.alert, contains('approval'));
      expect(canResume(app, second, folder), isFalse);
      await mount(
        tester,
        app,
        Scaffold(
          body: SessionDetails(app: app, session: app.sessions[second]!),
        ),
      );
      for (final value in ['Office phone', 'Model A', '314', second]) {
        expect(find.text(value), findsOneWidget);
      }
    },
  );

  testWidgets('audit loads older pages once, refresh replaces, legacy stops', (
    tester,
  ) async {
    host.capabilities.add('audit_paging');
    await start(tester);
    final app = host.app;
    await mount(tester, app, const Scaffold(body: Text('home')));
    showSettings(tester.element(find.text('home')), app);
    final page = {
      'items': [
        {'event': 'connect', 'id': 5},
      ],
      'more': true,
    };
    host.emit('audit', page);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Audit log'));
    await tester.pumpAndSettle();
    final older = find.text('Load older events');
    expect(older, findsOneWidget);
    await tester.tap(older);
    expect(host.sent('audit').last['before'], 5);
    final next = {
      'items': [
        {'event': 'disconnect', 'id': 4},
      ],
      'before': 5,
    };
    host.emit('audit', next);
    host.emit('audit', next);
    await tester.pumpAndSettle();
    expect(app.audit.map((r) => r['id']), [5, 4]);
    expect(older, findsNothing);
    await tester.tap(find.byTooltip('Refresh audit log'));
    expect(host.sent('audit').last.containsKey('before'), isFalse);
    host.emit('auth_ok', {...(await host.connect()).auth, 'capabilities': []});
    host.emit('audit', page);
    await tester.pumpAndSettle();
    expect(app.audit, hasLength(1));
    expect(older, findsNothing);
  });

  testWidgets('pairing prompt identifies the source IP if supplied', (
    tester,
  ) async {
    await start(tester);
    await mount(tester, host.app, const Scaffold(body: Text('home')));
    host.emit('pair_pending', {
      'requestId': first,
      'deviceName': 'Phone',
      'ip': '100.64.1.9',
    });
    showPairing(tester.element(find.text('home')), host.app);
    await tester.pumpAndSettle();
    expect(find.textContaining('100.64.1.9'), findsOneWidget);
  });

  testWidgets('host errors and input refusals show readable sentences', (
    tester,
  ) async {
    await start(tester, [
      item(first, {
        'controllerConnectionId': (await host.connect()).auth['connectionId'],
      }),
    ]);
    final app = host.app;
    expect(app.input(first, 'abc'), isTrue);
    host.emit('nack', {
      'id': host.sent('input').single['id'],
      'reason': 'input_busy',
    });
    await tester.pump();
    expect(app.rejected[first], contains('busy'));
    expect(app.rejected[first], isNot(contains('_')));
    for (final code in [
      'invalid_request',
      'input_too_large',
      'not_running',
      'not_controller',
      'input_busy',
      'local_only',
      'read_only',
      'unavailable',
      'host_error',
      'unknown_session',
      'invalid_cwd',
      'cwd_not_approved',
      'claude_not_found',
      'hook_not_found',
      'claude_launch_failed',
      'cmd_requires_local_cwd',
      'session_live',
      'unknown_resume_cwd',
      'resume_cwd_mismatch',
      'resize_failed',
      'invalid_value',
      'active',
      'tailnet_unavailable',
      'invalid_pair_decision',
      'unknown_device',
      'invalid_approved_dirs',
      'invalid_approved_dir',
      'invalid_scrollback',
      'invalid_startup',
      'theme_too_large',
      'future_code',
    ]) {
      host.emit('error', {'reason': code});
      await tester.pump();
      expect(app.alert, isNot(contains('_')), reason: code);
      expect(app.alert, endsWith('.'), reason: code);
    }
  });
}
