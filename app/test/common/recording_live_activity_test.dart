import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memolanes/common/service/location/location_service.dart';
import 'package:memolanes/common/service/location/recording_live_activity.dart';

void main() {
  testWidgets(
    'accuracy refreshes the last fix in a burst and stops with the session',
    (tester) async {
      const channel = MethodChannel('com.memolanes/recording_live_activity');
      final meters = <int>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        meters.add((call.arguments as Map)['meters'] as int);
        return null;
      });
      final now = DateTime.now().millisecondsSinceEpoch;
      final publisher = RecordingAccuracyPublisher(now - 30000);
      LocationData fix(int ageMs, double accuracy) => LocationData(
        latitude: 1,
        longitude: 2,
        timestampMs: now - ageMs,
        accuracy: accuracy,
      );
      publisher.update(fix(13000, 90));
      publisher.update(fix(2500, 5));
      publisher.update(fix(1000, 8));
      publisher.update(fix(500, 12));
      publisher.update(fix(2000, 30));
      await tester.pump(const Duration(seconds: 5));
      expect(meters, [5, 12]);
      publisher.update(fix(0, 24));
      publisher.dispose();
      await tester.pump(const Duration(seconds: 5));
      expect(meters, hasLength(2));
    },
  );
}
