import 'package:material_ui/material_ui.dart';
import 'package:memolanes/theme/app_colors.dart';

/// Fade only the vertical edges where more scrollable content is hidden.
class MlScrollFade extends StatefulWidget {
  const MlScrollFade({super.key, required this.child});

  final Widget child;

  @override
  State<MlScrollFade> createState() => _MlScrollFadeState();
}

class _MlScrollFadeState extends State<MlScrollFade> {
  static const _topHeight = 16.0;
  static const _bottomHeight = 24.0;
  double _topOpacity = 0;
  double _bottomOpacity = 0;

  bool _update(ScrollMetrics metrics, int depth) {
    if (depth != 0 || metrics.axis != Axis.vertical) return false;
    final top = (metrics.extentBefore / _topHeight).clamp(0.0, 1.0);
    final bottom = (metrics.extentAfter / _bottomHeight).clamp(0.0, 1.0);
    if (top != _topOpacity || bottom != _bottomOpacity) {
      setState(() {
        _topOpacity = top;
        _bottomOpacity = bottom;
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    // Restored scroll positions and viewport resizes can change the visible
    // offset without a scroll gesture.
    final content = NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => _update(n.metrics, n.depth),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (n) => _update(n.metrics, n.depth),
        child: widget.child,
      ),
    );
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) {
        if (bounds.height <= 0) {
          return const LinearGradient(colors: [Colors.white, Colors.white])
              .createShader(bounds);
        }
        final topStop = (_topHeight / bounds.height).clamp(0.0, 0.5);
        final bottomStop = (1 - _bottomHeight / bounds.height).clamp(0.5, 1.0);
        return LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: [0, topStop, bottomStop, 1],
          colors: [
            Colors.white.withValues(alpha: 1 - _topOpacity),
            Colors.white,
            Colors.white,
            Colors.white.withValues(alpha: 1 - _bottomOpacity),
          ],
        ).createShader(bounds);
      },
      child: content,
    );
  }
}

/// Wraps a single vertical scroll view that inherits its primary controller.
class MlScrollbar extends StatefulWidget {
  const MlScrollbar({super.key, required this.child});

  final Widget child;

  @override
  State<MlScrollbar> createState() => _MlScrollbarState();
}

class _MlScrollbarState extends State<MlScrollbar> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = context.appColors.deepGreen;
    return PrimaryScrollController(
      controller: _controller,
      automaticallyInheritForPlatforms: TargetPlatform.values.toSet(),
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: RawScrollbar(
          scrollbarOrientation: ScrollbarOrientation.right,
          thumbVisibility: true,
          trackVisibility: true,
          interactive: true,
          thumbColor: color.withValues(alpha: .86),
          trackColor: color.withValues(alpha: .16),
          thickness: 5,
          radius: const Radius.circular(4),
          trackRadius: const Radius.circular(4),
          padding: const EdgeInsets.only(top: 2, right: 6, bottom: 18),
          child: Padding(
            padding: const EdgeInsets.only(right: 16),
            child: MlScrollFade(child: widget.child),
          ),
        ),
      ),
    );
  }
}
