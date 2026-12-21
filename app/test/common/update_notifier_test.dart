import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:memolanes/common/update_notifier.dart';
import 'package:memolanes/src/rust/api/api.dart' show AppUpdate, AppUpdateLevel;

AppUpdate _release([AppUpdateLevel level = AppUpdateLevel.normal]) => AppUpdate(
  url: 'https://example.com/update',
  level: level,
  message: const {},
  banner: const {},
);

void main() {
  test('OSS without a service stays idle', () async {
    final notifier = UpdateNotifier();
    addTearDown(notifier.dispose);
    notifier.addListener(() => fail('Disabled checks must not notify'));
    await notifier.checkForUpdate();
    await notifier.checkForUpdate(force: true);
    expect(notifier.isChecking, isFalse);
    expect(notifier.update, isNull);
  });

  test('manual and automatic checks share a pending request', () async {
    final response = Completer<AppUpdate?>();
    final requests = <bool>[];
    final warning = _release(AppUpdateLevel.warning);
    final notifier = UpdateNotifier(
      fetch: ({required force}) {
        requests.add(force);
        return response.future;
      },
    );
    addTearDown(notifier.dispose);

    final manual = notifier.checkForUpdate(force: true);
    expect(notifier.isChecking, isTrue);
    final automatic = notifier.checkForUpdate();
    response.complete(warning);
    await Future.wait([manual, automatic]);
    expect(requests, [true]);
    expect(notifier.update, warning);
  });

  test('sync errors preserve the initial update and allow retry', () async {
    final update = _release();
    final notifier = UpdateNotifier(
      initialUpdate: update,
      fetch: ({required force}) {
        if (!force) throw StateError('Network unavailable');
        return Future.value(null);
      },
    );
    addTearDown(notifier.dispose);
    expect(notifier.update, update);
    await expectLater(notifier.checkForUpdate(), throwsStateError);
    expect(notifier.isChecking, isFalse);
    expect(notifier.update, update);
    await notifier.checkForUpdate(force: true);
    expect(notifier.update, isNull);
  });
}
