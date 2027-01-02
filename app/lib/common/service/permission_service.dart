import 'dart:async';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:geolocator/geolocator.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/common/mmkv_util.dart';
import 'package:permission_handler/permission_handler.dart';

/// Single side-effect step the UI layer should perform (dialogs / system pages).
/// No [BuildContext]: [showPermissionRequestSheet] applies these with [showCommonDialog] etc.
class PermissionEffect {
  final String? messageTrKey;
  final bool openAppSettings;
  final bool openLocationSettings;

  const PermissionEffect({
    this.messageTrKey,
    this.openAppSettings = false,
    this.openLocationSettings = false,
  });
}

class PermissionTileStatus {
  final bool granted;
  final bool denied;
  final bool permanentlyDenied;

  const PermissionTileStatus({
    required this.granted,
    this.denied = false,
    this.permanentlyDenied = false,
  });
}

/// Read-only view of OS + MMKV state for the permission sheet tiles.
class PermissionSnapshot {
  final PermissionTileStatus location;
  final PermissionTileStatus battery;
  final PermissionTileStatus notification;
  final PermissionTileStatus motion;

  const PermissionSnapshot({
    required this.location,
    required this.battery,
    required this.notification,
    required this.motion,
  });
}

/// Permission checks and request flows only — no Flutter UI.
class PermissionService {
  PermissionService._privateConstructor();

  static final PermissionService _instance =
      PermissionService._privateConstructor();

  factory PermissionService() => _instance;

  Permission get motionPermission =>
      defaultTargetPlatform == TargetPlatform.android
      ? Permission.activityRecognition
      : Permission.sensors;

  // Version 2 adds Motion & Fitness / Activity Recognition for Tracelet.
  static const int _startupSheetVersion = 2;

  int get startupSheetCompletedVersion {
    final legacy = MMKVUtil.getBool(MMKVKey.permissionSheetShown) ? 1 : 0;
    return MMKVUtil.getInt(
      MMKVKey.permissionSheetCompletedVersion,
      defaultValue: legacy,
    );
  }

  bool get isStartupSheetCompleted =>
      startupSheetCompletedVersion >= _startupSheetVersion;

  void markStartupSheetCompleted() {
    if (!MMKVUtil.putInt(
      MMKVKey.permissionSheetCompletedVersion,
      _startupSheetVersion,
    )) {
      throw StateError('Could not save the startup permission sheet version');
    }
  }

  Future<void> logPermissionState(String event) async {
    try {
      final locationServiceEnabled =
          await Geolocator.isLocationServiceEnabled();
      final locationStatus = await Permission.location.status;
      final locationAlwaysStatus = Platform.isIOS
          ? '${await Permission.locationAlways.status}'
          : 'n/a';
      final batteryOptimizationStatus = Platform.isAndroid
          ? '${await Permission.ignoreBatteryOptimizations.status}'
          : 'n/a';
      final notificationStatus = await Permission.notification.status;
      final motionStatus = await motionPermission.status;
      final permissionSheetShown = MMKVUtil.getBool(
        MMKVKey.permissionSheetShown,
        defaultValue: false,
      );
      final requestedLocation = MMKVUtil.getBool(
        MMKVKey.requestedLocation,
        defaultValue: false,
      );
      final requestedBatteryOptimization = MMKVUtil.getBool(
        MMKVKey.requestedBatteryOptimization,
        defaultValue: false,
      );
      final requestedNotification = MMKVUtil.getBool(
        MMKVKey.requestedNotification,
        defaultValue: false,
      );
      final requestedMotion = MMKVUtil.getBool(MMKVKey.requestedMotion);
      final unexpectedExitNotificationEnabled = MMKVUtil.getBool(
        MMKVKey.isUnexpectedExitNotificationEnabled,
        defaultValue: true,
      );

      log.info(
        '[PermissionState] event=$event '
        'os={locationServiceEnabled=$locationServiceEnabled '
        'location=$locationStatus locationAlways=$locationAlwaysStatus '
        'batteryOptimization=$batteryOptimizationStatus '
        'notification=$notificationStatus motion=$motionStatus} '
        'mmkv={permissionSheetShown=$permissionSheetShown '
        'permissionSheetCompletedVersion=$startupSheetCompletedVersion '
        'requestedLocation=$requestedLocation '
        'requestedBatteryOptimization=$requestedBatteryOptimization '
        'requestedNotification=$requestedNotification '
        'requestedMotion=$requestedMotion '
        'unexpectedExitNotificationEnabled='
        '$unexpectedExitNotificationEnabled}',
      );
    } catch (e, s) {
      log.error('[PermissionState] log failed event=$event $e', s);
    }
  }

