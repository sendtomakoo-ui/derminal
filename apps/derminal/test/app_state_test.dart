import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show AppLifecycleState;

import 'package:derminal/app_state.dart';
import 'package:derminal/host_link.dart';
import 'package:derminal/protocol.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const _sid = '00000000-0000-0000-0000-000000000001';
const _second = '00000000-0000-0000-0000-000000000002';
const _socket = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';

Json _item(String sid, {String? owner = _socket, int cols = 80}) => {
  'sid': sid,
  'status': 'running',
  'cols': cols,
  'rows': 24,
  if (owner != null) 'controller': 'local',
  'controllerConnectionId': ?owner,
};

Future<void> _drain() => Future<void>.delayed(Duration.zero);

class _Link implements HostLink {
  final _frames = StreamController<Object>();
  final sent = <Json>[];
  bool failSend = false;

  @override
  late final events = StreamIterator<Object>(_frames.stream);

  @override
  void send(String type, [Json fields = const {}]) {
    if (failSend) throw const HostFailure('Closed.');
    sent.add({'t': type, ...fields});
  }

  List<Json> messages(String type) =>
      sent.where((m) => m['t'] == type).toList();

  Future<void> receive(String type, Json fields) async {
    _frames.add(jsonEncode({'t': type, ...fields}));
    await _drain();
  }

  Future<void> output(int offset, List<int> bytes) async {
    final frame = Uint8List(25 + bytes.length)
      ..[0] = 1
      ..[16] = 1;
    ByteData.sublistView(frame).setUint64(17, offset);
    _frames.add(frame..setAll(25, bytes));
    await _drain();
  }

  Future<void> drop() async {
    await _frames.close();
    await _drain();
  }

