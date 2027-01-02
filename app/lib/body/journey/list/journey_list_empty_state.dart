import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/common/component/app_button.dart';
import 'package:memolanes/common/component/cards/empty_state_card.dart';

enum JourneyListEmptyType { all, filtered, day }

class JourneyListEmptyState extends StatelessWidget {
  final JourneyListEmptyType type;
  final bool topAligned;
  final VoidCallback? onShowAll;
  final bool compact;

  const JourneyListEmptyState({
    super.key,
    required this.type,
    this.topAligned = false,
    this.onShowAll,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final (titleKey, descriptionKey, icon) = switch (type) {
      JourneyListEmptyType.all => (
        'journey.list.empty_all_title',
        'journey.list.empty_all_description',
        Icons.explore_outlined,
      ),
      JourneyListEmptyType.filtered => (
        'journey.list.empty_filtered_title',
        'journey.list.empty_filtered_description',
        Icons.layers_clear_outlined,
      ),
      JourneyListEmptyType.day => (
        'journey.list.empty_day_title',
        'journey.list.empty_day_description',
        Icons.calendar_month_outlined,
      ),
    };

    return Align(
      alignment: topAligned ? Alignment.topCenter : Alignment.center,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          compact ? 8 : 24,
          topAligned ? (compact ? 10 : 24) : 32,
          compact ? 8 : 24,
          compact ? 12 : 24,
        ),
        child: EmptyStateCard(
          compact: compact,
          icon: icon,
          title: context.tr(titleKey),
          description: context.tr(descriptionKey),
          action: onShowAll == null
              ? null
              : AppButton(
                  onPressed: onShowAll,
                  icon: Icons.layers_outlined,
                  size: compact ? AppButtonSize.compact : AppButtonSize.regular,
                  label: context.tr('journey.list.show_all_layers'),
                ),
        ),
      ),
    );
  }
}
