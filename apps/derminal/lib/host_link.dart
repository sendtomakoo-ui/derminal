import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'protocol.dart';

class HostFailure implements Exception {
  const HostFailure(this.message, {this.retryable = true});
  final String message;
  final bool retryable;
}

class PairedHost {
  const PairedHost({
    required this.endpoint,
    required this.fingerprint,
    required this.hostName,
    required this.deviceId,
    required this.secret,
  });

  factory PairedHost.decode(String data) {
    final entry = jsonObject(jsonDecode(data));
    final endpoint = Uri.tryParse(text(entry?['endpoint']) ?? '');
    final fingerprint = text(entry?['fingerprint']);
    final name = text(entry?['hostName']);
    final id = uuid(entry?['deviceId']);
    final secret = base64Decode(text(entry?['secret']) ?? '');
    if (endpoint == null ||
        endpoint.scheme != 'wss' ||
        !isTailnetAddress(endpoint.host) ||
        endpoint.path != '/v1' ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        endpoint.port < 1 ||
        endpoint.port > 65535 ||
        fingerprint == null ||
        !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(fingerprint) ||
        name == null ||
        id == null ||
        secret.length != 32) {
      throw const FormatException('Saved host is invalid.');
    }
    return PairedHost(
      endpoint: endpoint,
      fingerprint: fingerprint,
      hostName: name,
      deviceId: id,
      secret: secret,
    );
  }

  final Uri endpoint;
  final String fingerprint;
  final String hostName;
  final String deviceId;
  final Uint8List secret;

  String encode() => jsonEncode({
    'endpoint': endpoint.toString(),
    'fingerprint': fingerprint,
    'hostName': hostName,
    'deviceId': deviceId,
    'secret': base64Encode(secret),
  });
}

class HostLink {
  HostLink._(this._socket, this._client, this._local)
    : events = StreamIterator<Object>(_socket.cast<Object>());

  static Future<HostLink> open(Uri endpoint, {String? fingerprint}) async {
    final local = endpoint.scheme == 'ws' && endpoint.host == '127.0.0.1';
    final remote = endpoint.scheme == 'wss' && isTailnetAddress(endpoint.host);
    if (endpoint.path != '/v1' ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.hasFragment ||
        endpoint.hasQuery ||
        endpoint.port < 1 ||
        endpoint.port > 65535 ||
        !(local && fingerprint == null || remote && fingerprint != null)) {
      throw const HostFailure('The host address is invalid.', retryable: false);
    }
    // Ignore system trust roots so every remote certificate must match the pin.
    final client = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..connectionTimeout = const Duration(seconds: 6)
      ..findProxy = (_) => 'DIRECT';
    if (fingerprint != null) {
      client.badCertificateCallback = (certificate, host, port) =>
          host == endpoint.host &&
          port == endpoint.port &&
          matchesFingerprint(certificate.der, fingerprint);
    }
    var abandoned = false;
    try {
      final socket =
          await WebSocket.connect(
                endpoint.toString(),
                customClient: _UpgradeClient(client),
              )
              .then((socket) {
                if (abandoned) {
                  unawaited(socket.close());
                  throw const HostFailure('Host connection timed out.');
                }
                return socket;
              })
              .timeout(const Duration(seconds: 8));
      socket.pingInterval = const Duration(seconds: 10);
      return HostLink._(socket, client, local);
    } catch (_) {
      abandoned = true;
      client.close(force: true);
      rethrow;
    }
  }

  final WebSocket _socket;
  final HttpClient _client;
  final bool _local;
  final StreamIterator<Object> events;
  bool _closed = false;

  void send(String type, [Json fields = const {}]) {
    if (_closed || _socket.readyState != WebSocket.open) {
      throw const HostFailure('The host connection ended.');
    }
    _socket.add(jsonEncode({'t': type, ...fields}));
  }

