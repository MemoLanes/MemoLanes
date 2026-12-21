import 'package:flutter/foundation.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/src/rust/api/api.dart' show AppUpdate, AppUpdateLevel;

typedef UpdateFetcher = Future<AppUpdate?> Function({required bool force});

class UpdateNotifier extends ChangeNotifier {
  UpdateNotifier({Future<AppUpdate?>? cached, this._ready, this._fetch}) {
    _cacheReady = cached == null ? null : _readCache(cached);
  }

  final Future<void>? _ready;
  final UpdateFetcher? _fetch;
  AppUpdate? _update;
  late final Future<void>? _cacheReady;
  Future<void>? _pendingCheck;

  AppUpdate? get update => _update;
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
  bool get beforeRecording => level == AppUpdateLevel.recordingReminder;
  bool get hasBanner => beforeRecording || level == AppUpdateLevel.warning;
}
