import 'dart:async';

import 'package:derminal/motion.dart';
import 'package:derminal/protocol.dart';
import 'package:derminal/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'working dots share a clock and stop when hidden, reduced or idle',
    (tester) async {
      final timers = <Timer>[];
      final binding = tester.binding;
      final active = timers.where((timer) => timer.isActive);
      Future<void> show(SessionStatus status, {bool reduced = false}) =>
          tester.pumpWidget(
            MaterialApp(
              home: Motion(
                preference: reduced
                    ? MotionPreference.reduced
                    : MotionPreference.system,
                child: Row(children: [StatusPill(status), StatusPill(status)]),
              ),
            ),
          );
      final dots = find.descendant(
        of: find.byType(StatusPill),
        matching: find.byType(Opacity),
      );
      List<double> levels() => tester
          .widgetList<Opacity>(dots)
          .map((widget) => widget.opacity)
          .toList();
      await runZoned(
        () async {
          await show(SessionStatus.working);
          expect(find.byType(CircularProgressIndicator), findsNothing);
          expect(active, hasLength(1));
          final start = levels();
          expect(start, hasLength(2));
          await tester.pump(const Duration(milliseconds: 60));
          expect(levels(), start);
          await tester.pump(const Duration(milliseconds: 30));
          expect(levels(), isNot(start));
          expect(levels().first, levels().last);
          binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
          await tester.pump(const Duration(milliseconds: 100));
          expect(active, isEmpty);
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await tester.pump();
          expect(active, hasLength(1));
          await show(SessionStatus.working, reduced: true);
          expect(active, isEmpty);
          await show(SessionStatus.working);
          expect(active, hasLength(1));
          await show(SessionStatus.running);
          expect(active, isEmpty);
        },
        zoneSpecification: ZoneSpecification(
          createPeriodicTimer: (self, parent, zone, period, callback) {
            final timer = parent.createPeriodicTimer(zone, period, callback);
            timers.add(timer);
            return timer;
          },
        ),
      );
    },
  );
}
