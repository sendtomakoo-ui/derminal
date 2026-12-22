import 'dart:async';

import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import 'motion.dart';
import 'terminal_keyboard_settings.dart';
import 'terminal_keys.dart';
import 'theme.dart';

/// Keep Material's drag gestures, dismissal checks, focus and barrier. Only
/// a partial drag release changes how the route reaches its endpoint.
Future<void> showComposeSheet(
  BuildContext context,
  WidgetBuilder builder,
) async {
  final navigator = Navigator.of(context);
  final instant = Motion.fromKeyboard || Motion.reduced(context);
  final controller = instant ? null : _ComposeController(navigator);
  final route = ModalBottomSheetRoute<void>(
    isScrollControlled: true,
    useSafeArea: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    capturedThemes: InheritedTheme.capture(
      from: context,
      to: navigator.context,
    ),
    transitionAnimationController: controller,
    sheetAnimationStyle: instant
        ? AnimationStyle.noAnimation
        : Motion.sheetStyle,
    builder: builder,
  );
  await navigator.push(route);
  // The pop result arrives before the route has finished reversing.
  await route.completed;
  controller?.dispose();
}

class _ComposeController extends AnimationController {
  _ComposeController(TickerProvider vsync)
    : super(vsync: vsync, duration: Motion.page);

  @override
  TickerFuture forward({double? from}) => from == null && value > 0 && value < 1
      ? animateWith(
          SpringSimulation(Motion.sheetSpring, value, 1, 0, snapToEnd: true),
        )
      : super.forward(from: from);

  @override
  TickerFuture reverse({double? from}) {
    if (Motion.fromKeyboard) return animateBack(0, duration: Duration.zero);
    return from == null && value > 0 && value < 1
        ? animateBackWith(
            SpringSimulation(Motion.sheetSpring, value, 0, 0, snapToEnd: true),
          )
        : super.reverse(from: from);
  }
}

/// Both bars occupy the overlay, never the terminal's layout.
class PhoneBar extends StatelessWidget {
  const PhoneBar({super.key, this.fromTop = false, this.child});
  final bool fromTop;
  final Widget? child;

  @override
  Widget build(BuildContext context) => ClipRect(
    child: AnimatedSwitcher(
      duration: Motion.panel,
      layoutBuilder: (current, previous) => Stack(
        alignment: fromTop ? Alignment.topCenter : Alignment.bottomCenter,
        children: [
          for (final old in previous)
            ExcludeFocus(
              child: ExcludeSemantics(child: IgnorePointer(child: old)),
            ),
          ?current,
        ],
      ),
      transitionBuilder: fromTop ? _down : _up,
      child: child,
    ),
  );

  static Widget _up(Widget child, Animation<double> animation) =>
      _slide(child, animation, 1);

  static Widget _down(Widget child, Animation<double> animation) =>
      _slide(child, animation, -1);

  static Widget _slide(
    Widget child,
    Animation<double> animation,
    double edge,
  ) => Builder(
    builder: (context) => Motion.reduced(context)
        ? FadeTransition(
            opacity: animation.drive(CurveTween(curve: Curves.ease)),
            child: child,
          )
        : SlideTransition(
            position: animation.drive(
              Tween(
                begin: Offset(0, edge),
                end: Offset.zero,
              ).chain(CurveTween(curve: Motion.drawer)),
            ),
            child: child,
          ),
  );
}

enum _Slot { viewport, deck }

// The keyboard paints over the viewport until it settles. The delegate never
// sees intermediate positions, so only the final grid can reach the host.
class _DeckLayout extends MultiChildLayoutDelegate {
  _DeckLayout(this.open);
  final bool open;

  @override
  void performLayout(Size size) {
    final keyboard = layoutChild(
      _Slot.deck,
      BoxConstraints(
        minWidth: size.width,
        maxWidth: size.width,
        maxHeight: (size.height * .59).clamp(
          kMinInteractiveDimension,
          size.height,
        ),
      ),
    );
    final top = size.height - keyboard.height;
    positionChild(_Slot.deck, Offset(0, top));
    layoutChild(
      _Slot.viewport,
      BoxConstraints.tightFor(
        width: size.width,
        height: open ? top : size.height - kMinInteractiveDimension,
      ),
    );
    positionChild(_Slot.viewport, Offset.zero);
  }

