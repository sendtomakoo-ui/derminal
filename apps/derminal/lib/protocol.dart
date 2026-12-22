import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

typedef Json = Map<String, Object?>;

Json? jsonObject(Object? value) => value is Json ? value : null;
String? text(Object? value) =>
    value is String && value.isNotEmpty ? value : null;
int? number(Object? value) => value is int && value >= 0 ? value : null;
List<Object?> values(Object? value) =>
    value is List<Object?> ? value : const [];
List<Json> objects(Object? value) => values(value).whereType<Json>().toList();
DateTime? timestamp(Object? value) =>
    value is String ? DateTime.tryParse(value) : null;

Json decodeFrame(String value) {
  final result = jsonObject(jsonDecode(value));
  if (result == null || text(result['t']) == null) {
    throw const FormatException('Invalid host message.');
  }
  return result;
}

String hexBytes(Iterable<int> bytes) =>
    bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();

String _formatUuid(List<int> bytes) {
  final hex = hexBytes(bytes);
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

final _uuidPattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

String? uuid(Object? value) {
  final id = text(value)?.toLowerCase();
  if (id == null || id == '00000000-0000-0000-0000-000000000000') return null;
  return _uuidPattern.hasMatch(id) ? id : null;
}

final _secureRandom = Random.secure();

Uint8List randomBytes(int count) => Uint8List.fromList(
  List<int>.generate(count, (_) => _secureRandom.nextInt(256)),
);

String newId() {
  final bytes = randomBytes(16);
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  return _formatUuid(bytes);
}

class OutputFrame {
  const OutputFrame._(this.sid, this.offset, this.bytes);

  factory OutputFrame.decode(List<int> input) {
    if (input.length < 25 || input[0] != 1) {
      throw const FormatException('Invalid terminal output frame.');
    }
    final data = input is Uint8List ? input : Uint8List.fromList(input);
    final offset = ByteData.sublistView(data).getUint64(17);
    if (offset < 0 || offset > 0x7fffffffffffffff - (data.length - 25)) {
      throw const FormatException('Terminal output offset is too large.');
    }
    return OutputFrame._(
      _formatUuid(Uint8List.sublistView(data, 1, 17)),
      offset,
      Uint8List.sublistView(data, 25),
    );
  }

  final String sid;
  final int offset;
  final Uint8List bytes;
}

class OutputOffset {
  int next = 0;

  void reset(int from) => next = from;

  /// A null result means there is a gap before this frame. Request a replay.
  List<int>? accept(int offset, List<int> bytes) {
    if (offset > next) return null;
    final overlap = next - offset;
    if (overlap >= bytes.length) return const [];
    next = offset + bytes.length;
    return overlap == 0 ? bytes : bytes.sublist(overlap);
  }
}

class ReconnectBackoff {
  ReconnectBackoff({double Function()? sample})
    : _sample = sample ?? Random().nextDouble;

  final double Function() _sample;
  int _step = 0;

  Duration next() {
    final base = 500 * (1 << _step);
    _step = min(_step + 1, 7);
    return Duration(
      milliseconds: min(30000, (base * (0.8 + 0.4 * _sample())).round()),
    );
  }

  void disconnectedAfter(Duration uptime) {
    if (uptime >= const Duration(seconds: 60)) _step = 0;
  }
}

class InputTracker {
  final _outstanding = <String, String>{};

  int get count => _outstanding.length;

  void sent(String id, String sid) => _outstanding[id] = sid;
  String? answered(String id) => _outstanding.remove(id);
  void forget(String sid) =>
      _outstanding.removeWhere((_, value) => value == sid);

  List<String> disconnect() {
    final sessions = _outstanding.values.toList(growable: false);
    _outstanding.clear();
    return sessions;
  }
}

bool isTailnetAddress(String host) {
  final parts = host.split('.');
  if (parts.length != 4 || parts.first != '100') return false;
  final octets = <int>[];
  for (final part in parts) {
    final octet = int.tryParse(part);
    if (octet == null || octet < 0 || octet > 255 || '$octet' != part) {
      return false;
    }
    octets.add(octet);
  }
  return octets[1] >= 64 && octets[1] <= 127;
}

final _fingerprintPattern = RegExp(r'^[a-fA-F0-9]{64}$');

bool matchesFingerprint(List<int> der, String pin) =>
    _fingerprintPattern.hasMatch(pin) &&
    sha256.convert(der).toString() == pin.toLowerCase();

String authMac(List<int> secret, String deviceId, String nonce) => Hmac(
  sha256,
  secret,
).convert(utf8.encode('derminal-auth-v1|$deviceId|$nonce')).toString();

class PairOffer {
  const PairOffer._(this.endpoint, this.fingerprint, this.code, this.hostName);

  factory PairOffer.parse(String raw) {
    const invalid = FormatException(
      'This is not a valid DERMINAL pairing code.',
    );
    if (raw.length > 2048) throw invalid;
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        uri.scheme != 'derminal' ||
        uri.host != 'pair' ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        uri.path.isNotEmpty ||
        uri.hasFragment) {
      throw invalid;
    }
    final fields = uri.queryParametersAll;
    if (fields.values.any((list) => list.length != 1)) throw invalid;
    final host = fields['h']?.single;
    final port = int.tryParse(fields['p']?.single ?? '');
    final fingerprint = fields['fp']?.single;
    final code = fields['c']?.single;
    final name = fields['n']?.single.trim();
    if (host == null ||
        !isTailnetAddress(host) ||
        port == null ||
        port < 1 ||
        port > 65535 ||
        fingerprint == null ||
        !_fingerprintPattern.hasMatch(fingerprint) ||
        code == null ||
        !RegExp(r'^[A-Z2-7]{26}$').hasMatch(code) ||
        name == null ||
        name.isEmpty ||
        name.length > 120) {
      throw invalid;
    }
    return PairOffer._(
      Uri(scheme: 'wss', host: host, port: port, path: '/v1'),
      fingerprint.toLowerCase(),
      code,
      name,
    );
  }

  final Uri endpoint;
  final String fingerprint;
  final String code;
  final String hostName;
}

