import 'dart:convert';

import 'package:derminal/app_state.dart';
import 'package:derminal/host_link.dart';
import 'package:derminal/protocol.dart';
import 'package:derminal/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

class _Offline implements LocalHost {
  @override
  Future<({HostLink link, Json auth})> connect() async =>
      throw const HostFailure('Offline', retryable: false);
}

void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  test('every preset round trips all tokens and has a distinct layout', () {
    final layouts = <String>{};
    for (final spec in ThemeSpec.builtIns) {
      final copy = ThemeSpec.decode(spec.encode());
      expect(copy.toJson(), spec.toJson());
      expect(copy.ansi, hasLength(16));
      layouts.add(jsonEncode(copy.layout.toJson()));
      final theme = derminalTheme(spec: copy);
      final extension = theme.extension<DerminalTheme>()!;
      expect(extension.terminal.brightWhite, spec.ansi[15]);
      expect(extension.terminal.background, spec.terminalBackground);
      expect(extension.terminalStyle.fontSize, spec.fontSize);
      expect(theme.dialogTheme.backgroundColor, spec.surface);
      expect(theme.popupMenuTheme.color, spec.surface);
      expect(theme.menuTheme.style!.backgroundColor!.resolve({}), spec.surface);
      expect(theme.snackBarTheme.backgroundColor, spec.surfaceVariant);
      expect(
        theme.snackBarTheme.contentTextStyle!.color,
        spec.onSurfaceVariant,
      );
    }
    expect(layouts, hasLength(7));
  });

  test(
    'imports reject invalid types, tokens, sizes, versions and oversized JSON',
    () {
      final spec = ThemeSpec.dark;
      final valid = spec.toJson();
      for (final change in <String, Object?>{
        'version': 2,
        'name': '  ',
        'fontFamily': 1,
        'fontSize': 29,
        'cornerRadius': -1,
        'ansi': List.filled(15, '#000000'),
        'colors': {...valid['colors']! as Map, 'surface': '#aab12z'},
        'layout': {...spec.layout.toJson(), 'terminalPadding': 25},
      }.entries) {
        expect(
          () => ThemeSpec.decode(
            jsonEncode({...valid, change.key: change.value}),
          ),
          throwsFormatException,
        );
      }
      for (final raw in [
        '[]',
        'null',
        '{',
        '${' ' * 65536}${spec.encode()}',
        jsonEncode({
          ...valid,
          'layout': {...spec.layout.toJson(), 'density': 'tiny'},
        }),
        jsonEncode({...valid, 'ansi': List.filled(16, false)}),
        spec.encode().replaceFirst('"fontSize":14.0', '"fontSize":1e999'),
      ]) {
        expect(() => ThemeSpec.decode(raw), throwsFormatException);
      }
    },
  );

  testWidgets(
    'a custom palette reaches dialog, popup menu and snackbar routes',
    (tester) async {
      const panel = Color(0xff223153);
      const notice = Color(0xff2b4351);
      final spec = ThemeSpec.dark.copyWith(
        colors: {
          ...ThemeSpec.dark.colors,
          ThemeColor.surface: panel,
          ThemeColor.surfaceVariant: notice,
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: derminalTheme(spec: spec),
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  TextButton(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (_) => const AlertDialog(title: Text('Modal')),
                    ),
                    child: const Text('Dialog'),
                  ),
                  PopupMenuButton<int>(
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 1, child: Text('Option')),
                    ],
                  ),
                  TextButton(
                    onPressed: () => ScaffoldMessenger.of(context)
                        .showSnackBar(const SnackBar(content: Text('Saved'))),
                    child: const Text('Notify'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      void expectFill(String text, Color color) {
        final surfaces = tester.widgetList<Material>(
          find.ancestor(of: find.text(text), matching: find.byType(Material)),
        );
        expect(surfaces.map((m) => m.color), contains(color));
      }

      await tester.tap(find.text('Dialog'));
      await tester.pumpAndSettle();
      expectFill('Modal', panel);
      Navigator.pop(tester.element(find.text('Modal')));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(PopupMenuButton<int>));
      await tester.pumpAndSettle();
      expectFill('Option', panel);
      await tester.tap(find.text('Option'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Notify'));
      await tester.pumpAndSettle();
      expectFill('Saved', notice);
    },
  );

  test('low-contrast text raises a WCAG AA warning', () {
    final spec = ThemeSpec.dark;
    expect(spec.contrastWarnings, isEmpty);
    expect(
      spec
          .copyWith(
            colors: {...spec.colors, ThemeColor.onSurface: spec.surface},
          )
          .contrastWarnings,
      contains(contains('Panel')),
    );
  });

  test('legacy settings migrate once; named themes survive restart and can be renamed and deleted', () async {
    final prefs = SharedPreferencesAsync();
    await prefs.setBool('dark', false);
    await prefs.setDouble('fontSize', 18);
    Future<AppState> start() async {
      final app = AppState(desktop: true, localHost: _Offline());
      addTearDown(app.dispose);
      await app.initialize();
      return app;
    }

    final app = await start();
    expect(app.themeSpec.name, 'DERMINAL Light');
    expect(app.fontSize, 18);
    await prefs.setBool('dark', true);
    final migrated = await start();
    expect(migrated.dark, isFalse);
    final copy = app.themeSpec.copyWith(name: 'Desk', cornerRadius: 7);
    app.saveCustomTheme(copy);
    await Future<void>.delayed(Duration.zero);
    final next = await start();
    expect(next.themeSpec.encode(), copy.encode());
    expect(next.customThemes.single.name, 'Desk');
    expect(() => next.saveCustomTheme(ThemeSpec.dark), throwsFormatException);
    next.saveCustomTheme(copy.copyWith(name: 'Studio'), replacing: 'Desk');
    expect(next.customThemes.single.name, 'Studio');
    next.deleteCustomTheme('Studio');
    expect(next.customThemes, isEmpty);
    expect(next.themeSpec.name, isNot('Studio'));
  });
}
