import 'dart:ui';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Keeps the existing Flutter process eligible to maintain its socket. The
/// service itself never opens a connection, reads credentials or runs Dart.
class StayConnected {
  StayConnected({
    required this.prefs,
    required this.notifications,
    required this.changed,
    required this.alert,
  });

  final SharedPreferencesAsync prefs;
  final Future<AndroidFlutterLocalNotificationsPlugin?> Function()
  notifications;
  final VoidCallback changed;
  final void Function(String) alert;

  static const _key = 'stayConnected';
  static const _channel = 'stay_connected';
  AndroidFlutterLocalNotificationsPlugin? _service;
  bool _enabled = false;
  bool _enabling = false;
  bool _foreground = false;
  bool _online = false;
  bool _disposed = false;
  int _intent = 0;
  Future<void> _pending = Future.value();

  bool get enabled => _enabled;

  /// Android accepted a start request, not a guarantee of network availability.
  bool get started => _service != null;

  // Serialize platform calls and preference writes. Invalidate pending consent
  // synchronously so a delayed permission result cannot undo a later opt-out.
  Future<void> _queue(Future<void> Function() action) =>
      _pending = _pending.then((_) => action());

  Future<void> restore({required bool paired}) => _queue(() async {
    if (_disposed || _intent != 0) return;
    try {
      final saved = await prefs.getBool(_key) ?? false;
      if (!saved || _intent != 0) return;
      if (!paired) return await _disable();
      _enabled = true;
      changed();
      await _check(0);
    } catch (_) {
      if (!_disposed) alert('DERMINAL could not load Stay connected.');
    }
  });

  Future<void> setLifecycle(AppLifecycleState? state) {
    if (_disposed) return _pending;
    _foreground = state == AppLifecycleState.resumed;
    if (state == AppLifecycleState.detached) return _queue(_stop);
    return _foreground ? _refresh() : _pending;
  }

  Future<void> setLink({
    required bool paired,
    required bool online,
    bool blocked = false,
  }) {
    if (_disposed) return _pending;
    _online = paired && online && !blocked;
    if (!paired || blocked) return setEnabled(false);
    // Permit the existing connection's retry loop, but never launch a new
    // service for an offline link or from a background connectivity event.
    return _online && _foreground ? _refresh() : _pending;
  }

  Future<void> setEnabled(bool value) {
    if (_disposed) return _pending;
    if (!value) {
      _intent++;
      _enabling = _enabled = false;
      return _queue(_disable);
    }
    if (!_foreground || !_online || _enabled || _enabling) return _pending;
    _enabling = true;
    final intent = ++_intent;
    return _queue(() async {
      await _check(intent, prompt: true);
      if (intent == _intent) _enabling = false;
    });
  }

  Future<void> _refresh() {
    final intent = _intent;
    return _queue(() async {
      if (intent != _intent) return;
      if (!_enabled) return _stop();
      await _check(intent);
    });
  }

  Future<void> _check(int intent, {bool prompt = false}) async {
    if (intent != _intent || !_foreground || (!_online && !started)) return;
    try {
      final android = await notifications();
      if (intent != _intent || !_foreground || (!_online && !started)) return;
      if (android == null) {
        return await _disable('Android notifications are unavailable.');
      }
      final permitted =
          !prompt || await android.requestNotificationsPermission() == true;
      if (intent != _intent) return;
      final visible =
          permitted &&
          await android.areNotificationsEnabled() == true &&
          (await android.getNotificationChannels())?.every(
                (channel) =>
                    channel.id != _channel ||
                    channel.importance != Importance.none,
              ) ==
              true;
      if (intent != _intent) return;
      if (!visible) {
        return await _disable(
          'Allow DERMINAL notifications and the Stay connected channel in Android settings.',
        );
      }
      if (!started && _foreground && _online) {
        // Use the type declared in the manifest. Negative IDs cannot collide
        // with the non-negative IDs used for individual session alerts.
        await android.startForegroundService(
          id: -1,
          startType: AndroidServiceStartType.startNotSticky,
          title: 'DERMINAL · Stay connected',
          body: 'Maintaining the terminal connection. Turn off in DERMINAL settings.',
          notificationDetails: const AndroidNotificationDetails(
            _channel,
            'Stay connected',
            icon: 'ic_stat_derminal',
            importance: Importance.low,
            priority: Priority.low,
            visibility: NotificationVisibility.private,
            category: AndroidNotificationCategory.service,
            ongoing: true,
            autoCancel: false,
            silent: true,
            playSound: false,
            enableVibration: false,
            channelShowBadge: false,
          ),
        );
        _service = android;
      }
      if (intent != _intent) return;
      if (prompt) {
        await prefs.setBool(_key, true);
        if (intent != _intent) return;
        _enabled = true;
      }
      changed();
    } catch (_) {
      if (intent == _intent) {
        await _disable('DERMINAL could not turn on Stay connected.');
      }
    }
  }

  Future<void> _disable([String? reason]) async {
    _enabled = false;
    await _stop();
    try {
      await prefs.setBool(_key, false);
    } catch (_) {
      reason = 'DERMINAL could not save the Stay connected preference.';
    }
    if (_disposed) return;
    changed();
    if (reason != null) alert(reason);
  }

  Future<void> _stop() async {
    if (!started) return;
    try {
      await _service!.stopForegroundService();
      _service = null;
      if (!_disposed) changed();
    } catch (_) {
      if (!_disposed) {
        alert(
          'Could not stop Stay connected. Close DERMINAL from recent apps.',
        );
      }
    }
  }

  Future<void> dispose() {
    if (_disposed) return _pending;
    _disposed = true;
    _intent++;
    return _queue(_stop);
  }
}
