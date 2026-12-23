import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tray_manager/tray_manager.dart' as tray;
import 'package:window_manager/window_manager.dart' as wm;
import 'package:xterm/xterm.dart' show TerminalView;

import 'app_state.dart';
import 'motion.dart';
import 'panel_slide.dart';
import 'protocol.dart';
import 'session_names.dart';
import 'session_tools.dart';
import 'terminal_pane.dart';
import 'theme.dart';

class DesktopWorkspace extends StatefulWidget {
  const DesktopWorkspace({
    super.key,
    required this.app,
    this.manageWindow = true,
  });
  final AppState app;
  final bool manageWindow;

  @override
  State<DesktopWorkspace> createState() => _DesktopWorkspaceState();
}

class _DesktopWorkspaceState extends State<DesktopWorkspace>
    with TickerProviderStateMixin {
  wm.Window? _window;
  wm.ListenerId? _listener;
  tray.TrayIcon? _trayIcon;
  tray.Menu? _trayMenu;
  tray.MenuItem? _stopItem;
  tray.Image? _trayImage;
  bool _quitting = false;
  bool _confirmingStop = false;
  bool _sidebar = true;
  bool _details = false;
  int _sidebarClicks = 0;
  int _detailsClicks = 0;
  bool _pointerUp = false;

  // Pointer-up dispatch includes tap callbacks. A held typing key must not
  // turn one of those clicks into a shortcut.
  bool get _keyboardAction => Motion.fromKeyboard && !_pointerUp;

  void _toggleSidebar() => setState(() {
    if (!_keyboardAction) _sidebarClicks++;
    _sidebar = !_sidebar;
  });

  void _toggleDetails() => setState(() {
    if (!_keyboardAction) _detailsClicks++;
    _details = !_details;
  });

  bool _full = false;
  bool _maximized = false;
  String? _searchSid;
  bool _instantSearch = false;
  final _filter = TextEditingController();
  final _shellFocus = FocusNode(debugLabel: 'Workspace');
  final _paneKeys = <String, GlobalKey>{};
  final _tabKeys = <String, GlobalKey>{};
  final _rowKeys = <String, GlobalKey>{};
  late final _glide = AnimationController(
    vsync: this,
    duration: Motion.tab,
    value: 1,
    animationBehavior: AnimationBehavior.preserve,
  );
  late final _change = AnimationController(
    vsync: this,
    value: 1,
    animationBehavior: AnimationBehavior.preserve,
  );
  Offset _origin = Offset.zero;
  late bool _reduced;
  late String? _active;
  late List<String> _order;
  String? _entering;
  bool _keyboardCreate = false;
  final _keyboardCloses = <String>{};
  final _shifts = <String, double>{};
  final _strip = ScrollController();
  final _guide = ValueNotifier<double?>(null);
  late final _splitProgress = AnimationController(
    vsync: this,
    value: 1,
    animationBehavior: AnimationBehavior.preserve,
  );
  bool _holdGrid = false;
  String? _restoreSplitFocus;
  (String?, int, bool, bool, double)? _tabTarget;
  bool? _stopEnabled;
  bool _pairing = false;
  late final _pairPulse = AnimationController(
    vsync: this,
    duration: Motion.fade * 2,
    value: 1,
    animationBehavior: AnimationBehavior.preserve,
  );
  AppState get app => widget.app;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_trackPane);
    if (widget.manageWindow) _attachWindow();
    app.addListener(_updateStopItem);
    _active = app.selected;
    _order = app.tabs.toList();
    app.addListener(_tabsChanged);
    _updateStopItem();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = Motion.reduced(context);
    _window?.backgroundColor = DerminalTheme.of(context).ink.toNative();
  }

  @override
  void didUpdateWidget(covariant DesktopWorkspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app != app) {
      oldWidget.app.removeListener(_updateStopItem);
      oldWidget.app.removeListener(_tabsChanged);
      _active = app.selected;
      _order = app.tabs.toList();
      app.addListener(_tabsChanged);
      app.addListener(_updateStopItem);
      _updateStopItem();
    }
    _paneKeys.removeWhere((sid, _) => !app.sessions.containsKey(sid));
    _rowKeys.removeWhere((sid, _) => !app.sessions.containsKey(sid));
    _tabKeys.removeWhere((sid, _) => !app.sessions.containsKey(sid));
    if (_full && app.current == null) {
      _full = false;
      _window?.isFullScreen = false;
    }
  }

  void _attachWindow() {
    try {
      final window = wm.WindowManager.instance.getCurrent();
      _window = window;
      if (window == null) return;
      window.title = 'DERMINAL';
      window.minimumSize = const Size(760, 460).toNative();
      window.titleBarStyle = wm.TitleBarStyle.hidden;
      window.isWindowControlButtonsVisible = false;
      _maximized = window.isMaximized;
      _listener = window.addListener((event) {
        switch (event) {
          case wm.WindowFocusedEvent():
            app.windowFocused = true;
          case wm.WindowBlurredEvent():
            app.windowFocused = false;
          case wm.WindowCloseRequestedEvent():
            if (!_quitting) {
              event.request.cancel();
              _hideOrClose();
            }
          case wm.WindowMaximizedEvent() || wm.WindowRestoredEvent():
            if (mounted) setState(() => _maximized = window.isMaximized);
          case wm.WindowEnteredFullScreenEvent() ||
              wm.WindowExitedFullScreenEvent():
            if (mounted) setState(() => _full = window.isFullScreen);
          default:
            break;
        }
      });
      _attachTray();
    } catch (_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'DERMINAL could not set up the window or tray controls.',
              ),
            ),
          );
        }
      });
    }
  }

  void _attachTray() {
    final icon = tray.TrayIcon.create();
    if (icon == null) return;
    final menu = tray.Menu.create();
    final image = tray.ImageAsset.fromAsset('assets/derminal.ico');
    if (menu == null || image == null) {
      icon.dispose();
      menu?.dispose();
      image?.dispose();
      return;
    }
    _trayMenu = menu;
    _trayImage = image;
    void add(String label, VoidCallback action, {bool stop = false}) {
      final item = tray.MenuItem.createWithLabelAndType(
        label,
        tray.MenuItemType.normal,
      );
      if (item == null) return;
      item.addListener((event) {
        if (event is tray.MenuItemClickedEvent && mounted) action();
      });
      menu.addItem(item);
      if (stop) _stopItem = item;
    }

    add('Show DERMINAL', _show);
    add('Quit app only', _quit);
    menu.addSeparator();
    add('Stop host', () {
      _show();
      unawaited(_stop());
    }, stop: true);
    icon.icon = image;
    icon.setTooltip(
      'The host keeps running when you close the DERMINAL window.',
    );
    icon.setContextMenu(menu);
    icon.setContextMenuTrigger(tray.ContextMenuTrigger.rightClicked);
    icon.addListener((event) {
      if (event is tray.TrayIconClickedEvent ||
          event is tray.TrayIconDoubleClickedEvent) {
        _show();
      }
    });
    icon.setVisible(true);
    _trayIcon = icon;
  }

  void _updateStopItem() {
    if (_pairing != app.pendingPairs.isNotEmpty) {
      _pairing = !_pairing;
      if (_pairing) _pairPulse.forward(from: 0);
    }
    final enabled = app.online && !app.stopping;
    if (enabled == _stopEnabled) return;
    _stopEnabled = enabled;
    _stopItem?.isEnabled = enabled;
  }

  void _show() {
    final window = _window;
    if (window == null) return;
    if (window.isMinimized) window.restore();
    window.show();
    window.focus();
  }

  Future<void> _quit() async {
    if (_quitting) return;
    _quitting = true;
    await app.flushView();
    if (mounted) _window?.close();
  }

  Future<void> _stop() async {
    if (_confirmingStop || !app.online || app.stopping || !mounted) return;
    _confirmingStop = true;
    try {
      if (await confirmAction(
        context,
        'Stop the host?',
        'The host will stop its live terminals. All devices will disconnect. To keep sessions running, quit the app instead.',
        'Stop host',
      )) {
        app.stopHost();
      }
    } finally {
      _confirmingStop = false;
    }
  }

  void _maximize() {
    final window = _window;
    if (window == null) return;
    if (window.isMaximized) {
      window.unmaximize();
    } else {
      window.maximize();
    }
  }

  void _fullscreen() {
    final window = _window;
    final value = !_full;
    if (window != null) window.isFullScreen = value;
    setState(() => _full = value);
  }

  void _hideOrClose() {
    if (_trayIcon == null) {
      _quit();
    } else {
      app.windowFocused = false;
      _window?.hide();
    }
  }

  void _trackPane() {
    final sid = _focusedSession?.sid;
    if (app.focusedPane != sid) setState(() => app.focusedPane = sid);
    if (_nothingFocused) _typeInTerminal(() => _nothingFocused);
  }

  // The workspace holds focus only for its shortcuts. Letters sent there are
  // lost, so the selected terminal takes over.
  bool get _nothingFocused =>
      _shellFocus.hasPrimaryFocus ||
      FocusScope.of(context, createDependency: false).hasPrimaryFocus;

  // Waits a frame because a newly selected terminal is not built yet.
  void _typeInTerminal(bool Function() wanted) {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted && wanted()) _focusTerminal(app.selected);
      })
      ..ensureVisualUpdate();
  }

  Session? get _focusedSession {
    final pane = FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<TerminalPane>();
    return app.sessions[pane?.session.sid] ?? app.current;
  }

  void _search() {
    final sid = _focusedSession?.sid;
    if (sid != null) {
      _setSearch(_searchSid == sid ? null : sid);
    }
  }

  void _setSearch(String? sid) => setState(() {
    _instantSearch = _keyboardAction;
    _searchSid = sid;
  });

  void _cycle(bool previous) {
    if (app.tabs.length <= 1) return;
    final index = app.tabs.indexOf(app.selected ?? '');
    app.select(app.tabs[(index + (previous ? -1 : 1)) % app.tabs.length]);
  }

  void _closeCurrent() {
    if (_focusedSession case final Session session) {
      _closeTab(session);
    }
  }

  void _renameCurrent() {
    if (_focusedSession case final Session session) {
      unawaited(renameSession(context, app, session));
    }
  }

  void _newTab() {
    _keyboardCreate = _keyboardAction;
    unawaited(newSession(context, app));
  }

  void _closeTab(Session session) {
    if (_keyboardAction) {
      _keyboardCloses.add(session.sid);
    } else {
      _keyboardCloses.remove(session.sid);
    }
    unawaited(closeSession(context, app, session));
  }

  // Track actual laid-out items, not estimated widths or scroll offsets. Both
  // signals travel relative to their destination, so scrolling carries them.
  void _tabsChanged() {
    final next = app.selected;
    if (next != _active) {
      double delta(Map<String, GlobalKey> keys, bool horizontal) {
        final from =
            keys[_active]?.currentContext?.findRenderObject() as RenderBox?;
        final to = keys[next]?.currentContext?.findRenderObject() as RenderBox?;
        if (from == null || to == null || !from.hasSize || !to.hasSize) {
          return 0;
        }
        final gap =
            from.localToGlobal(Offset.zero) - to.localToGlobal(Offset.zero);
        final offset =
            gap + _origin * (1 - Motion.inOut.transform(_glide.value));
        return horizontal ? offset.dx : offset.dy;
      }

      _origin = _pointerUp && !_reduced
          ? Offset(delta(_tabKeys, true), delta(_rowKeys, false))
          : Offset.zero;
      if (_origin == Offset.zero) {
        _glide.value = 1;
      } else {
        _glide.forward(from: 0);
      }
      final closed = !app.sessions.containsKey(_active);
      _active = next;
      // Never pull focus out of a dialog, or out of a text field because a
      // session closed. _trackPane covers the dialog once it is dismissed.
      _typeInTerminal(
        () =>
            (ModalRoute.of(context)?.isCurrent ?? true) &&
            !(closed && _inTextField),
      );
    }
    if (_order.length == app.tabs.length) return;
    final adding = _order.length < app.tabs.length;
    _entering = null;
    if (adding) {
      if (!_keyboardCreate && !_keyboardAction) _entering = next;
      _keyboardCreate = false;
      _shifts.clear();
    } else {
      final remaining = 1 - Motion.inOut.transform(_change.value);
      double gap = 0;
      for (final id in _order) {
        if (!app.sessions.containsKey(id)) {
          final width = _tabKeys[id]?.currentContext?.size?.width;
          if (!_keyboardCloses.remove(id) && !_reduced) gap += width ?? 0;
          _shifts.remove(id);
        } else {
          final shift = gap + (_shifts[id] ?? 0) * remaining;
          if (shift > 0) {
            _shifts[id] = shift;
          } else {
            _shifts.remove(id);
          }
        }
      }
    }
    _order = app.tabs.toList();
    if (_entering != null || _shifts.isNotEmpty) {
      _change.duration = adding ? Motion.fade : Motion.tab;
      _change.forward(from: 0);
    } else {
      _change.value = 1;
    }
  }

  KeyEventResult _shortcuts(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final modifiers = HardwareKeyboard.instance;
    if (key == LogicalKeyboardKey.f11 && (_full || app.current != null)) {
      _fullscreen();
      return KeyEventResult.handled;
    }
    if (!modifiers.isControlPressed || modifiers.isAltPressed) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.keyF && modifiers.isShiftPressed) {
      _search();
    } else if (key == LogicalKeyboardKey.tab) {
      _cycle(modifiers.isShiftPressed);
    } else if (key == LogicalKeyboardKey.keyT) {
      _newTab();
    } else if (key == LogicalKeyboardKey.keyW) {
      _closeCurrent();
    } else if (key == LogicalKeyboardKey.keyK) {
      unawaited(_palette());
    } else if (key == LogicalKeyboardKey.equal ||
        key == LogicalKeyboardKey.numpadAdd) {
      app.setFont(app.fontSize + 1);
    } else if (key == LogicalKeyboardKey.minus ||
        key == LogicalKeyboardKey.numpadSubtract) {
      app.setFont(app.fontSize - 1);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  bool get _inTextField =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<EditableText>() !=
      null;

  void _focusTerminal(String? sid) {
    if (sid == null) return;
    final controller = app.terminalFor(sid)?.controller;
    for (final node in FocusScope.of(context).descendants) {
      final view = node.context?.findAncestorWidgetOfExactType<TerminalView>();
      if (view != null && view.controller == controller) {
        view.focusNode?.requestFocus();
        return;
      }
    }
  }

  // Keep both grids live at their original sizes. Only the incoming card and
  // grip move. Reversing before completion cancels the pending layout change.
  void _slideSplit(bool open, {bool entering = false}) {
    if (entering) _holdGrid = true;
    _splitProgress.duration = _reduced ? Motion.fade : Motion.panel;
    final sid = app.split;
    if (open) {
      if (!entering && _restoreSplitFocus == sid) _focusTerminal(sid);
      _restoreSplitFocus = null;
    } else if (_focusedSession?.sid == sid) {
      // Both grids stay attached during the exit, but typing must move now.
      _restoreSplitFocus = sid;
      _focusTerminal(app.selected);
    }
    final motion = open
        ? _splitProgress.forward(from: entering ? 0 : null)
        : _splitProgress.reverse();
    motion.then((_) {
      if (!mounted) return;
      _restoreSplitFocus = null;
      setState(() => _holdGrid = false);
      if (!open && app.split == sid) {
        app.setSplit(null, vertical: app.splitVertical);
      }
      _splitProgress.value = 1;
    });
  }

  void _removeSplit() {
    if (_keyboardAction) {
      _splitProgress.value = 1;
      _holdGrid = false;
      app.setSplit(null, vertical: app.splitVertical);
    } else {
      _slideSplit(_splitProgress.status == AnimationStatus.reverse);
    }
  }

  Future<void> _split(bool vertical) async {
    if (app.current == null) return;
    var instant = _keyboardAction;
    if (app.split != null) {
      if (instant) {
        _splitProgress.value = 1;
        _holdGrid = false;
      } else if (_splitProgress.status == AnimationStatus.reverse) {
        _slideSplit(true);
      }
      app.setSplit(app.split, vertical: vertical);
      return;
    }
    final sid = await appDialog<String>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: const Text('Choose the second terminal'),
        children: [
          for (final session in app.sessions.values)
            if (session.sid != app.selected)
              SimpleDialogOption(
                onPressed: () {
                  instant |= Motion.fromKeyboard;
                  Navigator.pop(dialog, session.sid);
                },
                child: Text(
                  session.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
        ],
      ),
    );
    if (sid != null && mounted && app.sessions.containsKey(sid)) {
      app.setSplit(sid, vertical: vertical);
      if (!instant && app.split == sid) _slideSplit(true, entering: true);
    }
  }

  Future<void> _palette() async {
    final commands = <(String, String?, IconData, VoidCallback)>[
      if (app.canWrite) ('New session', 'Ctrl+T', Icons.add, _newTab),
      if (app.canWrite && app.hostSupports('powershell_claude'))
        (
          'PowerShell + Claude',
          null,
          Icons.terminal,
          app.createPowerShellClaude,
        ),
      if (app.current != null) ...[
        ('Find in terminal', 'Ctrl+Shift+F', Icons.search, _search),
        if (app.canWrite) ...[
          ('Rename session', null, Icons.edit_outlined, _renameCurrent),
          ('Close session', 'Ctrl+W', Icons.close, _closeCurrent),
        ],
      ],
      if (app.sessions.length > 1 && app.current != null) ...[
        (
          'Split into columns',
          null,
          Icons.vertical_split,
          () => unawaited(_split(true)),
        ),
        (
          'Split into rows',
          null,
          Icons.horizontal_split,
          () => unawaited(_split(false)),
        ),
      ],
      (
        'Increase terminal font',
        'Ctrl+=',
        Icons.text_increase,
        () => app.setFont(app.fontSize + 1),
      ),
      (
        'Decrease terminal font',
        'Ctrl+-',
        Icons.text_decrease,
        () => app.setFont(app.fontSize - 1),
      ),
      if (_full || app.current != null)
        (
          _full ? 'Exit full screen' : 'Full-screen terminal',
          'F11',
          Icons.fullscreen,
          _fullscreen,
        ),
      (
        'Discovered sessions',
        null,
        Icons.manage_search,
        () => unawaited(showDiscovery(context, app)),
      ),
      (
        'Pair a device',
        null,
        Icons.qr_code,
        () => unawaited(showPairing(context, app)),
      ),
      (
        'Settings',
        null,
        Icons.settings_outlined,
        () => unawaited(showSettings(context, app)),
      ),
    ];
    final action = await showDialog<VoidCallback>(
      context: context,
      animationStyle: AnimationStyle.noAnimation,
      builder: (_) => _CommandPalette(commands: commands),
    );
    if (mounted && !app.locked) action?.call();
  }

  Widget _titleBar(BuildContext context) {
    final c = DerminalColors.of(context);
    final window = _window;
    Widget tool(
      String label,
      IconData icon,
      VoidCallback action, {
      bool selected = false,
    }) => _TitleFeedback(
      child: ToolButton(label, icon, action, selected: selected, dense: true),
    );
    return Material(
      color: c.deck,
      child: SizedBox(
        height: 39,
        child: Row(
          children: [
            const SizedBox(width: 8),
            tool(
              _sidebar ? 'Hide sessions sidebar' : 'Show sessions sidebar',
              Icons.view_sidebar_outlined,
              _toggleSidebar,
              selected: _sidebar,
            ),
            Expanded(
              child: wm.DragToMoveArea(
                window: window,
                child: GestureDetector(
                  onDoubleTap: window == null ? null : _maximize,
                  behavior: HitTestBehavior.opaque,
                  child: const Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: EdgeInsets.only(left: 5),
                      child: Wordmark(compact: true),
                    ),
                  ),
                ),
              ),
            ),
            if (app.pendingPairs.isNotEmpty)
              _TitleFeedback(
                child: FadeTransition(
                  opacity: _pairPulse.drive(
                    CurveTween(
                      curve: const Interval(0, .5, curve: Curves.ease),
                    ),
                  ),
                  child: ScaleTransition(
                    scale: _reduced
                        ? kAlwaysCompleteAnimation
                        : _pairPulse.drive(
                            TweenSequence<double>([
                              TweenSequenceItem(
                                tween: Tween(
                                  begin: 1.0,
                                  end: 1 / Motion.pressScale,
                                ).chain(CurveTween(curve: Motion.out)),
                                weight: 1,
                              ),
                              TweenSequenceItem(
                                tween: Tween(
                                  begin: 1 / Motion.pressScale,
                                  end: 1.0,
                                ).chain(CurveTween(curve: Motion.out)),
                                weight: 1,
                              ),
                            ]),
                          ),
                    child: TextButton.icon(
                      onPressed: () => showPairing(context, app),
                      icon: Icon(
                        Icons.phone_android,
                        size: 15,
                        color: c.signal,
                      ),
                      label: Text(
                        'Pairing requests (${app.pendingPairs.length})',
                      ),
                    ),
                  ),
                ),
              )
            else
              tool(
                'Pair a device',
                Icons.qr_code,
                () => showPairing(context, app),
              ),
            tool(
              'Command palette (Ctrl+K)',
              Icons.keyboard_command_key,
              _palette,
            ),
            tool(
              'Settings',
              Icons.settings_outlined,
              () => showSettings(context, app),
            ),
            if (window != null) ...[
              const VerticalDivider(indent: 7, endIndent: 7),
              tool('Minimize window', Icons.remove, window.minimize),
              tool(
                _maximized ? 'Restore window' : 'Maximize window',
                _maximized ? Icons.filter_none : Icons.crop_square,
                _maximize,
              ),
              tool(
                _trayIcon != null
                    ? 'Hide the window in the tray. Sessions keep running.'
                    : 'Quit the app. The host keeps running.',
                Icons.close,
                _hideOrClose,
              ),
            ],
            const SizedBox(width: 4),
          ],
        ),
      ),
    );
  }

  Widget _marked(String name, Session session, bool selected, Widget child) {
    final c = DerminalTheme.of(context);
    final row = name == 'row';
    final tab = name == 'tab';
    final line = ColoredBox(
      key: ValueKey('$name-signal'),
      color: app.shownStatus(session) == SessionStatus.approval
          ? c.caution
          : c.signal,
    );
    return Stack(
      key: row ? _rowKeys.putIfAbsent(session.sid, GlobalKey.new) : null,
      clipBehavior: Clip.none,
      children: [
        // Leave the track clear of the neighboring items' Material backgrounds.
        if (row || tab)
          Padding(
            padding: EdgeInsets.only(left: row ? 2 : 0, bottom: tab ? 2 : 0),
            child: child,
          )
        else
          child,
        if (selected)
          Positioned(
            top: name == 'tab' ? null : 0,
            bottom: name == 'pane' ? null : 0,
            left: 0,
            right: name == 'row' ? null : 0,
            height: name == 'row' ? null : 2,
            width: name == 'row' ? 2 : null,
            child: IgnorePointer(
              child: !row && !tab
                  ? line
                  : AnimatedBuilder(
                      animation: _glide,
                      child: line,
                      builder: (_, child) => Transform.translate(
                        offset:
                            (row
                                ? Offset(0, _origin.dy)
                                : Offset(_origin.dx, 0)) *
                            (_reduced
                                ? 0
                                : 1 - Motion.inOut.transform(_glide.value)),
                        child: child,
                      ),
                    ),
            ),
          ),
      ],
    );
  }

  Widget _sidebarPanel(BuildContext context) => ColoredBox(
    color: DerminalColors.of(context).deck,
    child: SizedBox(
      width: 225,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 3, 3),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Sessions',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                ToolButton(
                  'Discovered sessions',
                  Icons.manage_search,
                  () => showDiscovery(context, app),
                  dense: true,
                ),
                ToolButton(
                  'New session (Ctrl+T)',
                  Icons.add,
                  app.canWrite ? _newTab : null,
                  dense: true,
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
            child: TextField(
              controller: _filter,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: 'Filter sessions',
                prefixIcon: Icon(Icons.search, size: 16),
              ),
            ),
          ),
          Expanded(
            child: SessionList(
              app: app,
              filter: _filter.text,
              dense: true,
              wrapRow: (_, session, child) =>
                  _marked('row', session, session.sid == app.selected, child),
            ),
          ),
        ],
      ),
    ),
  );

  // The strip builds variable-width tabs lazily. Seek towards a distant tab
  // until it is laid out, then reveal the actual bounds without animation.
  void _revealTab(Duration _) {
    if (!mounted || !_strip.hasClients || app.selected == null) return;
    final tab = _tabKeys[app.selected]?.currentContext;
    if (tab != null) {
      Scrollable.ensureVisible(tab, alignment: .5);
      return;
    }
    final index = app.tabs.indexOf(app.selected!);
    final first = app.tabs.indexWhere(
      (sid) => _tabKeys[sid]?.currentContext != null,
    );
    if (index < 0 || first < 0) return;
    final position = _strip.position;
    final step = position.viewportDimension * (index < first ? -1 : 1);
    final next = (position.pixels + step).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (next == position.pixels) return;
    _strip.jumpTo(next);
    WidgetsBinding.instance.addPostFrameCallback(_revealTab);
  }

  Widget _tabs(BuildContext context) {
    final target = (
      app.selected,
      app.tabs.indexOf(app.selected ?? ''),
      _sidebar,
      _details,
      MediaQuery.sizeOf(context).width,
    );
    if (_tabTarget != target) {
      _tabTarget = target;
      WidgetsBinding.instance.addPostFrameCallback(_revealTab);
    }
    final c = DerminalColors.of(context);
    final style = c.layout.headerStyle;
    final pills = style == HeaderStyle.pills;
    return Material(
      color: c.deck,
      child: SizedBox(
        height: 38 + c.layout.spacing,
        child: Row(
          children: [
            Expanded(
              child: ReorderableListView.builder(
                scrollController: _strip,
                scrollDirection: Axis.horizontal,
                buildDefaultDragHandles: false,
                itemCount: app.tabs.length,
                onReorderItem: (from, to) {
                  app.reorder(from, to);
                  _order = app.tabs.toList();
                },
                itemBuilder: (context, index) {
                  final sid = app.tabs[index];
                  final session = app.sessions[sid];
                  if (session == null) {
                    return SizedBox.shrink(key: ValueKey(sid));
                  }
                  final active = app.selected == sid;
                  final tab = Padding(
                    padding: pills ? const EdgeInsets.all(3) : EdgeInsets.zero,
                    child: _marked(
                      'tab',
                      session,
                      active,
                      Material(
                        color: !active || style == HeaderStyle.underline
                            ? c.deck
                            : pills
                            ? c.signal.withValues(alpha: .12)
                            : c.ink,
                        shape: pills
                            ? RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(c.radius),
                                side: active
                                    ? BorderSide(color: c.signal)
                                    : BorderSide.none,
                              )
                            : Border(
                                right: style == HeaderStyle.tabs
                                    ? BorderSide(color: c.rule)
                                    : BorderSide.none,
                                bottom: BorderSide(color: c.rule),
                              ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ReorderableDragStartListener(
                              index: index,
                              child: MouseRegion(
                                cursor: SystemMouseCursors.grab,
                                child: Padding(
                                  padding: const EdgeInsets.all(6),
                                  child: Icon(
                                    Icons.drag_indicator,
                                    size: 14,
                                    color: c.muted,
                                  ),
                                ),
                              ),
                            ),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 135),
                              child: InkWell(
                                onTap: () => app.select(sid),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      session.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13,
                                        height: 1.25,
                                        fontWeight: active
                                            ? FontWeight.w700
                                            : FontWeight.w400,
                                      ),
                                    ),
                                    SessionBadge(app: app, session: session),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 3),
                            ToolButton(
                              'Close ${session.title}',
                              Icons.close,
                              app.canWrite ? () => _closeTab(session) : null,
                              dense: true,
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                  final entering = sid == _entering;
                  final shift = _shifts[sid] ?? 0;
                  return KeyedSubtree(
                    key: _tabKeys.putIfAbsent(sid, GlobalKey.new),
                    child: !entering && shift == 0
                        ? tab
                        : AnimatedBuilder(
                            animation: _change,
                            child: entering
                                ? FadeTransition(
                                    opacity: _change.drive(
                                      CurveTween(curve: Curves.ease),
                                    ),
                                    child: tab,
                                  )
                                : tab,
                            builder: (_, child) => Transform.translate(
                              offset: Offset(
                                _reduced
                                    ? 0
                                    : entering
                                    ? Motion.offset *
                                          (1 -
                                              Motion.out.transform(
                                                _change.value,
                                              ))
                                    : shift *
                                          (1 -
                                              Motion.inOut.transform(
                                                _change.value,
                                              )),
                                0,
                              ),
                              child: child,
                            ),
                          ),
                  );
                },
              ),
            ),
            if (app.current case final Session session) ...[
              ToolButton(
                'Find in terminal (Ctrl+Shift+F)',
                Icons.search,
                _search,
                selected: _searchSid == session.sid,
                dense: true,
              ),
              ToolButton(
                'Split into columns',
                Icons.vertical_split,
                app.sessions.length > 1 ? () => _split(true) : null,
                dense: true,
              ),
              ToolButton(
                'Split into rows',
                Icons.horizontal_split,
                app.sessions.length > 1 ? () => _split(false) : null,
                dense: true,
              ),
              ToolButton(
                'Session details',
                Icons.info_outline,
                () {
                  if (MediaQuery.sizeOf(context).width < 1040) {
                    unawaited(showDetails(context, app, session));
                  } else {
                    _toggleDetails();
                  }
                },
                selected: _details && MediaQuery.sizeOf(context).width >= 1040,
                dense: true,
              ),
              ToolButton(
                'Full screen (F11)',
                Icons.fullscreen,
                _fullscreen,
                dense: true,
              ),
            ],
            ToolButton(
              'New session',
              Icons.add,
              app.canWrite ? _newTab : null,
              dense: true,
            ),
            const SizedBox(width: 4),
          ],
        ),
      ),
    );
  }

  Widget _pane(Session session, {bool secondary = false}) {
    final handle = app.terminalFor(session.sid);
    if (handle == null) return const SizedBox.shrink();
    final key = _paneKeys.putIfAbsent(session.sid, GlobalKey.new);
    if (key.currentState == null) app.restoreScroll(session.sid);
    final pane = TerminalPane(
      key: key,
      app: app,
      session: session,
      handle: handle,
      deferResize: secondary && _holdGrid,
      search: _searchSid == session.sid,
      instantSearch: _instantSearch,
      closeSearch: () => _setSearch(null),
      onKeyEvent: _shortcuts,
      actions: [
        if (!_full) SessionActions(app: app, session: session),
        if (_full)
          ToolButton(
            'Exit full screen (F11)',
            Icons.fullscreen_exit,
            _fullscreen,
            dense: true,
          ),
        if (secondary)
          ToolButton(
            'Remove split pane',
            Icons.close_fullscreen,
            _removeSplit,
            dense: true,
          ),
      ],
    );
    final c = DerminalTheme.of(context);
    final focused = !_full && app.split != null && app.focusedPane == app.split;
    return ClipRRect(
      borderRadius: BorderRadius.circular(c.radius),
      child: _marked(
        'pane',
        session,
        secondary == focused,
        DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(c.radius),
            border: Border.all(color: c.rule),
          ),
          child: ColoredBox(color: c.ink, child: pane),
        ),
      ),
    );
  }

  Widget _fade(Object id, Widget child, {Duration duration = Motion.fade}) =>
      AnimatedSwitcher(
        duration: duration,
        switchInCurve: Curves.ease,
        switchOutCurve: Curves.ease,
        layoutBuilder: (current, outgoing) => Stack(
          alignment: Alignment.centerLeft,
          children: [
            for (final page in [...outgoing, ?current])
              ExcludeFocus(
                key: page.key,
                excluding: page != current,
                child: IgnorePointer(ignoring: page != current, child: page),
              ),
          ],
        ),
        child: KeyedSubtree(key: ValueKey(id), child: child),
      );

  Widget _stage(BuildContext context) {
    final primary = app.current;
    if (primary == null) {
      final title = app.online
          ? 'No terminal open'
          : app.status == LinkStatus.stopped
          ? 'Host stopped'
          : 'Connecting to the host';
      return _fade(
        title,
        EmptyWorkspace(
          title: title,
          message: app.online
              ? 'Start a session or open one from the sidebar.'
              : app.statusDetail ?? 'The host runs your sessions on this PC.',
          action: app.online
              ? FilledButton.icon(
                  onPressed: _newTab,
                  icon: const Icon(Icons.add),
                  label: const Text('New session'),
                )
              : app.status == LinkStatus.retrying ||
                    app.status == LinkStatus.stopped ||
                    app.status == LinkStatus.blocked
              ? OutlinedButton(
                  onPressed: app.retryNow,
                  child: Text(
                    app.status == LinkStatus.stopped
                        ? 'Start host'
                        : 'Reconnect',
                  ),
                )
              : null,
        ),
        duration: Motion.viewFade,
      );
    }
    final second = _full ? null : app.sessions[app.split];
    if (second == null) return _pane(primary);
    final vertical = app.splitVertical;
    final c = DerminalColors.of(context);
    return LayoutBuilder(
      builder: (_, limits) {
        final extent = (vertical ? limits.maxWidth : limits.maxHeight) - 6;
        final grip = Semantics(
          label: 'Resize terminal split',
          onIncrease: () => app.resizeSplit(app.splitFraction + .05),
          onDecrease: () => app.resizeSplit(app.splitFraction - .05),
          child: Focus(
            onKeyEvent: (_, event) {
              if (event is KeyUpEvent) return KeyEventResult.ignored;
              final key = event.logicalKey;
              if (key ==
                  (vertical
                      ? LogicalKeyboardKey.arrowLeft
                      : LogicalKeyboardKey.arrowUp)) {
                app.resizeSplit(app.splitFraction - .05);
              } else if (key ==
                  (vertical
                      ? LogicalKeyboardKey.arrowRight
                      : LogicalKeyboardKey.arrowDown)) {
                app.resizeSplit(app.splitFraction + .05);
              } else {
                return KeyEventResult.ignored;
              }
              return KeyEventResult.handled;
            },
            child: MouseRegion(
              cursor: vertical
                  ? SystemMouseCursors.resizeLeftRight
                  : SystemMouseCursors.resizeUpDown,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onDoubleTap: () => app.resizeSplit(.5),
                onPanStart: (_) => _guide.value = app.splitFraction,
                onPanUpdate: (event) {
                  final delta = vertical ? event.delta.dx : event.delta.dy;
                  _guide.value =
                      ((_guide.value ?? app.splitFraction) + delta / extent)
                          .clamp(.22, .78);
                },
                onPanCancel: () => _guide.value = null,
                onPanEnd: (_) {
                  if (_guide.value case final value?) app.resizeSplit(value);
                  _guide.value = null;
                },
                child: Builder(
                  builder: (context) => ColoredBox(
                    key: const ValueKey('split-grip'),
                    color: Focus.of(context).hasFocus ? c.signal : c.deck,
                    child: Center(
                      child: ColoredBox(
                        color: c.rule,
                        child: SizedBox(
                          width: vertical ? 1 : 21,
                          height: vertical ? 21 : 1,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final boundary = extent * app.splitFraction;
        final incoming = Flex(
          direction: vertical ? Axis.horizontal : Axis.vertical,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: vertical ? 6 : null,
              height: vertical ? null : 6,
              child: grip,
            ),
            Expanded(child: _pane(second, secondary: true)),
          ],
        );
        return ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              Positioned(
                left: 0,
                top: 0,
                width: !_holdGrid && vertical ? boundary : limits.maxWidth,
                height: !_holdGrid && !vertical ? boundary : limits.maxHeight,
                child: _pane(primary),
              ),
              Positioned(
                left: vertical ? boundary : 0,
                top: vertical ? 0 : boundary,
                right: 0,
                bottom: 0,
                child: RepaintBoundary(
                  child: _reduced
                      ? FadeTransition(
                          opacity: _splitProgress.drive(
                            CurveTween(curve: Curves.ease),
                          ),
                          child: incoming,
                        )
                      : SlideTransition(
                          position: _splitProgress.drive(
                            Tween<Offset>(
                              begin: vertical
                                  ? const Offset(1, 0)
                                  : const Offset(0, 1),
                              end: Offset.zero,
                            ).chain(CurveTween(curve: Motion.drawer)),
                          ),
                          child: incoming,
                        ),
                ),
              ),
              ValueListenableBuilder<double?>(
                valueListenable: _guide,
                builder: (_, fraction, _) {
                  if (fraction == null) return const SizedBox.shrink();
                  final offset = extent * fraction + 2;
                  return Positioned(
                    left: vertical ? offset : 0,
                    top: vertical ? 0 : offset,
                    width: vertical ? 2 : limits.maxWidth,
                    height: vertical ? limits.maxHeight : 2,
                    child: IgnorePointer(
                      child: ColoredBox(
                        key: const ValueKey('split-guide'),
                        color: c.signal,
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _status(BuildContext context) {
    final c = DerminalColors.of(context);
    final remote = switch (app.remoteListening) {
      true =>
        app.remoteAddress == null
            ? 'Listening on Tailscale'
            : 'Tailscale ${app.remoteAddress}',
      false => 'Not listening on Tailscale',
      null => 'Tailscale status unavailable',
    };
    final message = !app.online && app.statusDetail != null
        ? app.statusDetail!
        : remote;
    final retry =
        app.status == LinkStatus.retrying ||
        app.status == LinkStatus.stopped ||
        app.status == LinkStatus.blocked;
    final account = app.hostSupports('claude_account');
    final action = app.status == LinkStatus.stopped
        ? 'Start host'
        : 'Reconnect';
    return Material(
      color: c.deck,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: SizedBox(
          height: 31,
          child: Row(
            children: [
              _fade(app.status, LinkReadout(app)),
              const SizedBox(width: 11),
              Expanded(
                child: _fade(
                  message,
                  Text(
                    message,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: c.muted, fontSize: 12),
                  ),
                ),
              ),
              Flexible(
                flex: 2,
                child: _fade(
                  retry
                      ? action
                      : account
                      ? (app.claudeAccount.state, app.claudeAccount.method)
                      : 'hint',
                  retry
                      ? TextButton(onPressed: app.retryNow, child: Text(action))
                      : account
                      ? ClaudeAccountReadout(app, compact: true)
                      : Text(
                          'Sessions keep running when you close the window.',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: c.muted, fontSize: 11),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_full) _tabTarget = null;
    final c = DerminalTheme.of(context);
    final pane = ColoredBox(
      color: c.deck,
      child: Padding(
        padding: EdgeInsets.all(_full ? 0 : c.paneGutter),
        child: _stage(context),
      ),
    );
    final sidebarRight = c.layout.sidebarSide == SidebarSide.right;
    final details = MediaQuery.sizeOf(context).width >= 1040
        ? app.current
        : null;
    return Scaffold(
      body: Listener(
        onPointerUp: (_) {
          _pointerUp = true;
          scheduleMicrotask(() => _pointerUp = false);
        },
        child: Focus(
          focusNode: _shellFocus,
          autofocus: true,
          onKeyEvent: _shortcuts,
          child: _full
              ? pane
              : Column(
                  children: [
                    _titleBar(context),
                    const Divider(),
                    Expanded(
                      child: PanelSlide(
                        open: _details && details != null,
                        extent: 251,
                        clicks: _detailsClicks,
                        onSettled: _revealTab,
                        panel: Material(
                          color: c.deck,
                          child: Row(
                            children: [
                              const VerticalDivider(width: 1),
                              if (details != null)
                                SizedBox(
                                  width: 250,
                                  child: Column(
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          12,
                                          3,
                                          3,
                                          3,
                                        ),
                                        child: Row(
                                          children: [
                                            const Expanded(
                                              child: Text(
                                                'Session details',
                                                style: TextStyle(
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ),
                                            ToolButton(
                                              'Hide session details',
                                              Icons.close,
                                              _toggleDetails,
                                              dense: true,
                                            ),
                                          ],
                                        ),
                                      ),
                                      const Divider(),
                                      Expanded(
                                        child: SessionDetails(
                                          app: app,
                                          session: details,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ),
                        child: PanelSlide(
                          open: _sidebar,
                          left: !sidebarRight,
                          extent: 226,
                          clicks: _sidebarClicks,
                          onSettled: _revealTab,
                          panel: Row(
                            children: [
                              if (sidebarRight) const VerticalDivider(width: 1),
                              _sidebarPanel(context),
                              if (!sidebarRight)
                                const VerticalDivider(width: 1),
                            ],
                          ),
                          child: Column(
                            children: [
                              _tabs(context),
                              const Divider(),
                              Expanded(child: pane),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const Divider(),
                    _status(context),
                  ],
                ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    if (_listener case final wm.ListenerId id) _window?.removeListener(id);
    app.removeListener(_updateStopItem);
    app.removeListener(_tabsChanged);
    _glide.dispose();
    _change.dispose();
    _trayIcon?.dispose();
    _trayMenu?.dispose();
    _trayImage?.dispose();
    FocusManager.instance.removeListener(_trackPane);
    _strip.dispose();
    _guide.dispose();
    _splitProgress.dispose();
    _pairPulse.dispose();
    _paneKeys.clear();
    _tabKeys.clear();
    _filter.dispose();
    _shellFocus.dispose();
    super.dispose();
  }
}

class _TitleFeedback extends StatefulWidget {
  const _TitleFeedback({required this.child});
  final Widget child;

  @override
  State<_TitleFeedback> createState() => _TitleFeedbackState();
}

class _TitleFeedbackState extends State<_TitleFeedback>
    with TickerProviderStateMixin {
  late final _hover = AnimationController(
    vsync: this,
    duration: Motion.hover,
    animationBehavior: AnimationBehavior.preserve,
  );
  late final _press = AnimationController(
    vsync: this,
    duration: Motion.press,
    animationBehavior: AnimationBehavior.preserve,
  );

  @override
  Widget build(BuildContext context) {
    final c = DerminalTheme.of(context);
    // A themed button may already scale its foreground on pointer press.
    final theme = Theme.of(context);
    final style = widget.child is ToolButton
        ? theme.iconButtonTheme.style
        : theme.textButtonTheme.style;
    final scale = !Motion.reduced(context) && style?.backgroundBuilder == null;
    return MouseRegion(
      onEnter: (_) => _hover.forward(),
      onExit: (_) => _hover.reverse(),
      child: Listener(
        onPointerDown: (_) {
          if (scale) _press.forward();
        },
        onPointerUp: (_) => _press.reverse(),
        onPointerCancel: (_) => _press.reverse(),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: FadeTransition(
                  key: const ValueKey('title-hover'),
                  opacity: _hover.drive(CurveTween(curve: Curves.ease)),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(c.radius),
                      color: c.signal.withValues(alpha: .1),
                    ),
                  ),
                ),
              ),
            ),
            ScaleTransition(
              scale: !scale
                  ? kAlwaysCompleteAnimation
                  : _press.drive(
                      Tween(
                        begin: 1.0,
                        end: Motion.pressScale,
                      ).chain(CurveTween(curve: Motion.out)),
                    ),
              child: widget.child,
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _hover.dispose();
    _press.dispose();
    super.dispose();
  }
}

class _CommandPalette extends StatefulWidget {
  const _CommandPalette({required this.commands});
  final List<(String, String?, IconData, VoidCallback)> commands;
  @override
  State<_CommandPalette> createState() => _CommandPaletteState();
}

class _CommandPaletteState extends State<_CommandPalette> {
  String query = '';
  int _selected = 0;
  final _active = GlobalKey();
  @override
  Widget build(BuildContext context) {
    final commands = widget.commands
        .where(
          (command) =>
              command.$1.toLowerCase().contains(query.trim().toLowerCase()),
        )
        .toList();
    void revealSelected(Duration _) {
      final row = _active.currentContext;
      if (row != null) Scrollable.ensureVisible(row, alignment: .5);
    }

    void move(int delta) {
      if (commands.isEmpty) return;
      setState(() => _selected = (_selected + delta) % commands.length);
      WidgetsBinding.instance.addPostFrameCallback(revealSelected);
    }

    void submit() {
      if (commands.isNotEmpty) Navigator.pop(context, commands[_selected].$4);
    }

    return Dialog(
      alignment: const Alignment(0, -.66),
      child: SizedBox(
        width: 510,
        height: 390,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(10),
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                      move(-1),
                  const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                      move(1),
                  const SingleActivator(LogicalKeyboardKey.enter): submit,
                  const SingleActivator(LogicalKeyboardKey.escape): () =>
                      Navigator.pop(context),
                },
                child: TextField(
                  autofocus: true,
                  onChanged: (value) => setState(() {
                    query = value;
                    _selected = 0;
                    WidgetsBinding.instance.addPostFrameCallback(
                      revealSelected,
                    );
                  }),
                  onSubmitted: (_) => submit(),
                  decoration: const InputDecoration(
                    hintText: 'Type a command',
                    prefixIcon: Icon(Icons.search),
                  ),
                ),
              ),
            ),
            const Divider(),
            Expanded(
              child: commands.isEmpty
                  ? const Center(child: Text('No matching commands'))
                  : SingleChildScrollView(
                      child: Column(
                        children: [
                          for (final (index, (label, shortcut, icon, action))
                              in commands.indexed)
                            ListTile(
                              key: index == _selected ? _active : null,
                              selected: index == _selected,
                              dense: true,
                              leading: Icon(icon, size: 17),
                              title: Text(label),
                              trailing: shortcut == null
                                  ? null
                                  : Text(shortcut),
                              onTap: () => Navigator.pop(context, action),
                            ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
