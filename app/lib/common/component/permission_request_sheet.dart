import 'dart:async';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;

import 'package:memolanes/theme/app_colors.dart';

import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/common/component/app_button.dart';
import 'package:memolanes/common/component/app_dialog.dart';
import 'package:geolocator/geolocator.dart';
import 'package:memolanes/common/component/setup_tile.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/common/service/permission_service.dart';
import 'package:memolanes/common/utils.dart';
import 'package:memolanes/constants/app_typography.dart';
import 'package:permission_handler/permission_handler.dart';

bool get _isAndroid => defaultTargetPlatform == TargetPlatform.android;

/// Shows the unified permission request card (layout + copy only).
///
/// Completes after the sheet is closed.
Future<void> showPermissionRequestSheet(
  BuildContext context, {
  bool autoClose = true,
}) async {
  final permissions = PermissionService();
  unawaited(permissions.logPermissionState('sheet_open'));
  await showAppDialog<void>(
    context,
    builder: (_) => PermissionRequestSheetContent(
      autoClose: autoClose,
      permissions: permissions,
    ),
  );
  await permissions.logPermissionState('sheet_close');
}

class PermissionRequestSheetContent extends StatefulWidget {
  const PermissionRequestSheetContent({
    super.key,
    required this.autoClose,
    required this.permissions,
  });

  final PermissionService permissions;

  final bool autoClose;

  @override
  State<PermissionRequestSheetContent> createState() =>
      _PermissionRequestSheetContentState();
}

