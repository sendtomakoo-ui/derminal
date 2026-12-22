import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppLifecycleState;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';

import 'host_link.dart';
import 'motion.dart';
import 'protocol.dart';
import 'stay_connected.dart';
import 'theme_spec.dart';

final appProvider = Provider<AppState>((ref) {
  final state = AppState(desktop: Platform.isWindows);
  ref.onDispose(state.dispose);
  unawaited(state.initialize());
  return state;
});

enum LinkStatus {
  loading,
  unpaired,
  connecting,
  online,
  retrying,
  blocked,
  stopped,
}

// xterm 4.0.0 encodes the wheel as 68/69 (Shift+wheel) instead of 64/65.
// Leave mode selection, non-wheel input and coordinates to xterm.
class _MouseHandler extends TerminalMouseHandler {
  const _MouseHandler();

  @override
  String? call(TerminalMouseEvent event) {
    final report = defaultMouseHandler(event);
    if (report == null || !event.button.isWheel) return report;
    final button = event.button.id & ~4;
    return switch (event.state.mouseReportMode) {
      MouseReportMode.sgr => report.replaceFirst(
        '${event.button.id};',
        '$button;',
      ),
      MouseReportMode.urxvt => report.replaceFirst(
        '${32 + event.button.id};',
        '${32 + button};',
      ),
      _ => report.replaceRange(3, 4, String.fromCharCode(32 + button)),
    };
  }
}

class _NewlineHandler implements TerminalInputHandler {
  const _NewlineHandler();

  @override
  String? call(TerminalKeyboardEvent event) {
    if (!event.ctrl &&
        (event.shift || event.alt) &&
        (event.key == TerminalKey.enter ||
            event.key == TerminalKey.numpadEnter)) {
      return '\x1b\r';
    }
    return null;
  }
}

class TerminalSession {
  TerminalSession(this._output, this._resize, this._maxLines, this._desktop) {
    reset(0);
  }

  final void Function(String) _output;
  final void Function(int, int) _resize;
  final bool _desktop;
  int _maxLines;
  late Terminal terminal;
  final TerminalController controller = TerminalController();
  final OutputOffset offset = OutputOffset();
  late ByteConversionSink _utf8;
  int _cols = 80;
  int _rows = 24;
  bool _reading = false;
  bool _sizing = false;
  bool awaitingReplay = false;
  bool earlierOutputTrimmed = false;
  int? restoreOffset;
  double? restoreGap;

  void reset(int from, {int? maxLines}) {
    _maxLines = maxLines ?? _maxLines;
    offset.reset(from);
    earlierOutputTrimmed = from > 0;
    awaitingReplay = false;
    controller.clearSelection();
    terminal = Terminal(
      maxLines: _maxLines,
      mouseHandler: const _MouseHandler(),
      inputHandler: const CascadeInputHandler([
        _NewlineHandler(),
        defaultInputHandler,
      ]),
      platform: _desktop
          ? TerminalTargetPlatform.windows
          : TerminalTargetPlatform.android,
    )..resize(_cols, _rows);
    terminal.onOutput = (data) {
      if (_reading) {
        return; // Do not send replies to replayed ANSI status queries.
      }
      _output(data);
    };
    terminal.onResize = (cols, rows, _, _) {
      _cols = cols;
      _rows = rows;
      if (!_sizing) _resize(cols, rows);
    };
    _utf8 = const Utf8Decoder(allowMalformed: true).startChunkedConversion(
      StringConversionSink.fromStringSink(
        _TerminalWriter((value) => terminal.write(value)),
      ),
    );
  }

  void setHostSize(int? cols, int? rows) {
    if (cols == null ||
        rows == null ||
        cols < 1 ||
        rows < 1 ||
        cols > 4096 ||
        rows > 4096 ||
        rows > _maxLines ||
        cols == _cols && rows == _rows) {
      return;
    }
    _sizing = true;
    try {
      terminal.resize(cols, rows);
    } finally {
      _sizing = false;
    }
  }

  bool write(OutputFrame frame) {
    final data = offset.accept(frame.offset, frame.bytes);
    if (data == null) return false;
    if (data.isEmpty) return true;
    awaitingReplay = false;
    _reading = true;
    try {
      _utf8.add(data);
    } finally {
      _reading = false;
    }
    return true;
  }
}

class _TerminalWriter implements StringSink {
  const _TerminalWriter(this._write);
  final void Function(String) _write;

  @override
  void write(Object? value) => _write(value.toString());
  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) =>
      _write(objects.join(separator));
  @override
  void writeCharCode(int charCode) => _write(String.fromCharCode(charCode));
  @override
  void writeln([Object? value = '']) => _write('$value\n');
}

class AppState extends ChangeNotifier {
  AppState({required this.desktop, LocalHost? localHost})
    : _localHost = localHost ?? LocalHost();
  final bool desktop;
  late final _prefs = SharedPreferencesAsync();
  final _storage = const FlutterSecureStorage();
  final LocalHost _localHost;
  final _backoff = ReconnectBackoff();
  final _inputs = InputTracker();
  // Only the latest Compose edit per session, in memory. A queued draft stays
  // hidden until its own input fails; typing again supersedes that ID.
  final _drafts = <String, ({String text, String? pending})>{};
  final _notifications = FlutterLocalNotificationsPlugin();
  StayConnected? _stayConnected;
  StayConnected get _service => _stayConnected ??= StayConnected(
    prefs: _prefs,
    notifications: _androidNotifications,
    changed: _changed,
    alert: _alert,
  );
  final _biometrics = LocalAuthentication();
  final _requests = <String, Timer>{};
  final _subscribed = <String>{};
  final _terminals = <String, TerminalSession>{};
  final _replays = <String, TerminalSession>{};
  final _pages = <String, Session>{};
  final _pageChanges = <String, Session?>{};
  bool _paging = false;
  Set<String> _capabilities = const {};
  ClaudeAccount claudeAccount = const ClaudeAccount();
  bool hostSupports(String cap) => _capabilities.contains(cap);
  final _sentSize = <String, (int, int)>{};

  final sessions = <String, Session>{};
  final tabs = <String>[];
  final pendingPairs = <String, Json>{};
  final unconfirmed = <String, int>{};
  final rejected = <String, String>{};
  List<Json> external = const [];
  List<Json> resumable = const [];
  List<Json> devices = const [];
  List<Json> audit = const [];
  List<String> approvedDirs = const [];
  bool? remoteListening;
  String? remoteAddress;
  bool? atLogin;
  int? hostScrollback;
  bool gotSessions = false;
  bool discoveryLoaded = false;
  bool devicesLoaded = false;
  bool auditLoaded = false;
  int? _auditBefore;
  bool get hasOlderAudit =>
      hostSupports('audit_paging') && _auditBefore != null;

