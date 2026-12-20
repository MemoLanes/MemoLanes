import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:memolanes/common/mmkv_util.dart';
import 'package:memolanes/common/update_notifier.dart';
import 'package:memolanes/src/rust/api/api.dart' show AppUpdate;

import '../support/fake_preferences.dart';

AppUpdate _release([String? level, int? build, String? version]) => AppUpdate(
  url: 'https://example.com/update',
  level: level,
  build: build,
  version: version,
  message: const {},
  banner: const {},
);

void main() {
  test('OSS without a service stays idle', () async {
    final notifier = UpdateNotifier(channel: 'oss');
    addTearDown(notifier.dispose);
    notifier.addListener(() => fail('Disabled checks must not notify'));
    expect(notifier.canCheck, isFalse);
    await notifier.checkForUpdate();
    await notifier.checkForUpdate(force: true);
    expect(notifier.isChecking, isFalse);
    expect(notifier.update, isNull);
  });

  group('update reminders', () {
    final prefs = FakePreferences();
    final store = UpdateNotifier(channel: 'store');
    final beta = UpdateNotifier(channel: 'beta');
    final warning = _release('warning', 140, '1.3');

    setUpAll(prefs.install);
    setUp(() {
      prefs.values.clear();
      prefs.failedKey = null;
    });
    tearDownAll(() {
      store.dispose();
      beta.dispose();
    });

    test('only warnings with a build can prompt at startup', () {
      final unversioned = _release('warning');
      store.markViewed(unversioned);
      expect(prefs.values, isEmpty);
      expect(store.warningDue(unversioned), isFalse);
      for (final update in [
        _release(),
        _release('normal', 140),
        _release('other', 140),
      ]) {
        expect(update.hasBanner, isFalse);
        expect(store.warningDue(update), isFalse);
      }
      final recording = _release('recording_reminder', 140);
      expect(recording.beforeRecording, isTrue);
      expect(recording.hasBanner, isTrue);
      expect(store.warningDue(recording), isFalse);
      expect(warning.hasBanner, isTrue);
      expect(warning.beforeRecording, isFalse);
      expect(store.warningDue(warning), isTrue);
    });

    test('different builds and channels reuse the same two keys', () {
      store.markViewed(_release('normal', 140, '1.2'));
      expect(store.warningDue(warning), isFalse);
      expect(beta.warningDue(warning), isTrue);

      final next = _release('warning', 141, '1.3');
      expect(store.warningDue(next), isTrue);
      store.markViewed(next);
      expect(store.warningDue(next), isFalse);
      expect(store.warningDue(warning), isTrue);

      beta.markViewed(next);
      expect(beta.warningDue(next), isFalse);
      expect(store.warningDue(next), isTrue);
      expect(prefs.values, {
        MMKVKey.lastViewedVersion: 'beta:141',
        MMKVKey.lastViewedAt: isA<int>(),
      });
    });

    test('the same build is due again after 72 hours', () {
      store.markViewed(warning);
      for (final hours in [71, 72]) {
        prefs.values[MMKVKey.lastViewedAt] = DateTime.now()
            .subtract(Duration(hours: hours))
            .millisecondsSinceEpoch;
        expect(store.warningDue(warning), hours == 72);
      }
    });

    test('a failed version write leaves the previous time unchanged', () {
      prefs.values[MMKVKey.lastViewedAt] = 123;
      prefs.failedKey = MMKVKey.lastViewedVersion;
      store.markViewed(warning);
      expect(prefs.values, {MMKVKey.lastViewedAt: 123});
      expect(store.warningDue(warning), isTrue);
    });

    test('a missing timestamp allows a retry on the next view', () {
      prefs.failedKey = MMKVKey.lastViewedAt;
      store.markViewed(warning);
      expect(store.warningDue(warning), isTrue);
      prefs.failedKey = null;
      store.markViewed(warning);
      expect(store.warningDue(warning), isFalse);
    });
  });

  test('manual and automatic checks share a pending request', () async {
    final ready = Completer<void>();
    final response = Completer<AppUpdate?>();
    final requests = <bool>[];
    final warning = _release('warning', 140);
    final notifier = UpdateNotifier(
      channel: 'store',
      cached: Future.value(warning),
      ready: ready.future,
      fetch: ({required force}) {
        requests.add(force);
        return force ? response.future : Future.value(warning);
      },
    );
    addTearDown(notifier.dispose);
    await pumpEventQueue();
    expect(notifier.update, warning);
    final events = <(bool, AppUpdate?)>[];
    notifier.addListener(
      () => events.add((notifier.isChecking, notifier.update)),
    );

    final manual = notifier.checkForUpdate(force: true);
    expect(notifier.checkForUpdate(), same(manual));
    await pumpEventQueue();
    expect(requests, isEmpty);
    ready.complete();
    await pumpEventQueue();
    expect(requests, [true]);
    expect(notifier.checkForUpdate(), same(manual));

    response.complete(null);
    await manual;
    expect(events, [(true, warning), (false, null)]);
    events.clear();
    await notifier.checkForUpdate();
    expect(requests, [true, false]);
    expect(events, [(true, null), (false, warning)]);
  });

  test('check waits for the cache before fetching', () async {
    final cache = Completer<AppUpdate?>();
    var fetched = false;
    final notifier = UpdateNotifier(
      channel: 'store',
      cached: cache.future,
      fetch: ({required force}) async {
        fetched = true;
        return null;
      },
    );
    addTearDown(notifier.dispose);
    final check = notifier.checkForUpdate();
    await pumpEventQueue();
    expect(fetched, isFalse);
    cache.complete(_release());
    await check;
    expect(fetched, isTrue);
  });

  test('failed checks preserve the cache for retry', () async {
    final update = _release();
    final notifier = UpdateNotifier(
      channel: 'store',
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
