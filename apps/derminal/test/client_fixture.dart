import 'dart:async';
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

const first = '00112233-4455-6677-8899-aabbccddeeff';
const second = '11112233-4455-6677-8899-aabbccddeeff';
const folder = r'C:\Projects';

Json item(String sid, [Json fields = const {}]) => {
  'sid': sid,
  'title': sid == first ? 'First' : 'Second',
  'status': 'running',
  'cwd': folder,
  'claudeSessionId': sid,
  ...fields,
};

void preferences([Map<String, Object> data = const {}]) {
  SharedPreferences.setMockInitialValues({});
  SharedPreferencesAsyncPlatform.instance =
      InMemorySharedPreferencesAsync.withData({...data});
}

class ClientHost implements LocalHost, HostLink {
  final _frames = StreamController<Object>();
  final messages = <Json>[];
  final capabilities = <String>[];
  late final app = AppState(desktop: true, localHost: this);

  @override
  late final events = StreamIterator<Object>(_frames.stream);

  @override
  Future<({HostLink link, Json auth})> connect() async => (
    link: this,
    auth: {
      'connectionId': 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee',
      'deviceId': 'local',
      'readOnly': false,
      'capabilities': capabilities,
    },
  );

  @override
  void send(String type, [Json fields = const {}]) =>
      messages.add({'t': type, ...fields});

  Iterable<Json> sent(String type) => messages.where((m) => m['t'] == type);
  void emit(String type, Json fields) =>
      _frames.add(jsonEncode({'t': type, ...fields}));

  @override
  Future<void> close() => events.cancel();

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

Future<void> mount(
  WidgetTester tester,
  AppState app,
  Widget child, {
  Size size = const Size(1100, 750),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: derminalTheme(desktop: app.desktop),
      home: ListenableBuilder(listenable: app, builder: (context, _) => child),
    ),
  );
  await tester.pump();
}
