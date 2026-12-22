import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:derminal/app_state.dart';
import 'package:derminal/host_link.dart';
import 'package:derminal/protocol.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';

import 'client_fixture.dart';

class _InterruptedHost extends ClientHost {
  int attempts = 0;

  @override
  Future<({HostLink link, Json auth})> connect() async {
    if (++attempts == 1) throw WebSocketException('Upgrade failed');
    return super.connect();
  }
}

// Only the in-memory descriptor exists. No file reads or host launches.
class _StartupFile implements File {
  _StartupFile(this.path, this.descriptor);
  @override
  final String path;
  final String Function() descriptor;

  @override
  Future<bool> exists() async => path.endsWith('/host.json');
  @override
  Future<String> readAsString({Encoding encoding = utf8}) async => descriptor();
  @override
  Directory get parent => Directory('test-bundle');
  @override
  Never noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

final class _Blob extends Struct {
  @Uint32()
  external int length;
  external Pointer<Uint8> bytes;
}

// Give the real LocalHost reader a throwaway Windows-protected value.
String _dummyToken() => using((arena) {
  final protect = DynamicLibrary.open('crypt32.dll')
      .lookupFunction<
        Int32 Function(
          Pointer<_Blob>,
          Pointer<Utf16>,
          Pointer<_Blob>,
          Pointer<Void>,
          Pointer<Void>,
          Uint32,
          Pointer<_Blob>,
        ),
        int Function(
          Pointer<_Blob>,
          Pointer<Utf16>,
          Pointer<_Blob>,
          Pointer<Void>,
          Pointer<Void>,
          int,
          Pointer<_Blob>,
        )
      >('CryptProtectData');
  final free = DynamicLibrary.open('kernel32.dll')
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)
      >('LocalFree');
  final input = arena<_Blob>();
  input.ref
    ..length = 1
    ..bytes = arena<Uint8>();
  input.ref.bytes.value = 65;
  final output = arena<_Blob>();
  expect(
    protect(input, nullptr, nullptr, nullptr, nullptr, 1, output),
    isNot(0),
  );
  try {
    return base64Encode(output.ref.bytes.asTypedList(output.ref.length));
  } finally {
    free(output.ref.bytes.cast());
  }
});

void main() {
  test('a WebSocketException still schedules the next connection', () async {
    preferences();
    final host = _InterruptedHost();
    final app = host.app;
    addTearDown(app.dispose);
    final connected = Completer<void>();
    app.addListener(() {
      if (app.online && !connected.isCompleted) connected.complete();
    });
    app.retryNow();
    await Future<void>.delayed(Duration.zero);
    expect(app.status, LinkStatus.retrying);
    await connected.future.timeout(const Duration(seconds: 3));
    expect(host.attempts, 2);
  });

  group('Windows local descriptor', () {
    late HttpServer server;
    late String descriptor;
    late bool checkedBundle;
    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      descriptor = jsonEncode({'port': server.port, 'token': _dummyToken()});
      checkedBundle = false;
    });

    Future<void> connect({required bool retryable}) => IOOverrides.runZoned(
      () => expectLater(
        LocalHost().connect(),
        throwsA(
          isA<HostFailure>().having(
            (error) => error.retryable,
            'retryable',
            retryable,
          ),
        ),
      ),
      createFile: (path) {
        if (path.endsWith('derminal-host.exe')) checkedBundle = true;
        return _StartupFile(path, () => descriptor);
      },
    );

    test('a stale port serving HTTP still checks the bundled host', () async {
      server.listen((request) {
        request.response.statusCode = HttpStatus.notFound;
        unawaited(request.response.close());
      });
      await connect(retryable: true);
      expect(checkedBundle, isTrue);
    });

    test(
      'an unreadable protected token still checks the bundled host',
      () async {
        descriptor = jsonEncode({
          'port': server.port,
          'token': base64Encode([0]),
        });
        await connect(retryable: true);
        expect(checkedBundle, isTrue);
      },
    );

    for (final replaced in [true, false]) {
      test(
        'local denial retries only if the descriptor changed: $replaced',
        () async {
          server.listen((request) async {
            final socket = await WebSocketTransformer.upgrade(request);
            socket.listen((_) {
              if (replaced) {
                descriptor = jsonEncode({
                  'port': server.port,
                  'token': _dummyToken(),
                });
              }
              socket.add('{"t":"auth_fail"}');
            }, onDone: socket.close);
          });
          await connect(retryable: replaced);
          expect(checkedBundle, isFalse);
        },
      );
    }
  }, skip: !Platform.isWindows);
}
