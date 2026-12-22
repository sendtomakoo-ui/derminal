import 'package:derminal/app_state.dart';
import 'package:derminal/desktop.dart';
import 'package:derminal/main.dart';
import 'package:derminal/theme_editor.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'client_fixture.dart';

void main() {
  late ClientHost host;
  setUp(() {
    preferences();
    host = ClientHost();
  });

  testWidgets('only theme and lock changes rebuild MaterialApp', (
    tester,
  ) async {
    addTearDown(host.app.dispose);
    final app = host.app;
    var shells = 0;
    var workspaces = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      if (element.widget is MaterialApp) shells++;
      if (element.widget is DesktopWorkspace) workspaces++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previous);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appProvider.overrideWithValue(app)],
        child: const DerminalApp(),
      ),
    );
    await tester.pump();
    expect(shells, greaterThan(0));
    shells = workspaces = 0;
    app.resizeSplit(.6);
    await tester.pump();
    expect(workspaces, greaterThan(0));
    expect(shells, 0);
    app.setDark(!app.dark);
    await tester.pump();
    expect(shells, 1);
    app.useBiometrics = true;
    app.onBackground();
    await tester.pump();
    expect(shells, 2);
  });

  testWidgets('Appearance stores motion locally without publishing a theme', (
    tester,
  ) async {
    host.capabilities.add('theme_sync');
    addTearDown(host.app.dispose);
    final app = host.app..retryNow();
    await mount(tester, app, ThemeEditorPage(app: app));
    expect(app.syncTheme, isTrue);
    expect(find.text('Follow system'), findsOneWidget);
    await tester.tap(find.text('Follow system'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reduced').last);
    await tester.pumpAndSettle();
    expect(await SharedPreferencesAsync().getString('motion'), 'reduced');
    expect(host.sent('theme_set'), isEmpty);
    final restored = ClientHost().app;
    addTearDown(restored.dispose);
    await restored.initialize();
    await mount(tester, restored, ThemeEditorPage(app: restored));
    expect(find.text('Reduced'), findsOneWidget);
  });
}
