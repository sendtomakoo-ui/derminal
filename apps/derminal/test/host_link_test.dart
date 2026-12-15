import 'dart:io';

import 'package:derminal/host_link.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
