import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:derminal/host_link.dart';
import 'package:flutter_test/flutter_test.dart';

class _StartupFile implements File {
  _StartupFile(this.path);

  @override
  final String path;

  @override
  Future<bool> exists() async => path.endsWith('/host.json');

  @override
  Future<String> readAsString({Encoding encoding = utf8}) async => '{';

  @override
  Directory get parent => Directory('test-bundle');

  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

Future<HostLink> _serve(void Function(WebSocket) respond) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((request) async {
    final socket = await WebSocketTransformer.upgrade(request);
    socket.listen((_) {}, onDone: socket.close);
    respond(socket);
  });
  final link = await HostLink.open(
    Uri.parse('ws://127.0.0.1:${server.port}/v1'),
  );
  addTearDown(link.close);
  return link;
}

void main() {
  test(
    'a malformed startup descriptor still checks for a bundled host',
    () async {
      var lookedForHost = false;
      await IOOverrides.runZoned(
        () async {
          await expectLater(LocalHost().connect(), throwsA(isA<HostFailure>()));
        },
        createFile: (path) {
          if (path.endsWith('derminal-host.exe')) lookedForHost = true;
          return _StartupFile(path);
        },
      );
      expect(lookedForHost, isTrue);
    },
    skip: !Platform.isWindows,
  );

  test('saved device IDs must be non-nil UUIDs', () {
    String saved(String deviceId) => jsonEncode({
      'endpoint': 'wss://100.64.0.1:47821/v1',
      'hostName': 'test',
      'deviceId': deviceId,
      'fingerprint': 'ab' * 32,
      'secret': base64Encode(Uint8List(32)),
    });
    const valid = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';
    expect(PairedHost.decode(saved(valid)).deviceId, valid);
    for (final id in ['local', '00000000-0000-0000-0000-000000000000']) {
      expect(() => PairedHost.decode(saved(id)), throwsFormatException);
    }
  });

  test('auth advertises snapshot pages on the wire', () async {
    const id = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final request = server.first.then((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      addTearDown(socket.close);
      socket.add(jsonEncode({'t': 'hello', 'nonce': '0' * 64}));
      final message = jsonDecode(await socket.first as String) as Map;
      socket.add(jsonEncode({'t': 'auth_ok', 'deviceId': id}));
      return message;
    });
    final endpoint = Uri.parse('ws://127.0.0.1:${server.port}/v1');
    final link = await HostLink.open(endpoint);
    addTearDown(link.close);
    await link.authenticate(
      PairedHost(
        endpoint: endpoint,
        fingerprint: 'a' * 64,
        hostName: 'test',
        deviceId: id,
        secret: Uint8List(32),
      ),
    );
    expect((await request)['t'], 'auth');
    expect((await request)['clientCapabilities'], contains('snapshot_pages'));
  });

  test('a closed link cannot silently accept another send', () async {
    final link = await _serve((_) {});
    await link.close();
    expect(() => link.send('list'), throwsA(isA<HostFailure>()));
  });

  test(
    'local authentication failure does not suggest pairing a phone',
    () async {
      final link = await _serve((socket) => socket.add('{"t":"auth_fail"}'));
      await expectLater(
        link.waitFor({'auth_ok'}, const Duration(seconds: 2)),
        throwsA(
          isA<HostFailure>().having(
            (e) => e.message,
            'message',
            isNot(contains('Pair')),
          ),
        ),
      );
    },
  );

  test('a host upgrade refuses to follow an HTTP redirect', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var redirected = false;
    server.listen((request) async {
      if (request.uri.path == '/v1') {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(HttpHeaders.locationHeader, '/elsewhere');
        await request.response.close();
      } else {
        redirected = true;
        final socket = await WebSocketTransformer.upgrade(request);
        await socket.close();
      }
    });

    final endpoint = Uri(
      scheme: 'ws',
      host: '127.0.0.1',
      port: server.port,
      path: '/v1',
    );
    await expectLater(
      HostLink.open(endpoint).then((link) => link.close()),
      throwsA(isA<WebSocketException>()),
    );
    expect(redirected, isFalse);
  });
}
