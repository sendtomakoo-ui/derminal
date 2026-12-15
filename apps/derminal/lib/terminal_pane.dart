import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import 'app_state.dart';
import 'protocol.dart';
import 'session_tools.dart';
import 'theme.dart';

class TerminalPane extends StatefulWidget {
  const TerminalPane({
    super.key,
    required this.app,
    required this.session,
    required this.handle,
    required this.search,
    required this.closeSearch,
    this.mobile = false,
    this.onKeyEvent,
    this.actions = const [],
  });
  final AppState app;
  final Session session;
  final TerminalSession handle;
  final bool search;
  final VoidCallback closeSearch;
  final bool mobile;
  final FocusOnKeyEventCallback? onKeyEvent;
  final List<Widget> actions;

  @override
  State<TerminalPane> createState() => _TerminalPaneState();
}

class _TerminalPaneState extends State<TerminalPane> {
  final _scroll = ScrollController();
  final _focus = FocusNode(debugLabel: 'Terminal');
  final _query = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'Terminal search');
  final _view = GlobalKey<TerminalViewState>();
  final _pointers = <int, Offset>{};
  final _hits = <({int line, int start, int end})>[];
  late Terminal _bound;
  TerminalHighlight? _highlight;
  Timer? _searchDebounce;
  int _hit = -1;
  double? _pinchStart;
  double _pinchFont = 14;
  bool _restoring = false;

  AppState get app => widget.app;
  TerminalSession get handle => widget.handle;
  Session get session => widget.session;
  bool get _editable => app.controls(session) && !app.locked;

  @override
  void initState() {
    super.initState();
    _bound = handle.terminal..addListener(_restore);
    _scroll.addListener(_saveScroll);
    if (widget.search) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _focusSearch());
    }
    _restore();
  }

  @override
  void didUpdateWidget(covariant TerminalPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_bound != handle.terminal) {
      _bound.removeListener(_restore);
      _bound = handle.terminal..addListener(_restore);
      _clearHighlight();
      _hits.clear();
      _hit = -1;
      if (widget.search) _queueSearch();
      _restore();
    }
    if (widget.search && !oldWidget.search) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _focusSearch());
    } else if (!widget.search && oldWidget.search) {
      _clearHighlight();
      _focus.requestFocus();
    }
    if (_editable) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_editable) return;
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

  void _queueSearch() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 140), _search);
  }

  void _clearHighlight() {
    _highlight?.dispose();
    _highlight = null;
  }

  void _search() {
    if (!mounted || !widget.search) return;
    final query = _query.text;
    _clearHighlight();
    _hits.clear();
    _hit = -1;
    if (query.isNotEmpty) {
      final pattern = RegExp(RegExp.escape(query), caseSensitive: false);
      final lines = _bound.buffer.lines;
      for (var y = 0; y < lines.length && _hits.length < 10000; y++) {
        final line = lines[y].getText();
        for (final match
            in pattern.allMatches(line).take(10000 - _hits.length)) {
          _hits.add((line: y, start: match.start, end: match.end));
        }
      }
    }
    if (_hits.isNotEmpty) {
      _hit = _hits.length - 1;
      _showHit();
    }
    setState(() {});
  }

  void _nextHit(int step) {
    if (_hits.isEmpty) return;
    _hit = (_hit + step) % _hits.length;
    _showHit();
    setState(() {});
  }

  void _showHit() {
    _clearHighlight();
    final hit = _hits[_hit];
    final lines = _bound.buffer.lines;
    if (hit.line >= lines.length) return;
    final line = lines[hit.line];
    int cell(int index) {
      var character = 0;
      for (var i = 0; i < line.length; i++) {
        final code = line.getCodePoint(i);
        if (code == 0) continue;
        if (character >= index) return i;
        character += code > 0xffff ? 2 : 1;
        if (character == index) {
          return math.min(line.length, i + math.max(1, line.getWidth(i)));
        }
      }
      return line.length;
    }

    _highlight = handle.controller.highlight(
      p1: line.createAnchor(cell(hit.start)),
      p2: line.createAnchor(cell(hit.end)),
      color: DerminalColors.of(context).signal.withValues(alpha: .33),
    );
    final rowHeight = _view.currentState?.renderTerminal.lineHeight;
    if (_scroll.hasClients &&
        _scroll.position.hasContentDimensions &&
        rowHeight != null) {
      final position = _scroll.position;
      final target = rowHeight * hit.line - position.viewportDimension / 2;
      _scroll.jumpTo(
        target.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
    }
  }

  Future<void> _copy() async {
    final selection = handle.controller.selection;
    if (selection != null) {
      await Clipboard.setData(
        ClipboardData(text: _bound.buffer.getText(selection)),
      );
    }
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final value = data?.text;
    if (mounted && _editable && value != null && value.isNotEmpty) {
      handle.ctrl = false;
      _bound.paste(value.replaceAll('\x1b[201~', ''));
      setState(() {});
    }
  }

  void _key(TerminalKey key) {
    if (!_editable) return;
    final ctrl = handle.ctrl;
    setState(() => handle.ctrl = false);
    _bound.keyInput(key, ctrl: ctrl);
  }

  KeyEventResult _keyEvent(FocusNode focus, KeyEvent event) {
    final result = widget.onKeyEvent?.call(focus, event);
    if (result != null && result != KeyEventResult.ignored) return result;
    if (widget.mobile &&
        _editable &&
        handle.ctrl &&
        event is KeyDownEvent &&
        event.character?.length == 1) {
      final value = event.character!;
      final code = value.toUpperCase().codeUnitAt(0);
      if (code >= 64 && code <= 95) {
        _bound.textInput(value);
        setState(() {});
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  void _pointerDown(PointerDownEvent event) {
    _pointers[event.pointer] = event.position;
    if (_pointers.length == 2) {
      final values = _pointers.values;
      final distance = (values.first - values.last).distance;
      _pinchStart = distance > 0 ? distance : null;
      _pinchFont = app.fontSize;
    }
  }

  void _pointerMove(PointerMoveEvent event) {
    if (!_pointers.containsKey(event.pointer)) return;
    _pointers[event.pointer] = event.position;
    final start = _pinchStart;
    if (_pointers.length != 2 || start == null) return;
    final values = _pointers.values;
    final size = (_pinchFont * (values.first - values.last).distance / start)
        .clamp(9.0, 28.0);
    if ((size - app.fontSize).abs() > .22) app.setFont(size, save: false);
  }

  void _pointerEnd(PointerEvent event) {
    _pointers.remove(event.pointer);
    if (_pinchStart != null && _pointers.length < 2) {
      _pinchStart = null;
      app.setFont(app.fontSize);
    }
  }

  Future<void> _composer() async {
    if (!_editable) return;
    final editor = TextEditingController();
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (sheet) => Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(sheet).bottom,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Compose text',
                  style: Theme.of(sheet).textTheme.titleLarge,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: editor,
                  keyboardType: TextInputType.multiline,
                  autofocus: true,
                  minLines: 2,
                  maxLines: 6,
                  decoration: const InputDecoration(
                    hintText: 'DERMINAL sends Enter after your text.',
                  ),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    onPressed: () {
                      final value = editor.text.replaceAll('\x1b[201~', '');
                      if (value.isEmpty) return;
                      final input = _bound.bracketedPasteMode
                          ? '\x1b[200~$value\x1b[201~\r'
                          : '$value\r';
                      if (app.input(session.sid, input)) Navigator.pop(sheet);
                    },
                    icon: const Icon(Icons.send),
                    label: const Text('Send with Enter'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    } finally {
      editor.dispose();
    }
  }

  Widget _keyBar() {
    final active = _editable;
    final c = DerminalColors.of(context);
    return Material(
      color: c.deck,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            ToolButton(
              'Show keyboard',
              Icons.keyboard,
              active ? () => _view.currentState?.requestKeyboard() : null,
            ),
            TextButton(
              onPressed: active ? () => _key(TerminalKey.escape) : null,
              child: const Text('Esc'),
            ),
            TextButton(
              onPressed: active ? () => _key(TerminalKey.tab) : null,
              child: const Text('Tab'),
            ),
            TextButton(
              onPressed: active
                  ? () => setState(() => handle.ctrl = !handle.ctrl)
                  : null,
              style: handle.ctrl && active
                  ? TextButton.styleFrom(
                      backgroundColor: c.signal.withValues(alpha: .2),
                    )
                  : null,
              child: Semantics(
                toggled: handle.ctrl && active,
                child: const Text('Ctrl'),
              ),
            ),
            ToolButton(
              'Left arrow',
              Icons.arrow_back,
              active ? () => _key(TerminalKey.arrowLeft) : null,
            ),
            ToolButton(
              'Up arrow',
              Icons.arrow_upward,
              active ? () => _key(TerminalKey.arrowUp) : null,
            ),
            ToolButton(
              'Down arrow',
              Icons.arrow_downward,
              active ? () => _key(TerminalKey.arrowDown) : null,
            ),
            ToolButton(
              'Right arrow',
              Icons.arrow_forward,
              active ? () => _key(TerminalKey.arrowRight) : null,
            ),
            ToolButton(
              'Enter',
              Icons.keyboard_return,
              active ? () => _key(TerminalKey.enter) : null,
            ),
            TextButton(
              onPressed: active
                  ? () {
                      handle.ctrl = false;
                      app.input(session.sid, '\x03');
                      setState(() {});
                    }
                  : null,
              child: const Text('Ctrl+C'),
            ),
            ToolButton('Paste', Icons.content_paste, active ? _paste : null),
          ],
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
            style: const TextStyle(fontFamily: 'JetBrains Mono', fontSize: 11),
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
    final resume = canResume(app, session.claudeSessionId, session.cwd);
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
                      ? () => resumeSession(
                          app,
                          session.claudeSessionId,
                          session.cwd,
                        )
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
    Widget terminal = TerminalView(
      _bound,
      key: _view,
      controller: handle.controller,
      focusNode: _focus,
      scrollController: _scroll,
      autofocus: compact,
      readOnly: !active,
      autoResize: active,
      hardwareKeyboardOnly: compact,
      onKeyEvent: _keyEvent,
      deleteDetection: widget.mobile,
      simulateScroll: active,
      keyboardType: TextInputType.text,
      padding: const EdgeInsets.fromLTRB(8, 5, 8, 4),
      textScaler: TextScaler.noScaling,
      textStyle: TerminalStyle(
        fontFamily: 'JetBrains Mono',
        fontSize: app.fontSize,
        height: 1.23,
      ),
      theme: c.terminal,
    );
    if (!active) {
      final child = terminal;
      terminal = LayoutBuilder(
        builder: (context, constraints) {
          final measure = TextPainter(
            text: TextSpan(
              text: 'M',
              style: TextStyle(
                fontSize: app.fontSize,
                fontFamily: 'JetBrains Mono',
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          final width = measure.width * _bound.viewWidth + 16;
          measure.dispose();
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
    if (widget.mobile) {
      terminal = Listener(
        onPointerDown: _pointerDown,
        onPointerMove: _pointerMove,
        onPointerUp: _pointerEnd,
        onPointerCancel: _pointerEnd,
        child: terminal,
      );
    }
    return Column(
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: c.deck,
            border: Border(top: BorderSide(color: active ? c.signal : c.rule)),
          ),
          child: Padding(
            padding: const EdgeInsets.only(left: 8, right: 2),
            child: LayoutBuilder(
              builder: (context, bounds) {
                final narrow = bounds.maxWidth < (widget.mobile ? 300 : 365);
                final title = Text(
                  session.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                );
                final row = Row(
                  mainAxisSize: narrow ? MainAxisSize.min : MainAxisSize.max,
                  children: [
                    if (!widget.mobile) ...[
                      if (narrow)
                        SizedBox(width: 88, child: title)
                      else
                        Expanded(child: title),
                      const SizedBox(width: 5),
                    ],
                    StatusPill(current),
                    const SizedBox(width: 7),
                    if (widget.mobile && !narrow) const Spacer(),
                    if (active)
                      Tooltip(
                        message: 'This device controls the terminal.',
                        child: Icon(Icons.keyboard, color: c.signal, size: 15),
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
                    else if (app.canWrite && session.status.isLive)
                      TextButton(
                        onPressed: () =>
                            app.request('take_control', {'sid': session.sid}),
                        child: const Text('Take control'),
                      ),
                    ListenableBuilder(
                      listenable: handle.controller,
                      builder: (context, child) => ToolButton(
                        'Copy selection',
                        Icons.copy,
                        handle.controller.selection == null ? null : _copy,
                        dense: compact,
                      ),
                    ),
                    if (!widget.mobile)
                      ToolButton(
                        'Paste',
                        Icons.content_paste,
                        active ? _paste : null,
                        dense: compact,
                      ),
                    if (widget.mobile)
                      ToolButton(
                        'Compose text',
                        Icons.edit_note,
                        active ? _composer : null,
                      ),
                    ...widget.actions,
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
        if (session.status.hasExitResult) _exitSummary(context, c),
        if (widget.search) _searchBar(),
        if (rejected != null || unconfirmed > 0)
          Material(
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
        Expanded(child: terminal),
        if (widget.mobile && active) _keyBar(),
      ],
    );
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _bound.removeListener(_restore);
    _clearHighlight();
    _scroll.dispose();
    _focus.dispose();
    _query.dispose();
    _searchFocus.dispose();
    super.dispose();
  }
}
