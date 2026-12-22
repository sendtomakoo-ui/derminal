import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
// xterm 4.0.0 does not expose its IME action handler or logical key map.
// ignore: implementation_imports
import 'package:xterm/src/ui/custom_text_edit.dart';
// ignore: implementation_imports
import 'package:xterm/src/ui/input_map.dart';
import 'package:xterm/xterm.dart';

import 'app_state.dart';
import 'motion.dart';
import 'protocol.dart';
import 'session_tools.dart';
import 'terminal_keyboard.dart';
import 'terminal_keys.dart';
import 'theme.dart';

class TerminalPane extends StatefulWidget {
  const TerminalPane({
    super.key,
    required this.app,
    required this.session,
    required this.handle,
    required this.search,
    required this.closeSearch,
    this.openSearch,
    this.instantSearch = false,
    this.deferResize = false,
    this.mobile = false,
    this.onKeyEvent,
    this.actions = const [],
  });
  final AppState app;
  final Session session;
  final TerminalSession handle;
  final bool search;
  final bool instantSearch;
  final bool deferResize;
  final VoidCallback closeSearch;
  final VoidCallback? openSearch;
  final bool mobile;
  final FocusOnKeyEventCallback? onKeyEvent;
  final List<Widget> actions;

  @override
  State<TerminalPane> createState() => _TerminalPaneState();
}

enum _ClipboardAction { copy, paste, selectAll, clear }

// The line moves with scrollback. Its text index is in UTF-16 code units.
typedef _SearchPoint = ({BufferLine line, int x});
typedef _SearchHit = ({_SearchPoint start, _SearchPoint end});

