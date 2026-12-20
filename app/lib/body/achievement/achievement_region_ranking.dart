import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/achievement/achievement_region_explorer_controller.dart';
import 'package:memolanes/body/achievement/achievement_region_sort.dart';
import 'package:memolanes/body/achievement/shared/achievement_common.dart';
import 'package:memolanes/common/component/cards/empty_state_card.dart';
import 'package:memolanes/common/component/cards/option_card.dart';
import 'package:memolanes/common/component/page_content_layout.dart';
import 'package:memolanes/constants/app_typography.dart';
import 'package:memolanes/theme/app_colors.dart';

class AchievementRegionList extends StatelessWidget {
  const AchievementRegionList({super.key, required this.controller});

  final AchievementRegionExplorerController controller;

  @override
  Widget build(BuildContext context) {
    final worldview = controller.worldviewManager.currentWorldview.id;
    final item = controller.selectedSummary;
    final summary = item == null
        ? null
        : _SelectedArea(controller: controller, item: item);
    if (summary != null && controller.selectedEntity?.hasChildren == false) {
      return _leafDetails(context, summary);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        // On short panels the summary scrolls with the subdivisions.
        final summaryLimit = constraints.maxHeight / 2;
        final inline =
            summary != null &&
            summaryLimit < MediaQuery.textScalerOf(context).scale(112);
        final list = AchievementScrollFade(
          key: PageStorageKey((
            controller.parent,
            controller.sortMode,
            inline ? controller.selectedId : null,
          )),
          child: PageContentLayout(
            topPadding: inline ? 8 : 12,
            children: [
              if (inline)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                  child: summary,
                ),
              if (controller.rows.isEmpty)
                _listPlaceholder(context)
              else ...[
                AchievementRegionSortControl(
                  value: controller.sortMode,
                  onChanged: controller.changeSort,
                ),
                const SizedBox(height: 12),
                _regionCard(worldview),
              ],
            ],
          ),
        );
        if (summary == null || inline) return list;

        return Column(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: summaryLimit),
              child: SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.fromLTRB(
                  achievementHeaderInset,
                  8,
                  achievementHeaderInset,
                  0,
                ),
                child: summary,
              ),
            ),
            Expanded(child: list),
          ],
        );
      },
    );
  }

  Widget _leafDetails(BuildContext context, Widget summary) {
    return AchievementScrollFade(
      key: PageStorageKey(controller.selectedId),
      child: PageContentFrame(
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
                child: summary,
              ),
            ),
            SliverFillRemaining(
              hasScrollBody: false,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 24),
                child: EmptyStateCard(
                  icon: Icons.map_outlined,
                  title: context.tr('achievement.region_list.no_subdivisions'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _regionCard(String worldview) {
    final countries = controller.parent == null;
    final reserveChevronSpace = controller.rows.values.any(
      (row) => row.hasChildren,
    );
    return OptionCard(
      useSafeArea: false,
      children: [
        for (final row in controller.rows.entries)
          _RegionAreaListTile(
            item: RegionAreaSummary.fromEntity(
              row.value,
              worldview,
              showFlag: countries,
            ),
            showIcon: countries,
            reserveChevronSpace: reserveChevronSpace,
            hasChildren: row.value.hasChildren,
            onTap: () => controller.select(row.key),
          ),
      ],
    );
  }

  Widget _listPlaceholder(BuildContext context) {
    final countries = controller.parent == null;
    if (controller.isLoading) {
      return _RegionAreaListSkeleton(
        showIcons: countries,
        showChevron: countries,
      );
    }
    if (controller.listError != null) {
      return _RegionAreaListErrorCard(onRetry: controller.retryList);
    }
    final message = countries
        ? 'achievement.countries.empty'
        : controller.hasRegionStats
        ? 'achievement.region_list.region_empty'
        : 'achievement.region_list.region_unsupported';
    return _RegionAreaListEmptyCard(text: context.tr(message));
  }
}

/// Align mixed-size values and units, scaling the whole line on narrow cards.
Widget _areaLine(List<Widget> children) => FittedBox(
  fit: BoxFit.scaleDown,
  alignment: Alignment.centerLeft,
  child: Row(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.baseline,
    textBaseline: TextBaseline.alphabetic,
    children: children,
  ),
);

class _SelectedArea extends StatelessWidget {
  const _SelectedArea({required this.controller, required this.item});
  final AchievementRegionExplorerController controller;
  final RegionAreaSummary item;

  @override
  Widget build(BuildContext context) {
    final missing = !controller.isGeometryLoading && controller.outline == null;
    final failed = controller.geometryError != null;
    final secondary = AppTypography.caption.copyWith(
      color: context.appColors.mutedInkColor,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          item.name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: AppTypography.compactPageTitle.copyWith(
            color: context.appColors.inkColor,
          ),
        ),
        const SizedBox(height: 6),
        _areaLine([
          Text(
            item.formattedVisitedArea(context).text,
            style: AppTypography.pickerValue.copyWith(
              color: context.appColors.deepGreen,
              fontWeight: FontWeight.w800,
            ),
          ),
          Text(' / ${item.formattedTotalArea(context).text}', style: secondary),
        ]),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(child: Text(item.coverageText, style: secondary)),
            if (controller.isGeometryLoading)
              const SizedBox.square(
                dimension: 12,
                child: CircularProgressIndicator(strokeWidth: 1.5),
              ),
          ],
        ),
        if (missing)
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                context.tr(
                  failed
                      ? 'achievement.region_explorer.error'
                      : 'achievement.region_explorer.unavailable',
                ),
                style: AppTypography.caption,
              ),
              if (failed)
                TextButton(
                  onPressed: controller.retrySelectedGeometry,
                  child: Text(context.tr('achievement.region_list.retry')),
                ),
            ],
          ),
      ],
    );
  }
}

