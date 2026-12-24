import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/settings/location_service_settings.dart';
import 'package:memolanes/body/settings/settings_section.dart';
import 'package:memolanes/common/component/capsule_style_app_bar.dart';
import 'package:memolanes/common/component/tiles/label_tile.dart';
import 'package:memolanes/common/component/tiles/label_tile_content.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/common/utils.dart';
import 'package:memolanes/utils/nav_helper.dart';
import 'package:provider/provider.dart';

import 'debug_menu.dart';
import 'render_diagnostics.dart';
import 'tracelet_motion_debug_page.dart';

class DebugSettingsPage extends StatelessWidget {
  const DebugSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: CapsuleStyleAppBar(
        title: context.tr('general.advanced_settings.debug.title'),
      ),
      body: SettingsPageLayout(
        children: [
          SettingsSection(
            title: context.tr('settings.groups.diagnostics'),
            children: [
              SettingsTile(
                label: context.tr('general.advanced_settings.debug.show_menu'),
                position: LabelTilePosition.top,
                trailing: Switch(
                  value: debugMenuVisible,
                  onChanged: (visible) {
                    if (!setDebugMenuVisible(visible)) return;
                    popCurrentRoute(context);
                  },
                ),
              ),
              locationBackendSettingsTile(
                context,
                context.watch<GpsManager>(),
                editable: true,
              ),
              SettingsTile(
                label: context.tr(
                  'general.advanced_settings.render_diagnostics',
                ),
                position: LabelTilePosition.middle,
                trailing: const LabelTileContent(showArrow: true),
                onTap: () =>
                    navigatorPush(context, page: const RenderDiagnosticsPage()),
              ),
              SettingsTile(
                label: context.tr(
                  'general.advanced_settings.debug.motion.title',
                ),
                position: LabelTilePosition.bottom,
                bottom: false,
                trailing: const LabelTileContent(showArrow: true),
                onTap: () => navigatorPush(
                  context,
                  page: const TraceletMotionDebugPage(),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
