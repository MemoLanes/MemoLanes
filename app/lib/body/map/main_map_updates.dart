import 'dart:async';

import 'package:memolanes/src/rust/api/api.dart' show MainMapUpdate;

/// Coalesce bursts of native edits into a single conditional WebView request.
/// The slow check also covers missed events during WebView initialization.
class MainMapUpdates {
  MainMapUpdates(
    Stream<MainMapUpdate> changes,
    this._check, {
    required bool active,
  }) {
    _subscription = changes.listen(_scheduleCheck);
    if (active) resume();
  }

  final void Function() _check;
  late final StreamSubscription<MainMapUpdate> _subscription;
  Timer? _fallback;
  Timer? _pending;

  void _scheduleCheck([MainMapUpdate update = MainMapUpdate.dataChanged]) {
    if (_fallback == null) return;
    // MainMapLayers already debounces selections.
    if (update == MainMapUpdate.layersChanged) {
      _pending?.cancel();
      _checkNow();
    } else {
      _pending ??= Timer(const Duration(milliseconds: 250), _checkNow);
    }
  }

  void _checkNow() {
    _pending = null;
    _check();
  }

  void resume() {
    if (_fallback != null) return;
    _fallback = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _scheduleCheck(),
    );
    _scheduleCheck();
  }

  void pause() {
    _fallback?.cancel();
    _fallback = null;
    _pending?.cancel();
    _pending = null;
  }

  void dispose() {
    pause();
    unawaited(_subscription.cancel());
  }
}
