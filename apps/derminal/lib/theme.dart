import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import 'app_state.dart';
import 'motion.dart';
import 'protocol.dart';
import 'theme_spec.dart';

export 'theme_spec.dart';

// Preserve the color vocabulary used by the workspace and terminal widgets.
typedef DerminalColors = DerminalTheme;

class DerminalTheme extends ThemeExtension<DerminalTheme> {
  const DerminalTheme(this.spec, {this.desktop = false});
  final ThemeSpec spec;
  final bool desktop;
  static final night = DerminalTheme(ThemeSpec.dark);
  static final day = DerminalTheme(ThemeSpec.light);

  static DerminalTheme of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<DerminalTheme>() ??
        (theme.brightness == Brightness.dark ? night : day);
  }

  @override
  DerminalTheme copyWith({ThemeSpec? spec, bool? desktop}) =>
      DerminalTheme(spec ?? this.spec, desktop: desktop ?? this.desktop);

  @override
  DerminalTheme lerp(DerminalTheme? other, double t) =>
      other == null || t < .5 ? this : other;

  LayoutSpec get layout => spec.layout;
  double get radius => spec.cornerRadius;
  // Square and near-square panes use hairlines instead of inset cards.
  double get paneGutter => radius <= 2 ? 0 : 6;
  bool get dark => spec.isDark;
  Color get ink => spec.background;
  Color get deck => spec.surface;
  Color get rule => spec.border;
  Color get paper => spec.onBackground;
  Color get muted => spec.onSurfaceVariant;
  Color get signal => spec.primary;
  Color get good => spec.success;
  Color get caution => spec.warning;
  Color get bad => spec.error;

  TerminalStyle get terminalStyle => TerminalStyle(
    fontFamily: spec.fontFamily == 'System'
        ? (desktop ? 'Cascadia Mono' : 'monospace')
        : spec.fontFamily,
    fontFamilyFallback: [
      if (desktop) 'Consolas',
      'monospace',
      'JetBrains Mono',
    ],
    fontSize: spec.fontSize,
    height: 1.23,
  );

  TerminalTheme get terminal => TerminalTheme(
    cursor: spec.cursor,
    selection: spec.selection,
    foreground: spec.foreground,
    background: spec.terminalBackground,
    black: spec.ansi[0],
    red: spec.ansi[1],
    green: spec.ansi[2],
    yellow: spec.ansi[3],
    blue: spec.ansi[4],
    magenta: spec.ansi[5],
    cyan: spec.ansi[6],
    white: spec.ansi[7],
    brightBlack: spec.ansi[8],
    brightRed: spec.ansi[9],
    brightGreen: spec.ansi[10],
    brightYellow: spec.ansi[11],
    brightBlue: spec.ansi[12],
    brightMagenta: spec.ansi[13],
    brightCyan: spec.ansi[14],
    brightWhite: spec.ansi[15],
    searchHitBackground: caution.withValues(alpha: .24),
    searchHitBackgroundCurrent: signal,
    searchHitForeground: spec.onPrimary,
  );
}

