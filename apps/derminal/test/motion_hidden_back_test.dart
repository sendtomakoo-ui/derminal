import 'package:derminal/app_state.dart';
import 'package:derminal/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';
import 'motion_phone_pages_test.dart' show Phone, settled;

Future<void> _gesture(
  WidgetTester tester,
  String method, [
  double progress = 0,
]) async {
  const channel = SystemChannels.backGesture;
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    channel.name,
    channel.codec.encodeMethodCall(
      MethodCall(method, {
        'touchOffset': [1.0, 200.0],
        'progress': progress,
        'swipeEdge': 0,
      }),
    ),
    null,
  );
  await tester.pump();
}

void main() {
  for (final page in [
    'Settings',
    'dirty theme',
    'theme',
    'keyboard',
    'theme mid-gesture',
  ]) {
    testWidgets('locked Back exits once and preserves $page', (tester) async {
      preferences();
      final app = Phone();
      addTearDown(app.dispose);
      final keyboard = page == 'keyboard';
      final predictive = keyboard || page == 'theme';
      if (keyboard) app.select(first);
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
      Future<void> tap(Finder target) async {
        await tester.tap(target);
        await settled(tester);
      }

      if (keyboard) {
        await tap(find.byIcon(Icons.settings));
      } else {
        await tap(find.byTooltip('Settings'));
        if (page != 'Settings') await tap(find.text('Appearance'));
        if (page == 'dirty theme') {
          await tap(find.text('Background'));
          await tester.enterText(find.byType(TextField), '#13579B');
          await tester.pump();
          await tap(find.text('Done'));
        }
      }
      final title = find.text(
        keyboard
            ? 'Terminal keyboard settings'
            : page == 'Settings'
            ? 'Appearance'
            : 'Theme editor',
      );
      final original = tester.element(title);
      Future<void> startBack() async {
        await _gesture(tester, 'startBackGesture');
        await _gesture(tester, 'updateBackGestureProgress', .5);
      }

      final inProgress = page == 'theme mid-gesture';
      if (inProgress) await startBack();
      app.change(() => app.locked = true);
      await settled(tester);
      if (predictive || inProgress) {
        if (!inProgress) await startBack();
        await _gesture(tester, 'commitBackGesture');
      } else {
        await tester.binding.handlePopRoute();
      }
      await settled(tester);
      expect(find.text('Unlock'), findsOneWidget);
      expect(title, findsNothing);
      expect(exits, 1);
      app.change(() => app.locked = false);
      await settled(tester);
      expect(tester.element(title), same(original));
      expect(find.text('Discard unsaved changes?'), findsNothing);
      await tester.binding.handlePopRoute();
      await settled(tester);
      if (page == 'dirty theme') {
        expect(find.text('Discard unsaved changes?'), findsOneWidget);
      } else {
        expect(title, findsNothing);
      }
      expect(exits, 1);
    });
  }
}
