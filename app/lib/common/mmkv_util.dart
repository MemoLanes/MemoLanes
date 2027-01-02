import 'package:mmkv/mmkv.dart';

class MMKVKey {
  static const String isUnexpectedExitNotificationEnabled =
      'isUnexpectedExitNotificationEnabled';
  static const String isHeartbeatDetectionEnabled =
      'Settings.heartbeatDetectionEnabled';
  static const String dropCoveredSmallJourneyEnabled =
      'Settings.dropCoveredSmallJourneyEnabled';
  static const String hapticsFeedbackEnabled =
      'Settings.hapticsFeedbackEnabled';
  static const String dbOptimizationCheck = "dbOptimizationCheck";
  static const String mainMapState = "MainMap.mapState";
  static const String isRecording = "GpsManager.isRecording";
  static const String smartPowerSavingEnabled =
      'Settings.smartPowerSavingEnabled';
  static const String recordingStartedAtMs = "GpsManager.recordingStartedAtMs";
  static const String privacyAgreementAccepted = "privacyAgreementAccepted";
  static const String firstLaunchSetupCompletedVersion =
      "FirstLaunchSetup.completedVersion";
  static const String onboardingCompletedVersion =
      'Onboarding.onboardingCompletedVersion';
  static const String worldviewPreference = "Settings.worldview";
  static const String mapStyle = "mapStyle";
  static const String customBasemaps = "Settings.custom_basemaps";
  static const String mapFogMode = "mapFogMode";
  static const String localePreference = "Settings.locale";
  static const String appearanceMode = "Settings.appearanceMode";
  static const String debugMenuVisible = 'Settings.debugMenuVisible';
  static const String requestedBatteryOptimization =
      'Permission.requestedBatteryOptimization';
  static const String requestedLocation = 'Permission.requestedLocation';
  static const String requestedNotification =
      'Permission.requestedNotification';
  static const String requestedMotion = 'Permission.requestedMotion';
  static const String permissionSheetShown = 'Permission.sheetShown';
  static const String permissionSheetCompletedVersion =
      'Permission.sheetCompletedVersion';
}

class MMKVUtil {
  static late MMKV _mmkv;

  static Future<void> init() async {
    await MMKV.initialize();
    _mmkv = MMKV.defaultMMKV();
  }

  /// put bool
  static bool putBool(String key, bool value, [int? expireDurationInSecond]) {
    return _mmkv.encodeBool(key, value, expireDurationInSecond);
  }

  /// get bool
  static bool getBool(String key, {bool defaultValue = false}) {
    return _mmkv.decodeBool(key, defaultValue: defaultValue);
  }

  /// put int
  static bool putInt(String key, int value) {
    return _mmkv.encodeInt(key, value);
  }

  /// get int
  static int getInt(String key, {int defaultValue = 0}) {
    return _mmkv.decodeInt(key, defaultValue: defaultValue);
  }

  /// put string
  static bool putString(String key, String? value) {
    return _mmkv.encodeString(key, value);
  }

  /// get string
  static String getString(String key, {String defaultValue = ''}) {
    return _mmkv.decodeString(key) ?? defaultValue;
  }

  /// get string optional
  static String? getStringOpt(String key) {
    return _mmkv.decodeString(key);
  }

  /// remove key
  static void removeAppKey(String key) {
    return _mmkv.removeValue(key);
  }

  /// clear all app keys
  static void clearAll() {
    _mmkv.clearAll();
    _mmkv.sync(true);
  }
}
