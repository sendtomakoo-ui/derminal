import 'dart:async';
import 'dart:ui';

import 'package:derminal/app_state.dart';
import 'package:derminal/main.dart';
import 'package:derminal/stay_connected.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show SwitchListTile;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

// Supply a paired phone without opening a socket or loading real credentials.
class _Phone extends AppState {
  _Phone() : super(desktop: false);

  @override
  bool get paired => status != LinkStatus.unpaired;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AndroidFlutterLocalNotificationsPlugin.registerWith();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late SharedPreferencesAsync prefs;
  late StayConnected stay;
  late List<String> alerts;
  late List<String> changes;
  late List<MethodCall> calls;
  late bool allowed;
  late bool available;
  late List<AndroidNotificationChannel> channels;
  Completer<bool>? permission;
  Completer<void>? starting;
  String? failure;

  StayConnected controller() => StayConnected(
    prefs: prefs,
    notifications: () async =>
        available ? AndroidFlutterLocalNotificationsPlugin() : null,
    changed: () => changes.add('${stay.enabled}/${stay.started}'),
    alert: alerts.add,
  );

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    prefs = SharedPreferencesAsync();
    alerts = [];
    changes = [];
    calls = [];
    allowed = true;
    available = true;
    channels = [];
    permission = null;
    starting = null;
    failure = null;
    stay = controller();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == failure) throw PlatformException(code: 'unavailable');
      switch (call.method) {
        case 'initialize':
          return true;
        case 'getNotificationAppLaunchDetails':
          return {'notificationLaunchedApp': false};
        case 'requestNotificationsPermission':
          return permission?.future ?? allowed;
        case 'areNotificationsEnabled':
          return allowed;
        case 'getNotificationChannels':
          return [
            for (final c in channels)
              {
                'id': c.id,
                'name': c.name,
                'description': c.description,
                'groupId': c.groupId,
                'showBadge': c.showBadge,
                'importance': c.importance.value,
                'sound': null,
                'playSound': false,
                'bypassDnd': c.bypassDnd,
                'enableVibration': c.enableVibration,
                'vibrationPattern': c.vibrationPattern,
                'enableLights': c.enableLights,
                'ledColor': 0,
                'audioAttributesUsage': c.audioAttributesUsage.value,
              },
          ];
        case 'startForegroundService':
          await starting?.future;
          return null;
        case 'stopForegroundService':
          return null;
        default:
          throw UnsupportedError(call.method);
      }
    });
  });

  tearDown(() async {
    await stay.dispose();
    messenger.setMockMethodCallHandler(channel, null);
  });

  Future<void> online() async {
    await stay.setLifecycle(AppLifecycleState.resumed);
    await stay.setLink(paired: true, online: true);
  }

  Iterable<String> services() =>
      calls.map((c) => c.method).where((m) => m.endsWith('ForegroundService'));

  final setting = find.widgetWithText(SwitchListTile, 'Stay connected');
  Future<_Phone> openSettings(
    WidgetTester tester, {
    LinkStatus status = LinkStatus.online,
  }) async {
    FlutterSecureStorage.setMockInitialValues({});
    final app = _Phone()..status = status;
    addTearDown(app.dispose);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appProvider.overrideWith((ref) => app)],
        child: const DerminalApp(),
      ),
    );
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(setting, findsOneWidget);
    await tester.ensureVisible(setting);
    await tester.pumpAndSettle();
    return app;
  }

  testWidgets('phone setting starts off and rejects denied permission', (
    tester,
  ) async {
    final app = await openSettings(tester);
    expect(tester.widget<SwitchListTile>(setting).value, isFalse);
    expect(calls, isEmpty);
    allowed = false;
    await tester.tap(setting);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(setting).value, isFalse);
    expect(app.alert, contains('notifications'));
    expect(services(), isEmpty);
    expect(await prefs.getBool('stayConnected'), isNot(isTrue));
  });

  for (final status in [
    LinkStatus.unpaired,
    LinkStatus.connecting,
    LinkStatus.blocked,
  ]) {
    testWidgets('phone setting cannot opt in while $status', (tester) async {
      await openSettings(tester, status: status);
      expect(tester.widget<SwitchListTile>(setting).onChanged, isNull);
      expect(calls, isEmpty);
    });
  }

  testWidgets(
    'phone setting cannot start behind the lock after a late permission result',
    (tester) async {
      final app = await openSettings(tester);
      app.useBiometrics = true;
      permission = Completer<bool>();
      await tester.tap(setting);
      await tester.pump();
      expect(calls.last.method, 'requestNotificationsPermission');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      expect(app.locked, isTrue);
      app.onForeground(); // A connectivity callback, not a lifecycle resume.
      permission!.complete(true);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(app.locked, isTrue);
      expect(setting, findsNothing);
      expect(services(), isEmpty);
      expect(app.input('hidden', 'no'), isFalse);
    },
  );

  for (final revoked in [false, true]) {
    testWidgets('phone setting stops on ${revoked ? 'revocation' : 'forget'}', (
      tester,
    ) async {
      final app = await openSettings(tester);
      await tester.tap(setting);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(setting).value, isTrue);
      expect(app.notifyTransitions, isFalse);
      expect(await prefs.getBool('stayConnected'), isTrue);
      await app.forgetHost(revoked: revoked);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(setting).value, isFalse);
      expect(await prefs.getBool('stayConnected'), isFalse);
      expect(services(), ['startForegroundService', 'stopForegroundService']);
    });
  }

  test(
    'no work by default, when unpaired, offline or in the background',
    () async {
      await stay.restore(paired: false);
      await stay.setLifecycle(AppLifecycleState.resumed);
      await stay.setLink(paired: false, online: true);
      await stay.setEnabled(true);
      await stay.setLink(paired: true, online: false);
      await stay.setEnabled(true);
      await stay.setLifecycle(AppLifecycleState.paused);
      await stay.setLink(paired: true, online: true);
      await stay.setEnabled(true);
      await stay.setLifecycle(AppLifecycleState.resumed);
      expect(stay.enabled, isFalse);
      expect(stay.started, isFalse);
      expect(calls, isEmpty);
    },
  );

  test(
    'opt-in uses a separate non-sticky, private, quiet notification',
    () async {
      await online();
      await stay.setEnabled(true);
      expect(stay.enabled, isTrue);
      expect(stay.started, isTrue);
      expect(changes.last, 'true/true');
      expect(await prefs.getBool('stayConnected'), isTrue);
      expect(await prefs.getBool('notifications'), isNull);
      final start = calls.singleWhere(
        (c) => c.method == 'startForegroundService',
      );
      final args = start.arguments as Map<Object?, Object?>;
      final data = args['notificationData']! as Map<Object?, Object?>;
      final details = data['platformSpecifics']! as Map<Object?, Object?>;
      expect(args['startType'], 2); // Android START_NOT_STICKY.
      expect(
        data['id'],
        isNegative,
      ); // Session notifications use non-negative IDs.
      expect(data['payload'], isEmpty);
      expect(details['channelId'], isNot('session_state'));
      expect(details['visibility'], NotificationVisibility.private.index);
      expect(details['importance'], Importance.low.value);
      expect(details['ongoing'], isTrue);
      expect(details['autoCancel'], isFalse);
      expect(details['silent'], isTrue);
    },
  );

  test(
    'stay active over background and retry; disabling stops and persists',
    () async {
      await online();
      await stay.setEnabled(true);
      await stay.setLifecycle(AppLifecycleState.hidden);
      await stay.setLink(paired: true, online: false);
      await stay.setLink(paired: true, online: true);
      expect(stay.started, isTrue);
      await stay.setLifecycle(AppLifecycleState.resumed);
      await stay.setEnabled(false);
      await stay.setLifecycle(AppLifecycleState.resumed);
      expect(stay.enabled, isFalse);
      expect(stay.started, isFalse);
      expect(await prefs.getBool('stayConnected'), isFalse);
      expect(services(), ['startForegroundService', 'stopForegroundService']);
    },
  );

  test(
    'saved opt-in waits for a foreground connection without prompting again',
    () async {
      await prefs.setBool('stayConnected', true);
      await stay.restore(paired: true);
      await stay.setLink(paired: true, online: true);
      await stay.setLifecycle(AppLifecycleState.inactive);
      expect(stay.enabled, isTrue);
      expect(stay.started, isFalse);
      expect(calls, isEmpty);
      await stay.setLifecycle(AppLifecycleState.resumed);
      expect(stay.started, isTrue);
      expect(
        calls.map((c) => c.method),
        isNot(contains('requestNotificationsPermission')),
      );
    },
  );

  test(
    'a missing saved host cannot transfer prior consent to a new pairing',
    () async {
      await prefs.setBool('stayConnected', true);
      await stay.restore(paired: false);
      await online();
      expect(stay.enabled, isFalse);
      expect(stay.started, isFalse);
      expect(await prefs.getBool('stayConnected'), isFalse);
      expect(calls, isEmpty);
    },
  );

  for (final reason in ['unpaired', 'blocked']) {
    test('$reason stops the service and clears consent', () async {
      await online();
      await stay.setEnabled(true);
      await stay.setLifecycle(AppLifecycleState.paused);
      await stay.setLink(
        paired: reason != 'unpaired',
        online: false,
        blocked: reason == 'blocked',
      );
      await online();
      expect(stay.enabled, isFalse);
      expect(stay.started, isFalse);
      expect(await prefs.getBool('stayConnected'), isFalse);
      expect(services(), ['startForegroundService', 'stopForegroundService']);
    });
  }

  for (final reason in ['denied', 'unavailable', 'platform error']) {
    test('$reason never leaves a false enabled state', () async {
      await online();
      allowed = reason != 'denied';
      available = reason != 'unavailable';
      if (reason == 'platform error') failure = 'startForegroundService';
      await stay.setEnabled(true);
      expect(stay.enabled, isFalse);
      expect(stay.started, isFalse);
      expect(alerts, hasLength(1));
      expect(await prefs.getBool('stayConnected'), isNot(isTrue));
      if (reason != 'platform error') expect(services(), isEmpty);
    });
  }

  test('blocking the ongoing notification channel stops on resume', () async {
    await online();
    await stay.setEnabled(true);
    await stay.setLifecycle(AppLifecycleState.paused);
    channels = [
      const AndroidNotificationChannel(
        'stay_connected',
        'Stay connected',
        importance: Importance.none,
      ),
    ];
    await stay.setLifecycle(AppLifecycleState.resumed);
    expect(stay.enabled, isFalse);
    expect(stay.started, isFalse);
    expect(alerts, hasLength(1));
    expect(await prefs.getBool('stayConnected'), isFalse);
    expect(services(), ['startForegroundService', 'stopForegroundService']);
  });

  test(
    'permission granted after leaving waits until the user returns',
    () async {
      await online();
      permission = Completer<bool>();
      final enabling = stay.setEnabled(true);
      await Future<void>.delayed(Duration.zero);
      expect(calls.last.method, 'requestNotificationsPermission');
      final background = stay.setLifecycle(AppLifecycleState.paused);
      permission!.complete(true);
      await Future.wait([enabling, background]);
      expect(stay.started, isFalse);
      expect(services(), isEmpty);
      await stay.setLifecycle(AppLifecycleState.resumed);
      expect(stay.started, isTrue);
      expect(services(), ['startForegroundService']);
    },
  );

  test('late permission cannot undo a forget-host action', () async {
    await online();
    permission = Completer<bool>();
    final enabling = stay.setEnabled(true);
    await Future<void>.delayed(Duration.zero);
    expect(calls.last.method, 'requestNotificationsPermission');
    final forgetting = stay.setLink(paired: false, online: false);
    permission!.complete(true);
    await Future.wait([enabling, forgetting]);
    await online();
    expect(stay.enabled, isFalse);
    expect(stay.started, isFalse);
    expect(services(), isEmpty);
    expect(await prefs.getBool('stayConnected'), isNot(isTrue));
  });

  test(
    'a disable during startup always wins, including the saved setting',
    () async {
      await online();
      starting = Completer<void>();
      final enabling = stay.setEnabled(true);
      await Future<void>.delayed(Duration.zero);
      expect(services(), ['startForegroundService']);
      final disabling = stay.setEnabled(false);
      starting!.complete();
      await Future.wait([enabling, disabling]);
      expect(stay.enabled, isFalse);
      expect(stay.started, isFalse);
      expect(await prefs.getBool('stayConnected'), isNot(isTrue));
      expect(services(), ['startForegroundService', 'stopForegroundService']);
    },
  );

  test(
    'failed stop is disclosed and retried, never reported as stopped',
    () async {
      await online();
      await stay.setEnabled(true);
      failure = 'stopForegroundService';
      await stay.setEnabled(false);
      expect(stay.enabled, isFalse);
      expect(stay.started, isTrue);
      expect(alerts, hasLength(1));
      failure = null;
      await stay.setLifecycle(AppLifecycleState.resumed);
      expect(stay.started, isFalse);
    },
  );

  test(
    'dispose stops without revoking consent or notifying dead listeners',
    () async {
      await online();
      await stay.setEnabled(true);
      changes.clear();
      await stay.dispose();
      await online();
      expect(stay.started, isFalse);
      expect(await prefs.getBool('stayConnected'), isTrue);
      expect(changes, isEmpty);
      expect(services(), ['startForegroundService', 'stopForegroundService']);
    },
  );
}
