import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/src/rust/api/api.dart' as api;

enum LayerOption { current, default_, flight }

/// The main map's selection and write queue outlive its controls and tabs.
class MainMapLayers extends ChangeNotifier {
  // Reading from Rust can block behind a layer load. Read once, on first use.
  late api.LayerFilter _saved = api.getCurrentMainMapLayerFilter();
  late api.LayerFilter _selection = _saved;
  bool _saving = false;
  Timer? _debounce;
  bool _disposed = false;

  api.LayerFilter get selection => _selection;

  void toggle(LayerOption option) {
    final current = _selection;
    _selection = api.LayerFilter(
      currentJourney: option == LayerOption.current
          ? !current.currentJourney
          : current.currentJourney,
      defaultKind: option == LayerOption.default_
          ? !current.defaultKind
          : current.defaultKind,
      flightKind: option == LayerOption.flight
          ? !current.flightKind
          : current.flightKind,
    );
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), flush);
    notifyListeners();
  }

  void flush() {
    if (_debounce == null) return;
    _debounce!.cancel();
    _debounce = null;
    if (!_saving) unawaited(_save());
  }

  Future<void> _save() async {
    _saving = true;
    try {
      // A selection replaces the entire filter. Skip superseded writes, but
      // let a newer tap finish its debounce before saving it.
      while (_debounce == null && !identical(_selection, _saved)) {
        final selection = _selection;
        try {
          await api.setMainMapLayerFilter(newLayerFilter: selection);
          _saved = selection;
        } catch (error, stackTrace) {
          log.error('Changing map layers failed: $error', stackTrace);
          if (identical(_selection, selection)) {
            _selection = _saved;
            if (!_disposed) notifyListeners();
          }
        }
      }
    } finally {
      _saving = false;
    }
  }

  @override
  void dispose() {
    flush();
    _disposed = true;
    super.dispose();
  }
}
