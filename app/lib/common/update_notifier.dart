import 'package:flutter/foundation.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/common/mmkv_util.dart';
import 'package:memolanes/src/rust/api/api.dart' show AppUpdate;

typedef UpdateFetcher = Future<AppUpdate?> Function({required bool force});

class UpdateNotifier extends ChangeNotifier {
  UpdateNotifier({
    required this.channel,
    Future<AppUpdate?>? cached,
    this._ready,
    this._fetch,
  }) {
    cacheReady = cached == null ? Future.value() : _readCache(cached);
  }

  final String channel;
  final Future<void>? _ready;
  final UpdateFetcher? _fetch;
  AppUpdate? _update;
  late final Future<void> cacheReady;
  Future<void>? _pendingCheck;

  AppUpdate? get update => _update;
  bool hasUpdateNotification() => _update != null;
  bool get canCheck => _fetch != null;
  bool get isChecking => _pendingCheck != null;

  Future<void> checkForUpdate({bool force = false}) {
    final fetch = _fetch;
    if (fetch == null) return Future.value();
    final pending = _pendingCheck;
    if (pending != null) return pending;

    final check = _check(fetch, force);
    _pendingCheck = check;
    notifyListeners();
    return check;
  }

  Future<void> _check(UpdateFetcher fetch, bool force) async {
    try {
      await _ready;
      await cacheReady;
      _update = await fetch(force: force);
    } finally {
      _pendingCheck = null;
      notifyListeners();
    }
  }

  Future<void> _readCache(Future<AppUpdate?> snapshot) async {
    try {
      _update = await snapshot;
      notifyListeners();
    } catch (error, stack) {
      log.error('Failed to load cached app update: $error', stack);
    }
  }
}

extension UpdateReminder on AppUpdate {
  bool get beforeRecording => level == 'recording_reminder';
  bool get hasBanner => beforeRecording || level == 'warning';

  String viewedKey(String channel) => 'update.viewed.$channel.build.$build';

  bool warningDue(String channel) =>
      level == 'warning' &&
      build != null &&
      DateTime.now().millisecondsSinceEpoch -
              MMKVUtil.getInt(viewedKey(channel)) >=
          const Duration(hours: 72).inMilliseconds;

  void markViewed(String channel) {
    if (build != null &&
        !MMKVUtil.putInt(
          viewedKey(channel),
          DateTime.now().millisecondsSinceEpoch,
        )) {
      log.warning('Could not save the time update build $build was viewed');
    }
  }
}
