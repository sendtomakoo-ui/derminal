import 'package:derminal/motion.dart';
import 'package:derminal/theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'motion_phone_pages_test.dart' show openPhone, settled;

void main() {
  for (final theme in [ThemeSpec.dark, ThemeSpec.light]) {
    testWidgets('phone app bar reaches the status strip in ${theme.name}', (
      tester,
    ) async {
      await openPhone(tester, terminal: true, theme: theme);
      tester.view.viewPadding = const FakeViewPadding(top: 28);
      tester.view.padding = const FakeViewPadding(top: 28);
      await settled(tester);
      final bar = find.byType(AppBar);
      final title = find.descendant(of: bar, matching: find.text('First'));
      final surface = find
          .descendant(
            of: bar,
            matching: find.byWidgetPredicate(
              (w) => w is Material && w.color == theme.surface,
            ),
          )
          .first;
      final region = find.descendant(
        of: bar,
        matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
      );
      void check() {
        expect(tester.getTopLeft(surface).dy, 0);
        expect(tester.getTopLeft(region).dy, 0);
        final style = tester
            .widget<AnnotatedRegion<SystemUiOverlayStyle>>(region)
            .value;
        expect(
          style.statusBarIconBrightness,
          theme == ThemeSpec.dark ? Brightness.light : Brightness.dark,
        );
        expect(tester.getTopLeft(title).dy, greaterThanOrEqualTo(28));
      }

      check();
      tester.view.physicalSize = const Size(800, 400);
      await settled(tester);
      check();
      final position = tester.getTopLeft(title);
      for (final opening in [true, false]) {
        tester.view.viewInsets = FakeViewPadding(bottom: opening ? 150 : 0);
        await tester.pump();
        await tester.pump(Motion.fade ~/ 2);
        check();
        expect(tester.getTopLeft(title), position);
        await tester.pump(Motion.fade);
        await settled(tester);
        if (opening) {
          expect(bar, findsNothing);
        } else {
          check();
          expect(tester.getTopLeft(title), position);
        }
      }
    });
  }
}
