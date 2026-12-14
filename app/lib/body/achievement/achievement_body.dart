import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/achievement/achievement_panel_layout.dart';
import 'package:memolanes/body/achievement/achievement_region_explorer_controller.dart';
import 'package:memolanes/body/achievement/achievement_region_ranking.dart';
import 'package:memolanes/body/achievement/cards/achievement_coming_soon_card.dart';
import 'package:memolanes/body/achievement/cards/achievement_countries_card.dart';
import 'package:memolanes/body/achievement/cards/achievement_source_card.dart';
import 'package:memolanes/body/achievement/shared/achievement_common.dart';
import 'package:memolanes/common/achievement_stats_store.dart';
import 'package:memolanes/common/app_layout.dart';
import 'package:memolanes/common/component/app_dialog.dart';
import 'package:memolanes/common/component/app_dialog_transition.dart';
import 'package:memolanes/common/component/capsule_style_bar_content.dart';
import 'package:memolanes/common/component/cards/option_card.dart';
import 'package:memolanes/common/component/map_overlay_panel.dart';
import 'package:memolanes/common/component/page_content_layout.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/constants/app_typography.dart';
import 'package:memolanes/constants/style_constants.dart';
import 'package:memolanes/theme/app_colors.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'package:provider/provider.dart';

class AchievementBody extends StatefulWidget {
  const AchievementBody({
    super.key,
    required this.controller,
    this.attribution,
  });

  final AchievementRegionExplorerController controller;
  final Widget? attribution;

  @override
  State<AchievementBody> createState() => _AchievementBodyState();
}

