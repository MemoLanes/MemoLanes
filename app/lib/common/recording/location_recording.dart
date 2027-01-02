import 'package:memolanes/common/log.dart';
import 'package:memolanes/common/mmkv_util.dart';
import 'package:memolanes/common/service/location/location_service.dart';
import 'package:memolanes/src/rust/api/api.dart' as api;
import 'package:memolanes/src/rust/gps.dart';
import 'package:memolanes/src/rust/main_db.dart';

bool isDropCoveredSmallJourneyEnabled() => MMKVUtil.getBool(
  MMKVKey.dropCoveredSmallJourneyEnabled,
  defaultValue: true,
);

Future<void> recordLocation(
  LocationData data, {
  DateTime? receivedAt,
  void Function()? onJourneyFinalized,
}) async {
  try {
    if (data.timestampMs < MMKVUtil.getInt(MMKVKey.recordingStartedAtMs)) {
      return;
    }
    final result = await api.onLocationUpdate(
      data: ExtendedRawGPSPoint(
        rawGpsPoint: RawGPSPoint(
          point: Point(latitude: data.latitude, longitude: data.longitude),
          timestampMs: data.timestampMs,
          accuracy: data.accuracy,
          altitude: data.altitude,
          speed: data.speed,
        ),
        receivedTimestampMs:
            (receivedAt ?? DateTime.now()).millisecondsSinceEpoch,
      ),
      dropCoveredSmallJourney: isDropCoveredSmallJourneyEnabled(),
    );
    if (result.previousJourneyFinalization == FinalizeJourneyResult.saved) {
      onJourneyFinalized?.call();
    }
  } catch (error, stackTrace) {
    log.error('[Recording] Processing location failed: $error', stackTrace);
  }
}
