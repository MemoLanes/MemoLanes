import 'dart:ffi';

import 'package:easy_localization/easy_localization.dart';
// MMKV exposes its platform fake through transitive packages.
// ignore: depend_on_referenced_packages
import 'package:ffi/ffi.dart';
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
// ignore: depend_on_referenced_packages
import 'package:mmkv_platform_interface/mmkv_platform_interface.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../support/no_location_gps.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const permissionChannel = MethodChannel(
    'flutter.baseflow.com/permissions/methods',
  );
  const geolocatorChannel = MethodChannel('flutter.baseflow.com/geolocator');
  const preferencesChannel = MethodChannel(
    'plugins.flutter.io/shared_preferences',
  );
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final preferences = _Preferences();
  final service = PermissionService();
  final checked = <int>[];
  final requested = <int>[];
  var location = PermissionStatus.granted;
  var locationStatusUnavailable = false;
  var motion = PermissionStatus.denied;
  var motionResult = PermissionStatus.denied;
  var notification = PermissionStatus.granted;

  setUpAll(() async {
    MMKVPluginPlatform.instance = preferences;
    await MMKVUtil.init();
    messenger.setMockMethodCallHandler(
      preferencesChannel,
      (call) async => call.method == 'getAll' ? <String, Object>{} : null,
    );
    await EasyLocalization.ensureInitialized();
  });
  tearDownAll(() {
    messenger.setMockMethodCallHandler(preferencesChannel, null);
  });
  setUp(() {
    preferences.values.clear();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    checked.clear();
    requested.clear();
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
        case 'checkPermissionStatus':
          final permission = call.arguments as int;
          checked.add(permission);
          if (permission == Permission.location.value) {
            if (locationStatusUnavailable) {
              throw PlatformException(code: 'location_status_unavailable');
            }
            return location.index;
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
          final permissions = (call.arguments as List).cast<int>();
          final motionPermission =
              defaultTargetPlatform == TargetPlatform.android
              ? Permission.activityRecognition
              : Permission.sensors;
          expectSync(permissions, [motionPermission.value]);
          requested.addAll(permissions);
          motion = motionResult;
          return {motionPermission.value: motion.index};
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

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    test('saves the startup sheet version on fresh ${platform.name}', () {
      debugDefaultTargetPlatformOverride = platform;
      expect(MMKVUtil.getInt(MMKVKey.permissionSheetCompletedVersion), 0);
      expect(service.isStartupSheetCompleted, isFalse);

      service.markStartupSheetCompleted();

      expect(MMKVUtil.getInt(MMKVKey.permissionSheetCompletedVersion), 2);
      expect(service.isStartupSheetCompleted, isTrue);
    });

    test(
      'keeps location usable after permission setup on ${platform.name}',
      () async {
        debugDefaultTargetPlatformOverride = platform;
        final expectedRequests = [
          Permission.location.value,
          Permission.locationAlways.value,
        ];
        var location = PermissionStatus.denied;
        var always = PermissionStatus.denied;
        messenger.setMockMethodCallHandler(permissionChannel, (call) async {
          switch (call.method) {
            case 'checkPermissionStatus':
              if (call.arguments == Permission.location.value) {
                return location.index;
              }
              expect(call.arguments, Permission.locationAlways.value);
              return always.index;
            case 'requestPermissions':
              final permissions = (call.arguments as List).cast<int>();
              final permission = expectedRequests[requested.length];
              expect(permissions, [permission]);
              requested.add(permission);
              if (permission == Permission.location.value) {
                location = PermissionStatus.granted;
                return {permission: location.index};
              }
              return {permission: PermissionStatus.denied.index};
            default:
              throw UnsupportedError(
                'Unexpected permission call: ${call.method}',
              );
          }
        });

        expect(await service.checkLocationPermission(), isFalse);
        expect(await service.runLocationRequest(), isEmpty);
        expect(requested, expectedRequests);
        expect(await service.checkLocationPermission(), isTrue);

        always = PermissionStatus.granted;
        requested.clear();
        expect(await service.runLocationRequest(), isEmpty);
        expect(requested, isEmpty);
      },
    );
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      'legacy ${platform.name} setup completes after skipping motion',
      (tester) async {
        try {
          debugDefaultTargetPlatformOverride = platform;
          MMKVUtil.putBool(MMKVKey.permissionSheetShown, true);
          expect(service.isStartupSheetCompleted, isFalse);
          expect(await service.needAnyPermission(), isTrue);
          expect(checked, contains(service.motionPermission.value));
          RustLib.initMock(api: _JourneyApi());
          addTearDown(RustLib.dispose);
          await _pumpPermissionHost(tester);

          final startupSheet = tryShowPermissionSheetIfFirstTime();
          await tester.pumpAndSettle();
          expect(
            find.text(tr('permission_sheet.motion_title')),
            findsOneWidget,
          );
          await tester.tap(find.text(tr('permission_sheet.skip')));
          await tester.pumpAndSettle();
          await startupSheet;

          expect(MMKVUtil.getInt(MMKVKey.permissionSheetCompletedVersion), 2);
          expect(preferences.values[MMKVKey.smartPowerSavingEnabled], isFalse);
          expect(MMKVUtil.getBool(MMKVKey.requestedMotion), isFalse);
          expect(requested, isEmpty);
          expect(await service.needAnyPermission(), isTrue);
          expect(service.isStartupSheetCompleted, isTrue);
          await tryShowPermissionSheetIfFirstTime();
          await tester.pumpAndSettle();
          expect(find.text(tr('permission_sheet.title')), findsNothing);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }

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
    'Android activity recognition is optional and retries to settings',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(service.motionPermission, Permission.activityRecognition);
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

      // On Android, checkPermissionStatus still reports denied after "Don't ask again".
      motion = PermissionStatus.denied;
      final second = await service.runMotionRequest();
      expect(
        second.single.messageTrKey,
        'permission_sheet.motion_denied_power_saving_off',
      );
      expect(second.single.openAppSettings, isTrue);

      await service.logPermissionState('android-motion-denied');
      expect(requested, [
        Permission.activityRecognition.value,
        Permission.activityRecognition.value,
      ]);
      expect(checked, contains(Permission.activityRecognition.value));
      expect(checked, isNot(contains(Permission.sensors.value)));
      expect(checked, isNot(contains(Permission.locationAlways.value)));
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

  testWidgets('the unified sheet shows Android activity recognition', (
    tester,
  ) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      notification = PermissionStatus.denied;
      await _pumpPermissionHost(tester);
      await tester.tap(find.text('Permissions'));
      await tester.pumpAndSettle();
      expect(find.text(tr('permission_sheet.title')), findsOneWidget);
      expect(find.text(tr('permission_sheet.motion_title')), findsOneWidget);
      expect(checked, contains(Permission.activityRecognition.value));
      expect(checked, isNot(contains(Permission.sensors.value)));
      expect(requested, isEmpty);
      await tester.tap(find.text(tr('permission_sheet.skip')));
      await tester.pumpAndSettle();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // A background launch must leave the decision for foreground onboarding.
  for (final (version, recording, motionStatus, result, preference) in [
    (0, false, PermissionStatus.denied, null, null),
    (
      0,
      false,
      PermissionStatus.denied,
      PermissionStatus.permanentlyDenied,
      true,
    ),
    (0, false, PermissionStatus.denied, PermissionStatus.granted, null),
    (1, true, PermissionStatus.denied, PermissionStatus.granted, false),
    (1, true, PermissionStatus.permanentlyDenied, null, true),
    (1, false, PermissionStatus.restricted, null, null),
  ]) {
    testWidgets(
      'v$version onboarding with ${motionStatus.name}: ${result?.name ?? 'skip'}',
      (tester) async {
        MMKVUtil.putInt(MMKVKey.permissionSheetCompletedVersion, version);
        MMKVUtil.putBool(MMKVKey.isRecording, recording);
        if (preference != null) {
          MMKVUtil.putBool(MMKVKey.smartPowerSavingEnabled, preference);
        }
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
        if (result == PermissionStatus.permanentlyDenied) {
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
        expect(
          requested,
          result == null ? isEmpty : [Permission.sensors.value],
        );
      },
    );
  }

  for (final (result, preference) in [
    (null, true),
    (PermissionStatus.denied, true),
    (PermissionStatus.granted, false),
  ]) {
    testWidgets(
      'Android v1 onboarding during background launch: ${result?.name ?? 'skip'}',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        MMKVUtil.putInt(MMKVKey.permissionSheetCompletedVersion, 1);
        MMKVUtil.putBool(MMKVKey.isRecording, true);
        MMKVUtil.putBool(MMKVKey.smartPowerSavingEnabled, preference);
        final api = _JourneyApi(hasOngoingJourney: true);
        RustLib.initMock(api: api);
        addTearDown(RustLib.dispose);
        await _pumpPermissionHost(tester);

        binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tryShowPermissionSheetIfFirstTime();
        expect(service.startupSheetCompletedVersion, 1);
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
        if (result == PermissionStatus.denied) {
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
        expect(MMKVUtil.getBool(MMKVKey.isRecording), isTrue);
        expect(
          requested,
          result == null ? isEmpty : [Permission.activityRecognition.value],
        );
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
  @override
  LocationBackend get locationBackend => LocationBackend.tracelet;
}

class _Preferences extends MMKVPluginPlatform {
  final values = <String, Object>{};

  @override
  Future<String> getApplicationDocumentsPath() async => '/test';

  @override
  Future<String> initialize(
    String rootDir, {
    String? groupDir,
    int logLevel = 1,
    Pointer<NativeFunction<LogCallbackWrap>>? logHandler,
  }) async => rootDir;

  @override
  Pointer<Void> Function(int, Pointer<Utf8>, int, int, int, int, int, int, int)
  getDefaultMMKVFunc() =>
      (_, _, _, _, _, _, _, _, _) => Pointer<Void>.fromAddress(1);

  @override
  int Function(Pointer<Void>, Pointer<Utf8>, int) encodeBoolFunc() =>
      (_, key, value) {
        values[key.toDartString()] = value != 0;
        return 1;
      };

  @override
  int Function(Pointer<Void>, Pointer<Utf8>, int) decodeBoolFunc() =>
      (_, key, fallback) =>
          ((values[key.toDartString()] as bool?) ?? (fallback != 0)) ? 1 : 0;

  @override
  int Function(Pointer<Void>, Pointer<Utf8>, int) encodeInt64Func() =>
      (_, key, value) {
        values[key.toDartString()] = value;
        return 1;
      };

  @override
  int Function(Pointer<Void>, Pointer<Utf8>, int) decodeInt64Func() =>
      (_, key, fallback) => (values[key.toDartString()] as int?) ?? fallback;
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
