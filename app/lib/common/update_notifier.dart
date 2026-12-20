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
    _cacheReady = cached == null ? null : _readCache(cached);
  }

  final String channel;
  final Future<void>? _ready;
  final UpdateFetcher? _fetch;
  AppUpdate? _update;
  late final Future<void>? _cacheReady;
  Future<void>? _pendingCheck;
  bool _skipStartupWarning = false;

  AppUpdate? get update => _update;
  bool get canCheck => _fetch != null;
  bool get isChecking => _pendingCheck != null;

  // A manual start takes priority even while GPS permissions are pending.
  void skipStartupWarning() => _skipStartupWarning = true;

  bool warningDue(AppUpdate update) {
    if (_skipStartupWarning) return false;
    if (update.level != 'warning' || update.build == null) return false;
    final version = MMKVUtil.getString(MMKVKey.lastViewedVersion);
    if (version != '$channel:${update.build}') return true;
    final viewedAt = MMKVUtil.getInt(MMKVKey.lastViewedAt);
    return DateTime.now().millisecondsSinceEpoch - viewedAt >=
        const Duration(hours: 72).inMilliseconds;
  }

  void markViewed(AppUpdate update) {
    final build = update.build;
    if (build == null) return;
    final version = '$channel:$build';
    if (!MMKVUtil.putString(MMKVKey.lastViewedVersion, version)) {
      log.warning('Failed to save last viewed update $version');
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!MMKVUtil.putInt(MMKVKey.lastViewedAt, now)) {
      log.warning('Failed to save viewing time for update $version');
    }
  }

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
      await _cacheReady;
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
}
