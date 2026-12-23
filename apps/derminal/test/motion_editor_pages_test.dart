import 'package:derminal/motion.dart';
import 'package:derminal/session_tools.dart';
import 'package:derminal/terminal_keyboard_settings.dart';
import 'package:derminal/theme_editor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';
import 'motion_phone_pages_test.dart' show openPhone, settled;

Future<void> _open(
  WidgetTester tester, {
  required bool keyboardSettings,
  bool reduced = false,
  bool enter = false,
}) async {
  await openPhone(tester, terminal: keyboardSettings, reduced: reduced);
  await settled(tester);
  if (!keyboardSettings) {
    await tester.tap(find.byTooltip('Settings'));
    await settled(tester);
  }
  final button = keyboardSettings
      ? find.byIcon(Icons.settings)
      : find.text('Appearance');
  await tester.ensureVisible(button);
  await tester.pump();
  if (enter) {
    Focus.of(tester.element(button)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  } else {
    await tester.tap(button);
  }
  await tester.pump();
}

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

double _opacity(WidgetTester tester, Finder page) => tester
    .element(page)
    .findAncestorWidgetOfExactType<FadeTransition>()!
    .opacity
    .value;

void main() {
  for (final keys in [false, true]) {
    final name = keys ? 'keyboard settings' : 'theme editor';
    final page = find.byType(keys ? KeyboardSettingsScreen : ThemeEditorPage);
    for (final reduced in [false, true]) {
      testWidgets('$name follows phone page motion, reduced=$reduced', (
        tester,
      ) async {
        await _open(tester, keyboardSettings: keys, reduced: reduced);
        await tester.pump(Motion.page ~/ 2);
        if (reduced) {
          expect(tester.getTopLeft(page), Offset.zero);
          expect(
            _opacity(tester, page),
            closeTo(Curves.ease.transform(.5), .001),
          );
        } else {
          expect(
            tester.getTopLeft(page).dx,
            closeTo(400 * (1 - Motion.drawer.transform(.5)), .01),
          );
        }
        await tester.pump(Motion.page ~/ 2);
        expect(tester.getTopLeft(page), Offset.zero);
        if (reduced) expect(_opacity(tester, page), 1);
        final scope = tester
            .element(page)
            .findAncestorWidgetOfExactType<Semantics>()!;
        expect(scope.properties.scopesRoute, isTrue);
        expect(scope.explicitChildNodes, isTrue);
        await settled(tester);
      });
    }

    testWidgets('Enter opens $name in one frame', (tester) async {
      await _open(tester, keyboardSettings: keys, enter: true);
      expect(
        ModalRoute.of(tester.element(page))!.animation!.isCompleted,
        isTrue,
      );
      expect(tester.getTopLeft(page), Offset.zero);
      await settled(tester);
    });

    testWidgets('system Back reverses $name from the middle frame', (
      tester,
    ) async {
      await _open(tester, keyboardSettings: keys);
      await tester.pump(Motion.page ~/ 2);
      final x = tester.getTopLeft(page).dx;
      expect(x, inExclusiveRange(0, 400));
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump();
      expect(tester.getTopLeft(page).dx, closeTo(x, .01));
      await tester.pump(Motion.page ~/ 4);
      expect(tester.getTopLeft(page).dx, inExclusiveRange(x, 400));
      await tester.pump(Motion.page ~/ 4);
      await settled(tester);
      expect(page, findsNothing);
    });

    testWidgets('predictive Back cancels and commits only $name', (
      tester,
    ) async {
      await _open(tester, keyboardSettings: keys);
      await settled(tester);
      await _gesture(tester, 'startBackGesture');
      await _gesture(tester, 'updateBackGestureProgress', .5);
      expect(tester.getTopLeft(page).dx, inExclusiveRange(0, 400));
      await _gesture(tester, 'cancelBackGesture');
      await settled(tester);
      expect(tester.getTopLeft(page), Offset.zero);
      await _gesture(tester, 'startBackGesture');
      await _gesture(tester, 'updateBackGestureProgress', .5);
      final x = tester.getTopLeft(page).dx;
      await _gesture(tester, 'commitBackGesture');
      expect(tester.getTopLeft(page).dx, closeTo(x, .01));
      await settled(tester);
      expect(page, findsNothing);
      expect(
        keys ? find.byIcon(Icons.settings) : find.text('Appearance'),
        findsOneWidget,
      );
    });
  }

  testWidgets('Back protects a keyboard draft and Save updates the deck', (
    tester,
  ) async {
    await _open(tester, keyboardSettings: true);
    await settled(tester);
    await tester.tap(find.text('Sticky modifiers'));
    await settled(tester);
    await tester.binding.handlePopRoute();
    await settled(tester);
    expect(find.text('Discard unsaved changes?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await settled(tester);
    await tester.tap(find.text('Save keyboard settings'));
    await settled(tester);
    await tester.tap(find.bySemanticsLabel('Control'));
    await settled(tester);
    expect(
      tester
          .getSemantics(find.bySemanticsLabel('Control'))
          .getSemanticsData()
          .value,
      'Locked',
    );
  });

  testWidgets('desktop theme editor fades as a whole view without sliding', (
    tester,
  ) async {
    preferences();
    final app = ClientHost().app;
    addTearDown(app.dispose);
    await mount(tester, app, const Scaffold());
    showSettings(tester.element(find.byType(Scaffold)), app);
    await settled(tester);
    await tester.tap(find.text('Appearance'));
    await tester.pump();
    final page = find.byType(ThemeEditorPage);
    await tester.pump(Motion.viewFade ~/ 2);
    expect(tester.getTopLeft(page), Offset.zero);
    expect(_opacity(tester, page), closeTo(Curves.ease.transform(.5), .001));
    await tester.pump(Motion.viewFade ~/ 2);
    expect(_opacity(tester, page), 1);
    await settled(tester);
  });
}
