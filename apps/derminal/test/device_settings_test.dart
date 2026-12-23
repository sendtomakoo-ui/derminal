import 'package:derminal/app_state.dart';
import 'package:derminal/terminal_keyboard_settings.dart';
import 'package:derminal/theme.dart';
import 'package:derminal/theme_editor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';

void main() {
  setUp(() => preferences());

  testWidgets(
    'device credentials unlock without biometrics and screen protection follows app lock',
    (tester) async {
      final phone = AppState(desktop: false);
      addTearDown(phone.dispose);
      final messenger = tester.binding.defaultBinaryMessenger;
      const auth = MethodChannel('plugins.flutter.io/local_auth');
      const secure = MethodChannel('derminal/window');
      final flags = <bool>[];
      final biometricOnly = <bool>[];
      messenger.setMockMethodCallHandler(auth, (call) async {
        if (call.method == 'isDeviceSupported') return true;
        if (call.method == 'getAvailableBiometrics') return <String>[];
        if (call.method == 'authenticate') {
          biometricOnly.add(call.arguments['biometricOnly'] as bool);
          return true;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(secure, (call) async {
        if (call.method == 'setSecure') flags.add(call.arguments as bool);
        return null;
      });
      await phone.setBiometrics(true);
      expect(phone.useBiometrics, isTrue);
      phone.onBackground();
      expect(phone.locked, isTrue);
      await phone.unlock();
      expect(phone.locked, isFalse);
      expect(biometricOnly, [false, false]);
      await phone.setBiometrics(false);
      expect(flags, [true, false]);
    },
  );

  testWidgets(
    'device size migrates from 1.2.3 and survives theme changes and restart',
    (tester) async {
      preferences({
        'themeSpec': ThemeSpec.dark.copyWith(fontSize: 22).encode(),
        'fontSize': 12.0,
      });
      final host = ClientHost()..capabilities.add('theme_sync');
      final app = host.app;
      addTearDown(app.dispose);
      await app.initialize();
      await tester.pump();
      expect(app.fontSize, 22);
      app.setFont(25, save: false);
      app.setFont(25);
      expect(host.sent('theme_set'), isEmpty);
      app.applyTheme(ThemeSpec.light);
      expect(app.fontSize, 25);
      expect(
        ThemeSpec.fromJson(host.sent('theme_set').single['json']).fontSize,
        14,
      );
      host.emit('theme', {
        'json': ThemeSpec.dark.copyWith(fontSize: 16).toJson(),
      });
      await tester.pump();
      expect(app.dark, isTrue);
      expect(app.fontSize, 25);
      final next = ClientHost().app;
      addTearDown(next.dispose);
      await next.initialize();
      expect(next.fontSize, 25);
    },
  );

  for (final theme in [true, false]) {
    testWidgets(
      '${theme ? 'theme' : 'keyboard'} Back protects only unsaved changes',
      (tester) async {
        final app = AppState(desktop: false);
        addTearDown(app.dispose);
        await mount(tester, app, const Scaffold(body: Text('home')));
        Future<void> open() async {
          Navigator.of(tester.element(find.text('home'))).push(
            MaterialPageRoute<Object?>(
              builder: (_) => theme
                  ? ThemeEditorPage(app: app)
                  : const KeyboardSettingsScreen(
                      preferences: KeyboardPreferences(),
                    ),
            ),
          );
          await tester.pumpAndSettle();
        }

        Future<void> back() async {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        }

        Future<void> tap(String label) async {
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
        }

        await open();
        await back();
        expect(find.text('home'), findsOneWidget);
        await open();
        if (theme) {
          await tap('Background');
          await tester.enterText(find.byType(TextField), '#13579B');
          await tester.pump();
          await tap('Done');
        } else {
          await tap('Sticky modifiers');
        }
        await back();
        expect(find.text('Discard unsaved changes?'), findsOneWidget);
        await tap('Cancel');
        expect(find.text('home'), findsNothing);
        if (theme) {
          await back();
          await tap('Discard');
        } else {
          await tap('Sticky modifiers');
          await back();
        }
        expect(find.text('home'), findsOneWidget);
      },
    );
  }
}