  Future<Json> waitFor(Set<String> types, Duration timeout) async {
    final clock = Stopwatch()..start();
    while (await events.moveNext().timeout(timeout - clock.elapsed)) {
      final frame = events.current;
      if (frame is! String) {
        throw const HostFailure('The host sent an unexpected response.');
      }
      final json = decodeFrame(frame);
      final type = json['t'];
      if (types.contains(type)) return json;
      if (type == 'auth_fail' || type == 'revoked') {
        throw HostFailure(
          _local
              ? 'The host denied local access. Restart the host and reconnect.'
              : 'The host denied access. Pair this device again from your PC.',
          retryable: false,
        );
      }
      if (type == 'error') {
        throw const HostFailure('The host rejected the request.');
      }
      if (clock.elapsed >= timeout) break;
    }
    throw const HostFailure('The host closed the connection.');
  }

  Future<Json> authenticate(PairedHost host) async {
    final hello = await waitFor({'hello'}, const Duration(seconds: 8));
    final nonce = text(hello['nonce']);
    if (nonce == null || !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(nonce)) {
      throw const HostFailure('The host sent an invalid challenge.');
    }
    send('auth', {
      'clientCapabilities': clientCapabilities,
      'deviceId': host.deviceId,
      'mac': authMac(host.secret, host.deviceId, nonce),
    });
    final result = await waitFor({'auth_ok'}, const Duration(seconds: 8));
    if (result['deviceId'] != host.deviceId) {
      throw const HostFailure(
        'The host returned the wrong device ID.',
        retryable: false,
      );
    }
    return result;
  }

  Future<PairedHost> pair(
    PairOffer offer,
    String deviceName,
    void Function() requested,
  ) async {
    await waitFor({'hello'}, const Duration(seconds: 8));
    final secret = randomBytes(32);
    try {
      send('pair_request', {
        'code': offer.code,
        'deviceName': deviceName,
        'platform': 'android',
        'secret': base64Encode(secret),
      });
      requested();
      final frame = await waitFor({'pair_result'}, const Duration(minutes: 5));
      final id = uuid(frame['deviceId']);
      if (frame['ok'] != true || id == null) {
        throw const HostFailure(
          'The host did not approve pairing. Get a new code on your PC.',
        );
      }
      return PairedHost(
        endpoint: offer.endpoint,
        fingerprint: offer.fingerprint,
        hostName: offer.hostName,
        deviceId: id,
        secret: secret,
      );
    } catch (_) {
      secret.fillRange(0, secret.length, 0);
      rethrow;
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _client.close(force: true);
    await Future.wait<void>([
      events.cancel(),
      _socket.close().then<void>((_) {}),
    ]).timeout(const Duration(seconds: 1), onTimeout: () => <void>[]);
  }
}

/// Disable HTTP redirects for the `openUrl` call in `WebSocket.connect`.
class _UpgradeClient implements HttpClient {
  const _UpgradeClient(this._client);

  final HttpClient _client;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async =>
      (await _client.openUrl(method, url))..followRedirects = false;

  @override
  Never noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Only a direct WebSocket upgrade is supported.');
}

class LocalHost {
  DateTime? _lastLaunch;

  Future<({HostLink link, Json auth})> connect() async {
    final localData = Platform.environment['LOCALAPPDATA'];
    if (localData == null) {
      throw const HostFailure('Windows has no path for local app data.');
    }
    final info = File('$localData/DERMINAL/host.json');
    if (await info.exists()) {
      try {
        final descriptor = await info.readAsString();
        final entry = jsonObject(jsonDecode(descriptor));
        final port = number(entry?['port']);
        final protected = text(entry?['token']);
        if (port == null || port < 1 || port > 65535 || protected == null) {
          throw const FormatException('Local host descriptor incomplete.');
        }
        final token = _unprotect(base64Decode(protected));
        final link = await HostLink.open(
          Uri(scheme: 'ws', host: '127.0.0.1', port: port, path: '/v1'),
        );
        try {
          link.send('local_auth', {
            'token': token,
            'clientCapabilities': clientCapabilities,
          });
          final auth = await link.waitFor({
            'auth_ok',
          }, const Duration(seconds: 5));
          return (link: link, auth: auth);
        } catch (error) {
          await link.close();
          // A host restart can rotate the token during local authentication.
          if (error is HostFailure &&
              !error.retryable &&
              await info.readAsString() != descriptor) {
            throw const HostFailure('The local host changed. Reconnecting.');
          }
          rethrow;
        }
      } on SocketException {
        // The connection file can remain after an unclean shutdown.
      } on WebSocketException {
        // A different HTTP service may now own the old port.
      } on FileSystemException {
        // At startup the host can replace the file between the check and the read.
      } on FormatException {
        // Starting the bundled host replaces a corrupt descriptor atomically.
      }
    }
    final now = DateTime.now();
    if (_lastLaunch == null ||
        now.difference(_lastLaunch!) >= const Duration(seconds: 10)) {
      final exe = await _findExecutable();
      if (exe == null) {
        throw const HostFailure(
          'The host is not running. Install it with the Windows app.',
        );
      }
      _lastLaunch = now;
      await Process.start(
        exe.path,
        const [],
        workingDirectory: exe.parent.path,
        mode: ProcessStartMode.detached,
      );
    }
    throw const HostFailure('DERMINAL is waiting for the host to start.');
  }

