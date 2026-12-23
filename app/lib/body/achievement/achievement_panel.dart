import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/achievement/achievement_panel_layout.dart';
import 'package:memolanes/body/achievement/achievement_region_explorer_controller.dart';
import 'package:memolanes/body/achievement/shared/achievement_common.dart';
import 'package:memolanes/common/app_layout.dart';
import 'package:memolanes/common/component/app_dialog.dart';
import 'package:memolanes/common/component/app_dialog_transition.dart';
import 'package:memolanes/common/component/capsule_style_bar_content.dart';
import 'package:memolanes/common/component/map_overlay_panel.dart';
import 'package:memolanes/constants/app_typography.dart';
import 'package:memolanes/constants/style_constants.dart';
import 'package:memolanes/theme/app_colors.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

class AchievementPanel extends StatefulWidget {
  const AchievementPanel({
    super.key,
    required this.controller,
    required this.child,
  });

  final AchievementRegionExplorerController controller;
  final Widget child;

  @override
  State<AchievementPanel> createState() => _AchievementPanelState();
}

class _AchievementPanelState extends State<AchievementPanel> {
  final _scrollPositions = PageStorageBucket();
  double _drag = 0;

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final layout = AppLayoutScope.of(context);
    final compact = layout.achievementPanelBounds(true).size;
    final expanded = layout.achievementPanelBounds(false).size;
    final panel = TweenAnimationBuilder<double>(
      tween: Tween(end: controller.collapsed ? 0.0 : 1.0),
      duration: controller.collapsed
          ? AppDialogTransition.exitDuration(context)
          : AppDialogTransition.enterDuration(context),
      builder: (_, progress, content) =>
          _panelTransition(progress, compact, expanded, content!),
      child: PageStorage(
        bucket: _scrollPositions,
        child: Column(
          children: [
            _toggleGesture(
              controller.showingRegions ? _regionHeader() : _overviewHeader(),
            ),
            if (controller.showingRegions && controller.selectedId == null)
              Divider(
                height: 0.5,
                thickness: 0.5,
                color: context.appColors.lineColor,
              ),
            Expanded(child: widget.child),
          ],
        ),
      ),
    );
    return MapOverlayPanel.picker(
      child: Align(
        alignment: Alignment.bottomCenter,
        heightFactor: 1,
        child: PointerInterceptor(child: panel),
      ),
    );
  }

  Widget _panelTransition(
    double progress,
    Size compact,
    Size expanded,
    Widget content,
  ) {
    // Widen first, then reveal the content as the card rises.
    const widen = Interval(0, .65, curve: Curves.easeOutCubic);
    final width =
        compact.width +
        (expanded.width - compact.width) * widen.transform(progress);
    final height =
        compact.height +
        (expanded.height - compact.height) *
            Curves.easeInOutCubic.transform(progress);
    final surfaceOpacity = const Interval(0, .25).transform(progress);
    // Keep the list at its final size so rows never reflow during the animation.
    final body = OverflowBox(
      alignment: Alignment.topCenter,
      minWidth: expanded.width,
      maxWidth: expanded.width,
      minHeight: expanded.height,
      maxHeight: expanded.height,
      child: IgnorePointer(
        ignoring: progress < 1,
        child: Opacity(
          opacity: const Interval(.32, .88).transform(progress),
          child: content,
        ),
      ),
    );
    return SizedBox(
      width: width,
      height: height,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.bottomCenter,
        children: [
          if (progress > 0)
            Positioned.fill(
              child: Opacity(
                opacity: surfaceOpacity,
                child: AppDialogSurface(child: body),
              ),
            ),
          if (surfaceOpacity < 1)
            SizedBox.fromSize(
              size: compact,
              child: Opacity(
                opacity: 1 - surfaceOpacity,
                child: _expandButton(),
              ),
            ),
        ],
      ),
    );
  }

  Widget _toggleGesture(Widget child) {
    final controller = widget.controller;
    final direction = controller.collapsed ? -1 : 1;
    return GestureDetector(
      key: const ValueKey('achievement-panel-header'),
      behavior: HitTestBehavior.opaque,
      onTap: controller.toggleCollapsed,
      onVerticalDragStart: (_) => _drag = 0,
      onVerticalDragUpdate: (details) => _drag += details.delta.dy,
      onVerticalDragEnd: (details) {
        if (_drag * direction > 40 ||
            (details.primaryVelocity ?? 0) * direction > 500) {
          controller.toggleCollapsed();
        }
      },
      child: child,
    );
  }

  Widget _expandButton() {
    final color = context.appColors.deepGreen;
    return _toggleGesture(
      Semantics(
        key: const ValueKey('achievement-panel-toggle'),
        button: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: AppDialogSurface(
            style: AppDialogSurfaceStyle.glass,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  children: [
                    Icon(
                      Icons.keyboard_arrow_up_rounded,
                      size: 18,
                      color: color,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      context.tr('achievement.expand'),
                      style: AppTypography.itemTitle.copyWith(color: color),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _overviewHeader() {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 55),
      child: Row(
        children: [
          const SizedBox(width: achievementHeaderInset),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(
                top: 24,
                bottom: StyleConstants.pageTitleCardSpacing,
              ),
              child: Text(
                context.tr('achievement.title'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.left,
                style: AppTypography.pageTitle.copyWith(
                  color: context.appColors.inkColor,
                ),
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('achievement-panel-toggle'),
            tooltip: context.tr('achievement.collapse'),
            onPressed: widget.controller.toggleCollapsed,
            icon: const Icon(Icons.keyboard_arrow_down_rounded),
            color: context.appColors.deepGreen,
          ),
          const SizedBox(width: 6),
        ],
      ),
    );
  }

  Widget _regionHeader() {
    final controller = widget.controller;
    final hasSelection = controller.selectedId != null;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: StyleConstants.overlayBarHorizontalInset,
        vertical: CapsuleBarConstants.barBottomInset,
      ),
      child: CapsuleBarContent(
        showOnlyBackButton: false,
        title: hasSelection
            ? null
            : context.tr('achievement.region_list.country_title'),
        showTitleBackground: !hasSelection,
        onBack: controller.requestBack,
        onMoreTap: controller.toggleCollapsed,
        moreIcon: Tooltip(
          key: const ValueKey('achievement-panel-toggle'),
          message: context.tr('achievement.collapse'),
          child: const Icon(Icons.keyboard_arrow_down_rounded),
        ),
      ),
    );
  }
}
