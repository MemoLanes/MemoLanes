import 'package:country_flags/country_flags.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/common/achievement_regions.dart';
import 'package:memolanes/common/component/app_menu.dart';
import 'package:memolanes/common/component/cards/option_card.dart';
import 'package:memolanes/constants/app_typography.dart';
import 'package:memolanes/src/rust/achievement/region.dart';
import 'package:memolanes/theme/app_colors.dart';

export 'package:memolanes/common/achievement_stats_store.dart'
    show AchievementAreaStats;

const achievementCardPadding = EdgeInsets.all(16);
const achievementHeaderInset = 24.0;
const _lightAchievementGoldSurfaceStart = Color(0xFFFFF7D9);
const _darkAchievementGoldSurfaceStart = Color(0xFF3A311B);
const _lightAchievementGoldSurfaceEnd = Color(0xFFF1E5B5);
const _darkAchievementGoldSurfaceEnd = Color(0xFF272619);

extension RegionEntityDisplay on RegionEntity {
  /// This region's localized display name for [worldviewId].
  ///
  /// This is the one sanctioned place that unwraps `nameKey.value`: [RegionNameKey]
  /// is not a `String`, so `entity.nameKey.tr()` won't compile — a raw `.tr()`
  /// resolves the worldview-agnostic name and would silently skip a
  /// worldview-specific override (`<worldview>.<name_key>`, e.g. a disputed
  /// admin-1 name).
  String displayName(String worldviewId) {
    // Unwrap to the raw `.tr()` key here and nowhere else — the `RegionNameKey`
    // wrapper exists to make `entity.nameKey.tr()` uncompilable so callers can't
    // skip the worldview override; this method is the sanctioned exception.
    final key = nameKey.value;
    String? at(String k) => trExists(k) ? k.tr() : null;
    // Worldview-scoped override first, then the worldview-agnostic name, then the
    // ISO code, then the raw key — never blank.
    return at('$worldviewId.$key') ?? at(key) ?? isoA3Eh ?? key;
  }

  double get _visitedKm2 => visitedAreaM2.toDouble() / 1000000;
  double get _totalKm2 => totalAreaM2.toDouble() / 1000000;

  FormattedArea formattedVisitedArea(BuildContext context) =>
      formatArea(context, _visitedKm2, fractionDigits: 2);

  FormattedArea formattedTotalArea(BuildContext context) =>
      formatArea(context, _totalKm2, fractionDigits: 2);

  String get coverageText =>
      formatPercent(areaFraction(_visitedKm2, _totalKm2), fractionDigits: 3);
}

class FormattedArea {
  const FormattedArea({required this.value, required this.unit});

  final String value;
  final String unit;

  String get text => '$value $unit';
}

final _compactEnglishArea = NumberFormat.compact(locale: 'en');

FormattedArea formatArea(
  BuildContext context,
  double km2, {
  int? fractionDigits,
}) {
  String formatValue(double value) => fractionDigits == null
      ? _formatNumberWithinDigits(value)
      : value.toStringAsFixed(fractionDigits);

  if (!km2.isFinite || km2 <= 0) {
    return FormattedArea(
      value: formatValue(0),
      unit: context.tr('achievement.area_units.square_meters'),
    );
  }

  if (km2 < 0.01) {
    return FormattedArea(
      value: formatValue(km2 * 1000000),
      unit: context.tr('achievement.area_units.square_meters'),
    );
  }

  final language = context.locale.languageCode;
  if (language == 'zh' && km2 >= 99999.5) {
    return FormattedArea(
      value: formatValue(km2 / 10000),
      unit: context.tr('achievement.area_units.ten_thousand_square_kilometers'),
    );
  }

  return FormattedArea(
    value: language == 'en' && km2 >= 1000
        ? _compactEnglishArea.format(km2)
        : formatValue(km2),
    unit: context.tr('achievement.area_units.square_kilometers'),
  );
}

String _formatNumberWithinDigits(double value) {
  const maxDigits = 5;

  if (value >= 99999.5) {
    return '99999+';
  }

  final integerDigits = value.truncate().toString().length;
  final fractionDigits = (maxDigits - integerDigits).clamp(0, maxDigits);
  final fixed = value.toStringAsFixed(fractionDigits);

  if (!fixed.contains('.')) {
    return fixed;
  }

  return fixed.replaceFirst(RegExp(r'\.?0+$'), '');
}

String formatPercent(double value, {int fractionDigits = 1}) {
  return '${(value * 100).toStringAsFixed(fractionDigits)}%';
}

class AchievementCountryFlag extends StatelessWidget {
  const AchievementCountryFlag({
    super.key,
    required this.countryCode,
    required this.size,
  });

  final String countryCode;
  final double size;

  @override
  Widget build(BuildContext context) {
    final flagCode = FlagCode.fromCountryCode(countryCode);
    if (flagCode == null) {
      return _FallbackCountryFlag(countryCode: countryCode, size: size);
    }

    return CountryFlag.fromCountryCode(
      countryCode,
      theme: ImageTheme(width: size, height: size, shape: const Circle()),
    );
  }
}

/// Shared gold badge used wherever an achieved country flag is displayed.
class AchievementCountryFlagBadge extends StatelessWidget {
  const AchievementCountryFlagBadge({
    super.key,
    required this.countryCode,
    this.size = 42,
    this.flagSize = 36,
  });

