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

  DateTime get timestamp => DateTime.fromMillisecondsSinceEpoch(timestampMs);

  @override
  String toString() {
    return 'LocationData(latitude: $latitude,longitude: $longitude, timestampMs: $timestampMs, accuracy: $accuracy, altitude: $altitude, speed: $speed)';
  }
}

enum LocationBackend {
  native,
  tracelet(supportsSmartPowerSaving: true);

  const LocationBackend({this.supportsSmartPowerSaving = false});

  final bool supportsSmartPowerSaving;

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
  bool get handlesRecording => false;

  Future<void> initialize() async {}

  Future<bool> prepareRecording() async => true;

  Future<void> flushRecording() async {}

  Future<void> startLocationUpdates(bool enableBackground);

  Future<void> stopLocationUpdates();

  /// Synchronously delivers all fixes already buffered by this source.
  void flushPendingUpdates() {}

  StreamSubscription<LocationData> onLocationUpdate(
    void Function(LocationData) callback,
  );

  LocationBackend get locationBackend;
}
