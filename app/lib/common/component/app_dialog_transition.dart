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

  static Animation<double> opacityFor(Animation<double> animation) =>
      animation.drive(_curve);

  static Animation<double> scaleFor(Animation<double> animation) =>
      opacityFor(animation).drive(_scale);

  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return FadeTransition(
      opacity: opacityFor(animation),
      child: ScaleTransition(scale: scaleFor(animation), child: child),
    );
  }
}