ThemeData derminalTheme({
  ThemeSpec? spec,
  bool dark = true,
  bool desktop = false,
}) {
  final s = spec ?? (dark ? ThemeSpec.dark : ThemeSpec.light);
  final c = DerminalTheme(s, desktop: desktop);
  final brightness = s.isDark ? Brightness.dark : Brightness.light;
  final selected = Color.alphaBlend(
    s.primary.withValues(alpha: .15),
    s.surface,
  );
  final scheme =
      ColorScheme.fromSeed(
        seedColor: s.primary,
        brightness: brightness,
      ).copyWith(
        primary: s.primary,
        onPrimary: s.onPrimary,
        primaryContainer: selected,
        onPrimaryContainer: s.onSurface,
        secondary: s.primary,
        onSecondary: s.onPrimary,
        secondaryContainer: selected,
        onSecondaryContainer: s.onSurface,
        tertiary: s.success,
        onTertiary: s.onSuccess,
        surface: s.background,
        onSurface: s.onSurface,
        onSurfaceVariant: s.onSurfaceVariant,
        surfaceContainerLowest: s.background,
        surfaceContainerLow: s.surface,
        surfaceContainer: s.surface,
        surfaceContainerHigh: s.surfaceVariant,
        surfaceContainerHighest: s.surfaceVariant,
        surfaceTint: Colors.transparent,
        outline: s.border,
        outlineVariant: s.border,
        error: s.error,
        onError: s.onError,
        errorContainer: Color.alphaBlend(
          s.error.withValues(alpha: .15),
          s.surface,
        ),
        onErrorContainer: s.onSurface,
        inverseSurface: s.onSurface,
        onInverseSurface: s.surface,
        inversePrimary: s.onPrimary,
      );
  final radius = BorderRadius.circular(s.cornerRadius);
  final shape = RoundedRectangleBorder(borderRadius: radius);
  final outlined = shape.copyWith(side: BorderSide(color: s.border));
  final border = OutlineInputBorder(
    borderSide: BorderSide(color: s.border),
    borderRadius: radius,
  );
  final shadow = Colors.black.withValues(alpha: .25);
  final menu = MenuStyle(
    elevation: const WidgetStatePropertyAll(6),
    shadowColor: WidgetStatePropertyAll(shadow),
    backgroundColor: WidgetStatePropertyAll(s.surface),
    surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
    shape: WidgetStatePropertyAll(outlined),
  );
  final density = switch (s.layout.density) {
    LayoutDensity.compact => VisualDensity.compact,
    LayoutDensity.comfortable =>
      desktop ? VisualDensity.comfortable : VisualDensity.standard,
    LayoutDensity.spacious => const VisualDensity(horizontal: 1, vertical: 1),
  };
  return ThemeData(
    useMaterial3: true,
    extensions: [c],
    colorScheme: scheme,
    fontFamily: desktop ? 'Segoe UI' : null,
    scaffoldBackgroundColor: s.background,
    canvasColor: s.surface,
    dividerColor: s.border,
    visualDensity: density,
    appBarTheme: AppBarThemeData(
      backgroundColor: s.surface,
      foregroundColor: s.onSurface,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: TextStyle(
        fontFamily: desktop ? 'Segoe UI' : 'Roboto',
        color: s.onSurface,
        fontSize: 17,
        fontWeight: FontWeight.w600,
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: s.surface,
      indicatorColor: selected,
      labelTextStyle: WidgetStatePropertyAll(
        TextStyle(color: s.onSurface, fontSize: 12),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: s.surface,
      indicatorColor: selected,
    ),
    drawerTheme: DrawerThemeData(backgroundColor: s.surface),
    navigationDrawerTheme: NavigationDrawerThemeData(
      backgroundColor: s.surface,
      indicatorColor: selected,
    ),
    bottomNavigationBarTheme: BottomNavigationBarThemeData(
      backgroundColor: s.surface,
      selectedItemColor: s.primary,
      unselectedItemColor: s.onSurfaceVariant,
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: s.primary,
      unselectedLabelColor: s.onSurfaceVariant,
      indicatorColor: s.primary,
    ),
    cardTheme: CardThemeData(color: s.surface, shape: outlined, elevation: 0),
    menuTheme: MenuThemeData(style: menu),
    menuBarTheme: MenuBarThemeData(style: menu),
    dropdownMenuTheme: DropdownMenuThemeData(menuStyle: menu),
    popupMenuTheme: PopupMenuThemeData(
      elevation: 6,
      shadowColor: shadow,
      color: s.surface,
      shape: outlined,
      surfaceTintColor: Colors.transparent,
    ),
    dialogTheme: DialogThemeData(
      elevation: 6,
      shadowColor: shadow,
      backgroundColor: s.surface,
      surfaceTintColor: Colors.transparent,
      shape: outlined,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: s.surface,
      modalBackgroundColor: s.surface,
      surfaceTintColor: Colors.transparent,
      dragHandleColor: s.onSurfaceVariant,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(s.cornerRadius),
        ),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: s.surfaceVariant,
      contentTextStyle: TextStyle(color: s.onSurfaceVariant),
      actionTextColor: s.primary,
      closeIconColor: s.onSurfaceVariant,
      shape: outlined,
      behavior: SnackBarBehavior.floating,
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 475),
      decoration: BoxDecoration(
        color: s.surfaceVariant,
        border: Border.all(color: s.border),
        borderRadius: radius,
      ),
      textStyle: TextStyle(color: s.onSurfaceVariant, fontSize: 13),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: s.surfaceVariant,
      selectedColor: selected,
      shape: shape,
      labelStyle: TextStyle(color: s.onSurfaceVariant),
      side: BorderSide(color: s.border),
      checkmarkColor: s.primary,
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.dragged) ||
                states.contains(WidgetState.hovered)
            ? s.primary
            : s.onSurfaceVariant.withValues(alpha: .55),
      ),
      trackColor: WidgetStatePropertyAll(s.surface),
      radius: Radius.circular(s.cornerRadius),
    ),
    iconButtonTheme: const IconButtonThemeData(
      style: ButtonStyle(backgroundBuilder: _pressFeedback),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: shape,
        backgroundBuilder: _pressFeedback,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: shape,
        backgroundBuilder: _pressFeedback,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: shape,
        backgroundBuilder: _pressFeedback,
      ),
    ),
    dividerTheme: DividerThemeData(color: s.border, thickness: 1, space: 1),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: s.background,
      isDense: true,
      border: border,
      enabledBorder: border,
      focusedBorder: border.copyWith(borderSide: BorderSide(color: s.primary)),
      errorBorder: border.copyWith(borderSide: BorderSide(color: s.error)),
      contentPadding: EdgeInsets.symmetric(
        horizontal: 12,
        vertical: s.layout.spacing,
      ),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: s.primary,
      selectionColor: s.primary.withValues(alpha: .28),
      selectionHandleColor: s.primary,
    ),
  );
}

