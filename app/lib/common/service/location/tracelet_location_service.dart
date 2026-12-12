import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/common/mmkv_util.dart';
import 'package:memolanes/common/service/permission_service.dart';
import 'package:mutex/mutex.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:tracelet/tracelet.dart' as tl;

import 'location_service.dart';
import 'recording_notification_text.dart';

class TraceletLocationService extends ILocationService {
  TraceletLocationService(this._recordLocation);

  final Future<void> Function(LocationData data) _recordLocation;

  final _locations = StreamController<LocationData>.broadcast();
  final _recordingQueue = Mutex();
  StreamSubscription<tl.Location>? _locationSubscription;
  int? _watchId;
  bool _ready = false;
  bool _recording = false;
  bool _drainScheduled = false;

  @override
  LocationBackend get locationBackend => LocationBackend.tracelet;

  @override
  bool get isRecording => _recording;

  Future<bool> get canResumeRecording =>
      PermissionService().checkLocationPermission();

  @override
  Future<void> initialize() => _recordingQueue.protect(() async {
    if (_recording || !MMKVUtil.getBool(MMKVKey.isRecording)) return;
    // Only iOS exposes pause and restoration markers before ready().
    final isIos = defaultTargetPlatform == TargetPlatform.iOS;
    final paused = isIos && await tl.Tracelet.isContinuousRecordingPaused();
    final restored = isIos && !paused && await _hasRestoredIosRecording();
    final canResume = !paused && (restored || await canResumeRecording);
    if (!paused && !canResume) _saveRecordingIntent(false);

    if (canResume && (!isIos || restored)) {
      _recording = restored;
      try {
        await _bindRestoredRecording();
      } catch (error, stackTrace) {
        if (!restored) rethrow;
        log.error(
          '[Tracelet] Binding restored recording failed: $error',
          stackTrace,
        );
      }
      if (_recording) {
        _scheduleRecordingDrain();
        return;
      }
    } else {
      await _configure(false);
    }
    await _writeRecordingQueue();
    if (paused) _saveRecordingIntent(false);
  });

  Future<bool> _hasRestoredIosRecording() async {
    try {
      return await Permission.locationAlways.isGranted &&
          await tl.Tracelet.hasRestoredContinuousRecording();
    } catch (error, stackTrace) {
      log.error(
        '[Tracelet] Checking restored iOS recording failed: $error',
        stackTrace,
      );
      return false;
    }
  }

  Future<void> _bindRestoredRecording() async {
    if (!_ready || !_recording) {
      _recording = (await _configure(
        true,
        preserveNativeRecording: true,
      )).enabled;
    }
    if (!_recording) return;
    _listenToRecording();
    log.info('[Tracelet] Attached to the restored recording');
  }

  void _saveRecordingIntent(bool recording) {
    if (!MMKVUtil.putBool(MMKVKey.isRecording, recording)) {
      throw StateError('Could not save the Tracelet recording state');
    }
  }

  Future<void> _stopPersistedTracking() async {
    if ((await tl.Tracelet.getState()).enabled) await _stopNativeTracking();
  }

  Future<void> _stopNativeTracking() async {
    if ((await tl.Tracelet.stop()).enabled) {
      throw StateError('Tracelet remained enabled after stopping');
    }
    _recording = false;
  }

  @override
  Future<void> startLocationUpdates(bool enableBackground) async {
    if (enableBackground && _recording) {
      _scheduleRecordingDrain();
      return;
    }
    if (_locationSubscription != null || _watchId != null) return;

    try {
      if (enableBackground) {
        if (!await canResumeRecording) {
          throw StateError('Tracelet recording requires location access');
        }
        _saveRecordingIntent(true);
        _listenToRecording();
      }

      await _configure(enableBackground);
      if (!enableBackground) {
        final watchId = await tl.Tracelet.watchPosition(_onLocation);
        if (watchId < 0) {
          try {
            await tl.Tracelet.stopWatchPosition(watchId);
          } catch (error, stackTrace) {
            log.error(
              '[Tracelet] Could not clean up position watcher: $error',
              stackTrace,
            );
          }
          throw StateError('Tracelet could not watch positions');
        }
        _watchId = watchId;
      } else {
        if (defaultTargetPlatform == TargetPlatform.iOS) {
          await tl.Tracelet.setContinuousRecordingPaused(false);
        }
        final state = await tl.Tracelet.start();
        if (!state.enabled) throw StateError('Tracelet tracking did not start');
        _recording = true;
        _scheduleRecordingDrain();
      }
    } catch (error, stackTrace) {
      log.error(
        '[Tracelet] Starting location updates failed: $error',
        stackTrace,
      );
      if (enableBackground) {
        try {
          _saveRecordingIntent(false);
        } catch (cleanupError, cleanupStackTrace) {
          log.error(
            '[Tracelet] Saving the failed recording state failed: $cleanupError',
            cleanupStackTrace,
          );
        }
      }
      try {
        await _stopNativeTracking();
      } catch (cleanupError, cleanupStackTrace) {
        log.error(
          '[Tracelet] Could not stop after startup failed: $cleanupError',
          cleanupStackTrace,
        );
      }
      await _cancelListeners();
      rethrow;
    }
  }

