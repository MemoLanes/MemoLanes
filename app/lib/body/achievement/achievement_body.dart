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
import 'package:memolanes/body/map/overlay/map_picker_card.dart';
import 'package:memolanes/common/achievement_stats_store.dart';
import 'package:memolanes/common/app_layout.dart';
import 'package:memolanes/common/component/cards/option_card.dart';
import 'package:memolanes/common/component/map_overlay_panel.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/constants/app_typography.dart';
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
    _journeyFinalizedSub?.cancel();
    super.dispose();
  }

  void _refreshStats() {
    context.read<AchievementStatsStore>().refresh();
    if (!widget.controller.showingRegions) {
      widget.controller.openRoot();
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final layout = AppLayoutScope.of(context);
    final collapsed = controller.collapsed;
    final frame = layout.achievementPanelBounds(collapsed);
    final title =
        controller.selectedEntity?.displayName(
          controller.worldviewManager.currentWorldview.id,
        ) ??
        context.tr(
          controller.showingRegions
              ? 'achievement.region_list.country_title'
              : 'achievement.title',
        );
    return Stack(
      children: [
        if (widget.attribution case final button?)
          AnimatedPositioned(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            right: layout.size.width - frame.right,
            bottom: layout.size.height - frame.top + 6,
            child: PointerInterceptor(child: button),
          ),
        MapOverlayPanel.picker(
          child: PointerInterceptor(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: layout.achievementPanelBounds(false).height,
              ),
              child: MapPickerCard(
                title: title,
                icon: controller.showingRegions
                    ? Icons.public_rounded
                    : Icons.emoji_events_outlined,
                headerBuilder: _header,
                child: _collapsibleContent(context),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _collapsibleContent(BuildContext context) {
    final controller = widget.controller;
    final collapsed = controller.collapsed;
    // Keep list position and pending interactions independent of the animation.
    return ClipRect(
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: collapsed ? 0 : 1),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        builder: (context, factor, child) => Align(
          heightFactor: factor,
          alignment: Alignment.topCenter,
          child: child,
        ),
        child: ExcludeSemantics(
          excluding: collapsed,
          child: IgnorePointer(
            ignoring: collapsed,
            child: PageStorage(
              bucket: _scrollPositions,
              child: controller.showingRegions
                  ? AchievementRegionList(controller: controller)
                  : _overview(context),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(Widget heading) {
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
      child: SizedBox(
        height: achievementHeaderHeight - 1,
        child: Row(
          children: [
            if (controller.showingRegions && !collapsed)
              BackButton(
                color: context.appColors.deepGreen,
                onPressed: controller.requestBack,
              )
            else
              const SizedBox(width: 18),
            Expanded(child: heading),
            IconButton(
              key: const ValueKey('achievement-panel-toggle'),
              tooltip: context.tr(
                collapsed ? 'achievement.expand' : 'achievement.collapse',
              ),
              onPressed: controller.toggleCollapsed,
              icon: Icon(
                collapsed
                    ? Icons.keyboard_arrow_up_rounded
                    : Icons.keyboard_arrow_down_rounded,
              ),
              color: context.appColors.deepGreen,
            ),
            const SizedBox(width: 6),
          ],
        ),
      ),
    );
  }

  Widget _overview(BuildContext context) {
    final ongoing = context.select(
      (GpsManager gps) => gps.recordingStatus != GpsRecordingStatus.none,
    );
    return ListView(
      key: const PageStorageKey('achievement-overview'),
      primary: false,
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
      children: [
        AchievementCountriesCard(
          worldviewId: widget.controller.worldviewManager.currentWorldview.id,
          onOpenExplorer: widget.controller.showCountryRanking,
          onOpenCountry: widget.controller.select,
        ),
        if (ongoing) const _OngoingJourneyBanner(),
        const Divider(height: 1),
        const _AchievementStatsCards(),
        const Divider(height: 1),
        const AchievementComingSoonCard(),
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
      embedded: true,
      useSafeArea: false,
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
      embedded: true,
      useSafeArea: false,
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