  void loadAudit({bool older = false}) {
    if (older && !hasOlderAudit) return;
    final cursor = _auditBefore;
    if (!older) _auditBefore = null;
    request('audit', {'limit': 150, if (older) 'before': cursor});
  }

  LinkStatus status = LinkStatus.loading;
  String? statusDetail;
  DateTime? retryAt;
  String? deviceId;
  String? connectionId;
  bool readOnly = false;
  String? selected;
  String? split;
  bool splitVertical = true;
  double splitFraction = .5;
  String? focusedPane;
  bool windowFocused = true;
  final _mutedSessions = <String>{};
  final _idleAlerts = <String, Stopwatch>{};
  ThemeSpec _themeSpec = ThemeSpec.dark;
  ThemeSpec get themeSpec => _themeSpec;
  bool get dark => _themeSpec.isDark;
  double get fontSize => _themeSpec.fontSize;
  List<ThemeSpec> _customThemes = const [];
  List<ThemeSpec> get customThemes => _customThemes;
  bool _themeSyncEnabled = true;
  bool get syncTheme => _themeSyncEnabled && hostSupports('theme_sync');
  MotionPreference _motion = MotionPreference.system;
  MotionPreference get motion => _motion;
  int scrollback = 10000;
  bool locked = false;
  bool useBiometrics = false;
  bool notifyTransitions = false;
  bool mobileTerminal = false;
  bool pairing = false;
  String? pairProgress;
  String? pairUri;
  DateTime? pairExpires;
  ({String sid, String id})? controlDenial;
  int alertSerial = 0;
  String? alert;

  PairedHost? _paired;
  HostLink? _link;
  HostLink? _pairLink;
  Timer? _retry;
  Timer? _refresh;
  Timer? _persist;
  Timer? _stopWait;
  Stopwatch? _uptime;
  StreamSubscription<List<ConnectivityResult>>? _network;
  int _epoch = 0;
  int _pairEpoch = 0;
  bool _disposed = false;
  bool _ranNotificationSetup = false;
  final _scrollGaps = <String, double>{};
  double _savedGap = 0;
  int? _savedOffset;
  String? _restoredSid;
  String? _savedLayout;
  bool _layoutReady = false;
  String? _launchSid;
  bool _discoveryOpen = false;

  bool get online => status == LinkStatus.online;
  bool get stopping => _stopWait != null;
  String? get hostName => _paired?.hostName;
  bool get paired => _paired != null;
  bool get canWrite => online && !readOnly;
  Session? get current => sessions[selected];
  TerminalSession? get currentTerminal => _terminals[selected];
  TerminalSession? terminalFor(String sid) => _terminals[sid];
  bool controls(Session session) =>
      canWrite &&
      session.status.isLive &&
      connectionId != null &&
      session.controllerConnectionId == connectionId;
  SessionStatus shownStatus(Session session) => !online && session.status.isLive
      ? SessionStatus.disconnected
      : session.status;

  Future<void> initialize() async {
    final previousAlert = alertSerial;
    final initialPairEpoch = _pairEpoch;
    try {
      if (!desktop) {
        useBiometrics = await _prefs.getBool('biometric') ?? false;
        locked = useBiometrics;
        await _secureWindow();
      }
      await _loadThemes();
      scrollback = (await _prefs.getInt('scrollback') ?? 10000).clamp(
        1000,
        50000,
      );
      final motion = await _prefs.getString('motion');
      _motion =
          MotionPreference.values.asNameMap()[motion] ??
          MotionPreference.system;
      _restoredSid = await _prefs.getString('selected');
      _mutedSessions.addAll(
        await _prefs.getStringList('mutedSessions') ?? const [],
      );
      if (desktop) _savedLayout = await _prefs.getString('desktopLayout');
      _savedGap = (await _prefs.getDouble('scrollGap') ?? 0).clamp(0, 1000000);
      _savedOffset = await _prefs.getInt('viewOffset');
      mobileTerminal = await _prefs.getBool('mobileTerminal') ?? false;
      if (!desktop) {
        notifyTransitions = await _prefs.getBool('notifications') ?? false;
        await _changePairStorage(() async {
          if (await _prefs.getBool(_pendingDeletion) == true) {
            await _deletePairing(retry: true);
            return;
          }
          final saved = await _storage.read(key: 'pairedHost');
          if (!_disposed && initialPairEpoch == _pairEpoch && saved != null) {
            _paired = PairedHost.decode(saved);
          }
        });
        if (_disposed) return;
        await _service.restore(paired: paired);
        if (_disposed) return;
        _network = Connectivity().onConnectivityChanged.listen((results) {
          if (results.any((value) => value != ConnectivityResult.none)) {
            onForeground();
          }
        }, onError: (Object _) {});
        await _initializeNotifications();
      } else if (defaultTargetPlatform == TargetPlatform.windows) {
        try {
          await _initializeNotifications();
        } catch (_) {
          // Windows notifications are optional; the in-app toast still works.
        }
      }
    } catch (_) {
      if (previousAlert == alertSerial) {
        _alert(
          'DERMINAL could not load your preferences. Check Settings or pair again.',
        );
      }
    }
    if (_disposed) return;
    if (!desktop && _paired == null) {
      status = LinkStatus.unpaired;
      _changed();
      return;
    }
    unawaited(_connect());
  }

  bool get stayConnected => _stayConnected?.enabled ?? false;
  bool get stayConnectedStarted => _stayConnected?.started ?? false;

  // Connectivity changes can call onForeground even while Android is paused.
  // Only real lifecycle events may make a service launch eligible.
  void setServiceLifecycle(AppLifecycleState? state) {
    windowFocused = state == null || state == AppLifecycleState.resumed;
    if (!desktop && !_disposed) unawaited(_service.setLifecycle(state));
  }

  void _updateServiceLink() {
    if (desktop || _disposed) return;
    unawaited(
      _service.setLink(
        paired: paired,
        online: online && !locked,
        blocked: status == LinkStatus.blocked || status == LinkStatus.stopped,
      ),
    );
  }

  Future<void> setStayConnected(bool value) async {
    if (desktop || _disposed) return;
    if (value) {
      if (!paired || !online || locked) return;
      _updateServiceLink();
    }
    await _service.setEnabled(value);
  }

  Future<AndroidFlutterLocalNotificationsPlugin?>
  _androidNotifications() async {
    await _initializeNotifications();
    if (!_ranNotificationSetup) return null;
    return _notifications
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
  }

