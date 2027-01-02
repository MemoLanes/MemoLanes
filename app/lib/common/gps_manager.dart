import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/widgets.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:memolanes/common/journey_idle_timer.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/common/mmkv_util.dart';
import 'package:memolanes/common/recording_health_service.dart';
import 'package:memolanes/common/service/location/last_known_location.dart';
import 'package:memolanes/common/service/location/location_service.dart';
import 'package:memolanes/common/service/location/location_service_factory.dart';
import 'package:memolanes/common/service/permission_service.dart';
import 'package:memolanes/src/rust/main_db.dart';
import 'package:memolanes/utils/nav_helper.dart';
import 'package:memolanes/src/rust/api/api.dart' as api;
import 'package:mutex/mutex.dart';
import 'package:notification_when_app_is_killed/model/args_for_ios.dart';
import 'package:notification_when_app_is_killed/model/args_for_kill_notification.dart';
import 'package:notification_when_app_is_killed/notification_when_app_is_killed.dart';
import 'package:permission_handler/permission_handler.dart';

enum GpsRecordingStatus { none, recording, paused }

// `recording` requires background location but `justForTracking` does not.
enum _InternalState { off, recording, justForTracking }

bool _positionTooOld(LocationData data, {int staleThresholdMs = 12 * 1000}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return now - data.timestampMs >= staleThresholdMs;
}

const _lastKnownPositionMaxAge = Duration(seconds: 30);

class GpsManager extends ChangeNotifier {
  late ILocationService _locationService;
  var recordingStatus = GpsRecordingStatus.none;
  var mapTracking = false;
  LocationData? latestPosition;

  final _journeyFinalizedController = StreamController<void>.broadcast();

  // TODO: In a later version of the achievement system, we should get this
  // notification from the rust side, or pull the backend for updates(the
  // backend query will be every cheap).
  Stream<void> get journeyFinalized => _journeyFinalizedController.stream;

  // OS-cached last known location, used purely as a transient UI fallback
  // while the live stream is still acquiring its first fix. Never feed this
  // into journey recording. Cleared when it expires, a real fix arrives, or
  // the location service is turned off.
  LocationData? lastKnownPosition;

  // Keep tracking of the actual internal state which represents the state of
  // gps stream. This is derived from `recordingStatus` and `mapTracking`.
  _InternalState _internalState = _InternalState.off;

  final Mutex _m = Mutex();

  Timer? _lastPositionTooOldTimer;

  StreamSubscription<LocationData>? _locationUpdateSub;

  // Notify the user that the recording was unexpectedly stopped.
  // The app is a little hacky so I minted: https://github.com/flutter/flutter/issues/156139
  final _notificationWhenAppIsKilledPlugin = NotificationWhenAppIsKilled();

  late final _idleTimer = JourneyIdleTimer(_checkIdleJourney);
  Timer? _pausedResumeTimer;
  late final AppLifecycleListener _lifecycle;

  // Map tracking and localized notifications wait for the first frame.
  bool _fullyReady = false;

  GpsManager({bool? wasRecording}) {
    _locationService = createLocationService(null, _showJourneySaved);
    _lifecycle = AppLifecycleListener(onResume: _onResume);
    _initState(wasRecording);
  }

  LocationBackend get locationBackend => _locationService.locationBackend;

  Future<bool> setLocationBackend(
    LocationBackend backend,
  ) => _m.protect(() async {
    if (backend == locationBackend) return true;
    if (recordingStatus == GpsRecordingStatus.recording) return false;
    final previous = _locationService;
    final next = createLocationService(backend, _showJourneySaved);
    try {
      await _stopLocationUpdatesWithoutLock();
      await previous.flushRecording();
      await next.initialize();
      _locationService = next;
      await _syncInternalStateWithoutLock();
      saveLocationBackend(backend);
    } catch (error, stackTrace) {
      log.error(
        '[GpsManager] switching location service to $backend failed: $error',
        stackTrace,
      );
      try {
        if (!identical(_locationService, previous)) {
          await _stopLocationUpdatesWithoutLock();
          _locationService = previous;
        }
        await _syncInternalStateWithoutLock();
      } catch (restoreError, restoreStackTrace) {
        log.error(
          '[GpsManager] restoring the previous location service failed: $restoreError',
          restoreStackTrace,
        );
      }
      notifyListeners();
      rethrow;
    }
    notifyListeners();
    return true;
  });

