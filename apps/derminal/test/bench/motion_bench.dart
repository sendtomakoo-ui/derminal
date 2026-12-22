// Build with flutter build windows --profile -t test/bench/motion_bench.dart.
// The native Windows runner activates its window before Dart starts.
// Set BENCH_NOSTREAM to measure UI motion without fake terminal output.
// BENCH_WORKLOAD: plain (default), mixed (ANSI TUI), or blank (empty lines).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:derminal/app_state.dart';
import 'package:derminal/desktop.dart';
import 'package:derminal/host_link.dart';
import 'package:derminal/motion.dart';
import 'package:derminal/protocol.dart';
import 'package:derminal/session_tools.dart';
import 'package:derminal/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const _connection = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';
final _ids = [
  for (var i = 1; i <= 4; i++) '00000000-0000-4000-8000-00000000000$i',
];

// A scrolling, styled coding session. The last four writes update the same
// status row, like a terminal UI redrawing while a command is in flight.
String _mixed(int tick) => switch (tick % 14) {
  0 => '\x1b[1;36m● Read\x1b[0m lib/workspace.dart\r\n',
  1 => '  └─ \x1b[2mRead 120 lines (ctrl+o to expand)\x1b[0m\r\n',
  2 => '• Updating \x1b[3;33mthe frame counter\x1b[0m and tests\r\n',
  3 => '  \x1b[1mUpdate\x1b[0m\x1b[5Cmain.dart:$tick\r\n',
  4 => '  \x1b[41;97m- final count = oldValue;   \x1b[0m\r\n',
  5 => '  \x1b[42;30m+ final count = nextValue;  \x1b[0m\r\n',
  6 => '│ \x1b[32mTests passed\x1b[0m │ \u{1f680} 你好 \u{1f4c1} │\r\n',
  7 => '  \x1b[4mopen file\x1b[0m \x1b[2mctrl + click to view\x1b[0m\r\n',
  8 => '\x1b[7m EDIT \x1b[0m \x1b[36mmain\x1b[0m\x1b[8CContext: 42%\r\n',
  9 => '╰─ \x1b[1;32mDone\x1b[0m  2 files changed, 4 insertions\r\n',
  final i =>
    '\r\x1b[33m${'⠋⠙⠹⠸'[i - 10]} Working\x1b[0m  step $tick${i == 13 ? '\r\n' : ''}',
};

class _Host implements LocalHost, HostLink {
  final workload = Platform.environment['BENCH_WORKLOAD'] ?? 'plain';
  int _tick = 0;
  final _frames = StreamController<Object>();
  final _offsets = <String, int>{};
  final ready = Completer<void>();

  @override
  late final events = StreamIterator<Object>(_frames.stream);

  @override
  Future<({HostLink link, Json auth})> connect() async => (
    link: this,
    auth: {'connectionId': _connection, 'deviceId': 'local', 'readOnly': false},
  );

  @override
  void send(String type, [Json fields = const {}]) {
    switch (type) {
      case 'list':
        _frames.add(
          jsonEncode({
            't': 'sessions',
            'items': [
              for (final (i, sid) in _ids.indexed)
                {
                  'sid': sid,
                  'title': 'Bench ${i + 1}',
                  'status': 'running',
                  'controllerConnectionId': _connection,
                },
            ],
          }),
        );
      case 'subscribe':
        _offsets[fields['sid'] as String] = fields['from'] as int;
        if (!ready.isCompleted) ready.complete();
      case 'unsubscribe':
        _offsets.remove(fields['sid']);
    }
  }

  // Send protocol frames, not direct terminal writes, to every visible pane.
  void stream(Timer timer) {
    final line = utf8.encode(switch (workload) {
      'blank' => '\r\n',
      'mixed' => _mixed(_tick++),
      _ => 'frame ${timer.tick}: streaming terminal output\r\n',
    });
    for (final sid in _offsets.keys) {
      final bytes = Uint8List(25 + line.length)
        ..[0] = 1
        ..[7] = 0x40
        ..[9] = 0x80
        ..[16] = _ids.indexOf(sid) + 1
        ..setAll(25, line);
      ByteData.sublistView(bytes).setUint64(17, _offsets[sid]!);
      _offsets[sid] = _offsets[sid]! + line.length;
      _frames.add(bytes);
    }
  }

  @override
  Future<void> close() => events.cancel();
  @override
  Never noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Fake host only');
}

