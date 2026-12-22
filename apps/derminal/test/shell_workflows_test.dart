import 'dart:io';

import 'package:derminal/app_state.dart';
import 'package:derminal/desktop.dart';
import 'package:derminal/mobile.dart';
import 'package:derminal/protocol.dart';
import 'package:derminal/session_tools.dart';
import 'package:derminal/terminal_pane.dart';
import 'package:derminal/theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:xterm/xterm.dart';

const _first = '00112233-4455-6677-8899-aabbccddeeff';
const _second = '11112233-4455-6677-8899-aabbccddeeff';
const _folder = r'C:\Projects';

class _ShellApp extends AppState {
  _ShellApp({required super.desktop}) {
    status = LinkStatus.online;
    gotSessions = true;
    deviceId = desktop ? 'local' : 'phone';
    connectionId = 'current';
  }

  final capabilities = <String>{};

  @override
  bool hostSupports(String cap) => capabilities.contains(cap);

  final messages = <Json>[];
  int retries = 0;

  @override
  void retryNow() => retries++;

  @override
  void request(String type, [Json fields = const {}]) {
    if (online) messages.add({'t': type, ...fields});
  }

  Iterable<Json> sent(String type) => messages.where((m) => m['t'] == type);

  void update() => notifyListeners();

  void add(
    String sid, {
    String status = 'running',
    String socket = 'current',
    String kind = 'managed',
    String activity = 'unknown',
  }) {
    sessions[sid] = Session.fromJson({
      'sid': sid,
      'kind': kind,
      'activity': activity,
      'claudeSessionId': sid,
      'title': sid == _first ? 'First' : 'Second',
      'status': status,
      'cwd': _folder,
      'controller': deviceId,
      'controllerConnectionId': socket,
    });
  }
}