  Future<PermissionSnapshot> readPermissionSnapshot() async {
    var locStatus = PermissionStatus.denied;
    var hasLocation = false;
    try {
      locStatus = await Permission.location.status;
      hasLocation =
          locStatus.isGranted && await Geolocator.isLocationServiceEnabled();
    } catch (error, stackTrace) {
      log.error(
        '[PermissionService] Location status unavailable: $error',
        stackTrace,
      );
    }
    final isAndroid = Platform.isAndroid;
    final batteryGranted =
        !isAndroid || await Permission.ignoreBatteryOptimizations.isGranted;
    final notificationStatus = await Permission.notification.status;
    final motionStatus = await motionPermission.status;
    final notificationGranted = notificationStatus.isGranted;
    final locationPermanentlyDenied = locStatus.isPermanentlyDenied;
    final notificationPermanentlyDenied =
        notificationStatus.isPermanentlyDenied;
    final motionPermanentlyDenied = motionStatus.isPermanentlyDenied;
    final locationRequested = MMKVUtil.getBool(
      MMKVKey.requestedLocation,
      defaultValue: false,
    );
    final batteryRequested = MMKVUtil.getBool(
      MMKVKey.requestedBatteryOptimization,
      defaultValue: false,
    );
    final notificationRequested = MMKVUtil.getBool(
      MMKVKey.requestedNotification,
      defaultValue: false,
    );
    final motionRequested = MMKVUtil.getBool(MMKVKey.requestedMotion);

    final snapshot = PermissionSnapshot(
      location: PermissionTileStatus(
        // The sheet recommends Always. Recording only needs When In Use.
        granted: hasLocation && await Permission.locationAlways.isGranted,
        denied: !hasLocation && locationRequested && !locationPermanentlyDenied,
        permanentlyDenied: locationPermanentlyDenied,
      ),
      battery: PermissionTileStatus(
        granted: batteryGranted,
        denied: isAndroid && !batteryGranted && batteryRequested,
      ),
      notification: PermissionTileStatus(
        granted: notificationGranted,
        denied:
            !notificationGranted &&
            notificationRequested &&
            !notificationPermanentlyDenied,
        permanentlyDenied: notificationPermanentlyDenied,
      ),
      motion: PermissionTileStatus(
        granted: motionStatus.isGranted,
        denied:
            !motionStatus.isGranted &&
            motionRequested &&
            !motionPermanentlyDenied,
        permanentlyDenied: motionPermanentlyDenied,
      ),
    );
    return snapshot;
  }

  Future<bool> needAnyPermission() async {
    final hasLocation = await checkLocationPermission();
    if (!hasLocation) {
      return true;
    }
    if (Platform.isAndroid &&
        !(await Permission.ignoreBatteryOptimizations.isGranted) &&
        !MMKVUtil.getBool(
          MMKVKey.requestedBatteryOptimization,
          defaultValue: false,
        )) {
      return true;
    }
    final notificationStatus = await Permission.notification.status;
    if (!notificationStatus.isGranted &&
        !MMKVUtil.getBool(MMKVKey.requestedNotification, defaultValue: false) &&
        !notificationStatus.isPermanentlyDenied) {
      return true;
    }
    final motionStatus = await motionPermission.status;
    return motionStatus.isDenied && !MMKVUtil.getBool(MMKVKey.requestedMotion);
  }