// Scale the foreground only: the native ink, semantics and hit box stay put.
Widget _pressFeedback(
  BuildContext context,
  Set<WidgetState> states,
  Widget? child,
) =>
    _PressFeedback(pressed: states.contains(WidgetState.pressed), child: child);

class _PressFeedback extends StatefulWidget {
  const _PressFeedback({required this.pressed, required this.child});
  final bool pressed;
  final Widget? child;

  @override
  State<_PressFeedback> createState() => _PressFeedbackState();
}

class _PressFeedbackState extends State<_PressFeedback> {
  // Material also synthesizes a pressed state for Enter and Space. Only a
  // real pointer should shrink the content. Material drives the rebuilds.
  bool _pointer = false;

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (_) => _pointer = true,
    onPointerUp: (_) => _pointer = false,
    onPointerCancel: (_) => _pointer = false,
    child: AnimatedScale(
      scale: !Motion.reduced(context) && _pointer && widget.pressed
          ? Motion.pressScale
          : 1,
      duration: Motion.press,
      curve: Motion.out,
      child: widget.child,
    ),
  );
}

class Wordmark extends StatelessWidget {
  const Wordmark({super.key, this.compact = false});
  final bool compact;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const Mark(size: 24),
      const SizedBox(width: 7),
      Text(
        'DERMINAL',
        style: TextStyle(
          fontSize: compact ? 13 : 15,
          letterSpacing: .9,
          fontWeight: FontWeight.w700,
        ),
      ),
    ],
  );
}

class Mark extends StatelessWidget {
  const Mark({super.key, this.size = 30});
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _MarkPainter(DerminalTheme.of(context)),
    size: Size.square(size),
  );
}

class _MarkPainter extends CustomPainter {
  const _MarkPainter(this.colors);
  final DerminalTheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 108, size.height / 108);
    canvas.drawRRect(
      RRect.fromLTRBR(4, 4, 104, 104, const Radius.circular(19)),
      Paint()..color = colors.ink,
    );
    final outline = Path()
      ..moveTo(28, 31)
      ..lineTo(51, 31)
      ..cubicTo(72, 31, 82, 39, 82, 54)
      ..cubicTo(82, 69, 72, 77, 51, 77)
      ..lineTo(28, 77);
    canvas.drawPath(
      outline,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7
        ..color = colors.paper,
    );
    final prompt = Path()
      ..moveTo(30, 45)
      ..lineTo(40, 54)
      ..lineTo(30, 63)
      ..moveTo(49, 63)
      ..lineTo(61, 63);
    canvas.drawPath(
      prompt,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..color = colors.signal,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MarkPainter oldDelegate) => oldDelegate.colors != colors;
}

