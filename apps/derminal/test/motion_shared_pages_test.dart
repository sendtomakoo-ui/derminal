import 'package:derminal/motion.dart';
import 'package:derminal/session_tools.dart';
import 'package:derminal/theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';

void main() {
  late ClientHost host;

  Future<void> open(
    WidgetTester tester, {
    bool reduced = false,
    bool discovery = false,
  }) async {
    preferences();
    host = ClientHost();
    final app = host.app..retryNow();
    addTearDown(app.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 750);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      Motion(
        preference: reduced ? MotionPreference.reduced : MotionPreference.full,
        child: MaterialApp(
          theme: derminalTheme(desktop: true),
          home: const Scaffold(),
        ),
      ),
    );
    await tester.pump();
    final context = tester.element(find.byType(Scaffold));
    if (discovery) {
      showDiscovery(context, app);
    } else {
      showSettings(context, app);
    }
    await tester.pumpAndSettle();
  }

  double contentFade(WidgetTester tester, String label) => tester
      .element(find.text(label))
      .findAncestorWidgetOfExactType<FadeTransition>()!
      .opacity
      .value;

  for (final reduced in [false, true]) {
    testWidgets(
      'Settings fades in place; only the full indicator moves (reduced: $reduced)',
      (tester) async {
        await open(tester, reduced: reduced);
        final tabs = tester.widget<TabBar>(find.byType(TabBar)).controller!;
        final position = tester.getTopLeft(find.text('Appearance'));
        await tester.tap(find.text('Devices'));
        await tester.pump();
        await tester.pump(Motion.viewFade ~/ 2);
        expect(
          tabs.animation!.value,
          reduced ? equals(1) : inExclusiveRange(0, 1),
        );
        expect(contentFade(tester, 'Appearance'), inExclusiveRange(0, 1));
        expect(contentFade(tester, 'Paired devices'), inExclusiveRange(0, 1));
        expect(tester.getTopLeft(find.text('Appearance')), position);
        final devices = tester.getTopLeft(find.text('Paired devices'));
        await tester.pumpAndSettle();
        expect(tabs.animation!.value, 1);
        expect(tester.getTopLeft(find.text('Paired devices')), devices);
        expect(contentFade(tester, 'Paired devices'), 1);
        expect(find.text('Appearance'), findsNothing);
        expect(tester.binding.transientCallbackCount, 0);
      },
    );
  }

  testWidgets(
    'keyboard tab activation ends even an interrupted fade in one frame',
    (tester) async {
      await open(tester);
      await tester.tap(find.text('Devices'));
      await tester.pump();
      await tester.pump(Motion.viewFade ~/ 2);
      Focus.of(tester.element(find.text('Audit log'))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(contentFade(tester, 'Host activity'), 1);
      expect(find.text('Paired devices'), findsNothing);
      expect(find.text('Appearance'), findsNothing);
      expect(
        tester.widget<TabBar>(find.byType(TabBar)).controller!.animation!.value,
        2,
      );
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
    },
  );

  double rowFade(WidgetTester tester, String name) => tester
      .element(find.text(name))
      .findAncestorWidgetOfExactType<Opacity>()!
      .opacity;

  for (final section in ['Discovered', 'Devices', 'Audit log']) {
    testWidgets('$section fades only new rows without moving old ones', (
      tester,
    ) async {
      final discovery = section == 'Discovered';
      await open(tester, discovery: discovery);
      if (!discovery) {
        await tester.tap(find.text(section));
        await tester.pumpAndSettle();
      }
      Future<void> send(int count) async {
        final rows = List.generate(
          count,
          (i) => {
            'id': 'id$i',
            'title': 'row $i',
            'name': 'row $i',
            'details': 'row $i',
          },
        );
        if (discovery) {
          host.emit('discovered', {'resumable': rows});
        } else {
          host.emit(section == 'Devices' ? 'devices' : 'audit', {
            'items': rows,
          });
        }
        await tester.pump();
        await tester.pump();
      }

      await send(1);
      await tester.pumpAndSettle();
      final before = tester.getTopLeft(find.text('row 0'));
      await send(2);
      await tester.pump(Motion.fade ~/ 2);
      expect(rowFade(tester, 'row 0'), 1);
      expect(rowFade(tester, 'row 1'), inExclusiveRange(0, 1));
      expect(tester.getTopLeft(find.text('row 0')), before);
      await tester.pumpAndSettle();
      expect(rowFade(tester, 'row 1'), 1);
      expect(tester.getTopLeft(find.text('row 0')), before);
      await send(2);
      expect(rowFade(tester, 'row 1'), 1);
      expect(tester.binding.transientCallbackCount, 0);
      if (section != 'Devices') {
        final field = find.byType(TextField);
        await tester.enterText(field, '1');
        await tester.pump();
        expect(find.text('row 0'), findsNothing);
        expect(rowFade(tester, 'row 1'), 1);
        await tester.enterText(field, '');
        await tester.pump();
        expect(rowFade(tester, 'row 0'), 1);
      }
    });
  }
}
