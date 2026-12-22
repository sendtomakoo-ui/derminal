import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'app_state.dart';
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

class _MobileWorkspaceState extends State<MobileWorkspace> {
  String? _searchSid;
  final _filter = TextEditingController();
  SessionFilter? _lifecycle;
  SessionActivity? _activity;
  AppState get app => widget.app;

  Future<void> _scan() async {
    final code = await Navigator.of(context).push<({String raw, String name})>(
      MaterialPageRoute(builder: (_) => const _Scanner()),
    );
    if (code != null && mounted && !app.locked) {
      await app.pair(code.raw, code.name);
    }
  }

  void _list() {
    if (_searchSid != null) setState(() => _searchSid = null);
    app.goToSessions();
  }

  AppBar _top({
    required Widget title,
    Widget? leading,
    List<Widget> actions = const [],
  }) => AppBar(leading: leading, title: title, actions: actions);

  @override
  Widget build(BuildContext context) {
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
                      app.pairProgress ?? 'DERMINAL is waiting for the host.',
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
      );
    }
    final session = app.current;
    final handle = app.currentTerminal;
    if (app.mobileTerminal && session != null && handle != null) {
      final search = _searchSid == session.sid;
      final editingLandscape =
          MediaQuery.orientationOf(context) == Orientation.landscape &&
          MediaQuery.viewInsetsOf(context).bottom > 0;
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _list();
        },
        child: Scaffold(
          appBar: editingLandscape
              ? null
              : _top(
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
                  leading: BackButton(onPressed: _list),
                  actions: [
                    ToolButton(
                      'Find in terminal',
                      Icons.search,
                      () => setState(
                        () => _searchSid = search ? null : session.sid,
                      ),
                      selected: search,
                    ),
                    ToolButton(
                      'Session details',
                      Icons.info_outline,
                      () => showDetails(context, app, session),
                    ),
                  ],
                ),
          body: SafeArea(
            top: editingLandscape,
            child: Column(
              children: [
                if (!app.online && !editingLandscape) _connection(context),
                if (app.online && app.readOnly && !editingLandscape)
                  Material(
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
                  ),
                if (!session.status.hasExitResult &&
                    canResumeSession(app, session) &&
                    !editingLandscape)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () => resumeSession(app, session),
                      icon: const Icon(Icons.restart_alt),
                      label: const Text('Resume conversation'),
                    ),
                  ),
                Expanded(
                  child: TerminalPane(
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
              ],
            ),
          ),
        ),
      );
    }
    return Scaffold(
      appBar: _top(
        title: const Wordmark(),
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
            if (app.readOnly && app.online)
              Material(
                color: c.deck,
                child: const ListTile(
                  dense: true,
                  leading: Icon(Icons.visibility_outlined),
                  title: Text('Read-only device'),
                ),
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
                  : SessionList(
                      app: app,
                      filter: _filter.text,
                      lifecycle: _lifecycle,
                      activity: app.hostSupports('session_activity')
                          ? _activity
                          : null,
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
            onSelected: (value) => setState(() => change(value)),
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
