import 'package:flutter/foundation.dart';
import 'package:memolanes/body/achievement/achievement_region_sort.dart';
import 'package:memolanes/body/achievement/shared/achievement_common.dart'
    show RegionAreaSummary;
import 'package:memolanes/body/achievement/shared/achievement_region_rows.dart';
import 'package:memolanes/common/region_preference.dart';
import 'package:memolanes/src/rust/achievement/region.dart' show RegionEntity;
import 'package:memolanes/src/rust/api/achievement.dart' as achievement;

/// A list stays live when drilling down, so a refresh can finish on either
/// side of a back navigation without restoring an older snapshot.
class _RegionLevel {
  _RegionLevel([this.parent]);

  final achievement.GeoEntityId? parent;
  achievement.RegionGeometry? parentOutline;
  RegionRows rows = const {};
  bool hasStats = false;
  AchievementRegionSort sort = AchievementRegionSort.area;
  Object? error;
  Future<RegionRows>? request;
}

/// Keeps the region hierarchy and the shared map's selection in sync.
class AchievementRegionExplorerController extends ChangeNotifier {
  AchievementRegionExplorerController({
    WorldviewManager? worldviewManager,
    required this._loadRoot,
    this._loadChildren = loadAchievementRegionChildren,
    this._loadGeometry,
  }) : worldviewManager = worldviewManager ?? WorldviewManager.instance {
    this.worldviewManager.activating.addListener(openRoot);
  }

  final WorldviewManager worldviewManager;
  final Future<RegionRows> Function() _loadRoot;
  final Future<RegionRows> Function(achievement.GeoEntityId) _loadChildren;
  final Future<achievement.RegionGeometry?> Function(achievement.GeoEntityId)?
  _loadGeometry;
  final _levels = [_RegionLevel()];
  _RegionLevel get _level => _levels.last;
  bool _showCountryList = false;
  bool _collapsed = false;
  int _selectionGeneration = 0;
  bool get _activating => worldviewManager.activating.value;
  bool _disposed = false;
  achievement.GeoEntityId? _pendingCountry;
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

  bool get collapsed => _collapsed;
  bool get showingRegions => _showCountryList || selectedId != null;
  achievement.GeoEntityId? get parent => _level.parent;
  int get depth => _levels.length - 1;
  RegionEntity? get selectedEntity =>
      rows[selectedId] ?? (depth > 0 ? _levels[depth - 1].rows[parent] : null);

  bool get canTakeScreenshot =>
      collapsed && outline != null && selectedEntity != null;

  RegionAreaSummary? get selectedSummary {
    final entity = selectedEntity;
    if (entity == null) return null;
    return RegionAreaSummary.fromEntity(
      entity,
      worldviewManager.currentWorldview.id,
      showFlag: false,
    );
  }

  void toggleCollapsed() {
    _pendingCountry = null;
    _collapsed = !_collapsed;
    if (outline != null) cameraRevision++;
    notifyListeners();
  }

  bool requestBack() {
    if (_collapsed) {
      toggleCollapsed();
      return true;
    }
    _pendingCountry = null;
    if (!showingRegions) return false;
    if (selectedId == null) {
      _showCountryList = false;
    } else if (selectedId == parent) {
      // A leaf is focused in its siblings' list. Only a region with
      // subdivisions opened a new list that needs to be popped.
      _levels.removeLast();
    }
    _focus(parent);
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
    _pendingCountry = null;
    // The focused parent is not a row in its own subdivisions list.
    if (id == selectedId) {
      _focus(id);
      return;
    }
    final row = rows[id];
    if (row == null) {
      // The overview can show cached flags before the country list arrives.
      if (parent == null && isLoading) _pendingCountry = id;
      return;
    }
    // Open the new list immediately. Its rows and the map outline can
    // arrive independently, without an intermediate camera move.
    if (row.hasChildren) {
      _levels.add(_RegionLevel(id));
      _loadRows(_level);
    }
    _focus(id);
  }

  void showCountryRanking() {
    if (parent != null) return;
    _showCountryList = true;
    _clearSelection();
    notifyListeners();
  }

  void _focus(achievement.GeoEntityId? id) {
    if (id == null) {
      _clearSelection();
    } else if (selectedId == id && (outline != null || isGeometryLoading)) {
      if (outline != null) cameraRevision++;
    } else {
      _clearSelection();
      selectedId = id;
      if (id == parent && _level.parentOutline != null) {
        outline = _level.parentOutline;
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
    _pendingCountry = null;
    selectedId = null;
    outline = null;
    geometryError = null;
    isGeometryLoading = false;
  }

  void retrySelectedGeometry() {
    final id = selectedId;
    if (_activating || id == null || geometryError == null) return;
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
    if (parent == null && _pendingCountry != null) {
      final country = _pendingCountry!;
      _pendingCountry = null;
      if (level.error == null && level.rows.containsKey(country)) {
        select(country);
        return;
      }
    }
    if (level.error == null) {
      // A refresh can remove a previously visited region. Drop any levels
      // below it so that back navigation cannot resurrect stale statistics.
      final index = _levels.indexOf(level);
      final id = index < depth ? _levels[index + 1].parent : selectedId;
      if (id != null && id != parent && !level.rows.containsKey(id)) {
        _levels.removeRange(index + 1, _levels.length);
        _focus(parent);
        return;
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