  void _initState(bool? wasRecording) async {
    await _m.protect(() async {
      var initializationFailed = false;
      try {
        await _locationService.initialize();
      } catch (error, stackTrace) {
        initializationFailed = true;
        log.error(
          '[GpsManager] restoring location service failed: $error',
          stackTrace,
        );
      }
      if (initializationFailed) {
        recordingStatus = GpsRecordingStatus.paused;
      } else if ((wasRecording ?? MMKVUtil.getBool(MMKVKey.isRecording)) &&
          await PermissionService().checkLocationPermission()) {
        recordingStatus = GpsRecordingStatus.recording;
      } else if (await api.hasOngoingJourney()) {
        recordingStatus = GpsRecordingStatus.paused;
      }
      // notify record button
      notifyListeners();
    });
  }

  void _onResume() {
    if (!_fullyReady) return;
    if (recordingStatus == GpsRecordingStatus.recording) {
      _idleTimer.onResume();
    } else if (recordingStatus == GpsRecordingStatus.paused) {
      _pausedResumeTimer ??= Timer(const Duration(seconds: 5), () {
        _pausedResumeTimer = null;
        unawaited(
          _checkIdleJourney(() => recordingStatus == GpsRecordingStatus.paused),
        );
      });
    }
  }

  bool get _dropCoveredSmallJourneyEnabled => MMKVUtil.getBool(
    MMKVKey.dropCoveredSmallJourneyEnabled,
    defaultValue: true,
  );

  Future<void> _checkIdleJourney(bool Function() isCurrent) async {
    try {
      await _m.protect(() async {
        if (recordingStatus == GpsRecordingStatus.none || !isCurrent()) return;
        await _locationService.flushRecording();
        if (!isCurrent()) return;
        final result = await api.tryAutoFinalizeJourney(
          dropCoveredSmallJourney: _dropCoveredSmallJourneyEnabled,
        );
        if (result != FinalizeJourneyResult.noop) {
          await _handleIdleFinalization(result);
        }
      });
    } catch (error, stackTrace) {
      log.error("[GpsManager] idle finalization failed: $error", stackTrace);
    }
  }

  Future<void> _handleIdleFinalization(FinalizeJourneyResult result) async {
    if (recordingStatus == GpsRecordingStatus.paused) {
      recordingStatus = GpsRecordingStatus.none;
      notifyListeners();
      await _syncInternalStateWithoutLock();
    }
    if (result == FinalizeJourneyResult.saved) {
      _showJourneySaved();
    } else {
      _notifyJourneyFinalized();
    }
  }

  void _showJourneySaved() {
    if (_journeyFinalizedController.isClosed) return;
    if (_fullyReady) Fluttertoast.showToast(msg: tr("journey.finalize_saved"));
    _notifyJourneyFinalized();
  }

  void _notifyJourneyFinalized() {
    if (_journeyFinalizedController.isClosed) return;
    _journeyFinalizedController.add(null);
  }

  Future<void> _stopLocationUpdatesWithoutLock() async {
    final oldState = _internalState;
    try {
      await _locationService.stopLocationUpdates();
    } catch (_) {
      if (oldState == _InternalState.recording &&
          !_locationService.isRecording) {
        await _disconnectLocationUpdates(oldState);
      }
      rethrow;
    }
    await _disconnectLocationUpdates(oldState);
  }

  Future<void> _disconnectLocationUpdates(_InternalState oldState) async {
    _internalState = _InternalState.off;
    await _locationUpdateSub?.cancel();
    _locationUpdateSub = null;
    latestPosition = null;
    lastKnownPosition = null;
    _lastPositionTooOldTimer?.cancel();
    _lastPositionTooOldTimer = null;
    if (oldState == _InternalState.recording) {
      await _notificationWhenAppIsKilledPlugin
          .cancelNotificationOnKillService();
    }
  }

