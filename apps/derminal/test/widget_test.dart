import 'package:derminal/app_state.dart';
import 'package:derminal/mobile.dart';
import 'package:derminal/protocol.dart';
import 'package:derminal/terminal_pane.dart';
import 'package:derminal/theme.dart';
import 'package:derminal/theme_editor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:xterm/xterm.dart';

void main() {
  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  testWidgets('theme editor at 320x640 previews edits and saves a named copy', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    final app = AppState(desktop: false);
    addTearDown(app.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: derminalTheme(spec: app.themeSpec),
        home: ThemeEditorPage(app: app),
      ),
    );
    Future<void> tap(String text) async {
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    expect(find.text('Sync theme across devices'), findsNothing);
    expect(find.text('Background'), findsOneWidget);
    await tap('Background');
    await tester.enterText(find.byType(TextField), 'wrong');
    await tester.pump();
    expect(find.textContaining('#RRGGBB'), findsOneWidget);
    await tester.enterText(
      find.byType(TextField),
      colorHex(app.themeSpec.onBackground),
    );
    await tester.pump();
    await tap('Done');
    expect(find.textContaining('WCAG AA'), findsOneWidget);
    expect(app.themeSpec.background, ThemeSpec.dark.background);
    await tap('ANSI');
    await tap('15');
    await tester.enterText(find.byType(TextField), '#13579B');
    await tester.pump();
    await tap('Done');
    await tap('Font');
    await tap('System');
    await tap('JetBrains Mono');
    await tap('Layout');
    await tap('Left');
    await tap('Right');
    await tester.ensureVisible(find.text('Terminal padding'));
    await tester.pumpAndSettle();
    await tap('Save');
    await tester.enterText(find.byType(TextField), 'Nord');
    await tap('Save and apply');
    expect(find.text('A theme already uses this name.'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Night shift');
    await tap('Save and apply');
    expect(app.customThemes.single.name, 'Night shift');
    expect(app.themeSpec.background, app.themeSpec.onBackground);
    expect(app.themeSpec.ansi.last, const Color(0xff13579b));
    expect(app.themeSpec.fontFamily, 'JetBrains Mono');
    expect(app.themeSpec.layout.sidebarSide, SidebarSide.right);
    expect(ThemeSpec.dark.ansi.last, isNot(app.themeSpec.ansi.last));
    expect(tester.takeException(), isNull);
  });

  testWidgets('theme editor exports and validates clipboard imports', (
    tester,
  ) async {
    final app = AppState(desktop: true);
    addTearDown(app.dispose);
    String? clipboard;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String;
      }
      if (call.method == 'Clipboard.getData') return {'text': clipboard};
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: derminalTheme(spec: app.themeSpec, desktop: true),
        home: ThemeEditorPage(app: app),
      ),
    );
    Future<void> action(String label) async {
      await tester.tap(find.byTooltip('Theme actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await action('Export to clipboard');
    expect(clipboard, app.themeSpec.encode());
    clipboard = '{';
    await action('Import from clipboard');
    expect(find.textContaining('The theme JSON is invalid.'), findsOneWidget);
    expect(app.customThemes, isEmpty);
    clipboard = ThemeSpec.light.copyWith(name: 'Imported').encode();
    await action('Import from clipboard');
    await tester.tap(find.text('Save and apply'));
    await tester.pumpAndSettle();
    expect(app.themeSpec.name, 'Imported');
    expect(app.dark, isFalse);
    await action('Duplicate');
    await tester.enterText(find.byType(TextField), 'Copy');
    await tester.tap(find.text('Save and apply'));
    await tester.pumpAndSettle();
    expect(app.customThemes, hasLength(2));
    await action('Rename');
    await tester.enterText(find.byType(TextField), 'Office');
    await tester.tap(find.text('Save and apply'));
    await tester.pumpAndSettle();
    expect(app.themeSpec.name, 'Office');
    await action('Delete');
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(app.customThemes.single.name, 'Imported');
    expect(tester.takeException(), isNull);
  });

  testWidgets('zero-output error explains the blank pane and offers Close', (
    tester,
  ) async {
    final app = AppState(desktop: true)..status = LinkStatus.online;
    final session = Session.fromJson({
      'sid': '00112233-4455-6677-8899-aabbccddeeff',
      'title': 'Project',
      'status': 'error',
      'offset': 0,
    });
    final handle = TerminalSession((_) {}, (_, _) {}, 1000, true);
    addTearDown(app.dispose);
    addTearDown(handle.controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: derminalTheme(dark: true, desktop: true),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 130,
              height: 230,
              child: TerminalPane(
                app: app,
                session: session,
                handle: handle,
                search: false,
                closeSearch: () {},
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.textContaining('No terminal output'), findsOneWidget);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Close session'))
          .onPressed,
      isNotNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('completed pane explains the exit without hiding output', (
    tester,
  ) async {
    final app = AppState(desktop: true)..status = LinkStatus.online;
    final session = Session.fromJson({
      'sid': '00112233-4455-6677-8899-aabbccddeeff',
      'claudeSessionId': '6ba7b811-9dad-11d1-80b4-00c04fd430c8',
      'cwd': r'C:\Project',
      'title': 'Project',
      'status': 'completed',
      'reason': 'Finished after the user quit Claude.',
      'exitCode': 0,
      'offset': 14,
    });
    final handle = TerminalSession((_) {}, (_, _) {}, 1000, true);
    handle.terminal.write('Process output');
    addTearDown(app.dispose);
    addTearDown(handle.controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: derminalTheme(dark: true, desktop: true),
        home: Scaffold(
          body: TerminalPane(
            app: app,
            session: session,
            handle: handle,
            search: false,
            closeSearch: () {},
          ),
        ),
      ),
    );
    expect(
      find.textContaining('Finished after the user quit Claude.'),
      findsOneWidget,
    );
    expect(find.textContaining('Exit code: 0'), findsOneWidget);
    expect(find.textContaining('No terminal output'), findsNothing);
    expect(
      tester
          .widget<TextButton>(
            find.widgetWithText(TextButton, 'Resume conversation'),
          )
          .onPressed,
      isNotNull,
    );
    final view = tester.widget<TerminalView>(find.byType(TerminalView));
    expect(view.readOnly, isTrue);
    expect(
      view.terminal.buffer.lines[0].getText(),
      startsWith('Process output'),
    );
  });

  testWidgets('terminal controls fit a narrow desktop split', (tester) async {
    final app = AppState(desktop: true)..status = LinkStatus.retrying;
    final session = Session.fromJson({
      'sid': 'session',
      'title': 'Narrow split',
      'status': 'working',
    });
    final handle = TerminalSession((_) {}, (_, _) {}, 1000, true);
    addTearDown(app.dispose);
    addTearDown(handle.controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: derminalTheme(dark: true, desktop: true),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 130,
              height: 230,
              child: TerminalPane(
                app: app,
                session: session,
                handle: handle,
                search: false,
                closeSearch: () {},
              ),
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('taking control resizes the terminal to the existing pane', (
    tester,
  ) async {
    final app = AppState(desktop: true)
      ..status = LinkStatus.online
      ..deviceId = 'local'
      ..connectionId = 'local-socket';
    (int, int)? sentSize;
    final handle = TerminalSession(
      (_) {},
      (cols, rows) => sentSize = (cols, rows),
      1000,
      true,
    )..setHostSize(20, 5);
    addTearDown(app.dispose);
    addTearDown(handle.controller.dispose);

    Widget pane(String controller) => MaterialApp(
      theme: derminalTheme(dark: true, desktop: true),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 400,
            height: 260,
            child: TerminalPane(
              app: app,
              session: Session.fromJson({
                'sid': '00112233-4455-6677-8899-aabbccddeeff',
                'status': 'running',
                'controller': controller,
                'controllerConnectionId': '$controller-socket',
                'cols': 20,
                'rows': 5,
                'offset': 0,
              }),
              handle: handle,
              search: false,
              closeSearch: () {},
              actions: const [SizedBox(height: 48)],
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(pane('6ba7b811-9dad-11d1-80b4-00c04fd430c8'));
    expect((handle.terminal.viewWidth, handle.terminal.viewHeight), (20, 5));
    expect(sentSize, isNull);

    await tester.pumpWidget(pane('local'));
    expect(sentSize, isNotNull);
    final (cols, rows) = sentSize!;
    expect(cols, greaterThan(20));
    expect(rows, greaterThan(5));
    expect((handle.terminal.viewWidth, handle.terminal.viewHeight), sentSize);
  });

  testWidgets(
    'phone terminal fits the viewer grid without scrolling sideways',
    (tester) async {
      final app = await _openPhone(tester);
      final view = tester.state<TerminalViewState>(find.byType(TerminalView));
      final render = view.renderTerminal;
      final grid = app.currentTerminal!.terminal;
      expect((grid.viewWidth, grid.viewHeight), (132, 30));
      const gutter = 6.0;
      expect(tester.getSize(find.byType(TerminalView)).width, 360 - 2 * gutter);
      expect(
        grid.viewWidth * render.cellSize.width,
        lessThanOrEqualTo(render.size.width),
      );
      expect(
        grid.viewWidth * render.cellSize.width,
        greaterThan(render.size.width - 4),
      );
      expect(
        view.globalCursorRect.left,
        closeTo(gutter + app.themeSpec.layout.terminalPadding, .01),
      );
      expect(app.sent('resize'), isEmpty);
    },
  );

  testWidgets(
    'phone terminal debounces resize to the laid-out controller grid',
    (tester) async {
      final app = await _openPhone(tester, controller: 'phone');
      expect(app.sent('resize'), isEmpty);

      (int, int) checkGrid(int count) {
        final messages = app.sent('resize');
        expect(messages, hasLength(count));
        final last = messages.last;
        final cols = last['cols']! as int;
        final rows = last['rows']! as int;
        final view = tester.state<TerminalViewState>(find.byType(TerminalView));
        final render = view.renderTerminal;
        final size = render.size;
        final cell = render.cellSize;
        expect(last['sid'], _phoneSid);
        expect(cols * cell.width, lessThanOrEqualTo(size.width));
        expect((cols + 1) * cell.width, greaterThan(size.width));
        expect(rows * cell.height, lessThanOrEqualTo(size.height));
        expect((rows + 1) * cell.height, greaterThan(size.height));
        expect(
          (view.widget.terminal.viewWidth, view.widget.terminal.viewHeight),
          (cols, rows),
        );
        return (cols, rows);
      }

      await tester.pump(const Duration(milliseconds: 200));
      final (cols, rows) = checkGrid(1);
      tester.view.viewInsets = const FakeViewPadding(bottom: 120);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pump();
      expect(app.sent('resize'), hasLength(1));
      await tester.pump(const Duration(milliseconds: 200));
      final (typingCols, typingRows) = checkGrid(2);
      expect(typingCols, cols);
      expect(typingRows, lessThan(rows));

      tester.view.resetViewInsets();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(checkGrid(3), (cols, rows));

      tester.view.physicalSize = const Size(700, 360);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      final (landscapeCols, landscapeRows) = checkGrid(4);
      expect(landscapeCols, greaterThan(cols));
      expect(landscapeRows, lessThan(rows));
    },
  );

  testWidgets(
    'phone terminal tap requests control before showing the keyboard',
    (tester) async {
      final app = await _openPhone(tester);
      final topLeft = tester.getTopLeft(find.byType(TerminalView));
      await tester.tapAt(topLeft + const Offset(24, 40));
      await tester.pump();
      expect(app.sent('take_control'), [
        {'sid': _phoneSid},
      ]);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(app.sent('input'), isEmpty);

      app.grantControl();
      await tester.pump();
      expect(tester.testTextInput.isVisible, isTrue);
      await tester.pump(const Duration(milliseconds: 300));
      expect(app.sent('resize'), hasLength(1));
    },
  );

  testWidgets('phone terminal delivers hardware keys in order after takeover', (
    tester,
  ) async {
    final app = await _openPhone(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    expect(app.sent('take_control'), isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'A');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB, character: 'b');
    expect(app.sent('take_control'), [
      {'sid': _phoneSid},
    ]);
    expect(app.sent('input'), isEmpty);

    app.grantControl();
    await tester.pump();
    expect(app.sent('input').map((fields) => fields['data']).join(), 'Ab');
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('takeover caps repeated keys at 4 KiB of UTF-8', (tester) async {
    final app = await _openPhone(tester);
    const key = LogicalKeyboardKey.keyE;
    await tester.sendKeyDownEvent(key, character: 'é');
    for (var i = 0; i < 2048; i++) {
      await tester.sendKeyRepeatEvent(key, character: 'é');
    }
    await tester.sendKeyUpEvent(key);
    expect(app.sent('take_control'), hasLength(1));
    expect(app.sent('input'), isEmpty);
    app.grantControl();
    await tester.pump();
    expect(app.sent('input').single['data'], 'é' * 2048);
  });

  testWidgets('unrelated alerts do not discard pending takeover input', (
    tester,
  ) async {
    final app = await _openPhone(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');
    app.alertSerial++;
    app.grantControl();
    await tester.pump();
    expect(app.sent('input').single['data'], 'a');
  });

  testWidgets('legacy hosts expire unconfirmed takeover input', (tester) async {
    final app = await _openPhone(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');
    await tester.pump(const Duration(seconds: 6));
    app.grantControl();
    await tester.pump();
    expect(app.sent('input'), isEmpty);
  });

  testWidgets('denied takeover never replays typing on a later grant', (
    tester,
  ) async {
    final app = await _openPhone(tester);
    app.preciseDenials = true;
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');
    app.denyControl();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB, character: 'b');
    app.grantControl();
    await tester.pump();
    expect(app.sent('take_control'), hasLength(2));
    expect(app.sent('input').single['data'], 'b');
  });

  testWidgets('leaving the phone pane between frames cancels queued input', (
    tester,
  ) async {
    final app = await _openPhone(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');
    app.goToSessions();
    app.select(_phoneSid);
    app.grantControl();
    await tester.pump();
    expect(app.sent('input'), isEmpty);
  });

  testWidgets('phone terminal does not take control on a read-only device', (
    tester,
  ) async {
    final app = await _openPhone(tester, readOnly: true);
    final topLeft = tester.getTopLeft(find.byType(TerminalView));
    await tester.tapAt(topLeft + const Offset(24, 40));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');
    expect(app.sent('take_control'), isEmpty);
    expect(app.sent('input'), isEmpty);
    expect(tester.testTextInput.isVisible, isFalse);
  });

  test('a different socket with the same device id does not own the lease', () {
    final app = _PhoneApp()
      ..status = LinkStatus.online
      ..deviceId = 'phone'
      ..connectionId = 'phone-socket';
    addTearDown(app.dispose);
    final session = Session.fromJson({
      'sid': _phoneSid,
      'status': 'running',
      'controller': 'phone',
      'controllerConnectionId': 'other-socket',
    });
    expect(app.controls(session), isFalse);
  });

  testWidgets(
    'phone terminal shortcut buttons send terminal escape sequences',
    (tester) async {
      final app = await _openPhone(tester, controller: 'phone');
      Finder arrow(String label, IconData icon) => find.descendant(
        of: _keyboardTooltip(label),
        matching: find.byIcon(icon),
      );
      final keys = [
        (find.text('Esc'), '\x1b'),
        (find.text('Tab'), '\t'),
        (find.text('Shift+Tab'), '\x1b[Z'),
        (find.text('Ctrl+C'), '\x03'),
        (arrow('Up arrow', Icons.arrow_upward), '\x1b[A'),
        (arrow('Down arrow', Icons.arrow_downward), '\x1b[B'),
        (arrow('Left arrow', Icons.arrow_back), '\x1b[D'),
        (arrow('Right arrow', Icons.arrow_forward), '\x1b[C'),
        (_keyboardTooltip('Enter'), '\r'),
      ];
      for (final (button, _) in keys) {
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pump();
      }
      expect(app.sent('input').map((fields) => fields['data']), [
        for (final (_, sequence) in keys) sequence,
      ]);
    },
  );

  testWidgets('one-shot Control applies once and a locked Control repeats', (
    tester,
  ) async {
    final app = await _openPhone(tester, controller: 'phone');
    await _tapKeyboard(tester, 'Control');
    expect(find.text('Control: one-shot'), findsOneWidget);
    await _tapKeyboard(tester, 'Up arrow');
    expect(find.text('Modifiers off'), findsOneWidget);
    await _tapKeyboard(tester, 'Up arrow');
    await _tapKeyboard(tester, 'Control');
    await _tapKeyboard(tester, 'Lock armed modifiers');
    expect(find.text('Control: locked'), findsOneWidget);
    await _tapKeyboard(tester, 'Up arrow');
    await _tapKeyboard(tester, 'Up arrow');
    expect(app.sent('input').map((fields) => fields['data']), [
      '\x1b[1;5A',
      '\x1b[A',
      '\x1b[1;5A',
      '\x1b[1;5A',
    ]);
  });

  testWidgets('hiding the keyboard releases long-press-locked modifiers', (
    tester,
  ) async {
    final app = await _openPhone(tester, controller: 'phone');
    final control = _keyboardTooltip('Control');
    await tester.ensureVisible(control);
    await tester.longPress(control);
    await tester.pump();
    expect(find.text('Control: locked'), findsOneWidget);
    await _tapKeyboard(tester, 'Hide terminal keyboard');
    await tester.pumpAndSettle(); // The keys remain mounted during the slide.
    expect(control, findsNothing);
    await _tapKeyboard(tester, 'Show terminal keyboard');
    await tester.pumpAndSettle();
    await _tapKeyboard(tester, 'Up arrow');
    expect(app.sent('input').single['data'], '\x1b[A');
  });

  testWidgets('losing keyboard-area focus releases modifiers', (tester) async {
    final app = await _openPhone(tester, controller: 'phone');
    await _tapKeyboard(tester, 'Control');
    await _tapKeyboard(tester, 'Compose text');
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.text('Send with Enter'))).pop();
    await tester.pumpAndSettle();
    await _tapKeyboard(tester, 'Up arrow');
    expect(app.sent('input').single['data'], '\x1b[A');
  });

  testWidgets('control moving to another socket clears locked modifiers', (
    tester,
  ) async {
    final app = await _openPhone(tester, controller: 'phone');
    await _tapKeyboard(tester, 'Control');
    await _tapKeyboard(tester, 'Lock armed modifiers');
    app.grantControl(connection: 'other-socket');
    await tester.pump();
    expect(_keyboardTooltip('Hide terminal keyboard'), findsNothing);
    expect(app.input(_phoneSid, 'a'), isFalse);
    app.grantControl();
    await tester.pump();
    await _tapKeyboard(tester, 'Up arrow');
    expect(app.sent('input').single['data'], '\x1b[A');
  });

  testWidgets('holding an arrow repeats the application cursor code until up', (
    tester,
  ) async {
    final app = await _openPhone(tester, controller: 'phone');
    app.currentTerminal!.terminal.write('\x1b[?1h');
    final up = _keyboardTooltip('Up arrow');
    await tester.ensureVisible(up);
    final hold = await tester.startGesture(tester.getCenter(up));
    await tester.pump(const Duration(milliseconds: 800));
    final inputs = app.sent('input').toList();
    expect(inputs, hasLength(greaterThan(2)));
    expect(inputs.map((fields) => fields['data']), everyElement('\x1bOA'));
    await hold.up();
    await tester.pump(const Duration(milliseconds: 250));
    expect(app.sent('input'), inputs);
  });

  testWidgets('full keyboard exposes named keys and disables Print Screen', (
    tester,
  ) async {
    final app = await _openPhone(tester, controller: 'phone');
    await _tapKeyboard(tester, 'Control');
    expect(
      tester
          .getSemantics(find.bySemanticsLabel('Control: one-shot'))
          .getSemanticsData()
          .flagsCollection
          .isLiveRegion,
      isTrue,
    );
    final control = tester.getSemantics(find.bySemanticsLabel('Control'));
    expect(control.getSemanticsData().flagsCollection.isButton, isTrue);
    expect(control.getSemanticsData().value, 'One-shot');
    await _tapKeyboard(tester, 'Expand terminal keyboard');
    await _tapKeyboard(tester, 'Navigation');
    final disabled = _keyboardTooltip(
      'Print Screen. Unavailable in a terminal. Remap this key in keyboard settings.',
    );
    await tester.ensureVisible(disabled);
    await tester.pump();
    final printScreen = find.bySemanticsLabel('Print Screen');
    expect(printScreen, findsOneWidget);
    final data = tester.getSemantics(printScreen).getSemanticsData();
    expect(data.flagsCollection.isButton, isTrue);
    expect(data.flagsCollection.isEnabled.toBoolOrNull(), isFalse);
    expect(data.hint, contains('Remap'));
    expect(tester.getSize(disabled).width, greaterThanOrEqualTo(48));
    expect(tester.getSize(disabled).height, greaterThanOrEqualTo(48));
    await tester.tap(disabled);
    expect(app.sent('input'), isEmpty);
  });

  testWidgets('keyboard settings persist remapping and reset to defaults', (
    tester,
  ) async {
    final app = await _openPhone(tester, controller: 'phone');
    await _tapKeyboard(tester, 'Terminal keyboard settings');
    await tester.pumpAndSettle();
    await _chooseKeyboardOption(tester, 'keyboard-size', '64 dp');
    final bindings = find.byType(ListView);
    await tester.scrollUntilVisible(
      _keyboardTooltip('Remap Escape'),
      120,
      scrollable: find
          .descendant(of: bindings, matching: find.byType(Scrollable))
          .first,
    );
    await _tapKeyboard(tester, 'Remap Escape');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send custom text'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'hello');
    await tester.tap(find.text('Apply remap'));
    await tester.pumpAndSettle();
    await _tapKeyboard(tester, 'Move Escape down');
    await _tapKeyboard(tester, 'Move Escape down');
    await _tapKeyboard(tester, 'Remove Tab');
    final addKey = find.text('Add key');
    await tester.ensureVisible(addKey);
    await tester.pump();
    await tester.tap(addKey);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add selected key'));
    await tester.pumpAndSettle();
    // The original and the appended key need not be mounted together.
    expect(find.text('Escape (custom text)'), findsOneWidget);
    await tester.drag(bindings, const Offset(0, -4000));
    await tester.pumpAndSettle();
    expect(find.text('Escape'), findsOneWidget);
    await tester.ensureVisible(find.byTooltip('Remove Escape').last);
    await tester.tap(find.byTooltip('Remove Escape').last);
    await tester.pump();
    await tester.tap(find.text('Save keyboard settings'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox());
    SharedPreferences.resetStatic();
    await _pumpPhone(tester, app);
    await tester.pumpAndSettle();
    expect(_keyboardTooltip('Tab'), findsNothing);
    final escape = _keyboardTooltip('Escape');
    expect(tester.getSize(escape).height, 64);
    expect(
      tester.getTopLeft(escape).dx,
      greaterThan(tester.getTopLeft(_keyboardTooltip('Shift plus Tab')).dx),
    );
    await _tapKeyboard(tester, 'Escape');
    expect(app.sent('input').last['data'], 'hello');

    await _tapKeyboard(tester, 'Terminal keyboard settings');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Restore defaults'));
    await tester.pump();
    await tester.tap(find.text('Save keyboard settings'));
    await tester.pumpAndSettle();
    expect(_keyboardTooltip('Tab'), findsOneWidget);
    expect(tester.getSize(escape).height, 48);
    await _tapKeyboard(tester, 'Escape');
    expect(app.sent('input').last['data'], '\x1b');
  });

  testWidgets(
    'Full PC uses layers, sticky modifiers and the configured BS byte',
    (tester) async {
      final app = await _openPhone(tester, controller: 'phone');
      await _tapKeyboard(tester, 'Terminal keyboard settings');
      await tester.pumpAndSettle();
      await _chooseKeyboardOption(tester, 'keyboard-preset', 'Full PC');
      await tester.tap(find.text('Sticky modifiers'));
      await tester.tap(find.text('Backspace sends BS'));
      await tester.tap(find.text('Repeat held keys'));
      await tester.tap(find.text('Save keyboard settings'));
      await tester.pumpAndSettle();
      expect(_keyboardTooltip('Control plus C'), findsNothing);
      await _tapKeyboard(tester, 'Shift');
      expect(find.text('Shift: locked'), findsOneWidget);
      await _tapKeyboard(tester, 'a');
      await _tapKeyboard(tester, 'a');
      await _tapKeyboard(tester, 'Shift');
      await _tapKeyboard(tester, 'Navigation');
      final backspace = _keyboardTooltip('Backspace');
      await tester.ensureVisible(backspace);
      final hold = await tester.startGesture(tester.getCenter(backspace));
      await tester.pump(const Duration(milliseconds: 800));
      await hold.up();
      await tester.pump();
      app.currentTerminal!.terminal.write('\x1b=');
      await _tapKeyboard(tester, 'Number pad');
      await _tapKeyboard(tester, 'Number pad 0');
      expect(app.sent('input').map((fields) => fields['data']), [
        'A',
        'A',
        '\x08',
        '\x1bOp',
      ]);
    },
  );

  testWidgets('corrupt keyboard preferences fall back to the Terminal preset', (
    tester,
  ) async {
    final app = await _openPhone(
      tester,
      controller: 'phone',
      preferences: {'terminalKeyboard': '{broken'},
    );
    await _tapKeyboard(tester, 'Escape');
    expect(app.sent('input').last['data'], '\x1b');
    expect(_keyboardTooltip('Expand terminal keyboard'), findsOneWidget);
  });

  testWidgets('phone terminal accepts IME Enter, backspace and a paste', (
    tester,
  ) async {
    final app = await _openPhone(tester, controller: 'phone');
    await tester.tap(find.byType(TerminalView));
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '  hello',
        selection: TextSelection.collapsed(offset: 7),
        composing: TextRange(start: 2, end: 7),
      ),
    );
    await tester.pump();
    expect(app.sent('input'), isEmpty);
    tester.testTextInput.enterText('  hello');
    await tester.testTextInput.receiveAction(TextInputAction.newline);
    tester.testTextInput.enterText('  \n');
    tester.testTextInput.enterText(' ');
    app.currentTerminal!.terminal.write('\x1b[?2004h');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') {
        return {'text': 'line one\nline two'};
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final paste = _keyboardTooltip('Paste');
    await tester.ensureVisible(paste);
    await tester.tap(paste);
    await tester.pump();
    expect(app.sent('input').map((fields) => fields['data']), [
      'hello',
      '\r',
      '\r',
      '\x7f',
      '\x1b[200~line one\nline two\x1b[201~',
    ]);
    await tester.pump(const Duration(milliseconds: 300));
  });

  testWidgets('unpaired phone offers scanning without a mock session list', (
    tester,
  ) async {
    final app = AppState(desktop: false)..status = LinkStatus.unpaired;
    addTearDown(app.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: derminalTheme(dark: true),
        home: MobileWorkspace(app: app),
      ),
    );
    expect(find.text('Scan QR code'), findsOneWidget);
    expect(find.text('New session'), findsNothing);
  });

  testWidgets(
    'retrying phone keeps the last sessions without allowing creation',
    (tester) async {
      final app = AppState(desktop: false)
        ..status = LinkStatus.retrying
        ..gotSessions = true;
      addTearDown(app.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: derminalTheme(dark: true),
          home: MobileWorkspace(app: app),
        ),
      );
      expect(find.text('Reconnect'), findsOneWidget);
      expect(find.text('Scan QR code'), findsNothing);
      expect(find.text('New session'), findsNothing);
    },
  );
}

const _phoneSid = '00112233-4455-6677-8899-aabbccddeeff';

Session _phoneSession(String controller, {String? connection}) =>
    Session.fromJson({
      'sid': _phoneSid,
      'title': 'Phone terminal',
      'status': 'running',
      'controller': controller,
      'controllerConnectionId': connection ?? '$controller-socket',
      'cols': 132,
      'rows': 30,
      'offset': 0,
    });

class _PhoneApp extends AppState {
  _PhoneApp() : super(desktop: false);

  final _messages = <({String type, Json fields})>[];

  @override
  void request(String type, [Json fields = const {}]) {
    _messages.add((type: type, fields: fields));
  }

  Iterable<Json> sent(String type) => _messages
      .where((entry) => entry.type == type)
      .map((entry) => entry.fields);

  bool preciseDenials = false;

  @override
  bool hostSupports(String cap) => cap == 'control_denied' && preciseDenials;

  void denyControl() {
    controlDenial = (
      sid: _phoneSid,
      id: sent('take_control').last['id'] as String,
    );
    alert = 'Control denied';
    alertSerial++;
    notifyListeners();
  }

  void grantControl({String? connection}) {
    sessions[_phoneSid] = _phoneSession('phone', connection: connection);
    notifyListeners();
  }
}

Future<_PhoneApp> _openPhone(
  WidgetTester tester, {
  String controller = 'pc',
  bool readOnly = false,
  Map<String, Object> preferences = const {},
}) async {
  SharedPreferences.setMockInitialValues(preferences);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 700);
  addTearDown(tester.view.reset);
  final app = _PhoneApp()
    ..status = LinkStatus.online
    ..deviceId = 'phone'
    ..connectionId = 'phone-socket'
    ..gotSessions = true
    ..readOnly = readOnly;
  app.sessions[_phoneSid] = _phoneSession(controller);
  app.select(_phoneSid);
  addTearDown(app.dispose);
  await _pumpPhone(tester, app);
  await tester.pump();
  return app;
}

Future<void> _pumpPhone(WidgetTester tester, _PhoneApp app) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: derminalTheme(dark: true),
      home: ListenableBuilder(
        listenable: app,
        builder: (context, _) => MobileWorkspace(app: app),
      ),
    ),
  );
}

// Unlike find.byTooltip, this also finds tooltips excluded from semantics.
Finder _keyboardTooltip(String message) => find.byWidgetPredicate(
  (widget) => widget is Tooltip && widget.message == message,
  description: 'Tooltip "$message"',
);

Future<void> _tapKeyboard(WidgetTester tester, String tooltip) async {
  final key = _keyboardTooltip(tooltip);
  await tester.ensureVisible(key);
  await tester.pump();
  await tester.tap(key);
  await tester.pump();
}

Future<void> _chooseKeyboardOption(
  WidgetTester tester,
  String field,
  String option,
) async {
  final dropdown = find.byKey(ValueKey(field));
  await tester.ensureVisible(dropdown);
  await tester.tap(dropdown);
  await tester.pumpAndSettle();
  await tester.tap(find.text(option).last);
  await tester.pumpAndSettle();
}
