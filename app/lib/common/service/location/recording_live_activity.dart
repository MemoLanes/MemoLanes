import 'dart:async';

import 'package:flutter/services.dart';
import 'package:memolanes/common/log.dart';

import 'location_service.dart';

const _channel = MethodChannel('com.memolanes/recording_live_activity');

/// Null if unavailable, false if supported but disabled in iOS Settings.
Future<bool?> recordingLiveActivityAuthorization() async {
  try {
    return await _channel.invokeMethod<bool>('areActivitiesEnabled');
  } catch (error, stackTrace) {
    log.error(
      '[Recording Live Activity] Checking authorization failed: $error',
      stackTrace,
    );
    return null;
  }
}

Future<void> clearRecordingLiveActivityConfiguration() =>
    _channel.invokeMethod<void>('clearConfiguration');

Future<void> restoreRecordingLiveActivity() async {
  try {
    await _channel.invokeMethod<void>('restoreIfNeeded');
  } catch (error, stackTrace) {
    log.error('[Recording Live Activity] Restore failed: $error', stackTrace);
  }
}

class RecordingAccuracyPublisher {
  RecordingAccuracyPublisher(this.startedAtMs);

  final int startedAtMs;
  Timer? _cooldown;
  int _expiresAtMs = 0;
  int _meters = 0;

  void update(LocationData fix) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (fix.timestampMs < startedAtMs ||
        fix.timestampMs > now ||
        fix.livePositionExpiresAtMs <= now ||
        fix.livePositionExpiresAtMs <= _expiresAtMs) {
      return;
    }
    _expiresAtMs = fix.livePositionExpiresAtMs;
    _meters = fix.accuracy.round();
    if (_cooldown == null) unawaited(_publish());
  }

  void dispose() => _cooldown?.cancel();

  Future<void> _publish() async {
    final expiry = _expiresAtMs;
    // Keep the last fix in a burst, even if the device stops moving.
    _cooldown = Timer(const Duration(seconds: 5), () {
      _cooldown = null;
      if (_expiresAtMs > expiry &&
          _expiresAtMs > DateTime.now().millisecondsSinceEpoch) {
        unawaited(_publish());
      }
    });
    try {
      await _channel.invokeMethod<void>('updateAccuracy', {
        'startedAtMs': startedAtMs,
        'expiresAtMs': expiry,
        'meters': _meters,
      });
    } catch (error, stackTrace) {
      log.error(
        '[Recording Live Activity] Accuracy update failed: $error',
        stackTrace,
      );
    }
  }
}
