import 'dart:async';
import 'dart:ffi';

// MMKV exposes its platform fake through transitive packages.
// ignore: depend_on_referenced_packages
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:tracelet/tracelet.dart'
    show Tracelet, MotionAuthorizationStatus;
import 'package:memolanes/common/service/location/tracelet_location_service.dart';
import 'package:memolanes/common/mmkv_util.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/common/recording/location_recording.dart';
import 'package:memolanes/common/service/location/location_service.dart';
import 'package:memolanes/common/service/location/location_service_factory.dart';
import 'package:permission_handler/permission_handler.dart';
// ignore: depend_on_referenced_packages
import 'package:mmkv_platform_interface/mmkv_platform_interface.dart';
import 'package:memolanes/src/rust/api/api.dart' show LocationUpdateResult;
import 'package:memolanes/src/rust/frb_generated.dart' as app_rust;
import 'package:memolanes/src/rust/gps.dart' show ExtendedRawGPSPoint;
// Tracelet.ready() constructs a Rust trip manager even in a queue-only test.
// ignore: depend_on_referenced_packages, implementation_imports
import 'package:tracelet_platform_interface/src/rust/api_dart/trip.dart';
// ignore: depend_on_referenced_packages, implementation_imports
import 'package:tracelet_platform_interface/src/rust/frb_generated.dart';
// ignore: depend_on_referenced_packages
import 'package:tracelet_platform_interface/tracelet_platform_interface.dart'
    show
        TlConfig,
        TlCurrentPositionOptions,
        TlLocation,
        TlCoords,
        TlBattery,
        TlAuthorizationRequest,
        TlStationaryTrackingMode,
        TlMotionDetectionMode,
        TlDesiredAccuracy,
        TraceletPlatform;

