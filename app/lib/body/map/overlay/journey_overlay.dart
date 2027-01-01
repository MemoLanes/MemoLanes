import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/map/journey_flow_controller.dart';
import 'package:memolanes/common/app_layout.dart';
import 'package:memolanes/common/component/collapsible_map_panel.dart';

/// The onboarding preview has no live journey flow and stays at the bottom.
class JourneyOverlay extends StatelessWidget {
  const JourneyOverlay({
    super.key,
    this.controller,
    this.detail,
    required this.child,
  });

  final JourneyFlowController? controller;
  final Widget? detail;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final flow = controller;
    final opening = flow?.phase == JourneyPhase.opening;
    return Stack(
      children: [
        // Retain the calendar and scroll position while viewing a journey.
        Offstage(
          offstage: detail != null,
          child: ExcludeFocus(
            excluding: detail != null || opening,
            child: Stack(
              children: [
                CollapsibleMapPanel(
                  split: flow == null
                      ? null
                      : AppLayoutScope.of(context).mapPanelSplit,
                  collapsed: flow?.pickerCollapsed ?? false,
                  onToggleCollapsed: flow?.togglePickerCollapsed,
                  icon: Icons.route_rounded,
                  title: context.tr('journey.picker_title'),
                  isLoading: opening,
                  child: child,
                ),
              ],
            ),
          ),
        ),
        ?detail,
      ],
    );
  }
}
