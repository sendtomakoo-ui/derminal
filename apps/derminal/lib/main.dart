import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'desktop.dart';
import 'mobile.dart';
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

  @override
  void initState() {
    super.initState();
    _app = ref.read(appProvider)..addListener(_showAlert);
    WidgetsBinding.instance.addObserver(this);
  }

  void _showAlert() {
    if (_app.alertSerial == _lastAlert) return;
    _lastAlert = _app.alertSerial;
    final message = _app.alert;
    if (message == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _messenger.currentState
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _app.onBackground();
    }
    if (state == AppLifecycleState.resumed) _app.onForeground();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _app,
    builder: (context, child) => MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'DERMINAL',
      scaffoldMessengerKey: _messenger,
      theme: derminalTheme(dark: _app.dark, desktop: _app.desktop),
      builder: (context, navigator) => Stack(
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
      home: _app.desktop
          ? DesktopWorkspace(app: _app)
          : MobileWorkspace(app: _app),
    ),
  );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _app.removeListener(_showAlert);
    super.dispose();
  }
}
