import 'package:derminal/app_state.dart';
import 'package:derminal/desktop.dart';
import 'package:derminal/motion.dart';
import 'package:derminal/session_tools.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';
import 'motion_phone_pages_test.dart' show openPhone, settled;

void main() {
  for (final reduced in [false, true]) {
    testWidgets(
      'outgoing phone list keeps its scroll offset, reduced=$reduced',
      (tester) async {
        await openPhone(
          tester,
          reduced: reduced,
          prepare: (app) {
            for (var i = 0; i < 25; i++) {
              app.update('session-$i');
            }
          },
        );
        await settled(tester);
        final list = find.descendant(
          of: find.byType(SessionList),
          matching: find.byType(Scrollable),
        );
        final state = tester.state<ScrollableState>(list);
        await tester.drag(list, const Offset(0, -350));
        await settled(tester);
        final offset = state.position.pixels;
        expect(offset, greaterThan(0));
        await tester.tap(find.byTooltip('Filter by Exited'));
        await tester.pump();
        await tester.pump(Motion.fade ~/ 2);
        expect(tester.state(list), same(state));
        expect(state.position.pixels, offset);
        expect(find.text('No matching sessions'), findsOneWidget);
        await tester.pump(Motion.fade ~/ 2);
        await settled(tester);
        expect(state.mounted, isFalse);
      },
    );
  }

  testWidgets('desktop keeps the outgoing view mounted until the fade ends', (
    tester,
  ) async {
    preferences();
    final app = ClientHost().app..status = LinkStatus.online;
    addTearDown(app.dispose);
    await mount(
      tester,
      app,
      ListenableBuilder(
        listenable: app,
        builder: (_, _) => DesktopWorkspace(app: app, manageWindow: false),
      ),
    );
    await settled(tester);
    final empty = find.text('No terminal open');
    final original = tester.element(empty);
    app.status = LinkStatus.connecting;
    app.resizeSplit(.5);
    await tester.pump();
    await tester.pump(Motion.viewFade ~/ 2);
    expect(tester.element(empty), same(original));
    expect(find.text('Connecting to the host'), findsOneWidget);
    await tester.pump(Motion.viewFade ~/ 2);
    await settled(tester);
    expect(original.mounted, isFalse);
  });
}