const _beforeStart = '00000000-0000-4000-8000-000000000005';
const _first = '00000000-0000-4000-8000-000000000001';
const _invalid = '00000000-0000-4000-8000-000000000002';
const _second = '00000000-0000-4000-8000-000000000003';
const _third = '42'; // The iOS SDK can return a numeric row ID.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final preferences = _Preferences();
  const permissionChannel = MethodChannel(
    'flutter.baseflow.com/permissions/methods',
  );
  const geolocatorChannel = MethodChannel('flutter.baseflow.com/geolocator');
  const recoveryChannel = MethodChannel('com.tracelet/recording_restore');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  var permission = PermissionStatus.granted;
  var iosAlwaysPermission = PermissionStatus.denied;
  var motionPermission = PermissionStatus.granted;
  final checkedPermissions = <int>[];

  setUpAll(() async {
    MMKVPluginPlatform.instance = preferences;
    await MMKVUtil.init();
  });
  setUp(() {
    preferences.values.clear();
    preferences.recordingStart = 0;
    preferences.failedKey = null;
    permission = PermissionStatus.granted;
    iosAlwaysPermission = PermissionStatus.denied;
    motionPermission = PermissionStatus.granted;
    checkedPermissions.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    messenger.setMockMethodCallHandler(recoveryChannel, (_) async => null);
    messenger.setMockMethodCallHandler(geolocatorChannel, (call) async {
      expect(call.method, 'isLocationServiceEnabled');
      return true;
    });
    messenger.setMockMethodCallHandler(permissionChannel, (call) async {
      expect(call.method, 'checkPermissionStatus');
      checkedPermissions.add(call.arguments as int);
      if (call.arguments == Permission.notification.value) {
        return PermissionStatus.denied.index;
      }
      if (call.arguments == Permission.locationAlways.value) {
        return iosAlwaysPermission.index;
      }
      if (call.arguments == Permission.sensors.value ||
          call.arguments == Permission.activityRecognition.value) {
        return motionPermission.index;
      }
      expect(call.arguments, Permission.location.value);
      return permission.index;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(permissionChannel, null);
    messenger.setMockMethodCallHandler(geolocatorChannel, null);
    messenger.setMockMethodCallHandler(recoveryChannel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    test('Tracelet defaults on ${platform.name} and can switch to native', () {
      debugDefaultTargetPlatformOverride = platform;
      expect(supportedLocationBackends, [
        LocationBackend.tracelet,
        LocationBackend.native,
      ]);
      expect(selectedLocationBackend, LocationBackend.tracelet);
      expect(createLocationService(), isA<TraceletLocationService>());
      saveLocationBackend(LocationBackend.native);
      expect(selectedLocationBackend, LocationBackend.native);
      expect(createLocationService().locationBackend, LocationBackend.native);
      saveLocationBackend(LocationBackend.tracelet);
      expect(selectedLocationBackend, LocationBackend.tracelet);
    });
  }

  test('idle initialization and flush do not access native tracking', () async {
    await TraceletLocationService(recordLocation).initialize();
    await TraceletLocationService(recordLocation).flushRecording();
    expect(preferences.values, isEmpty);
  });

  group('Tracelet operating modes', () {
    late _HeartbeatTracelet platform;
    late TraceletLocationService service;

    setUp(() {
      RustLib.initMock(api: _TraceletRustApi());
      addTearDown(RustLib.dispose);
      final previousPlatform = TraceletPlatform.instance;
      platform = _HeartbeatTracelet();
      TraceletPlatform.instance = platform;
      addTearDown(() {
        Tracelet.removeListeners();
        TraceletPlatform.instance = previousPlatform;
      });
      service = TraceletLocationService(recordLocation);
    });

    test('recording applies the chosen power saving mode', () async {
      await service.startLocationUpdates(true);
      final config = platform.config!;
      expect(config.app.stopOnTerminate, isFalse);
      expect(
        config.ios.locationAuthorizationRequest,
        TlAuthorizationRequest.whenInUse,
      );
      expect(platform.motionActivityDisabledOnReady, isFalse);
      expect(config.motion.motionDetectionMode, TlMotionDetectionMode.smart);
      expect(config.motion.disableStopDetection, isFalse);
      expect(
        config.motion.stationaryTrackingMode,
        TlStationaryTrackingMode.continuous,
      );
      expect(config.motion.stationaryPeriodicAccuracy, TlDesiredAccuracy.low);
      expect(config.motion.stationaryExitDistanceMeters, 500);
      await service.stopLocationUpdates();
      await service.flushRecording();

      MMKVUtil.putBool(MMKVKey.smartPowerSavingEnabled, false);
      await service.startLocationUpdates(true);
      final motion = platform.config!.motion;
      expect(motion.motionDetectionMode, TlMotionDetectionMode.accelerometer);
      expect(motion.disableStopDetection, isTrue);
      expect(motion.stationaryExitDistanceMeters, 0);
      await service.stopLocationUpdates();
      await service.flushRecording();
    });

    test(
      'map following watches without starting background recording',
      () async {
        await service.startLocationUpdates(false);
        expect(preferences.values[MMKVKey.smartPowerSavingEnabled], isNull);
        expect(platform.watchCalls, 1);
        expect(platform.enabled, isFalse);
        expect(platform.config!.app.stopOnTerminate, isTrue);
        expect(platform.config!.app.heartbeatInterval, -1);
        expect(platform.config!.motion.disableMotionActivityUpdates, isTrue);
        expect(platform.motionRequests, 0);
        await service.stopLocationUpdates();
      },
    );

    for (final throwsOnStop in [false, true]) {
      test(
        throwsOnStop
            ? 'watch cleanup retries after stopWatchPosition throws'
            : 'watch cleanup retries after stopWatchPosition returns false',
        () async {
          await service.startLocationUpdates(false);
          platform.failStopWatch = true;
          platform.throwOnStopWatch = throwsOnStop;

          await service.stopLocationUpdates();
          expect(platform.stoppedWatchIds, [1]);

          platform.failStopWatch = false;
          platform.throwOnStopWatch = false;
          await service.stopLocationUpdates();
          expect(platform.stoppedWatchIds, [1, 1]);

          await service.stopLocationUpdates();
          expect(platform.stoppedWatchIds, [1, 1]);
        },
      );
    }

    test('negative watchId does not block subsequent recording and cancels watch listener', () async {
      final watched = StreamController<TlLocation>();
      addTearDown(watched.close);
      platform.watchedLocations = watched;
      platform.failWatchWithNegativeId = true;

      await expectLater(service.startLocationUpdates(false), throwsStateError);
      expect(platform.stoppedWatchIds, [-1]);
      expect(watched.hasListener, isFalse);

      platform.failWatchWithNegativeId = false;
      await service.startLocationUpdates(true);
      expect(service.isRecording, isTrue);
      expect(platform.enabled, isTrue);
      await service.stopLocationUpdates();
      await service.flushRecording();
      expect(platform.stoppedWatchIds, [-1]);
    });

    for (final platformTarget in [TargetPlatform.iOS, TargetPlatform.android]) {
      for (final preference in [null, true, false]) {
        test(
          '${platformTarget.name} missing motion preserves preference $preference and the upgrade',
          () async {
            debugDefaultTargetPlatformOverride = platformTarget;
            if (preference != null) {
              MMKVUtil.putBool(MMKVKey.smartPowerSavingEnabled, preference);
            }
            MMKVUtil.putBool(MMKVKey.permissionSheetShown, true);
            motionPermission = PermissionStatus.denied;
            await service.startLocationUpdates(true);
            expect(platform.motionActivityDisabledOnReady, isTrue);
            expect(
              platform.config!.motion.disableMotionActivityUpdates,
              isTrue,
            );
            expect(platform.config!.motion.disableStopDetection, isTrue);
            expect(platform.config!.motion.stationaryExitDistanceMeters, 0);
            if (platformTarget == TargetPlatform.android) {
              expect(
                platform.config!.android.releaseWakelockWhenStationary,
                isFalse,
              );
            }
            expect(platform.motionRequests, 0);
            expect(
              preferences.values[MMKVKey.smartPowerSavingEnabled],
              preference,
            );
            expect(MMKVUtil.getBool(MMKVKey.permissionSheetShown), isTrue);
            expect(platform.enabled, isTrue);

            motionPermission = PermissionStatus.granted;
            await service.startLocationUpdates(true);
            // Granting motion does not reconfigure or interrupt this session.
            expect(platform.config!.motion.disableStopDetection, isTrue);
            expect(platform.motionActivityDisabledOnReady, isTrue);
            await service.stopLocationUpdates();
            await service.flushRecording();

            await service.startLocationUpdates(true);
            expect(platform.motionActivityDisabledOnReady, isFalse);
            expect(
              platform.config!.motion.disableStopDetection,
              preference == false,
            );
            if (platformTarget == TargetPlatform.android) {
              expect(
                platform.config!.android.releaseWakelockWhenStationary,
                isFalse,
              );
            }
            expect(
              preferences.values[MMKVKey.smartPowerSavingEnabled],
              preference,
            );
            expect(MMKVUtil.getBool(MMKVKey.permissionSheetShown), isTrue);
            await service.stopLocationUpdates();
            await service.flushRecording();
          },
        );
      }
    }

    for (final smartPowerSaving in [true, false]) {
      test(
        'Android foreground-only recording and resume with power saving $smartPowerSaving',
        () async {
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          motionPermission = PermissionStatus.granted;
          MMKVUtil.putBool(MMKVKey.smartPowerSavingEnabled, smartPowerSaving);
          messenger.setMockMethodCallHandler(recoveryChannel, (call) async {
            throw StateError(
              'Android must not call iOS recovery: ${call.method}',
            );
          });

          for (var attempt = 0; attempt < 2; attempt++) {
            expect(await service.canResumeRecording, isTrue);
            await service.startLocationUpdates(true);
            final config = platform.config!;
            expect(service.isRecording, isTrue);
            expect(platform.enabled, isTrue);
            expect(
              config.ios.locationAuthorizationRequest,
              TlAuthorizationRequest.whenInUse,
            );
            expect(config.app.startOnBoot, isFalse);
            expect(config.app.stopOnTerminate, isTrue);
            expect(config.android.locationUpdateInterval, 1000);
            expect(config.android.fastestLocationUpdateInterval, 1000);
            expect(config.android.releaseWakelockWhenStationary, isFalse);
            expect(
              config.motion.stationaryExitDistanceMeters,
              smartPowerSaving ? 500 : 0,
            );
            expect(config.motion.enableGpsTremorOverride, isFalse);
            expect(config.motion.disableMotionActivityUpdates, isFalse);
            expect(config.motion.disableStopDetection, !smartPowerSaving);
            final notification = config.android.foregroundService!;
            expect(notification.enabled, isTrue);
            expect(
              notification.channelName,
              'location_service.android_foreground_notification_channel_name',
            );
            expect(
              notification.notificationTitle,
              'location_service.android_foreground_notification_title',
            );
            expect(
              notification.notificationText,
              'location_service.android_foreground_notification_text',
            );
            expect(platform.motionRequests, 0);
            await service.stopLocationUpdates();
            await service.flushRecording();
          }
          expect(checkedPermissions, contains(Permission.location.value));
          expect(
            checkedPermissions,
            contains(Permission.activityRecognition.value),
          );
          expect(checkedPermissions, contains(Permission.locationAlways.value));
          expect(checkedPermissions, isNot(contains(Permission.sensors.value)));
        },
      );
    }

    test(
      'Android restores recording intent with foreground-only access',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        preferences.values[MMKVKey.isRecording] = true;
        motionPermission = PermissionStatus.denied;

        await service.initialize();
        expect(preferences.values[MMKVKey.isRecording], isTrue);
        expect(platform.enabled, isFalse);
        await service.startLocationUpdates(true);
        expect(service.isRecording, isTrue);
        expect(checkedPermissions, contains(Permission.locationAlways.value));
        await service.stopLocationUpdates();
        await service.flushRecording();
      },
    );
  });

  group('native recording handoff', () {
    late _TraceletQueue platform;
    late _AppRecordingApi backend;
    var restored = true;
    var paused = false;
    var failPauseWrite = false;

    setUp(() {
      RustLib.initMock(api: _TraceletRustApi());
      addTearDown(RustLib.dispose);
      backend = _AppRecordingApi();
      app_rust.RustLib.initMock(api: backend);
      addTearDown(app_rust.RustLib.dispose);
      final previous = TraceletPlatform.instance;
      platform = _TraceletQueue()
        ..enabled = true
        ..liveLocations = StreamController<TlLocation>.broadcast();
      platform.rows
        ..clear()
        ..add(_first);
      TraceletPlatform.instance = platform;
      addTearDown(() async {
        Tracelet.removeListeners();
        await platform.liveLocations!.close();
        TraceletPlatform.instance = previous;
      });
      restored = true;
      paused = false;
      failPauseWrite = false;
      iosAlwaysPermission = PermissionStatus.granted;
      preferences.values[MMKVKey.isRecording] = true;
      messenger.setMockMethodCallHandler(recoveryChannel, (call) async {
        expect(defaultTargetPlatform, TargetPlatform.iOS);
        switch (call.method) {
          case 'isRecordingPaused':
            return paused;
          case 'setRecordingPaused':
            final requestedPause = call.arguments as bool;
            if (requestedPause) {
              expect(platform.enabled, isTrue);
              if (failPauseWrite) {
                throw PlatformException(code: 'RECORDING_PAUSE');
              }
            }
            paused = requestedPause;
            return null;
          case 'isRecordingRestored':
            expect(paused, isFalse);
            return restored;
          default:
            throw StateError('Unexpected recording method: ${call.method}');
        }
      });
    });

    for (final always in [false, true]) {
      test(
        'takes over an enabled session with Always $always without stopping or starting it',
        () async {
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          iosAlwaysPermission = always
              ? PermissionStatus.granted
              : PermissionStatus.denied;
          final recordingStart = DateTime.parse('2026-11-07T00:00:00Z')
              .millisecondsSinceEpoch;
          preferences.recordingStart = recordingStart;
          final service = TraceletLocationService(recordLocation);
          final delivered = <LocationData>[];
          final listener = service.onLocationUpdate(delivered.add);
          addTearDown(listener.cancel);
          await service.initialize();
          await service.flushRecording();
          expect(service.isRecording, isTrue);
          expect(platform.operations, ['ready']);
          expect(backend.recorded, hasLength(1));
          expect(platform.rows, isEmpty);
          expect(platform.config!.app.stopOnTerminate, !always);
          expect(platform.config!.app.startOnBoot, isFalse);
          expect(preferences.recordingStart, recordingStart);

          await service.initialize();
          await service.startLocationUpdates(true);
          await service.startLocationUpdates(true);
          platform.rows.add(_second);
          platform.liveLocations!.add(_traceletFix(3));
          await Future<void>.delayed(Duration.zero);
          await service.flushRecording();
          expect(delivered, hasLength(1));
          expect(backend.recorded, hasLength(2));
          expect(platform.operations, ['ready']);
          expect(preferences.recordingStart, recordingStart);
          await service.stopLocationUpdates();
          await service.flushRecording();
        },
      );
    }

    for (final shortcut in [false, true]) {
      test(
        'an old backend recording with no native session starts ${shortcut ? 'from a shortcut' : 'in the foreground'}',
        () async {
          platform.enabled = false;
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          iosAlwaysPermission = PermissionStatus.denied;
          final recordingStart = DateTime.parse('2026-11-07T00:00:00Z')
              .millisecondsSinceEpoch;
          preferences.recordingStart = recordingStart;
          final manager = GpsManager();
          addTearDown(manager.dispose);
          await manager.toggleMapTracking(false);
          expect(manager.recordingStatus, GpsRecordingStatus.recording);
          expect(platform.operations, ['ready']);
          expect(platform.enabled, isFalse);
          expect(platform.rows, isEmpty);
          expect(backend.recorded, hasLength(1));
          expect(preferences.values[MMKVKey.isRecording], isTrue);
          expect(preferences.recordingStart, recordingStart);
          if (shortcut) {
            expect(
              await manager.changeRecordingState(GpsRecordingStatus.recording),
              isTrue,
            );
          } else {
            manager.readyToStart();
            await manager.toggleMapTracking(false);
          }
          expect(platform.enabled, isTrue);
          expect(platform.operations, ['ready', 'ready', 'start']);
          expect(preferences.recordingStart, recordingStart);
          expect(backend.recorded, hasLength(1));
        },
      );
    }

    test('Android reports a failed attachment and leaves the session and queue intact', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      platform.failNextReady = true;
      final service = TraceletLocationService(recordLocation);

      await expectLater(service.initialize(), throwsStateError);
      expect(service.isRecording, isFalse);
      expect(platform.operations, ['ready']);
      expect(platform.enabled, isTrue);
      expect(platform.rows, [_first]);
      expect(preferences.values[MMKVKey.isRecording], isTrue);
    });

    for (final (failFirstReady, withoutMotion) in [
      (false, false),
      (true, false),
      (false, true),
      (true, true),
    ]) {
      test(
        'restores native recording (without motion: $withoutMotion, retry: $failFirstReady)',
        () async {
          platform.failNextReady = failFirstReady;
          MMKVUtil.putBool(MMKVKey.permissionSheetShown, true);
          motionPermission = withoutMotion
              ? PermissionStatus.denied
              : PermissionStatus.granted;
          platform.isMoving = false;
          final service = TraceletLocationService(recordLocation);
          await service.initialize();
          await service.flushRecording();
          expect(backend.recorded, hasLength(1));
          expect(platform.enabled, isTrue);
          expect(platform.isMoving, withoutMotion);
          expect(platform.config!.motion.disableStopDetection, withoutMotion);
          expect(preferences.values[MMKVKey.smartPowerSavingEnabled], isNull);
          expect(MMKVUtil.getBool(MMKVKey.permissionSheetShown), isTrue);
          expect(platform.config!.app.stopOnTerminate, isFalse);
          expect(
            platform.config!.ios.locationAuthorizationRequest,
            TlAuthorizationRequest.always,
          );

          await service.startLocationUpdates(true);
          platform.rows.add(_second);
          platform.liveLocations!.add(_traceletFix(3));
          await Future<void>.delayed(Duration.zero);

          expect(backend.recorded, hasLength(2));
          expect(platform.rows, isEmpty);
          expect(platform.operations, [
            if (failFirstReady) 'ready',
            'ready',
            if (withoutMotion) 'changePace(true)',
          ]);
          expect(preferences.values[MMKVKey.isRecording], isTrue);

          await service.stopLocationUpdates();
          await service.flushRecording();
        },
      );
    }

    for (final failMarker in [false, true]) {
      test(
        failMarker
            ? 'pausing stops tracking when the iOS pause marker cannot be written'
            : 'pausing before the first frame stops tracking and saves pending fixes',
        () async {
          final manager = GpsManager();
          addTearDown(() async {
            manager.dispose();
            await Future<void>.delayed(Duration.zero);
          });
          await manager.toggleMapTracking(false);
          expect(manager.recordingStatus, GpsRecordingStatus.recording);
          expect(platform.operations, ['ready']);
          platform.rows.add(_second);

          failPauseWrite = failMarker;
          await manager.changeRecordingState(GpsRecordingStatus.paused);

          expect(paused, !failMarker);
          expect(manager.recordingStatus, GpsRecordingStatus.paused);
          expect(platform.enabled, isFalse);
          expect(platform.operations, ['ready', 'stop']);
          expect(backend.recorded, hasLength(2));
          expect(platform.rows, isEmpty);
          expect(preferences.values[MMKVKey.isRecording], isFalse);
        },
      );
    }

    for (final target in [GpsRecordingStatus.paused, GpsRecordingStatus.none]) {
      test('interrupted drain for $target resumes without tracking', () async {
        final manager = GpsManager();
        addTearDown(manager.dispose);
        await manager.toggleMapTracking(false);
        platform.rows.add(_second);
        platform.failedAcknowledgement = _second;

        await expectLater(
          manager.changeRecordingState(target),
          throwsStateError,
        );
        expect(paused, isTrue);
        expect(platform.enabled, isFalse);
        expect(preferences.values[MMKVKey.isRecording], isTrue);
        expect(platform.rows, [_second]);

        final recovery = TraceletLocationService(recordLocation);
        await expectLater(recovery.initialize(), throwsStateError);
        expect(preferences.values[MMKVKey.isRecording], isTrue);

        platform.failedAcknowledgement = null;
        final relaunched = TraceletLocationService(recordLocation);
        await relaunched.initialize();
        expect(platform.rows, isEmpty);
        expect(preferences.values[MMKVKey.isRecording], isFalse);
        expect(platform.operations, isNot(contains('start')));
      });
    }

    test(
      'a failed pause marker clears the intent even if draining fails',
      () async {
        final manager = GpsManager();
        addTearDown(manager.dispose);
        await manager.toggleMapTracking(false);
        platform.rows.add(_second);
        platform.failedAcknowledgement = _second;
        failPauseWrite = true;

        await expectLater(
          manager.changeRecordingState(GpsRecordingStatus.paused),
          throwsStateError,
        );
        expect(paused, isFalse);
        expect(platform.enabled, isFalse);
        expect(preferences.values[MMKVKey.isRecording], isFalse);
      },
    );

    test('a paused journey skips the native queue at cold start', () async {
      preferences.values[MMKVKey.isRecording] = false;
      backend.hasOngoingJourney = true;
      platform.enabled = false;
      final manager = GpsManager();
      addTearDown(manager.dispose);
      manager.readyToStart();
      await manager.toggleMapTracking(false);

      expect(manager.recordingStatus, GpsRecordingStatus.paused);
      expect(platform.operations, isEmpty);
      expect(platform.rows, [_first]);
      expect(backend.recorded, isEmpty);
    });

    test('interrupted queue recovery retains the intent to resume', () async {
      restored = false;
      platform.failedAcknowledgement = _first;
      final service = TraceletLocationService(recordLocation);
      await expectLater(service.initialize(), throwsStateError);
      expect(preferences.values[MMKVKey.isRecording], isTrue);
      expect(platform.rows, [_first]);

      platform.failedAcknowledgement = null;
      final relaunched = TraceletLocationService(recordLocation);
      await relaunched.initialize();
      expect(platform.rows, isEmpty);
      expect(preferences.values[MMKVKey.isRecording], isTrue);
    });

    void testQueueRecovery(
      String name, {
      bool nativeRestored = true,
      LocationPermission authorization = LocationPermission.always,
      bool nativePaused = false,
    }) {
      test('$name drains the queue without adopting native tracking', () async {
        restored = nativeRestored;
        paused = nativePaused;
        permission = authorization == LocationPermission.denied
            ? PermissionStatus.denied
            : PermissionStatus.granted;
        iosAlwaysPermission = authorization == LocationPermission.always
            ? PermissionStatus.granted
            : PermissionStatus.denied;

        final service = TraceletLocationService(recordLocation);
        await service.initialize();

        expect(platform.operations, ['stop', 'ready']);
        expect(platform.enabled, isFalse);
        expect(platform.rows, isEmpty);
        expect(backend.recorded, hasLength(1));
        expect(
          preferences.values[MMKVKey.isRecording],
          !nativePaused && authorization != LocationPermission.denied,
        );

        if (nativePaused) {
          await service.startLocationUpdates(true);
          expect(paused, isFalse);
          expect(platform.enabled, isTrue);
          await service.stopLocationUpdates();
          expect(paused, isTrue);
        }
      });
    }

    testQueueRecovery('ordinary launch', nativeRestored: false);
    testQueueRecovery(
      'While Using',
      authorization: LocationPermission.whileInUse,
    );
    testQueueRecovery(
      'location permission revoked',
      authorization: LocationPermission.denied,
    );
    testQueueRecovery('interrupted pause', nativePaused: true);
  });

  test(
    'failed startup preserves queued fixes without resuming next launch',
    () async {
      RustLib.initMock(api: _TraceletRustApi());
      addTearDown(RustLib.dispose);
      final backend = _AppRecordingApi();
      app_rust.RustLib.initMock(api: backend);
      addTearDown(app_rust.RustLib.dispose);
      final platform = _TraceletQueue()..failStart = true;
      final previousPlatform = TraceletPlatform.instance;
      TraceletPlatform.instance = platform;
      addTearDown(() {
        Tracelet.removeListeners();
        TraceletPlatform.instance = previousPlatform;
      });
      final service = TraceletLocationService(recordLocation);

      await expectLater(service.startLocationUpdates(true), throwsStateError);
      expect(preferences.values[MMKVKey.isRecording], isFalse);
      expect(platform.rows, isNotEmpty);
      platform.operations.clear();

      final relaunched = TraceletLocationService(recordLocation);
      await relaunched.initialize();
      expect(platform.operations, isEmpty);
      expect(platform.rows, isNotEmpty);
      expect(backend.recorded, isEmpty);

      await relaunched.flushRecording(initializeIfNeeded: true);
      expect(platform.operations, ['stop', 'ready']);
      expect(platform.rows, isEmpty);
      expect(backend.recorded, hasLength(3));
    },
  );

  group('GpsManager with Tracelet', () {
    late _AppRecordingApi backend;
    late _TraceletQueue platform;
    late TraceletPlatform previousPlatform;
    late GpsManager manager;
    late GeolocatorPlatform previousNativePlatform;
    late _NativeLocationPlatform nativePlatform;
    const notificationChannel = MethodChannel(
      'notification_when_app_is_killed',
    );
    const toastChannel = MethodChannel('PonnamKarthik/fluttertoast');

    setUp(() async {
      RustLib.initMock(api: _TraceletRustApi());
      backend = _AppRecordingApi();
      app_rust.RustLib.initMock(api: backend);
      platform = _TraceletQueue()..rows.clear();
      previousPlatform = TraceletPlatform.instance;
      TraceletPlatform.instance = platform;
      preferences.values[MMKVKey.isRecording] = true;
      previousNativePlatform = GeolocatorPlatform.instance;
      nativePlatform = _NativeLocationPlatform();
      GeolocatorPlatform.instance = nativePlatform;
      messenger.setMockMethodCallHandler(notificationChannel, (call) async {
        expect(call.method, 'cancelNotificationOnKillService');
        return true;
      });
      messenger.setMockMethodCallHandler(toastChannel, (call) async {
        expect(call.method, 'showToast');
        return true;
      });
      manager = GpsManager();
      await manager.toggleMapTracking(false);
    });
    tearDown(() async {
      manager.dispose();
      await Future<void>.delayed(Duration.zero);
      Tracelet.removeListeners();
      await platform.liveLocations?.close();
      await platform.watchedLocations?.close();
      await nativePlatform.positions.close();
      GeolocatorPlatform.instance = previousNativePlatform;
      TraceletPlatform.instance = previousPlatform;
      app_rust.RustLib.dispose();
      RustLib.dispose();
      for (final channel in [notificationChannel, toastChannel]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });

    test('resume before the first frame reports whether GPS started', () async {
      await manager.changeRecordingState(GpsRecordingStatus.paused);
      var paused = true;
      messenger.setMockMethodCallHandler(recoveryChannel, (call) async {
        if (call.method == 'setRecordingPaused') {
          paused = call.arguments as bool;
        }
        return null;
      });
      permission = PermissionStatus.denied;
      expect(
        await manager.changeRecordingState(GpsRecordingStatus.recording),
        isFalse,
      );
      expect(platform.enabled, isFalse);
      expect(paused, isTrue);

      permission = PermissionStatus.granted;
      expect(
        await manager.changeRecordingState(GpsRecordingStatus.recording),
        isTrue,
      );
      expect(platform.enabled, isTrue);
      expect(paused, isFalse);
      await manager.changeRecordingState(GpsRecordingStatus.paused);
      expect(platform.enabled, isFalse);
    });

    Future<void> startFollowing() async {
      await manager.changeRecordingState(GpsRecordingStatus.paused);
      platform.watchedLocations = StreamController<TlLocation>.broadcast();
      manager.readyToStart();
      await manager.toggleMapTracking(true);
      expect(platform.watchedLocations!.hasListener, isTrue);
    }

    test(
      'map following switches providers and disconnects the previous stream',
      () async {
        await startFollowing();
        platform.watchedLocations!.add(_traceletFix(2));
        await Future<void>.delayed(Duration.zero);
        expect(manager.latestPosition?.longitude, 2);

        expect(
          await manager.setLocationBackend(LocationBackend.native),
          isTrue,
        );
        expect(manager.locationBackend, LocationBackend.native);
        expect(selectedLocationBackend, LocationBackend.native);
        expect(manager.mapTracking, isTrue);
        expect(platform.watchedLocations!.hasListener, isFalse);
        expect(nativePlatform.positions.hasListener, isTrue);
        platform.watchedLocations!.add(_traceletFix(9));
        nativePlatform.emit(3);
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(manager.latestPosition?.longitude, 3);

        expect(
          await manager.setLocationBackend(LocationBackend.tracelet),
          isTrue,
        );
        expect(manager.mapTracking, isTrue);
        expect(selectedLocationBackend, LocationBackend.tracelet);
        expect(nativePlatform.positions.hasListener, isFalse);
        expect(nativePlatform.starts, 1);
        expect(nativePlatform.stops, 1);
        expect(platform.watchCalls, 2);
        expect(platform.stopWatchCalls, 1);
        nativePlatform.emit(9);
        platform.watchedLocations!.add(_traceletFix(4));
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(manager.latestPosition?.longitude, 4);
        expect(backend.recorded, isEmpty);
      },
    );

    test('recording prevents switching providers', () async {
      manager.readyToStart();
      await manager.toggleMapTracking(false);
      expect(manager.recordingStatus, GpsRecordingStatus.recording);
      expect(await manager.setLocationBackend(LocationBackend.native), isFalse);
      expect(manager.locationBackend, LocationBackend.tracelet);
      expect(platform.enabled, isTrue);
      expect(nativePlatform.starts, 0);
    });

    for (final target in [LocationBackend.native, LocationBackend.tracelet]) {
      test(
        'a failed $target start restores following and permits retry',
        () async {
          await startFollowing();
          if (target == LocationBackend.tracelet) {
            await manager.setLocationBackend(LocationBackend.native);
            platform.failWatch = true;
          } else {
            nativePlatform.failStart = true;
          }
          final previous = manager.locationBackend;

          await expectLater(
            manager.setLocationBackend(target),
            throwsStateError,
          );
          expect(manager.locationBackend, previous);
          expect(selectedLocationBackend, previous);
          expect(manager.mapTracking, isTrue);
          expect(
            nativePlatform.positions.hasListener,
            previous == LocationBackend.native,
          );
          expect(
            platform.watchedLocations!.hasListener,
            previous == LocationBackend.tracelet,
          );

          nativePlatform.failStart = false;
          platform.failWatch = false;
          expect(await manager.setLocationBackend(target), isTrue);
          expect(manager.locationBackend, target);
          expect(selectedLocationBackend, target);
          expect(manager.mapTracking, isTrue);
        },
      );
    }

    test(
      'a failed preference write stops the target and restores following',
      () async {
        await startFollowing();
        preferences.failedKey = 'Settings.useLegacyLocationBackend';

        await expectLater(
          manager.setLocationBackend(LocationBackend.native),
          throwsStateError,
        );
        expect(manager.locationBackend, LocationBackend.tracelet);
        expect(selectedLocationBackend, LocationBackend.tracelet);
        expect(manager.mapTracking, isTrue);
        expect(nativePlatform.positions.hasListener, isFalse);
        expect(nativePlatform.starts, 1);
        expect(nativePlatform.stops, 1);
        expect(platform.watchedLocations!.hasListener, isTrue);

        preferences.failedKey = null;
        expect(
          await manager.setLocationBackend(LocationBackend.native),
          isTrue,
        );
      },
    );

    test('a failed fix is discarded and later fixes finish normally', () async {
      manager.readyToStart();
      await manager.toggleMapTracking(false);
      backend.events.clear();
      platform.rows.addAll([_first, _second]);
      backend.failNextWrite = true;

      await manager.changeRecordingState(GpsRecordingStatus.none);

      expect(backend.events, ['record', 'record', 'finalize']);
      expect(backend.recorded.single.rawGpsPoint.point.longitude, 3);
      expect(platform.rows, isEmpty);
      expect(manager.recordingStatus, GpsRecordingStatus.none);
    });

    test('a failed native stop remains recording and can retry finishing without losing queued fixes', () async {
      manager.readyToStart();
      await manager.toggleMapTracking(false);
      expect(manager.recordingStatus, GpsRecordingStatus.recording);
      backend.events.clear();
      platform.operations.clear();
      platform.rows.add(_first);
      platform.failStop = true;

      await expectLater(
        manager.changeRecordingState(GpsRecordingStatus.none),
        throwsStateError,
      );
      platform.failStop = false;
      expect(manager.recordingStatus, GpsRecordingStatus.recording);
      expect(platform.enabled, isTrue);
      expect(platform.rows, [_first]);
      expect(backend.recorded, isEmpty);
      expect(backend.events, isEmpty);

      await manager.changeRecordingState(GpsRecordingStatus.none);
      expect(platform.operations, ['stop', 'stop']);
      expect(platform.enabled, isFalse);
      expect(backend.events, ['record', 'finalize']);
      expect(backend.recorded, hasLength(1));
      expect(platform.rows, isEmpty);
      expect(preferences.values[MMKVKey.isRecording], isFalse);
      expect(manager.recordingStatus, GpsRecordingStatus.none);
    });

    test('a failed cold start leaves recording paused', () async {
      platform.failStart = true;
      final paused = Completer<void>();
      manager.addListener(() {
        if (manager.recordingStatus == GpsRecordingStatus.paused &&
            !paused.isCompleted) {
          paused.complete();
        }
      });

      manager.readyToStart();
      await paused.future.timeout(const Duration(seconds: 2));
      await manager.toggleMapTracking(false);
      expect(manager.recordingStatus, GpsRecordingStatus.paused);
      expect(platform.enabled, isFalse);
      expect(preferences.values[MMKVKey.isRecording], isFalse);
      expect(
        platform.operations.where((operation) => operation == 'start'),
        hasLength(1),
      );
    });

    test(
      'live fixes update the map without recording the same point twice',
      () async {
        platform.liveLocations = StreamController<TlLocation>.broadcast();
        manager.readyToStart();
        await manager.toggleMapTracking(false);
        platform.rows.add(_first);
        platform.liveLocations!.add(_traceletFix(2));
        await Future<void>.delayed(Duration.zero);

        expect(manager.latestPosition?.latitude, 1);
        expect(backend.recorded, hasLength(1));
        expect(platform.rows, isEmpty);
        await manager.changeRecordingState(GpsRecordingStatus.paused);
      },
    );
  });

  test(
    'Tracelet acknowledges committed fixes and replays failed acknowledgements',
    () async {
      RustLib.initMock(api: _TraceletRustApi());
      addTearDown(RustLib.dispose);
      final platform = _TraceletQueue();
      final previousPlatform = TraceletPlatform.instance;
      TraceletPlatform.instance = platform;
      addTearDown(() {
        Tracelet.removeListeners();
        TraceletPlatform.instance = previousPlatform;
      });
      final recorded = <double>[];
      final service = TraceletLocationService((data) async {
        recorded.add(data.longitude);
      });
      platform.failedAcknowledgement = _second;
      await expectLater(
        service.flushRecording(initializeIfNeeded: true),
        throwsStateError,
      );
      expect(platform.rows, [_second, _third]);
      expect(recorded, [2.0, 3.0]);

      platform.failedAcknowledgement = null;
      await service.flushRecording();
      expect(platform.rows, isEmpty);
      expect(recorded, [2.0, 3.0, 3.0, 4.0]);
    },
  );

  test('Notifies when a fix inside a Tracelet drain ends a journey', () async {
    RustLib.initMock(api: _TraceletRustApi());
    addTearDown(RustLib.dispose);
    final backend = _AppRecordingApi()..finalizeAtLongitude = 3;
    app_rust.RustLib.initMock(api: backend);
    addTearDown(app_rust.RustLib.dispose);
    final previousPlatform = TraceletPlatform.instance;
    final platform = _TraceletQueue();
    TraceletPlatform.instance = platform;
    addTearDown(() {
      Tracelet.removeListeners();
      TraceletPlatform.instance = previousPlatform;
    });

    var finalized = 0;
    final service = createLocationService(
      LocationBackend.tracelet,
      () => finalized++,
    );
    await service.flushRecording(initializeIfNeeded: true);

    expect(backend.recorded.map((fix) => fix.rawGpsPoint.point.longitude), [
      2,
      3,
      4,
    ]);
    expect(finalized, 1);
    expect(platform.rows, isEmpty);
  });

  test(
    'Recovery skips pre-recording fixes and keeps fixes from the start time',
    () async {
      RustLib.initMock(api: _TraceletRustApi());
      addTearDown(RustLib.dispose);
      final backend = _AppRecordingApi();
      app_rust.RustLib.initMock(api: backend);
      addTearDown(app_rust.RustLib.dispose);
      final platform = _TraceletQueue();
      final previousPlatform = TraceletPlatform.instance;
      TraceletPlatform.instance = platform;
      addTearDown(() {
        Tracelet.removeListeners();
        TraceletPlatform.instance = previousPlatform;
      });

      preferences.values[MMKVKey.isRecording] = true;
      final start = DateTime.utc(2026, 11, 7);
      preferences.recordingStart = start.millisecondsSinceEpoch;
      platform.rows.insert(0, _beforeStart);
      final before = DateTime.now().millisecondsSinceEpoch;
      await createLocationService(LocationBackend.tracelet).initialize();
      final after = DateTime.now().millisecondsSinceEpoch;

      expect(backend.recorded.map((p) => p.rawGpsPoint.point.longitude), [
        2,
        3,
        4,
      ]);
      for (final point in backend.recorded) {
        expect(point.rawGpsPoint.timestampMs, start.millisecondsSinceEpoch);
        expect(point.rawGpsPoint.point.latitude, 1);
        expect(point.rawGpsPoint.accuracy, 5);
        expect(point.rawGpsPoint.altitude, 6);
        expect(point.rawGpsPoint.speed, 7);
        expect(point.receivedTimestampMs, inInclusiveRange(before, after));
      }
      expect(platform.rows, isEmpty);
    },
  );
}

TlLocation _traceletFix(double longitude) => TlLocation(
  coords: TlCoords(
    latitude: 1,
    longitude: longitude,
    accuracy: 5,
    speed: 1,
    heading: 0,
    altitude: 0,
    altitudeAccuracy: 0,
    speedAccuracy: 0,
    headingAccuracy: 0,
  ),
  battery: TlBattery(level: 1, isCharging: false),
  timestamp: DateTime.now().toUtc().toIso8601String(),
  uuid: _first,
  isMoving: true,
  odometer: 0,
);

class _NativeLocationPlatform extends GeolocatorPlatform {
  late final positions = StreamController<Position>.broadcast(
    onListen: () => starts++,
    onCancel: () => stops++,
  );
  int starts = 0;
  int stops = 0;
  bool failStart = false;

  @override
  Future<bool> isLocationServiceEnabled() async => true;

  @override
  Future<Position?> getLastKnownPosition({
    bool forceLocationManager = false,
  }) async => null;

  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) {
    if (failStart) throw StateError('Could not start native locations');
    return positions.stream;
  }

  void emit(double longitude) => positions.add(
    Position(
      longitude: longitude,
      latitude: 1,
      timestamp: DateTime.now(),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 1,
      speedAccuracy: 0,
    ),
  );
}

class _AppRecordingApi extends Fake implements app_rust.RustLibApi {
  final recorded = <ExtendedRawGPSPoint>[];
  bool failNextWrite = false;
  bool hasOngoingJourney = false;
  double? finalizeAtLongitude;
  final events = <String>[];

  @override
  Future<bool> crateApiApiHasOngoingJourney() async => hasOngoingJourney;

  @override
  Future<bool> crateApiApiTryAutoFinalizeJourney() async => false;

  @override
  Future<bool> crateApiApiFinalizeOngoingJourney() async {
    events.add('finalize');
    final finalized = hasOngoingJourney;
    hasOngoingJourney = false;
    return finalized;
  }

  @override
  Future<LocationUpdateResult> crateApiApiOnLocationUpdate({
    required ExtendedRawGPSPoint data,
  }) async {
    events.add('record');
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('Could not commit fix');
    }
    hasOngoingJourney = true;
    recorded.add(data);
    return LocationUpdateResult(
      previousJourneyFinalized:
          data.rawGpsPoint.point.longitude == finalizeAtLongitude,
    );
  }
}