class _TerminalPaneState extends State<TerminalPane> {
  final _scroll = ScrollController();
  final _focus = FocusNode(debugLabel: 'Terminal');
  final _sessionFocus = FocusNode(
    debugLabel: 'Terminal and in-app keyboard',
    canRequestFocus: false,
    skipTraversal: true,
  );
  final _query = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'Terminal search');
  final _view = GlobalKey<TerminalViewState>();
  final _ime = GlobalKey<CustomTextEditState>();
  final _pointers = <int, Offset>{};
  final _hits = <_SearchHit>[];
  int _searchEpoch = 0;
  bool _scanning = false;
  bool _refreshPending = false;
  late Terminal _bound;
  TerminalHighlight? _highlight;
  Timer? _searchDebounce;
  Timer? _resizeDebounce;
  (int, int)? _mobileGrid;
  String? _typingRequest;
  Timer? _legacyTimeout;
  final _pendingKeys = StringBuffer();
  int _pendingBytes = 0;
  bool _openImeOnControl = false;
  bool _imeEnabled = false;
  String? _composing;
  String? _failedDraft;
  ({int pointer, Offset position, Duration time})? _tap;
  int _hit = -1;
  double? _pinchStart;
  double _pinchFont = 14;
  final _pinchPreview = ValueNotifier<double?>(null);
  final _cursorLow = ValueNotifier(false);
  bool _restoring = false;
  int _inputEpoch = 0;
  int _lockEpoch = 0;
  String? _selected;
  String? _connection;
  int? _localPointer;

  AppState get app => widget.app;
  TerminalSession get handle => widget.handle;
  Session get session => widget.session;
  bool get _editable => app.controls(session) && !app.locked;
  bool get _canTakeControl =>
      !_editable && app.canWrite && !app.locked && session.status.isLive;

  bool get _sameTerminal =>
      app.terminalFor(session.sid)?.terminal == _bound &&
      (widget.mobile
          ? app.mobileTerminal && app.selected == session.sid
          : app.selected == session.sid || app.split == session.sid);

  bool get _validTarget {
    final current = app.sessions[session.sid];
    return _editable &&
        _sameTerminal &&
        current != null &&
        app.controls(current);
  }

  // Keep drafts across a lock, but invalidate outstanding clipboard reads.
  // Observe every notification: a lease can change twice between builds.
  void _checkTarget() {
    final current = app.sessions[session.sid];
    final changed =
        _selected != app.selected ||
        _connection != app.connectionId ||
        !_sameTerminal;
    if (changed || current == null || !app.controls(current)) _inputEpoch++;
    if (app.locked) _lockEpoch++;
    if (_typingRequest != null &&
        (changed ||
            app.locked ||
            !app.canWrite ||
            current == null ||
            !current.status.isLive ||
            app.controlDenial == (sid: session.sid, id: _typingRequest))) {
      _clearTypingRequest();
    }
    _selected = app.selected;
    _connection = app.connectionId;
  }

  @override
  void initState() {
    super.initState();
    _bound = handle.terminal..addListener(_terminalChanged);
    _cursorLow.value = _cursorInLowerHalf;
    _selected = app.selected;
    _connection = app.connectionId;
    app.addListener(_checkTarget);
    _scroll.addListener(_saveScroll);
    if (widget.mobile) _focus.addListener(_clearCompositionOnBlur);
    if (widget.search) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _focusSearch());
    }
    _restore();
  }

  @override
  void didUpdateWidget(covariant TerminalPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    final terminalChanged = _bound != handle.terminal;
    final sessionChanged = oldWidget.session.sid != session.sid;
    if (sessionChanged || oldWidget.app != app) _failedDraft = null;
    if (oldWidget.app != app) {
      oldWidget.app.removeListener(_checkTarget);
      app.addListener(_checkTarget);
      _selected = app.selected;
      _connection = app.connectionId;
      _clearTypingRequest();
    }
    if (terminalChanged ||
        sessionChanged ||
        oldWidget.app != app ||
        !app.controls(session)) {
      _inputEpoch++;
    }
    if (oldWidget.handle != handle && _localPointer != null) {
      oldWidget.handle.controller.setSuspendPointerInput(false);
      _localPointer = null;
    }
    if (terminalChanged) {
      _bound.removeListener(_terminalChanged);
      _bound = handle.terminal..addListener(_terminalChanged);
      _cursorLow.value = _cursorInLowerHalf;
      _restore();
      if (widget.search) _queueSearch();
    }
    if (widget.search && !oldWidget.search) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _focusSearch());
    } else if (!widget.search && oldWidget.search) {
      _cancelSearch();
      _focus.requestFocus();
    }
    if (widget.mobile) {
      if (terminalChanged || sessionChanged || !_editable) {
        _resizeDebounce?.cancel();
        _mobileGrid = null;
      }
      if (terminalChanged || sessionChanged || !_editable) {
        _imeEnabled = false;
        _composing = null;
      }
      if (terminalChanged ||
          sessionChanged ||
          widget.search ||
          (!_editable && !_canTakeControl)) {
        _clearTypingRequest();
      }
      if (_editable && _typingRequest != null) _finishTypingRequest();
    } else if (_editable && !widget.deferResize) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_editable || widget.deferResize) return;
        final view = _view.currentState;
        if (view == null) return;
        final render = view.renderTerminal;
        if (!render.hasSize) return;
        final cell = render.cellSize;
        final cols = render.size.width ~/ cell.width;
        final rows =
            (render.size.height -
                MediaQuery.paddingOf(view.context).vertical) ~/
            cell.height;
        if (cols < 2 || rows < 2) return;
        // xterm caches the viewport even while auto-resize is disabled.
        if (_bound.viewWidth != cols || _bound.viewHeight != rows) {
          _bound.resize(cols, rows);
          render.markNeedsLayout();
        } else {
          app.resize(session.sid, cols, rows);
        }
      });
    }
  }

  // Only the most recent read-only measurements are needed for a pane.
  (double, int, TextStyle)? _fitKey;
  late double _fitSize;
  TextStyle? _cellStyle;
  late double _cellWidth;

  double _fitMobileFont(double available, TerminalStyle style) {
    final key = (available, _bound.viewWidth, style.toTextStyle());
    if (_fitKey != key) {
      _fitSize = _measureMobileFont(available, style);
      _fitKey = key;
    }
    return _fitSize;
  }

  double _measureMobileFont(double available, TerminalStyle style) {
    if (available <= 0) return style.fontSize;

    bool fits(double fontSize) {
      // Match the cell width measured by xterm's painter.
      final text = style.copyWith(fontSize: fontSize).toTextStyle();
      final paragraph =
          (ui.ParagraphBuilder(text.getParagraphStyle())
                ..pushStyle(text.getTextStyle(textScaler: TextScaler.noScaling))
                ..addText('mmmmmmmmmm'))
              .build()
            ..layout(const ui.ParagraphConstraints(width: double.infinity));
      final rowWidth = paragraph.maxIntrinsicWidth / 10 * _bound.viewWidth;
      paragraph.dispose();
      return rowWidth <= available;
    }

    if (fits(style.fontSize)) return style.fontSize;
    var low = 0.0;
    var high = style.fontSize;
    while (high - low > .01) {
      final middle = (low + high) / 2;
      if (fits(middle)) {
        low = middle;
      } else {
        high = middle;
      }
    }
    return math.max(.01, low);
  }

  void _measureMobileViewport() {
    if (!mounted || !_editable) return;
    final view = _view.currentState;
    if (view == null) return;
    final render = view.renderTerminal;
    if (!render.attached || !render.hasSize) return;
    if (_imeEnabled) {
      final ime = _ime.currentState;
      render.composingText = _composing;
      render.onEditableRect = ime?.setEditableRect;
      ime?.setEditableRect(Offset.zero & render.size, view.globalCursorRect);
    }
    if (!app.gotSessions) return;

    final cell = render.cellSize;
    final padding = MediaQuery.paddingOf(view.context);
    final cols = (render.size.width - padding.horizontal) ~/ cell.width;
    final rows = (render.size.height - padding.vertical) ~/ cell.height;
    final grid = cols >= 2 && rows >= 2 ? (cols, rows) : null;
    if (_mobileGrid == grid) return;
    _mobileGrid = grid;
    _resizeDebounce?.cancel();
    if (grid == null) return;
    _resizeDebounce = Timer(const Duration(milliseconds: 140), () {
      if (!mounted || !_editable || _mobileGrid != grid || !render.attached) {
        return;
      }
      if (_bound.viewWidth != cols || _bound.viewHeight != rows) {
        _bound.resize(cols, rows);
        render.markNeedsLayout();
      } else {
        app.resize(session.sid, cols, rows);
      }
    });
  }

  void _focusSearch() {
    if (!mounted || !widget.search) return;
    _searchFocus.requestFocus();
    if (_query.text.isNotEmpty) _search();
  }

  void _restore() {
    if (handle.restoreGap == null ||
        _restoring ||
        (handle.restoreOffset ?? 0) > handle.offset.next) {
      return;
    }
    _restoring = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _restoring = false;
      if (!mounted ||
          !_scroll.hasClients ||
          !_scroll.position.hasContentDimensions) {
        return;
      }
      final position = _scroll.position;
      final gap = handle.restoreGap ?? 0;
      _scroll.jumpTo(
        (position.maxScrollExtent - gap).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
      handle.restoreGap = null;
      handle.restoreOffset = null;
    });
  }

  void _saveScroll() {
    if (handle.restoreGap != null ||
        !_scroll.hasClients ||
        !_scroll.position.hasContentDimensions) {
      return;
    }
    final position = _scroll.position;
    app.saveScroll(
      session.sid,
      math.max(0, position.maxScrollExtent - position.pixels),
    );
  }

  bool get _cursorInLowerHalf => _bound.buffer.cursorY * 2 >= _bound.viewHeight;

  void _terminalChanged() {
    // xterm may notify during layout. Move just the overlay, never the grid.
    if (_cursorLow.value != _cursorInLowerHalf) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _cursorLow.value = _cursorInLowerHalf;
      });
    }
    _restore();
    if (widget.search && _query.text.isNotEmpty) _refreshSearch();
  }

  void _refreshSearch() {
    // Output must not postpone a pending query or interrupt a running scan.
    if (_scanning) {
      _refreshPending = true;
    } else if (_searchDebounce?.isActive != true) {
      _searchDebounce = Timer(
        const Duration(milliseconds: 500),
        () => _search(refresh: true),
      );
    }
  }

  void _cancelSearch() {
    _searchEpoch++;
    _scanning = _refreshPending = false;
    _searchDebounce?.cancel();
    _clearHighlight();
    _hits.clear();
    _hit = -1;
  }

  void _queueSearch() {
    final hadHits = _hits.isNotEmpty;
    _cancelSearch();
    if (hadHits) setState(() {});
    if (_query.text.isNotEmpty) {
      _searchDebounce = Timer(const Duration(milliseconds: 140), _search);
    }
  }

  void _clearHighlight() {
    _highlight?.p1.dispose();
    _highlight?.p2.dispose();
    _highlight?.dispose();
    _highlight = null;
  }

  Future<void> _search({bool refresh = false}) async {
    if (!mounted || !widget.search) return;
    if (!refresh) _cancelSearch();
    _scanning = true;
    final epoch = _searchEpoch;
    final pattern = RegExp(RegExp.escape(_query.text), caseSensitive: false);
    final lines = _bound.buffer.lines;
    // Bound this pass to existing output even if new lines keep arriving.
    final last = lines[lines.length - 1];
    final hits = <_SearchHit>[];
    final text = StringBuffer();
    final starts = <_SearchPoint>[];
    final slice = Stopwatch()..start();
    for (var y = 0; y < lines.length && hits.length < 10000; y++) {
      final line = lines[y];
      starts.add((line: line, x: text.length));
      text.write(line.getText());
      if (line == last || y + 1 == lines.length || !lines[y + 1].isWrapped) {
        // Match logical lines. Keep UTF-16 indices until a hit is displayed.
        var row = 0;
        _SearchPoint locate(int index, {bool end = false}) {
          while (row + 1 < starts.length &&
              starts[row + 1].x <= (end ? index - 1 : index)) {
            row++;
          }
          return (line: starts[row].line, x: index - starts[row].x);
        }

        for (final match in pattern.allMatches(text.toString())) {
          hits.add((
            start: locate(match.start),
            end: locate(match.end, end: true),
          ));
          if (hits.length == 10000) break;
        }
        starts.clear();
        text.clear();
      }
      if (line == last) break;
      if (slice.elapsedMicroseconds >= 3000) {
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || epoch != _searchEpoch) return;
        // Output can trim the top of the circular buffer during a yield.
        if (!last.attached) break;
        if (line.attached) {
          y = line.index;
        } else {
          starts.clear();
          text.clear();
          y = -1;
        }
        slice.reset();
      }
    }
    _scanning = false;
    if (_refreshPending) {
      _refreshPending = false;
      _refreshSearch();
    }
    final previous = _hit < 0 ? null : _hits[_hit].start;
    _hits
      ..clear()
      ..addAll(hits.where(_attached));
    _hit = _hits.length - 1;
    if (_hits.isEmpty) {
      _clearHighlight();
    } else {
      if (previous != null) _hit = _nearestHit(previous);
      _showHit(scroll: !refresh);
    }
    setState(() {});
  }

  bool _attached(_SearchHit hit) {
    final lines = _bound.buffer.lines;
    bool current(BufferLine line) =>
        line.attached &&
        line.index >= 0 &&
        line.index < lines.length &&
        lines[line.index] == line;
    return current(hit.start.line) && current(hit.end.line);
  }

  int _nearestHit(_SearchPoint previous) {
    if (!previous.line.attached) return 0;
    var nearest = 0;
    var distance = double.infinity;
    for (var i = 0; i < _hits.length; i++) {
      final point = _hits[i].start;
      final delta =
          (point.line.index - previous.line.index) * _bound.viewWidth +
          point.x -
          previous.x;
      if (delta == 0) return i;
      if (delta.abs() < distance) {
        distance = delta.abs().toDouble();
        nearest = i;
      }
    }
    return nearest;
  }

  void _nextHit(int step) {
    for (var i = 0; i < _hits.length; i++) {
      _hit = (_hit + step) % _hits.length;
      if (!_attached(_hits[_hit])) continue;
      _showHit(scroll: true);
      setState(() {});
      return;
    }
  }

  void _showHit({required bool scroll}) {
    _clearHighlight();
    final hit = _hits[_hit];
    CellAnchor anchor(_SearchPoint index) {
      final line = index.line;
      var character = 0;
      for (var i = 0; i < line.length; i++) {
        final code = line.getCodePoint(i);
        if (code == 0 && i > 0 && line.getWidth(i - 1) == 2) continue;
        if (character >= index.x) return line.createAnchor(i);
        character += code > 0xffff ? 2 : 1;
      }
      return line.createAnchor(line.length);
    }

    _highlight = handle.controller.highlight(
      p1: anchor(hit.start),
      p2: anchor(hit.end),
      color: DerminalColors.of(context).signal.withValues(alpha: .33),
    );
    if (!scroll) return;
    final rowHeight = _view.currentState?.renderTerminal.lineHeight;
    if (_scroll.hasClients &&
        _scroll.position.hasContentDimensions &&
        rowHeight != null) {
      final position = _scroll.position;
      final target =
          rowHeight * hit.start.line.index - position.viewportDimension / 2;
      _scroll.jumpTo(
        target.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
    }
  }

  bool get _hasSelection => handle.controller.selection?.isCollapsed == false;

  void _notice(String message, AnimationStyle style) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
      snackBarAnimationStyle: style,
    );
  }

  void _selectAll() {
    final buffer = _bound.buffer;
    handle.controller.setSelection(
      buffer.createAnchor(0, 0),
      buffer.createAnchor(_bound.viewWidth, buffer.height - 1),
      mode: SelectionMode.line,
    );
    _focus.requestFocus();
  }

  Future<void> _contextMenu(Offset point) async {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final terminal = _bound;
    final selection = _hasSelection;
    final action = await showMenu<_ClipboardAction>(
      popUpAnimationStyle: Motion.native(context, Motion.menuStyle),
      context: context,
      position: RelativeRect.fromSize(
        overlay.globalToLocal(point) & Size.zero,
        overlay.size,
      ),
      items: [
        PopupMenuItem(
          value: _ClipboardAction.copy,
          enabled: selection,
          child: const Text('Copy'),
        ),
        const PopupMenuItem(
          value: _ClipboardAction.paste,
          child: Text('Paste'),
        ),
        const PopupMenuItem(
          value: _ClipboardAction.selectAll,
          child: Text('Select all'),
        ),
        PopupMenuItem(
          value: _ClipboardAction.clear,
          enabled: selection,
          child: const Text('Clear selection'),
        ),
      ],
    );
    if (!mounted || terminal != _bound || !_sameTerminal || app.locked) return;
    switch (action) {
      case _ClipboardAction.copy:
        await _copy();
      case _ClipboardAction.paste:
        await _paste();
      case _ClipboardAction.selectAll:
        _selectAll();
      case _ClipboardAction.clear:
        handle.controller.clearSelection();
        _focus.requestFocus();
      case null:
        return;
    }
  }

  Widget _selectionToolbar(BoxConstraints bounds) => ListenableBuilder(
    listenable: Listenable.merge([handle.controller, _scroll]),
    builder: (context, _) {
      final selection = handle.controller.selection?.normalized;
      final render = _view.currentState?.renderTerminal;
      if (selection == null ||
          selection.isCollapsed ||
          render == null ||
          !render.hasSize) {
        return const SizedBox.shrink();
      }
      final c = DerminalTheme.of(context);
      // xterm lays out the render object inside TerminalView's padding.
      final inset = c.layout.terminalPadding;
      final start = inset + render.getOffset(selection.begin).dy;
      final end =
          inset + render.getOffset(selection.end).dy + render.lineHeight;
      if (start >= bounds.maxHeight - inset || end <= inset) {
        return const SizedBox.shrink();
      }
      final top = start >= 54 ? start - 54 : end + 6;
      return Positioned(
        left: 0,
        right: 0,
        top: top.clamp(0.0, math.max(0.0, bounds.maxHeight - 48)),
        child: Center(
          child: Material(
            color: c.spec.surfaceVariant,
            elevation: 4,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(c.radius),
              side: BorderSide(color: c.rule),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(onPressed: _copy, child: const Text('Copy')),
                  TextButton(onPressed: _paste, child: const Text('Paste')),
                  TextButton(
                    onPressed: _selectAll,
                    child: const Text('Select all'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  Future<void> _copy() async {
    final notice = Motion.native(context, Motion.snackbarStyle);
    _focus.requestFocus();
    final controller = handle.controller;
    final selection = controller.selection;
    if (selection == null || selection.isCollapsed) return;
    final text = _bound.buffer.getText(selection);
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } on Exception {
      _notice('Clipboard unavailable. Try again.', notice);
      return;
    }
    if (mounted &&
        controller == handle.controller &&
        controller.selection == selection) {
      controller.clearSelection();
    }
  }

  Future<void> _paste() async {
    if (!mounted || app.locked || !_sameTerminal) return;
    final notice = Motion.native(context, Motion.snackbarStyle);
    if (!_validTarget) {
      _notice(
        app.readOnly
            ? 'Cannot paste from a read-only device.'
            : _canTakeControl
            ? 'Take control to paste into this session.'
            : 'Paste requires a connected, live session.',
        notice,
      );
      return;
    }
    _focus.requestFocus();
    final epoch = _inputEpoch;
    final lock = _lockEpoch;
    final ClipboardData? data;
    try {
      data = await Clipboard.getData(Clipboard.kTextPlain);
    } on Exception {
      _notice('Clipboard unavailable. Try again.', notice);
      return;
    }
    if (!mounted ||
        epoch != _inputEpoch ||
        lock != _lockEpoch ||
        !_validTarget) {
      return;
    }
    final text = data?.text;
    if (text == null || text.isEmpty) {
      _notice('Clipboard is empty.', notice);
      return;
    }
    if (_pasteText(text) && widget.mobile) {
      handle.controller.clearSelection();
    }
  }

  // Only the terminal may add paste framing. Keep tabs and explicit newlines,
  // but never let clipboard controls end a paste or send a key sequence.
  static final _pasteControls = RegExp(
    r'(?:\x1b\[|\x9b)20[01]~|[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]',
  );

  bool _pasteText(String text, {bool enter = false}) {
    final value = text
        .replaceAll(_pasteControls, '')
        .replaceAll(RegExp(r'\r\n?'), '\n');
    if (value.isEmpty) return false;
    final data = _bound.bracketedPasteMode
        ? '\x1b[200~$value\x1b[201~'
        : value.replaceAll('\n', '\r');
    // AppState checks the UTF-8 limit on the complete frame, never a chunk.
    return _sendInput(enter ? '$data\r' : data);
  }

  bool _clipboardKey(
    VtKey key,
    Set<VtModifier> modifiers, {
    bool repeat = false,
  }) {
    if (modifiers.contains(VtModifier.alt) ||
        modifiers.contains(VtModifier.meta)) {
      return false;
    }
    final ctrl = modifiers.contains(VtModifier.control);
    final shift = modifiers.contains(VtModifier.shift);
    if (key == VtKey.interrupt ||
        ctrl && key == VtKey.c ||
        ctrl && !shift && key == VtKey.insert) {
      if (!repeat) {
        if (_hasSelection) {
          unawaited(_copy());
        } else if (_validTarget && !shift && key != VtKey.insert) {
          _sendInput('\x03');
        }
      }
      return true;
    }
    if (ctrl && key == VtKey.v || !ctrl && shift && key == VtKey.insert) {
      if (!repeat) unawaited(_paste());
      return true;
    }
    return false;
  }

  void _followInput() {
    if (_scroll.hasClients && _scroll.position.hasContentDimensions) {
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    }
  }

  void _key(TerminalKey key) {
    if (!_editable) return;
    _bound.keyInput(key);
    _followInput();
  }

  bool _sendInput(String data) {
    if (!app.input(session.sid, data)) return false;
    _followInput();
    return true;
  }

  void _setComposition(String? text) {
    if (_composing == text) return;
    _composing = text;
    _view.currentState?.renderTerminal.composingText = text;
  }

  void _clearCompositionOnBlur() {
    if (!_focus.hasFocus) _setComposition(null);
  }

  void _phoneInsert(String text) {
    if (!_editable || text.isEmpty) return;
    // Android keyboards can insert a line break instead of issuing an action.
    if (text == '\n' || text == '\r' || text == '\r\n') {
      _key(TerminalKey.enter);
      return;
    }
    if (text.length > 1 || _pasteControls.hasMatch(text)) {
      _pasteText(text);
      return;
    }
    final key = charToTerminalKey(text);
    if (key == null || !_bound.keyInput(key)) _bound.textInput(text);
    _followInput();
  }

  void _takeControl() => app.request('take_control', {'sid': session.sid});

  void _typeOnPhone({String? input}) {
    if (!_sameTerminal || widget.search) return;
    if (_editable) {
      if (_imeEnabled) {
        _ime.currentState?.requestKeyboard();
      } else {
        setState(() => _imeEnabled = true);
        _focus.requestFocus();
      }
      return;
    }
    if (!_canTakeControl) return;
    if (input == null) {
      _openImeOnControl = true;
    } else {
      // Never split a Unicode character or a terminal escape sequence.
      final bytes = utf8.encode(input).length;
      if (_pendingBytes + bytes > 4096) return;
      _pendingKeys.write(input);
      _pendingBytes += bytes;
    }
    if (_typingRequest != null) return;
    final id = _typingRequest = newId();
    if (app.hostSupports('control_denied')) {
      app.request('take_control', {'sid': session.sid, 'id': id});
    } else {
      _legacyTimeout = Timer(const Duration(seconds: 5), _clearTypingRequest);
      _takeControl();
    }
  }

  void _clearTypingRequest() {
    _legacyTimeout?.cancel();
    _legacyTimeout = null;
    _typingRequest = null;
    _pendingKeys.clear();
    _pendingBytes = 0;
    _openImeOnControl = false;
  }

  void _finishTypingRequest() {
    final input = _pendingKeys.toString();
    final openIme = _openImeOnControl;
    final epoch = _inputEpoch;
    final lock = _lockEpoch;
    _clearTypingRequest();
    if (openIme) _imeEnabled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          epoch != _inputEpoch ||
          lock != _lockEpoch ||
          widget.search ||
          !_validTarget) {
        return;
      }
      _focus.requestFocus();
      if (input.isNotEmpty) _sendInput(input);
      if (openIme) _ime.currentState?.requestKeyboard();
    });
  }

  KeyEventResult _viewerKey(KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    for (final entry in defaultTerminalShortcuts.entries) {
      if (entry.value is SelectAllTextIntent &&
          entry.key.accepts(event, keyboard)) {
        return KeyEventResult.ignored;
      }
    }
    if (!widget.mobile || !_canTakeControl) {
      return KeyEventResult.skipRemainingHandlers;
    }

    final key = keyToTerminalKey(event.logicalKey);
    final mapped = key == null
        ? null
        : _bound.inputHandler?.call(
            TerminalKeyboardEvent(
              key: key,
              shift: keyboard.isShiftPressed,
              ctrl: keyboard.isControlPressed,
              alt: keyboard.isAltPressed,
              state: _bound,
              altBuffer: _bound.isUsingAltBuffer,
              platform: _bound.platform,
            ),
          );
    final text = mapped ?? event.character;
    if (text == null || text.isEmpty) return KeyEventResult.ignored;
    _typeOnPhone(input: text);
    return KeyEventResult.handled;
  }

  KeyEventResult _keyEvent(FocusNode focus, KeyEvent event) {
    final result = widget.onKeyEvent?.call(focus, event);
    if (result != null && result != KeyEventResult.ignored) return result;
    if (widget.mobile && _composing != null) {
      return KeyEventResult.skipRemainingHandlers;
    }
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      final key = switch (event.logicalKey) {
        LogicalKeyboardKey.keyC => VtKey.c,
        LogicalKeyboardKey.keyV => VtKey.v,
        LogicalKeyboardKey.insert => VtKey.insert,
        _ => null,
      };
      final keyboard = HardwareKeyboard.instance;
      if (key != null &&
          _clipboardKey(key, {
            if (keyboard.isControlPressed) VtModifier.control,
            if (keyboard.isShiftPressed) VtModifier.shift,
            if (keyboard.isAltPressed) VtModifier.alt,
            if (keyboard.isMetaPressed) VtModifier.meta,
          }, repeat: event is KeyRepeatEvent)) {
        return KeyEventResult.handled;
      }
      if (!_editable) return _viewerKey(event);
    }
    return KeyEventResult.ignored;
  }

  void _pointerDown(PointerDownEvent event) {
    if (event.kind == PointerDeviceKind.mouse) {
      _focus.requestFocus();
      if ((event.buttons == kSecondaryButton ||
              HardwareKeyboard.instance.isShiftPressed) &&
          !handle.controller.suspendedPointerInputs) {
        _localPointer = event.pointer;
        handle.controller.setSuspendPointerInput(true);
      }
      return;
    }
    if (!widget.mobile) return;
    // xterm 4.0.0 does not expose its single-tap completion callback.
    _tap =
        _pointers.isEmpty &&
            event.buttons == kPrimaryButton &&
            handle.controller.selection == null
        ? (
            pointer: event.pointer,
            position: event.position,
            time: event.timeStamp,
          )
        : null;
    _pointers[event.pointer] = event.position;
    if (_pointers.length == 2) {
      final values = _pointers.values;
      final distance = (values.first - values.last).distance;
      _pinchStart = distance > 0 ? distance : null;
      _pinchFont = app.fontSize;
      if (_pinchStart != null) _pinchPreview.value = _pinchFont;
    }
  }

  void _pointerMove(PointerMoveEvent event) {
    if (!_pointers.containsKey(event.pointer)) return;
    final tap = _tap;
    if (tap != null && (event.position - tap.position).distance > kTouchSlop) {
      _tap = null;
    }
    _pointers[event.pointer] = event.position;
    final start = _pinchStart;
    if (_pointers.length != 2 || start == null) return;
    final values = _pointers.values;
    final size = (_pinchFont * (values.first - values.last).distance / start)
        .clamp(9.0, 28.0);
    _pinchPreview.value = size;
  }

  void _pointerEnd(PointerEvent event) {
    if (event.pointer == _localPointer) {
      // The tap recognizer still needs to see the suspended state on pointer up.
      scheduleMicrotask(() {
        if (!mounted || _localPointer != event.pointer) return;
        _localPointer = null;
        handle.controller.setSuspendPointerInput(false);
      });
    }
    if (!widget.mobile || event.kind == PointerDeviceKind.mouse) return;
    final tap = _tap;
    _tap = null;
    _pointers.remove(event.pointer);
    if (_pinchStart != null && _pointers.length < 2) {
      _pinchStart = null;
      final size = _pinchPreview.value;
      _pinchPreview.value = null;
      if (event is PointerUpEvent &&
          size != null &&
          (size - app.fontSize).abs() > .22) {
        app.setFont(size);
      }
    }
    if (event is PointerUpEvent &&
        tap != null &&
        event.pointer == tap.pointer &&
        event.timeStamp - tap.time < kLongPressTimeout &&
        (event.position - tap.position).distance <= kTouchSlop) {
      _typeOnPhone();
    }
  }

  Future<void> _composer() async {
    if (!_validTarget) return;
    final epoch = _inputEpoch;
    final target = handle;
    var text = _failedDraft ?? '';
    String? error;

    String? send() {
      if (!mounted || epoch != _inputEpoch || !_validTarget) {
        return 'Session control changed. Reopen Compose after taking control.';
      }
      if (text.replaceAll(_pasteControls, '').isEmpty) {
        return 'Enter some text to send.';
      }
      final before = app.alertSerial;
      if (_pasteText(text, enter: true)) return null;
      if (before != app.alertSerial && app.alert != null) return app.alert;
      return 'Could not send. Check the connection and try again.';
    }

    await Navigator.of(context).push(
      _ComposeRoute(
        instant: Motion.fromKeyboard,
        barrierLabel: MaterialLocalizations.of(context)
            .modalBarrierDismissLabel,
        builder: (sheet) => Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(sheet).bottom,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(18),
            child: StatefulBuilder(
              builder: (context, update) => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Compose text',
                    style: Theme.of(sheet).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    initialValue: text,
                    onChanged: (value) {
                      text = value;
                      // Dismissing by drag or back must not lose unsent text.
                      if (mounted && handle == target) _failedDraft = value;
                    },
                    keyboardType: TextInputType.multiline,
                    autofocus: true,
                    minLines: 2,
                    maxLines: 6,
                    decoration: InputDecoration(
                      hintText: 'DERMINAL sends Enter after your text.',
                      errorText: error,
                      errorMaxLines: 3,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.icon(
                      onPressed: () {
                        final message = send();
                        if (mounted && handle == target) {
                          _failedDraft = message == null ? null : text;
                        }
                        if (message == null) {
                          Navigator.pop(sheet);
                        } else {
                          update(() => error = message);
                        }
                      },
                      icon: const Icon(Icons.send),
                      label: const Text('Send with Enter'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _searchBar() => Material(
    color: DerminalColors.of(context).deck,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(9, 5, 4, 5),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _query,
              focusNode: _searchFocus,
              onChanged: (_) => _queueSearch(),
              onSubmitted: (_) => _nextHit(1),
              decoration: const InputDecoration(
                hintText: 'Find in terminal',
                prefixIcon: Icon(Icons.search, size: 17),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            _hit < 0 ? '0' : '${_hit + 1}/${_hits.length}',
            style: TextStyle(
              fontFamily: DerminalTheme.of(context).terminalStyle.fontFamily,
              fontSize: 11,
            ),
          ),
          ToolButton(
            'Previous match',
            Icons.keyboard_arrow_up,
            _hits.isEmpty ? null : () => _nextHit(-1),
            dense: !widget.mobile,
          ),
          ToolButton(
            'Next match',
            Icons.keyboard_arrow_down,
            _hits.isEmpty ? null : () => _nextHit(1),
            dense: !widget.mobile,
          ),
          ToolButton(
            'Close search',
            Icons.close,
            widget.closeSearch,
            dense: !widget.mobile,
          ),
        ],
      ),
    ),
  );

  Widget _exitSummary(BuildContext context, DerminalColors c) {
    final reason = session.reason?.trim();
    final exitCode = session.exitCode;
    final resume = canResumeSession(app, session);
    return Material(
      color: c.deck,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(9, 5, 9, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 72),
              child: SingleChildScrollView(
                primary: false,
                child: Text(
                  [
                    if (reason != null && reason.isNotEmpty)
                      reason
                    else if (exitCode == null)
                      session.status == SessionStatus.error
                          ? 'The session ended with an error.'
                          : 'The session has completed.',
                    if (exitCode != null) 'Exit code: $exitCode.',
                    if (session.offset == 0) 'No terminal output was recorded.',
                  ].join('\n'),
                ),
              ),
            ),
            if (app.canWrite)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: resume
                      ? () => resumeSession(app, session)
                      : () => closeSession(context, app, session),
                  child: Text(resume ? 'Resume conversation' : 'Close session'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = DerminalColors.of(context);
    final active = _editable;
    final current = app.shownStatus(session);
    final rejected = app.rejected[session.sid];
    final unconfirmed = app.unconfirmed[session.sid] ?? 0;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    final compact = !widget.mobile;
    final terminalStyle = c.terminalStyle;
    final padding = EdgeInsets.all(c.layout.terminalPadding);
    Widget terminalView(TerminalStyle style) => TerminalView(
      _bound,
      key: _view,
      controller: handle.controller,
      focusNode: _focus,
      scrollController: _scroll,
      autofocus: compact || (!widget.search && (active || _canTakeControl)),
      readOnly: !active,
      autoResize: compact && active && !widget.deferResize,
      shortcuts: active ? const <ShortcutActivator, Intent>{} : null,
      // On Windows, leave printable keys to the text client (including IME).
      // Mobile already has a separate text client and hardware listener.
      hardwareKeyboardOnly: active && widget.mobile,
      onKeyEvent: _keyEvent,
      onSecondaryTapUp: (details, _) =>
          unawaited(_contextMenu(details.globalPosition)),
      deleteDetection: widget.mobile,
      simulateScroll: active,
      keyboardType: TextInputType.text,
      keyboardAppearance: Theme.of(context).brightness,
      padding: padding,
      textScaler: TextScaler.noScaling,
      textStyle: style,
      theme: c.terminal,
    );
    Widget terminal;
    if (widget.mobile) {
      terminal = LayoutBuilder(
        builder: (context, bounds) {
          if (active) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              _measureMobileViewport();
            });
          }
          final style = active
              ? terminalStyle
              : terminalStyle.copyWith(
                  fontSize: _fitMobileFont(
                    bounds.maxWidth -
                        padding.horizontal -
                        MediaQuery.paddingOf(context).horizontal,
                    terminalStyle,
                  ),
                );
          return Stack(
            fit: StackFit.expand,
            children: [
              Listener(
                onPointerDown: _pointerDown,
                onPointerMove: _pointerMove,
                onPointerUp: _pointerEnd,
                onPointerCancel: _pointerEnd,
                child: ClipRect(
                  child: _PhoneTextEdit(
                    key: _ime,
                    focusNode: _focus,
                    readOnly: !active || !_imeEnabled,
                    keyboardAppearance: Theme.of(context).brightness,
                    onInsert: _phoneInsert,
                    onDelete: () => _key(TerminalKey.backspace),
                    onComposing: _setComposition,
                    onAction: (action) {
                      if (action == TextInputAction.newline ||
                          action == TextInputAction.done) {
                        _key(TerminalKey.enter);
                      }
                    },
                    child: terminalView(style),
                  ),
                ),
              ),
              _selectionToolbar(bounds),
            ],
          );
        },
      );
    } else if (active) {
      terminal = terminalView(terminalStyle);
    } else {
      final child = terminalView(terminalStyle);
      terminal = LayoutBuilder(
        builder: (context, constraints) {
          final style = terminalStyle.toTextStyle();
          if (style != _cellStyle) {
            final measure = TextPainter(
              text: TextSpan(text: 'mmmmmmmmmm', style: style),
              textDirection: TextDirection.ltr,
            )..layout();
            _cellWidth = measure.width / 10;
            _cellStyle = style;
            measure.dispose();
          }
          final width = _cellWidth * _bound.viewWidth + padding.horizontal;
          if (width <= constraints.maxWidth) return child;
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: width,
              height: constraints.maxHeight,
              child: child,
            ),
          );
        },
      );
    }
    // Keep the prompt in the uncovered half even on a fresh, short screen.
    // A small viewport can scroll a stack of notices independently of xterm.
    final overlays = ValueListenableBuilder<bool>(
      valueListenable: _cursorLow,
      builder: (context, cursorLow, _) {
        final top = cursorLow || !active;
        final alignment = top ? Alignment.topCenter : Alignment.bottomCenter;
        return Align(
          alignment: alignment,
          child: FractionallySizedBox(
            heightFactor: .45,
            child: Align(
              alignment: alignment,
              child: SingleChildScrollView(
                primary: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _PaneOverlay(
                      top: top,
                      instant: widget.instantSearch,
                      child: widget.search ? _searchBar() : null,
                    ),
                    _PaneOverlay(
                      top: top,
                      child: rejected != null || unconfirmed > 0
                          ? Material(
                              color: c.deck,
                              child: Row(
                                children: [
                                  const SizedBox(width: 9),
                                  Expanded(
                                    child: Text(
                                      [
                                        if (unconfirmed > 0)
                                          'DERMINAL got no confirmation for $unconfirmed input request${unconfirmed == 1 ? '' : 's'}. It did not resend the input.',
                                        if (rejected != null)
                                          'The host rejected your input. $rejected',
                                      ].join(' '),
                                      style: TextStyle(color: c.caution),
                                    ),
                                  ),
                                  ToolButton(
                                    'Dismiss input notice',
                                    Icons.close,
                                    () => app.clearInputNotice(session.sid),
                                    dense: compact,
                                  ),
                                ],
                              ),
                            )
                          : null,
                    ),
                    _PaneOverlay(
                      top: top,
                      child: handle.earlierOutputTrimmed
                          ? Material(
                              color: c.deck,
                              child: Semantics(
                                liveRegion: true,
                                child: Tooltip(
                                  message: 'The host can no longer replay the full history.',
                                  child: Padding(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: c.layout.spacing,
                                      vertical: c.layout.spacing / 3,
                                    ),
                                    child: Text(
                                      'The host trimmed earlier output',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: c.muted,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            )
                          : null,
                    ),
                    _PaneOverlay(
                      top: top,
                      child: session.status.hasExitResult
                          ? _exitSummary(context, c)
                          : null,
                    ),
                    if (widget.mobile &&
                        active &&
                        current == SessionStatus.approval &&
                        !keyboard)
                      Material(
                        color: c.deck,
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              const SizedBox(width: 10),
                              Text(
                                'Answer the approval prompt.',
                                style: TextStyle(color: c.caution),
                              ),
                              ToolButton(
                                'Send Up arrow',
                                Icons.arrow_upward,
                                () => _key(TerminalKey.arrowUp),
                              ),
                              ToolButton(
                                'Send Down arrow',
                                Icons.arrow_downward,
                                () => _key(TerminalKey.arrowDown),
                              ),
                              TextButton(
                                onPressed: () => _key(TerminalKey.enter),
                                child: const Text('Enter'),
                              ),
                              TextButton(
                                onPressed: () => _key(TerminalKey.escape),
                                child: const Text('Esc'),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
    terminal = Stack(
      fit: StackFit.expand,
      children: [
        terminal,
        overlays,
        if (widget.mobile)
          IgnorePointer(
            child: ValueListenableBuilder<double?>(
              valueListenable: _pinchPreview,
              builder: (_, size, _) => size == null
                  ? const SizedBox.shrink()
                  : Center(
                      child: Material(
                        color: c.deck,
                        borderRadius: BorderRadius.circular(c.radius),
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Text('${size.round()} pt'),
                        ),
                      ),
                    ),
            ),
          ),
      ],
    );
    final edge = BorderSide(color: c.rule);
    final pills = c.layout.headerStyle == HeaderStyle.pills;
    final content = Column(
      children: [
        Stack(
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: c.deck,
                borderRadius: pills ? BorderRadius.circular(c.radius) : null,
                border: switch (c.layout.headerStyle) {
                  HeaderStyle.tabs => Border(top: edge),
                  HeaderStyle.underline => Border(bottom: edge),
                  HeaderStyle.pills => Border.fromBorderSide(edge),
                },
              ),
              child: Padding(
                padding: EdgeInsets.only(left: c.layout.spacing, right: 2),
                child: LayoutBuilder(
                  builder: (context, bounds) {
                    final controls = <Widget>[
                      if (active)
                        Tooltip(
                          message: 'This device controls the terminal.',
                          child: Icon(
                            Icons.keyboard,
                            color: c.signal,
                            size: 15,
                          ),
                        )
                      else if (app.readOnly)
                        Tooltip(
                          message: 'Read-only device',
                          child: Icon(
                            Icons.visibility_outlined,
                            color: c.muted,
                            size: 17,
                          ),
                        )
                      else if (widget.mobile
                          ? _canTakeControl
                          : app.canWrite && session.status.isLive)
                        TextButton(
                          onPressed: _takeControl,
                          child: const Text('Take control'),
                        ),
                      ListenableBuilder(
                        listenable: handle.controller,
                        builder: (context, child) => ToolButton(
                          'Copy selection',
                          Icons.copy,
                          _hasSelection ? _copy : null,
                          dense: compact,
                        ),
                      ),
                      if (widget.mobile) ...[
                        if (active)
                          ToolButton(
                            'Compose text',
                            Icons.edit_note,
                            _composer,
                          ),
                        SessionActions(
                          app: app,
                          session: session,
                          onPaste: _paste,
                          onFind: widget.openSearch,
                        ),
                      ] else
                        ToolButton(
                          'Paste',
                          Icons.content_paste,
                          active || _canTakeControl ? _paste : null,
                          dense: compact,
                        ),
                      ...widget.actions,
                    ];
                    if (widget.mobile) {
                      return SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minWidth: bounds.maxWidth,
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(right: 7),
                                child: _PaneStatus(current),
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: controls,
                              ),
                            ],
                          ),
                        ),
                      );
                    }
                    final narrow = bounds.maxWidth < 440;
                    final title = Padding(
                      padding: EdgeInsets.symmetric(
                        vertical: c.layout.spacing / 3,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            session.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          SessionBadge(app: app, session: session),
                        ],
                      ),
                    );
                    final row = Row(
                      mainAxisSize: narrow
                          ? MainAxisSize.min
                          : MainAxisSize.max,
                      children: [
                        if (narrow)
                          SizedBox(width: 130, child: title)
                        else
                          Expanded(child: title),
                        const SizedBox(width: 5),
                        _PaneStatus(current),
                        const SizedBox(width: 7),
                        ...controls,
                      ],
                    );
                    return narrow
                        ? SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: row,
                          )
                        : row;
                  },
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: c.layout.headerStyle == HeaderStyle.underline ? null : 0,
              bottom: c.layout.headerStyle == HeaderStyle.underline ? 0 : null,
              child: IgnorePointer(
                child: AnimatedOpacity(
                  opacity: active ? 1 : 0,
                  duration: Motion.fade,
                  curve: Curves.ease,
                  child: ColoredBox(
                    color: current == SessionStatus.approval
                        ? c.caution
                        : c.signal,
                    child: const SizedBox(height: 2),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (widget.mobile)
          Expanded(
            child: Focus.withExternalFocusNode(
              focusNode: _sessionFocus,
              child: LayoutBuilder(
                builder: (context, bounds) => Column(
                  children: [
                    Expanded(child: terminal),
                    if (active && bounds.maxHeight >= 96)
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: math.max(48.0, bounds.maxHeight * .59),
                        ),
                        child: TerminalKeyboard(
                          key: ObjectKey(_bound),
                          terminal: _bound,
                          sessionFocus: _sessionFocus,
                          systemKeyboardVisible: keyboard,
                          send: _sendInput,
                          onClipboardKey: _clipboardKey,
                          onSystemKeyboard: _typeOnPhone,
                          onPaste: _paste,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          )
        else
          Expanded(
            child: Listener(
              onPointerDown: _pointerDown,
              onPointerUp: _pointerEnd,
              onPointerCancel: _pointerEnd,
              child: terminal,
            ),
          ),
      ],
    );
    return ColoredBox(
      color: c.deck,
      child: Padding(
        // Desktop allocates the outside and split gutters in the workspace.
        padding: EdgeInsets.all(widget.mobile ? c.paneGutter : 0),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(c.radius),
          child: ColoredBox(color: c.ink, child: content),
        ),
      ),
    );
  }

  @override
  void dispose() {
    app.removeListener(_checkTarget);
    if (_localPointer != null) handle.controller.setSuspendPointerInput(false);
    _searchDebounce?.cancel();
    _resizeDebounce?.cancel();
    _clearTypingRequest();
    _bound.removeListener(_terminalChanged);
    _clearHighlight();
    _scroll.dispose();
    _pinchPreview.dispose();
    _cursorLow.dispose();
    _focus.removeListener(_clearCompositionOnBlur);
    _focus.dispose();
    _sessionFocus.dispose();
    _query.dispose();
    _searchFocus.dispose();
    super.dispose();
  }
}

// A modal route keeps the barrier, keyboard focus and back handling. One
// controller drives entry, interactive drag and the spring back to rest.
class _ComposeRoute extends PopupRoute<void> {
  _ComposeRoute({
    required this.builder,
    required this.instant,
    required this.barrierLabel,
  });
  final WidgetBuilder builder;
  final bool instant;
  bool _direct = false;

  @override
  final String barrierLabel;
  @override
  bool get barrierDismissible => true;
  @override
  Color get barrierColor => Colors.black54;
  @override
  Duration get transitionDuration => instant ? Duration.zero : Motion.page;

  double get _position =>
      _direct ? controller!.value : Motion.drawer.transform(controller!.value);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final reduced = Motion.reduced(context);
    final c = DerminalTheme.of(context);
    return SafeArea(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: AnimatedBuilder(
          animation: animation,
          builder: (_, child) => reduced
              ? Opacity(opacity: _position, child: child)
              : FractionalTranslation(
                  translation: Offset(0, 1 - _position),
                  child: child,
                ),
          child: Builder(
            builder: (sheet) => GestureDetector(
              onVerticalDragStart: (_) {
                final start = _position;
                _direct = true;
                controller!.value = start;
              },
              onVerticalDragUpdate: (drag) {
                controller!.value =
                    (controller!.value - drag.delta.dy / sheet.size!.height)
                        .clamp(.001, 1);
              },
              onVerticalDragCancel: () => _release(0),
              onVerticalDragEnd: (drag) =>
                  _release((drag.primaryVelocity ?? 0) / sheet.size!.height),
              child: Material(
                color: c.deck,
                shape: Theme.of(context).bottomSheetTheme.shape,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      height: 32,
                      width: double.infinity,
                      child: Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          decoration: BoxDecoration(
                            color: c.muted,
                            borderRadius: BorderRadius.circular(c.radius),
                          ),
                        ),
                      ),
                    ),
                    Flexible(child: Builder(builder: builder)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _release(double speed) {
    if (!isCurrent) return;
    final progress = controller!;
    if (speed > 1 || progress.value < .5) {
      navigator!.pop();
    } else if (instant) {
      progress.value = 1;
    } else {
      progress
          .animateWith(
            SpringSimulation(
              Motion.sheetSpring,
              progress.value,
              1,
              -speed,
              snapToEnd: true,
            ),
          )
          .then((_) => _direct = false);
    }
  }
}

class _PaneStatus extends StatelessWidget {
  const _PaneStatus(this.status);
  final SessionStatus status;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: Motion.fade,
    switchInCurve: Curves.ease,
    switchOutCurve: Curves.ease,
    child: status == SessionStatus.approval
        ? TweenAnimationBuilder<double>(
            key: ValueKey(status),
            tween: Tween(begin: 0, end: 1),
            duration: Motion.fade * 3,
            child: StatusPill(status),
            builder: (_, t, child) =>
                Opacity(opacity: 1 - .45 * math.sin(math.pi * t), child: child),
          )
        : StatusPill(status, key: ValueKey(status)),
  );
}

class _PaneOverlay extends StatefulWidget {
  const _PaneOverlay({
    required this.top,
    required this.child,
    this.instant = false,
  });
  final bool top;
  final bool instant;
  final Widget? child;

  @override
  State<_PaneOverlay> createState() => _PaneOverlayState();
}

class _PaneOverlayState extends State<_PaneOverlay>
    with SingleTickerProviderStateMixin {
  late final _progress = AnimationController(
    vsync: this,
    duration: Motion.fade,
  );
  Widget? _content;

  @override
  void initState() {
    super.initState();
    _content = widget.child;
    _progress.value = _content == null ? 0 : 1;
  }

  @override
  void didUpdateWidget(_PaneOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    _content = widget.child ?? _content;
    if ((oldWidget.child == null) == (widget.child == null)) return;
    if (widget.instant) {
      _progress.value = widget.child == null ? 0 : 1;
    } else if (widget.child != null) {
      _progress.forward();
    } else {
      _progress.reverse();
    }
    if (_progress.isDismissed && widget.child == null) _content = null;
  }

  @override
  Widget build(BuildContext context) {
    final shift = Motion.reduced(context)
        ? 0.0
        : (widget.top ? -Motion.offset : Motion.offset);
    return AnimatedBuilder(
      animation: _progress,
      child: _content,
      builder: (context, child) {
        if (child == null || (_progress.isDismissed && widget.child == null)) {
          return const SizedBox.shrink();
        }
        final t = Motion.out.transform(_progress.value);
        return IgnorePointer(
          ignoring: widget.child == null,
          child: Transform.translate(
            offset: Offset(0, shift * (1 - t)),
            child: Opacity(opacity: t, child: child),
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }
}

// Reuse xterm's composition and backspace handling without attaching a second
// Focus widget. TerminalView already owns hardware key dispatch for this node.
class _PhoneTextEdit extends CustomTextEdit {
  _PhoneTextEdit({
    required super.key,
    required super.focusNode,
    required super.readOnly,
    required super.onInsert,
    required super.onDelete,
    required super.onComposing,
    required super.onAction,
    required super.keyboardAppearance,
    required super.child,
  }) : super(
         onKeyEvent: (_, _) => KeyEventResult.ignored,
         deleteDetection: true,
       );

  @override
  CustomTextEditState createState() => _PhoneTextEditState();
}

class _PhoneTextEditState extends CustomTextEditState {
  @override
  void updateEditingValue(TextEditingValue value) {
    // xterm strips two sentinel spaces on every commit. Some IMEs replace
    // the whole value rather than inserting after those spaces.
    if (value.composing.isCollapsed &&
        value.text.isNotEmpty &&
        value.text != ' ' &&
        !value.text.startsWith('  ')) {
      value = TextEditingValue(
        text: '  ${value.text}',
        selection: TextSelection.collapsed(offset: value.text.length + 2),
      );
    }
    super.updateEditingValue(value);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
