import 'package:flutter/foundation.dart';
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
                child: ExcludeFocus(excluding: _app.locked, child: navigator),
              ),
            if (_app.locked) LockedWorkspace(app: _app),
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
