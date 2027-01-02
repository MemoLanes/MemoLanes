import 'package:flutter/foundation.dart';
import 'package:memolanes/src/rust/api/api.dart' show AppUpdate, AppUpdateLevel;

typedef UpdateFetcher = Future<AppUpdate?> Function({required bool force});

class UpdateNotifier extends ChangeNotifier {
  UpdateNotifier({AppUpdate? initialUpdate, this._fetch})
    : _update = initialUpdate;

  final UpdateFetcher? _fetch;
  AppUpdate? _update;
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
      // Register the pending check before fetch can throw synchronously.
      _update = await Future.microtask(() => fetch(force: force));
    } finally {
      _pendingCheck = null;
      notifyListeners();
    }
  }
}

extension UpdateReminder on AppUpdate {
  bool get beforeRecording => level == AppUpdateLevel.recordingReminder;
  bool get hasBanner => beforeRecording || level == AppUpdateLevel.warning;
}
