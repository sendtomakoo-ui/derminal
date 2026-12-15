import 'package:derminal/app_state.dart';
import 'package:derminal/mobile.dart';
import 'package:derminal/protocol.dart';
import 'package:derminal/terminal_pane.dart';
import 'package:derminal/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

void main() {
  testWidgets('zero-output error explains the blank pane and offers Close', (
    tester,
  ) async {
    final app = AppState(desktop: true)..status = LinkStatus.online;
    final session = Session.fromJson({
      'sid': '00112233-4455-6677-8899-aabbccddeeff',
      'title': 'Project',
      'status': 'error',
      'offset': 0,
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
    expect(find.textContaining('No terminal output'), findsOneWidget);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Close session'))
          .onPressed,
      isNotNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('completed pane explains the exit without hiding output', (
    tester,
  ) async {
    final app = AppState(desktop: true)..status = LinkStatus.online;
    final session = Session.fromJson({
      'sid': '00112233-4455-6677-8899-aabbccddeeff',
      'claudeSessionId': '6ba7b811-9dad-11d1-80b4-00c04fd430c8',
      'cwd': r'C:\Project',
      'title': 'Project',
      'status': 'completed',
      'reason': 'Finished after the user quit Claude.',
      'exitCode': 0,
      'offset': 14,
    });
    final handle = TerminalSession((_) {}, (_, _) {}, 1000, true);
    handle.terminal.write('Process output');
    addTearDown(app.dispose);
    addTearDown(handle.controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: derminalTheme(dark: true, desktop: true),
        home: Scaffold(
          body: TerminalPane(
            app: app,
            session: session,
            handle: handle,
            search: false,
            closeSearch: () {},
          ),
        ),
      ),
    );
    expect(
      find.textContaining('Finished after the user quit Claude.'),
      findsOneWidget,
    );
    expect(find.textContaining('Exit code: 0'), findsOneWidget);
    expect(find.textContaining('No terminal output'), findsNothing);
    expect(
      tester
          .widget<TextButton>(
            find.widgetWithText(TextButton, 'Resume conversation'),
          )
          .onPressed,
      isNotNull,
    );
    final view = tester.widget<TerminalView>(find.byType(TerminalView));
    expect(view.readOnly, isTrue);
    expect(
      view.terminal.buffer.lines[0].getText(),
      startsWith('Process output'),
    );
  });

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
  testWidgets('taking control resizes the terminal to the existing pane', (
    tester,
  ) async {
    final app = AppState(desktop: true)
      ..status = LinkStatus.online
      ..deviceId = 'local';
    (int, int)? sentSize;
    final handle = TerminalSession(
      (_) {},
      (cols, rows) => sentSize = (cols, rows),
      1000,
      true,
    )..setHostSize(20, 5);
    addTearDown(app.dispose);
    addTearDown(handle.controller.dispose);

    Widget pane(String controller) => MaterialApp(
      theme: derminalTheme(dark: true, desktop: true),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 400,
            height: 260,
            child: TerminalPane(
              app: app,
              session: Session.fromJson({
                'sid': '00112233-4455-6677-8899-aabbccddeeff',
                'status': 'running',
                'controller': controller,
                'cols': 20,
                'rows': 5,
                'offset': 0,
              }),
              handle: handle,
              search: false,
              closeSearch: () {},
              actions: const [SizedBox(height: 48)],
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(pane('6ba7b811-9dad-11d1-80b4-00c04fd430c8'));
    expect((handle.terminal.viewWidth, handle.terminal.viewHeight), (20, 5));
    expect(sentSize, isNull);

    await tester.pumpWidget(pane('local'));
    expect(sentSize, isNotNull);
    final (cols, rows) = sentSize!;
    expect(cols, greaterThan(20));
    expect(rows, greaterThan(5));
    expect((handle.terminal.viewWidth, handle.terminal.viewHeight), sentSize);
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
    expect(find.text('Scan QR code'), findsOneWidget);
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
      expect(find.text('Reconnect'), findsOneWidget);
      expect(find.text('Scan QR code'), findsNothing);
      expect(find.text('New session'), findsNothing);
    },
  );
}