  @override
  Future<void> close() => events.cancel();

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Host implements LocalHost {
  _Link link = _Link();
  final auth = <String, Object?>{
    'deviceId': 'local',
    'connectionId': _socket,
    'readOnly': false,
  };

  @override
  Future<({HostLink link, Json auth})> connect() async =>
      (link: link, auth: auth);
}

void main() {
  late _Host host;
  late AppState app;

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    FlutterSecureStorage.setMockInitialValues({});
    host = _Host();
    app = AppState(desktop: true, localHost: host);
    addTearDown(app.dispose);
  });

  Future<_Link> connect([List<Json>? items]) async {
    app.retryNow();
    await _drain();
    await host.link.receive('sessions', {
      'items': items ?? [_item(_sid)],
    });
    return host.link;
  }

  test(
    'workspace: only unfocused transitions alert, never snapshots or repeats',
    () async {
      final link = await connect([_item(_sid), _item(_second)]);
      Future<void> status(String sid, String value) =>
          link.receive('session_update', {
            'item': {..._item(sid), 'status': value, 'title': 'Build'},
          });
      await status(_sid, 'waiting');
      await status(_second, 'working');
      expect(app.alertSerial, 0);
      await status(_second, 'waiting');
      expect(app.alert, contains('Build'));
      await status(_second, 'waiting');
      expect(app.alertSerial, 1);
      await status(_second, 'approval');
      expect(app.alert, contains('The session needs approval.'));
      await status(_second, 'working');
      await status(_second, 'running');
      expect(app.alertSerial, 3);
      await status(_second, 'completed');
      expect(app.alertSerial, 4);
      app.setServiceLifecycle(AppLifecycleState.inactive);
      await status(_sid, 'error');
      expect(app.alert, contains('error'));
      expect(app.alertSerial, 5);
    },
  );

  test('idle flaps cool down per session without hiding approvals', () async {
    final link = await connect([_item(_sid), _item(_second)]);
    app.setServiceLifecycle(AppLifecycleState.inactive);
    Future<void> status(String sid, String value) =>
        link.receive('session_update', {
          'item': {..._item(sid), 'status': value},
        });
    for (final sid in [_sid, _sid, _second]) {
      await status(sid, 'working');
      await status(sid, 'running');
    }
    expect(app.alertSerial, 2);
    await status(_sid, 'approval');
    expect(app.alertSerial, 3);
    expect(app.alert, contains('The session needs approval.'));
  });

  test('workspace: persistent mute suppresses background alerts', () async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.withData({
          'mutedSessions': <String>[_second],
        });
    await app.initialize();
    await _drain();
    await host.link.receive('sessions', {
      'items': [_item(_sid), _item(_second)],
    });
    await host.link.receive('session_update', {
      'item': {..._item(_second), 'status': 'error'},
    });
    expect(app.alertSerial, 0);
    app.setServiceLifecycle(AppLifecycleState.hidden);
    await host.link.receive('session_update', {
      'item': {..._item(_sid), 'status': 'completed'},
    });
    expect(app.alertSerial, 1);
  });

  test(
    'workspace: desktop restores ordered tabs and split after the last page',
    () async {
      const gone = '00000000-0000-0000-0000-000000000003';
      const other = '00000000-0000-0000-0000-000000000004';
      await connect([_item(_sid), _item(_second), _item(gone), _item(other)]);
      app
        ..select(gone)
        ..select(_second)
        ..reorder(2, 0)
        ..setSplit(other, vertical: false)
        ..resizeSplit(.62)
        ..onBackground();
      await _drain();
      final next = _Host();
      final restored = AppState(desktop: true, localHost: next);
      addTearDown(restored.dispose);
      await restored.initialize();
      await _drain();
      await next.link.receive('sessions', {
        'items': [_item(_sid)],
        'more': true,
      });
      expect(restored.tabs, isEmpty);
      await next.link.receive('sessions', {
        'items': [_item(_second), _item(other)],
      });
      expect(restored.tabs, [_second, _sid]);
      expect(restored.selected, _second);
      expect(restored.split, other);
      expect(restored.splitVertical, isFalse);
      expect(restored.splitFraction, .62);
      expect(
        next.link.messages('subscribe').map((m) => m['sid']),
        unorderedEquals([_second, other]),
      );
    },
  );

  test(
    'losing a primary promotes the split even if it was never a tab',
    () async {
      final link = await connect([_item(_sid), _item(_second)]);
      app.setSplit(_second, vertical: true);
      final pane = app.terminalFor(_second);
      await link.receive('session_removed', {'sid': _sid});
      expect(app.selected, _second);
      expect(app.split, isNull);
      expect(app.tabs, [_second]);
      expect(app.currentTerminal, same(pane));
      expect(link.messages('subscribe'), hasLength(2));
      app.setSplit(_sid, vertical: true);
      expect(app.split, isNull);
    },
  );

  test(
    'a refreshed list cannot leave the selected tab as its own split',
    () async {
      final link = await connect([_item(_sid), _item(_second)]);
      app.select(_second);
      app.setSplit(_sid, vertical: true);
      await link.receive('sessions', {
        'items': [_item(_sid)],
      });
      expect(app.selected, _sid);
      expect(app.split, isNull);
      expect(app.tabs, [_sid]);
    },
  );

  test(
    'reconnect resumes bytes on the new host grid without resending input',
    () async {
      final link = await connect();
      await link.output(0, [0xc3]);
      expect(app.input(_sid, 'a'), isTrue);
      expect(app.input(_sid, 'b'), isTrue);
      await link.receive('ack', {'id': link.messages('input').first['id']});
      await link.drop();
      expect(app.unconfirmed, {_sid: 1});
      expect(app.controls(app.current!), isFalse);
      host.link = _Link();
      host.auth['connectionId'] = newId();
      final next = await connect([_item(_sid, cols: 132)]);
      expect(next.messages('subscribe').single['from'], 1);
      expect(next.messages('input'), isEmpty);
      expect(app.currentTerminal!.terminal.viewWidth, 132);
      expect(app.input(_sid, 'c'), isFalse);
      await next.output(1, [0xa9]);
      expect(app.currentTerminal!.terminal.buffer.getText(), contains('é'));
    },
  );

  test(
    'output gaps request one replay; reset discards the partial decoder',
    () async {
      final link = await connect();
      await link.output(0, [0xc3]);
      await link.output(7, [65]);
      await link.output(8, [66]);
      expect(link.messages('subscribe').map((m) => m['from']), [0, 1]);
      await link.receive('reset', {'sid': _sid, 'from': 7});
      await link.output(7, [65, 66]);
      await link.output(7, [65, 66, 67]);
      expect(app.currentTerminal!.offset.next, 10);
      expect(app.currentTerminal!.terminal.buffer.getText().trim(), 'ABC');
    },
  );

  test('only this connection can change its read-only state', () async {
    final link = await connect();
    await link.receive('auth_ok', {...host.auth, 'readOnly': true});
    await link.receive('auth_ok', {...host.auth, 'connectionId': newId()});
    expect(app.canWrite, isFalse);
    await link.receive('auth_ok', {...host.auth, 'readOnly': null});
    expect(app.canWrite, isFalse);
    await link.receive('auth_ok', host.auth);
    expect(app.canWrite, isTrue);
  });

  test('malformed authentication never creates a writable link', () async {
    host.auth.remove('readOnly');
    app.retryNow();
    await _drain();
    expect(app.canWrite, isFalse);
    expect(host.link.sent, isEmpty);
  });

  test('input replaces lone surrogates but preserves pairs', () async {
    final link = await connect();
    expect(app.input(_sid, '\ud800a\udc00𝄞'), isTrue);
    expect(link.messages('input').single['data'], '�a�\u{1d11e}');
  });

  test('input limit is in UTF-8 bytes and nacks are correlated once', () async {
    final link = await connect();
    expect(app.input(_sid, 'é' * 32768), isTrue);
    expect(app.input(_sid, '${'é' * 32768}a'), isFalse);
    final id = link.messages('input').single['id'];
    await link.receive('nack', {'id': id, 'reason': 'input_busy'});
    expect(app.rejected, {
      _sid: 'The terminal is busy. Try again in a moment.',
    });
    app.clearInputNotice(_sid);
    await link.receive('nack', {'id': id, 'reason': 'invalid_request'});
    await link.drop();
    expect(app.rejected, isEmpty);
    expect(app.unconfirmed, isEmpty);
  });

  test(
    'removed sessions do not regain notices from late input replies',
    () async {
      final link = await connect();
      app.input(_sid, 'a');
      app.input(_sid, 'b');
      await link.receive('session_removed', {'sid': _sid});
      await link.receive('nack', {
        'id': link.messages('input').first['id'],
        'reason': 'not_running',
      });
      await link.drop();
      expect(app.rejected, isEmpty);
      expect(app.unconfirmed, isEmpty);
    },
  );

  test(
    'a send failure marks input unconfirmed and schedules reconnect',
    () async {
      final link = await connect();
      link.failSend = true;
      expect(app.input(_sid, 'a'), isFalse);
      expect(app.status, LinkStatus.retrying);
      expect(app.unconfirmed, {_sid: 1});
      expect(app.connectionId, isNull);
    },
  );

  test(
    'resize respects protocol bounds and only runs for unlocked controllers',
    () async {
      final link = await connect();
      app.resize(_sid, 4097, 80);
      app.resize(_sid, 80, 4097);
      app.locked = true;
      app.resize(_sid, 80, 24);
      app.locked = false;
      app.resize(_sid, 4096, 1);
      expect(link.messages('resize'), [
        {'t': 'resize', 'sid': _sid, 'cols': 4096, 'rows': 1},
      ]);
    },
  );

  test(
    'a failed preferences backend cannot interrupt connection cleanup',
    () async {
      SharedPreferencesAsyncPlatform.instance = null;
      final link = await connect();
      await link.drop();
      expect(app.status, LinkStatus.retrying);
      expect(app.retryAt, isNotNull);
      expect(app.deviceId, isNull);
    },
  );

  test(
    'disconnect invalidates host snapshots, offers and pending approvals',
    () async {
      final link = await connect();
      await link.receive('pair_offer', {
        'uri': 'derminal://pair',
        'expiresAt': '2030-01-01T12:00:00Z',
      });
      await link.receive('pair_pending', {'requestId': newId()});
      await link.receive('settings', {
        'approvedDirs': ['one'],
        'startup': true,
      });
      await link.receive('devices', {
        'items': [
          {'deviceName': 'phone'},
        ],
      });
      await link.drop();
      expect(app.sessions, isNotEmpty);
      expect(app.gotSessions, isFalse);
      expect(app.pendingPairs, isEmpty);
      expect(app.pairUri, isNull);
      expect(app.pairExpires, isNull);
      expect(app.atLogin, isNull);
      expect(app.approvedDirs, isEmpty);
      expect(app.devicesLoaded, isFalse);
      expect(app.devices, isEmpty);
    },
  );

  test(
    'biometric setup distinguishes missing hardware from no enrollment',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('plugins.flutter.io/local_auth');
      var available = <String>[];
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => switch (call.method) {
          'getAvailableBiometrics' => available,
          'isDeviceSupported' =>
            true, // A PIN alone also counts as device support.
          _ => throw UnimplementedError(),
        },
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final phone = AppState(desktop: false);
      addTearDown(phone.dispose);

      await phone.setBiometrics(true);
      expect(
        phone.alert,
        'This phone does not support fingerprint or face unlock.',
      );
      expect(phone.useBiometrics, isFalse);

      available = ['undefined']; // Hardware present, nothing enrolled.
      await phone.setBiometrics(true);
      expect(
        phone.alert,
        'Set up fingerprint or face unlock in Android settings.',
      );
      expect(phone.useBiometrics, isFalse);
    },
  );

  test('a later preference failure cannot bypass biometric lock', () async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.withData({
          'biometric': true,
          'notifications': 'invalid',
        });
    final phone = AppState(desktop: false);
    addTearDown(phone.dispose);
    await phone.initialize();
    expect(phone.useBiometrics, isTrue);
    expect(phone.locked, isTrue);
  });

  test('hidden, locked and forgotten terminals cannot send input', () async {
    final link = await connect([_item(_sid), _item(_second)]);
    app.select(_second);
    expect(app.input(_sid, 'hidden'), isFalse);
    app.locked = true;
    expect(app.input(_second, 'locked'), isFalse);
    app.locked = false;
    await app.forgetHost();
    expect(app.input(_second, 'forgotten'), isFalse);
    expect(link.messages('input'), isEmpty);
  });

  test(
    'pending requests and listener changes invalidate displayed offers',
    () async {
      final link = await connect();
      final offer = {
        'uri': 'derminal://pair',
        'expiresAt': '2030-01-01T12:00:00Z',
      };
      await link.receive('settings', {'remoteAddress': '100.64.0.1'});
      await link.receive('pair_offer', offer);
      await link.receive('pair_pending', {'requestId': newId()});
      expect(app.pairUri, isNull);
      expect(app.pairExpires, isNull);
      await link.receive('pair_offer', offer);
      await link.receive('settings', {'remoteAddress': '100.64.0.1'});
      expect(app.pairUri, isNotNull);
      await link.receive('settings', {'remoteAddress': '100.64.0.2'});
      expect(app.pairUri, isNull);
      expect(app.pairExpires, isNull);
    },
  );

  test(
    'legacy hosts have no gated features and default to unknown activity',
    () async {
      final link = await connect();
      expect(app.current!.kind, SessionKind.managed);
      expect(app.current!.activity, SessionActivity.unknown);
      expect(app.claudeAccount.state, ClaudeAccountState.unknown);
      expect(app.hostSupports('powershell_claude'), isFalse);
      app.createPowerShellClaude();
      expect(link.messages('create'), isEmpty);
      expect(link.messages('theme_get'), isEmpty);
    },
  );

  test(
    'host features, account and activity track the current connection',
    () async {
      host.auth['capabilities'] = [
        'powershell_claude',
        'session_activity',
        'claude_account',
      ];
      final item = {
        ..._item(_sid),
        'kind': 'powershell',
        'activity': 'powershell',
      };
      final link = await connect([item]);
      expect(app.current!.kind, SessionKind.powershell);
      expect(app.current!.claudeSessionId, isNull);
      expect(app.current!.activity, SessionActivity.powershell);
      await link.receive('session_update', {
        'item': {...item, 'activity': 'claude'},
      });
      expect(app.current!.activity, SessionActivity.claude);
      await link.receive('host_status', {
        'claudeAccount': {'state': 'loggedIn', 'method': 'apiKey'},
      });
      expect(app.claudeAccount.state, ClaudeAccountState.loggedIn);
      expect(app.claudeAccount.method, ClaudeAccountMethod.apiKey);
      app.createPowerShellClaude();
      final create = link.messages('create').single;
      expect(create, {
        't': 'create',
        'id': isA<String>(),
        'mode': 'powershellClaude',
      });
      await link.receive('auth_ok', {...host.auth, 'readOnly': true});
      app.createPowerShellClaude();
      expect(link.messages('create'), hasLength(1));
      await link.drop();
      expect(app.claudeAccount.state, ClaudeAccountState.unknown);
      expect(app.claudeAccount.method, isNull);
      expect(app.hostSupports('session_activity'), isFalse);
    },
  );

  test(
    'a failed initial theme request cannot restore stale account state',
    () async {
      host.auth['capabilities'] = ['theme_sync', 'claude_account'];
      host.auth['claudeAccount'] = {'state': 'loggedIn', 'method': 'account'};
      host.link.failSend = true;
      app.retryNow();
      await _drain();
      expect(app.status, LinkStatus.retrying);
      expect(app.claudeAccount.state, ClaudeAccountState.unknown);
      expect(app.hostSupports('theme_sync'), isFalse);
    },
  );

  test('only a scoped control error marks a takeover as denied', () async {
    host.auth['capabilities'] = ['control_denied'];
    final link = await connect();
    await link.receive('error', {
      'reason': 'active',
      'sid': _sid,
      'id': _second,
    });
    expect(app.controlDenial, isNull);
    await link.receive('error', {
      'code': 'control_denied',
      'reason': 'not_running',
      'sid': _sid,
      'id': _second,
    });
    expect(app.controlDenial, (sid: _sid, id: _second));
    await link.drop();
    expect(app.controlDenial, isNull);
  });

  test('updates during a paged snapshot win over stale items', () async {
    final link = await connect();
    await link.receive('sessions', {
      'items': [_item(_sid)],
      'more': true,
    });
    await link.receive('session_removed', {'sid': _sid});
    await link.receive('session_update', {
      'item': {..._item(_second), 'title': 'New'},
    });
    await link.receive('sessions', {
      'items': [_item(_second)],
    });
    expect(app.sessions.keys, [_second]);
    expect(app.current!.title, 'New');
  });

  test('theme sync fetches once, ignores bad data, never echoes and honors opt-out', () async {
    host.auth['capabilities'] = ['theme_sync'];
    final link = await connect();
    expect(app.syncTheme, isTrue);
    expect(link.messages('theme_get'), hasLength(1));
    app.setFont(19);
    final sent = link.messages('theme_set').single;
    expect(sent, {
      't': 'theme_set',
      'json': jsonDecode(app.themeSpec.encode()),
    });
    await link.receive('theme', {'json': null});
    expect(app.fontSize, 19);
    final remote = app.themeSpec.copyWith(fontSize: 13);
    await link.receive('theme', {'json': remote.toJson()});
    expect(app.fontSize, 13);
    await link.receive('theme', {'json': 'x' * 65537});
    expect(app.online, isTrue);
    expect(app.fontSize, 13);
    expect(link.messages('theme_set'), hasLength(1));
    app.setThemeSync(false);
    app.setFont(15);
    await link.receive('theme', {'json': remote.toJson()});
    expect(app.fontSize, 15);
    expect(link.messages('theme_set'), hasLength(1));
    app.setThemeSync(true);
    expect(link.messages('theme_get'), hasLength(2));
    await link.receive('auth_ok', {...host.auth, 'readOnly': true});
    app.setFont(16);
    expect(link.messages('theme_set'), hasLength(1));
  });

  test('forget retries secure deletion before restoring the pairing', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel(
      'dev.fluttercommunity.plus/connectivity_status',
    );
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final saved = {
      'pairedHost': PairedHost(
        endpoint: Uri.parse('wss://100.64.0.1:47821/v1'),
        fingerprint: 'a' * 64,
        hostName: 'test PC',
        deviceId: _sid,
        secret: Uint8List(32),
      ).encode(),
    };
    FlutterSecureStorage.setMockInitialValues(Map.unmodifiable(saved));
    final phone = AppState(desktop: false);
    addTearDown(phone.dispose);
    await phone.forgetHost();
    expect(phone.alert, contains('secure storage'));

    final blocked = AppState(desktop: false);
    addTearDown(blocked.dispose);
    await blocked.initialize();
    expect(blocked.status, LinkStatus.unpaired);
    expect(blocked.paired, isFalse);
    expect(blocked.alert, contains('secure storage'));

    FlutterSecureStorage.setMockInitialValues(saved);
    final restarted = AppState(desktop: false);
    addTearDown(restarted.dispose);
    await restarted.initialize();
    expect(restarted.status, LinkStatus.unpaired);
    expect(saved, isEmpty);
  });

  testWidgets('replay keeps the old controller until pane cleanup', (
    tester,
  ) async {
    final previous = await tester.runAsync(() async {
      final link = await connect();
      final previous = app.currentTerminal!.controller;
      previous.setSuspendPointerInput(true);
      app.setScrollback(5000);
      await link.output(0, utf8.encode('next'));
      expect(app.currentTerminal!.controller, isNot(same(previous)));
      return previous;
    });
    previous!.setSuspendPointerInput(false);
    await tester.pump();
    expect(() => previous.setSuspendPointerInput(true), throwsFlutterError);
  });

  test(
    'scrollback keeps offline output until replacement catches up',
    () async {
      final link = await connect();
      await link.output(0, utf8.encode('cached'));
      final previous = app.currentTerminal!.terminal;
      await link.drop();
      app.setScrollback(5000);
      expect(app.currentTerminal!.terminal, same(previous));
      expect(previous.buffer.getText(), contains('cached'));
      host.link = _Link();
      final next = await connect();
      expect(next.messages('subscribe').single['from'], 0);
      await next.output(0, utf8.encode('ca'));
      expect(app.currentTerminal!.terminal, same(previous));
      await next.output(2, utf8.encode('ched!'));
      expect(app.currentTerminal!.terminal.maxLines, 5000);
      expect(app.currentTerminal!.terminal.buffer.getText().trim(), 'cached!');
    },
  );

  test(
    'scrollback keeps output through a reset and interrupted replay',
    () async {
      final link = await connect();
      await link.output(0, utf8.encode('saved'));
      app.setScrollback(3000);
      await link.receive('reset', {'sid': _sid, 'from': 2});
      await link.output(2, [118]);
      await link.drop();
      expect(app.currentTerminal!.offset.next, 5);
      expect(app.currentTerminal!.terminal.buffer.getText().trim(), 'saved');
    },
  );

  test(
    'stale bytes after a replay reset cannot replace cached output',
    () async {
      final link = await connect();
      await link.output(0, utf8.encode('saved'));
      app.setScrollback(3000);
      await link.receive('reset', {'sid': _sid, 'from': 5});
      await link.output(0, utf8.encode('saved'));
      expect(app.currentTerminal!.terminal.buffer.getText().trim(), 'saved');
      await link.output(5, utf8.encode('next'));
      expect(app.currentTerminal!.terminal.maxLines, 3000);
      expect(app.currentTerminal!.terminal.buffer.getText().trim(), 'next');
    },
  );

  test('sessions pages are atomic and a dropped page is discarded', () async {
    final link = await connect();
    await link.receive('sessions', {
      'items': [_item(_second)],
      'more': true,
    });
    expect(app.sessions.keys, [_sid]);
    await link.receive('sessions', {
      'items': [_item(_sid)],
    });
    expect(app.sessions.keys, [_second, _sid]);
    await link.receive('sessions', {
      'items': [_item(_second)],
      'more': true,
    });
    await link.drop();
    host.link = _Link();
    await connect();
    expect(app.sessions.keys, [_sid]);
  });

  test('forgetting clears the old host identity and terminal state', () async {
    final link = await connect();
    await link.receive('auth_ok', {...host.auth, 'readOnly': true});
    await app.forgetHost(revoked: true);
    expect(app.status, LinkStatus.unpaired);
    expect(app.connectionId, isNull);
    expect(app.deviceId, isNull);
    expect(app.gotSessions, isFalse);
    expect(app.readOnly, isFalse);
    expect(app.selected, isNull);
    expect(app.tabs, isEmpty);
    expect(app.terminalFor(_sid), isNull);
    expect(app.alert, contains('revoked'));
  });
}
