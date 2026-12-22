import 'dart:io';

import 'package:derminal/app_state.dart';
import 'package:derminal/protocol.dart';
import 'package:derminal/session_tools.dart';
import 'package:derminal/terminal_pane.dart';
import 'package:derminal/theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:xterm/xterm.dart';

const _windows = TargetPlatformVariant({TargetPlatform.windows});

class _App extends AppState {
  _App({required super.desktop});
  final inputData = <String>[];

  @override
  void request(String type, [Json fields = const {}]) {
    if (type == 'input') inputData.add(fields['data'] as String);
  }

  void control(String socket) {
    sessions['first'] = Session.fromJson({
      'sid': 'first',
      'status': 'running',
      'controller': 'device',
      'controllerConnectionId': socket,
    });
    notifyListeners();
  }
}

Future<_App> _open(
  WidgetTester tester, {
  bool mobile = false,
  bool search = false,
}) async {
  SharedPreferences.setMockInitialValues({});
  SharedPreferencesAsyncPlatform.instance =
      InMemorySharedPreferencesAsync.empty();
  final app = _App(desktop: !mobile)
    ..status = LinkStatus.online
    ..gotSessions = true
    ..connectionId = 'local'
    ..control('local')
    ..select('first');
  addTearDown(app.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: derminalTheme(desktop: !mobile),
      home: Scaffold(
        body: ListenableBuilder(
          listenable: app,
          builder: (_, _) => TerminalPane(
            app: app,
            session: app.current!,
            handle: app.currentTerminal!,
            search: search,
            closeSearch: () {},
            mobile: mobile,
            actions: [
              if (!mobile) SessionActions(app: app, session: app.current!),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return app;
}

Future<void> _chord(
  WidgetTester tester,
  LogicalKeyboardKey key,
  List<LogicalKeyboardKey> modifiers,
) async {
  for (final modifier in modifiers) {
    await tester.sendKeyDownEvent(modifier);
  }
  await tester.sendKeyEvent(key);
  for (final modifier in modifiers.reversed) {
    await tester.sendKeyUpEvent(modifier);
  }
  await tester.pump();
}

void main() {
  testWidgets(
    'search publishes and stays visible while output arrives every 50 ms',
    (tester) async {
      final app = await _open(tester, search: true);
      final handle = app.currentTerminal!;
      handle.terminal.write('needle');
      await tester.enterText(find.byType(TextField), 'needle');
      for (var i = 1; i <= 60; i++) {
        handle.terminal.write(i == 20 ? '\r\nneedle' : '\r\ntick $i');
        await tester.pump(const Duration(milliseconds: 50));
        if (i >= 14) {
          expect(handle.controller.highlights, hasLength(1));
          expect(find.text('0'), findsNothing);
          if (i < 20) expect(find.text('1/1'), findsOneWidget);
          if (i >= 34) expect(find.text('1/2'), findsOneWidget);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('search refresh keeps an older hit and the user scroll offset', (
    tester,
  ) async {
    final app = await _open(tester, search: true);
    final handle = app.currentTerminal!;
    handle.terminal.write('${'row\r\n' * 50}needle\r\n${'row\r\n' * 80}needle');
    await tester.enterText(find.byType(TextField), 'needle');
    await tester.pump(const Duration(milliseconds: 170));
    await tester.tap(find.byTooltip('Previous match'));
    await tester.pump();
    expect(find.text('1/2'), findsOneWidget);
    final before = handle.controller.highlights.single.range;
    final scroll = tester
        .widget<TerminalView>(find.byType(TerminalView))
        .scrollController!;
    scroll.jumpTo(scroll.offset - 25);
    final offset = scroll.offset;
    handle.terminal.write('\r\nneedle');
    await tester.pump(const Duration(milliseconds: 550));
    expect(find.text('1/3'), findsOneWidget);
    expect(handle.controller.highlights.single.range, before);
    expect(scroll.offset, offset);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('search follows rows trimmed during and between 10k scans', (
    tester,
  ) async {
    final app = await _open(tester, search: true);
    final handle = app.currentTerminal!;
    final terminal = handle.terminal;
    final line = '${'x' * (terminal.viewWidth - 1)}\r\n';
    terminal.write(
      'needle\r\n${line * 1999}needle\r\n${line * 4999}needle\r\n${line * 2998}last',
    );
    expect(terminal.buffer.lines.length, 10000);
    await tester.enterText(find.byType(TextField), 'needle');
    await tester.pump(const Duration(milliseconds: 140));
    for (var frame = 0; frame < 100 && !tester.any(find.text('2/2')); frame++) {
      terminal.write('\r\nframe $frame');
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.text('2/2'), findsOneWidget);
    for (final direction in ['Previous match', 'Next match']) {
      terminal.write('\r\ntrim again');
      await tester.tap(find.byTooltip(direction));
      await tester.pump();
      final range = handle.controller.highlights.single.range!;
      expect(terminal.buffer.getText(range), 'needle');
      expect(
        range.begin.y,
        direction == 'Previous match' ? lessThan(3000) : greaterThan(6000),
      );
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('search keeps its hit when a burst trims the row being scanned', (
    tester,
  ) async {
    final app = await _open(tester, search: true);
    final handle = app.currentTerminal!;
    final terminal = handle.terminal;
    final line = '${'x' * (terminal.viewWidth - 1)}\r\n';
    terminal.write('${line * 8000}needle\r\n${line * 1998}last');
    await tester.enterText(find.byType(TextField), 'needle');
    await tester.pump(const Duration(milliseconds: 140));
    for (var frame = 0; frame < 100 && !tester.any(find.text('1/1')); frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    terminal.write('\r\nmore');
    await tester.pump(const Duration(milliseconds: 500));
    terminal.write('\r\n${line * 6000}');
    for (var frame = 0; frame < 25; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.text('1/1'), findsOneWidget);
      expect(handle.controller.highlights, hasLength(1));
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('search refreshes on new and overwritten output', (tester) async {
    final app = await _open(tester, search: true);
    final handle = app.currentTerminal!;
    handle.terminal.write('one');
    await tester.enterText(find.byType(TextField), 'one');
    await tester.pump(const Duration(milliseconds: 170));
    expect(find.text('1/1'), findsOneWidget);
    handle.terminal.write('\r\nONE');
    await tester.pump(const Duration(milliseconds: 510));
    expect(find.text('1/2'), findsOneWidget);
    handle.terminal.write('\x1b[2J');
    await tester.pump(const Duration(milliseconds: 510));
    expect(handle.controller.highlights, isEmpty);
    expect(find.text('0'), findsOneWidget);
  });

  testWidgets(
    'search crosses soft wraps but not newlines and highlights cells',
    (tester) async {
      final app = await _open(tester, search: true);
      final handle = app.currentTerminal!;
      final width = handle.terminal.viewWidth;
      handle.terminal.write('${'x' * (width - 2)}ab界\x1b[2Cc\r\nab\r\n界  c');
      await tester.enterText(find.byType(TextField), 'ab界  c');
      await tester.pump(const Duration(milliseconds: 170));
      expect(find.text('1/1'), findsOneWidget);
      final range = handle.controller.highlights.single.range!;
      expect(range.begin, CellOffset(width - 2, 0));
      expect(range.end, const CellOffset(5, 1));
      expect(handle.terminal.buffer.getText(range), 'ab界  c');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('search yields between frames with 10,000 populated rows', (
    tester,
  ) async {
    final app = await _open(tester, search: true);
    final terminal = app.currentTerminal!.terminal;
    final line = '${'x' * (terminal.viewWidth - 1)}\r\n';
    terminal.write('${line * 9999}last needle');
    await tester.pump();
    expect(terminal.buffer.lines.length, 10000);
    await tester.enterText(find.byType(TextField), 'needle');
    await tester.pump();
    final watch = Stopwatch()..start();
    await tester.pump(const Duration(milliseconds: 140));
    final first = watch.elapsedMicroseconds;
    var longest = first;
    var frames = 1;
    while (!tester.any(find.text('1/1')) && frames < 100) {
      final start = watch.elapsedMicroseconds;
      await tester.pump(const Duration(milliseconds: 16));
      final elapsed = watch.elapsedMicroseconds - start;
      if (elapsed > longest) longest = elapsed;
      frames++;
    }
    watch.stop();
    debugPrint(
      '10k search: first ${first}us, longest ${longest}us, $frames pumps, total ${watch.elapsedMicroseconds}us',
    );
    expect(find.text('1/1'), findsOneWidget);
    expect(frames, greaterThan(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Ctrl+A sends SOH instead of selecting terminal output', (
    tester,
  ) async {
    final app = await _open(tester);
    app.currentTerminal!.terminal.write('content');
    await _chord(tester, LogicalKeyboardKey.keyA, [
      LogicalKeyboardKey.controlLeft,
    ]);
    expect(app.inputData, ['\x01']);
    expect(app.currentTerminal!.controller.selection, isNull);
  }, variant: _windows);

  testWidgets('only Shift+Enter and Alt+Enter insert an escaped newline', (
    tester,
  ) async {
    final app = await _open(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _chord(tester, LogicalKeyboardKey.enter, [
      LogicalKeyboardKey.shiftLeft,
    ]);
    await _chord(tester, LogicalKeyboardKey.enter, [
      LogicalKeyboardKey.altLeft,
    ]);
    expect(app.inputData, ['\r', '\x1b\r', '\x1b\r']);
  }, variant: _windows);

  testWidgets('Alt letters use lowercase except with Shift', (tester) async {
    final app = await _open(tester);
    await _chord(tester, LogicalKeyboardKey.keyB, [LogicalKeyboardKey.altLeft]);
    await _chord(tester, LogicalKeyboardKey.keyB, [
      LogicalKeyboardKey.altLeft,
      LogicalKeyboardKey.shiftLeft,
    ]);
    expect(app.inputData, ['\x1bb', '\x1bB']);
  }, variant: _windows);

  testWidgets(
    'Windows commits text once, not on hardware key and again on IME commit',
    (tester) async {
      final app = await _open(tester);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyX, character: 'x');
      expect(app.inputData, isEmpty);
      tester.testTextInput.enterText('x');
      await tester.pump();
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'ni',
          composing: TextRange(start: 0, end: 2),
        ),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(app.inputData, ['x']);
      tester.testTextInput.enterText('你');
      await tester.pump();
      tester.testTextInput.enterText('\u{1f642}');
      await tester.pump();
      tester.testTextInput.enterText('voice input');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(app.inputData, ['x', '你', '\u{1f642}', 'voice input', '\r']);
    },
    variant: _windows,
  );

  testWidgets('empty clipboard gives a notice and sends nothing', (
    tester,
  ) async {
    final app = await _open(tester);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.tap(find.byTooltip('Paste'));
    await tester.pumpAndSettle();
    expect(find.text('Clipboard is empty.'), findsOneWidget);
    expect(app.inputData, isEmpty);
  }, variant: _windows);

  testWidgets('composer keeps a failed draft and explains a control change', (
    tester,
  ) async {
    final app = await _open(tester, mobile: true);
    await tester.tap(find.byTooltip('Compose text'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'unsent draft');
    app.control('other');
    await tester.pump();
    await tester.tap(find.text('Send with Enter'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Session control changed'), findsOneWidget);
    expect(find.text('unsent draft'), findsOneWidget);
    expect(app.inputData, isEmpty);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    app.control('local');
    await tester.pump();
    await tester.tap(find.byTooltip('Compose text'));
    await tester.pumpAndSettle();
    expect(find.text('unsent draft'), findsOneWidget);
    await tester.tap(find.text('Send with Enter'));
    await tester.pumpAndSettle();
    expect(app.inputData, ['unsent draft\r']);
  });

  testWidgets('composer shows input rejection without dropping the draft', (
    tester,
  ) async {
    final app = await _open(tester, mobile: true);
    await tester.tap(find.byTooltip('Compose text'));
    await tester.pumpAndSettle();
    final draft = '字' * 22000;
    await tester.enterText(find.byType(TextField), draft);
    await tester.tap(find.text('Send with Enter'));
    await tester.pumpAndSettle();
    expect(find.textContaining('64 KiB'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text.length,
      draft.length,
    );
    expect(app.inputData, isEmpty);
  });

  test('copy and export preserve cursor gaps but not wide-character fillers or trailing cells', () {
    final terminal = Terminal()..write('a\x1b[10Cb界c  ');
    const expected = 'a          b界c  ';
    expect(terminal.buffer.getText().split('\n').first, expected);
    expect(
      terminal.buffer.getText(
        BufferRangeLine(const CellOffset(0, 0), const CellOffset(15, 0)),
      ),
      expected.trimRight(),
    );
    expect(terminal.buffer.lines[0].getText(13, 15), 'c');
  });

  testWidgets(
    'save output includes history before a clearly separated alternate screen',
    (tester) async {
      final app = await _open(tester);
      app.currentTerminal!.terminal.write(
        'history\r\nmain\x1b[?1049hfull screen',
      );
      final dir = Directory('.dart_tool').createTempSync('terminal-save-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final output = File('${dir.path}/output.txt');
      const channel = MethodChannel('plugins.flutter.io/file_selector');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => output.path);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.tap(find.byTooltip('Session actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save output to file…'));
      await tester.pumpAndSettle();
      final saved = find.text('DERMINAL saved output.');
      for (var i = 0; i < 200 && !tester.any(saved); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(saved, findsOneWidget);
      expect(
        output.readAsStringSync(),
        stringContainsInOrder([
          'history',
          'main',
          '--- Alternate screen ---',
          'full screen',
        ]),
      );
    },
    variant: _windows,
  );
}