  final String countryCode;
  final double size;
  final double flagSize;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          colors: [
            Color.lerp(
              _lightAchievementGoldSurfaceStart,
              _darkAchievementGoldSurfaceStart,
              context.appColors.darkProgress,
            )!,
            Color.lerp(
              _lightAchievementGoldSurfaceEnd,
              _darkAchievementGoldSurfaceEnd,
              context.appColors.darkProgress,
            )!,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        boxShadow: [
          BoxShadow(
            color: context.appColors.achievementGoldColor.withValues(
              alpha: 0.25,
            ),
            blurRadius: 6,
          ),
        ],
      ),
      child: AchievementCountryFlag(countryCode: countryCode, size: flagSize),
    );
  }
}

class _FallbackCountryFlag extends StatelessWidget {
  const _FallbackCountryFlag({required this.countryCode, required this.size});

  final String countryCode;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: context.appColors.canvasColor,
        border: Border.all(color: context.appColors.lineColor),
      ),
      child: Icon(
        Icons.public_rounded,
        color: context.appColors.mutedInkColor,
        size: size * 0.54,
      ),
    );
  }
}

/// Fade only the edges where more scrollable content is hidden.
class AchievementScrollFade extends StatefulWidget {
  const AchievementScrollFade({super.key, required this.child});

  final Widget child;

  @override
  State<AchievementScrollFade> createState() => _AchievementScrollFadeState();
}

class _AchievementScrollFadeState extends State<AchievementScrollFade> {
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

  Widget _fade({required bool bottom}) {
    final color = context.appColors.canvasColor;
    return Positioned(
      top: bottom ? null : 0,
      bottom: bottom ? 0 : null,
      left: 1,
      right: 1,
      height: bottom ? _bottomHeight : _topHeight,
      child: IgnorePointer(
        child: DecoratedBox(
          key: ValueKey(
            bottom ? 'achievement-bottom-fade' : 'achievement-top-fade',
          ),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: bottom ? Alignment.bottomCenter : Alignment.topCenter,
              end: bottom ? Alignment.topCenter : Alignment.bottomCenter,
              colors: [
                color.withValues(alpha: bottom ? _bottomOpacity : _topOpacity),
                color.withValues(alpha: 0),
              ],
            ),
          ),
        ),
      ),
    );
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
    return Stack(
      fit: StackFit.expand,
      children: [
        content,
        if (_topOpacity > 0) _fade(bottom: false),
        if (_bottomOpacity > 0) _fade(bottom: true),
      ],
    );
  }
}

class AchievementErrorCard extends StatelessWidget {
  const AchievementErrorCard({
    super.key,
    required this.title,
    required this.info,
    required this.message,
  });

  final String title;
  final String info;
  final String message;

  @override
  Widget build(BuildContext context) {
    return OptionCard(
      children: [
        Padding(
          padding: achievementCardPadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AchievementCardTitleRow(title: title, info: info),
              const SizedBox(height: 12),
              Text(
                message,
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

class AchievementCardTitleRow extends StatelessWidget {
  const AchievementCardTitleRow({
    super.key,
    required this.title,
    required this.info,
  });

  final String title;
  final String info;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.metricTitle.copyWith(
              color: context.appColors.inkColor,
            ),
          ),
        ),
        const SizedBox(width: 4),
        AppMenu(
          menuBuilder: (context) => Text(
            info,
            style: AppTypography.supporting.copyWith(
              color: context.appColors.inkColor,
            ),
          ),
          position: AppMenuPosition.top,
          offset: const Offset(0, 8),
          surfaceBuilder: (context, child) => AppMenuSurface(
            radius: 16,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            backgroundColor: context.appColors.surfaceColor,
            child: child,
          ),
          child: Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
              Icons.info_outline_rounded,
              color: context.appColors.mutedInkColor,
              size: 18,
            ),
          ),
        ),
      ],
    );
  }
}

class AchievementProgressLine extends StatelessWidget {
  const AchievementProgressLine({
    super.key,
    required this.progress,
    required this.accent,
    this.height = 8,
  });

  final double progress;
  final Color accent;
  final double height;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: SizedBox(
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: context.appColors.lineColor),
            FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: progress,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: [
                    BoxShadow(
                      color: accent.withValues(alpha: 0.45),
                      blurRadius: 10,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Placeholder geometry shared by achievement cards and region lists.
class AchievementSkeletonBlock extends StatelessWidget {
  const AchievementSkeletonBlock({
    super.key,
    required this.width,
    required this.height,
    this.radius = 6,
    this.alignment,
    this.backgroundAlpha,
  });

  final double width;
  final double height;
  final double radius;
  final Alignment? alignment;
  final double? backgroundAlpha;

  @override
  Widget build(BuildContext context) {
    final color = context.appColors.lineColor;
    final block = DecoratedBox(
      decoration: BoxDecoration(
        color: backgroundAlpha == null
            ? color
            : color.withValues(alpha: backgroundAlpha),
        borderRadius: BorderRadius.circular(radius),
      ),
      child: SizedBox(width: width, height: height),
    );
    return alignment == null
        ? block
        : Align(alignment: alignment!, child: block);
  }
}