const clientCapabilities = ['snapshot_pages'];

const _hostReasons = {
  'invalid_request': 'The host could not understand the request.',
  'input_too_large': 'Send a smaller selection of text.',
  'not_running': 'The session is no longer running.',
  'not_controller': 'Take control of this session first.',
  'input_busy': 'The terminal is busy. Try again in a moment.',
  'local_only': 'This action is available only on the host PC.',
  'read_only': 'This device has read-only access.',
  'unavailable': 'This action is currently unavailable.',
  'host_error': 'The host encountered an error. Try again.',
  'unknown_session': 'The host could not find this session.',
  'invalid_cwd': 'Choose an existing project folder on the host PC.',
  'cwd_not_approved': 'Approve this folder in Settings on the host PC first.',
  'claude_not_found': 'The host could not find Claude Code.',
  'hook_not_found': 'The host could not find the DERMINAL hook.',
  'claude_launch_failed': 'The host could not start Claude Code.',
  'cmd_requires_local_cwd': 'Choose a local folder for Command Prompt.',
  'session_live': 'This conversation is already running.',
  'unknown_resume_cwd': 'The host could not find the conversation’s folder.',
  'resume_cwd_mismatch': 'Resume this conversation in its original folder.',
  'resize_failed': 'The host could not resize the terminal.',
  'invalid_value': 'The host could not use this value.',
  'claude_name_unavailable': 'The name could not be saved in Claude. Send Claude a message, then try again.',
  'active': 'The session is active. To stop it, choose "Close session" again.',
  'tailnet_unavailable': 'Connect the host PC to Tailscale first.',
  'invalid_pair_decision': 'The host could not apply this pairing decision.',
  'unknown_device': 'The host could not find this device.',
  'invalid_approved_dirs': 'Check the list of approved folders.',
  'invalid_approved_dir': 'Choose an existing folder to approve.',
  'invalid_scrollback': 'Choose a valid scrollback size.',
  'invalid_startup': 'The host could not apply the startup setting.',
  'theme_too_large': 'The theme exceeds the 64 KiB sync limit.',
};

String hostReason(Object? code) =>
    _hostReasons[code] ?? 'The host could not complete the request.';

enum SessionKind { managed, resumed, powershell }

enum SessionActivity { claude, powershell, unknown }

enum ClaudeAccountState { loggedIn, loggedOut, unknown }

enum ClaudeAccountMethod { account, apiKey }