// Drive actual input handlers without flutter_test, OS input or window focus.
Element _find(bool Function(Element) matches) {
  Element? found;
  void visit(Element element) {
    if (found != null) return;
    if (matches(element)) {
      found = element;
    } else {
      element.visitChildren(visit);
    }
  }

  visit(WidgetsBinding.instance.rootElement!);
  return found ?? (throw StateError('Missing bench control'));
}

int _pointer = 0;
void _tap(Element element) {
  final box = element.findRenderObject()! as RenderBox;
  final center = box.localToGlobal(box.size.center(Offset.zero));
  final binding = WidgetsBinding.instance;
  binding.handlePointerEvent(
    PointerDownEvent(pointer: ++_pointer, position: center),
  );
  binding.handlePointerEvent(
    PointerUpEvent(pointer: _pointer, position: center),
  );
}

void _button(String label) => _tap(
  _find(
    (e) => e.widget is ToolButton && (e.widget as ToolButton).label == label,
  ),
);
void _tab(int n) => _tap(
  _find(
    (e) =>
        e.widget is Text &&
        (e.widget as Text).data == 'Bench $n' &&
        e.findAncestorWidgetOfExactType<ReorderableListView>() != null,
  ),
);
void _dismiss() =>
    Navigator.of(_find((e) => e.widget is DesktopWorkspace)).pop();

// FrameTiming batches may arrive after several steps. Mark boundaries in the
// engine's own vsync clock instead of assigning a batch to the current step.
Future<int> _vsync() {
  final completer = Completer<int>();
  final binding = WidgetsBinding.instance;
  binding.scheduleFrameCallback(
    (_) =>
        completer.complete(binding.currentSystemFrameTimeStamp.inMicroseconds),
  );
  return completer.future;
}

Json _stats(String name, List<FrameTiming> frames) {
  if (frames.isEmpty) throw StateError('No frame timings for $name');
  Json distribution(Duration Function(FrameTiming) get) {
    final sorted = frames.map((f) => get(f).inMicroseconds).toList()..sort();
    return {
      'medianMs': sorted[sorted.length ~/ 2] / 1000,
      'worstMs': sorted.last / 1000,
      'p99Ms': sorted[(sorted.length * .99).ceil() - 1] / 1000,
    };
  }

  return {
    'step': name,
    'frames': frames.length,
    'build': distribution((f) => f.buildDuration),
    'raster': distribution((f) => f.rasterDuration),
    'total': distribution((f) => f.totalSpan),
    // Build and raster run in parallel, so each has the whole frame budget.
    'over4.2ms': frames
        .where(
          (f) =>
              f.buildDuration.inMicroseconds > 4200 ||
              f.rasterDuration.inMicroseconds > 4200,
        )
        .length,
  };
}

// Render one moving box in the same window, before the workspace or its
// stream exists. Exclude startup and scene changes from both samples.
Future<(int, int)> _baseline() async {
  runApp(
    ColoredBox(
      color: const Color(0xff101010),
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: -1, end: 1),
        duration: const Duration(seconds: 3),
        builder: (_, x, child) =>
            Align(alignment: Alignment(x, 0), child: child),
        child: const SizedBox.square(
          dimension: 60,
          child: ColoredBox(color: Color(0xff808080)),
        ),
      ),
    ),
  );
  await WidgetsBinding.instance.endOfFrame;
  await Future<void>.delayed(const Duration(milliseconds: 500));
  final start = await _vsync();
  await Future<void>.delayed(const Duration(milliseconds: 1500));
  return (start, await _vsync());
}

