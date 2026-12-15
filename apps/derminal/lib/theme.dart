import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import 'app_state.dart';
import 'protocol.dart';

class DerminalColors {
  const DerminalColors({
    required this.dark,
    required this.ink,
    required this.deck,
    required this.rule,
    required this.paper,
    required this.muted,
    required this.signal,
    required this.good,
    required this.caution,
    required this.bad,
  });

  static const night = DerminalColors(
    dark: true,
    ink: Color(0xff101317),
    deck: Color(0xff171c22),
    rule: Color(0xff303942),
    paper: Color(0xffe1e9ef),
    muted: Color(0xffa2afbb),
    signal: Color(0xff55e5f5),
    good: Color(0xffa4cfb6),
    caution: Color(0xffeac080),
    bad: Color(0xfff4a7a5),
  );
  static const day = DerminalColors(
    dark: false,
    ink: Color(0xfff6f8fa),
    deck: Color(0xffedf1f4),
    rule: Color(0xffbfcad2),
    paper: Color(0xff192735),
    muted: Color(0xff475b69),
    signal: Color(0xff006978),
    good: Color(0xff326844),
    caution: Color(0xff815200),
    bad: Color(0xffa62e36),
  );

  static DerminalColors of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? night : day;

  final bool dark;
  final Color ink;
  final Color deck;
  final Color rule;
  final Color paper;
  final Color muted;
  final Color signal;
  final Color good;
  final Color caution;
  final Color bad;

  TerminalTheme get terminal => TerminalTheme(
    cursor: signal,
    selection: signal.withValues(alpha: 0.30),
    foreground: paper,
    background: ink,
    black: ink,
    white: paper,
    red: bad,
    green: good,
    yellow: caution,
    blue: dark ? const Color(0xffa7bcfd) : const Color(0xff324c9e),
    magenta: dark ? const Color(0xffd5b6e6) : const Color(0xff7b4d88),
    cyan: signal,
    brightBlack: muted,
    brightRed: bad,
    brightGreen: good,
    brightYellow: caution,
    brightBlue: dark ? const Color(0xffbfd0ff) : const Color(0xff2b4899),
    brightMagenta: dark ? const Color(0xffe3c7f2) : const Color(0xff784687),
    brightCyan: signal,
    brightWhite: paper,
    searchHitBackground: caution.withValues(alpha: .22),
    searchHitBackgroundCurrent: signal,
    searchHitForeground: ink,
  );
}

ThemeData derminalTheme({required bool dark, bool desktop = false}) {
  final c = dark ? DerminalColors.night : DerminalColors.day;
  final brightness = dark ? Brightness.dark : Brightness.light;
  final scheme =
      ColorScheme.fromSeed(
        seedColor: c.signal,
        brightness: brightness,
      ).copyWith(
        primary: c.signal,
        onPrimary: c.ink,
        surface: c.ink,
        onSurface: c.paper,
        onSurfaceVariant: c.muted,
        surfaceContainer: c.deck,
        surfaceContainerHigh: c.deck,
        outline: c.rule,
        outlineVariant: c.rule,
        error: c.bad,
      );
  final border = OutlineInputBorder(
    borderSide: BorderSide(color: c.rule),
    borderRadius: BorderRadius.circular(5),
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: desktop ? 'Segoe UI' : null,
    scaffoldBackgroundColor: c.ink,
    dividerColor: c.rule,
    visualDensity: desktop ? VisualDensity.compact : VisualDensity.standard,
    appBarTheme: AppBarTheme(
      backgroundColor: c.deck,
      foregroundColor: c.paper,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: TextStyle(
        color: c.paper,
        fontSize: 17,
        fontWeight: FontWeight.w600,
      ),
    ),
    dividerTheme: DividerThemeData(color: c.rule, thickness: 1, space: 1),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: c.ink,
      isDense: true,
      border: border,
      enabledBorder: border,
      focusedBorder: border.copyWith(borderSide: BorderSide(color: c.signal)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: c.signal,
      selectionColor: c.signal.withValues(alpha: .28),
      selectionHandleColor: c.signal,
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 475),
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
  Widget build(BuildContext context) =>
      CustomPaint(painter: const _MarkPainter(), size: Size.square(size));
}

class _MarkPainter extends CustomPainter {
  const _MarkPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 108, size.height / 108);
    canvas.drawRRect(
      RRect.fromLTRBR(4, 4, 104, 104, const Radius.circular(19)),
      Paint()..color = DerminalColors.night.ink,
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
        ..color = DerminalColors.night.paper,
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
        ..color = DerminalColors.night.signal,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MarkPainter oldDelegate) => false;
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
              borderRadius: BorderRadius.circular(4),
            ),
          )
        : null,
    isSelected: selected,
    color: selected ? DerminalColors.of(context).signal : null,
    onPressed: onPressed,
    icon: Icon(icon),
  );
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
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: color.withValues(alpha: .35)),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox.square(
              dimension: 7,
              child:
                  status == SessionStatus.working &&
                      !MediaQuery.disableAnimationsOf(context)
                  ? CircularProgressIndicator(
                      strokeWidth: 1.4,
                      color: color,
                      constraints: const BoxConstraints(),
                    )
                  : DecoratedBox(
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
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
      LinkStatus.loading => 'Starting interface',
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
          Text(
            label,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: c.muted),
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
