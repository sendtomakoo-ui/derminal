import 'package:derminal/terminal_pane.dart';
import 'package:derminal/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import 'client_fixture.dart';

void main() {
  testWidgets(
    'seven presets preserve pane gutters, ink, radius and raised chrome',
    (tester) async {
      preferences();
      final host = ClientHost();
      final app = host.app;
      addTearDown(app.dispose);
      app.retryNow();
      host.emit('sessions', {
        'items': [item(first)],
      });
      await tester.pump();
      app.select(first);
      app.mobileTerminal = true;
      expect(ThemeSpec.builtIns, hasLength(7));
      for (final spec in ThemeSpec.builtIns) {
        final theme = derminalTheme(spec: spec);
        final c = theme.extension<DerminalTheme>()!;
        final gutter = ['Compact Pro', 'High Contrast'].contains(spec.name)
            ? 0.0
            : 6.0;
        expect(c.paneGutter, gutter);
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            themeAnimationDuration: Duration.zero,
            home: Scaffold(
              body: TerminalPane(
                app: app,
                session: app.current!,
                handle: app.currentTerminal!,
                search: false,
                closeSearch: () {},
                mobile: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final view = find.byType(TerminalView);
        expect(tester.getTopLeft(view).dx, gutter);
        expect(
          tester
              .widgetList<ClipRRect>(
                find.ancestor(of: view, matching: find.byType(ClipRRect)),
              )
              .any((w) => w.borderRadius == BorderRadius.circular(c.radius)),
          isTrue,
        );
        for (final shape in [
          theme.popupMenuTheme.shape,
          theme.dialogTheme.shape,
        ]) {
          expect(
            (shape as RoundedRectangleBorder).side,
            BorderSide(color: c.rule),
          );
        }
        expect(theme.popupMenuTheme.elevation, greaterThan(0));
        expect(theme.dialogTheme.elevation, greaterThan(0));
        expect(tester.binding.transientCallbackCount, 0);
      }
    },
  );
}