class _AchievementBodyState extends State<AchievementBody> {
  final _scrollPositions = PageStorageBucket();
  final _overviewScroll = ScrollController();
  double _drag = 0;
  GpsManager? _gpsManager;
  StreamSubscription<void>? _journeyFinalizedSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _refreshStats();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final gpsManager = context.read<GpsManager>();
    if (_gpsManager != gpsManager) {
      _journeyFinalizedSub?.cancel();
      _gpsManager = gpsManager;
      _journeyFinalizedSub = gpsManager.journeyFinalized.listen((_) {
        if (!mounted) return;
        _refreshStats();
      });
    }
  }

  @override
  void dispose() {
    _overviewScroll.dispose();
    _journeyFinalizedSub?.cancel();
    super.dispose();
  }

  void _refreshStats() {
    context.read<AchievementStatsStore>().refresh();
    widget.controller.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final layout = AppLayoutScope.of(context);
    final compact = layout.achievementPanelBounds(true);
    final expanded = layout.achievementPanelBounds(false);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: controller.collapsed ? 0.0 : 1.0),
      duration: controller.collapsed
          ? AppDialogTransition.exitDuration(context)
          : AppDialogTransition.enterDuration(context),
      child: PageStorage(
        bucket: _scrollPositions,
        child: controller.showingRegions
            ? _regions(context)
            : _overview(context),
      ),
      builder: (context, progress, content) {
        // Widen first, then reveal the content as the card rises. The map
        // attribution follows the same top edge throughout the transition.
        const widen = Interval(0, .65, curve: Curves.easeOutCubic);
        final width =
            compact.width +
            (expanded.width - compact.width) * widen.transform(progress);
        final height =
            compact.height +
            (expanded.height - compact.height) *
                Curves.easeInOutCubic.transform(progress);
        final panel = _panelTransition(
          progress,
          compact.size,
          expanded.size,
          content!,
        );
        return Stack(
          children: [
            if (widget.attribution case final button?)
              Positioned(
                right: layout.size.width - expanded.right,
                bottom: layout.size.height - expanded.bottom + height + 6,
                child: PointerInterceptor(child: button),
              ),
            MapOverlayPanel.picker(
              child: Align(
                alignment: Alignment.bottomCenter,
                heightFactor: 1,
                child: PointerInterceptor(
                  child: SizedBox(width: width, height: height, child: panel),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _panelTransition(
    double progress,
    Size compact,
    Size expanded,
    Widget content,
  ) {
    final surfaceOpacity = const Interval(0, .25).transform(progress);
    // Keep the list at its final size so rows never reflow as the frame
    // changes width. AppDialogSurface clips it to the moving rounded edge.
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
    return Stack(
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
              child: _expandButton(context),
            ),
          ),
      ],
    );
  }

  Widget _toggleGesture(Widget child) {
    final controller = widget.controller;
    final collapsed = controller.collapsed;
    return GestureDetector(
      key: const ValueKey('achievement-panel-header'),
      behavior: HitTestBehavior.opaque,
      onTap: controller.toggleCollapsed,
      onVerticalDragStart: (_) => _drag = 0,
      onVerticalDragUpdate: (details) => _drag += details.delta.dy,
      onVerticalDragEnd: (details) {
        final direction = collapsed ? -1 : 1;
        if (_drag * direction > 40 ||
            (details.primaryVelocity ?? 0) * direction > 500) {
          controller.toggleCollapsed();
        }
      },
      child: child,
    );
  }

  Widget _expandButton(BuildContext context) {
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

  Widget _overviewHeader(Widget heading) {
    final controller = widget.controller;
    return _toggleGesture(
      ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 55),
        child: Row(
          children: [
            const SizedBox(width: achievementHeaderInset),
            Expanded(child: heading),
            IconButton(
              key: const ValueKey('achievement-panel-toggle'),
              tooltip: context.tr('achievement.collapse'),
              onPressed: controller.toggleCollapsed,
              icon: const Icon(Icons.keyboard_arrow_down_rounded),
              color: context.appColors.deepGreen,
            ),
            const SizedBox(width: 6),
          ],
        ),
      ),
    );
  }

  Widget _regions(BuildContext context) {
    final controller = widget.controller;
    final hasSelection = controller.selectedEntity != null;
    return Column(
      children: [
        _toggleGesture(
          Padding(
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
          ),
        ),
        if (!hasSelection)
          Divider(
            height: 0.5,
            thickness: 0.5,
            color: context.appColors.lineColor,
          ),
        Expanded(child: AchievementRegionList(controller: controller)),
      ],
    );
  }

  Widget _overviewScrollbar(Widget child) {
    final color = context.appColors.deepGreen;
    // PageContentLayout inherits this controller for its vertical scroll view.
    return PrimaryScrollController(
      controller: _overviewScroll,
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
          child: AchievementScrollFade(child: child),
        ),
      ),
    );
  }

  Widget _overview(BuildContext context) {
    final hasOngoingJourney = context.select(
      (GpsManager gps) => gps.recordingStatus != GpsRecordingStatus.none,
    );
    return Column(
      children: [
        _overviewHeader(
          Padding(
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
        Expanded(
          child: _overviewScrollbar(
            PageContentLayout(
              key: const PageStorageKey('achievement-overview'),
              topPadding: 0,
              bottomPadding: 16,
              framePadding: const EdgeInsets.only(left: 8, right: 16),
              consumeChildMargins: true,
              children: [
                if (hasOngoingJourney) ...[
                  const _OngoingJourneyBanner(),
                  const SizedBox(height: 14),
                ],
                const _AchievementStatsCards(),
                const SizedBox(height: 14),
                AchievementCountriesCard(
                  worldviewId:
                      widget.controller.worldviewManager.currentWorldview.id,
                  onOpenExplorer: widget.controller.showCountryRanking,
                  onOpenCountry: widget.controller.select,
                ),
                const SizedBox(height: 14),
                const AchievementComingSoonCard(),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _AchievementStatsCards extends StatelessWidget {
  const _AchievementStatsCards();

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AchievementStatsStore>();
    final stats = store.stats;

    if (stats == null) {
      if (store.isAreaStatsLoading) {
        return const _SourceSkeletonCard();
      }
      if (store.areaStatsError != null) {
        return const _AchievementStatsErrorCard();
      }
      return const SizedBox.shrink();
    }

    return AchievementSourceCard(stats: stats);
  }
}

class _AchievementStatsErrorCard extends StatelessWidget {
  const _AchievementStatsErrorCard();

  @override
  Widget build(BuildContext context) {
    return OptionCard(
      children: [
        Padding(
          padding: achievementCardPadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AchievementCardTitleRow(
                title: context.tr('achievement.source.title'),
                info: context.tr('achievement.source.overlap_note'),
              ),
              const SizedBox(height: 12),
              Text(
                context.tr('achievement.source.error'),
                style: AppTypography.body.copyWith(
                  color: context.appColors.mutedInkColor,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SourceSkeletonCard extends StatelessWidget {
  const _SourceSkeletonCard();

  @override
  Widget build(BuildContext context) {
    return OptionCard.builder(
      contentBuilder: (context, constraints) {
        final compact = constraints.maxWidth < 470;
        return [
          Padding(
            padding: achievementCardPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const AchievementSkeletonBlock(width: 96, height: 22),
                const SizedBox(height: 12),
                const AchievementSkeletonBlock(width: 220, height: 14),
                SizedBox(height: compact ? 16 : 18),
                _TotalAreaSkeleton(compact: compact),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(child: _SourceMetricSkeleton(compact: compact)),
                    SizedBox(width: compact ? 8 : 18),
                    AchievementSkeletonBlock(
                      width: compact ? 24 : 38,
                      height: 30,
                    ),
                    SizedBox(width: compact ? 8 : 18),
                    Expanded(child: _SourceMetricSkeleton(compact: compact)),
                  ],
                ),
              ],
            ),
          ),
        ];
      },
    );
  }
}

class _TotalAreaSkeleton extends StatelessWidget {
  const _TotalAreaSkeleton({required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: compact
          ? const EdgeInsets.fromLTRB(12, 12, 12, 14)
          : const EdgeInsets.fromLTRB(16, 14, 16, 16),
      decoration: BoxDecoration(
        color: context.appColors.canvasColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: context.appColors.lineColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AchievementSkeletonBlock(width: 16, height: 16, radius: 999),
              SizedBox(width: 6),
              AchievementSkeletonBlock(width: 86, height: 13),
            ],
          ),
          SizedBox(height: compact ? 10 : 12),
          const AchievementSkeletonBlock(width: 186, height: 52),
        ],
      ),
    );
  }
}

class _SourceMetricSkeleton extends StatelessWidget {
  const _SourceMetricSkeleton({required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: compact
          ? const EdgeInsets.fromLTRB(10, 12, 10, 12)
          : const EdgeInsets.fromLTRB(16, 16, 16, 14),
      decoration: BoxDecoration(
        color: context.appColors.canvasColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: context.appColors.lineColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              AchievementSkeletonBlock(
                width: compact ? 44 : 76,
                height: compact ? 44 : 76,
                radius: 999,
              ),
              SizedBox(width: compact ? 8 : 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AchievementSkeletonBlock(
                      width: compact ? 58 : 72,
                      height: 14,
                    ),
                    const SizedBox(height: 8),
                    AchievementSkeletonBlock(
                      width: compact ? 74 : 96,
                      height: 28,
                    ),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 10 : 12),
          const AchievementSkeletonBlock(width: 88, height: 13),
          SizedBox(height: compact ? 10 : 12),
          AchievementSkeletonBlock(
            width: double.infinity,
            height: compact ? 6 : 8,
          ),
        ],
      ),
    );
  }
}

class _OngoingJourneyBanner extends StatelessWidget {
  const _OngoingJourneyBanner();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: context.appColors.warningSurfaceColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: context.appColors.achievementGoldColor.withValues(alpha: 0.14),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.info_outline_rounded,
            color: context.appColors.achievementGoldColor,
            size: 19,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.tr('achievement.ongoing.title'),
                  style: AppTypography.itemTitle.copyWith(
                    color: context.appColors.inkColor,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  context.tr('achievement.ongoing.description'),
                  style: AppTypography.caption.copyWith(
                    color: context.appColors.mutedInkColor,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
