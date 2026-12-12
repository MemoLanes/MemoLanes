import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/achievement/achievement_region_explorer_controller.dart';
import 'package:memolanes/body/achievement/achievement_region_sort.dart';
import 'package:memolanes/body/achievement/shared/achievement_common.dart';
import 'package:memolanes/common/component/cards/option_card.dart';
import 'package:memolanes/common/component/page_content_layout.dart';
import 'package:memolanes/constants/app_typography.dart';
import 'package:memolanes/src/rust/api/achievement.dart' show GeoEntityId;
import 'package:memolanes/theme/app_colors.dart';

class AchievementRegionList extends StatelessWidget {
  const AchievementRegionList({super.key, required this.controller});

  final AchievementRegionExplorerController controller;

  @override
  Widget build(BuildContext context) {
    final worldview = controller.worldviewManager.currentWorldview.id;
    final entity = controller.selectedEntity;
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        children: [
          if (controller.isGeometryLoading)
            const LinearProgressIndicator(minHeight: 2),
          if (entity != null)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: constraints.maxHeight * .4,
              ),
              child: _SelectedArea(
                controller: controller,
                item: RegionAreaSummary.fromEntity(
                  entity,
                  worldview,
                  showFlag: false,
                ),
              ),
            ),
          Expanded(
            child: controller.rows.isEmpty
                ? PageContentLayout(children: [_listPlaceholder(context)])
                : AchievementRegionRanking(
                    stage: controller.currentLevel,
                    worldview: worldview,
                    sort: controller.sortMode,
                    onSort: controller.changeSort,
                    onSelected: controller.select,
                  ),
          ),
        ],
      ),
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

class _SelectedArea extends StatelessWidget {
  const _SelectedArea({required this.controller, required this.item});
  final AchievementRegionExplorerController controller;
  final RegionAreaSummary item;

  @override
  Widget build(BuildContext context) {
    final canDrill =
        controller.rows[controller.selectedId]?.hasChildren == true;
    final missing = !controller.isGeometryLoading && controller.outline == null;
    final failed = controller.geometryError != null;
    final stats = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          item.coverageText,
          style: AppTypography.surfaceTitle.copyWith(
            color: context.appColors.deepGreen,
          ),
        ),
        Text(
          item.areaComparison(context),
          style: AppTypography.caption.copyWith(
            color: context.appColors.mutedInkColor,
          ),
        ),
      ],
    );
    return SingleChildScrollView(
      primary: false,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: stats),
              if (canDrill)
                Flexible(
                  child: TextButton.icon(
                    key: const ValueKey('achievement-subdivisions'),
                    iconAlignment: IconAlignment.end,
                    icon: const Icon(Icons.chevron_right_rounded, size: 18),
                    label: Text(
                      context.tr('achievement.region_explorer.children'),
                    ),
                    onPressed: controller.openSelectedChildren,
                  ),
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
      ),
    );
  }
}

class AchievementRegionRanking extends StatelessWidget {
  const AchievementRegionRanking({
    super.key,
    required this.stage,
    required this.worldview,
    required this.sort,
    required this.onSort,
    required this.onSelected,
  });

  final RegionCardLevel stage;
  final String worldview;
  final AchievementRegionSort sort;
  final ValueChanged<AchievementRegionSort> onSort;
  final ValueChanged<GeoEntityId> onSelected;

  @override
  Widget build(BuildContext context) {
    final showFlags = stage.parent == null;
    final reserveChevronSpace = stage.rows.values.any((row) => row.hasChildren);
    return PageContentLayout(
      key: PageStorageKey((stage.parent, sort)),
      children: [
        AchievementRegionSortControl(value: sort, onChanged: onSort),
        const SizedBox(height: 12),
        OptionCard(
          useSafeArea: false,
          children: [
            for (final row in stage.rows.entries)
              _RegionAreaListTile(
                item: RegionAreaSummary.fromEntity(
                  row.value,
                  worldview,
                  showFlag: showFlags,
                ),
                showIcon: showFlags,
                reserveChevronSpace: reserveChevronSpace,
                hasChildren: row.value.hasChildren,
                selected: row.key == stage.selected,
                onTap: () => onSelected(row.key),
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
    required this.selected,
    required this.onTap,
  });

  final RegionAreaSummary item;
  final bool hasChildren;
  final bool selected;
  final VoidCallback onTap;
  final bool showIcon;
  final bool reserveChevronSpace;

  Widget _metrics(BuildContext context, BoxConstraints constraints) {
    // The floating panel is narrower than a full page. Keep the original
    // alignment and only scale values that would crowd out the name or bar.
    final trailing = BoxConstraints(maxWidth: constraints.maxWidth * 0.6);
    final area = item.formattedArea(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                item.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.subpageTitle.copyWith(
                  color: context.appColors.inkColor,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 10),
            ConstrainedBox(
              constraints: trailing,
              child: _RegionAreaText(area: area),
            ),
          ],
        ),
        const SizedBox(height: 9),
        Row(
          children: [
            Expanded(
              child: AchievementProgressLine(
                progress: item.progress,
                accent: context.appColors.primaryGreen,
                height: 6,
              ),
            ),
            const SizedBox(width: 10),
            ConstrainedBox(
              constraints: trailing,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  item.coverageText,
                  style: AppTypography.label.copyWith(
                    color: context.appColors.mutedInkColor,
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      button: true,
      selected: selected,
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
                Expanded(child: LayoutBuilder(builder: _metrics)),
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
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: AchievementSkeletonBlock(
                          backgroundAlpha: 0.78,
                          width: 128,
                          height: 16,
                        ),
                      ),
                    ),
                    SizedBox(width: 10),
                    AchievementSkeletonBlock(
                      backgroundAlpha: 0.78,
                      width: 78,
                      height: 16,
                    ),
                  ],
                ),
                const SizedBox(height: 9),
                Row(
                  children: [
                    const Expanded(
                      child: AchievementSkeletonBlock(
                        backgroundAlpha: 0.78,
                        width: double.infinity,
                        height: 6,
                        radius: 999,
                      ),
                    ),
                    const SizedBox(width: 10),
                    const AchievementSkeletonBlock(
                      backgroundAlpha: 0.78,
                      width: 54,
                      height: 12,
                    ),
                  ],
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

class _RegionAreaText extends StatelessWidget {
  const _RegionAreaText({required this.area});

  final FormattedArea area;

  @override
  Widget build(BuildContext context) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerRight,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            area.value,
            style: AppTypography.subpageTitle.copyWith(
              color: context.appColors.inkColor,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(width: 4),
          Padding(
            padding: const EdgeInsets.only(bottom: 1),
            child: Text(
              area.unit,
              style: AppTypography.micro.copyWith(
                color: context.appColors.mutedInkColor,
              ),
            ),
          ),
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