  void _listenToRecording() {
    _locationSubscription = tl.Tracelet.locationStream.listen(
      _onLocation,
      onError: (Object error, StackTrace stackTrace) {
        log.error('[Tracelet] Location stream failed: $error', stackTrace);
      },
    );
  }

  @override
  Future<void> stopLocationUpdates() async {
    if (!_recording && _locationSubscription == null && _watchId == null) {
      return;
    }
    var nativePauseSaved = false;
    if (_recording && defaultTargetPlatform == TargetPlatform.iOS) {
      try {
        await tl.Tracelet.setContinuousRecordingPaused(true);
        nativePauseSaved = true;
      } catch (error, stackTrace) {
        log.error(
          '[Tracelet] Saving iOS pause marker failed: $error',
          stackTrace,
        );
      }
    }
    try {
      // With a native pause marker, GpsManager clears the intent after draining.
      if (_recording && !nativePauseSaved) _saveRecordingIntent(false);
    } finally {
      // The iOS SDK leaves Core Location running after stopWatchPosition().
      await _stopNativeTracking();
      await _cancelListeners();
    }
  }

  Future<void> _cancelListeners() async {
    final watchId = _watchId;
    if (watchId != null) {
      try {
        if (!await tl.Tracelet.stopWatchPosition(watchId)) {
          throw StateError('Tracelet could not stop the position watcher');
        }
        _watchId = null;
      } catch (error, stackTrace) {
        log.error(
          '[Tracelet] Position watcher cleanup failed: $error',
          stackTrace,
        );
      }
    }

    final subscription = _locationSubscription;
    _locationSubscription = null;
    try {
      await subscription?.cancel();
    } catch (error, stackTrace) {
      log.error('[Tracelet] Event listener cleanup failed: $error', stackTrace);
    }
  }

  @override
  StreamSubscription<LocationData> onLocationUpdate(
    void Function(LocationData) callback,
  ) => _locations.stream.listen(callback);

  @override
  Future<void> flushRecording({bool initializeIfNeeded = false}) =>
      _recordingQueue.protect(() async {
        if (!_ready &&
            !_recording &&
            !initializeIfNeeded &&
            !MMKVUtil.getBool(MMKVKey.isRecording)) {
          return;
        }
        await _writeRecordingQueue();
      });

  void _scheduleRecordingDrain() {
    if (!_recording || _drainScheduled) return;
    _drainScheduled = true;
    unawaited(
      _recordingQueue
          .protect(() async {
            _drainScheduled = false;
            if (_recording) await _writeRecordingQueue();
          })
          .catchError((Object error, StackTrace stackTrace) {
            log.error(
              '[Tracelet] Draining the recording queue failed: $error',
              stackTrace,
            );
          }),
    );
  }

  Future<void> _writeRecordingQueue() async {
    if (_recording && _locationSubscription == null) {
      await _bindRestoredRecording();
    }
    // The SDK returns an empty queue before ready(), even when rows exist.
    if (!_ready) await _configure(false);
    while (true) {
      final locations = await tl.Tracelet.getLocations(
        const tl.SQLQuery(limit: 100),
      );
      if (locations.isEmpty) return;
      for (final location in locations) {
        final uuid = location.uuid;
        LocationData? data;
        try {
          data = _toLocationData(location);
        } on FormatException catch (error, stackTrace) {
          log.error(
            '[Tracelet] Discarding an invalid queued fix: $error',
            stackTrace,
          );
        }
        if (data != null) await _recordLocation(data);
        if (!await tl.Tracelet.destroyLocation(uuid)) {
          throw StateError(
            'Tracelet could not remove a processed location from its queue',
          );
        }
      }
    }
  }

  Future<tl.State> _configure(
    bool enableBackground, {
    bool preserveNativeRecording = false,
  }) async {
    if (!_ready && !preserveNativeRecording) {
      // Before ready(), getState() doesn't expose the saved enabled flag.
      await _stopNativeTracking();
    } else if (!enableBackground) {
      await _stopPersistedTracking();
    }
    final motionAuthorization = enableBackground
        ? await PermissionService().motionPermission.status
        : PermissionStatus.denied;
    final config = await _config(
      enableBackground,
      motionAuthorization.isGranted,
    );
    final state = await tl.Tracelet.ready(config);
    // ready() restores the last pace, including a stationary session with GPS off.
    if (preserveNativeRecording &&
        state.enabled &&
        !motionAuthorization.isGranted &&
        !state.isMoving &&
        !await tl.Tracelet.changePace(true)) {
      throw StateError(
        'Could not resume continuous GPS on the restored recording',
      );
    }
    _ready = true;
    if (enableBackground && !motionAuthorization.isGranted) {
      log.info(
        '[Tracelet] Motion activity unavailable or not authorized '
        '($motionAuthorization); using continuous recording',
      );
    }
    return state;
  }

