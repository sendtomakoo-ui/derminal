import 'package:derminal/motion.dart';
import 'package:derminal/theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  var taps = 0;
  Future<void> start(WidgetTester tester, MotionPreference preference) async {
    taps = 0;
    await tester.pumpWidget(
      Motion(
        preference: preference,
        child: MaterialApp(
          theme: derminalTheme(),
          home: Scaffold(
            body: Center(
              child: FilledButton(
                autofocus: true,
                onPressed: () => taps++,
                child: const Text('Test'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  double scale(WidgetTester tester) => tester
      .widget<ScaleTransition>(
        find
            .ancestor(
              of: find.text('Test'),
              matching: find.byType(ScaleTransition),
            )
            .first,
      )
      .scale
      .value;

  for (final pref in [MotionPreference.full, MotionPreference.reduced]) {
    testWidgets('button press $pref completes and releases on time', (
      tester,
    ) async {
      await start(tester, pref);
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('Test')),
      );
      await tester.pump(kPressTimeout);
      await tester.pump(Motion.press ~/ 2);
      expect(
        scale(tester),
        pref == MotionPreference.full
            ? inExclusiveRange(Motion.pressScale, 1)
            : 1,
      );
      await tester.pump(Motion.press ~/ 2);
      expect(
        scale(tester),
        pref == MotionPreference.full ? Motion.pressScale : 1,
      );
      await gesture.up();
      await tester.pump();
      expect(taps, 1);
      await tester.pump(Motion.press);
      expect(scale(tester), 1);
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
    });
  }

  testWidgets('Enter activates a focused button without moving it', (
    tester,
  ) async {
    await start(tester, MotionPreference.full);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(taps, 1);
    expect(scale(tester), 1);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pump(Motion.press ~/ 2);
    expect(scale(tester), 1);
  });
}
