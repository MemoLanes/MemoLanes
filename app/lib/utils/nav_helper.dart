import 'package:material_ui/material_ui.dart';
import 'package:memolanes/common/component/permission_request_sheet.dart';
import 'package:memolanes/common/loading_manager.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/common/mmkv_util.dart';
import 'package:memolanes/common/service/permission_service.dart';
import 'package:memolanes/src/rust/api/api.dart' as api;
import 'package:permission_handler/permission_handler.dart';

/// Root [Navigator] key shared across the app (dialogs, permission flow, share handler).
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

/// Unified navigation helpers.
///
/// All helpers here wrap the destination page with [GlobalPopScope] so that
/// back button / back gesture is blocked while global loading is active.
Future<T?> navigatorPush<T>(
  BuildContext context, {
  required Widget page,
  RouteSettings? settings,
  bool fullscreenDialog = false,
  bool maintainState = true,
  bool rootNavigator = false,
}) {
  return Navigator.of(context, rootNavigator: rootNavigator).push<T>(
    MaterialPageRoute<T>(
      builder: (_) => GlobalPopScope(child: page),
      settings: settings,
      fullscreenDialog: fullscreenDialog,
      maintainState: maintainState,
    ),
  );
}

// --- Permission sheet (needs [navigatorKey], kept out of [PermissionService]) ---

bool _startupPermissionSheetInProgress = false;

/// Existing iOS users can complete the motion upgrade during an ongoing journey.
Future<void> tryShowPermissionSheetIfFirstTime() async {
  if (_startupPermissionSheetInProgress) return;
  _startupPermissionSheetInProgress = true;
  try {
    log.info(
      '[PermissionFlow] startup permission sheet check started '
      'lifecycle=${WidgetsBinding.instance.lifecycleState}',
    );
    final permissions = PermissionService();
    if (permissions.isStartupSheetCompleted) {
      log.info(
        '[PermissionFlow] skip startup permission sheet: already completed',
      );
      return;
    }

    bool isInBackground() {
      final state = WidgetsBinding.instance.lifecycleState;
      // iOS cold launches and background shortcuts can both start inactive.
      // A sheet created by a shortcut is visible when the user opens the app.
      return permissions.supportsMotionPermission &&
          state != AppLifecycleState.resumed &&
          state != AppLifecycleState.inactive;
    }

    if (isInBackground()) return;

    final isMotionUpgrade =
        permissions.supportsMotionPermission &&
        permissions.startupSheetCompletedVersion == 1;
    if (!isMotionUpgrade &&
        (MMKVUtil.getBool(MMKVKey.isRecording) ||
            await api.hasOngoingJourney())) {
      log.info(
        '[PermissionFlow] defer startup permission sheet: ongoing journey',
      );
      return;
    }

    // TODO: Show Always location as a separate permission item in the sheet.
    if (isMotionUpgrade &&
        await Permission.location.isGranted &&
        !await Permission.locationAlways.isGranted) {
      final result = await Permission.locationAlways.request();
      log.info('[PermissionFlow] v2 Always location request result=$result');
      if (isInBackground()) return;
    }

    final needAny =
        (isMotionUpgrade && !await Permission.sensors.isGranted) ||
        await permissions.needAnyPermission();
    if (isInBackground()) return;
    if (needAny) {
      final context = navigatorKey.currentState?.context;
      if (context == null || !context.mounted) {
        log.warning(
          '[PermissionFlow] cannot show startup permission sheet: context unavailable',
        );
        return;
      }

      log.info('[PermissionFlow] showing startup permission sheet');
      await showPermissionRequestSheet(context);
    } else {
      log.info(
        '[PermissionFlow] skip startup permission sheet: no permission needed',
      );
    }

    if (permissions.supportsMotionPermission) {
      final hasMotion = await Permission.sensors.isGranted;
      if (isInBackground()) return;
      if (!hasMotion &&
          !MMKVUtil.putBool(MMKVKey.smartPowerSavingEnabled, false)) {
        throw StateError('Could not save disabled smart power saving');
      }
    }
    permissions.markStartupSheetCompleted();
  } catch (e, s) {
    log.error("[NavHelper] tryShowPermissionSheetIfFirstTime $e", s);
  } finally {
    _startupPermissionSheetInProgress = false;
  }
}

/// User-driven (e.g. record / map): location is required, while notification
/// and battery permissions are optional follow-ups handled by the sheet.
Future<bool> checkAndRequestPermission() async {
  try {
    final svc = PermissionService();
    if (await svc.checkLocationPermission()) {
      return true;
    }

    final context = navigatorKey.currentState?.context;
    if (context == null || !context.mounted) {
      final hasLocation = await svc.checkLocationPermission();
      log.warning(
        '[PermissionFlow] cannot show user-driven permission sheet: '
        'context unavailable hasLocation=$hasLocation',
      );
      return hasLocation;
    }

    log.info('[PermissionFlow] showing user-driven permission sheet');
    await showPermissionRequestSheet(context);
    final hasLocation = await svc.checkLocationPermission();
    log.info(
      '[PermissionFlow] user-driven permission sheet closed '
      'hasLocation=$hasLocation',
    );
    return hasLocation;
  } catch (e, s) {
    log.error("[NavHelper] checkAndRequestPermission $e", s);
    return false;
  }
}
