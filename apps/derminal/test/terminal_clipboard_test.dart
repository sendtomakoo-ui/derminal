import 'dart:async';

import 'package:derminal/app_state.dart';
import 'package:derminal/protocol.dart';
import 'package:derminal/terminal_pane.dart';
import 'package:derminal/theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:xterm/xterm.dart';

const _windows = TargetPlatformVariant({TargetPlatform.windows});
const _c = LogicalKeyboardKey.keyC;
const _v = LogicalKeyboardKey.keyV;
const _insert = LogicalKeyboardKey.insert;

void main() {
  late _Clipboard clipboard;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    clipboard = _Clipboard();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      SystemChannels.platform,
      clipboard.handle,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
  });

  testWidgets(
    'mouse selection + Ctrl+C copies once; the next Ctrl+C interrupts',
    (tester) async {
      final app = await _open(tester);
      await _dragWord(tester);
      await _chord(tester, _c, repeat: true);
      expect(clipboard.copies, ['alpha']);
      expect(app.inputData, isEmpty);
      await _chord(tester, _c);
      expect(app.inputData, ['\x03']);
    },
    variant: _windows,
  );

  testWidgets('copy-only shortcuts never interrupt, even without a selection', (
    tester,
  ) async {
    final app = await _open(tester);
    for (final key in [_c, _insert]) {
      await _dragWord(tester);
      await _chord(tester, key, shift: key == _c);
      await _chord(tester, key, shift: key == _c);
    }
    expect(clipboard.copies, ['alpha', 'alpha']);
    expect(app.inputData, isEmpty);
  }, variant: _windows);

  testWidgets(
    'Ctrl+V, Ctrl+Shift+V and Shift+Insert paste once without Enter',
    (tester) async {
      final app = await _open(tester);
      clipboard.text = 'á漢字\r\nline 2\nline 3';
      await _chord(tester, _v, repeat: true);
      await _chord(tester, _v, shift: true);
      await _chord(tester, _insert, ctrl: false, shift: true);
      expect(app.inputData, List.filled(3, 'á漢字\rline 2\rline 3'));
      expect(clipboard.reads, 3);
    },
    variant: _windows,
  );

  testWidgets(
    'right click waits for Copy or Paste and preserves bracket framing',
    (tester) async {
      final app = await _open(tester);
      await _dragWord(tester);
      await _rightClick(tester);
      expect(clipboard.copies, isEmpty);
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();
      expect(clipboard.copies, ['alpha']);
      expect(app.inputData, isEmpty);
      app.currentTerminal!.terminal.write('\x1b[?2004h');
      clipboard.text = ' \x1b[200~é\r\n中\x1b[201~\n\x9b201~ ';
      await _rightClick(tester);
      expect(clipboard.reads, 0);
      await tester.tap(find.text('Paste'));
      await tester.pumpAndSettle();
      expect(app.inputData, ['\x1b[200~ é\n中\n \x1b[201~']);
    },
    variant: _windows,
  );

  testWidgets('context menu disables empty Copy, selects all and clears', (
    tester,
  ) async {
    final app = await _open(tester);
    await _rightClick(tester);
    await tester.tap(find.text('Copy'));
    await tester.pumpAndSettle();
    expect(clipboard.copies, isEmpty);
    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    await _rightClick(tester);
    await tester.tap(find.text('Clear selection'));
    await tester.pumpAndSettle();
    await _chord(tester, _c);
    expect(app.inputData, ['\x03']);
    await _rightClick(tester);
    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    await _chord(tester, _c);
    expect(clipboard.copies.single.trim(), 'alpha beta');
  }, variant: _windows);

  testWidgets(
    'Shift drag selects locally while normal TUI clicks still reach the host',
    (tester) async {
      final app = await _open(tester);
      app.currentTerminal!.terminal.write('\x1b[?1000h\x1b[?1006h');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await _dragWord(tester);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await _rightClick(tester);
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();
      expect(clipboard.copies, ['alpha']);
      expect(app.inputData, isEmpty);
      final click = await tester.startGesture(
        _cell(tester, 1),
        kind: PointerDeviceKind.mouse,
      );
      await click.up();
      await tester.pump(kDoubleTapTimeout);
      expect(app.inputData, hasLength(2));
      expect(app.inputData.first, startsWith('\x1b[<0;'));
    },
    variant: _windows,
  );

  testWidgets(
    'read-only desktop permits copying but never reads clipboard or types',
    (tester) async {
      final app = await _open(tester, readOnly: true);
      await _dragWord(tester);
      await _chord(tester, _c);
      expect(clipboard.copies, ['alpha']);
      await _chord(tester, _v);
      await _chord(tester, _c);
      await _rightClick(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyX, character: 'x');
      expect(app.inputData, isEmpty);
      expect(clipboard.reads, 0);
    },
    variant: _windows,
  );

  testWidgets('typing connects with the view ID the Windows engine requires', (
    tester,
  ) async {
    await _open(tester);
    expect(
      tester.testTextInput.setClientArgs?['viewId'],
      tester.view.viewId,
      reason: 'Windows drops all typed text when setClient has no view ID.',
    );
  }, variant: _windows);

  testWidgets('typing ahead of the platform reset sends each letter once', (
    tester,
  ) async {
    final app = await _open(tester);
    void engine(String text) => tester.testTextInput.updateEditingValue(
      TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      ),
    );
    // Windows keeps adding to its text until it handles our reset.
    engine('a');
    engine('ab');
    engine('abb');
    await tester.pump();
    // After the reset, the same letter is new input again.
    engine('b');
    await tester.pump();
    engine('b');
    await tester.pump();
    expect(app.inputData, ['a', 'b', 'b', 'b', 'b']);
  }, variant: _windows);

  testWidgets(
    'search owns its shortcuts, toolbar paste and copy return focus to terminal',
    (tester) async {
      final app = await _open(tester, search: true);
      final search = find.byType(TextField);
      await tester.tap(search);
      await tester.pump();
      clipboard.text = 'query';
      await _chord(tester, _v);
      expect(tester.widget<TextField>(search).controller!.text, 'query');
      expect(app.inputData, isEmpty);
      clipboard.text = 'command';
      await tester.tap(find.byTooltip('Paste'));
      await tester.pump();
      // Windows delivers printable keys through the focused text client.
      await tester.sendKeyEvent(LogicalKeyboardKey.keyX, character: 'x');
      tester.testTextInput.enterText('x');
      await tester.pump();
      await _dragWord(tester);
      await tester.tap(search);
      await tester.pump();
      await tester.tap(find.byTooltip('Copy selection'));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyY, character: 'y');
      tester.testTextInput.enterText('y');
      await tester.pump();
      expect(clipboard.copies, ['alpha']);
      expect(app.inputData, ['command', 'x', 'y']);
    },
    variant: _windows,
  );

  testWidgets(
    'composer field owns Ctrl+V and Ctrl+C until explicit Send with Enter',
    (tester) async {
      final app = await _open(tester, mobile: true);
      await tester.tap(find.byTooltip('Compose text'));
      await tester.pumpAndSettle();
      clipboard.text = 'draft';
      await _chord(tester, _v);
      expect(find.text('draft'), findsOneWidget);
      await _chord(tester, LogicalKeyboardKey.keyA);
      await _chord(tester, _c);
      expect(clipboard.copies, ['draft']);
      expect(app.inputData, isEmpty);
      await tester.tap(find.text('Send with Enter'));
      await tester.pumpAndSettle();
      expect(app.inputData, ['draft\r']);
    },
    variant: _windows,
  );

  testWidgets('composer keeps its draft across biometric lock and unlock', (
    tester,
  ) async {
    final app = await _open(tester, mobile: true);
    await tester.tap(find.byTooltip('Compose text'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'still here');
    app.useBiometrics = true;
    app.onBackground();
    await tester.pump();
    await tester.tap(find.text('Send with Enter'));
    expect(app.inputData, isEmpty);
    app.locked = false;
    app.control('local');
    await tester.pump();
    expect(find.text('still here'), findsOneWidget);
    await tester.tap(find.text('Send with Enter'));
    await tester.pumpAndSettle();
    expect(app.inputData, ['still here\r']);
  });

  testWidgets(
    'composer cannot send a draft after losing and regaining control',
    (tester) async {
      final app = await _open(tester, mobile: true);
      await tester.tap(find.byTooltip('Compose text'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'private draft');
      app.control('remote');
      app.control('local');
      await tester.pump();
      await tester.tap(find.text('Send with Enter'));
      await tester.pump();
      expect(app.inputData, isEmpty);
      expect(find.text('private draft'), findsOneWidget);
    },
  );

  testWidgets('paste without control explains why and never reads clipboard', (
    tester,
  ) async {
    final app = await _open(tester);
    app.control('remote');
    await tester.pump();
    await _chord(tester, _v);
    expect(find.textContaining('Take control to paste'), findsOneWidget);
    expect(clipboard.reads, 0);
    expect(app.inputData, isEmpty);
  }, variant: _windows);

  testWidgets('pending paste stays on its terminal after focus alone changes', (
    tester,
  ) async {
    final app = await _open(tester, search: true);
    clipboard.pending = Completer<String>();
    await tester.tap(find.byTooltip('Paste'));
    await tester.pump();
    await tester.tap(find.byType(TextField));
    await tester.pump();
    clipboard.pending!.complete('keep this');
    await tester.pump();
    expect(app.inputData, ['keep this']);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'Terminal search');
  }, variant: _windows);

  testWidgets(
    'pending clipboard reads cannot cross a session change or renewed lease',
    (tester) async {
      final app = await _open(tester);
      clipboard.pending = Completer<String>();
      await tester.tap(find.byTooltip('Paste'));
      await tester.pump();
      app.open('other');
      await tester.pump();
      clipboard.pending!.complete('old session');
      await tester.pump();
      clipboard.pending = Completer<String>();
      await _chord(tester, _v);
      app.control('remote');
      await tester.pump();
      app.control('local');
      await tester.pump();
      clipboard.pending!.complete('old lease');
      await tester.pump();
      clipboard.pending = Completer<String>();
      await _chord(tester, _v);
      app.control('remote');
      app.control('local');
      clipboard.pending!.complete('lease changed between frames');
      await tester.pump();
      expect(clipboard.reads, 3);
      expect(app.inputData, isEmpty);
    },
    variant: _windows,
  );

  testWidgets('clipboard read cannot cross a biometric lock and unlock', (
    tester,
  ) async {
    final app = await _open(tester, mobile: true);
    clipboard.pending = Completer<String>();
    await _press(tester, 'Paste');
    expect(clipboard.reads, 1);
    app.useBiometrics = true;
    app.onBackground();
    app.locked = false;
    app.control('local');
    clipboard.pending!.complete('before lock');
    await tester.pump();
    expect(app.inputData, isEmpty);
  });

  testWidgets('clipboard failures leave selected text available for retry', (
    tester,
  ) async {
    final app = await _open(tester);
    clipboard.fail = true;
    await _dragWord(tester);
    await _chord(tester, _c, shift: true);
    expect(find.byType(SnackBar), findsOneWidget);
    await _chord(tester, _v);
    clipboard.fail = false;
    await _chord(tester, _c);
    expect(clipboard.copies, ['alpha']);
    expect(app.inputData, isEmpty);
  }, variant: _windows);

  testWidgets('oversize UTF-8 including brackets is rejected as one input', (
    tester,
  ) async {
    final app = await _open(tester);
    app.currentTerminal!.terminal.write('\x1b[?2004h');
    clipboard.text = 'é' * 32763;
    await _chord(tester, _v);
    expect(app.inputData, isEmpty);
    expect(app.alert, contains('64 KiB'));
    clipboard.text = 'é' * 32762;
    await _chord(tester, _v);
    expect(app.inputData.single, '\x1b[200~${clipboard.text}\x1b[201~');
  }, variant: _windows);

  testWidgets('phone toolbar clears the selected row with terminal padding', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    await _open(
      tester,
      mobile: true,
      spec: ThemeSpec.dark.copyWith(
        layout: const LayoutSpec(terminalPadding: 24),
      ),
    );
    final point = _cell(tester, 1);
    await tester.longPressAt(point);
    await tester.pumpAndSettle();
    final render = tester
        .state<TerminalViewState>(find.byType(TerminalView))
        .renderTerminal;
    final toolbar = find.widgetWithText(TextButton, 'Copy');
    expect(
      tester.getTopLeft(toolbar).dy,
      greaterThanOrEqualTo(point.dy + render.lineHeight / 2),
    );
  });

  testWidgets('phone selection toolbar selects all, copies and pastes', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    final app = await _open(tester, mobile: true);
    await tester.longPressAt(_cell(tester, 1));
    await tester.pumpAndSettle();
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Paste'), findsOneWidget);
    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy'));
    await tester.pumpAndSettle();
    expect(clipboard.copies.single.trim(), 'alpha beta');
    expect(find.text('Select all'), findsNothing);
    await tester.longPressAt(_cell(tester, 1));
    await tester.pumpAndSettle();
    clipboard.text = 'insert';
    await tester.tap(find.text('Paste'));
    await tester.pump();
    expect(app.inputData, ['insert']);
  });

  testWidgets(
    'phone long-press copies via Ctrl+C and full keyboard Ctrl+V pastes',
    (tester) async {
      final app = await _open(tester, mobile: true);
      await tester.longPressAt(_cell(tester, 1));
      await tester.pump();
      await _press(tester, 'Control plus C');
      expect(clipboard.copies, ['alpha']);
      expect(app.inputData, isEmpty);
      await _press(tester, 'Expand terminal keyboard');
      await _press(tester, 'Control');
      await _press(tester, 'v');
      await _press(tester, 'c');
      expect(app.inputData, ['alpha', 'c']);
    },
  );

  testWidgets(
    'phone IME multiline inserts use safe paste, including replacement edits',
    (tester) async {
      final app = await _open(tester, mobile: true);
      await tester.tap(find.byType(TerminalView));
      await tester.pump();
      app.currentTerminal!.terminal.write('\x1b[?2004h');
      tester.testTextInput.enterText('  é\r\n漢\x1b[201~');
      tester.testTextInput.enterText('abc\nxyz');
      tester.testTextInput.enterText('  z');
      await tester.pump(kDoubleTapTimeout);
      expect(app.inputData, [
        '\x1b[200~é\n漢\x1b[201~',
        '\x1b[200~abc\nxyz\x1b[201~',
        'z',
      ]);
    },
  );

  testWidgets(
    'read-only phone long-press copies without opening an IME or requesting control',
    (tester) async {
      final app = await _open(tester, mobile: true, readOnly: true);
      await tester.longPressAt(_cell(tester, 1));
      await tester.pump();
      await _press(tester, 'Copy selection');
      await _chord(tester, _v);
      expect(clipboard.copies, ['alpha']);
      expect(clipboard.reads, 0);
      expect(app.inputData, isEmpty);
      expect(app.takeovers, 0);
      expect(tester.testTextInput.isVisible, isFalse);
    },
  );
}