  Future<void> _syncInternalStateWithoutLock({
    bool recordingCommand = false,
  }) async {
    // A shortcut can pause a restored recording before the first frame
    // connects the GPS stream.
    if (_internalState == _InternalState.off &&
        recordingStatus != GpsRecordingStatus.recording &&
        _locationService.isRecording) {
      await _stopLocationUpdatesWithoutLock();
    }
    if (!_fullyReady && !recordingCommand) return;

    var newState = switch (recordingStatus) {
      GpsRecordingStatus.recording => _InternalState.recording,
      GpsRecordingStatus.paused ||
      GpsRecordingStatus.none => switch (mapTracking) {
        true => _InternalState.justForTracking,
        false => _InternalState.off,
      },
    };
    final lifecycleStateAtSync = WidgetsBinding.instance.lifecycleState;
    final allowTrackingOnlyGps =
        lifecycleStateAtSync == null ||
        lifecycleStateAtSync == AppLifecycleState.resumed;
    if ((!_fullyReady || !allowTrackingOnlyGps) &&
        newState == _InternalState.justForTracking) {
      // Map tracking should only use GPS when app is visible.
      newState = _InternalState.off;
    }
    var oldState = _internalState;
    if (oldState != newState) {
      // state changed

      // turning off if needed
      if (oldState != _InternalState.off) {
        await _stopLocationUpdatesWithoutLock();
      }

      // turnning on if needed
      if (newState != _InternalState.off) {
        log.info("[GpsManager] turning on gps stream. new state: $newState");
        bool enableBackground = newState == _InternalState.recording;
        // A backend can deliver its first fix before startLocationUpdates
        // completes. Subscribe first so a broadcast stream cannot drop it.
        _internalState = newState;
        _locationUpdateSub = _locationService.onLocationUpdate((data) {
          if (_positionTooOld(data)) {
            return;
          }
          latestPosition = data;
          // First real fix arrived; drop the OS-cached seed so we never
          // silently fall back to a much older position later.
          if (lastKnownPosition != null) {
            lastKnownPosition = null;
          }
          notifyListeners();
        });

        try {
          await _locationService.startLocationUpdates(enableBackground);
        } catch (error, stackTrace) {
          await _locationUpdateSub?.cancel();
          _locationUpdateSub = null;
          _internalState = _InternalState.off;
          if (enableBackground) recordingStatus = GpsRecordingStatus.paused;
          latestPosition = null;
          lastKnownPosition = null;
          notifyListeners();
          log.error(
            "[GpsManager] failed to start gps stream: $error",
            stackTrace,
          );
          rethrow;
        }
        unawaited(_seedLastKnownPosition());

        _lastPositionTooOldTimer ??= Timer.periodic(
          const Duration(seconds: 1),
          (timer) {
            var latestPosition = this.latestPosition;
            if (latestPosition != null) {
              if (_positionTooOld(latestPosition)) {
                this.latestPosition = null;
                notifyListeners();
              }
            }
            final lastKnownPosition = this.lastKnownPosition;
            if (lastKnownPosition != null &&
                !_lastKnownPositionIsFresh(lastKnownPosition)) {
              this.lastKnownPosition = null;
              notifyListeners();
            }
          },
        );

        if (_fullyReady && enableBackground) await _enableKillNotification();
      }
      _internalState = newState;
      RecordingHealthService.instance.handleRecordingStatus(recordingStatus);
      notifyListeners();
    }
  }

  Future<void> _enableKillNotification() async {
    final unexpectedExitNotificationStatus =
        await Permission.notification.isGranted &&
        MMKVUtil.getBool(
          MMKVKey.isUnexpectedExitNotificationEnabled,
          defaultValue: true,
        );
    if (unexpectedExitNotificationStatus) {
      await _notificationWhenAppIsKilledPlugin.setNotificationOnKillService(
        ArgsForKillNotification(
          title: tr("unexpected_exit_notification.notification_title"),
          description: tr("unexpected_exit_notification.notification_message"),
          argsForIos: ArgsForIos(
            interruptionLevel: InterruptionLevel.critical,
            useDefaultSound: true,
          ),
        ),
      );
    }
  }

  // Non-blocking: fetches the OS-cached last known location and uses it as a
  // transient seed for the map marker while the live stream warms up. Has no
  // effect once a real fix has already arrived or the service has stopped.
  Future<void> _seedLastKnownPosition() async {
    final seed = await getLastKnownLocation();
    if (seed == null || !_lastKnownPositionIsFresh(seed)) return;
    if (latestPosition != null) return;
    if (_internalState == _InternalState.off) return;
    lastKnownPosition = seed;
    notifyListeners();
  }

