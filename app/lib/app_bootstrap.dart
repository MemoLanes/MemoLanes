import 'dart:async';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:memolanes/body/first_launch_setup.dart';
import 'package:memolanes/body/onboarding/onboarding_page.dart' show onboarding;
import 'package:memolanes/common/app_lifecycle_service.dart';
import 'package:memolanes/common/app_translation_loader.dart';
import 'package:memolanes/common/component/update_dialog.dart';
import 'package:memolanes/common/loading_manager.dart';
import 'package:memolanes/common/share_handler_util.dart';
import 'package:memolanes/common/shortcut_handler_util.dart';
import 'package:memolanes/common/update_notifier.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/common/mmkv_util.dart';
import 'package:memolanes/common/region_preference.dart';
import 'package:memolanes/common/utils.dart';
import 'package:memolanes/utils/nav_helper.dart';
import 'package:memolanes/src/rust/api/api.dart' as api;
import 'package:memolanes/src/rust/frb_generated.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

enum AppStartupStatus { ready, databaseVersionTooNew }

Future<void> delayedInit(UpdateNotifier updateNotifier) {
  return Future.delayed(const Duration(milliseconds: 4000), () async {
    DeviceInfoPlugin deviceInfo = DeviceInfoPlugin();
    String? manufacturer;
    String? model;
    String? systemVersion;
    bool isPhysicalDevice = false;
    if (defaultTargetPlatform == TargetPlatform.android) {
      var androidInfo = await deviceInfo.androidInfo;
      manufacturer = androidInfo.manufacturer;
      model = androidInfo.model;
      systemVersion = androidInfo.version.release;
      isPhysicalDevice = androidInfo.isPhysicalDevice;
    } else if (defaultTargetPlatform == TargetPlatform.iOS) {
      var iosInfo = await deviceInfo.iosInfo;
      manufacturer = "Apple";
      model = iosInfo.utsname.machine;
      systemVersion = iosInfo.systemVersion;
      isPhysicalDevice = iosInfo.isPhysicalDevice;
    }

    PackageInfo packageInfo = await PackageInfo.fromPlatform();

    await api.delayedInit(
      deviceInfo: api.DeviceInfo(
        isPhysicalDevice: isPhysicalDevice,
        manufacturer: manufacturer,
        model: model,
        systemVersion: systemVersion,
      ),
      appInfo: api.AppInfo(
        packageName: packageInfo.packageName,
        version: packageInfo.version,
        buildNumber: packageInfo.buildNumber,
      ),
    );

    // Db optimization check
    const currentOptimizationCheckVersion = 1;
    final dbOptimizeCheck = MMKVUtil.getInt(MMKVKey.dbOptimizationCheck);
    if (dbOptimizeCheck < currentOptimizationCheckVersion) {
      if (await api.mainDbRequireOptimization()) {
        var context = navigatorKey.currentState?.context;
        if (context != null && context.mounted) {
          await showCommonDialog(
            context,
            context.tr("db_optimization.notification"),
          );
        }
      } else {
        MMKVUtil.putInt(
          MMKVKey.dbOptimizationCheck,
          currentOptimizationCheckVersion,
        );
      }
    }

    Future<void> doRepeatWork() async {
      try {
        await updateNotifier.checkForUpdate();
      } catch (error, stackTrace) {
        log.error('Failed to check for updates: $error', stackTrace);
      }
    }

    await doRepeatWork();
    Timer.periodic(const Duration(minutes: 10), (_) async {
      await api.tenMinutesHeartbeat();
      await doRepeatWork();
    });
  });
}

class AppBootstrap {
  static bool _started = false;
  static final Completer<void> _mainMapReady = Completer<void>();
  static final Completer<void> _uiReady = Completer<void>();
  static final ShareHandlerUtil _shareImport = ShareHandlerUtil(
    navigatorKey: navigatorKey,
    uiReady: _uiReady.future,
  );
  static bool _didApplyInitialLocale = false;

  static late final Future<void> _initialUpdateCheck;

  static UpdateNotifier createUpdateNotifier() =>
      UpdateNotifier(channel: 'oss');

  static Future<Locale> applyInitialLocale(BuildContext context) async {
    final locale = preferredAppLocale;
    await context.setLocale(locale);
    return locale;
  }