class _Clipboard {
  String text = 'sample';
  final copies = <String>[];
  int reads = 0;
  bool fail = false;
  Completer<String>? pending;

  Future<Object?> handle(MethodCall call) async {
    if (fail && call.method.startsWith('Clipboard.')) {
      throw PlatformException(code: 'unavailable');
    }
    switch (call.method) {
      case 'Clipboard.setData':
        text = call.arguments['text'] as String;
        copies.add(text);
      case 'Clipboard.getData':
        reads++;
        return {'text': await pending?.future ?? text};
    }
    return null;
  }
}

class _App extends AppState {
  _App({required super.desktop});
  final inputData = <String>[];
  int takeovers = 0;

  @override
  void request(String type, [Json fields = const {}]) {
    if (type == 'input') inputData.add(fields['data'] as String);
    if (type == 'take_control') takeovers++;
  }

  void open(String sid) {
    sessions[sid] = _session(sid, 'local');
    select(sid);
  }

  void control(String socket) {
    sessions[selected!] = _session(selected!, socket);
    notifyListeners();
  }

  Session _session(String sid, String socket) => Session.fromJson({
    'sid': sid,
    'status': 'running',
    'controller': 'device',
    'controllerConnectionId': socket,
  });
}

Future<_App> _open(
  WidgetTester tester, {
  bool readOnly = false,
  bool mobile = false,
  bool search = false,
  ThemeSpec? spec,
}) async {
  final app = _App(desktop: !mobile)
    ..status = LinkStatus.online
    ..gotSessions = true
    ..connectionId = 'local'
    ..readOnly = readOnly
    ..open('first');
  addTearDown(app.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: derminalTheme(spec: spec, desktop: !mobile),
      home: Scaffold(
        body: ListenableBuilder(
          listenable: app,
          builder: (context, _) => TerminalPane(
            app: app,
            session: app.current!,
            handle: app.currentTerminal!,
            search: search,
            closeSearch: () {},
            mobile: mobile,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  app.currentTerminal!.terminal.write('alpha beta');
  await tester.pump();
  return app;
}

Offset _cell(WidgetTester tester, int x) {
  final render = tester
      .state<TerminalViewState>(find.byType(TerminalView))
      .renderTerminal;
  return render.localToGlobal(
    render.getOffset(CellOffset(x, 0)) + render.cellSize.center(Offset.zero),
  );
}

Future<void> _dragWord(WidgetTester tester) async {
  final drag = await tester.startGesture(
    _cell(tester, 0),
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump(const Duration(milliseconds: 150));
  await drag.moveTo(_cell(tester, 2));
  await drag.moveTo(_cell(tester, 4));
  await drag.up();
  await tester.pump();
}

Future<void> _rightClick(WidgetTester tester) async {
  final click = await tester.startGesture(
    _cell(tester, 2),
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryButton,
  );
  await click.up();
  await tester.pumpAndSettle();
}

Future<void> _chord(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool ctrl = true,
  bool shift = false,
  bool repeat = false,
}) async {
  if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyDownEvent(key);
  if (repeat) await tester.sendKeyRepeatEvent(key);
  await tester.sendKeyUpEvent(key);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

Future<void> _press(WidgetTester tester, String name) async {
  final button = find.byWidgetPredicate(
    (widget) => widget is Tooltip && widget.message == name,
  );
  await tester.ensureVisible(button);
  await tester.pump();
  await tester.tap(button);
  await tester.pump();
}