class _TraceletRustApi extends Fake implements RustLibApi {
  @override
  TripManagerDart crateApiDartTripTripManagerDartNew() => _TripManager();
}

class _TripManager extends Fake implements TripManagerDart {
  @override
  void reset() {}

  @override
  void onLocationReceived({
    required double latitude,
    required double longitude,
    required int timestampMs,
  }) {}
}

class _HeartbeatTracelet extends TraceletPlatform {
  @override
  Future<List<Map<String, Object?>>> getLocations([
    Map<String, Object?>? query,
  ]) async => [];

  TlConfig? config;
  bool? motionActivityDisabledOnReady;
  int motionRequests = 0;
  bool enabled = false;
  bool isMoving = true;
  bool failStart = false;
  bool failStop = false;
  bool failWatch = false;
  bool failWatchWithNegativeId = false;
  int watchCalls = 0;
  int stopWatchCalls = 0;
  bool failStopWatch = false;
  bool throwOnStopWatch = false;
  final stoppedWatchIds = <int>[];
  final operations = <String>[];
  StreamController<TlLocation>? liveLocations;
  StreamController<TlLocation>? watchedLocations;

  @override
  Future<MotionAuthorizationStatus> requestMotionAuthorization() async {
    motionRequests++;
    return MotionAuthorizationStatus.granted;
  }

