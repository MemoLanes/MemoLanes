import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:memolanes/common/app_haptics.dart';
import 'package:memolanes/common/component/app_menu.dart';
import 'package:memolanes/common/component/map_controls/map_floating_control.dart';
import 'package:memolanes/common/component/map_controls/map_popup_surface.dart';
import 'package:memolanes/common/journey_kind_visuals.dart';
import 'package:memolanes/common/main_map_layers.dart';
import 'package:memolanes/constants/app_typography.dart';
import 'package:memolanes/src/rust/api/api.dart' as api;
import 'package:memolanes/src/rust/journey_header.dart';
import 'package:memolanes/theme/app_colors.dart';
import 'package:provider/provider.dart';

class LayerButton extends StatefulWidget {
  const LayerButton({super.key});

  @override
  State<LayerButton> createState() => _LayerButtonState();
}

class _LayerButtonState extends State<LayerButton> {
  late MainMapLayers _layers;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _layers = context.watch<MainMapLayers>();
  }

  void _toggle(LayerOption option) {
    AppHaptics.selection();
    _layers.toggle(option);
  }

  @override
  void dispose() {
    _layers.flush();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppMenu(
      menuBuilder: (_) =>
          LayerPopupContent(filter: _layers.selection, onToggle: _toggle),
      position: AppMenuPosition.side,
      offset: const Offset(16, 0),
      surfaceBuilder: (_, child) => MapPopupSurface(child: child),
      child: const MapFloatingControl(child: Center(child: Icon(Icons.layers))),
    );
  }
}

class LayerPopupContent extends StatelessWidget {
  const LayerPopupContent({
    super.key,
    required this.filter,
    required this.onToggle,
  });

  final api.LayerFilter filter;
  final ValueChanged<LayerOption> onToggle;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildItem(
          context,
          LayerOption.current,
          context.tr("journey_kind.current"),
          FontAwesomeIcons.locationDot,
        ),
        _buildItem(
          context,
          LayerOption.default_,
          context.tr("journey_kind.default"),
          journeyKindIconData(JourneyKind.defaultKind),
        ),
        _buildItem(
          context,
          LayerOption.flight,
          context.tr("journey_kind.flight"),
          journeyKindIconData(JourneyKind.flight),
        ),
      ],
    );
  }

  Widget _buildItem(
    BuildContext context,
    LayerOption layerOption,
    String text,
    FaIconData icon,
  ) {
    final isActive = switch (layerOption) {
      LayerOption.current => filter.currentJourney,
      LayerOption.default_ => filter.defaultKind,
      LayerOption.flight => filter.flightKind,
    };

    return InkWell(
      onTap: () => onToggle(layerOption),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 20,
              child: Center(
                child: FaIcon(
                  icon,
                  color: isActive
                      ? context.appColors.deepGreen
                      : context.appColors.mutedInkColor,
                  size: 16,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              text,
              style: AppTypography.itemTitle.copyWith(
                color: isActive
                    ? context.appColors.deepGreen
                    : context.appColors.mutedInkColor,
                fontWeight: isActive ? FontWeight.w700 : FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