  Future<File?> _findExecutable() async {
    final bundle = File(Platform.resolvedExecutable).parent;
    final installed = File('${bundle.path}/host/derminal-host.exe');
    if (await installed.exists()) return installed;

    final path = bundle.path.replaceAll('\\', '/');
    final sourceBuild = RegExp(
      r'/apps/derminal/build/windows/(x64|arm64)/runner/(debug|profile|release)$',
      caseSensitive: false,
    ).firstMatch(path);
    if (sourceBuild == null) return null;
    final repo = path.substring(0, sourceBuild.start);
    final arch = sourceBuild.group(1)!.toLowerCase();
    final published = File(
      '$repo/host/src/Derminal.Host/bin/Release/'
      'net10.0-windows/win-$arch/publish/derminal-host.exe',
    );
    return await published.exists() ? published : null;
  }
}

final class _DataBlob extends Struct {
  @Uint32()
  external int length;
  external Pointer<Uint8> bytes;
}

typedef _UnprotectNative = Int32 Function(
  Pointer<_DataBlob>,
  Pointer<Pointer<Utf16>>,
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<Void>,
  Uint32,
  Pointer<_DataBlob>,
);
typedef _UnprotectDart = int Function(
  Pointer<_DataBlob>,
  Pointer<Pointer<Utf16>>,
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<Void>,
  int,
  Pointer<_DataBlob>,
);
typedef _LocalFreeNative = Pointer<Void> Function(Pointer<Void>);

String _unprotect(Uint8List encrypted) {
  if (encrypted.isEmpty || encrypted.length > 4096) {
    throw const FormatException('Invalid DPAPI data.');
  }
  final unprotect = DynamicLibrary.open('crypt32.dll')
      .lookupFunction<_UnprotectNative, _UnprotectDart>('CryptUnprotectData');
  final free = DynamicLibrary.open('kernel32.dll')
      .lookupFunction<_LocalFreeNative, Pointer<Void> Function(Pointer<Void>)>(
        'LocalFree',
      );
  final source = calloc<_DataBlob>();
  final result = calloc<_DataBlob>();
  final bytes = calloc<Uint8>(encrypted.length);
  try {
    bytes.asTypedList(encrypted.length).setAll(0, encrypted);
    source.ref
      ..length = encrypted.length
      ..bytes = bytes;
    const noUi = 1; // CRYPTPROTECT_UI_FORBIDDEN
    if (unprotect(source, nullptr, nullptr, nullptr, nullptr, noUi, result) ==
        0) {
      throw const FormatException(
        'Windows could not decrypt the host token for this account.',
      );
    }
    final plaintext = result.ref.bytes.asTypedList(result.ref.length);
    try {
      return utf8.decode(plaintext);
    } finally {
      plaintext.fillRange(0, plaintext.length, 0);
    }
  } finally {
    if (result.ref.bytes != nullptr) free(result.ref.bytes.cast());
    calloc.free(bytes);
    calloc.free(source);
    calloc.free(result);
  }
}