  bool _lastKnownPositionIsFresh(LocationData data) {
    final ageMs = DateTime.now().millisecondsSinceEpoch - data.timestampMs;
    return ageMs >= 0 && ageMs <= _lastKnownPositionMaxAge.inMilliseconds;
  }

  Future<bool> changeRecordingState(GpsRecordingStatus to) async {
    if (to == GpsRecordingStatus.recording) {
      if (!await checkAndRequestPermission()) {
        return false;
      }
    }

    await _m.protect(() async {
      final needToFinalize =
          recordingStatus != to && to == GpsRecordingStatus.none;
      if (to == GpsRecordingStatus.recording && recordingStatus != to) {
        // Replay any pending fixes against the previous start time.
        await _locationService.flushRecording(initializeIfNeeded: true);
        if (!MMKVUtil.putInt(
          MMKVKey.recordingStartedAtMs,
          DateTime.now().millisecondsSinceEpoch,
        )) {
          throw StateError('Could not save the recording start time');
        }
      }
      recordingStatus = to;

      notifyListeners();

      try {
        await _syncInternalStateWithoutLock(recordingCommand: true);
        if (to == GpsRecordingStatus.recording) {
          if (!_locationService.isRecording) {
            throw StateError('Location service did not start recording');
          }
        } else {
          await _locationService.flushRecording(initializeIfNeeded: true);
        }
      } catch (_) {
        recordingStatus = _locationService.isRecording
            ? GpsRecordingStatus.recording
            : GpsRecordingStatus.paused;
        notifyListeners();
        rethrow;
      }
      MMKVUtil.putBool(
        MMKVKey.isRecording,
        recordingStatus == GpsRecordingStatus.recording,
      );

      if (needToFinalize) {
        final result = await api.finalizeOngoingJourney(
          dropCoveredSmallJourney: MMKVUtil.getBool(
            MMKVKey.dropCoveredSmallJourneyEnabled,
            defaultValue: true,
          ),
        );
        final messageKey = switch (result) {
          FinalizeJourneyResult.saved => "journey.finalize_saved",
          FinalizeJourneyResult.discarded => "journey.finalize_discarded",
          FinalizeJourneyResult.noop => "journey.finalize_empty",
        };
        Fluttertoast.showToast(msg: tr(messageKey));
        _notifyJourneyFinalized();
      }
    });
    return true;
  }

  Future<bool> toggleMapTracking(bool enable) async {
    if (enable && !await PermissionService().checkLocationPermission()) {
      return false;
    }

    await _m.protect(() async {
      mapTracking = enable;
      await _syncInternalStateWithoutLock();
    });
    return true;
  }

  void readyToStart() {
    _idleTimer.restart();
    // sync internal state for the first time
    unawaited(
      _m
          .protect(() async {
            final startedBeforeFirstFrame =
                !_fullyReady && _internalState == _InternalState.recording;
            _fullyReady = true;
            if (startedBeforeFirstFrame) await _enableKillNotification();
            // A restored recording may still receive fixes sampled before launch.
            if (recordingStatus == GpsRecordingStatus.paused) {
              await _locationService.flushRecording();
              final result = await api.tryAutoFinalizeJourney(
                dropCoveredSmallJourney: _dropCoveredSmallJourneyEnabled,
              );
              if (result != FinalizeJourneyResult.noop) {
                await _handleIdleFinalization(result);
              }
            }
            await _syncInternalStateWithoutLock();
          })
          .catchError((Object error, StackTrace stackTrace) {
            log.error(
              '[GpsManager] initial state sync failed: $error',
              stackTrace,
            );
          }),
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _idleTimer.cancel();
    _pausedResumeTimer?.cancel();
    _lastPositionTooOldTimer?.cancel();
    unawaited(_locationUpdateSub?.cancel());
    unawaited(
      _locationService.stopLocationUpdates().whenComplete(
        _journeyFinalizedController.close,
      ),
    );
    RecordingHealthService.instance.stop();
    super.dispose();
  }
}
