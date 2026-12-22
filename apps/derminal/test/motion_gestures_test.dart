import 'package:derminal/app_state.dart';
import 'package:derminal/desktop.dart';
import 'package:derminal/session_tools.dart';
import 'package:derminal/terminal_pane.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';

import 'client_fixture.dart';

Future<ClientHost> _start(WidgetTester tester) async {
  preferences();
  final host = ClientHost();
  final app = host.app;
  addTearDown(app.dispose);
  final owner = (await host.connect()).auth['connectionId'];
  app.retryNow();
  host.emit('sessions', {
    'items': [
      for (final sid in [first, second])
        item(sid, {'controllerConnectionId': owner}),
    ],
  });
  await tester.pump();
  app.select(first);
  return host;
}

void main() {
  for (final vertical in [true, false]) {
    testWidgets('split drag previews only a guide, vertical=$vertical', (
      tester,
    ) async {
      final host = await _start(tester);
      final app = host.app..setSplit(second, vertical: vertical);
      await mount(
        tester,
        app,
        ListenableBuilder(
          listenable: app,
          builder: (_, _) => DesktopWorkspace(app: app),
        ),
      );
      final panes = find.byType(TerminalPane);
      final size = tester.getSize(panes.first);
      final grip = find.bySemanticsLabel('Resize terminal split');
      final delta = vertical ? const Offset(48, 0) : const Offset(0, 48);
      final drag = await tester.startGesture(tester.getCenter(grip));
      host.messages.clear();
      await drag.moveBy(delta);
      await tester.pump();
      await drag.moveBy(delta);
      await tester.pump();
      expect(app.splitFraction, .5);
      expect(tester.getSize(panes.first), size);
      expect(host.sent('resize'), isEmpty);
      final guide = find.byKey(const ValueKey('split-guide'));
      final before = tester.getCenter(guide);
      await drag.moveBy(delta);
      await tester.pump();
      expect(tester.getCenter(guide), before + delta);
      await drag.up();
      await tester.pump(const Duration(milliseconds: 50));
      expect(guide, findsNothing);
      expect(app.splitFraction, greaterThan(.5));
      expect(tester.getSize(panes.first), isNot(size));
      expect(host.sent('resize'), hasLength(2));
    });
  }

  testWidgets('font slider previews locally, then saves once on release', (
    tester,
  ) async {
    final app = (await _start(tester)).app;
    await mount(tester, app, const Scaffold(body: Text('home')));
    showSettings(tester.element(find.text('home')), app);
    await tester.pumpAndSettle();
    final original = app.fontSize;
    final slider = find.byType(Slider);
    final drag = await tester.startGesture(tester.getCenter(slider));
    await drag.moveBy(const Offset(72, 0));
    await tester.pump();
    expect(app.fontSize, original);
    final preview = tester.widget<Slider>(slider).value;
    expect(preview, greaterThan(original));
    expect(
      await SharedPreferencesAsync().getDouble('terminalFontSize'),
      isNull,
    );
    await drag.up();
    await tester.pump();
    expect(app.fontSize, preview);
    expect(
      await SharedPreferencesAsync().getDouble('terminalFontSize'),
      preview,
    );
  });

  testWidgets('pinch commits only when a finger leaves the terminal', (
    tester,
  ) async {
    final AppState app = (await _start(tester)).app..mobileTerminal = true;
    await mount(
      tester,
      app,
      Scaffold(
        body: TerminalPane(
          app: app,
          session: app.current!,
          handle: app.currentTerminal!,
          mobile: true,
          search: false,
          closeSearch: () {},
        ),
      ),
    );
    final original = app.fontSize;
    final center = tester.getCenter(find.byType(TerminalView));
    final left = await tester.startGesture(center - const Offset(100, 0));
    final right = await tester.startGesture(center + const Offset(100, 0));
    await left.moveBy(const Offset(-50, 0));
    await tester.pump();
    expect(app.fontSize, original);
    await right.moveBy(const Offset(50, 0));
    await tester.pump();
    expect(app.fontSize, original);
    await left.up();
    await tester.pump();
    expect(app.fontSize, original * 1.5);
    await right.up();
    await tester.pump(const Duration(milliseconds: 350));
    expect(
      await SharedPreferencesAsync().getDouble('terminalFontSize'),
      app.fontSize,
    );
  });
}
