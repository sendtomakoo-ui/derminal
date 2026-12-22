import 'package:derminal/desktop.dart';
import 'package:derminal/motion.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import 'client_fixture.dart';

void main() {
  for (final reverse in [false, true]) {
    testWidgets(
      'typing follows the surviving pane during split close, reverse=$reverse',
      (tester) async {
        preferences();
        final host = ClientHost();
        final app = host.app;
        addTearDown(app.dispose);
        final owner = (await host.connect()).auth['connectionId'];
        app.retryNow();
        host.emit('sessions', {
          'items': [
            for (final sid in [first, second])
              item(sid, {'controllerConnectionId': owner}),
          ],
        });
        await tester.pump();
        app.select(first);
        app.setSplit(second, vertical: true);
        await mount(
          tester,
          app,
          ListenableBuilder(
            listenable: app,
            builder: (_, _) => DesktopWorkspace(app: app, manageWindow: false),
          ),
        );
        await tester.pumpAndSettle();
        final views = find.byType(TerminalView);
        await tester.tap(views.last);
        await tester.pumpAndSettle();
        Future<void> checkInput(String sid) async {
          host.messages.clear();
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await tester.pump();
          expect(host.sent('input').single['sid'], sid);
        }

        await checkInput(second);
        await tester.tap(find.byTooltip('Remove split pane'));
        await tester.pump();
        await checkInput(first);
        await tester.pump(Motion.panel ~/ 2);
        expect(views, findsNWidgets(2));
        await checkInput(first);
        if (reverse) {
          await tester.tap(find.byTooltip('Split into columns'));
          await tester.pump();
        }
        await tester.pump(Motion.panel);
        await tester.pumpAndSettle();
        expect(views, findsNWidgets(reverse ? 2 : 1));
        await checkInput(reverse ? second : first);
        await tester.pumpAndSettle();
        expect(tester.binding.transientCallbackCount, 0);
      },
    );
  }
}
