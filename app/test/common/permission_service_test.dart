import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/settings/settings_category_pages.dart';
import 'package:memolanes/body/settings/settings_section.dart';
import 'package:memolanes/common/component/permission_request_sheet.dart';
import 'package:memolanes/common/component/setup_tile.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/common/mmkv_util.dart';
import 'package:memolanes/common/service/location/location_service.dart';
import 'package:memolanes/common/service/permission_service.dart';
import 'package:memolanes/src/rust/frb_generated.dart';
import 'package:memolanes/theme/app_theme.dart';
import 'package:memolanes/utils/nav_helper.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../support/fake_preferences.dart';
import '../support/no_location_gps.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const permissionChannel = MethodChannel(
    'flutter.baseflow.com/permissions/methods',
  );
  const geolocatorChannel = MethodChannel('flutter.baseflow.com/geolocator');
  const liveActivityChannel = MethodChannel(
    'com.memolanes/recording_live_activity',
  );
  const preferencesChannel = MethodChannel(
    'plugins.flutter.io/shared_preferences',
  );
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final preferences = FakePreferences();
  final service = PermissionService();
  final checked = <int>[];
  final requested = <int>[];
  var always = PermissionStatus.granted;
  var location = PermissionStatus.granted;
  var locationStatusUnavailable = false;
  var motion = PermissionStatus.denied;
  var motionResult = PermissionStatus.denied;
  var notification = PermissionStatus.granted;
  bool? liveActivityAllowed = true;
  var settingsOpened = 0;

  setUpAll(() async {
    await preferences.install();
    messenger.setMockMethodCallHandler(
      preferencesChannel,
      (call) async => call.method == 'getAll' ? <String, Object>{} : null,
    );
    messenger.setMockMethodCallHandler(liveActivityChannel, (call) async {
      expect(call.method, 'areActivitiesEnabled');
      return liveActivityAllowed;
    });
    await EasyLocalization.ensureInitialized();
  });
  tearDownAll(() {
    messenger.setMockMethodCallHandler(preferencesChannel, null);
    messenger.setMockMethodCallHandler(liveActivityChannel, null);
  });
  setUp(() {
    preferences.values.clear();
    liveActivityAllowed = true;
    settingsOpened = 0;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    checked.clear();
    requested.clear();
    always = PermissionStatus.granted;
    location = PermissionStatus.granted;
    locationStatusUnavailable = false;
    motion = PermissionStatus.denied;
    motionResult = PermissionStatus.denied;
    notification = PermissionStatus.granted;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    messenger.setMockMethodCallHandler(geolocatorChannel, (call) async {
      expectSync(call.method, 'isLocationServiceEnabled');
      return true;
    });
    messenger.setMockMethodCallHandler(permissionChannel, (call) async {
      switch (call.method) {
        case 'openAppSettings':
          settingsOpened++;
          return true;
        case 'checkPermissionStatus':
          final permission = call.arguments as int;
          checked.add(permission);
          if (permission == Permission.location.value) {
            if (locationStatusUnavailable) {
              throw PlatformException(code: 'location_status_unavailable');
            }
            return location.index;
          }
          if (permission == Permission.locationAlways.value) {
            return always.index;
          }
          if (permission == Permission.sensors.value ||
              permission == Permission.activityRecognition.value) {
            return motion.index;
          }
          if (permission == Permission.notification.value) {
            return notification.index;
          }
          return PermissionStatus.granted.index;
        case 'requestPermissions':
          final permission = (call.arguments as List).cast<int>().single;
          requested.add(permission);
          if (permission == Permission.location.value) {
            location = PermissionStatus.granted;
            return {permission: location.index};
          }
          if (permission == Permission.locationAlways.value) {
            return {permission: PermissionStatus.denied.index};
          }
          final android = defaultTargetPlatform == TargetPlatform.android;
          expectSync(
            permission,
            android
                ? Permission.activityRecognition.value
                : Permission.sensors.value,
          );
          // On Android only the request result reports permanent denial.
          motion = android && motionResult.isPermanentlyDenied
              ? PermissionStatus.denied
              : motionResult;
          return {permission: motionResult.index};
        default:
          throw UnsupportedError('Unexpected permission call: ${call.method}');
      }
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(permissionChannel, null);
    messenger.setMockMethodCallHandler(geolocatorChannel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test(
    'denying Always access still allows recording with foreground access',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      location = PermissionStatus.denied;

      always = PermissionStatus.denied;
      expect(
        await service.runLocationRequest(
          confirmBackground: (_) async {
            expect(requested, [Permission.location.value]);
            return true;
          },
        ),
        isEmpty,
      );
      expect(requested, [
        Permission.location.value,
        Permission.locationAlways.value,
      ]);
      expect(await service.checkLocationPermission(), isTrue);
    },
  );

  testWidgets('iOS Enable All waits for the Always alert before Fitness', (
    tester,
  ) async {
    always = PermissionStatus.denied;
    motionResult = PermissionStatus.granted;
    await _pumpPermissionHost(tester);
    await tester.tap(find.text('Permissions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(tr('permission_sheet.enable_all')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(tr('common.continue')));
    await tester.pumpAndSettle();
    expect(requested, [Permission.locationAlways.value]);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(const Duration(seconds: 10));
    expect(requested, [Permission.locationAlways.value]);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 250));
    expect(requested, [
      Permission.locationAlways.value,
      Permission.sensors.value,
    ]);
  });

  testWidgets('iOS continues when the system shows no Always alert', (
    tester,
  ) async {
    always = PermissionStatus.denied;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final request = service.runLocationRequest(
      confirmBackground: (_) async => true,
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(await request, isEmpty);
    expect(await service.checkLocationPermission(), isTrue);
  });

  test('Always already granted skips disclosure and request', () async {
    final effects = await service.runLocationRequest(
      confirmBackground: (_) async => fail('Unexpected disclosure'),
    );
    expect(effects, isEmpty);
    expect(requested, isEmpty);
  });

  test('previous refusal requires consent before opening settings', () async {
    always = PermissionStatus.permanentlyDenied;
    expect((await service.readPermissionSnapshot()).location.granted, isFalse);
    for (final confirm in [false, true]) {
      final effects = await service.runLocationRequest(
        confirmBackground: (opensSettings) async {
          expect(opensSettings, isTrue);
          return confirm;
        },
      );
      if (confirm) {
        expect(effects.single.openAppSettings, isTrue);
      } else {
        expect(effects, isEmpty);
      }
      expect(requested, isEmpty);
      expect(await service.checkLocationPermission(), isTrue);
    }
  });

  testWidgets('legacy Android setup offers motion only once after a skip', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    MMKVUtil.putBool(MMKVKey.permissionSheetShown, true);
    await _pumpPermissionHost(tester);

    final startup = tryShowPermissionSheetIfFirstTime();
    await tester.pumpAndSettle();
    expect(find.text(tr('permission_sheet.motion_title')), findsOneWidget);
    expect(checked, contains(Permission.activityRecognition.value));
    await tester.tap(find.text(tr('permission_sheet.skip')));
    await tester.pumpAndSettle();
    await startup;

    expect(service.startupSheetCompletedVersion, 2);
    expect(preferences.values[MMKVKey.smartPowerSavingEnabled], isFalse);
    expect(MMKVUtil.getBool(MMKVKey.requestedMotion), isFalse);
    await tryShowPermissionSheetIfFirstTime();
    await tester.pumpAndSettle();
    expect(find.text(tr('permission_sheet.title')), findsNothing);
    expect(requested, isEmpty);
  });

  for (final upgraded in [false, true]) {
    test(
      'already granted motion preserves power saving (upgrade: $upgraded)',
      () async {
        motion = PermissionStatus.granted;
        if (upgraded) {
          MMKVUtil.putBool(MMKVKey.permissionSheetShown, true);
          MMKVUtil.putBool(MMKVKey.smartPowerSavingEnabled, false);
        }
        RustLib.initMock(api: _JourneyApi());
        addTearDown(RustLib.dispose);

        await tryShowPermissionSheetIfFirstTime();

        expect(service.startupSheetCompletedVersion, 2);
        expect(
          preferences.values[MMKVKey.smartPowerSavingEnabled],
          upgraded ? false : null,
        );
        expect(requested, isEmpty);
      },
    );
  }

  for (final isRecording in [true, false]) {
    test(
      'defers startup setup during an ${isRecording ? 'active' : 'paused'} journey',
      () async {
        MMKVUtil.putBool(MMKVKey.isRecording, isRecording);
        final api = _JourneyApi(hasOngoingJourney: true);
        RustLib.initMock(api: api);
        addTearDown(RustLib.dispose);

        await tryShowPermissionSheetIfFirstTime();

        expect(service.isStartupSheetCompleted, isFalse);
        expect(
          preferences.values,
          isNot(contains(MMKVKey.permissionSheetCompletedVersion)),
        );
        expect(checked, isEmpty);
        expect(api.checks, isRecording ? 0 : 1);
      },
    );
  }

  test(
    'motion denial stays optional and is not automatically offered again',
    () async {
      final initial = await service.readPermissionSnapshot();
      expect(initial.motion.granted, isFalse);
      expect(initial.motion.denied, isFalse);
      expect(await service.needAnyPermission(), isTrue);
      expect(requested, isEmpty);

      final effects = await service.runMotionRequest();
      expect(
        effects.single.messageTrKey,
        'permission_sheet.motion_denied_power_saving_off',
      );
      expect(effects.single.openAppSettings, isFalse);
      expect(preferences.values[MMKVKey.requestedMotion], isTrue);
      final denied = await service.readPermissionSnapshot();
      expect(denied.motion.denied, isTrue);
      expect(denied.location.granted, isTrue);
      expect(await service.checkLocationPermission(), isTrue);
      expect(await service.needAnyPermission(), isFalse);
      expect(requested, [Permission.sensors.value]);

      motionResult = PermissionStatus.granted;
      expect(await service.runMotionRequest(), isEmpty);
      expect((await service.readPermissionSnapshot()).motion.granted, isTrue);
      await service.runMotionRequest(); // Already granted.
      expect(requested, [Permission.sensors.value, Permission.sensors.value]);
    },
  );

  test(
    'permanently denied motion points to settings without another request',
    () async {
      motion = PermissionStatus.permanentlyDenied;
      expect(
        (await service.readPermissionSnapshot()).motion.permanentlyDenied,
        isTrue,
      );
      expect(await service.needAnyPermission(), isFalse);
      final effects = await service.runMotionRequest();
      expect(
        effects.single.messageTrKey,
        'permission_sheet.motion_denied_power_saving_off',
      );
      expect(effects.single.openAppSettings, isTrue);
      expect(requested, isEmpty);
      expect(await service.checkLocationPermission(), isTrue);
    },
  );

  test(
    'restricted motion does not suppress a provisional notification prompt',
    () async {
      motion = PermissionStatus.restricted;
      expect(await service.needAnyPermission(), isFalse);

      notification = PermissionStatus.provisional;
      expect(await service.needAnyPermission(), isTrue);
      MMKVUtil.putBool(MMKVKey.requestedNotification, true);
      expect(await service.needAnyPermission(), isFalse);
    },
  );

  test(
    'Android activity recognition is optional and retries to settings',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect((await service.readPermissionSnapshot()).motion.granted, isFalse);
      expect(await service.needAnyPermission(), isTrue);

      motionResult = PermissionStatus.permanentlyDenied;
      final first = await service.runMotionRequest();
      expect(
        first.single.messageTrKey,
        'permission_sheet.motion_denied_power_saving_off',
      );
      expect(first.single.openAppSettings, isFalse);
      expect((await service.readPermissionSnapshot()).motion.denied, isTrue);
      expect(await service.checkLocationPermission(), isTrue);
      expect(await service.needAnyPermission(), isFalse);

      final second = await service.runMotionRequest();
      expect(
        second.single.messageTrKey,
        'permission_sheet.motion_denied_power_saving_off',
      );
      expect(second.single.openAppSettings, isTrue);

      expect(requested, [
        Permission.activityRecognition.value,
        Permission.activityRecognition.value,
      ]);
      expect(checked, contains(Permission.activityRecognition.value));
      expect(checked, isNot(contains(Permission.sensors.value)));
    },
  );

  testWidgets(
    'the unified sheet requests optional motion only after Enable All',
    (tester) async {
      try {
        await _pumpPermissionHost(tester);
        await tester.tap(find.text('Permissions'));
        await tester.pumpAndSettle();
        expect(find.text(tr('permission_sheet.motion_title')), findsOneWidget);
        expect(requested, isEmpty);

        await tester.tap(find.text(tr('permission_sheet.enable_all')));
        await tester.pumpAndSettle();
        expect(requested, [Permission.sensors.value]);
        expect(
          find.text(tr('permission_sheet.motion_denied_power_saving_off')),
          findsOneWidget,
        );
        await tester.tap(find.text(tr('common.ok')));
        await tester.pumpAndSettle();
        expect(find.text(tr('permission_sheet.title')), findsNothing);
        expect(await service.checkLocationPermission(), isTrue);
        expect(await service.needAnyPermission(), isFalse);
        expect(preferences.values[MMKVKey.smartPowerSavingEnabled], isNull);
        expect(service.startupSheetCompletedVersion, 0);

        await tester.tap(find.text('Permissions'));
        await tester.pumpAndSettle();
        expect(find.text(tr('permission_sheet.motion_title')), findsOneWidget);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pumpAndSettle();
        expect(requested, [Permission.sensors.value]);
        await tester.tap(find.text(tr('permission_sheet.skip')));
        await tester.pumpAndSettle();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  for (final statusUnavailable in [false, true]) {
    testWidgets(
      'shows a motion grant with ${statusUnavailable ? 'unavailable' : 'denied'} location',
      (tester) async {
        try {
          location = PermissionStatus.permanentlyDenied;
          locationStatusUnavailable = statusUnavailable;
          motionResult = PermissionStatus.granted;
          await _pumpPermissionHost(tester);
          await tester.tap(find.text('Permissions'));
          await tester.pumpAndSettle();

          final motionTitle = tr('permission_sheet.motion_title');
          await tester.tap(find.text(motionTitle));
          await tester.pumpAndSettle();

          final check = find.byIcon(Icons.check_circle);
          expect(
            find.descendant(
              of: find.widgetWithText(SetupTile, motionTitle),
              matching: check,
            ),
            findsOneWidget,
          );
          expect(await service.checkLocationPermission(), isFalse);
          expect(requested, [Permission.sensors.value]);
          await tester.tap(find.text(tr('permission_sheet.skip')));
          await tester.pumpAndSettle();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }

  const ios = TargetPlatform.iOS;
  const android = TargetPlatform.android;
  const denied = PermissionStatus.denied;
  const granted = PermissionStatus.granted;
  const permanentlyDenied = PermissionStatus.permanentlyDenied;
  const scenarios = [
    (ios, 0, false, denied, null, null),
    (ios, 0, false, denied, permanentlyDenied, true),
    (ios, 0, false, denied, granted, null),
    (ios, 1, true, denied, granted, false),
    (ios, 1, true, permanentlyDenied, null, true),
    (ios, 1, false, PermissionStatus.restricted, null, null),
    (android, 1, true, denied, null, true),
    (android, 1, true, denied, denied, true),
    (android, 1, true, denied, granted, false),
  ];
  for (final (platform, version, recording, motionStatus, result, preference)
      in scenarios) {
    testWidgets(
      '${platform.name} v$version onboarding with ${motionStatus.name}: ${result?.name ?? 'skip'}',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        MMKVUtil.putInt(MMKVKey.permissionSheetCompletedVersion, version);
        MMKVUtil.putBool(MMKVKey.isRecording, recording);
        if (preference != null) {
          MMKVUtil.putBool(MMKVKey.smartPowerSavingEnabled, preference);
        }
        if (version == 1) always = PermissionStatus.denied;
        motion = motionStatus;
        final api = _JourneyApi(hasOngoingJourney: version == 1);
        RustLib.initMock(api: api);
        addTearDown(RustLib.dispose);
        await _pumpPermissionHost(tester);

        binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tryShowPermissionSheetIfFirstTime();
        expect(service.startupSheetCompletedVersion, version);
        expect(preferences.values[MMKVKey.smartPowerSavingEnabled], preference);
        expect(checked, isEmpty);
        expect(api.checks, 0);

        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final startup = tryShowPermissionSheetIfFirstTime();
        await tester.pumpAndSettle();
        if (result == null) {
          await tester.tap(find.text(tr('permission_sheet.skip')));
        } else {
          motionResult = result;
          await tester.tap(find.text(tr('permission_sheet.enable_all')));
        }
        await tester.pumpAndSettle();
        if (version == 1 && result != null) {
          expect(requested, isEmpty);
          await tester.tap(find.text(tr('location_service.not_now')));
          await tester.pumpAndSettle();
        }
        if (result != null && !result.isGranted) {
          await tester.tap(find.text(tr('common.ok')));
          await tester.pumpAndSettle();
        }
        await startup;

        expect(find.text(tr('permission_sheet.title')), findsNothing);
        expect(service.startupSheetCompletedVersion, 2);
        expect(
          preferences.values[MMKVKey.smartPowerSavingEnabled],
          result == PermissionStatus.granted ? preference : false,
        );
        expect(MMKVUtil.getBool(MMKVKey.isRecording), recording);
        expect(requested, [if (result != null) service.motionPermission.value]);
      },
    );
  }

  testWidgets('an inactive foreground launch and resume show one sheet', (
    tester,
  ) async {
    MMKVUtil.putInt(MMKVKey.permissionSheetCompletedVersion, 1);
    MMKVUtil.putBool(MMKVKey.smartPowerSavingEnabled, false);
    await _pumpPermissionHost(tester);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    final startup = tryShowPermissionSheetIfFirstTime();
    final concurrent = tryShowPermissionSheetIfFirstTime();
    await tester.pumpAndSettle();
    expect(find.text(tr('permission_sheet.title')), findsOneWidget);

    motion = PermissionStatus.granted;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    await Future.wait([startup, concurrent]);

    expect(find.text(tr('permission_sheet.title')), findsNothing);
    expect(service.startupSheetCompletedVersion, 2);
    expect(preferences.values[MMKVKey.smartPowerSavingEnabled], isFalse);
    expect(requested, isEmpty);
  });

  testWidgets('closing in background leaves the upgrade for the next startup', (
    tester,
  ) async {
    MMKVUtil.putInt(MMKVKey.permissionSheetCompletedVersion, 1);
    await _pumpPermissionHost(tester);
    final startup = tryShowPermissionSheetIfFirstTime();
    await tester.pumpAndSettle();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.tap(find.text(tr('permission_sheet.skip')));
    await tester.pumpAndSettle();
    await startup;
    expect(service.startupSheetCompletedVersion, 1);
    expect(preferences.values[MMKVKey.smartPowerSavingEnabled], isNull);
  });

  test('completed v2 does not resync power saving after revocation', () async {
    MMKVUtil.putInt(MMKVKey.permissionSheetCompletedVersion, 2);
    MMKVUtil.putBool(MMKVKey.smartPowerSavingEnabled, true);
    await tryShowPermissionSheetIfFirstTime();
    expect(preferences.values[MMKVKey.smartPowerSavingEnabled], isTrue);
    expect(checked, isEmpty);
  });

  const liveActivityKey = MMKVKey.recordingLiveActivityEnabled;
  const recordingSettings = 'settings.categories.journey_recording';

  Future<Finder> pumpLiveActivity(
    WidgetTester tester, {
    GpsRecordingStatus status = GpsRecordingStatus.none,
  }) async {
    await _pumpPermissionHost(
      tester,
      home: ChangeNotifierProvider<GpsManager>(
        create: (_) => _SettingsGps(status),
        child: const JourneyRecordingSettingsPage(),
      ),
    );
    return find.descendant(
      of: find.widgetWithText(
        SettingsTile,
        tr('$recordingSettings.recording_live_activity'),
      ),
      matching: find.byType(Switch),
    );
  }

  Future<void> returnFromSettings(WidgetTester tester, bool allowed) async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    liveActivityAllowed = allowed;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
  }

  testWidgets('unsupported iOS hides the Live Activity switch', (tester) async {
    liveActivityAllowed = null;
    expect(await pumpLiveActivity(tester), findsNothing);
  });

  for (final preferred in [false, true]) {
    testWidgets(
      'system changes preserve the Live Activity preference ($preferred)',
      (tester) async {
        preferences.values[liveActivityKey] = preferred;
        final toggle = await pumpLiveActivity(tester);
        final disabled = find.text(
          tr('$recordingSettings.live_activity_disabled'),
        );
        expect(tester.widget<Switch>(toggle).value, preferred);
        await returnFromSettings(tester, false);
        expect(tester.widget<Switch>(toggle).value, isFalse);
        expect(disabled, findsOneWidget);
        expect(preferences.values[liveActivityKey], preferred);
        await returnFromSettings(tester, true);
        expect(disabled, findsNothing);
        expect(tester.widget<Switch>(toggle).value, preferred);
        expect(preferences.values[liveActivityKey], preferred);
      },
    );
  }

  testWidgets(
    'a paused journey can enable Live Activity after granting system access',
    (tester) async {
      liveActivityAllowed = false;
      preferences.values[liveActivityKey] = false;
      final toggle = await pumpLiveActivity(
        tester,
        status: GpsRecordingStatus.paused,
      );
      Future<void> respond(String action) async {
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(
          find.text(tr('$recordingSettings.live_activity_settings_title')),
          findsOneWidget,
        );
        await tester.tap(find.text(tr(action)));
        await tester.pumpAndSettle();
        expect(preferences.values[liveActivityKey], isFalse);
      }

      await respond('common.cancel');
      expect(settingsOpened, 0);
      await respond('permission_sheet.open_system_settings');
      expect(settingsOpened, 1);
      await returnFromSettings(tester, false);
      expect(tester.widget<Switch>(toggle).value, isFalse);
      expect(preferences.values[liveActivityKey], isFalse);

      await respond('permission_sheet.open_system_settings');
      expect(settingsOpened, 2);
      await returnFromSettings(tester, true);
      expect(tester.widget<Switch>(toggle).value, isTrue);
      expect(preferences.values[liveActivityKey], isTrue);
      expect(requested, isEmpty);
    },
  );

  testWidgets(
    'a configured recording can restore system access but cannot toggle its preference',
    (tester) async {
      liveActivityAllowed = false;
      final toggle = await pumpLiveActivity(
        tester,
        status: GpsRecordingStatus.recording,
      );
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.tap(find.text(tr('permission_sheet.open_system_settings')));
      await tester.pumpAndSettle();
      expect(settingsOpened, 1);
      await returnFromSettings(tester, true);
      expect(tester.widget<Switch>(toggle).value, isTrue);
      expect(tester.widget<Switch>(toggle).onChanged, isNull);
      expect(preferences.values[liveActivityKey], isNull);
    },
  );

  testWidgets('recording prompts to pause before changing Live Activity', (
    tester,
  ) async {
    final toggle = await pumpLiveActivity(
      tester,
      status: GpsRecordingStatus.recording,
    );
    expect(tester.widget<Switch>(toggle).onChanged, isNull);
    await tester.tap(
      find.text(tr('$recordingSettings.recording_live_activity')),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(tr('$recordingSettings.pause_for_live_activity')),
      findsOneWidget,
    );
    expect(preferences.values[liveActivityKey], isNull);
  });

  for (final status in [GpsRecordingStatus.none, GpsRecordingStatus.paused]) {
    testWidgets(
      'Live Activity can be toggled without motion access when ${status.name}',
      (tester) async {
        final toggle = await pumpLiveActivity(tester, status: status);
        expect(tester.widget<Switch>(toggle).value, isTrue);
        for (final value in [false, true]) {
          await tester.tap(toggle);
          await tester.pumpAndSettle();
          expect(tester.widget<Switch>(toggle).value, value);
          expect(preferences.values[liveActivityKey], value);
        }
        expect(requested, isEmpty);
        final power = find.descendant(
          of: find.widgetWithText(
            SettingsTile,
            tr('$recordingSettings.smart_power_saving'),
          ),
          matching: find.byType(Switch),
        );
        expect(
          tester.widget<Switch>(power).onChanged != null,
          status == GpsRecordingStatus.none,
        );
      },
    );
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      'the smart power saving switch requires motion access on ${platform.name}',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        MMKVUtil.putBool(MMKVKey.smartPowerSavingEnabled, false);
        await _pumpPermissionHost(
          tester,
          home: ChangeNotifierProvider<GpsManager>(
            create: (_) => _SettingsGps(),
            child: const JourneyRecordingSettingsPage(),
          ),
        );
        final toggle = find.descendant(
          of: find.widgetWithText(
            SettingsTile,
            tr('settings.categories.journey_recording.smart_power_saving'),
          ),
          matching: find.byType(Switch),
        );
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        await tester.tap(find.text(tr('permission_sheet.skip')));
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(toggle).value, isFalse);
        expect(preferences.values[MMKVKey.smartPowerSavingEnabled], isFalse);

        motionResult = PermissionStatus.granted;
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        await tester.tap(find.text(tr('permission_sheet.enable_all')));
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(toggle).value, isTrue);
        expect(preferences.values[MMKVKey.smartPowerSavingEnabled], isTrue);
        expect(requested, [service.motionPermission.value]);
      },
    );
  }

  testWidgets(
    'manual permissions stay open after a grant without changing power saving',
    (tester) async {
      motionResult = PermissionStatus.granted;
      MMKVUtil.putBool(MMKVKey.smartPowerSavingEnabled, false);
      await _pumpPermissionHost(tester, autoClose: false);
      await tester.tap(find.text('Permissions'));
      await tester.pumpAndSettle();
      expect(find.text(tr('permission_sheet.close')), findsOneWidget);
      await tester.tap(find.text(tr('permission_sheet.enable_all')));
      await tester.pumpAndSettle();
      expect(find.text(tr('permission_sheet.title')), findsOneWidget);
      expect(find.text(tr('permission_sheet.enable_all')), findsNothing);
      await tester.tap(find.text(tr('permission_sheet.close')));
      await tester.pumpAndSettle();
      expect(find.text(tr('permission_sheet.title')), findsNothing);
      expect(preferences.values[MMKVKey.smartPowerSavingEnabled], isFalse);
      expect(service.startupSheetCompletedVersion, 0);
    },
  );
}

Future<void> _pumpPermissionHost(
  WidgetTester tester, {
  bool autoClose = true,
  Widget? home,
}) async {
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  const locale = Locale('en', 'US');
  await tester.runAsync(() async {
    await tester.pumpWidget(
      EasyLocalization(
        supportedLocales: const [locale],
        path: 'assets/translations',
        startLocale: locale,
        saveLocale: false,
        child: Builder(
          builder: (context) => MaterialApp(
            navigatorKey: navigatorKey,
            theme: AppTheme.light,
            localizationsDelegates: [
              ...GlobalMaterialLocalizations.delegates,
              ...context.localizationDelegates,
            ],
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            home:
                home ??
                Builder(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      onPressed: () => showPermissionRequestSheet(
                        context,
                        autoClose: autoClose,
                      ),
                      child: const Text('Permissions'),
                    ),
                  ),
                ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
  });
  await tester.pumpAndSettle();
}

class _SettingsGps extends NoLocationGps {
  _SettingsGps([this.recordingStatus = GpsRecordingStatus.none]);

  @override
  final GpsRecordingStatus recordingStatus;

  @override
  LocationBackend get locationBackend => LocationBackend.tracelet;
}

class _JourneyApi extends Fake implements RustLibApi {
  _JourneyApi({this.hasOngoingJourney = false});

  final bool hasOngoingJourney;
  int checks = 0;

  @override
  Future<bool> crateApiApiHasOngoingJourney() async {
    checks++;
    return hasOngoingJourney;
  }
}
