import 'package:derminal/motion.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> open(WidgetTester tester, {bool reduced = false}) async {
    await tester.pumpWidget(
      Motion(
        preference: reduced ? MotionPreference.reduced : MotionPreference.full,
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => appDialog<void>(
                context: context,
                builder: (dialog) => AlertDialog(
                  title: const Text('Question'),
                  actions: [
                    TextButton(
                      autofocus: true,
                      onPressed: () => Navigator.pop(dialog),
                      child: const Text('Close'),
                    ),
                  ],
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pump();
    await tester.pump(Motion.dialog);
    await tester.pump();
    expect(find.text('Question'), findsOneWidget);
  }

  for (final key in [LogicalKeyboardKey.escape, LogicalKeyboardKey.enter]) {
    for (final reduced in [false, true]) {
      testWidgets(
        '${key.keyLabel} dismisses a clicked dialog in one frame, reduced=$reduced',
        (tester) async {
          await open(tester, reduced: reduced);
          await tester.sendKeyEvent(key);
          await tester.pump();
          expect(find.text('Question'), findsNothing);
          await tester.pumpAndSettle();
          expect(tester.binding.transientCallbackCount, 0);
        },
      );
    }
  }

  testWidgets('pointer dismissal still fades over the dialog exit duration', (
    tester,
  ) async {
    await open(tester);
    final animation = ModalRoute.of(tester.element(find.text('Question')))!
        .animation!;
    await tester.tap(find.text('Close'));
    await tester.pump();
    await tester.pump(Motion.dialogExit ~/ 2);
    expect(animation.value, closeTo(.5, .001));
    await tester.pump(Motion.dialogExit ~/ 2);
    expect(animation.value, 0);
    await tester.pumpAndSettle();
    expect(find.text('Question'), findsNothing);
    expect(tester.binding.transientCallbackCount, 0);
  });
}