  static Future<void> _onFirstFrame() async {
    final ctx = navigatorKey.currentState?.context;
    if (ctx == null || !ctx.mounted) return;

    if (!_didApplyInitialLocale) {
      _didApplyInitialLocale = true;
      final locale = await applyInitialLocale(ctx);
      await initializeDateFormatting(locale.toString());
    }
  }

  static Future<AppStartupStatus> initAppRuntime() async {
    // This is required since we are doing things before calling `runApp`.
    WidgetsFlutterBinding.ensureInitialized();

    // Run independent inits in parallel to speed up time to first frame.
    final tempDirFuture = getTemporaryDirectory();
    final docDirFuture = getApplicationDocumentsDirectory();
    final supportDirFuture = getApplicationSupportDirectory();
    final cacheDirFuture = getApplicationCacheDirectory();

    await Future.wait([
      EasyLocalization.ensureInitialized(),
      MMKVUtil.init(),
      RustLib.init().whenComplete(() => initLog()),
      tempDirFuture,
      docDirFuture,
      supportDirFuture,
      cacheDirFuture,
    ]);

    try {
      await api.init(
        tempDir: (await tempDirFuture).path,
        docDir: (await docDirFuture).path,
        supportDir: (await supportDirFuture).path,
        systemCacheDir: (await cacheDirFuture).path,
      );
    } on api.InitError catch (error) {
      switch (error) {
        case api.InitError.databaseVersionTooNew:
          return AppStartupStatus.databaseVersionTooNew;
      }
    }

    await WorldviewManager.instance.initialize();
    return AppStartupStatus.ready;
  }

  static void startAppServices({
    required GpsManager gpsManager,
    required UpdateNotifier updateNotifier,
  }) {
    if (_started) return;
    _started = true;

    _shareImport.init();
    ShortcutHandlerUtil.init(gpsManager: gpsManager);

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _onFirstFrame();
      gpsManager.readyToStart();
    });

    api.initMainMap().then(
      (_) {
        _mainMapReady.complete();
      },
      onError: (e, s) {
        _mainMapReady.completeError(e, s);
        log.error("initMainMap error $e");
      },
    );
    AppLifecycleService.instance.start();

    _initialUpdateCheck = delayedInit(updateNotifier);
  }

  /// Runs the home page's startup UI in order, then releases pending shares.
  /// Call after the home page's first frame, when its Navigator is mounted.
  static Future<void> completeUiStartup(
    BuildContext context, {
    required Future<void> Function(Listenable) showOnboarding,
  }) async {
    if (!context.mounted) return;
    await showFirstLaunchSetupIfNeeded(context);
    if (!context.mounted) return;

    try {
      if (!_mainMapReady.isCompleted) {
        await showLoadingDialog(asyncTask: _mainMapReady.future);
      } else {
        await _mainMapReady.future;
      }
    } catch (e, s) {
      log.error('Failed to initialize the main map during UI startup: $e', s);
      if (!context.mounted) return;
      await showCommonDialog(
        context,
        context.tr('startup_error.map_initialization_failed'),
      );
    }
    if (!context.mounted) return;
    await tryShowPermissionSheetIfFirstTime();
    if (!context.mounted) return;
    if (onboarding.isCurrentVersionPending()) {
      await _shareImport.runBeforeStartupShare(showOnboarding);
    }
    if (!context.mounted) return;

    if (!_uiReady.isCompleted) _uiReady.complete();
  }

  static Future<void> showStartupUpdateIfNeeded(
    BuildContext context, {
    required bool Function() isMapIdle,
  }) async {
    final updates = context.read<UpdateNotifier>();
    if (!updates.canCheck) return;
    await _initialUpdateCheck;
    if (await _shareImport.hasStartupShare()) return;
    if (!context.mounted ||
        !isMapIdle() ||
        context.read<GpsManager>().recordingStatus != GpsRecordingStatus.none ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        ModalRoute.isCurrentOf(context) != true ||
        GlobalLoadingManager.instance.isLoading) {
      return;
    }

    final update = updates.update;
    if (update != null && update.warningDue(updates.channel)) {
      await showUpdateDialog(context, update);
    }
  }
}
