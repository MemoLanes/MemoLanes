import 'package:material_ui/material_ui.dart';

/// Shared, centered motion for modal surfaces and onboarding coach cards.
class AppDialogTransition extends StatelessWidget {
  const AppDialogTransition({
    super.key,
    required this.animation,
    required this.child,
  });

  static const enterDuration = Duration(milliseconds: 280);
  static const exitDuration = Duration(milliseconds: 200);
  static final _curve = CurveTween(curve: Curves.easeOutCubic);
  static final _scale = Tween<double>(begin: 0.95, end: 1);

  static bool animationsDisabled(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context) ||
      MediaQuery.reduceMotionOf(context);

  static Animation<double> scaleFor(Animation<double> animation) =>
      animation.drive(_curve).drive(_scale);

  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final motion = animationsDisabled(context)
        ? kAlwaysCompleteAnimation
        : animation;
    return FadeTransition(
      opacity: motion.drive(_curve),
      child: ScaleTransition(scale: scaleFor(motion), child: child),
    );
  }
}
