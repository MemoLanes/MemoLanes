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
    final ready = Completer<void>();
    final response = Completer<AppUpdate?>();
    final requests = <bool>[];
    final warning = _release(AppUpdateLevel.warning);
    final notifier = UpdateNotifier(
      ready: ready.future,
      fetch: ({required force}) {
        requests.add(force);
        return response.future;
      },
    );
    addTearDown(notifier.dispose);

    final manual = notifier.checkForUpdate(force: true);
    await pumpEventQueue();
    expect(requests, isEmpty);

    ready.complete();
    await pumpEventQueue();
    expect(notifier.isChecking, isTrue);
    final automatic = notifier.checkForUpdate();
    response.complete(warning);
    await Future.wait([manual, automatic]);
    expect(requests, [true]);
    expect(notifier.update, warning);
  });

  test('check waits for the cache before fetching', () async {
    final cache = Completer<AppUpdate?>();
    final latest = _release(AppUpdateLevel.warning);
    var fetched = false;
    final notifier = UpdateNotifier(
      cached: cache.future,
      fetch: ({required force}) async {
        fetched = true;
        return latest;
      },
    );
    addTearDown(notifier.dispose);
    final check = notifier.checkForUpdate();
    await pumpEventQueue();
    expect(fetched, isFalse);
    cache.complete(_release());
    await check;
    expect(notifier.update, latest);
  });

  test('failed checks preserve the cache for retry', () async {
    final update = _release();
    final notifier = UpdateNotifier(
      cached: Future.value(update),
      fetch: ({required force}) async {
        if (!force) throw StateError('Network unavailable');
        return null;
      },
    );
    addTearDown(notifier.dispose);
    await expectLater(notifier.checkForUpdate(), throwsStateError);
    expect(notifier.isChecking, isFalse);
    expect(notifier.update, update);
    await notifier.checkForUpdate(force: true);
    expect(notifier.update, isNull);
  });
}
