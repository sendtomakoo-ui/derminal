import 'package:derminal/session_tools.dart';
import 'package:derminal/terminal_keyboard_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';

void main() {
  testWidgets(
    'long session, discovery, audit and keyboard rows build on demand',
    (tester) async {
      preferences();
      final host = ClientHost();
      final app = host.app;
      addTearDown(app.dispose);
      app.retryNow();
      host.emit('sessions', {
        'items': [item(first)],
      });
      await tester.pump();
      app.audit = List.generate(
        100,
        (i) => {'event': 'action', 'details': 'record $i'},
      );
      app.resumable = List.generate(100, (i) => {'title': 'history $i'});
      Finder builderRows() => find.byWidgetPredicate(
        (widget) =>
            widget is SliverList &&
            widget.delegate is SliverChildBuilderDelegate,
      );
      await mount(tester, app, Scaffold(body: SessionList(app: app)));
      expect(builderRows(), findsWidgets);
      await mount(tester, app, Scaffold(body: DiscoveryPanel(app: app)));
      expect(builderRows(), findsWidgets);
      expect(find.text('history 99'), findsNothing);
      showSettings(tester.element(find.byType(DiscoveryPanel)), app);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Audit log'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: find.byType(TabBarView), matching: builderRows()),
        findsWidgets,
      );
      expect(find.text('record 99'), findsNothing);
      await tester.pumpWidget(
        const MaterialApp(
          home: KeyboardSettingsScreen(preferences: KeyboardPreferences()),
        ),
      );
      await tester.pump();
      expect(builderRows(), findsWidgets);
    },
  );
}