class AchievementRegionSortControl extends StatelessWidget {
  const AchievementRegionSortControl({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final AchievementRegionSort value;
  final ValueChanged<AchievementRegionSort> onChanged;

  @override
  Widget build(BuildContext context) {
    return SegmentedButton<AchievementRegionSort>(
      expandedInsets: EdgeInsets.zero,
      showSelectedIcon: false,
      segments: [
        ButtonSegment(
          value: AchievementRegionSort.area,
          label: Text(context.tr('achievement.region_list.sort_area')),
        ),
        ButtonSegment(
          value: AchievementRegionSort.coverage,
          label: Text(context.tr('achievement.region_list.sort_coverage')),
        ),
      ],
      selected: {value},
      onSelectionChanged: (selected) => onChanged(selected.first),
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return context.appColors.softGreen;
          }
          return context.appColors.surfaceColor;
        }),
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return context.appColors.deepGreen;
          }
          return context.appColors.mutedInkColor;
        }),
        side: WidgetStatePropertyAll(
          BorderSide(color: context.appColors.lineColor),
        ),
        textStyle: const WidgetStatePropertyAll(AppTypography.label),
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}

class _RegionAreaListTile extends StatelessWidget {
  const _RegionAreaListTile({
    required this.item,
    required this.showIcon,
    required this.reserveChevronSpace,
    required this.hasChildren,
    required this.onTap,
  });

  final RegionAreaSummary item;
  final bool hasChildren;
  final VoidCallback onTap;
  final bool showIcon;
  final bool reserveChevronSpace;