class _PermissionRequestSheetContentState
    extends State<PermissionRequestSheetContent>
    with WidgetsBindingObserver {
  PermissionService get _permissions => widget.permissions;

  PermissionTileStatus _location = const PermissionTileStatus(granted: false);
  PermissionTileStatus _battery = const PermissionTileStatus(granted: false);
  PermissionTileStatus _notification = const PermissionTileStatus(
    granted: false,
  );
  PermissionTileStatus _motion = const PermissionTileStatus(granted: false);
  bool _isClosing = false;

  Future<void> _showBatteryRationaleDialog() async {
    if (!mounted) return;
    await showCommonDialog(
      context,
      context.tr('location_service.battery_optimization_reason'),
    );
  }

  Future<void> _showNotificationRationaleDialog() async {
    if (!mounted) return;
    await showCommonDialog(
      context,
      context.tr('unexpected_exit_notification.notification_permission_reason'),
    );
  }

  Future<void> _showMotionRationaleDialog() async {
    if (!mounted) return;
    await showCommonDialog(
      context,
      context.tr('permission_sheet.motion_permission_reason'),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshStatus(closeIfComplete: true);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Some special permissions (e.g. ignoreBatteryOptimizations) report stale
      // status immediately after resume. Delay to let the system sync.
      Future.delayed(const Duration(milliseconds: 200), () {
        _refreshStatus(closeIfComplete: true);
      });
    }
  }

  Future<void> _refreshStatus({bool closeIfComplete = false}) async {
    if (_isClosing) return;
    final s = await _permissions.readPermissionSnapshot();
    if (!mounted || _isClosing) return;
    setState(() {
      _location = s.location;
      _battery = s.battery;
      _notification = s.notification;
      _motion = s.motion;
    });
    if (closeIfComplete && widget.autoClose && _allPermissionsGranted) {
      _closeSheet();
    }
  }

  bool get _allPermissionsGranted =>
      _location.granted &&
      (!_isAndroid || _battery.granted) &&
      _notification.granted &&
      _motion.granted;

  void _closeSheet() {
    if (!mounted || _isClosing) return;

    _isClosing = true;
    if (!popCurrentRoute(context)) {
      log.warning(
        '[PermissionSheet] close failed: popCurrentRoute returned false',
      );
      _isClosing = false;
    }
  }

  Future<void> _applyEffects(List<PermissionEffect> effects) async {
    for (final e in effects) {
      if (!mounted) return;
      if (e.messageTrKey != null) {
        await showCommonDialog(context, context.tr(e.messageTrKey!));
      }
      if (!mounted) return;
      if (e.openAppSettings) {
        await openAppSettings();
      }
      if (!mounted) return;
      if (e.openLocationSettings) {
        await Geolocator.openLocationSettings();
      }
    }
  }

  Future<void> _requestLocation({bool closeIfComplete = true}) async {
    if (!mounted || _location.granted) return;
    final effects = await _permissions.runLocationRequest(
      confirmBackground: (opensSettings) async {
        if (!mounted || _isClosing) return false;
        return showCommonDialog(
          context,
          context.tr('location_service.background_disclosure'),
          title: context.tr('location_service.background_title'),
          hasCancel: true,
          cancelButtonText: context.tr('location_service.not_now'),
          confirmButtonText: context.tr(
            opensSettings
                ? 'location_service.go_to_settings'
                : 'common.continue',
          ),
        );
      },
    );
    await _applyEffects(effects);
    await _refreshStatus(closeIfComplete: closeIfComplete);
  }

  Future<void> _requestBattery({bool closeIfComplete = true}) async {
    if (!_isAndroid) return;
    if (_battery.granted) return;
    if (!mounted) return;
    final effects = await _permissions.runBatteryRequest();
    await _applyEffects(effects);
    await _refreshStatus(closeIfComplete: closeIfComplete);
  }

  Future<void> _requestNotification({bool closeIfComplete = true}) async {
    if (_notification.granted) return;
    if (!mounted) return;
    final effects = await _permissions.runNotificationRequest();
    await _applyEffects(effects);
    await _refreshStatus(closeIfComplete: closeIfComplete);
  }

  Future<void> _requestMotion({bool closeIfComplete = true}) async {
    if (_motion.granted || !mounted) {
      return;
    }
    final effects = await _permissions.runMotionRequest();
    await _applyEffects(effects);
    await _refreshStatus(closeIfComplete: closeIfComplete);
  }

  Future<void> _onEnableAll() async {
    await _refreshStatus();
    if (!mounted) return;
    if (!_location.granted) await _requestLocation(closeIfComplete: false);
    if (!mounted) return;
    if (!_motion.permanentlyDenied) {
      await _requestMotion(closeIfComplete: false);
    }
    if (!mounted) return;
    if (_isAndroid && !_battery.granted) {
      await _requestBattery(closeIfComplete: false);
    }
    if (!mounted) return;
    if (!_notification.granted) {
      await _requestNotification(closeIfComplete: false);
    }
    if (mounted && widget.autoClose) _closeSheet();
  }

  @override
  Widget build(BuildContext context) {
    return AppDialogContent(
      title: context.tr("permission_sheet.title"),

      leading: IconButton(
        icon: Icon(
          Icons.arrow_back_ios,
          color: context.appColors.deepGreen,
          size: 20,
        ),
        onPressed: _closeSheet,
        style: IconButton.styleFrom(
          padding: const EdgeInsets.all(8),
          minimumSize: const Size(40, 40),
        ),
      ),
      actions: AppDialogActions(
        children: [
          AppButton(
            label: context.tr(
              widget.autoClose
                  ? 'permission_sheet.skip'
                  : 'permission_sheet.close',
            ),
            labelMaxLines: 2,
            onPressed: _closeSheet,
            variant: AppButtonVariant.secondary,
          ),
          if (!_allPermissionsGranted)
            AppButton(
              label: context.tr("permission_sheet.enable_all"),
              labelMaxLines: 2,
              onPressed: _onEnableAll,
            ),
        ],
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
      child: Column(
        children: [
          _PermissionTile(
            icon: Icons.location_on,
            title: context.tr("permission_sheet.location_title"),
            description: context.tr('permission_sheet.location_desc'),
            status: _location,
            onTap: _requestLocation,
            onRationaleTap: () => showCommonDialog(
              context,
              context.tr('location_service.background_disclosure'),
              title: context.tr('location_service.background_title'),
            ),
          ),
          _PermissionTile(
            icon: Icons.directions_walk,
            title: context.tr('permission_sheet.motion_title'),
            description: context.tr(
              'permission_sheet.motion_permission_reason',
            ),
            status: _motion,
            onTap: _requestMotion,
            onRationaleTap: _showMotionRationaleDialog,
          ),
          if (_isAndroid)
            _PermissionTile(
              icon: Icons.battery_charging_full,
              title: context.tr("permission_sheet.battery_title"),
              description: context.tr("permission_sheet.battery_desc"),
              status: _battery,
              onTap: _requestBattery,
              onRationaleTap: _showBatteryRationaleDialog,
            ),
          _PermissionTile(
            icon: Icons.notifications_outlined,
            title: context.tr("permission_sheet.notification_title"),
            description: context.tr("permission_sheet.notification_desc"),
            status: _notification,
            onTap: _requestNotification,
            onRationaleTap: _showNotificationRationaleDialog,
          ),
        ],
      ),
    );
  }
}

class _PermissionTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String description;
  final PermissionTileStatus status;
  final VoidCallback onTap;
  final VoidCallback? onRationaleTap;

  const _PermissionTile({
    required this.icon,
    required this.title,
    required this.description,
    required this.status,
    required this.onTap,
    this.onRationaleTap,
  });

  @override
  Widget build(BuildContext context) {
    return SetupTile(
      icon: icon,
      title: title,
      subtitle: description,
      onTap: onTap,
      titleTrailing: onRationaleTap == null
          ? null
          : _PermissionInfoIcon(onTap: onRationaleTap!),
      extraContent: status.permanentlyDenied
          ? Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: onTap,
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: context.appColors.deepGreen,
                  ),
                  child: Text(
                    context.tr('permission_sheet.open_system_settings'),
                    style: AppTypography.supporting.copyWith(
                      fontWeight: FontWeight.w600,
                      decoration: TextDecoration.underline,
                      decorationColor: context.appColors.deepGreen,
                    ),
                  ),
                ),
              ),
            )
          : null,
      trailing: _PermissionStatusIndicator(
        isGranted: status.granted,
        isDenied: status.denied || status.permanentlyDenied,
        onTap: status.granted ? null : onTap,
      ),
    );
  }
}

