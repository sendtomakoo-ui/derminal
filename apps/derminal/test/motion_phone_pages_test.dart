import 'package:derminal/app_state.dart';
import 'package:derminal/mobile.dart';
import 'package:derminal/motion.dart';
import 'package:derminal/protocol.dart';
import 'package:derminal/terminal_pane.dart';
import 'package:derminal/theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'client_fixture.dart';

class Phone extends AppState {
  Phone() : super(desktop: false) {
    status = LinkStatus.online;
    deviceId = 'phone';
    connectionId = 'phone-socket';
    gotSessions = true;
    update(first);
    update(second);
  }

  final host = ClientHost();

  @override
  void request(String type, [Json fields = const {}]) =>
      host.send(type, fields);

  void update(String sid, {String state = 'running'}) {
    sessions[sid] = Session.fromJson(
      item(sid, {
        'controller': deviceId,
        'controllerConnectionId': connectionId,
        'status': state,
      }),
    );
    notifyListeners();
  }

  void change(VoidCallback action) {
    action();
    notifyListeners();
  }
}

Future<Phone> openPhone(
  WidgetTester tester, {
  bool terminal = false,
  bool reduced = false,
  ThemeSpec? theme,
  void Function(Phone)? prepare,
}) async {
  preferences();
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(400, 800);
  addTearDown(tester.view.reset);
  final app = Phone();
  addTearDown(app.dispose);
  prepare?.call(app);
  if (terminal) app.select(first);
  await tester.pumpWidget(
    Motion(
      preference: reduced ? MotionPreference.reduced : MotionPreference.full,
      child: MaterialApp(
        theme: derminalTheme(desktop: false, spec: theme),
        home: ListenableBuilder(
          listenable: app,
          builder: (_, _) => MobileWorkspace(app: app),
        ),
      ),
    ),
  );
  await tester.pump();
  return app;
}

Future<void> settled(WidgetTester tester) async {
  await tester.pumpAndSettle();
  expect(tester.binding.transientCallbackCount, 0);
}

Future<void> _gesture(
  WidgetTester tester,
  String method, [
  double progress = 0,
]) async {
  const channel = SystemChannels.backGesture;
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    channel.name,
    channel.codec.encodeMethodCall(
      MethodCall(method, {
        'touchOffset': [1.0, 200.0],
        'progress': progress,
        'swipeEdge': 0,
      }),
    ),
    null,
  );
  await tester.pump();
}

void main() {
  final pane = find.byType(TerminalPane);
  for (final reduced in [false, true]) {
    testWidgets(
      'phone pages follow selection and system back, reduced=$reduced',
      (tester) async {
        final app = await openPhone(tester, reduced: reduced);
        await tester.tap(find.text('First'));
        await tester.pump();
        await tester.pump(Motion.page ~/ 2);
        expect(
          tester.getTopLeft(pane).dx,
          reduced ? isZero : inExclusiveRange(0, 400),
        );
        await tester.pump(Motion.page ~/ 2);
        expect(tester.getTopLeft(pane).dx, 0);
        await settled(tester);
        final state = tester.state(pane);
        app.update(second);
        await tester.pump();
        expect(tester.state(pane), same(state));
        expect(app.host.sent('resize').length, lessThanOrEqualTo(1));
        await tester.binding.handlePopRoute();
        await tester.pump(); // Dispatch through the outer NavigatorPopHandler.
        await tester.pump(); // Start the nested route's reverse ticker.
        await tester.pump(Motion.page ~/ 2);
        expect(app.mobileTerminal, isFalse);
        expect(app.selected, first);
        expect(
          tester.getTopLeft(pane).dx,
          reduced ? isZero : inExclusiveRange(0, 400),
        );
        await tester.pump(Motion.page ~/ 2);
        await settled(tester);
        expect(pane, findsNothing);
        expect(find.text('First'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'predictive back cancels halfway without changing the pane, then commits',
    (tester) async {
      final app = await openPhone(tester, terminal: true);
      await settled(tester);
      final state = tester.state(pane);
      await _gesture(tester, 'startBackGesture');
      await _gesture(tester, 'updateBackGestureProgress', .5);
      expect(tester.getTopLeft(pane).dx, inExclusiveRange(0, 400));
      await _gesture(tester, 'cancelBackGesture');
      await settled(tester);
      expect(tester.getTopLeft(pane).dx, 0);
      expect(tester.state(pane), same(state));
      expect(app.mobileTerminal, isTrue);
      await _gesture(tester, 'startBackGesture');
      await _gesture(tester, 'updateBackGestureProgress', .5);
      await _gesture(tester, 'commitBackGesture');
      await settled(tester);
      expect(app.mobileTerminal, isFalse);
      expect(pane, findsNothing);
    },
  );

  testWidgets(
    'rotation, lock, notification, exit, removal and unpair follow AppState',
    (tester) async {
      final app = await openPhone(tester, terminal: true);
      final state = tester.state(pane);
      tester.view.physicalSize = const Size(800, 400);
      await tester.pump();
      expect(tester.state(pane), same(state));
      app.change(() => app.locked = true);
      await tester.pump();
      await tester.binding.handlePopRoute();
      expect(app.mobileTerminal, isTrue);
      app.change(() => app.locked = false);
      await tester.pump();
      expect(tester.state(pane), same(state));
      app.select(second);
      await tester.pump();
      expect(tester.widget<TerminalPane>(pane).session.sid, second);
      app.update(second, state: 'completed');
      await tester.pump();
      expect(
        tester.widget<TerminalPane>(pane).session.status,
        SessionStatus.completed,
      );
      app.change(() {
        app.sessions.remove(second);
        app.selected = null;
        app.mobileTerminal = false;
      });
      await settled(tester);
      expect(pane, findsNothing);
      app.select(first);
      await tester.pump();
      app.change(() {
        app.status = LinkStatus.unpaired;
        app.mobileTerminal = false;
      });
      await settled(tester);
      expect(pane, findsNothing);
      expect(find.text('Scan QR code'), findsOneWidget);
    },
  );
}