  Future<void> _initializeNotifications() async {
    if (_ranNotificationSetup) return;
    final initialized = await _notifications.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('ic_stat_derminal'),
        windows: WindowsInitializationSettings(
          appName: 'DERMINAL',
          appUserModelId: 'Derminal.Desktop',
          guid: '55be4461-c705-447a-b1a2-869473b778dc',
        ),
      ),
      onDidReceiveNotificationResponse: (response) =>
          _openNotification(response.payload),
    );
    if (initialized != true) return;
    _ranNotificationSetup = true;
    final launch = await _notifications.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp ?? false) {
      _openNotification(launch?.notificationResponse?.payload);
    }
  }

  void _openNotification(String? sid) {
    if (_disposed || sid == null || sid.isEmpty) return;
    if (sessions.containsKey(sid)) {
      select(sid);
    } else if (!gotSessions) {
      _launchSid = sid;
    }
  }

  Future<void> setNotifications(bool value) async {
    if (value) {
      try {
        final android = await _androidNotifications();
        if (await android?.requestNotificationsPermission() != true) {
          _alert(
            'Android did not allow notifications. Check notification settings for DERMINAL.',
          );
          return;
        }
      } catch (_) {
        _alert('DERMINAL could not turn on notifications.');
        return;
      }
    }
    notifyTransitions = value;
    _changed();
    _save(() => _prefs.setBool('notifications', value));
  }

  bool isMuted(String sid) => _mutedSessions.contains(sid);

  void setMuted(String sid, bool muted) {
    if (!sessions.containsKey(sid) || locked) return;
    if (muted) {
      _mutedSessions.add(sid);
    } else {
      _mutedSessions.remove(sid);
    }
    _saveMutes();
    _changed();
  }

  void _saveMutes() => _save(
    () => _prefs.setStringList('mutedSessions', _mutedSessions.toList()),
  );

  Future<void> _notify(Session previous, Session next) async {
    if (!online ||
        !previous.status.isLive ||
        previous.status == next.status ||
        isMuted(next.sid) ||
        (!desktop && !notifyTransitions)) {
      return;
    }
    final focused = desktop && focusedPane == split && split != null
        ? split
        : selected;
    if (windowFocused &&
        !locked &&
        (desktop || mobileTerminal) &&
        focused == next.sid) {
      return;
    }
    final title = switch (next.status) {
      SessionStatus.approval => 'The session needs approval.',
      SessionStatus.waiting => 'The session is waiting for input.',
      SessionStatus.running when previous.status == SessionStatus.working =>
        'The session is ready for input.',
      SessionStatus.completed => 'The session finished.',
      SessionStatus.error => 'The session exited with an error.',
      _ => null,
    };
    if (title == null) return;
    if (next.status == SessionStatus.running ||
        next.status == SessionStatus.waiting) {
      final last = _idleAlerts[next.sid];
      if (last != null && last.elapsed < const Duration(seconds: 10)) return;
      _idleAlerts[next.sid] = Stopwatch()..start();
    } else {
      // An approval or exit is a distinct event, not an idle flap.
      _idleAlerts.remove(next.sid);
    }
    if (desktop) {
      _alert('${next.title}\n$title');
      if (windowFocused) return;
    }
    if (!_ranNotificationSetup) return;
    final approval = next.status == SessionStatus.approval;
    try {
      await _notifications.show(
        id: next.sid.hashCode & 0x7fffffff,
        title: title,
        body: 'Open DERMINAL to view the session.',
        notificationDetails: NotificationDetails(
          windows: const WindowsNotificationDetails(),
          android: AndroidNotificationDetails(
            'session_state',
            'Session updates',
            icon: 'ic_stat_derminal',
            importance: approval
                ? Importance.high
                : Importance.defaultImportance,
            priority: approval ? Priority.high : Priority.defaultPriority,
            visibility: NotificationVisibility.private,
          ),
        ),
        payload: next.sid,
      );
    } catch (_) {
      if (!desktop) _alert('Android could not show a session notification.');
    }
  }

  Future<void> _secureWindow() async {
    if (desktop) return;
    try {
      await const MethodChannel('derminal/window')
          .invokeMethod<void>('setSecure', useBiometrics);
    } on MissingPluginException {
      // Only Android provides window protection.
    } on PlatformException {
      _alert('Android could not change screenshot protection.');
    }
  }

  Future<bool> _verifyDevice() async {
    try {
      if (!await _biometrics.isDeviceSupported()) {
        _alert('Set up a screen lock in Android settings.');
        return false;
      }
      return await _biometrics.authenticate(
        localizedReason: 'Unlock DERMINAL',
        biometricOnly: false,
      );
    } catch (_) {
      _alert('Android could not verify your identity. Try again.');
      return false;
    }
  }

  Future<void> setBiometrics(bool value) async {
    if (value && !await _verifyDevice()) return;
    useBiometrics = value;
    await _secureWindow();
    _changed();
    _save(() => _prefs.setBool('biometric', value));
  }

  Future<void> unlock() async {
    if (await _verifyDevice()) {
      locked = false;
      if (paired) _updateServiceLink();
      _changed();
    }
  }

  void onBackground() {
    if (useBiometrics && !locked) {
      locked = true;
      if (paired) _updateServiceLink();
      _changed();
    }
    _flushView();
  }

  void onForeground() {
    if (status == LinkStatus.retrying) retryNow();
  }

  void retryNow() {
    if (_disposed ||
        online ||
        status == LinkStatus.connecting ||
        (!desktop && !paired)) {
      return;
    }
    _retry?.cancel();
    unawaited(_connect());
  }

  Future<void> _connect() async {
    final epoch = ++_epoch;
    status = LinkStatus.connecting;
    statusDetail = null;
    retryAt = null;
    _changed();
    HostLink? link;
    try {
      final Json auth;
      if (desktop) {
        final connection = await _localHost.connect();
        link = connection.link;
        auth = connection.auth;
      } else {
        final host = _paired;
        if (host == null) return;
        link = await HostLink.open(
          host.endpoint,
          fingerprint: host.fingerprint,
        );
        if (epoch != _epoch || _disposed) return;
        _link = link;
        auth = await link.authenticate(host);
      }
      if (epoch != _epoch || _disposed) return;
      final id = uuid(auth['connectionId']);
      final expectedDevice = desktop ? 'local' : _paired?.deviceId;
      if (id == null ||
          auth['deviceId'] != expectedDevice ||
          auth['readOnly'] is! bool) {
        throw const HostFailure(
          'The host returned invalid access details.',
          retryable: false,
        );
      }
      deviceId = expectedDevice;
      connectionId = id;
      readOnly = auth['readOnly'] as bool;
      final dirs = auth['approvedDirs'];
      if (dirs != null) {
        approvedDirs = values(dirs).whereType<String>().toList();
      }
      _link = link;
      _uptime = Stopwatch()..start();
      _subscribed.clear();
      _sentSize.clear();
      status = LinkStatus.online;
      _readHostFeatures(auth);
      _updateServiceLink();
      gotSessions = false;
      request('list');
      if (desktop) request('settings_get');
      if (_discoveryOpen) request('discover');
      if (epoch != _epoch || _disposed) return;
      if (desktop) {
        _refresh = Timer.periodic(const Duration(seconds: 15), (_) {
          request('settings_get');
        });
      }
      _changed();
      while (await link.events.moveNext()) {
        if (epoch != _epoch || _disposed) return;
        final raw = link.events.current;
        if (raw is String) {
          _receive(decodeFrame(raw));
        } else if (raw is List<int>) {
          _receiveOutput(OutputFrame.decode(raw));
        }
      }
      throw const HostFailure('The host connection ended.');
    } catch (error) {
      if (epoch == _epoch && !_disposed) _connectionLost(error);
    } finally {
      if (link != null) {
        if (identical(_link, link)) _link = null;
        await _close(link);
      }
    }
  }

  void _readHostFeatures(Json frame) {
    if (frame.containsKey('claudeAccount')) {
      claudeAccount = ClaudeAccount.parse(frame['claudeAccount']);
    }
    final caps = frame['capabilities'] ?? frame['hostCapabilities'];
    if (caps is List) {
      final wasSyncing = syncTheme;
      _capabilities = caps.whereType<String>().toSet();
      // Send last: request can synchronously fail and clear connection state.
      if (!wasSyncing && syncTheme) request('theme_get');
    }
  }

  void _clearConnection() {
    _epoch++;
    _capabilities = const {};
    controlDenial = null;
    claudeAccount = const ClaudeAccount();
    _pages.clear();
    _pageChanges.clear();
    _paging = false;
    _discardReplays();
    _link = null;
    _retry?.cancel();
    retryAt = null;
    _refresh?.cancel();
    _uptime = null;
    connectionId = null;
    deviceId = null;
    readOnly = false;
    gotSessions = false;
    _subscribed.clear();
    _sentSize.clear();
    for (final timer in _requests.values) {
      timer.cancel();
    }
    _requests.clear();
    pairUri = null;
    pairExpires = null;
    pendingPairs.clear();
    remoteListening = null;
    remoteAddress = null;
    atLogin = null;
    hostScrollback = null;
    approvedDirs = const [];
    devices = const [];
    audit = const [];
    _auditBefore = null;
    external = const [];
    resumable = const [];
    devicesLoaded = false;
    auditLoaded = false;
    discoveryLoaded = false;
  }

  void _connectionLost(Object error) {
    final pendingRequest = _requests.isNotEmpty;
    _backoff.disconnectedAfter(_uptime?.elapsed ?? Duration.zero);
    _clearConnection();
    _flushView();
    for (final sid in _inputs.disconnect()) {
      final draft = _drafts[sid];
      if (draft != null && draft.pending != null) {
        setComposeDraft(sid, draft.text);
      }
      unconfirmed.update(sid, (count) => count + 1, ifAbsent: () => 1);
    }
    statusDetail = switch (error) {
      HostFailure(:final message) => message,
      HandshakeException() => 'DERMINAL could not verify the host certificate. Check pairing on your PC.',
      FormatException() => 'The host sent an invalid response.',
      _ =>
        desktop
            ? 'DERMINAL could not connect to the host on this PC.'
            : 'DERMINAL could not connect to the host over Tailscale.',
    };
    if (stopping) {
      _stopWait?.cancel();
      _stopWait = null;
      status = LinkStatus.stopped;
      statusDetail = 'The host disconnected after the stop request.';
    } else if (error is HostFailure && !error.retryable) {
      status = LinkStatus.blocked;
    } else {
      status = LinkStatus.retrying;
      final delay = _backoff.next();
      retryAt = DateTime.now().add(delay);
      _retry = Timer(delay, retryNow);
    }
    _updateServiceLink();
    if (pendingRequest) {
      _alert(
        'DERMINAL received no reply to your session request. Check the session list before you try again.',
      );
    } else {
      _changed();
    }
  }

  void _receiveOutput(OutputFrame frame) {
    if (!_subscribed.contains(frame.sid)) return;
    final cached = _terminals[frame.sid];
    if (cached == null) return;
    final terminal = _replays[frame.sid] ?? cached;
    final before = terminal.offset.next;
    if (terminal.write(frame)) {
      if (terminal != cached) {
        // A reset or duplicate frame alone does not count as replay progress.
        if (terminal.offset.next == before ||
            terminal.offset.next < cached.offset.next) {
          return;
        }
        _replays.remove(frame.sid);
        _terminals[frame.sid] = terminal;
        _retire(cached);
        _changed();
      }
      if (frame.sid == selected) _persistView();
    } else if (!terminal.awaitingReplay) {
      terminal.awaitingReplay = true;
      request('subscribe', {'sid': frame.sid, 'from': terminal.offset.next});
    }
  }

  void _updateSession(Session item) {
    sessions[item.sid] = item;
    if (!controls(item)) {
      _sentSize.remove(item.sid);
      _terminals[item.sid]?.setHostSize(item.cols, item.rows);
      _replays[item.sid]?.setHostSize(item.cols, item.rows);
    }
  }

  void _receive(Json frame) {
    switch (frame['t']) {
      case 'sessions':
        final raw = frame['items'];
        if (raw is! List || raw.any((item) => item is! Json)) {
          throw const FormatException('Invalid session list.');
        }
        for (final item in raw.cast<Json>().map(Session.fromJson)) {
          _pages[item.sid] = item;
        }
        _paging = frame['more'] == true;
        if (_paging) return;
        // Updates can interleave with pages. Never resurrect a removed item.
        for (final change in _pageChanges.entries) {
          final item = change.value;
          if (item == null) {
            _pages.remove(change.key);
          } else {
            _pages[change.key] = item;
          }
        }
        _pageChanges.clear();
        final old = sessions.keys.toSet();
        sessions.clear();
        for (final item in _pages.values) {
          _updateSession(item);
          old.remove(item.sid);
        }
        _pages.clear();
        for (final sid in old) {
          _remove(sid);
        }
        if (desktop && !_layoutReady) _restoreLayout();
        if (_mutedSessions.any((sid) => !sessions.containsKey(sid))) {
          _mutedSessions.retainAll(sessions.keys);
          _saveMutes();
        }
        gotSessions = true;
        final launch = sessions.containsKey(_launchSid) ? _launchSid : null;
        final restore = launch ?? selected ?? _restoredSid;
        if (restore != null && sessions.containsKey(restore)) {
          select(
            restore,
            openOnMobile: launch != null || mobileTerminal,
            restoring: restore == _restoredSid,
          );
        } else if (desktop && selected == null && sessions.isNotEmpty) {
          select(tabs.firstOrNull ?? split ?? sessions.values.first.sid);
        }
        _launchSid = null;
        _restoredSid = null;
        if (desktop && selected == null) _persistView();
        _syncSubscriptions();
      case 'session_update':
        final data = jsonObject(frame['item']);
        if (data == null) return;
        final item = Session.fromJson(data);
        if (_paging) _pageChanges[item.sid] = item;
        final previous = sessions[item.sid];
        _updateSession(item);
        if (gotSessions && previous != null) unawaited(_notify(previous, item));
        _syncSubscriptions();
      case 'session_removed':
        final sid = text(frame['sid']);
        if (sid != null) {
          if (_paging) _pageChanges[sid.toLowerCase()] = null;
          _remove(sid.toLowerCase());
          if (_mutedSessions.remove(sid.toLowerCase())) _saveMutes();
        }
        _syncSubscriptions();
        _persistView();
      case 'reset':
        final sid = text(frame['sid'])?.toLowerCase();
        final from = number(frame['from']);
        if (from != null && _subscribed.contains(sid)) {
          (_replays[sid] ?? _terminals[sid])?.reset(from);
          _persistView();
        }
      case 'ack' || 'nack':
        final id = text(frame['id']) ?? '';
        final sid = _inputs.answered(id);
        if (sid == null) return;
        final draft = _drafts[sid];
        if (draft != null && draft.pending == id) {
          setComposeDraft(sid, frame['t'] == 'ack' ? '' : draft.text);
        }
        if (frame['t'] == 'ack') return;
        rejected[sid] = hostReason(frame['reason']);
      case 'created':
        _requests.remove(frame['id'])?.cancel();
        final sid = text(frame['sid'])?.toLowerCase();
        if (sid != null) {
          if (sessions.containsKey(sid)) {
            select(sid);
          } else {
            _launchSid = sid;
            request('list');
          }
        }
      case 'discovered':
        external = objects(frame['live']);
        resumable = objects(frame['resumable']);
        discoveryLoaded = true;
      case 'theme':
        if (!syncTheme || frame['json'] == null) return;
        final data = frame['json'];
        try {
          if (data is! Json) throw const FormatException();
          final spec = ThemeSpec.decode(jsonEncode(data))
              .copyWith(fontSize: fontSize);
          if (spec.encode() != themeSpec.encode()) {
            _setTheme(spec, publish: false);
          }
        } on FormatException {
          _alert('The host sent an invalid theme. DERMINAL kept yours.');
        }
        return;
      case 'settings' || 'host_status':
        _readHostFeatures(frame);
        if (frame.containsKey('approvedDirs')) {
          approvedDirs = values(frame['approvedDirs'])
              .whereType<String>()
              .toList();
        }
        if (frame['startup'] case final bool started) atLogin = started;
        if (frame.containsKey('scrollbackBytes')) {
          hostScrollback = number(frame['scrollbackBytes']);
        }
        final previousAddress = remoteAddress;
        // The host omits null fields from local settings when it has no listener.
        if ((desktop && frame['t'] == 'settings') ||
            frame.containsKey('remoteAddress')) {
          remoteAddress = text(frame['remoteAddress']);
          remoteListening = remoteAddress != null;
        }
        if (frame['remoteListening'] case final bool value) {
          remoteListening = value;
        }
        if (remoteAddress != previousAddress || remoteListening == false) {
          pairUri = null;
          pairExpires = null;
        }
      case 'devices':
        devicesLoaded = true;
        devices = objects(frame['items'] ?? frame['devices']);
      case 'audit':
        final before = frame['before'];
        if (before != null && (!hasOlderAudit || before != _auditBefore)) {
          return;
        }
        final page = objects(frame['items'] ?? frame['entries']);
        auditLoaded = true;
        audit = before == null ? page : [...audit, ...page];
        _auditBefore = frame['more'] == true && page.isNotEmpty
            ? number(page.last['id'])
            : null;
      case 'pair_offer':
        pairUri = text(frame['uri']);
        pairExpires = timestamp(frame['expiresAt']);
      case 'pair_pending':
        final id = text(frame['requestId']);
        if (id != null) {
          pendingPairs[id] = frame;
          pairUri = null;
          pairExpires = null;
        }
      case 'pair_closed':
        pendingPairs.remove(frame['requestId']);
      case 'auth_ok':
        if (frame['deviceId'] != deviceId ||
            uuid(frame['connectionId']) != connectionId ||
            frame['readOnly'] is! bool) {
          return;
        }
        readOnly = frame['readOnly'] as bool;
        _readHostFeatures(frame);
        if (frame['approvedDirs'] != null) {
          approvedDirs = values(frame['approvedDirs'])
              .whereType<String>()
              .toList();
        }
        _sentSize.clear();
      case 'revoked':
        unawaited(forgetHost(revoked: true));
        return;
      case 'error':
        if (frame['code'] == 'control_denied' &&
            hostSupports('control_denied')) {
          final sid = uuid(frame['sid']);
          final id = uuid(frame['id']);
          if (sid != null && id != null) controlDenial = (sid: sid, id: id);
        } else {
          _requests.remove(frame['id'])?.cancel();
        }
        _alert(hostReason(frame['reason']));
        return;
      default:
        return;
    }
    _changed();
  }

  // Detached from both maps, but the old pane can still release a pointer or
  // search highlight during the next rebuild.
  void _retire(TerminalSession terminal) {
    SchedulerBinding.instance
      ..addPostFrameCallback((_) => terminal.controller.dispose())
      ..ensureVisualUpdate();
  }

  void _remove(String sid) {
    sessions.remove(sid);
    _idleAlerts.remove(sid);
    _scrollGaps.remove(sid);
    final index = tabs.indexOf(sid);
    if (index >= 0) tabs.removeAt(index);
    _replays.remove(sid)?.controller.dispose();
    final terminal = _terminals.remove(sid);
    if (terminal != null) _retire(terminal);
    _inputs.forget(sid);
    _drafts.remove(sid);
    unconfirmed.remove(sid);
    rejected.remove(sid);
    _sentSize.remove(sid);
    if (split == sid) split = null;
    if (selected == sid) {
      final other = split;
      split = null;
      if (other != null && sessions.containsKey(other)) {
        selected = other;
        if (!tabs.contains(other)) tabs.add(other);
      } else {
        final pivot = index < 0 ? 0 : index;
        selected =
            tabs.skip(pivot).where(sessions.containsKey).firstOrNull ??
            tabs.take(pivot).where(sessions.containsKey).lastOrNull;
        if (selected case final sid?) restoreScroll(sid);
      }
      _savedGap = _scrollGaps[selected] ?? 0;
      _savedOffset = null;
      if (selected == null) mobileTerminal = false;
    }
  }

  void request(String type, [Json fields = const {}]) {
    final link = _link;
    if (!online || link == null) return;
    try {
      link.send(type, fields);
    } catch (error) {
      _connectionLost(error);
      unawaited(_close(link));
    }
  }

  void select(String sid, {bool openOnMobile = true, bool restoring = false}) {
    if (!sessions.containsKey(sid)) return;
    if (selected != sid && !restoring) {
      if (split != sid) restoreScroll(sid);
      _savedGap = _scrollGaps[sid] ?? 0;
      _savedOffset = null;
    }
    if (selected != sid) focusedPane = null;
    if (split == sid) split = selected == sid ? null : selected;
    selected = sid;
    if (!tabs.contains(sid)) tabs.add(sid);
    if (!desktop) mobileTerminal = openOnMobile;
    final terminal = _prepare(sid);
    if (restoring) {
      terminal.restoreOffset = _savedOffset;
      terminal.restoreGap = _savedGap;
      _scrollGaps[sid] = _savedGap;
    }
    _syncSubscriptions();
    _persistView();
    _changed();
  }

  void goToSessions() {
    mobileTerminal = false;
    _persistView();
    _changed();
  }

  void reorder(int from, int to) {
    tabs.insert(to, tabs.removeAt(from));
    _persistView();
    _changed();
  }

  void setSplit(String? sid, {required bool vertical}) {
    if (sid != null &&
        (selected == null || sid == selected || !sessions.containsKey(sid))) {
      return;
    }
    if (sid != null && split != sid) restoreScroll(sid);
    split = sid;
    splitVertical = vertical;
    _syncSubscriptions();
    _persistView();
    _changed();
  }

  void resizeSplit(double fraction) {
    splitFraction = fraction.clamp(.22, .78);
    _persistView();
    _changed();
  }

  TerminalSession _prepare(String sid) => _terminals.putIfAbsent(sid, () {
    final terminal = TerminalSession(
      (data) => input(sid, data),
      (cols, rows) => resize(sid, cols, rows),
      scrollback,
      desktop,
    );
    final item = sessions[sid];
    terminal.setHostSize(item?.cols, item?.rows);
    return terminal;
  });

  void _discardReplays() {
    for (final replay in _replays.values) {
      replay.controller.dispose();
    }
    _replays.clear();
  }

  void _subscribe(String sid) {
    final cached = _terminals[sid]!;
    cached.awaitingReplay = false;
    if (cached.terminal.maxLines != scrollback) {
      // xterm's maxLines is immutable. Stage the replacement out of view.
      _replays[sid] =
          TerminalSession(cached._output, cached._resize, scrollback, desktop)
            ..setHostSize(cached._cols, cached._rows)
            ..restoreOffset = cached.restoreOffset
            ..restoreGap = cached.restoreGap;
    }
    request('subscribe', {
      'sid': sid,
      'from': _replays.containsKey(sid) ? 0 : cached.offset.next,
    });
  }

  void _syncSubscriptions() {
    final visible = {?selected, ?split};
    for (final sid in visible) {
      _prepare(sid);
    }
    if (!online || !gotSessions) return;
    for (final sid in _subscribed.difference(visible)) {
      request('unsubscribe', {'sid': sid});
      _subscribed.remove(sid);
      _replays.remove(sid)?.controller.dispose();
      _sentSize.remove(sid);
    }
    for (final sid in visible.difference(_subscribed)) {
      if (!online) return;
      _subscribed.add(sid);
      _subscribe(sid);
    }
  }

  static final _loneSurrogates = RegExp(r'[\uD800-\uDFFF]', unicode: true);

  String composeDraft(String sid) {
    final draft = _drafts[sid];
    return draft != null && draft.pending == null ? draft.text : '';
  }

  void setComposeDraft(String sid, String text) {
    if (text.isEmpty) {
      _drafts.remove(sid);
    } else if (sessions.containsKey(sid)) {
      _drafts[sid] = (text: text, pending: null);
    }
  }

  bool input(String sid, String data, {String? draft}) {
    final session = sessions[sid];
    if (_disposed ||
        locked ||
        (!desktop && !mobileTerminal) ||
        !_subscribed.contains(sid) ||
        session == null ||
        !controls(session) ||
        data.isEmpty) {
      return false;
    }
    if (data.length > 65536 || utf8.encode(data).length > 65536) {
      _alert('This input is larger than 64 KiB. Send a smaller selection.');
      return false;
    }
    if (_inputs.count >= 1024) {
      _alert('Wait for the host to confirm earlier input.');
      return false;
    }
    final id = newId();
    _inputs.sent(id, sid);
    if (draft != null) _drafts[sid] = (text: draft, pending: id);
    // JSON preserves lone surrogates as escapes that the host cannot decode.
    request('input', {
      'sid': sid,
      'id': id,
      'data': data.replaceAll(_loneSurrogates, '�'),
    });
    return online;
  }

  void resize(String sid, int cols, int rows) {
    final session = sessions[sid];
    if (session == null ||
        !controls(session) ||
        locked ||
        !_subscribed.contains(sid) ||
        cols < 1 ||
        rows < 1 ||
        cols > 4096 ||
        rows > 4096 ||
        _sentSize[sid] == (cols, rows)) {
      return;
    }
    _sentSize[sid] = (cols, rows);
    request('resize', {'sid': sid, 'cols': cols, 'rows': rows});
  }

  void createPowerShellClaude({String? title, String? group}) {
    if (hostSupports('powershell_claude')) {
      requestSession('create', {
        'mode': 'powershellClaude',
        'title': ?title,
        'group': ?group,
      });
    }
  }

  void requestSession(String type, Json fields) {
    if (!canWrite) return;
    final id = newId();
    _requests[id] = Timer(const Duration(seconds: 12), () {
      _requests.remove(id);
      _alert(
        'DERMINAL received no reply to your session request. Check the session list before you try again.',
      );
      request('list');
    });
    request(type, {'id': id, ...fields});
  }

  void clearInputNotice(String sid) {
    unconfirmed.remove(sid);
    rejected.remove(sid);
    _changed();
  }

  void refreshDiscovery({bool open = true}) {
    _discoveryOpen = open;
    if (open) request('discover');
  }

  void decidePair(String id, {required bool approve, required bool readOnly}) {
    request('pair_decide', {
      'requestId': id,
      'approve': approve,
      'readOnly': readOnly,
    });
    pendingPairs.remove(id);
    request('devices');
    _changed();
  }

  // A cancelled write must finish its cleanup before a new pairing is saved.
  Future<void> _pairStorage = Future<void>.value();

  Future<void> _changePairStorage(Future<void> Function() action) {
    final next = _pairStorage.then((_) => action());
    _pairStorage = next.catchError((Object _) {});
    return next;
  }

  static const _pendingDeletion = 'pairedHostDeletionPending';

  Future<void> _deletePairing({bool retry = false}) async {
    // The marker lives outside the secure store, which may be unavailable.
    var marked = retry;
    if (!marked) {
      try {
        await _prefs.setBool(_pendingDeletion, true);
        marked = true;
      } catch (_) {
        // Still attempt to delete the credential if preferences are down.
      }
    }
    try {
      await _storage.delete(key: 'pairedHost');
    } catch (_) {
      _alert(
        marked
            ? 'DERMINAL could not remove the host from secure storage. It will retry on restart.'
            : 'DERMINAL could not save the removal or clear secure storage. Revoke this device on the PC.',
      );
      return;
    }
    if (marked) {
      try {
        await _prefs.remove(_pendingDeletion);
      } catch (_) {
        _alert(
          'DERMINAL removed the host but could not clear the removal request.',
        );
      }
    }
  }

  Future<void> pair(String raw, String name) async {
    if (pairing || paired || desktop || _disposed) return;
    if (name.trim().isEmpty || name.length > 128) {
      _alert('Enter a device name of up to 128 characters.');
      return;
    }
    final epoch = ++_pairEpoch;
    HostLink? link;
    PairedHost? candidate;
    try {
      final offer = PairOffer.parse(raw);
      pairing = true;
      pairProgress = 'DERMINAL is connecting to ${offer.hostName}.';
      _changed();
      link = await HostLink.open(
        offer.endpoint,
        fingerprint: offer.fingerprint,
      );
      if (epoch != _pairEpoch || _disposed) return;
      _pairLink = link;
      final host = await link.pair(offer, name, () {
        if (epoch != _pairEpoch || _disposed) return;
        pairProgress = 'Choose "Approve device" in DERMINAL on your PC.';
        _changed();
      });
      candidate = host;
      await _changePairStorage(() async {
        if (epoch != _pairEpoch || _disposed) return;
        // A new credential must not inherit a previous pending deletion.
        // Keep the marker until the replacement is safely stored.
        await _storage.write(key: 'pairedHost', value: host.encode());
        if (await _prefs.getBool(_pendingDeletion) == true) {
          await _prefs.remove(_pendingDeletion);
        }
        if (epoch != _pairEpoch || _disposed) {
          await _deletePairing();
          return;
        }
        _paired = host;
        unawaited(_connect());
      });
    } catch (error) {
      if (epoch != _pairEpoch || _disposed) return;
      _alert(switch (error) {
        HostFailure(:final message) => message,
        FormatException() => 'Scan the pairing QR code in DERMINAL on your PC.',
        HandshakeException() =>
          'The host certificate does not match this QR code.',
        _ => 'Pairing failed. Check your Tailscale connection. Get a new code on your PC.',
      });
    } finally {
      if (candidate != null && !identical(candidate, _paired)) {
        candidate.secret.fillRange(0, candidate.secret.length, 0);
      }
      if (identical(_pairLink, link)) _pairLink = null;
      if (link != null) await _close(link);
      if (epoch == _pairEpoch) {
        pairing = false;
        pairProgress = null;
        _changed();
      }
    }
  }

  void cancelPair() {
    _pairEpoch++;
    pairing = false;
    pairProgress = null;
    final link = _pairLink;
    _pairLink = null;
    if (link != null) unawaited(_close(link));
    _changed();
  }

  Future<void> forgetHost({bool revoked = false}) async {
    if (pairing) cancelPair();
    _pairEpoch++;
    final link = _link;
    _clearConnection();
    if (link != null) unawaited(_close(link));
    _paired?.secret.fillRange(0, _paired!.secret.length, 0);
    _paired = null;
    _mutedSessions.clear();
    _saveMutes();
    for (final sid in sessions.keys.toList()) {
      _remove(sid);
    }
    _inputs.disconnect();
    unconfirmed.clear();
    rejected.clear();
    _restoredSid = null;
    _savedOffset = null;
    _savedGap = 0;
    _launchSid = null;
    mobileTerminal = false;
    _discoveryOpen = false;
    _flushView();
    status = LinkStatus.unpaired;
    _updateServiceLink();
    statusDetail = null;
    if (revoked) {
      _alert(
        'The host revoked access for this device. Pair it again to reconnect.',
      );
    }
    _changed();
    await _changePairStorage(() => _deletePairing());
  }

  void stopHost() {
    if (!desktop || !online || stopping) return;
    _stopWait = Timer(const Duration(seconds: 12), () {
      _stopWait = null;
      _alert('The host did not confirm shutdown.');
    });
    request('stop_host');
    _changed();
  }

  Future<void> _loadThemes() async {
    try {
      _themeSyncEnabled = await _prefs.getBool('themeSync') ?? true;
      final raw = await _prefs.getString('themeSpec');
      if (raw == null) {
        final night = await _prefs.getBool('dark') ?? true;
        final size = (await _prefs.getDouble('fontSize') ?? 14.0).clamp(
          9.0,
          28.0,
        );
        _themeSpec = (night ? ThemeSpec.dark : ThemeSpec.light).copyWith(
          fontSize: size,
        );
        await _prefs.setString('themeSpec', themeSpec.encode());
      } else {
        _themeSpec = ThemeSpec.decode(raw);
      }
      // Before 1.3 the active theme was authoritative, not the older fontSize key.
      final local = await _prefs.getDouble('terminalFontSize');
      if (local != null && local.isFinite) {
        _themeSpec = themeSpec.copyWith(fontSize: local.clamp(9.0, 28.0));
      } else {
        await _prefs.setDouble('terminalFontSize', fontSize);
      }
    } catch (_) {
      _alert(
        'DERMINAL could not load your theme. Choose a preset in Settings.',
      );
    }
    try {
      final saved =
          await _prefs.getStringList('customThemes') ?? const <String>[];
      final themes = <ThemeSpec>[];
      for (final entry in saved) {
        try {
          themes.add(ThemeSpec.decode(entry));
        } on FormatException {
          _alert('DERMINAL skipped an invalid custom theme.');
        }
      }
      _customThemes = List.unmodifiable(themes);
    } catch (_) {
      _alert('DERMINAL could not load your custom themes.');
    }
  }

  void setThemeSync(bool enabled) {
    if (enabled == _themeSyncEnabled) return;
    _themeSyncEnabled = enabled;
    _save(() => _prefs.setBool('themeSync', enabled));
    if (syncTheme) request('theme_get');
    _changed();
  }

  void _setTheme(ThemeSpec spec, {bool publish = true}) {
    _themeSpec = spec.copyWith(fontSize: fontSize);
    final raw = themeSpec.encode();
    _save(() => _prefs.setString('themeSpec', raw));
    if (publish && syncTheme && canWrite) {
      // Older clients require a valid size, but device zoom is never shared.
      final shared = spec.copyWith(fontSize: ThemeSpec.dark.fontSize);
      if (utf8.encode(shared.encode()).length <= ThemeSpec.maxBytes) {
        request('theme_set', {'json': shared.toJson()});
      } else {
        _alert('Your theme exceeds the 64 KiB sync limit. We saved it here.');
      }
    }
    _changed();
  }

  void applyTheme(ThemeSpec spec) => _setTheme(spec);

  void _storeCustomThemes(List<ThemeSpec> themes) {
    _customThemes = List.unmodifiable(themes);
    _save(
      () => _prefs.setStringList('customThemes', [
        for (final spec in themes) spec.encode(),
      ]),
    );
  }

  void saveCustomTheme(ThemeSpec spec, {String? replacing}) {
    final remaining = customThemes.where((item) => item.name != replacing);
    if ([
      ...ThemeSpec.builtIns,
      ...remaining,
    ].any((item) => item.name.toLowerCase() == spec.name.toLowerCase())) {
      throw const FormatException('A theme already uses this name.');
    }
    _storeCustomThemes([...remaining, spec]);
    applyTheme(spec);
  }

  void deleteCustomTheme(String name) {
    if (!customThemes.any((item) => item.name == name)) return;
    _storeCustomThemes(
      customThemes.where((item) => item.name != name).toList(),
    );
    if (themeSpec.name == name) {
      applyTheme(dark ? ThemeSpec.dark : ThemeSpec.light);
    } else {
      _changed();
    }
  }

  void setDark(bool value) {
    if (dark != value) {
      applyTheme(
        (value ? ThemeSpec.dark : ThemeSpec.light).copyWith(fontSize: fontSize),
      );
    }
  }

  void setFont(double value, {bool save = true}) {
    if (!value.isFinite) return;
    final size = value.clamp(9.0, 28.0);
    if (size != fontSize) {
      _themeSpec = themeSpec.copyWith(fontSize: size);
      _changed();
    }
    if (save) _save(() => _prefs.setDouble('terminalFontSize', size));
  }

  void setMotion(MotionPreference value) {
    if (value == _motion) return;
    _motion = value;
    _changed();
    _save(() => _prefs.setString('motion', value.name));
  }

  void setScrollback(int lines) {
    final next = lines.clamp(1000, 50000);
    if (next == scrollback) return;
    scrollback = next;
    _discardReplays();
    for (final sid in _subscribed.toList()) {
      request('unsubscribe', {'sid': sid});
      if (!online) break;
      _subscribe(sid);
    }
    _changed();
    _save(() => _prefs.setInt('scrollback', scrollback));
  }

  void restoreScroll(String sid) {
    final terminal = _terminals[sid];
    if (terminal != null) terminal.restoreGap ??= _scrollGaps[sid];
  }

  void saveScroll(String sid, double bottomGap) {
    if (!sessions.containsKey(sid)) return;
    _scrollGaps[sid] = bottomGap;
    if (selected != sid) return;
    _savedGap = bottomGap;
    _persistView();
  }

  // Resolve IDs only after all snapshot pages and intervening changes are in.
  void _restoreLayout() {
    _layoutReady = true;
    final saved = _savedLayout;
    _savedLayout = null;
    if (saved == null || selected != null) return;
    try {
      final layout = jsonObject(jsonDecode(saved));
      if (layout == null) return;
      tabs.addAll(
        values(layout['tabs'])
            .whereType<String>()
            .where(sessions.containsKey)
            .toSet(),
      );
      final secondary = text(layout['split']);
      if (sessions.containsKey(secondary)) split = secondary;
      splitVertical = layout['vertical'] != false;
      if (layout['fraction'] case final num fraction when fraction.isFinite) {
        splitFraction = fraction.toDouble().clamp(.22, .78);
      }
    } on FormatException {
      // Ignore a damaged local layout without losing the active session.
    }
  }

  void _persistView() {
    _persist ??= Timer(const Duration(milliseconds: 850), _flushView);
  }

  Future<void> _flushView() async {
    _persist?.cancel();
    _persist = null;
    final sid = selected ?? _restoredSid;
    final offset = sid == null
        ? null
        : _terminals[sid]?.offset.next ?? _savedOffset;
    await _save(
      () => Future.wait<void>([
        if (desktop && _layoutReady)
          _prefs.setString(
            'desktopLayout',
            jsonEncode({
              'tabs': tabs,
              'split': split,
              'vertical': splitVertical,
              'fraction': splitFraction,
            }),
          ),
        if (sid == null)
          _prefs.remove('selected')
        else
          _prefs.setString('selected', sid),
        if (offset == null)
          _prefs.remove('viewOffset')
        else
          _prefs.setInt('viewOffset', offset),
        _prefs.setDouble('scrollGap', _savedGap),
        _prefs.setBool('mobileTerminal', mobileTerminal),
      ]),
    );
  }

  Future<void> flushView() => _flushView();

  Future<void> _save<T>(Future<T> Function() action) async {
    try {
      await action();
    } catch (_) {
      _alert('DERMINAL could not save this preference.');
    }
  }

  void _alert(String message) {
    alert = message;
    alertSerial++;
    _changed();
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  static Future<void> _close(HostLink link) async {
    try {
      await link.close();
    } catch (_) {
      // The WebSocket close handshake can fail after a disconnect.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_stayConnected?.dispose());
    _epoch++;
    _pairEpoch++;
    _retry?.cancel();
    _refresh?.cancel();
    if (_persist != null) unawaited(_flushView());
    _stopWait?.cancel();
    unawaited(_network?.cancel());
    final link = _link;
    if (link != null) unawaited(_close(link));
    final pairLink = _pairLink;
    if (pairLink != null) unawaited(_close(pairLink));
    for (final timer in _requests.values) {
      timer.cancel();
    }
    _discardReplays();
    for (final terminal in _terminals.values) {
      terminal.controller.dispose();
    }
    super.dispose();
  }
}
