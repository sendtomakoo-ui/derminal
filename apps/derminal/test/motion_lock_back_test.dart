import 'package:derminal/app_state.dart';
import 'package:derminal/main.dart';
import 'package:derminal/terminal_pane.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'client_fixture.dart';
import 'motion_phone_pages_test.dart' show Phone, settled;

void main() {
  testWidgets(
    'Back leaves a locked phone without popping its hidden terminal',
    (tester) async {
      preferences();
      final app = Phone()..select(first);
      addTearDown(app.dispose);
      final messenger = tester.binding.defaultBinaryMessenger;
      var exits = 0;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemNavigator.pop') exits++;
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appProvider.overrideWithValue(app)],
          child: const DerminalApp(),
        ),
      );
      await settled(tester);
      final terminal = tester.state(find.byType(TerminalPane));
      app.change(() => app.locked = true);
      await settled(tester);
      await tester.binding.handlePopRoute();
      await settled(tester);
      expect(exits, 1);
      expect(find.text('Unlock'), findsOneWidget);
      expect(find.byType(TerminalPane), findsNothing);
      expect(app.mobileTerminal, isTrue);
      app.change(() => app.locked = false);
      await settled(tester);
      expect(tester.state(find.byType(TerminalPane)), same(terminal));
      await tester.binding.handlePopRoute();
      await settled(tester);
      expect(app.mobileTerminal, isFalse);
      expect(exits, 1);
    },
  );
}