Future<void> _mount(
  WidgetTester tester,
  _ShellApp app, {
  ThemeSpec? spec,
  Size? size,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize =
      size ?? (app.desktop ? const Size(760, 460) : const Size(320, 620));
  addTearDown(tester.view.reset);
  addTearDown(app.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: derminalTheme(spec: spec, desktop: app.desktop),
      home: ListenableBuilder(
        listenable: app,
        builder: (context, child) => app.desktop
            ? DesktopWorkspace(app: app)
            : MobileWorkspace(app: app),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _shortcut(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool shift = false,
}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
  await tester.pump();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  for (final desktop in [true, false]) {
    final platform = desktop ? 'desktop' : 'phone';
    testWidgets('$platform offers PowerShell + Claude first without a folder', (
      tester,
    ) async {
      final app = _ShellApp(desktop: desktop);
      app.capabilities.add('powershell_claude');
      await _mount(tester, app);
      if (desktop) {
        await _shortcut(tester, LogicalKeyboardKey.keyT);
      } else {
        await tester.tap(find.text('New session'));
      }
      await tester.pumpAndSettle();
      final shell = find.text('PowerShell + Claude');
      expect(
        tester.getTopLeft(shell).dy,
        lessThan(tester.getTopLeft(find.text('Claude in folder…')).dy),
      );
      expect(find.text('Resume conversation…'), findsOneWidget);
      expect(find.text('PowerShell'), findsNothing);
      if (desktop) {
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        await tester.tap(shell);
      }
      await tester.pumpAndSettle();
      final request = app.sent('create').single;
      expect(request['mode'], 'powershellClaude');
      expect(request.containsKey('cwd'), isFalse);
    });

    testWidgets('$platform updates session activity and gated account status', (
      tester,
    ) async {
      final app = _ShellApp(desktop: desktop)
        ..add(_first, kind: 'powershell', activity: 'claude')
        ..select(_first, openOnMobile: false);
      await _mount(tester, app);
      expect(find.text('Claude sign-in status unknown'), findsNothing);
      expect(find.text('PS · Claude'), findsNothing);
      app.capabilities.addAll(['session_activity', 'claude_account']);
      app.update();
      await tester.pump();
      expect(find.text('Claude sign-in status unknown'), findsOneWidget);
      expect(find.text('PS · Claude'), findsNWidgets(desktop ? 3 : 1));
      app
        ..claudeAccount = const ClaudeAccount(
          ClaudeAccountState.loggedIn,
          ClaudeAccountMethod.apiKey,
        )
        ..add(_first, kind: 'powershell', activity: 'powershell')
        ..update();
      await tester.pump();
      expect(find.text('Signed in to Claude with an API key'), findsOneWidget);
      expect(find.text('PS · PowerShell'), findsNWidgets(desktop ? 3 : 1));
      app
        ..claudeAccount = const ClaudeAccount(ClaudeAccountState.loggedOut)
        ..update();
      await tester.pump();
      expect(find.text('Signed out of Claude'), findsOneWidget);
      if (desktop) {
        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();
      }
      expect(find.textContaining('/login'), findsOneWidget);
      if (!desktop) {
        await tester.tap(find.text('First'));
        await tester
            .pumpAndSettle(); // Both pages show the badge during the slide.
        expect(find.text('PS · PowerShell'), findsOneWidget);
      }
    });

    for (final spec in ThemeSpec.builtIns) {
      testWidgets('$platform fits ${spec.name} and applies its layout', (
        tester,
      ) async {
        final app = _ShellApp(desktop: desktop)
          ..add(_first, kind: 'resumed', activity: 'claude')
          ..select(_first, openOnMobile: false);
        app.capabilities.addAll(['session_activity', 'claude_account']);
        await _mount(
          tester,
          app,
          spec: spec,
          size: desktop ? const Size(1024, 660) : const Size(320, 640),
        );
        expect(tester.takeException(), isNull);
        if (desktop) {
          expect(
            tester.getCenter(find.byType(SessionList)).dx > 512,
            spec.layout.sidebarSide == SidebarSide.right,
          );
        } else {
          await tester.tap(find.text('First'));
          await tester.pumpAndSettle();
        }
        final view = tester.widget<TerminalView>(find.byType(TerminalView));
        expect(view.padding, EdgeInsets.all(spec.layout.terminalPadding));
        expect(
          view.textStyle.fontFamily,
          DerminalTheme.of(tester.element(find.byType(TerminalView)))
              .terminalStyle
              .fontFamily,
        );
        expect(find.text('Resumed · Claude'), findsWidgets);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('workspace: phone combines search, lifecycle and activity', (
    tester,
  ) async {
    final app = _ShellApp(desktop: false)
      ..add(_first, status: 'approval', kind: 'powershell', activity: 'claude');
    app.sessions[_second] = Session.fromJson({
      'sid': _second,
      'title': 'Second',
      'status': 'stopped',
      'group': 'Shipping',
      'cwd': 'D:/Depot',
      'activity': 'powershell',
    });
    await _mount(tester, app, size: const Size(320, 640));
    final field = find.widgetWithText(TextField, 'Search sessions');
    expect(field, findsOneWidget);
    Finder chip(String label) => find.widgetWithText(FilterChip, label);
    expect(chip('Claude'), findsNothing);
    app.capabilities.add('session_activity');
    app.update();
    await tester.pump();
    for (final value in ['seconD', 'DEPOT', 'shipping']) {
      await tester.enterText(field, value);
      await tester.pump();
      expect(find.text('First'), findsNothing);
      expect(find.text('Second'), findsOneWidget);
    }
    Future<void> choose(String label) async {
      await tester.ensureVisible(chip(label));
      await tester.tap(chip(label));
      await tester.pumpAndSettle();
    }

    await choose('Running');
    expect(find.text('No matching sessions'), findsOneWidget);
    await tester.tap(find.byTooltip('Clear search'));
    await tester.pump();
    await choose('Claude');
    expect(find.text('First'), findsOneWidget);
    expect(find.text('Second'), findsNothing);
    await choose('Exited');
    expect(find.text('No matching sessions'), findsOneWidget);
    await choose('PowerShell');
    expect(find.text('Second'), findsOneWidget);
    await choose('PowerShell');
    await choose('Exited');
    expect(find.text('First'), findsOneWidget);
  });

  testWidgets('workspace: saved search uses prompt, folder and local date', (
    tester,
  ) async {
    final app = _ShellApp(desktop: false)..discoveryLoaded = true;
    app.resumable = [
      {
        'claudeSessionId': _first,
        'prompt': 'Rebuild index',
        'cwd': _folder,
        'mtime': '2026-12-15T11:00:00',
      },
      {
        'claudeSessionId': _second,
        'title': 'Review',
        'cwd': 'D:/Depot',
        'mtime': '2026-12-16T10:00:00',
      },
    ];
    await _mount(tester, app);
    await tester.tap(find.byTooltip('Discovered sessions'));
    await tester.pumpAndSettle();
    final field = find.widgetWithText(TextField, 'Search conversations');
    expect(field, findsOneWidget);
    await tester.ensureVisible(field);
    for (final value in ['INDEX', 'projects', '2026-12-15']) {
      await tester.enterText(field, value);
      await tester.pump();
      expect(find.text('Rebuild index'), findsOneWidget);
      expect(find.text('Review'), findsNothing);
    }
    await tester.enterText(field, 'absent');
    await tester.pump();
    expect(find.text('No matching conversations'), findsOneWidget);
    await tester.tap(find.byTooltip('Clear search'));
    await tester.pump();
    expect(find.text('Review'), findsOneWidget);
  });

  for (final shell in [true, false]) {
    testWidgets(
      'workspace: title and group on ${shell ? 'shell' : 'folder'} creation',
      (tester) async {
        final app = _ShellApp(desktop: shell)..approvedDirs = [_folder];
        app.capabilities.add('powershell_claude');
        await _mount(tester, app);
        await tester.tap(
          shell
              ? find.byTooltip('New session (Ctrl+T)')
              : find.text('New session'),
        );
        await tester.pumpAndSettle();
        final title = find.widgetWithText(TextField, 'Title, optional');
        expect(title, findsOneWidget);
        await tester.enterText(title, '  Rebuild  ');
        await tester.enterText(
          find.widgetWithText(TextField, 'Group, optional'),
          'Backend ',
        );
        final start = find.text(
          shell ? 'PowerShell + Claude' : 'Claude in folder…',
        );
        await tester.ensureVisible(start);
        await tester.tap(start);
        await tester.pumpAndSettle();
        if (!shell) {
          await tester.tap(find.text(_folder));
          await tester.pumpAndSettle();
        }
        final sent = app.sent('create').single;
        expect(sent['title'], 'Rebuild');
        expect(sent['group'], 'Backend');
        expect(sent['mode'], shell ? 'powershellClaude' : null);
        expect(sent['cwd'], shell ? null : _folder);
      },
    );
  }

  testWidgets('workspace: audit filters combine and refresh keeps query', (
    tester,
  ) async {
    final app = _ShellApp(desktop: true)..auditLoaded = true;
    app.audit = [
      {
        'event': 'access_granted',
        'deviceId': 'phone',
        'sid': _first,
        'ip': '127.0.0.1',
      },
      {
        'event': 'access_granted',
        'deviceId': 'phone',
        'sid': _second,
        'ip': '127.0.0.2',
      },
      {'event': 'access_granted', 'deviceId': 'tablet', 'sid': _first},
      {'event': 'connected', 'deviceId': 'phone', 'sid': _first},
    ];
    await _mount(tester, app, size: const Size(1024, 660));
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Audit log'));
    await tester.pumpAndSettle();
    final field = find.widgetWithText(TextField, 'Search audit log');
    expect(field, findsOneWidget);
    Future<void> choose(String label, String value) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      await tester.tap(find.text(value).last);
      await tester.pumpAndSettle();
    }

    await choose('All events', 'access granted');
    expect(find.widgetWithText(ListTile, 'connected'), findsNothing);
    await choose('All clients', 'phone');
    expect(find.widgetWithText(ListTile, 'access granted'), findsNWidgets(2));
    await choose('All sessions', _first);
    expect(find.widgetWithText(ListTile, 'access granted'), findsOneWidget);
    await tester.enterText(field, '127.0.0.2');
    await tester.pump();
    expect(find.text('No matching events'), findsOneWidget);
    app.update();
    await tester.pumpAndSettle();
    expect(find.text('No matching events'), findsOneWidget);
    await tester.enterText(field, '127.0.0.1');
    await tester.pump();
    expect(find.widgetWithText(ListTile, 'access granted'), findsOneWidget);
  });

  testWidgets(
    'workspace: phone menu searches, highlights and navigates output',
    (tester) async {
      final app = _ShellApp(desktop: false)
        ..add(_first)
        ..select(_first);
      await _mount(tester, app);
      final handle = app.currentTerminal!;
      handle.terminal.write('needle\r\nNEEDLE');
      await tester.tap(find.byTooltip('Session actions'));
      await tester.pumpAndSettle();
      expect(find.text('Find in output'), findsOneWidget);
      await tester.tap(find.text('Find in output'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'needle');
      await tester.pump(const Duration(milliseconds: 170));
      // A slow scan yields and finishes in a later frame.
      await tester.pumpAndSettle();
      expect(find.text('2/2'), findsOneWidget);
      expect(handle.controller.highlights, hasLength(1));
      await tester.tap(find.byTooltip('Previous match'));
      await tester.pump();
      expect(find.text('1/2'), findsOneWidget);
      await tester.tap(find.byTooltip('Next match'));
      await tester.pump();
      expect(find.text('2/2'), findsOneWidget);
      await tester.tap(find.byTooltip('Close search'));
      await tester.pump();
      expect(handle.controller.highlights, isEmpty);
    },
  );

  testWidgets('workspace: desktop saves the pane buffer as plain UTF-8 text', (
    tester,
  ) async {
    final app = _ShellApp(desktop: true)
      ..add(_first)
      ..select(_first);
    await _mount(tester, app);
    app.currentTerminal!.terminal.write('\x1b[31mRésumé\x1b[0m');
    final dir = Directory.systemTemp.createTempSync('derminal-export-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final output = File('${dir.path}/terminal.txt');
    const channel = MethodChannel('plugins.flutter.io/file_selector');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      expect(call.method, 'getSavePath');
      return output.path;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await tester.tap(find.byTooltip('Session actions'));
    await tester.pumpAndSettle();
    final save = find.text('Save output to file…');
    expect(save, findsOneWidget);
    await tester.tap(save);
    await tester.pumpAndSettle();
    // Each real I/O completion needs a turn back in the widget test zone.
    final saved = find.text('DERMINAL saved output.');
    for (var i = 0; i < 200 && !tester.any(saved); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(saved, findsOneWidget);
    final contents = output.readAsStringSync();
    expect(contents, app.currentTerminal!.terminal.buffer.getText());
    expect(contents.trim(), 'Résumé');
  });

  testWidgets('workspace: only truncated replay shows a warning', (
    tester,
  ) async {
    final app = _ShellApp(desktop: false)
      ..add(_first)
      ..select(_first);
    await _mount(tester, app);
    final warning = find.text('The host trimmed earlier output');
    expect(warning, findsNothing);
    app.currentTerminal!.reset(18);
    app.update();
    await tester.pump();
    expect(warning, findsOneWidget);
    app.currentTerminal!.reset(0);
    app.update();
    await tester.pump();
    expect(warning, findsNothing);
  });

  testWidgets('workspace: mute is local and available without write access', (
    tester,
  ) async {
    final app = _ShellApp(desktop: false)
      ..add(_first)
      ..select(_first)
      ..readOnly = true;
    await _mount(tester, app);
    await tester.tap(find.byTooltip('Session details'));
    await tester.pumpAndSettle();
    final toggle = find.widgetWithText(SwitchListTile, 'Mute notifications');
    expect(toggle, findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    expect(await SharedPreferencesAsync().getStringList('mutedSessions'), [
      _first,
    ]);
  });

  testWidgets('desktop palette directly starts PowerShell + Claude', (
    tester,
  ) async {
    final app = _ShellApp(desktop: true);
    app.capabilities.add('powershell_claude');
    await _mount(tester, app);
    await _shortcut(tester, LogicalKeyboardKey.keyK);
    await tester.pumpAndSettle();
    await tester.tap(find.text('PowerShell + Claude'));
    await tester.pumpAndSettle();
    expect(app.sent('create').single['mode'], 'powershellClaude');
  });

  testWidgets('phone New session can open conversation discovery', (
    tester,
  ) async {
    final app = _ShellApp(desktop: false)..discoveryLoaded = true;
    await _mount(tester, app);
    await tester.tap(find.text('New session'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Resume conversation…'));
    await tester.pumpAndSettle();
    expect(app.sent('discover'), hasLength(1));
    expect(find.byType(DiscoveryPanel), findsOneWidget);
  });

  testWidgets('phone header Paste works when the keyboard strip cannot fit', (
    tester,
  ) async {
    final app = _ShellApp(desktop: false)
      ..add(_first)
      ..select(_first);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async =>
          call.method == 'Clipboard.getData' ? {'text': 'narrow'} : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _mount(tester, app, size: const Size(320, 190));
    expect(find.byTooltip('Paste'), findsNothing);
    await tester.tap(find.byTooltip('Session actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Paste'));
    await tester.pumpAndSettle();
    expect(app.sent('input').single['data'], 'narrow');
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop picker cancel and submit, then confirm active close', (
    tester,
  ) async {
    final app = _ShellApp(desktop: true)
      ..add(_first, status: 'approval')
      ..select(_first);
    String? folder;
    const channel = MethodChannel('plugins.flutter.io/file_selector');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      expect(call.method, 'getDirectoryPath');
      return folder;
    });
    await _mount(tester, app);
    await tester.tap(find.byTooltip('New session (Ctrl+T)'));
    await tester.pumpAndSettle();
    expect(find.text('PowerShell + Claude'), findsNothing);
    expect(find.text('Resume conversation…'), findsOneWidget);
    await tester.tap(find.text('Claude in folder…'));
    await tester.pumpAndSettle();
    expect(app.sent('create'), isEmpty);
    folder = _folder;
    await _shortcut(tester, LogicalKeyboardKey.keyT);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Claude in folder…'));
    await tester.pumpAndSettle();
    expect(app.sent('create').single['cwd'], _folder);
    await tester.tap(find.byTooltip('Close First'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(app.sent('close'), isEmpty);
    await tester.tap(find.byTooltip('Close First'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close session'));
    await tester.pumpAndSettle();
    expect(app.sent('close').single, {
      't': 'close',
      'sid': _first,
      'force': true,
    });
  });

  testWidgets('split keyboard search and close target the focused terminal', (
    tester,
  ) async {
    final app = _ShellApp(desktop: true)
      ..add(_first)
      ..add(_second)
      ..select(_first)
      ..setSplit(_second, vertical: true);
    await _mount(tester, app);
    final second = tester.widget<TerminalView>(find.byType(TerminalView).last);
    second.focusNode!.requestFocus();
    await tester.pump();
    await _shortcut(tester, LogicalKeyboardKey.keyF, shift: true);
    final pane = tester.widget<TerminalPane>(find.byType(TerminalPane).last);
    expect(pane.search, isTrue);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'Terminal search');
    await _shortcut(tester, LogicalKeyboardKey.keyF, shift: true);
    expect(second.focusNode!.hasFocus, isTrue);
    await _shortcut(tester, LogicalKeyboardKey.keyW);
    await tester.pumpAndSettle();
    expect(app.sent('close'), isEmpty);
    expect(find.text('Close active session?'), findsOneWidget);
    await tester.tap(find.text('Close session'));
    await tester.pumpAndSettle();
    expect(app.sent('close').single, {
      't': 'close',
      'sid': _second,
      'force': true,
    });
  });

  testWidgets('closing the final full-screen tab restores host controls', (
    tester,
  ) async {
    final app = _ShellApp(desktop: true)
      ..add(_first)
      ..add(_second)
      ..select(_first)
      ..select(_second);
    await _mount(tester, app);
    await _shortcut(tester, LogicalKeyboardKey.tab);
    expect(app.selected, _first);
    await tester.tap(find.byTooltip('Full screen (F11)'));
    await tester.pump();
    expect(find.byTooltip('Exit full screen (F11)'), findsOneWidget);
    app.sessions.clear();
    app.tabs.clear();
    app
      ..selected = null
      ..status = LinkStatus.stopped
      ..update();
    await tester.pump();
    expect(find.byTooltip('Settings'), findsOneWidget);
    await tester.tap(find.text('Start host').first);
    expect(app.retries, 1);
  });

  testWidgets('session details distinguish two windows on one device', (
    tester,
  ) async {
    final app = _ShellApp(desktop: true)
      ..add(_first, socket: 'other')
      ..select(_first);
    await _mount(tester, app);
    await tester.tap(find.byTooltip('Session details'));
    await tester.pumpAndSettle();
    expect(find.text('This device'), findsNothing);
    expect(find.textContaining('Another connection'), findsOneWidget);
    app
      ..add(_first)
      ..update();
    await tester.pump();
    expect(find.text('This device'), findsOneWidget);
  });

  testWidgets(
    'phone can close an active session and respects permission loss',
    (tester) async {
      final app = _ShellApp(desktop: false)
        ..add(_first, status: 'approval')
        ..select(_first);
      await _mount(tester, app);
      expect(find.byTooltip('Session actions'), findsOneWidget);
      await tester.ensureVisible(find.byTooltip('Session actions'));
      await tester.tap(find.byTooltip('Session actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Close session'));
      await tester.pumpAndSettle();
      expect(find.text('Close active session?'), findsOneWidget);
      app
        ..readOnly = true
        ..update();
      await tester.pump();
      await tester.tap(find.text('Close session'));
      await tester.pumpAndSettle();
      expect(app.sent('close'), isEmpty);
      expect(find.byTooltip('Session actions'), findsNothing);
    },
  );

  testWidgets('mobile search does not move to a newly selected session', (
    tester,
  ) async {
    final app = _ShellApp(desktop: false)
      ..add(_first)
      ..add(_second)
      ..select(_first);
    await _mount(tester, app);
    await tester.tap(find.byTooltip('Find in terminal'));
    await tester.pump();
    expect(find.byTooltip('Close search'), findsOneWidget);
    app.select(_second);
    await tester.pump();
    expect(find.byTooltip('Close search'), findsNothing);
  });

  testWidgets(
    'open phone picker follows approved folders and write permission',
    (tester) async {
      final app = _ShellApp(desktop: false);
      await _mount(tester, app);
      await tester.tap(find.text('New session'));
      await tester.pumpAndSettle();
      expect(find.text('PowerShell + Claude'), findsNothing);
      await tester.tap(find.text('Claude in folder…'));
      await tester.pumpAndSettle();
      expect(find.textContaining('no approved folders'), findsOneWidget);
      app
        ..approvedDirs = [_folder]
        ..update();
      await tester.pump();
      expect(find.text(_folder), findsOneWidget);
      app
        ..readOnly = true
        ..update();
      await tester.pump();
      expect(find.text(_folder), findsNothing);
      app
        ..readOnly = false
        ..update();
      await tester.pump();
      await tester.tap(find.text(_folder));
      await tester.pumpAndSettle();
      expect(app.sent('create').single['cwd'], _folder);
    },
  );

  testWidgets(
    'discovery resumes approved subfolders, never live or sibling conversations',
    (tester) async {
      final app = _ShellApp(desktop: false)
        ..approvedDirs = [_folder]
        ..add(_first)
        ..discoveryLoaded = true;
      app.external = [
        {'sessionId': _second, 'name': 'External'},
      ];
      const childId = '44442233-4455-4677-8899-aabbccddeeff';
      app.resumable = [
        {'claudeSessionId': _first, 'cwd': _folder, 'prompt': 'Already open'},
        {
          'claudeSessionId': _second,
          'cwd': _folder,
          'prompt': 'Running externally',
        },
        {
          'claudeSessionId': '22222233-4455-4677-8899-aabbccddeeff',
          'cwd': 'C:/Projects2',
          'prompt': 'Sibling',
        },
        {
          'claudeSessionId': '33332233-4455-4677-8899-aabbccddeeff',
          'cwd': r'C:\Projects\..\Other',
          'prompt': 'Traversal',
        },
        {
          'claudeSessionId': childId,
          'cwd': 'c:/projects/child',
          'prompt': 'Child',
        },
      ];
      await _mount(tester, app);
      await tester.tap(find.byTooltip('Discovered sessions'));
      await tester.pumpAndSettle();
      expect(app.sent('discover'), hasLength(1));
      final scrollable = find.descendant(
        of: find.byType(DiscoveryPanel),
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      );
      Future<Finder> resumeIn(String title) async {
        final row = find.widgetWithText(ListTile, title);
        await tester.scrollUntilVisible(row, 100, scrollable: scrollable);
        await tester.pumpAndSettle();
        expect(row, findsOneWidget);
        return find.descendant(of: row, matching: find.text('Resume'));
      }

      for (final title in [
        'Already open',
        'Running externally',
        'Sibling',
        'Traversal',
      ]) {
        expect(await resumeIn(title), findsNothing, reason: title);
      }
      final resume = await resumeIn('Child');
      expect(resume, findsOneWidget);
      app
        ..readOnly = true
        ..update();
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'Child'), findsOneWidget);
      expect(resume, findsNothing);
      app
        ..readOnly = false
        ..update();
      await tester.pumpAndSettle();
      expect(resume, findsOneWidget);
      await tester.tap(resume);
      await tester.pumpAndSettle();
      final request = app.sent('resume').single;
      expect(request['claudeSessionId'], childId);
      expect(request['cwd'], 'c:/projects/child');
    },
  );

  testWidgets('pairing hides an obsolete QR when Tailscale stops listening', (
    tester,
  ) async {
    final app = _ShellApp(desktop: true)
      ..remoteListening = true
      ..pairUri = 'test-offer'
      ..pairExpires = DateTime.now().add(const Duration(minutes: 3));
    await _mount(tester, app);
    await tester.tap(find.byTooltip('Pair a device'));
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsOneWidget);
    app
      ..remoteListening = false
      ..update();
    await tester.pump();
    expect(find.byType(QrImageView), findsNothing);
    expect(find.text('Show QR code'), findsOneWidget);
  });

  testWidgets('Appearance shows sync when supported and can turn it off', (
    tester,
  ) async {
    final app = _ShellApp(desktop: true);
    app.capabilities.add('theme_sync');
    await _mount(tester, app, size: const Size(1024, 660));
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    final sync = find.text('Sync theme across devices');
    await tester.ensureVisible(sync);
    await tester.tap(sync);
    await tester.pumpAndSettle();
    expect(app.syncTheme, isFalse);
  });

  testWidgets('connection retry and settings fit a narrow phone', (
    tester,
  ) async {
    final app = _ShellApp(desktop: false)..status = LinkStatus.blocked;
    await _mount(tester, app);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Reconnect'));
    expect(app.retries, 1);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Appearance'), findsOneWidget);
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();
    expect(find.text('Background'), findsOneWidget);
    expect(find.text('Sync theme across devices'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
