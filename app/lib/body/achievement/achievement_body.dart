import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/achievement/achievement_panel.dart';
import 'package:memolanes/body/achievement/achievement_region_area_list_page.dart';
import 'package:memolanes/body/achievement/achievement_region_explorer_controller.dart';
import 'package:memolanes/body/achievement/cards/achievement_coming_soon_card.dart';
import 'package:memolanes/body/achievement/cards/achievement_countries_card.dart';
import 'package:memolanes/body/achievement/cards/achievement_source_card.dart';
import 'package:memolanes/body/achievement/shared/achievement_common.dart';
import 'package:memolanes/common/achievement_stats_store.dart';
import 'package:memolanes/common/component/cards/option_card.dart';
import 'package:memolanes/common/component/page_content_layout.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/constants/app_typography.dart';
import 'package:memolanes/theme/app_colors.dart';
import 'package:provider/provider.dart';

class AchievementBody extends StatefulWidget {
  const AchievementBody({super.key, required this.controller});

  final AchievementRegionExplorerController controller;

  @override
  State<AchievementBody> createState() => _AchievementBodyState();
}

class _AchievementBodyState extends State<AchievementBody> {
  final _overviewScroll = ScrollController();
  late final StreamSubscription<void> _journeyFinalizedSub;

  @override
  void initState() {
    super.initState();
    _journeyFinalizedSub = context.read<GpsManager>().journeyFinalized.listen(
      (_) => _refreshStats(),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refreshStats();
    });
  }

  @override
  void dispose() {
    _overviewScroll.dispose();
    unawaited(_journeyFinalizedSub.cancel());
    super.dispose();
  }

  void _refreshStats() {
    unawaited(context.read<AchievementStatsStore>().refreshAreaStats());
    widget.controller.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return AchievementPanel(
      controller: controller,
      child: controller.showingRegions
          ? AchievementRegionList(controller: controller)
          : _overview(),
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

  Widget _overview() {
    final hasOngoingJourney = context.select(
      (GpsManager gps) => gps.recordingStatus != GpsRecordingStatus.none,
    );
    return _overviewScrollbar(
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
          AchievementCountriesCard(controller: widget.controller),
          const SizedBox(height: 14),
          const AchievementComingSoonCard(),
        ],
      ),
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
        return AchievementErrorCard(
          title: context.tr('achievement.source.title'),
          info: context.tr('achievement.source.overlap_note'),
          message: context.tr('achievement.source.error'),
        );
      }
      return const SizedBox.shrink();
    }

    return AchievementSourceCard(stats: stats);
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
