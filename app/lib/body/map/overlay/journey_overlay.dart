import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/common/component/map_overlay_panel.dart';
import 'package:memolanes/body/journey/journey_body.dart';
import 'package:memolanes/body/map/overlay/map_picker_card.dart';
import 'package:memolanes/src/rust/journey_header.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

/// Journeys keeps the current map visible without Record mode's three map
/// controls. Its picker is an in-page floating card, so the app navigation bar
/// remains visible and unobstructed below it.
class JourneyOverlay extends StatelessWidget {
  const JourneyOverlay({
    super.key,
    required this.onJourneySelected,
    required this.isLoading,
    required this.refreshRevision,
    this.detail,
  });

  final Future<void> Function(JourneyHeader journey) onJourneySelected;
  final bool isLoading;
  final int refreshRevision;
  final Widget? detail;

  @override
  Widget build(BuildContext context) => JourneyPickerOverlay(
    isLoading: isLoading,
    detail: detail,
    child: JourneyBody(
      onJourneySelected: onJourneySelected,
      refreshRevision: refreshRevision,
    ),
  );
}

class JourneyPickerOverlay extends StatelessWidget {
  const JourneyPickerOverlay({
    super.key,
    required this.child,
    this.isLoading = false,
    this.detail,
  });

  final Widget child;
  final bool isLoading;
  final Widget? detail;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Offstage(
          offstage: detail != null,
          child: Stack(
            children: [
              MapOverlayPanel.picker(
                child: PointerInterceptor(
                  child: MapPickerCard(
                    title: context.tr('journey.picker_title'),
                    icon: Icons.route_rounded,
                    loading: isLoading,
                    child: child,
                  ),
                ),
              ),
            ],
          ),
        ),
        ?detail,
      ],
    );
  }
}
