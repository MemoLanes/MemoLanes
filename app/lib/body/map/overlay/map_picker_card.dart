import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/journey/compact_journey_info_card.dart';
import 'package:memolanes/constants/app_typography.dart';
import 'package:memolanes/theme/app_colors.dart';

/// Floating browser panel shared by Journeys and Achievements.
class MapPickerCard extends StatelessWidget {
  const MapPickerCard({
    super.key,
    required this.title,
    required this.icon,
    this.headerBuilder,
    this.loading = false,
    required this.child,
  });

  final String title;
  final IconData icon;
  final Widget Function(Widget title)? headerBuilder;
  final bool loading;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final heading = Row(
      children: [
        Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: colors.softGreen,
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 17, color: colors.deepGreen),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            title,
            maxLines: headerBuilder == null ? null : 1,
            overflow: headerBuilder == null ? null : TextOverflow.ellipsis,
            style: AppTypography.surfaceTitle.copyWith(color: colors.deepGreen),
          ),
        ),
      ],
    );
    return JourneyInfoPanelSurface(
      backgroundAlpha: 0.76,
      child: Stack(
        children: [
          Column(
            mainAxisSize: headerBuilder == null
                ? MainAxisSize.max
                : MainAxisSize.min,
            children: [
              headerBuilder?.call(heading) ??
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 10, 18, 8),
                    child: heading,
                  ),
              Divider(height: 1, color: colors.lineColor.withValues(alpha: .9)),
              Flexible(child: child),
            ],
          ),
          if (loading)
            Positioned.fill(
              child: ColoredBox(
                color: colors.surfaceColor.withValues(alpha: .42),
                child: Center(
                  child: CircularProgressIndicator(color: colors.deepGreen),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
