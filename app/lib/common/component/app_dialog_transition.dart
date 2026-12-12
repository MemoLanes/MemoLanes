import 'package:material_ui/material_ui.dart';

/// Shared, centered motion for modal surfaces and onboarding coach cards.
class AppDialogTransition extends StatelessWidget {
  const AppDialogTransition({
    super.key,
    required this.animation,
    required this.child,
  });

  static final _curve = CurveTween(curve: Curves.easeOutCubic);
  static final _scale = Tween<double>(begin: 0.95, end: 1).chain(_curve);

  static bool _animationsDisabled(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context) ||
      MediaQuery.reduceMotionOf(context);

  static Duration enterDuration(BuildContext context) =>
      _animationsDisabled(context)
      ? Duration.zero
      : const Duration(milliseconds: 280);

  static Duration exitDuration(BuildContext context) =>
      _animationsDisabled(context)
      ? Duration.zero
      : const Duration(milliseconds: 200);

  static Animation<double> opacityFor(Animation<double> animation) =>
      animation.drive(_curve);

  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: opacityFor(animation),
    child: ScaleTransition(
      scale: _animationsDisabled(context)
          ? kAlwaysCompleteAnimation
          : animation.drive(_scale),
      child: child,
    ),
  );
}
