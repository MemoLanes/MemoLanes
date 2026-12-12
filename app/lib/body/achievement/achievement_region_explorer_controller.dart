import 'package:flutter/foundation.dart';
import 'package:memolanes/body/achievement/achievement_region_sort.dart';
import 'package:memolanes/body/achievement/shared/achievement_region_rows.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/common/region_preference.dart';
import 'package:memolanes/src/rust/achievement/region.dart' show RegionEntity;
import 'package:memolanes/src/rust/api/achievement.dart' as achievement;

/// A list stays live when drilling down, so a refresh can finish on either
/// side of a back navigation without restoring an older snapshot.
class _RegionLevel {
  _RegionLevel([this.parent, this.parentOutline]);

  final achievement.GeoEntityId? parent;
  achievement.RegionGeometry? parentOutline;
  RegionRows rows = const {};
  bool hasStats = false;
  AchievementRegionSort sort = AchievementRegionSort.area;
  Object? error;
  Future<RegionRows>? request;
  ({int tap, List<achievement.GeoEntityId> path})? pendingPick;
}

/// Keeps the region hierarchy and the shared map's selection in sync.
class AchievementRegionExplorerController extends ChangeNotifier {
  AchievementRegionExplorerController({
    required this.worldviewManager,
    required this._loadRoot,
    this._loadChildren = loadAchievementRegionChildren,
    this._loadGeometry,
    this._locate = achievement.regionPathAt,
  }) {
    worldviewManager.activating.addListener(openRoot);
  }

  final WorldviewManager worldviewManager;
  final Future<RegionRows> Function() _loadRoot;
  final Future<RegionRows> Function(achievement.GeoEntityId) _loadChildren;
  final Future<achievement.RegionGeometry?> Function(achievement.GeoEntityId)?
  _loadGeometry;
  final Future<List<achievement.GeoEntityId>> Function({
    required double lng,
    required double lat,
  })
  _locate;
  final _levels = [_RegionLevel()];
  _RegionLevel get _level => _levels.last;
  bool _showCountryList = false;
  bool _collapsed = false;
  int _selectionGeneration = 0;
  bool get _activating => worldviewManager.activating.value;
  bool _disposed = false;
  int _tapRevision = 0;
  Future<void>? _geometryRepair;

  RegionRows get rows => _level.rows;
  bool get hasRegionStats => _level.hasStats;
  AchievementRegionSort get sortMode => _level.sort;
  achievement.GeoEntityId? selectedId;
  achievement.RegionGeometry? outline;
  Object? get listError => _level.error;
  Object? geometryError;
  bool get isLoading => _level.request != null;
  bool isGeometryLoading = false;
  int cameraRevision = 0;

  /// Delayed map gestures are valid only for the same navigation state.
  int get tapRevision => _tapRevision;
  bool get collapsed => _collapsed;
  bool get showingRegions => _showCountryList || selectedId != null;
  bool get canGoBack => depth > 0;
  achievement.GeoEntityId? get parent => _level.parent;
  int get depth => _levels.length - 1;
  RegionEntity? get selectedEntity =>
      rows[selectedId] ?? (canGoBack ? _levels[depth - 1].rows[parent] : null);

  void toggleCollapsed() {
    _tapRevision++;
    _collapsed = !_collapsed;
    if (outline != null) cameraRevision++;
    notifyListeners();
  }

  bool requestBack() {
    if (_collapsed) {
      toggleCollapsed();
      return true;
    }
    if (back()) return true;
    _tapRevision++;
    if (!showingRegions) return false;
    if (selectedId != null) {
      _clearSelection();
    } else {
      _showCountryList = false;
    }
    notifyListeners();
    return true;
  }

  static RegionRows _rank(RegionRows result, AchievementRegionSort mode) {
    final ranked =
        result.entries
            .where((entry) => entry.value.visitedAreaM2 > BigInt.zero)
            .toList()
          ..sort((a, b) => mode.compare(a.value, b.value));
    return Map.fromEntries(ranked);
  }

  /// Browsing never selects a default region or moves the camera.
  void openRoot() {
    _tapRevision++;
    _levels
      ..clear()
      ..add(_RegionLevel());
    _clearSelection();
    refresh();
  }

  /// Refresh the visible list and its ancestors without moving the camera.
  void refresh() {
    if (_disposed) return;
    if (!_activating) {
      for (final level in _levels) {
        _loadRows(level);
      }
    }
    notifyListeners();
  }

  void select(achievement.GeoEntityId id) {
    if (_disposed || _activating) return;
    _tapRevision++;
    // The focused parent is not a row in its own subdivisions list.
    if (id == selectedId) {
      _focus(id);
      return;
    }
    // Invalidate delayed map taps even while a cached flag awaits its rows.
    if (!_pick(_level, [id])) notifyListeners();
  }

  bool _pick(_RegionLevel level, List<achievement.GeoEntityId> path) {
    final id = path.where(level.rows.containsKey).firstOrNull;
    if (id == null) {
      // A cached flag or a map tap can arrive before the list is ready.
      if (level.request != null && path.isNotEmpty) {
        level.pendingPick = (tap: _tapRevision, path: path);
      }
      return false;
    }
    if (level != _level) {
      _restoreLevel(0, focus: id);
    } else {
      _focus(id);
    }
    return true;
  }

  void showCountryRanking() {
    if (parent != null) return;
    _tapRevision++;
    _showCountryList = true;
    _clearSelection();
    notifyListeners();
  }

