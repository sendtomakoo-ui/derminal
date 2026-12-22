import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import 'motion.dart';
import 'theme.dart';

class MiddleScroll extends StatefulWidget {
  const MiddleScroll({super.key, required this.child});

  final Widget child;

  @override
  State<MiddleScroll> createState() => _MiddleScrollState();
}

class _MiddleScrollState extends State<MiddleScroll>
    with WidgetsBindingObserver {
  static const _deadZone = 10.0;
  final _consume = EagerGestureRecognizer();
  late final _ticker = Ticker(_tick);
  ScrollableState? _target;
  late PointerDownEvent _press;
  Offset _marker = Offset.zero;
  bool _instant = false;
  bool _sticky = false;
  bool _moved = false;
  double _speed = 0;
  Duration _lastTick = Duration.zero;

  double _pendingPixels = 0;

  bool _canScroll(ScrollableState state) {
    final position = state.position;
    if (position.axis != Axis.vertical || !position.hasContentDimensions) {
      return false;
    }
    if (position.minScrollExtent.isFinite &&
        position.maxScrollExtent > position.minScrollExtent) {
      return position.physics.shouldAcceptUserOffset(position);
    }
    final view = state.context.findAncestorStateOfType<TerminalViewState>();
    if (view == null || view.widget.readOnly) return false;
    final terminal = view.widget.terminal;
    // xterm wraps its local scrollback in an infinite wheel-to-input adapter
    // only on the alternate screen. Never target the empty inner view there.
    if (terminal.isUsingAltBuffer) {
      return !position.minScrollExtent.isFinite;
    }
    return terminal.mouseMode.reportScroll && terminal.buffer.scrollBack == 0;
  }

  ScrollableState? _scrollableAt(PointerEvent event) {
    final hits = HitTestResult();
    WidgetsBinding.instance.hitTestInView(hits, event.position, event.viewId);
    // Render objects don't expose their elements in release builds. Follow only
    // the hit branches, keeping the innermost scrollable at the press point.
    final path = <RenderObject>{};
    for (final entry in hits.path) {
      if (entry.target case final RenderObject hit) {
        RenderObject? node = hit;
        while (node != null && path.add(node)) {
          node = node.parent;
        }
      }
    }
    ScrollableState? target;
    void visit(Element element) {
      if (!path.contains(element.renderObject)) return;
      if (element case StatefulElement(state: final ScrollableState state)) {
        if (_canScroll(state)) target = state;
      }
      element.visitChildElements(visit);
    }

    context.visitChildElements(visit);
    return target;
  }

  // On the primary screen xterm has no wheel adapter. Only report scrolling
  // when the app requested it and there is no local history, even at an edge.
  TerminalViewState? _trackingView(ScrollableState state) {
    if (state.position.maxScrollExtent != state.position.minScrollExtent) {
      return null;
    }
    return state.context.findAncestorStateOfType<TerminalViewState>();
  }

  void _report(TerminalViewState view, Offset point, double dy) {
    final render = view.renderTerminal;
    render.mouseEvent(
      dy < 0 ? TerminalMouseButton.wheelUp : TerminalMouseButton.wheelDown,
      TerminalMouseButtonState.down,
      render.globalToLocal(point),
    );
  }

  void _wheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent ||
        event.kind != PointerDeviceKind.mouse ||
        event.scrollDelta.dy == 0) {
      return;
    }
    // Give nested scrollables (including xterm's alternate screen) first dibs.
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      final target = _scrollableAt(event);
      final view = target == null ? null : _trackingView(target);
      if (view != null) _report(view, event.position, event.scrollDelta.dy);
      event.respond(allowPlatformDefault: view == null);
    });
  }

  void _down(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.mouse) return;
    if (_target != null) {
      _consume.addPointer(event);
      _stop();
      return;
    }
    if (event.buttons != kMiddleMouseButton) return;
    _target = _scrollableAt(event);
    if (_target == null) return;
    // Win the tap before xterm can interpret it as a secondary click.
    _consume.addPointer(event);
    _press = event;
    setState(() {
      _instant = false;
      _marker = event.localPosition;
    });
    _pendingPixels = 0;
    _sticky = _moved = false;
    FocusManager.instance.addEarlyKeyEventHandler(_key);
    WidgetsBinding.instance.addObserver(this);
  }

  void _move(PointerEvent event) {
    if (_target == null ||
        event.kind != PointerDeviceKind.mouse ||
        event.device != _press.device) {
      return;
    }
    if (!_sticky && event.buttons & kMiddleMouseButton == 0) return _stop();
    final delta = event.position - _press.position;
    if (delta.distance > _deadZone) _moved = true;
    if (delta.dy.abs() <= _deadZone) {
      _ticker.stop();
      return;
    }
    _speed = ((delta.dy - delta.dy.sign * _deadZone) * 8).clamp(
      -2400.0,
      2400.0,
    );
    if (!_ticker.isActive) {
      _lastTick = Duration.zero;
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final target = _target;
    if (target == null || !target.mounted || !_canScroll(target)) {
      return _stop();
    }
    final seconds =
        (elapsed - _lastTick).inMicroseconds / Duration.microsecondsPerSecond;
    _lastTick = elapsed;
    if (seconds == 0) return;
    // Don't replay a delayed frame as a burst of terminal wheel reports.
    final dy = _speed * seconds.clamp(0.0, .05);
    final view = _trackingView(target);
    if (view != null) {
      final height = view.renderTerminal.lineHeight;
      _pendingPixels += dy;
      final lines = _pendingPixels ~/ height;
      _pendingPixels -= lines * height;
      for (var i = 0; i < lines.abs(); i++) {
        _report(view, _press.position, dy);
      }
      return;
    }
    final position = target.position;
    final before = position.pixels;
    position.pointerScroll(
      position.axisDirection == AxisDirection.up ? -dy : dy,
    );
    if (position.pixels == before) _ticker.stop();
  }

  void _end(PointerEvent event) {
    if (_target == null || event.pointer != _press.pointer) return;
    if (event is PointerUpEvent &&
        !_moved &&
        event.timeStamp - _press.timeStamp < kDoubleTapTimeout) {
      _sticky = true;
    } else {
      _stop();
    }
  }

  KeyEventResult _key(KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    _instant = true;
    _stop();
    return KeyEventResult.handled;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _stop();
  }

  void _stop() {
    if (_target != null) setState(() => _target = null);
    _ticker.stop();
    FocusManager.instance.removeEarlyKeyEventHandler(_key);
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: _down,
    onPointerSignal: _wheel,
    onPointerMove: _move,
    onPointerHover: _move,
    onPointerUp: _end,
    onPointerCancel: _end,
    child: Stack(
      fit: StackFit.passthrough,
      children: [
        widget.child,
        Positioned(
          left: _marker.dx - 14,
          top: _marker.dy - 14,
          child: IgnorePointer(
            child: AnimatedOpacity(
              duration: _instant ? Duration.zero : Motion.hover,
              opacity: _target == null ? 0 : 1,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: DerminalTheme.of(context).deck,
                  shape: BoxShape.circle,
                  border: Border.all(color: DerminalTheme.of(context).signal),
                ),
                child: Icon(
                  Icons.unfold_more,
                  size: 28,
                  color: DerminalTheme.of(context).paper,
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );

  @override
  void dispose() {
    _target = null;
    _stop();
    _ticker.dispose();
    _consume.dispose();
    super.dispose();
  }
}