  @override
  Future<Map<String, Object?>> setConfig(TlConfig config) async {
    this.config!.motion.disableMotionActivityUpdates =
        config.motion.disableMotionActivityUpdates;
    return {'enabled': false};
  }

  @override
  Stream<Map<String?, Object?>> get remoteConfigEvents => const Stream.empty();
  @override
  Stream<TlLocation> get locationEvents =>
      liveLocations?.stream ?? const Stream.empty();
  @override
  Stream<TlLocation> get watchPositionEvents =>
      watchedLocations?.stream ?? const Stream.empty();
  @override
  Stream<TlLocation> get motionChangeEvents => const Stream.empty();
  @override
  Future<Map<String, Object?>> getState() async => {'enabled': enabled};
  @override
  Future<Map<String, Object?>> ready(TlConfig config) async {
    operations.add('ready');
    this.config = config;
    motionActivityDisabledOnReady = config.motion.disableMotionActivityUpdates;
    return {'enabled': enabled, 'isMoving': isMoving};
  }

  @override
  Future<Map<String, Object?>> start() async {
    operations.add('start');
    if (failStart) throw StateError('Could not start location tracking');
    if (!enabled) isMoving = config!.motion.isMoving!;
    enabled = true;
    return {'enabled': true, 'isMoving': isMoving};
  }

