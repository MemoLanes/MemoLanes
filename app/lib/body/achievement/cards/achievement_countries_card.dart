import 'dart:math' as math;

import 'package:memolanes/theme/app_colors.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/achievement/shared/achievement_common.dart';
import 'package:memolanes/common/achievement_stats_store.dart';
import 'package:memolanes/common/component/cards/option_card.dart';
import 'package:memolanes/constants/app_typography.dart';
import 'package:memolanes/src/rust/api/achievement.dart' show GeoEntityId;
import 'package:provider/provider.dart';

// Preserve a readable flag/name item in the space supplied by OptionCard.
int _countryColumns(BoxConstraints constraints) => math.max(
  1,
  ((constraints.maxWidth - achievementCardPadding.horizontal) / 60).floor(),
);
const _countryItemHeight = 82.0;
const _countryRowSpacing = 6.0;
const _countryItemVerticalPadding = 2.0;
const _countryFlagSize = 42.0;
const _countryNameTopSpacing = 4.0;
const _countryNameSlotHeight = 30.0;
const _countryNameWidthFactor = 0.9;

class AchievementCountriesCard extends StatelessWidget {
  const AchievementCountriesCard({
    super.key,
    required this.onOpenExplorer,
    required this.onOpenCountry,
    required this.worldviewId,
  });

  final String worldviewId;
  final VoidCallback onOpenExplorer;
  final ValueChanged<GeoEntityId> onOpenCountry;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AchievementStatsStore>();

    if (!store.hasCountryStats) {
      if (store.isCountryStatsLoading) {
        return const _CountriesSkeletonCard();
      }
      if (store.countryStatsError != null) {
        return const _CountriesErrorCard();
      }
    }

    final countries = store.countries;
    return OptionCard.builder(
      embedded: true,
      useSafeArea: false,
      contentBuilder: (context, constraints) {
        return [
          Padding(
            padding: achievementCardPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AchievementCountriesHeader(
                  count: countries.length,
                  hasCountries: countries.isNotEmpty,
                  onOpenExplorer: onOpenExplorer,
                ),
                const SizedBox(height: 18),
                if (countries.isEmpty)
                  const _CountriesEmptyState()
                else
                  _CountriesGrid(
                    countries: countries,
                    worldviewId: worldviewId,
                    onOpenCountry: onOpenCountry,
                    columnCount: _countryColumns(constraints),
                  ),
              ],
            ),
          ),
        ];
      },
    );
  }
}

class _CountriesErrorCard extends StatelessWidget {
  const _CountriesErrorCard();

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
                title: context.tr('achievement.countries.title'),
                info: context.tr('achievement.countries.note'),
              ),
              const SizedBox(height: 12),
              Text(
                context.tr('achievement.countries.error'),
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

class AchievementCountriesHeader extends StatelessWidget {
  const AchievementCountriesHeader({
    super.key,
    required this.count,
    required this.hasCountries,
    required this.onOpenExplorer,
  });

  final VoidCallback onOpenExplorer;
  final int count;
  final bool hasCountries;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: AchievementCardTitleRow(
                title: context.tr('achievement.countries.title'),
                info: context.tr('achievement.countries.note'),
              ),
            ),
            if (hasCountries) ...[
              const SizedBox(width: 8),
              TextButton.icon(
                onPressed: onOpenExplorer,
                icon: const Icon(Icons.arrow_forward_rounded, size: 16),
                label: Text(context.tr('achievement.region_list.view_all')),
                style: TextButton.styleFrom(
                  foregroundColor: context.appColors.achievementGoldColor,
                  textStyle: AppTypography.sectionLabel.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),
        Text(
          context.tr(
            'achievement.countries.description',
            args: [count.toString()],
          ),
          style: AppTypography.body.copyWith(
            color: context.appColors.mutedInkColor,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}

class _CountriesGrid extends StatelessWidget {
  const _CountriesGrid({
    required this.countries,
    required this.worldviewId,
    required this.columnCount,
    required this.onOpenCountry,
  });

  final int columnCount;
  final String worldviewId;

  final List<AchievementCountryStats> countries;
  final ValueChanged<GeoEntityId> onOpenCountry;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];

    for (var start = 0; start < countries.length; start += columnCount) {
      final rowCountries = countries.skip(start).take(columnCount).toList();
      rows.add(
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final country in rowCountries)
              Expanded(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: _countryItemHeight,
                  ),
                  child: _CountryFlagItem(
                    country: country,
                    name: country.entity.displayName(worldviewId),
                    onTap: () => onOpenCountry(country.entityId),
                  ),
                ),
              ),
            for (var i = rowCountries.length; i < columnCount; i++)
              const Expanded(child: SizedBox(height: _countryItemHeight)),
          ],
        ),
      );
      if (start + columnCount < countries.length) {
        rows.add(const SizedBox(height: _countryRowSpacing));
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows,
    );
  }
}

