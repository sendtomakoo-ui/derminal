import 'package:derminal/app_state.dart';
import 'package:derminal/main.dart';
import 'package:derminal/motion.dart';
import 'package:derminal/theme_editor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';

void main() {
  late AppState app;
  final snapshot = find.byWidgetPredicate(
    (widget) => widget is RawImage && widget.fit == BoxFit.fill,
    skipOffstage: false,
  );

  Future<void> start(WidgetTester tester) async {
    preferences();
    app = ClientHost().app;
    addTearDown(app.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 750);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appProvider.overrideWithValue(app)],
        child: const DerminalApp(),
      ),
    );
    await tester.pumpAndSettle();
    expect(snapshot, findsNothing);
    expect(
      tester
          .widget<MaterialApp>(find.byType(MaterialApp))
          .themeAnimationDuration,
      Duration.zero,
    );
  }

  for (final mode in [MotionPreference.full, MotionPreference.reduced]) {
    testWidgets('old theme fades out and releases its image in $mode', (
      tester,
    ) async {
      await start(tester);
      app.setMotion(mode);
      app.setDark(!app.dark);
      await tester.pump();
      final image = tester.widget<RawImage>(snapshot).image!;
      expect(image.debugDisposed, isFalse);
      await tester.pump(Motion.viewFade ~/ 2);
      final fade = find
          .ancestor(of: snapshot, matching: find.byType(Opacity))
          .first;
      expect(tester.widget<Opacity>(fade).opacity, inExclusiveRange(0, 1));
      await tester.pump(Motion.viewFade ~/ 2);
      expect(tester.widget<Opacity>(fade).opacity, 0);
      // Flutter reports dismissal on the first tick past the duration.
      await tester.pump(const Duration(milliseconds: 1));
      expect(snapshot, findsNothing);
      expect(image.debugDisposed, isTrue);
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
    });
  }

  testWidgets(
    'interruption and lock discard old pixels before the next frame',
    (tester) async {
      await start(tester);
      app.setDark(!app.dark);
      await tester.pump();
      final first = tester.widget<RawImage>(snapshot).image!;
      await tester.pump(Motion.viewFade ~/ 2);
      app.setDark(!app.dark);
      expect(first.debugDisposed, isTrue);
      await tester.pump();
      final second = tester.widget<RawImage>(snapshot).image!;
      app.useBiometrics = true;
      app.onBackground();
      expect(second.debugDisposed, isTrue);
      await tester.pump();
      expect(snapshot, findsNothing);
      app.setDark(!app.dark);
      await tester.pump();
      expect(snapshot, findsNothing);
      app.locked = false;
      app.resizeSplit(.6);
      await tester.pump();
      expect(snapshot, findsNothing);
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
    },
  );

  testWidgets('keyboard, font changes and live drafts skip snapshots', (
    tester,
  ) async {
    await start(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    app.setDark(!app.dark);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(snapshot, findsNothing);
    app.setFont(19);
    await tester.pump();
    expect(snapshot, findsNothing);
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .push<void>(
          MaterialPageRoute(builder: (_) => ThemeEditorPage(app: app)),
        );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Font'));
    await tester.pumpAndSettle();
    final slider = find.byType(Slider);
    tester.widget<Slider>(slider).onChanged!(16);
    await tester.pump();
    expect(tester.widget<Slider>(slider).value, 16);
    expect(app.fontSize, 19);
    expect(snapshot, findsNothing);
  });
}