  @override
  Future<Map<String, Object?>> stop() async {
    operations.add('stop');
    if (failStop) throw StateError('Could not stop location tracking');
    enabled = false;
    return {'enabled': false};
  }

  @override
  Future<int> watchPosition(TlCurrentPositionOptions options) async {
    watchCalls++;
    if (failWatch) throw StateError('Could not watch positions');
    if (failWatchWithNegativeId) return -1;
    return watchCalls;
  }

  @override
  Future<bool> stopWatchPosition(int watchId) async {
    stopWatchCalls++;
    stoppedWatchIds.add(watchId);
    if (throwOnStopWatch) throw StateError('Could not stop watching positions');
    return !failStopWatch && watchId > 0;
  }
}

class _TraceletQueue extends _HeartbeatTracelet {
  final rows = [_first, _invalid, _second, _third];
  String? failedAcknowledgement;
  bool failNextReady = false;
  bool _ready = false;

  @override
  Stream<Map<String?, Object?>> get remoteConfigEvents => const Stream.empty();

  @override
  Future<Map<String, Object?>> ready(TlConfig config) async {
    if (failNextReady) {
      operations.add('ready');
      failNextReady = false;
      throw StateError('Could not configure Tracelet');
    }
    _ready = true;
    return super.ready(config);
  }