  Future<bool> checkLocationPermission() async {
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        return false;
      }
      final granted = await Permission.location.isGranted;
      if (!granted) {
        return false;
      }
      return true;
    } catch (e, s) {
      log.error('[PermissionService] checkLocationPermission failed $e', s);
      return false;
    }
  }

  /// GPS off → open system location page. No pre-request dialogs.
  Future<List<PermissionEffect>> runLocationRequest({
    required Future<bool> Function(bool opensSettings) confirmBackground,
  }) async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      log.info(
        '[PermissionService] runLocationRequest open location settings: '
        'location service disabled',
      );
      return const [PermissionEffect(openLocationSettings: true)];
    }

    var status = await Permission.location.status;

    if (status.isPermanentlyDenied) {
      MMKVUtil.putBool(MMKVKey.requestedLocation, true);
      log.info(
        '[PermissionService] runLocationRequest open app settings: '
        'status=$status',
      );
      return const [
        PermissionEffect(
          messageTrKey:
              'location_service.location_permission_permanently_denied',
          openAppSettings: true,
        ),
      ];
    }

    if (!status.isGranted) {
      MMKVUtil.putBool(MMKVKey.requestedLocation, true);
      status = await Permission.location.request();
      log.info(
        '[PermissionService] runLocationRequest requested result=$status',
      );
      if (!status.isGranted) {
        if (status.isPermanentlyDenied) {
          return const [
            PermissionEffect(
              messageTrKey:
                  'location_service.location_permission_permanently_denied',
              openAppSettings: true,
            ),
          ];
        }
        return const [
          PermissionEffect(
            messageTrKey: 'location_service.location_permission_denied',
          ),
        ];
      }
    }

    final always = await Permission.locationAlways.status;
    if (always.isGranted || always.isRestricted) return const [];

    // On iOS, a second Always prompt is unavailable after a refusal.
    final useAppSettings = always.isPermanentlyDenied;
    final opensSettings =
        useAppSettings ||
        (Platform.isAndroid &&
            (await DeviceInfoPlugin().androidInfo).version.sdkInt >= 30);
    if (!await confirmBackground(opensSettings)) return const [];
    if (useAppSettings) {
      return const [PermissionEffect(openAppSettings: true)];
    }

    // Declining Always access must not block recording.
    final alwaysResult = defaultTargetPlatform == TargetPlatform.iOS
        ? await _requestIosAlways()
        : await Permission.locationAlways.request();
    log.info(
      '[PermissionService] runLocationRequest always result=$alwaysResult',
    );
    return const [];
  }

  Future<PermissionStatus> _requestIosAlways() async {
    // The plugin can return When In Use before the Always alert appears.
    // Observe focus before requesting so even a quick decision is captured.
    final resumed = Completer<void>();
    Timer? noAlert;
    final listener = AppLifecycleListener(
      onStateChange: (state) {
        if (resumed.isCompleted) return;
        noAlert?.cancel();
        if (state == AppLifecycleState.resumed) resumed.complete();
      },
    );
    try {
      final result = await Permission.locationAlways.request();
      if (!resumed.isCompleted &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        if (result.isGranted) return result;
        // Only bound the wait for an alert to appear. Once inactive, give
        // the user as long as needed to decide, including keeping When In Use.
        noAlert = Timer(const Duration(seconds: 2), () => resumed.complete());
      }
      await resumed.future;
      return await Permission.locationAlways.status;
    } finally {
      noAlert?.cancel();
      listener.dispose();
    }
  }

  Future<List<PermissionEffect>> runBatteryRequest() async {
    if (!Platform.isAndroid) {
      return const [];
    }

    final alreadyRequested = MMKVUtil.getBool(
      MMKVKey.requestedBatteryOptimization,
      defaultValue: false,
    );
    if (alreadyRequested) {
      final ignoring = await Permission.ignoreBatteryOptimizations.isGranted;
      if (ignoring) {
        return const [];
      }
    }

    // ignoreBatteryOptimizations is a "special permission" on Android — request()
    // launches system settings and returns the current status immediately without
    // waiting for the user to return. The actual result will be picked up when the
    // app resumes (didChangeAppLifecycleState → _refreshStatus).
    await Permission.ignoreBatteryOptimizations.request();
    MMKVUtil.putBool(MMKVKey.requestedBatteryOptimization, true);
    log.info('[PermissionService] runBatteryRequest launched system request');
    return const [];
  }

  Future<List<PermissionEffect>> runNotificationRequest() async {
    final status = await Permission.notification.status;

    if (status.isGranted) {
      MMKVUtil.putBool(MMKVKey.isUnexpectedExitNotificationEnabled, true);
      return const [];
    }

    if (status.isPermanentlyDenied) {
      MMKVUtil.putBool(MMKVKey.requestedNotification, true);
      log.info(
        '[PermissionService] runNotificationRequest open app settings: '
        'status=$status',
      );
      return const [
        PermissionEffect(
          messageTrKey:
              'unexpected_exit_notification.notification_permission_denied',
          openAppSettings: true,
        ),
      ];
    }

    final result = await Permission.notification.request();
    log.info(
      '[PermissionService] runNotificationRequest requested result=$result',
    );
    MMKVUtil.putBool(
      MMKVKey.isUnexpectedExitNotificationEnabled,
      result.isGranted,
    );
    MMKVUtil.putBool(MMKVKey.requestedNotification, true);
    if (!result.isGranted) {
      if (result.isPermanentlyDenied) {
        return const [
          PermissionEffect(
            messageTrKey:
                'unexpected_exit_notification.notification_permission_denied',
            openAppSettings: true,
          ),
        ];
      }
      return const [
        PermissionEffect(
          messageTrKey:
              'unexpected_exit_notification.notification_permission_denied',
        ),
      ];
    }
    return const [];
  }

  Future<List<PermissionEffect>> runMotionRequest() async {
    final status = await motionPermission.status;
    if (status.isGranted) return const [];
    final alreadyRequested = MMKVUtil.getBool(MMKVKey.requestedMotion);
    if (!MMKVUtil.putBool(MMKVKey.requestedMotion, true)) {
      throw StateError('Could not save the motion permission request state');
    }
    var openAppSettings = status.isPermanentlyDenied;
    if (openAppSettings) {
      log.info(
        '[PermissionService] runMotionRequest open app settings: status=$status',
      );
    } else {
      final result = await motionPermission.request();
      log.info('[PermissionService] runMotionRequest requested result=$result');
      if (result.isGranted) return const [];
      openAppSettings = alreadyRequested && result.isPermanentlyDenied;
    }
    return [
      PermissionEffect(
        messageTrKey: 'permission_sheet.motion_denied_power_saving_off',
        openAppSettings: openAppSettings,
      ),
    ];
  }
}