  Future<void> selectAt({required double lng, required double lat}) async {
    if (_disposed || _activating) return;
    if (rows.isEmpty && !canGoBack && !isLoading) return;
    final tap = ++_tapRevision;
    try {
      final path = await _locate(lng: lng, lat: lat);
      if (_disposed || tap != _tapRevision) return;
      // Within the current parent, only unlocked siblings can be picked.
      // Outside it, enter the tapped country's card at the root level.
      final local = parent == null || path.contains(parent);
      _pick(local ? _level : _levels.first, path);
    } catch (error, stack) {
      if (!_disposed) {
        log.error('Looking up tapped achievement region: $error', stack);
      }
    }
  }

  void openSelectedChildren() {
    final id = selectedId;
    if (_activating || id == null || rows[id]?.hasChildren != true) return;
    _tapRevision++;
    // Keep the parent selected until a child is tapped.
    _levels.add(_RegionLevel(id, outline));
    _loadRows(_level);
    notifyListeners();
  }

  /// Returns false at the root so the caller can close the explorer.
  bool back() {
    if (_activating || !canGoBack) return false;
    _restoreLevel(depth - 1);
    return true;
  }

  void _restoreLevel(int target, {achievement.GeoEntityId? focus}) {
    _tapRevision++;
    final child = _levels[target + 1];
    _levels.removeRange(target + 1, _levels.length);
    _focus(focus ?? child.parent!, saved: child.parentOutline);
  }

  void _focus(achievement.GeoEntityId id, {achievement.RegionGeometry? saved}) {
    if (selectedId == id && (outline != null || isGeometryLoading)) {
      if (outline != null) cameraRevision++;
    } else {
      _clearSelection();
      selectedId = id;
      if (saved != null &&
          saved.entityId == id &&
          saved.worldview == worldviewManager.currentWorldview) {
        outline = saved;
        cameraRevision++;
      } else {
        _readGeometry(id);
      }
    }
    notifyListeners();
  }

  void changeSort(AchievementRegionSort mode) {
    if (_activating || sortMode == mode) return;
    _level.sort = mode;
    _level.rows = _rank(rows, mode);
    notifyListeners();
  }

  void _clearSelection() {
    _selectionGeneration++;
    selectedId = null;
    outline = null;
    geometryError = null;
    isGeometryLoading = false;
  }

  void retrySelectedGeometry() {
    final id = selectedId;
    if (_activating || id == null || geometryError == null) return;
    _tapRevision++;
    _readGeometry(id, repair: true);
    notifyListeners();
  }

  Future<void> _repairGeometry() async {
    final pending = _geometryRepair ??= worldviewManager.repairGeoData(
      worldviewManager.currentWorldview,
    );
    try {
      await pending;
    } finally {
      if (identical(_geometryRepair, pending)) _geometryRepair = null;
    }
  }

  Future<void> _readGeometry(
    achievement.GeoEntityId id, {
    bool repair = false,
  }) async {
    final selection = ++_selectionGeneration;
    isGeometryLoading = true;
    geometryError = null;
    bool isCurrent() =>
        !_disposed &&
        !_activating &&
        selection == _selectionGeneration &&
        selectedId == id;
    try {
      if (repair) {
        await _repairGeometry();
      } else if (_geometryRepair case final pending?) {
        await pending;
      }
      if (!isCurrent()) return;
      final result =
          await (_loadGeometry?.call(id) ??
              achievement.regionGeometry(entityId: id));
      if (!isCurrent()) return;
      if (result != null &&
          result.entityId == id &&
          result.worldview == worldviewManager.currentWorldview) {
        outline = result;
        if (id == parent) _level.parentOutline = result;
        cameraRevision++;
      } else {
        outline = null;
      }
    } catch (error) {
      if (!isCurrent()) return;
      geometryError = error;
    }
    isGeometryLoading = false;
    notifyListeners();
  }

  Future<void> _loadRows(_RegionLevel level) async {
    final parent = level.parent;
    final request = Future<RegionRows>.sync(
      () => parent == null ? _loadRoot() : _loadChildren(parent),
    );
    level.request = request;
    level.error = null;
    bool isCurrent() =>
        !_disposed && level.request == request && _levels.contains(level);
    try {
      final result = await request;
      if (!isCurrent()) return;
      level.hasStats = result.isNotEmpty;
      level.rows = _rank(result, level.sort);
    } catch (error) {
      if (!isCurrent()) return;
      level.error = error;
    }
    level.request = null;
    final pick = level.pendingPick;
    level.pendingPick = null;
    if (level.error == null) {
      if (pick != null && pick.tap == _tapRevision && _pick(level, pick.path)) {
        return;
      }
      // A refresh can remove a previously visited region. Drop any levels
      // below it so that back navigation cannot resurrect stale statistics.
      final index = _levels.indexOf(level);
      final id = index < depth ? _levels[index + 1].parent : selectedId;
      if (id != null && id != parent && !level.rows.containsKey(id)) {
        _tapRevision++;
        _levels.removeRange(index + 1, _levels.length);
        if (parent != null) {
          _focus(parent, saved: level.parentOutline);
          return;
        }
        _clearSelection();
      }
    }
    notifyListeners();
  }

  void retryList() {
    if (_activating || listError == null) return;
    _loadRows(_level);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    worldviewManager.activating.removeListener(openRoot);
    super.dispose();
  }
}
