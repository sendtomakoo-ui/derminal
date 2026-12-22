import 'package:material_ui/material_ui.dart';

import 'motion.dart';
import 'theme.dart';

/// The panel paints over a fixed viewport. Only a left panel pushes its child.
/// Reserve the final extent once, never interpolate the child's constraints.
class PanelSlide extends StatefulWidget {
  const PanelSlide({
    super.key,
    required this.open,
    required this.extent,
    required this.panel,
    required this.child,
    this.left = false,
    required this.clicks,
    this.onSettled,
  });

  final bool open;
  final bool left;
  // Only a fresh click slides; shortcuts and responsive changes snap.
  final int clicks;
  final double extent;
  final Widget panel;
  final Widget child;
  final void Function(Duration)? onSettled;

  @override
  State<PanelSlide> createState() => _PanelSlideState();
}

class _PanelSlideState extends State<PanelSlide>
    with SingleTickerProviderStateMixin {
  late bool _reserved = widget.open;
  late bool _reduced;
  late final _progress = AnimationController(
    vsync: this,
    value: widget.open ? 1 : 0,
    animationBehavior: AnimationBehavior.preserve,
  )..addStatusListener(_settle);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = Motion.reduced(context);
    if (_reduced) _reserved = widget.open;
  }

  @override
  void didUpdateWidget(PanelSlide oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.open == widget.open) return;
    if (widget.clicks == oldWidget.clicks) {
      _reserved = widget.open;
      _progress.value = widget.open ? 1 : 0;
      return;
    }
    if (_reduced) _reserved = widget.open;
    _progress.duration = _reduced ? Motion.fade : Motion.panel;
    if (widget.open) {
      _progress.forward();
    } else {
      _progress.reverse();
    }
  }

  void _settle(AnimationStatus status) {
    if (status.isAnimating) return;
    setState(() => _reserved = widget.open);
    if (widget.onSettled case final callback?) {
      WidgetsBinding.instance.addPostFrameCallback(callback);
    }
  }

  @override
  Widget build(BuildContext context) {
    final extent = widget.extent;
    final inset = _reserved ? extent : 0.0;
    final panel = RepaintBoundary(child: widget.panel);
    return ColoredBox(
      color: DerminalTheme.of(context).ink,
      child: ClipRect(
        child: AnimatedBuilder(
          animation: _progress,
          child: RepaintBoundary(child: widget.child),
          builder: (_, child) {
            final visible = Motion.drawer.transform(_progress.value) * extent;
            return Stack(
              fit: StackFit.expand,
              children: [
                Transform.translate(
                  offset: Offset(
                    widget.left ? (_reduced ? inset : visible) : 0,
                    0,
                  ),
                  child: Padding(
                    padding: EdgeInsets.only(right: inset),
                    child: child,
                  ),
                ),
                if (widget.open || !_progress.isDismissed)
                  Positioned(
                    top: 0,
                    bottom: 0,
                    left: widget.left ? 0 : null,
                    right: widget.left ? null : 0,
                    width: extent,
                    child: _reduced
                        ? FadeTransition(
                            opacity: _progress.drive(
                              CurveTween(curve: Curves.ease),
                            ),
                            child: panel,
                          )
                        : Transform.translate(
                            offset: Offset(
                              (widget.left ? -1 : 1) * (extent - visible),
                              0,
                            ),
                            child: panel,
                          ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }
}