class _PermissionStatusIndicator extends StatelessWidget {
  final bool isGranted;
  final bool isDenied;
  final VoidCallback? onTap;

  const _PermissionStatusIndicator({
    required this.isGranted,
    required this.isDenied,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    if (isGranted) {
      return SizedBox(
        width: 52,
        height: 40,
        child: Center(
          child: Icon(
            Icons.check_circle,
            color: context.appColors.deepGreen,
            size: 24,
          ),
        ),
      );
    }

    if (isDenied) {
      return SizedBox(
        width: 52,
        height: 40,
        child: Center(
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(999),
            child: Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: context.appColors.dangerColor.withValues(alpha: 0.12),
                shape: BoxShape.circle,
                border: Border.all(
                  color: context.appColors.dangerColor.withValues(alpha: 0.75),
                ),
              ),
              alignment: Alignment.center,
              child: Icon(
                Icons.close,
                color: context.appColors.dangerColor,
                size: 18,
              ),
            ),
          ),
        ),
      );
    }

    final label = context.tr('permission_sheet.allow');

    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 52, minHeight: 40),
      child: Center(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(999),
          child: Container(
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: context.appColors.deepGreen.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: context.appColors.deepGreen.withValues(alpha: 0.75),
              ),
            ),
            alignment: Alignment.center,
            child: Text(
              label,
              style: AppTypography.label.copyWith(
                color: context.appColors.deepGreen,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PermissionInfoIcon extends StatelessWidget {
  const _PermissionInfoIcon({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Icon(
        Icons.info_outline,
        size: 18.0,
        color: context.appColors.mutedInkColor,
      ),
    );
  }
}
