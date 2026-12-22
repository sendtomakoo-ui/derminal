import 'package:derminal/motion.dart';
import 'package:derminal/session_tools.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';
import 'motion_phone_pages_test.dart' show openPhone, settled;

double _opacity(WidgetTester tester, Finder target) => tester
    .widget<FadeTransition>(
      find.ancestor(of: target, matching: find.byType(FadeTransition)).first,
    )
    .opacity
    .value;

void main() {
  for (final reduced in [false, true]) {
    testWidgets('phone rows stagger once and filters fade, reduced=$reduced', (
      tester,
    ) async {
      final app = await openPhone(tester, reduced: reduced);
      final position = tester.getTopLeft(find.text('First'));
      await tester.pump(const Duration(milliseconds: 20));
      expect(_opacity(tester, find.text('First')), greaterThan(0));
      expect(_opacity(tester, find.text('Second')), 0);
      await tester.pump(const Duration(milliseconds: 20));
      expect(_opacity(tester, find.text('Second')), greaterThan(0));
      await tester.pump(Motion.panel);
      expect(_opacity(tester, find.text('Second')), 1);
      expect(tester.getTopLeft(find.text('First')), position);
      app.update(second);
      await tester.pump();
      expect(_opacity(tester, find.text('First')), 1);
      await tester.tap(find.byTooltip('Filter by Exited'));
      await tester.pump();
      await tester.pump(Motion.fade ~/ 2);
      expect(find.byType(SessionList), findsNWidgets(2));
      expect(
        _opacity(tester, find.text('No matching sessions')),
        inExclusiveRange(0, 1),
      );
      await tester.pump(Motion.fade ~/ 2);
      await settled(tester);
      expect(find.byType(SessionList), findsOneWidget);
      expect(find.text('First'), findsNothing);
      expect(app.host.sent('resize'), isEmpty);
    });
  }

  testWidgets('a row is tappable before its stagger begins', (tester) async {
    final app = await openPhone(tester);
    await tester.tap(find.text('Second'));
    await tester.pump();
    expect(app.selected, second);
    expect(app.mobileTerminal, isTrue);
    await settled(tester);
  });
}
