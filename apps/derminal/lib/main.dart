import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'desktop.dart';
import 'middle_scroll.dart';
import 'mobile.dart';
import 'motion.dart';
import 'theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks([
      'JetBrains Mono',
    ], await rootBundle.loadString('assets/fonts/OFL.txt'));
  });
  runApp(const ProviderScope(child: DerminalApp()));
}

class DerminalApp extends ConsumerStatefulWidget {
  const DerminalApp({super.key});
  @override
  ConsumerState<DerminalApp> createState() => _DerminalAppState();
}

class _DerminalAppState extends ConsumerState<DerminalApp>
    with WidgetsBindingObserver {
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  final _snapshot = GlobalKey<_ThemeSnapshotState>();
  late final AppState _app;
  int _lastAlert = 0;
  final _queued = <String>{};
  late bool _locked;
  ThemeSpec? _activeTheme;
  late ThemeData _theme;

  ThemeData get _appTheme {
    if (_activeTheme != _app.themeSpec) {
      _activeTheme = _app.themeSpec;
      _theme = derminalTheme(spec: _activeTheme, desktop: _app.desktop);
    }
    return _theme;
  }

  @override
  void initState() {
    super.initState();
    _app = ref.read(appProvider)..addListener(_appChanged);
    _locked = _app.locked;
    WidgetsBinding.instance.addObserver(this);
    _app.setServiceLifecycle(WidgetsBinding.instance.lifecycleState);
  }

  void _appChanged() {
    if (_activeTheme != _app.themeSpec || _locked != _app.locked) {
      final old = _activeTheme;
      final next = _app.themeSpec;
      if (_locked ||
          _app.locked ||
          Motion.fromKeyboard ||
          old == null ||
          old.copyWith(fontSize: next.fontSize).encode() == next.encode()) {
        _snapshot.currentState?.clear();
      } else {
        _snapshot.currentState?.capture();
      }
      setState(() => _locked = _app.locked);
    }
    if (_app.alertSerial == _lastAlert) return;
    _lastAlert = _app.alertSerial;
    final message = _app.alert;
    if (message == null || !_queued.add(message)) return;
    final keyboard = Motion.fromKeyboard;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final messenger = _messenger.currentState;
      if (!mounted || messenger == null) return;
      await messenger
          .showSnackBar(
            SnackBar(content: Text(message)),
            snackBarAnimationStyle:
                keyboard || Motion.reduced(messenger.context)
                ? AnimationStyle.noAnimation
                : Motion.snackbarStyle,
          )
          .closed;
      _queued.remove(message);
    });
  }

  // This observer precedes MaterialApp's navigator. Back must leave the lock
  // screen without popping even a dialog or editor on the hidden stack.
  @override
  Future<bool> didPopRoute() async {
    if (!_app.locked || _app.desktop) return false;
    await SystemNavigator.pop();
    return true;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _app.setServiceLifecycle(state);
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _app.onBackground();
    }
    if (state == AppLifecycleState.resumed) _app.onForeground();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _app,
    builder: (_, child) => Motion(preference: _app.motion, child: child!),
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'DERMINAL',
      scaffoldMessengerKey: _messenger,
      theme: _appTheme,
      themeAnimationDuration: Duration.zero,
      builder: (context, navigator) => MiddleScroll(
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (navigator != null)
              Offstage(
                offstage: _app.locked,
                child: ExcludeFocus(
                  excluding: _app.locked,
                  child: _ThemeSnapshot(key: _snapshot, child: navigator),
                ),
              ),
            PhoneLock(app: _app),
          ],
        ),
      ),
      home: ListenableBuilder(
        listenable: _app,
        builder: (_, _) => _app.desktop
            ? DesktopWorkspace(app: _app)
            : MobileWorkspace(app: _app),
      ),
    ),
  );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _app.removeListener(_appChanged);
    super.dispose();
  }
}

// Only the unlocked navigator is captured. The lock screen is a sibling, not
// a descendant, and any old pixels are discarded before switching lock state.
class _ThemeSnapshot extends StatefulWidget {
  const _ThemeSnapshot({required super.key, required this.child});
  final Widget child;

  @override
  State<_ThemeSnapshot> createState() => _ThemeSnapshotState();
}

class _ThemeSnapshotState extends State<_ThemeSnapshot>
    with SingleTickerProviderStateMixin {
  final _boundary = GlobalKey();
  late final _fade = AnimationController(vsync: this, duration: Motion.viewFade)
    ..addStatusListener((status) {
      if (status == AnimationStatus.dismissed) _release();
    });
  ui.Image? _frame;

  void _release() {
    _frame?.dispose();
    _frame = null;
  }

  void clear() {
    _fade.value = 0;
    _release();
  }

  void capture() {
    final boundary =
        _boundary.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    clear();
    if (boundary == null ||
        !boundary.attached ||
        !boundary.hasSize ||
        boundary.size.isEmpty ||
        (kDebugMode && boundary.debugNeedsPaint)) {
      return;
    }
    try {
      _frame = boundary.toImageSync(
        pixelRatio: View.of(context).devicePixelRatio,
      );
    } on Exception {
      // A view being detached may no longer have a surface to capture.
      return;
    }
    _fade.reverse(from: 1);
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      RepaintBoundary(key: _boundary, child: widget.child),
      IgnorePointer(
        child: AnimatedBuilder(
          animation: _fade,
          builder: (_, _) {
            final image = _frame;
            return image == null
                ? const SizedBox.shrink()
                : Opacity(
                    opacity: 1 - Curves.ease.transform(1 - _fade.value),
                    child: RawImage(image: image, fit: BoxFit.fill),
                  );
          },
        ),
      ),
    ],
  );

  @override
  void dispose() {
    _fade.dispose();
    _release();
    super.dispose();
  }
}
