import 'package:derminal/motion.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'motion_phone_pages_test.dart' show openPhone, settled;

void main() {
  for (final reduced in [false, true]) {
    testWidgets('Compose drag keeps draft without input, reduced=$reduced', (
      tester,
    ) async {
      final app = await openPhone(tester, terminal: true, reduced: reduced);
      await settled(tester);
      app.host.messages.clear();
      final open = find.byTooltip('Compose text');
      final title = find.text('Compose text');
      await tester.tap(open);
      await tester.pump();
      await tester.pump(Motion.page ~/ 2);
      final middle = tester.getTopLeft(title).dy;
      await tester.pump(Motion.page ~/ 2);
      await settled(tester);
      final end = tester.getTopLeft(title).dy;
      expect(middle, reduced ? equals(end) : greaterThan(end));
      expect(app.host.sent('resize').length, lessThanOrEqualTo(1));
      await tester.enterText(find.byType(TextFormField), 'keep this draft');
      await tester.pump();
      await tester.timedDrag(title, const Offset(0, 70), Motion.sheetRelease);
      await tester.pump();
      await tester.pump(Motion.fade ~/ 2);
      if (!reduced) expect(tester.getTopLeft(title).dy, greaterThan(end));
      await settled(tester);
      expect(tester.getTopLeft(title).dy, closeTo(end, .1));
      app.host.messages.clear();
      await tester.drag(title, const Offset(0, 300));
      await settled(tester);
      expect(title, findsNothing);
      expect(app.host.sent('resize').length, lessThanOrEqualTo(1));
      expect(app.host.sent('input'), isEmpty);
      await tester.tap(open);
      await settled(tester);
      expect(find.text('keep this draft'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settled(tester);
      expect(app.mobileTerminal, isTrue);
      expect(app.host.sent('input'), isEmpty);
    });
  }
}