  @override
  Future<bool> changePace(bool moving) async {
    operations.add('changePace($moving)');
    isMoving = moving;
    return true;
  }

  @override
  Future<List<Map<String, Object?>>> getLocations([
    Map<String, Object?>? query,
  ]) async {
    expect(_ready, isTrue);
    return [
      for (final uuid in rows)
        {
          'uuid': uuid,
          'timestamp': uuid == _beforeStart
              ? '2026-11-06T23:59:59.999Z'
              : '2026-11-07T00:00:00Z',
          'coords': {
            'latitude': uuid == _invalid ? 91 : 1,
            'longitude': switch (uuid) {
              _second => 3,
              _third => 4,
              _ => 2,
            },
            'accuracy': 5,
            'altitude': 6,
            'speed': 7,
          },
        },
    ];
  }

  @override
  Future<bool> destroyLocation(String uuid) async =>
      uuid != failedAcknowledgement && rows.remove(uuid);
}

class _Preferences extends MMKVPluginPlatform {
  final values = <String, bool>{};
  String? failedKey;
  int recordingStart = 0;

  @override
  int Function(Pointer<Void>, Pointer<Utf8>, int) encodeInt64Func() =>
      (_, key, value) {
        expect(key.toDartString(), MMKVKey.recordingStartedAtMs);
        recordingStart = value;
        return 1;
      };

  @override
  int Function(Pointer<Void>, Pointer<Utf8>, int) decodeInt64Func() =>
      (_, key, fallback) => key.toDartString() == MMKVKey.recordingStartedAtMs
      ? recordingStart
      : fallback;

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
        final name = key.toDartString();
        if (name == failedKey) return 0;
        values[name] = value != 0;
        return 1;
      };

  @override
  int Function(Pointer<Void>, Pointer<Utf8>, int) decodeBoolFunc() =>
      (_, key, fallback) =>
          (values[key.toDartString()] ?? (fallback != 0)) ? 1 : 0;
}
