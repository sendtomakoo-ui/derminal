import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'app_state.dart';
import 'motion.dart';
import 'protocol.dart';
import 'session_tools.dart';
import 'terminal_pane.dart';
import 'theme.dart';

class MobileWorkspace extends StatefulWidget {
  const MobileWorkspace({super.key, required this.app});
  final AppState app;

  @override
  State<MobileWorkspace> createState() => _MobileWorkspaceState();
}

class _PhonePage extends Page<void> {
  _PhonePage(String name, this.child, {this.instant = false})
    : super(key: ValueKey(name), name: name);

  final Widget child;
  final bool instant;

  @override
  Route<void> createRoute(BuildContext context) => PageRouteBuilder<void>(
    settings: this,
    transitionDuration: instant ? Duration.zero : Motion.page,
    reverseTransitionDuration: Motion.page,
    // Read the latest page, not the child captured when the route was pushed.
    pageBuilder: (context, _, _) =>
        (ModalRoute.settingsOf(context)! as _PhonePage).child,
    transitionsBuilder: (context, animation, _, child) =>
        Motion.reduced(context)
        ? FadeTransition(
            opacity: animation.drive(CurveTween(curve: Curves.ease)),
            child: child,
          )
        : SlideTransition(
            position: animation.drive(
              Tween(
                begin: const Offset(1, 0),
                end: Offset.zero,
              ).chain(CurveTween(curve: Motion.drawer)),
            ),
            child: child,
          ),
  );
}

class _PhoneNavigator extends NavigatorObserver {
  Route<dynamic>? top;

  @override
  void didChangeTop(
    Route<dynamic> topRoute,
    Route<dynamic>? previousTopRoute,
  ) => top = topRoute;
}