class ToolButton extends StatelessWidget {
  const ToolButton(
    this.label,
    this.icon,
    this.onPressed, {
    super.key,
    this.selected = false,
    this.dense = false,
  });
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool selected;
  final bool dense;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: label,
    iconSize: dense ? 17 : 21,
    style: dense
        ? IconButton.styleFrom(
            minimumSize: const Size(34, 34),
            padding: const EdgeInsets.all(6),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(
                DerminalTheme.of(context).radius,
              ),
            ),
          )
        : null,
    isSelected: selected,
    color: selected ? DerminalColors.of(context).signal : null,
    onPressed: onPressed,
    icon: Icon(icon),
  );
}

// Only mounted, visible working dots subscribe. All dots share one 12 Hz timer.
final _workingPulse = _WorkingPulse();

class _WorkingPulse extends ValueNotifier<double> with WidgetsBindingObserver {
  _WorkingPulse() : super(1);
  Timer? _timer;

  @override
  void addListener(VoidCallback listener) {
    final first = !hasListeners;
    super.addListener(listener);
    if (first) {
      WidgetsBinding.instance.addObserver(this);
      _update(WidgetsBinding.instance.lifecycleState);
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      WidgetsBinding.instance.removeObserver(this);
      _update(null);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _update(state);

  void _update(AppLifecycleState? state) {
    if (!hasListeners ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    _timer ??= Timer.periodic(const Duration(milliseconds: 83), (timer) {
      value = .4 + ((timer.tick % 16) - 8).abs() * .075;
    });
  }
}

class StatusPill extends StatelessWidget {
  const StatusPill(this.status, {super.key});
  final SessionStatus status;

  @override
  Widget build(BuildContext context) {
    final c = DerminalColors.of(context);
    final color = switch (status) {
      SessionStatus.working => c.signal,
      SessionStatus.approval || SessionStatus.waiting => c.caution,
      SessionStatus.running || SessionStatus.completed => c.good,
      SessionStatus.error => c.bad,
      _ => c.muted,
    };
    final dot = DecoratedBox(
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
    final pulse =
        status == SessionStatus.working &&
        !Motion.reduced(context) &&
        TickerMode.valuesOf(context).enabled;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: color.withValues(alpha: .35)),
        borderRadius: BorderRadius.circular(c.radius),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox.square(
              dimension: 7,
              child: pulse
                  ? ValueListenableBuilder<double>(
                      valueListenable: _workingPulse,
                      child: dot,
                      builder: (_, level, child) =>
                          Opacity(opacity: level, child: child),
                    )
                  : dot,
            ),
            const SizedBox(width: 5),
            Text(
              status.label,
              style: TextStyle(
                color: color,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class LinkReadout extends StatefulWidget {
  const LinkReadout(this.app, {super.key});
  final AppState app;

  @override
  State<LinkReadout> createState() => _LinkReadoutState();
}

class _LinkReadoutState extends State<LinkReadout> {
  Timer? _timer;

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final c = DerminalColors.of(context);
    final retryAt = app.retryAt;
    if (app.status == LinkStatus.retrying && retryAt != null) {
      _timer ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => setState(() {}),
      );
    } else {
      _timer?.cancel();
      _timer = null;
    }
    final left = retryAt?.difference(DateTime.now()).inMilliseconds ?? 0;
    final label = switch (app.status) {
      LinkStatus.loading => 'Starting DERMINAL',
      LinkStatus.unpaired => 'Not paired',
      LinkStatus.connecting => 'Connecting',
      LinkStatus.online => 'Host connected',
      LinkStatus.retrying =>
        'Retry in ${(left.clamp(0, 30000) / 1000).ceil()}s',
      LinkStatus.blocked => 'Connection refused',
      LinkStatus.stopped => 'Host stopped',
    };
    return Tooltip(
      message: app.statusDetail ?? label,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            app.online ? Icons.link : Icons.link_off,
            size: 15,
            color: app.online ? c.good : c.muted,
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: c.muted),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

class EmptyWorkspace extends StatelessWidget {
  const EmptyWorkspace({
    super.key,
    required this.title,
    required this.message,
    this.action,
    this.icon = Icons.terminal,
  });
  final String title;
  final String message;
  final Widget? action;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final c = DerminalColors.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: c.signal, size: 24),
              const SizedBox(height: 12),
              Text(title, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 5),
              Text(message, style: TextStyle(color: c.muted)),
              if (action != null) ...[const SizedBox(height: 14), action!],
            ],
          ),
        ),
      ),
    );
  }
}