Future<void> _measure(
  AppState app,
  File? output,
  VoidCallback startWorkspace,
) async {
  final frames = <FrameTiming>[];
  final binding = WidgetsBinding.instance;
  binding.addTimingsCallback(frames.addAll);
  final (baselineStart, baselineEnd) = await _baseline();
  startWorkspace();
  await binding.endOfFrame;
  final steps = <String, VoidCallback>{
    'no-motion': binding.scheduleFrame,
    'sidebar-close': () => _button('Hide sessions sidebar'),
    'sidebar-open': () => _button('Show sessions sidebar'),
    'details-open': () => _button('Session details'),
    'details-close': () => _button('Hide session details'),
    'tab-third': () => _tab(3),
    'tab-first': () => _tab(1),
    'split-close': () => _button('Remove split pane'),
    'split-chooser': () => _button('Split into columns'),
    'split-open': () => _tap(_find((e) => e.widget is SimpleDialogOption)),
    'dialog-open': () => _button('Settings'),
    'dialog-close': _dismiss,
    'menu-open': () => _tap(_find((e) => e.widget is SessionActions)),
    'menu-close': _dismiss,
  };
  final markers = <int>[];
  for (final warmup in [true, false]) {
    for (final step in steps.entries) {
      final start = await _vsync();
      if (!warmup) markers.add(start);
      step.value();
      await Future<void>.delayed(const Duration(milliseconds: 420));
      if ((step.key == 'tab-third' && app.selected != _ids[2]) ||
          (step.key == 'tab-first' && app.selected != _ids[0]) ||
          (step.key == 'split-close' && app.split != null) ||
          (step.key == 'split-open' && app.split != _ids[1])) {
        throw StateError('Bench action failed: ${step.key}');
      }
    }
  }
  markers.add(await _vsync());
  int stamp(FrameTiming frame) =>
      frame.timestampInMicroseconds(FramePhase.vsyncStart);
  // Wait for the batch containing the end marker, excluding those drain frames.
  for (
    var i = 0;
    i < 40 && (frames.isEmpty || stamp(frames.last) < markers.last);
    i++
  ) {
    // When the UI becomes idle the engine may have no more frames to
    // flush its last batch. These vsyncs are outside the measured ranges.
    binding.scheduleFrame();
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  binding.removeTimingsCallback(frames.addAll);
  if (frames.isEmpty || stamp(frames.last) < markers.last) {
    throw StateError('Incomplete frame timing batch');
  }
  List<FrameTiming> between(int start, int end) =>
      frames.where((f) => stamp(f) >= start && stamp(f) < end).toList();
  final lines = [
    jsonEncode(_stats('baseline', between(baselineStart, baselineEnd))),
  ];
  final measured = <FrameTiming>[];
  final panels = <FrameTiming>[];
  for (final (i, name) in steps.keys.indexed) {
    final sample = between(markers[i], markers[i + 1]);
    lines.add(jsonEncode(_stats(name, sample)));
    measured.addAll(sample);
    if (name.startsWith('sidebar-') || name.startsWith('details-')) {
      panels.addAll(sample);
    }
  }
  lines.add(jsonEncode(_stats('panels', panels)));
  lines.add(
    jsonEncode({
      ..._stats('total', measured),
      'warmupFramesExcluded': between(baselineEnd, markers.first).length,
    }),
  );
  final report = '${lines.join('\n')}\n';
  if (output != null) await output.writeAsString(report, flush: true);
  stdout.write(report);
  await stdout.flush();
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  SharedPreferencesAsyncPlatform.instance =
      InMemorySharedPreferencesAsync.withData({});
  final host = _Host();
  final app = AppState(desktop: true, localHost: host);
  Timer? output;
  var result = 1;
  try {
    final path = Platform.environment['DERMINAL_BENCH_OUT'];
    final file = path == null || path.isEmpty ? null : File(path).absolute;
    final local = Platform.environment['LOCALAPPDATA'];
    if (file != null &&
        local != null &&
        file.uri.normalizePath().toString().toLowerCase().startsWith(
          Directory(local).uri.toString().toLowerCase(),
        )) {
      throw StateError('Choose a bench output path outside LOCALAPPDATA');
    }
    // Skip initialize(): no Windows notification registration or local discovery.
    app.retryNow();
    await host.ready.future.timeout(const Duration(seconds: 5));
    for (final id in _ids.reversed) {
      app.select(id);
    }
    app.setSplit(_ids[1], vertical: true);
    await _measure(app, file, () {
      runApp(
        Motion(
          preference: MotionPreference.full,
          child: MaterialApp(
            theme: derminalTheme(desktop: true),
            themeAnimationDuration: Duration.zero,
            home: ListenableBuilder(
              listenable: app,
              builder: (_, _) =>
                  DesktopWorkspace(app: app, manageWindow: false),
            ),
          ),
        ),
      );
      if (Platform.environment['BENCH_NOSTREAM'] == null) {
        output = Timer.periodic(const Duration(milliseconds: 16), host.stream);
      }
    }).timeout(const Duration(seconds: 45));
    result = 0;
  } catch (error, stack) {
    stderr.writeln('$error\n$stack');
  } finally {
    output?.cancel();
    app.dispose();
    exit(result);
  }
}