class _MobileWorkspaceState extends State<MobileWorkspace>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final _pages = _PhoneNavigator();
  PageRoute<dynamic>? _gesture;
  String? _gestureSid;
  bool _instant = false;
  bool _pairing = false;
  bool _pairSuccess = false;
  Key _workspaceKey = UniqueKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    app.addListener(_changed);
    _startRows();
  }

  void _changed() {
    _instant = Motion.fromKeyboard;
    _startRows();
    if (app.status == LinkStatus.unpaired) {
      if (_pages.navigator != null) _workspaceKey = UniqueKey();
      _pairing = app.pairing;
      _pairSuccess = false;
    } else if (_pairing) {
      _pairSuccess = !_instant;
      _pairing = false;
    }
    if (_gesture != null &&
        (app.locked || !app.mobileTerminal || _gestureSid != app.selected)) {
      handleCancelBackGesture();
    }
    if (!app.mobileTerminal || app.selected != _searchSid) _searchSid = null;
  }

  // The outer MaterialApp can also have a modal above this nested navigator.
  @override
  bool handleStartBackGesture(PredictiveBackEvent event) {
    final top = _pages.top;
    if (event.isButtonEvent ||
        app.locked ||
        !app.mobileTerminal ||
        ModalRoute.of(context)?.isCurrent != true ||
        top is! PageRoute ||
        top.settings is! _PhonePage ||
        !top.popGestureEnabled) {
      return false;
    }
    _gestureSid = app.selected;
    _gesture = top..handleStartBackGesture(progress: 1 - event.progress);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent event) =>
      _gesture?.handleUpdateBackGestureProgress(progress: 1 - event.progress);

  @override
  void handleCancelBackGesture() {
    final route = _gesture;
    _gesture = null;
    route?.handleCancelBackGesture();
  }

  @override
  void handleCommitBackGesture() {
    final route = _gesture;
    _gesture = null;
    route?.handleCommitBackGesture();
  }

  String? _searchSid;
  final _filter = TextEditingController();
  SessionFilter? _lifecycle;
  SessionActivity? _activity;
  AppState get app => widget.app;

  Future<void> _scan() async {
    final code = await Navigator.of(context).push<({String raw, String name})>(
      PageRouteBuilder(
        transitionDuration: Motion.fromKeyboard
            ? Duration.zero
            : Motion.viewFade,
        reverseTransitionDuration: Motion.viewFade,
        pageBuilder: (_, _, _) => const _Scanner(),
        transitionsBuilder: (_, animation, _, child) => FadeTransition(
          opacity: animation.drive(CurveTween(curve: Curves.ease)),
          child: child,
        ),
      ),
    );
    if (code != null && mounted && !app.locked) {
      await app.pair(code.raw, code.name);
    }
  }

  AppBar _top({
    required Widget title,
    Widget? leading,
    List<Widget> actions = const [],
  }) => AppBar(leading: leading, title: title, actions: actions);

  @override
  Widget build(BuildContext context) {
    // Never keep a live session visible as an outgoing pairing screen.
    return _PhoneFade(
      key: _workspaceKey,
      duration: _instant ? Duration.zero : Motion.viewFade,
      child: _workspace(context),
    );
  }

  Widget _workspace(BuildContext context) {
    final c = DerminalColors.of(context);
    if (app.status == LinkStatus.unpaired || app.status == LinkStatus.loading) {
      return Scaffold(
        appBar: AppBar(
          title: const Wordmark(),
          actions: [
            ToolButton(
              'Settings',
              Icons.settings_outlined,
              () => showSettings(context, app),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: _PhoneFade(
            duration: _instant ? Duration.zero : Motion.viewFade,
            child: KeyedSubtree(
              key: ValueKey((app.status, app.pairing)),
              child: app.status == LinkStatus.loading
                  ? const EmptyWorkspace(
                      title: 'Opening DERMINAL',
                      message: 'DERMINAL is loading your preferences.',
                      icon: Icons.hourglass_empty,
                    )
                  : app.pairing
                  ? EmptyWorkspace(
                      title: 'Pairing with the host',
                      message:
                          app.pairProgress ??
                          'DERMINAL is waiting for the host.',
                      icon: Icons.phonelink_setup,
                      action: OutlinedButton(
                        onPressed: app.cancelPair,
                        child: const Text('Cancel pairing'),
                      ),
                    )
                  : EmptyWorkspace(
                      title: 'Pair this device',
                      message: 'Connect this device and your PC to the same Tailscale network. On the PC, choose "Pair a device" in DERMINAL.',
                      icon: Icons.phonelink,
                      action: FilledButton.icon(
                        onPressed: _scan,
                        icon: const Icon(Icons.qr_code_scanner),
                        label: const Text('Scan QR code'),
                      ),
                    ),
            ),
          ),
        ),
      );
    }
    final session = app.current;
    final handle = app.currentTerminal;
    return NavigatorPopHandler<Object?>(
      enabled: !app.locked,
      onPopWithResult: (_) {
        if (app.locked) return;
        final navigator = _pages.navigator;
        if (_pages.top?.settings is _PhonePage && app.mobileTerminal) {
          navigator?.pop();
        } else {
          navigator?.maybePop();
        }
      },
      child: Navigator(
        observers: [_pages],
        onDidRemovePage: (page) {
          if (page.name == 'terminal' && app.mobileTerminal) app.goToSessions();
        },
        pages: [
          _PhonePage('sessions', _sessions(context, c)),
          if (app.mobileTerminal && session != null && handle != null)
            _PhonePage(
              'terminal',
              _terminal(context, c, session, handle),
              instant: _instant,
            ),
        ],
      ),
    );
  }

  Widget _terminal(
    BuildContext context,
    DerminalColors c,
    Session session,
    TerminalSession handle,
  ) {
    final search = _searchSid == session.sid;
    // A host removal retires the controller at the next frame. Don't keep
    // a stale pane alive through a reverse transition.
    return ListenableBuilder(
      listenable: app,
      builder: (_, child) => app.terminalFor(session.sid) == handle
          ? child!
          : const SizedBox.shrink(),
      child: _LandscapeBars(
        media: MediaQuery.of(context),
        bars: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _top(
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    session.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  SessionBadge(app: app, session: session),
                ],
              ),
              leading: const BackButton(),
              actions: [
                ToolButton(
                  'Find in terminal',
                  Icons.search,
                  () =>
                      setState(() => _searchSid = search ? null : session.sid),
                  selected: search,
                ),
                ToolButton(
                  'Session details',
                  Icons.info_outline,
                  () => showDetails(context, app, session),
                ),
              ],
            ),
            if (!app.online) _connection(context),
            _PhoneFade(
              duration: Motion.fade,
              child: app.online && app.readOnly
                  ? Material(
                      color: c.deck,
                      child: const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 4,
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.visibility_outlined, size: 16),
                            SizedBox(width: 7),
                            Expanded(child: Text('Read-only device')),
                          ],
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            if (!session.status.hasExitResult && canResumeSession(app, session))
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => resumeSession(app, session),
                  icon: const Icon(Icons.restart_alt),
                  label: const Text('Resume conversation'),
                ),
              ),
          ],
        ),
        pane: TerminalPane(
          key: ValueKey(session.sid),
          app: app,
          session: session,
          handle: handle,
          mobile: true,
          search: search,
          openSearch: () => setState(() => _searchSid = session.sid),
          closeSearch: () => setState(() => _searchSid = null),
        ),
      ),
    );
  }

  AnimationController? _entrance;
  bool _instantFilter = false;

  void _startRows() {
    if (_entrance != null || app.sessions.isEmpty) return;
    _entrance = AnimationController(vsync: this, duration: Motion.panel);
    if (_instant || app.mobileTerminal) {
      _entrance!.value = 1;
    } else {
      _entrance!.forward();
    }
  }

  Widget _row(int index, Session _, Widget child) {
    // Stagger by 30 ms, capping the entire entrance at one panel transition.
    final delay = Motion.fade * (index.clamp(0, 4) / 4);
    final start = delay.inMicroseconds / Motion.panel.inMicroseconds;
    final end =
        (delay + Motion.fade).inMicroseconds / Motion.panel.inMicroseconds;
    return FadeTransition(
      alwaysIncludeSemantics: true,
      opacity: _entrance!.drive(
        CurveTween(curve: Interval(start, end, curve: Curves.ease)),
      ),
      child: child,
    );
  }

  Widget _sessions(BuildContext context, DerminalColors c) {
    return Scaffold(
      appBar: _top(
        title: TweenAnimationBuilder<double>(
          duration: Motion.viewFade,
          curve: Motion.out,
          tween: Tween(
            begin: _pairSuccess && !Motion.reduced(context)
                ? Motion.menuScale
                : 1,
            end: 1,
          ),
          builder: (_, scale, child) =>
              Transform.scale(scale: scale, child: child),
          child: const Wordmark(),
        ),
        actions: [
          ToolButton(
            'Discovered sessions',
            Icons.manage_search,
            () => showDiscovery(context, app),
          ),
          ToolButton(
            'Settings',
            Icons.settings_outlined,
            () => showSettings(context, app),
          ),
        ],
      ),
      floatingActionButton: app.canWrite
          ? FloatingActionButton.extended(
              onPressed: () => newSession(context, app),
              icon: const Icon(Icons.add),
              label: const Text('New session'),
            )
          : null,
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            _connection(context),
            _PhoneFade(
              duration: Motion.fade,
              child: app.readOnly && app.online
                  ? Material(
                      color: c.deck,
                      child: const ListTile(
                        dense: true,
                        leading: Icon(Icons.visibility_outlined),
                        title: Text('Read-only device'),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            const Divider(),
            if (app.sessions.isNotEmpty) _filters(context),
            Expanded(
              child: app.sessions.isEmpty
                  ? EmptyWorkspace(
                      title: app.gotSessions
                          ? 'No sessions'
                          : 'Waiting for sessions',
                      message: app.gotSessions
                          ? app.readOnly
                                ? 'Sessions you start on your PC appear here.'
                                : 'Start a session in an approved folder or resume a saved conversation.'
                          : 'Sessions appear when this device connects to the host.',
                      icon: Icons.terminal,
                    )
                  : _PhoneFade(
                      duration: _instantFilter ? Duration.zero : Motion.fade,
                      child: SessionList(
                        key: ValueKey((_lifecycle, _activity)),
                        app: app,
                        wrapRow: _row,
                        filter: _filter.text,
                        lifecycle: _lifecycle,
                        activity: app.hostSupports('session_activity')
                            ? _activity
                            : null,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filters(BuildContext context) {
    final gap = DerminalTheme.of(context).layout.spacing;
    Widget chip(String label, bool selected, ValueChanged<bool> change) =>
        Padding(
          padding: EdgeInsets.only(right: gap / 2),
          child: FilterChip(
            label: Text(label),
            tooltip: 'Filter by $label',
            selected: selected,
            onSelected: (value) => setState(() {
              _instantFilter = Motion.fromKeyboard;
              change(value);
            }),
          ),
        );
    return Padding(
      padding: EdgeInsets.fromLTRB(gap, gap, gap, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FilterField(
            label: 'Search sessions',
            hint: 'Title, folder or group',
            controller: _filter,
            onChanged: () => setState(() {}),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final filter in SessionFilter.values)
                  chip(
                    switch (filter) {
                      SessionFilter.running => 'Running',
                      SessionFilter.exited => 'Exited',
                      SessionFilter.disconnected => 'Disconnected',
                    },
                    _lifecycle == filter,
                    (on) => _lifecycle = on ? filter : null,
                  ),
                if (app.hostSupports('session_activity'))
                  for (final activity in [
                    SessionActivity.claude,
                    SessionActivity.powershell,
                  ])
                    chip(
                      activity == SessionActivity.claude
                          ? 'Claude'
                          : 'PowerShell',
                      _activity == activity,
                      (on) => _activity = on ? activity : null,
                    ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    app.removeListener(_changed);
    _entrance?.dispose();
    _filter.dispose();
    super.dispose();
  }

  Widget _connection(BuildContext context) {
    final c = DerminalColors.of(context);
    final retry =
        app.status == LinkStatus.retrying || app.status == LinkStatus.blocked;
    return Material(
      color: c.deck,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: c.layout.spacing,
          vertical: c.layout.spacing / 2,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (app.hostName case final String name)
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      LinkReadout(app),
                    ],
                  ),
                ),
                if (retry)
                  TextButton(
                    onPressed: app.retryNow,
                    child: const Text('Reconnect'),
                  ),
              ],
            ),
            if (app.hostSupports('claude_account')) ClaudeAccountReadout(app),
            if (!app.online && app.statusDetail != null)
              Text(
                app.statusDetail!,
                style: TextStyle(fontSize: 12, color: c.muted),
              ),
          ],
        ),
      ),
    );
  }
}

/// Keep the old keyboard inset and bar space together until the fade ends.
/// Returning bars paint over the editing viewport, then take their space once.
class _LandscapeBars extends StatefulWidget {
  const _LandscapeBars({
    required this.media,
    required this.bars,
    required this.pane,
  });

  final MediaQueryData media;
  final Widget bars;
  final Widget pane;

  bool get editing =>
      media.orientation == Orientation.landscape && media.viewInsets.bottom > 0;

  @override
  State<_LandscapeBars> createState() => _LandscapeBarsState();
}

class _LandscapeBarsState extends State<_LandscapeBars>
    with SingleTickerProviderStateMixin {
  final _bars = GlobalKey();
  late bool _editing = widget.editing;
  late MediaQueryData _layout = widget.media;
  late final _fade =
      AnimationController(
        vsync: this,
        duration: Motion.fade,
        value: widget.editing ? 0 : 1,
      )..addStatusListener((status) {
        if (status.isCompleted || status.isDismissed) {
          setState(() {
            _editing = widget.editing;
            _layout = widget.media;
          });
        }
      });

  @override
  void didUpdateWidget(_LandscapeBars oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.editing != oldWidget.editing) {
      if (widget.editing) {
        _fade.reverse();
      } else {
        _fade.forward();
      }
    }
    if (!_fade.isAnimating) _layout = widget.media;
  }

  @override
  Widget build(BuildContext context) {
    final bars = FadeTransition(
      key: _bars,
      opacity: _fade.drive(CurveTween(curve: Curves.ease)),
      child: IgnorePointer(ignoring: widget.editing, child: widget.bars),
    );
    return MediaQuery(
      data: widget.media.copyWith(
        viewInsets: _layout.viewInsets,
        padding: _layout.padding,
      ),
      child: Scaffold(
        body: SafeArea(
          // AppBar paints and sets the icon style behind the status bar.
          top: false,
          child: Stack(
            children: [
              Column(
                children: [
                  if (_editing) SizedBox(height: _layout.padding.top) else bars,
                  Expanded(
                    child: Builder(
                      builder: (context) => MediaQuery.removePadding(
                        context: context,
                        removeTop: true,
                        child: widget.pane,
                      ),
                    ),
                  ),
                ],
              ),
              if (_editing && !_fade.isDismissed)
                Positioned(top: 0, left: 0, right: 0, child: bars),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }
}

class _PhoneFade extends StatelessWidget {
  const _PhoneFade({
    super.key,
    required this.child,
    this.duration = Motion.viewFade,
    this.reverseDuration,
  });
  final Duration? reverseDuration;
  final Widget child;
  final Duration duration;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: duration,
    reverseDuration: reverseDuration,
    switchInCurve: Curves.ease,
    switchOutCurve: Curves.ease,
    layoutBuilder: (current, previous) => Stack(
      fit: StackFit.passthrough,
      children: [
        for (final page in [...previous, ?current])
          ExcludeFocus(
            key: page.key,
            excluding: page != current,
            child: ExcludeSemantics(
              excluding: page != current,
              child: IgnorePointer(ignoring: page != current, child: page),
            ),
          ),
      ],
    ),
    // AnimatedSwitcher uses the child's key to retain the outgoing fade.
    child: KeyedSubtree(
      key: ValueKey(child.key ?? child.runtimeType),
      child: child,
    ),
  );
}

/// The navigator is already offstage on lock. Only the non-sensitive lock
/// screen can linger while the unlocked workspace becomes visible.
class PhoneLock extends StatelessWidget {
  const PhoneLock({super.key, required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) => _PhoneFade(
    duration: Duration.zero,
    reverseDuration: Motion.viewFade,
    child: app.locked ? LockedWorkspace(app: app) : const SizedBox.shrink(),
  );
}

class LockedWorkspace extends StatefulWidget {
  const LockedWorkspace({super.key, required this.app});
  final AppState app;
  @override
  State<LockedWorkspace> createState() => _LockedWorkspaceState();
}

class _LockedWorkspaceState extends State<LockedWorkspace> {
  bool _verifying = false;
  Future<void> _unlock() async {
    setState(() => _verifying = true);
    try {
      await widget.app.unlock();
    } finally {
      if (mounted) setState(() => _verifying = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Wordmark()),
    body: SafeArea(
      child: EmptyWorkspace(
        title: 'DERMINAL is locked',
        message: 'Use your screen lock or biometrics to see your sessions.',
        icon: Icons.lock_outline,
        action: FilledButton.icon(
          onPressed: _verifying ? null : _unlock,
          icon: const Icon(Icons.fingerprint),
          label: const Text('Unlock'),
        ),
      ),
    ),
  );
}

class _Scanner extends StatefulWidget {
  const _Scanner();
  @override
  State<_Scanner> createState() => _ScannerState();
}

class _ScannerState extends State<_Scanner> {
  final _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.noDuplicates,
  );
  final _name = TextEditingController();
  bool _scanned = false;

  void _detect(BarcodeCapture capture) {
    if (_scanned || !mounted || !(ModalRoute.of(context)?.isCurrent ?? false)) {
      return;
    }
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null) continue;
      try {
        PairOffer.parse(raw);
      } on FormatException {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Scan the QR code in DERMINAL on your PC.'),
          ),
        );
        continue;
      }
      _scanned = true;
      final name = _name.text.trim();
      Navigator.pop(context, (
        raw: raw,
        name: name.isEmpty ? 'Android phone' : name,
      ));
      return;
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Scan QR code')),
    body: SafeArea(
      top: false,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
            child: TextField(
              controller: _name,
              maxLength: 48,
              decoration: const InputDecoration(
                labelText: 'Device name on your PC',
                hintText: 'Android phone',
                counterText: '',
              ),
            ),
          ),
          Expanded(
            child: MobileScanner(
              controller: _controller,
              onDetect: _detect,
              tapToFocus: true,
              errorBuilder: (context, error) => const EmptyWorkspace(
                title: 'Camera unavailable',
                message: 'Allow camera access for DERMINAL in Android settings. Reopen the scanner.',
                icon: Icons.no_photography_outlined,
              ),
              overlayBuilder: (context, constraints) {
                final extent = (constraints.biggest.shortestSide * .66).clamp(
                  40.0,
                  280.0,
                );
                return IgnorePointer(
                  child: Center(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border.all(
                          color: DerminalTheme.of(context).signal,
                          width: 2,
                        ),
                        borderRadius: BorderRadius.circular(
                          DerminalTheme.of(context).radius,
                        ),
                      ),
                      child: SizedBox.square(dimension: extent),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    ),
  );

  @override
  void dispose() {
    _name.dispose();
    unawaited(_controller.dispose());
    super.dispose();
  }
}