  Widget _metrics(BuildContext context) {
    final area = item.formattedVisitedArea(context);
    final muted = context.appColors.mutedInkColor;
    // Keep the two values together when a long name needs its own line.
    return OverflowBar(
      alignment: MainAxisAlignment.spaceBetween,
      spacing: 10,
      overflowSpacing: 4,
      children: [
        Text(
          item.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTypography.subpageTitle.copyWith(
            color: context.appColors.inkColor,
            fontWeight: FontWeight.w700,
          ),
        ),
        _areaLine([
          Text(
            area.value,
            style: AppTypography.subpageTitle.copyWith(
              color: context.appColors.inkColor,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(width: 4),
          Text(area.unit, style: AppTypography.micro.copyWith(color: muted)),
          const SizedBox(width: 10),
          Text(
            item.coverageText,
            style: AppTypography.label.copyWith(color: muted),
          ),
        ]),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      button: true,
      label: context.tr(
        'achievement.region_explorer.select',
        args: [item.name],
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (showIcon) ...[
                  item.flagCountryCode == null
                      ? Container(
                          width: 42,
                          height: 42,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: context.appColors.softGreen,
                            border: Border.all(
                              color: context.appColors.lineColor,
                            ),
                          ),
                          child: Icon(
                            Icons.public_rounded,
                            color: context.appColors.deepGreen,
                            size: 23,
                          ),
                        )
                      : AchievementCountryFlagBadge(
                          countryCode: item.flagCountryCode!,
                        ),
                  const SizedBox(width: 12),
                ],
                Expanded(child: _metrics(context)),
                if (reserveChevronSpace) ...[
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 22,
                    child: !hasChildren
                        ? null
                        : Icon(
                            Icons.chevron_right_rounded,
                            color: context.appColors.mutedInkColor,
                            size: 22,
                          ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RegionAreaListSkeleton extends StatelessWidget {
  const _RegionAreaListSkeleton({
    required this.showIcons,
    required this.showChevron,
  });

  final bool showIcons;
  final bool showChevron;

  @override
  Widget build(BuildContext context) {
    return OptionCard(
      useSafeArea: false,
      children: [
        for (var i = 0; i < 6; i++)
          _RegionAreaListSkeletonTile(
            showIcon: showIcons,
            showChevron: showChevron,
          ),
      ],
    );
  }
}

class _RegionAreaListSkeletonTile extends StatelessWidget {
  const _RegionAreaListSkeletonTile({
    required this.showIcon,
    required this.showChevron,
  });

  final bool showIcon;
  final bool showChevron;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Row(
        children: [
          if (showIcon) ...[
            const AchievementSkeletonBlock(
              backgroundAlpha: 0.78,
              width: 42,
              height: 42,
              radius: 999,
            ),
            const SizedBox(width: 12),
          ],
          const Expanded(
            child: OverflowBar(
              alignment: MainAxisAlignment.spaceBetween,
              spacing: 10,
              overflowSpacing: 4,
              children: [
                AchievementSkeletonBlock(
                  backgroundAlpha: 0.78,
                  width: 82,
                  height: 16,
                ),
                AchievementSkeletonBlock(
                  backgroundAlpha: 0.78,
                  width: 124,
                  height: 14,
                ),
              ],
            ),
          ),
          if (showChevron) ...[
            const SizedBox(width: 8),
            const AchievementSkeletonBlock(
              backgroundAlpha: 0.78,
              width: 22,
              height: 22,
            ),
          ],
        ],
      ),
    );
  }
}

class _RegionAreaListEmptyCard extends StatelessWidget {
  const _RegionAreaListEmptyCard({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return OptionCard(
      useSafeArea: false,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: AppTypography.supporting.copyWith(
              color: context.appColors.mutedInkColor,
            ),
          ),
        ),
      ],
    );
  }
}

class _RegionAreaListErrorCard extends StatelessWidget {
  const _RegionAreaListErrorCard({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return OptionCard(
      useSafeArea: false,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
          child: Column(
            children: [
              Text(
                context.tr('achievement.region_list.error'),
                textAlign: TextAlign.center,
                style: AppTypography.supporting.copyWith(
                  color: context.appColors.mutedInkColor,
                ),
              ),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(context.tr('achievement.region_list.retry')),
                style: OutlinedButton.styleFrom(
                  foregroundColor: context.appColors.deepGreen,
                  side: BorderSide(color: context.appColors.primaryGreen),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