  @override
  bool shouldRelayout(_DeckLayout oldDelegate) => oldDelegate.open != open;
}

class TerminalKeyboard extends StatefulWidget {
  const TerminalKeyboard({
    super.key,
    required this.terminal,
    required this.viewport,
    required this.sessionFocus,
    required this.systemKeyboardVisible,
    required this.send,
    required this.onClipboardKey,
    required this.onSystemKeyboard,
    required this.onPaste,
  });

  final Terminal terminal;
  final Widget viewport;
  final FocusNode sessionFocus;
  final bool systemKeyboardVisible;
  final bool Function(String) send;
  final bool Function(VtKey, Set<VtModifier>) onClipboardKey;
  final VoidCallback onSystemKeyboard;
  final VoidCallback onPaste;

  @override
  State<TerminalKeyboard> createState() => _TerminalKeyboardState();
}

class _TerminalKeyboardState extends State<TerminalKeyboard>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  bool _committed = true;
  bool _instantLayer = false;
  late final _slide =
      AnimationController(vsync: this, value: 1, duration: Motion.panel)
        ..addStatusListener((status) {
          if (status.isCompleted || status.isDismissed) {
            setState(() => _committed = status.isCompleted);
          }
        });

  void _toggleDeck() {
    setState(() {
      _shown = !_shown;
      if (!_shown) _clear();
      if (Motion.fromKeyboard || widget.systemKeyboardVisible) {
        _slide.value = _shown ? 1 : 0;
      } else if (_shown) {
        _slide.forward();
      } else {
        _slide.reverse();
      }
    });
  }

  KeyboardPreferences _prefs = const KeyboardPreferences();
  final _armed = <VtModifier>{};
  final _locked = <VtModifier>{};
  KeyboardLayer _layer = KeyboardLayer.letters;
  bool _capsLock = false;
  bool _shown = true;
  bool _expanded = false;
  bool _loaded = false;
  int? _repeatPointer;
  Timer? _repeat;

  bool get _full => _expanded || _prefs.preset == KeyboardPreset.fullPc;
  bool get _showKeys => _shown && !widget.systemKeyboardVisible;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.sessionFocus.addListener(_onFocus);
    unawaited(_load());
  }

  Future<void> _load() async {
    final prefs = await KeyboardPreferences.load();
    if (!mounted) return;
    setState(() {
      _prefs = prefs;
      _loaded = true;
    });
  }

  @override
  void didUpdateWidget(covariant TerminalKeyboard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sessionFocus != widget.sessionFocus) {
      oldWidget.sessionFocus.removeListener(_onFocus);
      widget.sessionFocus.addListener(_onFocus);
      _clear();
    }
    if (widget.systemKeyboardVisible && !oldWidget.systemKeyboardVisible) {
      _clear();
      _slide.value = _shown ? 1 : 0;
    }
  }

  void _onFocus() {
    if (!widget.sessionFocus.hasFocus) _release();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _release();
  }

  void _stopRepeat() {
    _repeatPointer = null;
    _repeat?.cancel();
    _repeat = null;
  }

  void _clear() {
    _stopRepeat();
    _armed.clear();
    _locked.clear();
    _capsLock = false;
  }

  void _release() {
    if (_armed.isNotEmpty || _locked.isNotEmpty || _capsLock) {
      setState(_clear);
    } else {
      _stopRepeat();
    }
  }

  void _toggle(VtModifier modifier, {bool lock = false}) {
    setState(() {
      if (_locked.remove(modifier)) return;
      final wasArmed = _armed.remove(modifier);
      if (lock || _prefs.sticky) {
        _locked.add(modifier);
      } else if (!wasArmed) {
        _armed.add(modifier);
      }
    });
  }

  String? _press(KeyboardBinding binding) {
    if (!_showKeys) return null;
    final key = binding.target;
    if (binding.custom == null) {
      if (key.modifier case final VtModifier modifier) {
        _toggle(modifier);
        return null;
      }
      if (key == VtKey.capsLock) {
        setState(() => _capsLock = !_capsLock);
        return null;
      }
    }
    final modifiers = {..._armed, ..._locked};
    if (binding.custom == null && widget.onClipboardKey(key, modifiers)) {
      if (_armed.isNotEmpty) setState(_armed.clear);
      return null;
    }
    final data =
        binding.custom ??
        encodeVtKey(
          key,
          modifiers: modifiers,
          capsLock: _capsLock,
          applicationCursor: widget.terminal.cursorKeysMode,
          applicationKeypad: widget.terminal.appKeypadMode,
          backspaceIsBs: _prefs.backspaceIsBs,
        );
    if (data == null || !widget.send(data)) return null;
    if (_armed.isNotEmpty) setState(_armed.clear);
    return data;
  }

  void _hold(KeyboardBinding binding) {
    final data = _press(binding);
    if (data == null || _repeatPointer == null) return;
    // Repeats are part of the same press, including its one-shot modifiers.
    _repeat?.cancel();
    _repeat = Timer.periodic(const Duration(milliseconds: 75), (_) {
      if (!_showKeys || !widget.send(data)) _stopRepeat();
    });
  }

  Future<void> _settings() async {
    _release();
    final prefs = await Navigator.of(context).push<KeyboardPreferences>(
      EditorPageRoute(
        builder: (_) => KeyboardSettingsScreen(preferences: _prefs),
      ),
    );
    if (!mounted || prefs == null) return;
    setState(() {
      if (_prefs.preset != prefs.preset) {
        _expanded = false;
        _layer = KeyboardLayer.letters;
      }
      _prefs = prefs;
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = DerminalColors.of(context);
    final status = [
      for (final modifier in VtModifier.values)
        if (_locked.contains(modifier))
          '${modifier.label}: locked'
        else if (_armed.contains(modifier))
          '${modifier.label}: one-shot',
      if (_capsLock) 'Caps Lock: on',
    ];
    final reduced = Motion.reduced(context);
    final deck = Material(
      color: colors.deck,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _scrollRow([
            _button(
              _shown ? 'Hide terminal keyboard' : 'Show terminal keyboard',
              icon: _shown ? Icons.keyboard_hide : Icons.keyboard_alt_outlined,
              onPressed: _toggleDeck,
            ),
            _button(
              'Paste',
              icon: Icons.content_paste,
              onPressed: widget.onPaste,
            ),
            if (_showKeys && _prefs.preset == KeyboardPreset.terminal)
              _button(
                _expanded
                    ? 'Collapse terminal keyboard'
                    : 'Expand terminal keyboard',
                icon: _expanded ? Icons.expand_more : Icons.expand_less,
                onPressed: () => setState(() {
                  _stopRepeat();
                  _expanded = !_expanded;
                }),
              ),
            _button(
              'Terminal keyboard settings',
              icon: Icons.settings,
              onPressed: _loaded ? _settings : null,
            ),
            _button(
              'Show Android keyboard',
              icon: Icons.keyboard,
              onPressed: widget.onSystemKeyboard,
            ),
            if (_showKeys)
              _button(
                'Lock armed modifiers',
                icon: Icons.lock_outline,
                hint: 'Locks one-shot modifiers until you tap the modifier again.',
                onPressed: _armed.isEmpty
                    ? null
                    : () => setState(() {
                        _locked.addAll(_armed);
                        _armed.clear();
                      }),
              ),
          ]),
          if (!widget.systemKeyboardVisible && (_shown || _committed))
            Flexible(
              child: FadeTransition(
                opacity: reduced ? _slide : kAlwaysCompleteAnimation,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            status.isEmpty
                                ? 'Modifiers off'
                                : status.join(' · '),
                          ),
                        ),
                      ),
                      if (_full) ...[
                        _scrollRow([
                          for (final layer in KeyboardLayer.values.skip(2))
                            _button(
                              layer.label,
                              toggled: _layer == layer,
                              onPressed: () => setState(() {
                                _stopRepeat();
                                _instantLayer = Motion.fromKeyboard;
                                _layer = layer;
                              }),
                            ),
                        ]),
                        _scrollRow(
                          _prefs
                              .keys(KeyboardLayer.modifiers)
                              .map(_key)
                              .toList(),
                        ),
                        AnimatedSwitcher(
                          duration: _instantLayer ? Duration.zero : Motion.fade,
                          switchInCurve: Curves.ease,
                          switchOutCurve: Curves.ease,
                          transitionBuilder: (child, animation) =>
                              FadeTransition(
                                opacity: animation,
                                alwaysIncludeSemantics: true,
                                child: child,
                              ),
                          layoutBuilder: (current, previous) => Stack(
                            children: [
                              for (final old in previous)
                                Positioned.fill(
                                  child: ExcludeFocus(
                                    child: ExcludeSemantics(
                                      child: IgnorePointer(
                                        child: SingleChildScrollView(
                                          child: old,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ?current,
                            ],
                          ),
                          child: KeyedSubtree(
                            key: ValueKey(_layer),
                            child: _layerRows(_prefs.keys(_layer)),
                          ),
                        ),
                      ] else
                        _scrollRow(
                          _prefs.keys(KeyboardLayer.core).map(_key).toList(),
                        ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    return ClipRect(
      child: CustomMultiChildLayout(
        delegate: _DeckLayout(_committed && !widget.systemKeyboardVisible),
        children: [
          LayoutId(id: _Slot.viewport, child: widget.viewport),
          LayoutId(
            id: _Slot.deck,
            child: AnimatedBuilder(
              animation: _slide,
              child: deck,
              builder: (context, child) {
                final offset = reduced
                    ? 0.0
                    : 1 - Motion.drawer.transform(_slide.value);
                // The toolbar stays reachable even when the keys are hidden.
                return FractionalTranslation(
                  translation: Offset(0, offset),
                  child: Transform.translate(
                    offset: Offset(0, -offset * kMinInteractiveDimension),
                    child: child,
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _layerRows(List<KeyboardBinding> keys) => LayoutBuilder(
    builder: (context, bounds) {
      final layout = DerminalTheme.of(context).layout;
      final gap = layout.keyboardRowLayout == KeyboardRowLayout.standard
          ? layout.spacing / 3
          : 0;
      final gutter = layout.keyboardRowLayout == KeyboardRowLayout.split
          ? layout.spacing
          : 0;
      final width = ((bounds.maxWidth - gutter) / (_prefs.keySize + gap))
          .floor()
          .clamp(1, keys.isEmpty ? 1 : keys.length);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < keys.length; i += width)
            _scrollRow([
              for (var j = i; j < i + width && j < keys.length; j++)
                _key(keys[j]),
            ]),
        ],
      );
    },
  );

  Widget _scrollRow(List<Widget> children) {
    final layout = DerminalTheme.of(context).layout;
    final split = layout.keyboardRowLayout == KeyboardRowLayout.split;
    final compact = layout.keyboardRowLayout == KeyboardRowLayout.compact;
    return FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: LayoutBuilder(
        builder: (_, bounds) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: bounds.maxWidth),
            child: Row(
              mainAxisAlignment: split
                  ? MainAxisAlignment.spaceBetween
                  : MainAxisAlignment.start,
              children: split
                  ? [
                      Row(
                        children: children.sublist(
                          0,
                          (children.length + 1) ~/ 2,
                        ),
                      ),
                      SizedBox(width: layout.spacing),
                      Row(
                        children: children.sublist((children.length + 1) ~/ 2),
                      ),
                    ]
                  : [
                      for (final child in children)
                        if (compact)
                          child
                        else
                          Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: layout.spacing / 6,
                            ),
                            child: child,
                          ),
                    ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _key(KeyboardBinding binding) {
    final key = binding.target;
    final modifier = binding.custom == null ? key.modifier : null;
    final caps = binding.custom == null && key == VtKey.capsLock;
    final enabled = binding.custom != null || !key.isUnsupported;
    final repeatable = binding.custom == null && key.repeats;
    final repeat = _prefs.repeat && repeatable;
    final value = modifier == null
        ? (caps ? (_capsLock ? 'On' : 'Off') : null)
        : _locked.contains(modifier)
        ? 'Locked'
        : _armed.contains(modifier)
        ? 'One-shot'
        : 'Off';
    final shifted =
        _armed.contains(VtModifier.shift) || _locked.contains(VtModifier.shift);
    final label = binding.key.isLetter && shifted != _capsLock
        ? binding.key.label.toUpperCase()
        : binding.key.label;
    final hint = !enabled
        ? 'Unavailable in a terminal. Remap this key in keyboard settings.'
        : binding.custom != null
        ? 'Sends custom text.'
        : binding.mapped != null
        ? 'Mapped to ${key.spokenName}.'
        : modifier == VtModifier.meta
        ? 'Use with navigation or function keys. On its own, Meta sends nothing.'
        : null;
    final signal = DerminalColors.of(context).signal;
    final indicator = switch (value) {
      'One-shot' => Border.all(color: signal, width: 2),
      'Locked' || 'On' => Border(bottom: BorderSide(color: signal, width: 3)),
      _ => null,
    };
    final button = SizedBox.square(
      dimension: _prefs.keySize.toDouble(),
      child: DecoratedBox(
        key: ValueKey('${binding.key.spokenName} indicator'),
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(border: indicator),
        child: _button(
          binding.key.spokenName,
          label: label,
          icon: switch (binding.key) {
            VtKey.up => Icons.arrow_upward,
            VtKey.down => Icons.arrow_downward,
            VtKey.left => Icons.arrow_back,
            VtKey.right => Icons.arrow_forward,
            _ => null,
          },
          hint: hint,
          value: value,
          toggled: value == null ? null : value != 'Off',
          // Keep the tooltip's touch gesture from taking over a held key.
          tooltipTriggerMode: repeatable ? TooltipTriggerMode.manual : null,
          onPressed: enabled ? () => _press(binding) : null,
          onLongPress: modifier != null
              ? () => _toggle(modifier, lock: true)
              : repeat
              ? () => _hold(binding)
              : null,
        ),
      ),
    );
    if (!repeat) return button;
    return Listener(
      onPointerDown: (event) => _repeatPointer = event.pointer,
      onPointerUp: (event) {
        if (_repeatPointer == event.pointer) _stopRepeat();
      },
      onPointerCancel: (event) {
        if (_repeatPointer == event.pointer) _stopRepeat();
      },
      child: button,
    );
  }

  Widget _button(
    String name, {
    String? label,
    IconData? icon,
    String? hint,
    String? value,
    bool? toggled,
    TooltipTriggerMode? tooltipTriggerMode,
    VoidCallback? onPressed,
    VoidCallback? onLongPress,
  }) => Tooltip(
    message: onPressed == null && hint != null ? '$name. $hint' : name,
    excludeFromSemantics: true,
    triggerMode: tooltipTriggerMode,
    child: MergeSemantics(
      child: Semantics(
        label: name,
        value: value,
        hint: hint,
        toggled: toggled,
        child: TextButton(
          onPressed: onPressed,
          onLongPress: onLongPress,
          style: TextButton.styleFrom(
            minimumSize: const Size(48, 48),
            splashFactory: NoSplash.splashFactory,
            animationDuration: Duration.zero,
            foregroundBuilder: (_, _, child) => child!,
            backgroundBuilder: (_, _, child) => child!,
            visualDensity: VisualDensity.standard,
            tapTargetSize: MaterialTapTargetSize.padded,
            padding: EdgeInsets.symmetric(horizontal: label != null ? 3 : 8),
            backgroundColor: toggled == true
                ? DerminalColors.of(context).signal.withValues(alpha: .2)
                : null,
          ),
          child: ExcludeSemantics(
            child: icon != null
                ? Icon(icon, size: 20)
                : FittedBox(fit: BoxFit.scaleDown, child: Text(label ?? name)),
          ),
        ),
      ),
    ),
  );

  @override
  void dispose() {
    widget.sessionFocus.removeListener(_onFocus);
    _slide.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _stopRepeat();
    super.dispose();
  }
}
