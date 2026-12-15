import 'package:derminal/app_state.dart';
import 'package:derminal/mobile.dart';
import 'package:derminal/protocol.dart';
import 'package:derminal/terminal_pane.dart';
import 'package:derminal/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('terminal controls fit a narrow desktop split', (tester) async {
    final app = AppState(desktop: true)..status = LinkStatus.retrying;
    final session = Session.fromJson({
      'sid': 'session',
      'title': 'Narrow split',
      'status': 'working',
    });
    final handle = TerminalSession((_) {}, (_, _) {}, 1000, true);
    addTearDown(app.dispose);
    addTearDown(handle.controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: derminalTheme(dark: true, desktop: true),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 130,
              height: 230,
              child: TerminalPane(
                app: app,
                session: session,
                handle: handle,
                search: false,
                closeSearch: () {},
              ),
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('unpaired phone offers scanning without a mock session list', (
    tester,
  ) async {
    final app = AppState(desktop: false)..status = LinkStatus.unpaired;
    addTearDown(app.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: derminalTheme(dark: true),
        home: MobileWorkspace(app: app),
      ),
    );
    expect(find.text('Scan pairing QR'), findsOneWidget);
    expect(find.text('New session'), findsNothing);
  });

  testWidgets(
    'retrying phone keeps the last sessions without allowing creation',
    (tester) async {
      final app = AppState(desktop: false)
        ..status = LinkStatus.retrying
        ..gotSessions = true;
      addTearDown(app.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: derminalTheme(dark: true),
          home: MobileWorkspace(app: app),
        ),
      );
      expect(find.text('Reconnect now'), findsOneWidget);
      expect(find.text('Scan pairing QR'), findsNothing);
      expect(find.text('New session'), findsNothing);
    },
  );
}