class _CountryFlagItem extends StatelessWidget {
  const _CountryFlagItem({
    required this.country,
    required this.name,
    required this.onTap,
  });

  final AchievementCountryStats country;
  final String name;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            vertical: _countryItemVerticalPadding,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AchievementCountryFlagBadge(
                countryCode: country.isoA3Eh ?? '',
                size: _countryFlagSize,
              ),
              const SizedBox(height: _countryNameTopSpacing),
              ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: _countryNameSlotHeight,
                ),
                child: FractionallySizedBox(
                  widthFactor: _countryNameWidthFactor,
                  child: _CountryNameText(name),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CountryNameText extends StatelessWidget {
  const _CountryNameText(this.name);

  final String name;

  @override
  Widget build(BuildContext context) {
    return Text(
      name,
      textAlign: TextAlign.center,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: AppTypography.micro.copyWith(color: context.appColors.inkColor),
    );
  }
}

class _CountriesEmptyState extends StatelessWidget {
  const _CountriesEmptyState();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Text(
        context.tr('achievement.countries.empty'),
        textAlign: TextAlign.center,
        style: AppTypography.supporting.copyWith(
          color: context.appColors.mutedInkColor,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

class _CountriesSkeletonCard extends StatelessWidget {
  const _CountriesSkeletonCard();

  @override
  Widget build(BuildContext context) {
    return OptionCard.builder(
      embedded: true,
      useSafeArea: false,
      contentBuilder: (context, constraints) {
        return [
          Padding(
            padding: achievementCardPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const AchievementSkeletonBlock(
                  alignment: Alignment.centerLeft,
                  width: 104,
                  height: 22,
                ),
                const SizedBox(height: 12),
                const AchievementSkeletonBlock(
                  alignment: Alignment.centerLeft,
                  width: 190,
                  height: 14,
                ),
                const SizedBox(height: 18),
                for (var row = 0; row < 2; row++) ...[
                  Row(
                    children: [
                      for (var i = 0; i < _countryColumns(constraints); i++)
                        const Expanded(
                          child: SizedBox(
                            height: _countryItemHeight,
                            child: _CountrySkeletonItem(),
                          ),
                        ),
                    ],
                  ),
                  if (row == 0) const SizedBox(height: _countryRowSpacing),
                ],
              ],
            ),
          ),
        ];
      },
    );
  }
}

class _CountrySkeletonItem extends StatelessWidget {
  const _CountrySkeletonItem();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: _countryItemVerticalPadding),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          AchievementSkeletonBlock(
            width: _countryFlagSize,
            height: _countryFlagSize,
            radius: 999,
            alignment: Alignment.center,
          ),
          SizedBox(height: _countryNameTopSpacing),
          SizedBox(
            height: _countryNameSlotHeight,
            child: FractionallySizedBox(
              widthFactor: _countryNameWidthFactor,
              child: Center(
                child: AchievementSkeletonBlock(
                  alignment: Alignment.centerLeft,
                  width: double.infinity,
                  height: 10,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
