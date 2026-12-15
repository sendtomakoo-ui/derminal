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
    final id = text(entry?['deviceId']);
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
  HostLink._(this._socket, this._client)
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
      throw const HostFailure('Invalid host address.', retryable: false);
    }
    // An empty trust store forces certificate verification through the pin, even
    // if an unrelated certificate would otherwise be trusted by the system.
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
      return HostLink._(socket, client);
    } catch (_) {
      abandoned = true;
      client.close(force: true);
      rethrow;
    }
  }

  final WebSocket _socket;
  final HttpClient _client;
  final StreamIterator<Object> events;
  bool _closed = false;

  void send(String type, [Json fields = const {}]) =>
      _socket.add(jsonEncode({'t': type, ...fields}));

  Future<Json> waitFor(Set<String> types, Duration timeout) async {
    final clock = Stopwatch()..start();
    while (await events.moveNext().timeout(timeout - clock.elapsed)) {
      final frame = events.current;
      if (frame is! String) {
        throw const HostFailure('Unexpected host response.');
      }
      final json = decodeFrame(frame);
      final type = json['t'];
      if (types.contains(type)) return json;
      if (type == 'auth_fail' || type == 'revoked') {
        throw const HostFailure(
          'This device is not authorized. Pair it again from the PC.',
          retryable: false,
        );
      }
      if (type == 'error') {
        throw const HostFailure('The host refused the request.');
      }
      if (clock.elapsed >= timeout) break;
    }
    throw const HostFailure('The host closed the connection.');
  }

  Future<Json> authenticate(PairedHost host) async {
    final hello = await waitFor({'hello'}, const Duration(seconds: 8));
    final nonce = text(hello['nonce']);
    if (nonce == null) throw const HostFailure('Host challenge is missing.');
    send('auth', {
      'deviceId': host.deviceId,
      'mac': authMac(host.secret, host.deviceId, nonce),
    });
    final result = await waitFor({'auth_ok'}, const Duration(seconds: 8));
    if (result['deviceId'] != host.deviceId) {
      throw const HostFailure(
        'Host returned an unexpected device identity.',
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
    send('pair_request', {
      'code': offer.code,
      'deviceName': deviceName,
      'platform': 'android',
      'secret': base64Encode(secret),
    });
    requested();
    final frame = await waitFor({'pair_result'}, const Duration(minutes: 5));
    final id = text(frame['deviceId']);
    if (frame['ok'] != true || id == null) {
      secret.fillRange(0, secret.length, 0);
      throw const HostFailure(
        'Pairing was not approved. Ask the PC for a new code.',
      );
    }
    return PairedHost(
      endpoint: offer.endpoint,
      fingerprint: offer.fingerprint,
      hostName: offer.hostName,
      deviceId: id,
      secret: secret,
    );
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

/// `WebSocket.connect` uses `openUrl` and otherwise would allow HTTP redirects.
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
      throw const HostFailure('Windows local app data is unavailable.');
    }
    final info = File('$localData/DERMINAL/host.json');
    if (await info.exists()) {
      try {
        final entry = jsonObject(jsonDecode(await info.readAsString()));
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
          link.send('local_auth', {'token': token});
          final auth = await link.waitFor({
            'auth_ok',
          }, const Duration(seconds: 5));
          return (link: link, auth: auth);
        } catch (_) {
          await link.close();
          rethrow;
        }
      } on SocketException {
        // A descriptor may outlive the host after an unclean shutdown.
      } on FileSystemException {
        // A starting host can replace the descriptor between exists and read.
      } on FormatException {
        throw const HostFailure('Could not read the Windows host descriptor.');
      }
    }
    final now = DateTime.now();
    if (_lastLaunch == null ||
        now.difference(_lastLaunch!) >= const Duration(seconds: 10)) {
      final exe = await _findExecutable();
      if (exe == null) {
        throw const HostFailure(
          'DERMINAL Host is not running. Install it alongside the interface.',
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
    throw const HostFailure('Waiting for DERMINAL Host to start.');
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
      throw const HostFailure(
        'Windows could not unlock this user’s DERMINAL host token.',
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
