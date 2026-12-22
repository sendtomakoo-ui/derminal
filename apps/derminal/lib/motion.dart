import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

enum MotionPreference {
  system('Follow system'),
  full('Full'),
  reduced('Reduced');

  const MotionPreference(this.label);
  final String label;
}

/// Above the navigator so routes and overlays share the device preference.
class Motion extends InheritedWidget {
  const Motion({super.key, required this.preference, required super.child});
  final MotionPreference preference;

  static bool reduced(BuildContext context) => switch (context
      .dependOnInheritedWidgetOfExactType<Motion>()
      ?.preference) {
    MotionPreference.full => false,
    MotionPreference.reduced => true,
    _ => MediaQuery.disableAnimationsOf(context),
  };

  /// Shortcuts, and Enter or Space on a focused button, never animate.
  static bool get fromKeyboard =>
      HardwareKeyboard.instance.logicalKeysPressed.isNotEmpty;

  @override
  bool updateShouldNotify(Motion oldWidget) =>
      preference != oldWidget.preference;

  static const out = Cubic(.23, 1, .32, 1);
  static const inOut = Cubic(.77, 0, .175, 1);
  static const drawer = Cubic(.32, .72, 0, 1);
  static const offset = 8.0;
  static const hover = Duration(milliseconds: 100);
  static const stagger = Duration(milliseconds: 30);
  static const successScale = .95;
  static const pressScale = .97;
  static const tooltipScale = .97;
  static const menuScale = .95;
  static const dialogScale = .96;
  static const press = Duration(milliseconds: 120);
  static const tooltip = Duration(milliseconds: 125);
  static const menu = Duration(milliseconds: 160);
  static const dialog = Duration(milliseconds: 220);
  static const dialogExit = Duration(milliseconds: 160);
  static const panel = Duration(milliseconds: 240);
  static const tab = Duration(milliseconds: 250);
  static const snackbar = Duration(milliseconds: 300);
  static const page = Duration(milliseconds: 320);
  static const fade = Duration(milliseconds: 120);
  static const viewFade = Duration(milliseconds: 200);
  static const sheetRelease = Duration(milliseconds: 500);
  static const sheetBounce = .2;
  static final sheetSpring = SpringDescription.withDurationAndBounce(
    duration: sheetRelease,
    bounce: sheetBounce,
  );

  static const tooltipStyle = AnimationStyle(duration: tooltip, curve: out);
  static const menuStyle = AnimationStyle(duration: menu, curve: out);
  static const dialogStyle = AnimationStyle(
    duration: dialog,
    reverseDuration: dialogExit,
    curve: out,
    reverseCurve: FlippedCurve(out),
  );
  static const panelStyle = AnimationStyle(duration: panel, curve: drawer);
  static const snackbarStyle = AnimationStyle(
    duration: snackbar,
    curve: Curves.ease,
  );
  static const sheetStyle = AnimationStyle(duration: page, curve: drawer);

  // Native menus, sheets and snackbars can't separate movement from fading.
  static AnimationStyle native(BuildContext context, AnimationStyle style) =>
      fromKeyboard || reduced(context) ? AnimationStyle.noAnimation : style;

  static AnimationStyle popupStyle(BuildContext context) =>
      reduced(context) ? AnimationStyle.noAnimation : const _ButtonMenuStyle();
}

// PopupMenuButton takes a style at build time. Its route reads the duration
// when the button is activated, which is when the keyboard state matters.
class _ButtonMenuStyle extends AnimationStyle {
  const _ButtonMenuStyle() : super(curve: Motion.out);

  @override
  Duration get duration => Motion.fromKeyboard ? Duration.zero : Motion.menu;
}

/// Keep Material's full-page semantics and typed results, but not its stock
/// transition (including the delegated transition on the page underneath).
class EditorPageRoute<T> extends MaterialPageRoute<T> {
  EditorPageRoute({required super.builder, this.desktop = false});

  final bool desktop;
  final _instant = Motion.fromKeyboard;
  late final _back = _EditorBack(this);

  Duration get _duration => desktop ? Motion.viewFade : Motion.page;

  @override
  Duration get transitionDuration => _instant ? Duration.zero : _duration;

  @override
  Duration get reverseTransitionDuration =>
      Motion.fromKeyboard ? Duration.zero : _duration;

  @override
  DelegatedTransitionBuilder? get delegatedTransition => null;

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => desktop || Motion.reduced(context)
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
        );

  @override
  void install() {
    super.install();
    if (!desktop) WidgetsBinding.instance.addObserver(_back);
  }

  @override
  void dispose() {
    if (!desktop) WidgetsBinding.instance.removeObserver(_back);
    super.dispose();
  }
}

// Material's predictive-back listener lives in the transition we replaced.
class _EditorBack with WidgetsBindingObserver {
  _EditorBack(this.route);
  final PageRoute<dynamic> route;

  @override
  bool handleStartBackGesture(PredictiveBackEvent event) {
    if (event.isButtonEvent ||
        !route.isCurrent ||
        !route.popGestureEnabled ||
        // The lock screen excludes focus on the entire navigator.
        !route.navigator!.focusNode.canRequestFocus ||
        ModalRoute.of(route.navigator!.context)?.isCurrent == false) {
      return false;
    }
    route.handleStartBackGesture(progress: 1 - event.progress);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent event) =>
      route.handleUpdateBackGestureProgress(progress: 1 - event.progress);

  @override
  void handleCancelBackGesture() => route.handleCancelBackGesture();

  @override
  void handleCommitBackGesture() {
    // A gesture claimed before lock won't fall back to didPopRoute.
    if (!route.navigator!.focusNode.canRequestFocus) {
      route.handleCancelBackGesture();
      SystemNavigator.pop();
      return;
    }
    // Flutter's stock commit restarts the reverse from 1. Pop from the
    // gesture's current position instead, without bypassing a new draft.
    if (!route.isCurrent || route.popDisposition != RoutePopDisposition.pop) {
      route.handleCancelBackGesture();
      return;
    }
    route.navigator!
      ..pop()
      ..didStopUserGesture();
  }
}

/// Every dialog except the command palette. Reduced motion keeps only the fade.
Future<T?> appDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  return navigator.push<T>(
    _AppDialogRoute<T>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierDismissible: barrierDismissible,
      builder: (dialog) => ScaleTransition(
        scale: Motion.reduced(dialog)
            ? kAlwaysCompleteAnimation
            : ModalRoute.of(dialog)!.animation!.drive(
                Tween(
                  begin: Motion.dialogScale,
                  end: 1.0,
                ).chain(CurveTween(curve: Motion.out)),
              ),
        child: Builder(builder: builder),
      ),
    ),
  );
}

class _AppDialogRoute<T> extends DialogRoute<T> {
  _AppDialogRoute({
    required super.context,
    required super.themes,
    required super.barrierDismissible,
    required super.builder,
  }) : super(
         animationStyle: Motion.fromKeyboard
             ? AnimationStyle.noAnimation
             : Motion.dialogStyle,
         traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
         barrierColor:
             DialogTheme.of(context).barrierColor ??
             Theme.of(context).colorScheme.scrim.withValues(alpha: .32),
       );

  // DialogRoute takes both durations from the entry style at push time.
  @override
  bool didPop(T? result) {
    controller?.reverseDuration = Motion.fromKeyboard
        ? Duration.zero
        : Motion.dialogExit;
    return super.didPop(result);
  }
}
