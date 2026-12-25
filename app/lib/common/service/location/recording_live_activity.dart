import 'package:flutter/services.dart';
import 'package:memolanes/common/log.dart';

const _channel = MethodChannel('com.memolanes/recording_live_activity');

Future<bool> isRecordingLiveActivitySupported() async {
  try {
    return await _channel.invokeMethod<bool>('isSupported') ?? false;
  } catch (error, stackTrace) {
    log.error(
      '[Recording Live Activity] Checking support failed: $error',
      stackTrace,
    );
    return false;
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
