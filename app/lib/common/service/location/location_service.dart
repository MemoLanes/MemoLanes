import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';

class LocationData {
  final double latitude;
  final double longitude;
  final int timestampMs;
  final double accuracy;
  final double? altitude;
  final double? speed;

  LocationData({
    required this.latitude,
    required this.longitude,
    required this.accuracy,
    required this.timestampMs,
    this.altitude,
    this.speed,
  });

  // The map and Live Activity expire the same fix at the same instant.
  int get livePositionExpiresAtMs => timestampMs + 12000;

  DateTime get timestamp => DateTime.fromMillisecondsSinceEpoch(timestampMs);

  @override
  String toString() {
    return 'LocationData(latitude: $latitude,longitude: $longitude, timestampMs: $timestampMs, accuracy: $accuracy, altitude: $altitude, speed: $speed)';
  }
}

enum LocationBackend {
  native,
  tracelet(supportsSmartPowerSaving: true, supportsRecordingLiveActivity: true);

  const LocationBackend({
    this.supportsSmartPowerSaving = false,
    this.supportsRecordingLiveActivity = false,
  });

  final bool supportsSmartPowerSaving;
  final bool supportsRecordingLiveActivity;

  String displayName(BuildContext context) {
    switch (this) {
      case LocationBackend.native:
        return context.tr("location_service.location_backend.native");
      case LocationBackend.tracelet:
        return 'Tracelet';
    }
  }
}

abstract class ILocationService {
  bool get isRecording;

  Future<void> initialize() async {}

  /// Waits for recording fixes already buffered by this source.
  /// Set [initializeIfNeeded] to drain an unused backend before changing journeys.
  Future<void> flushRecording({bool initializeIfNeeded = false});

  Future<void> startLocationUpdates(bool enableBackground);

  Future<void> stopLocationUpdates();

  StreamSubscription<LocationData> onLocationUpdate(
    void Function(LocationData) callback,
  );

  LocationBackend get locationBackend;
}