  Future<tl.Config> _config(
    bool enableBackground,
    bool enableMotionActivity,
  ) async {
    final hasAlwaysLocation = await Permission.locationAlways.isGranted;
    final base = tl.Config.balanced();
    final notification =
        enableBackground && defaultTargetPlatform == TargetPlatform.android
        ? await loadRecordingNotificationText()
        : null;
    const accelerometerStopDelay = Duration(minutes: 2);
    final useSmartPowerSaving =
        enableMotionActivity &&
        MMKVUtil.getBool(MMKVKey.smartPowerSavingEnabled, defaultValue: true);
    return base.copyWith(
      geo: base.geo.copyWith(
        // Preserve route detail at the moving pace.
        desiredAccuracy: tl.DesiredAccuracy.high,
        distanceFilter: 0,
        enableAdaptiveMode: false,
        filter: base.geo.filter.mergedWith(
          // The default ceiling filters out aircraft speeds.
          const tl.LocationFilter(maxImpliedSpeed: 0),
        ),
      ),
      app: base.app.copyWith(
        stopOnTerminate:
            !enableBackground ||
            (defaultTargetPlatform != TargetPlatform.iOS && !hasAlwaysLocation),
        startOnBoot: false,
        heartbeatInterval: enableBackground ? 60 : -1,
      ),
      ios: base.ios.copyWith(
        locationAuthorizationRequest: hasAlwaysLocation
            ? tl.LocationAuthorizationRequest.always
            : tl.LocationAuthorizationRequest.whenInUse,
        disableLocationAuthorizationAlert: true,
      ),
      android: defaultTargetPlatform == TargetPlatform.android
          ? base.android.copyWith(
              locationUpdateInterval: 1000,
              fastestLocationUpdateInterval: 1000,
              releaseWakelockWhenStationary: false,
              foregroundService: tl.ForegroundServiceConfig(
                enabled: enableBackground,
                notificationPriority: tl.NotificationPriority.low,
                // Tracelet reposts the ongoing notification on backgrounding.
                notificationOnlyAlertOnce: true,
                channelName: notification?.channelName,
                notificationTitle: notification?.title,
                notificationText: notification?.text,
              ),
            )
          : base.android,
      motion: base.motion.mergedWith(
        tl.MotionConfig(
          stopTimeout: enableBackground
              ? accelerometerStopDelay.inMinutes
              : null,
          speedStationaryDelay: enableBackground ? 90 : null,
          speedMovingThreshold: enableBackground
              ? const tl.MotionConfig().speedMovingThreshold
              : null,
          // Slow movement must not be overridden by a near-zero GPS reading.
          enableGpsTremorOverride: enableBackground ? false : null,
          speedWakeConfirmCount: enableBackground ? 3 : null,
          stationaryExitDistanceMeters: useSmartPowerSaving ? 500 : 0,
          stationaryTrackingMode: enableBackground
              ? tl.StationaryTrackingMode.continuous
              : null,
          stationaryPeriodicAccuracy: enableBackground
              ? tl.DesiredAccuracy.low
              : null,
          isMoving: true,
          disableMotionActivityUpdates: !enableMotionActivity,
          motionDetectionMode: useSmartPowerSaving
              ? null
              : tl.MotionDetectionMode.accelerometer,
          disableStopDetection: !useSmartPowerSaving,
        ),
      ),
      persistence: tl.PersistenceConfig(
        // Keep background fixes until Flutter consumes them.
        maxDaysToPersist: -1,
        persistMode: enableBackground
            ? tl.PersistMode.location
            : tl.PersistMode.none,
        disableProviderChangeRecord: true,
      ),
      http: const tl.HttpConfig(autoSync: false),
    );
  }

  void _onLocation(tl.Location location) {
    _scheduleRecordingDrain();
    try {
      _locations.add(_toLocationData(location));
    } catch (error, stackTrace) {
      log.error(
        '[Tracelet] Location event could not be converted: $error',
        stackTrace,
      );
    }
  }

  static LocationData _toLocationData(tl.Location location) {
    final coords = location.coords;
    final timestampMs = DateTime.tryParse(location.timestamp)
        ?.millisecondsSinceEpoch;
    if (timestampMs == null ||
        timestampMs <= 0 ||
        !coords.latitude.isFinite ||
        coords.latitude.abs() > 90 ||
        !coords.longitude.isFinite ||
        coords.longitude.abs() > 180 ||
        !coords.accuracy.isFinite ||
        coords.accuracy < 0) {
      throw const FormatException('Tracelet location has invalid fix data');
    }
    return LocationData(
      latitude: coords.latitude,
      longitude: coords.longitude,
      timestampMs: timestampMs,
      accuracy: coords.accuracy,
      altitude: coords.altitude.isFinite ? coords.altitude : null,
      speed: coords.speed.isFinite && coords.speed >= 0 ? coords.speed : null,
    );
  }
}