class ClaudeAccount {
  const ClaudeAccount([this.state = ClaudeAccountState.unknown, this.method]);

  factory ClaudeAccount.parse(Object? value) {
    final data = jsonObject(value);
    final state =
        ClaudeAccountState.values.asNameMap()[data?['state']] ??
        ClaudeAccountState.unknown;
    return ClaudeAccount(
      state,
      state == ClaudeAccountState.loggedIn
          ? ClaudeAccountMethod.values.asNameMap()[data?['method']]
          : null,
    );
  }

  final ClaudeAccountState state;
  final ClaudeAccountMethod? method;
}

enum SessionStatus {
  starting,
  running,
  working,
  waiting,
  approval,
  completed,
  stopped,
  error,
  disconnected;

  bool get isLive => switch (this) {
    starting || running || working || waiting || approval => true,
    _ => false,
  };

  bool get hasExitResult => this == completed || this == error;
  bool get needsCloseConfirmation => isLive;
  String get label => name[0].toUpperCase() + name.substring(1);

  static SessionStatus parse(Object? value) => values.firstWhere(
    (status) => status.name == value,
    orElse: () => disconnected,
  );
}

String folderName(String? path) {
  if (path == null) return 'No project';
  final parts = path.split(RegExp(r'[\\/]')).where((part) => part.isNotEmpty);
  return parts.isEmpty ? path : parts.last;
}

class Session {
  Session.fromJson(Json data)
    : sid =
          text(data['sid'])?.toLowerCase() ??
          (throw const FormatException('Session id missing.')),
      kind =
          SessionKind.values.asNameMap()[data['kind']] ?? SessionKind.managed,
      activity =
          SessionActivity.values.asNameMap()[data['activity']] ??
          SessionActivity.unknown,
      claudeSessionId = text(data['claudeSessionId']),
      cwd = text(data['cwd']),
      title = text(data['title']) ?? folderName(text(data['cwd'])),
      savedTitle = text(data['savedTitle']),
      group = text(data['group']),
      pinned = data['pinned'] == true,
      status = SessionStatus.parse(data['status']),
      startedAt = timestamp(data['startedAt']),
      lastActivity = timestamp(data['lastActivityAt']),
      model = text(data['model']),
      usage = jsonObject(data['usage']),
      controller = text(data['controller']),
      controllerName = text(data['controllerName']),
      controllerConnectionId = text(data['controllerConnectionId'])
          ?.toLowerCase(),
      cols = number(data['cols']),
      rows = number(data['rows']),
      exitCode = data['exitCode'] is int ? data['exitCode'] as int : null,
      reason = text(data['reason']),
      offset = number(data['offset']);

  final String sid;
  final SessionKind kind;
  final SessionActivity activity;
  final String? claudeSessionId;
  final String? cwd;
  final String title;

  /// The name that returns later. Only set while [title] is temporary.
  final String? savedTitle;
  final String? group;
  final bool pinned;
  final SessionStatus status;
  final DateTime? startedAt;
  final DateTime? lastActivity;
  final String? model;
  final Json? usage;
  final String? controller;
  final String? controllerName;
  final String? controllerConnectionId;
  final int? cols;
  final int? rows;
  final int? exitCode;
  final String? reason;
  final int? offset;
}

class SessionGroup {
  const SessionGroup(this.label, this.sessions);
  final String label;
  final List<Session> sessions;
}

List<SessionGroup> groupSessions(
  Iterable<Session> sessions, [
  String filter = '',
]) {
  final groups = <String, SessionGroup>{};
  final query = filter.trim().toLowerCase();
  for (final session in sessions) {
    if (query.isNotEmpty &&
        !<String?>[
          session.title,
          session.savedTitle,
          session.group,
          session.cwd,
        ].whereType<String>().any(
          (value) => value.toLowerCase().contains(query),
        )) {
      continue;
    }
    final group = session.group;
    final key = group == null
        ? 'directory:${session.cwd?.toLowerCase()}'
        : 'group:${group.toLowerCase()}';
    groups
        .putIfAbsent(
          key,
          () => SessionGroup(group ?? folderName(session.cwd), []),
        )
        .sessions
        .add(session);
  }
  for (final group in groups.values) {
    group.sessions.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });
  }
  return groups.values.toList()
    ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
}
