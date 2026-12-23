import 'package:derminal/motion.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> start(WidgetTester tester, MotionPreference preference) =>
      tester.pumpWidget(
        Motion(
          preference: preference,
          child: MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                autofocus: true,
                onPressed: () => appDialog<void>(
                  context: context,
                  builder: (_) => const Center(child: Text('Hello')),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
  (double, double) look(WidgetTester tester) {
    T above<T extends Widget>() => tester.widget<T>(
      find.ancestor(of: find.text('Hello'), matching: find.byType(T)).first,
    );
    return (
      above<ScaleTransition>().scale.value,
      above<FadeTransition>().opacity.value,
    );
  }

  testWidgets('a clicked dialog scales and fades, then leaves', (tester) async {
    await start(tester, MotionPreference.full);
    await tester.tap(find.text('Open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final (scale, opacity) = look(tester);
    expect(scale, inExclusiveRange(Motion.dialogScale, 1));
    expect(opacity, inExclusiveRange(0, 1));
    await tester.pump(Motion.dialog);
    expect(look(tester), (1, 1));
    await tester.tapAt(const Offset(5, 5));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(look(tester).$2, inExclusiveRange(0, 1));
    await tester.pump(Motion.dialogExit);
    await tester.pump();
    expect(find.text('Hello'), findsNothing);
  });

  testWidgets('reduced motion only fades a dialog', (tester) async {
    await start(tester, MotionPreference.reduced);
    await tester.tap(find.text('Open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final (scale, opacity) = look(tester);
    expect(scale, 1);
    expect(opacity, inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
  });

  testWidgets('a dialog opened from the keyboard is complete at once', (
    tester,
  ) async {
    await start(tester, MotionPreference.full);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(look(tester), (1, 1));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
  });
}
