import 'package:flutter/foundation.dart';
import 'package:memolanes/common/achievement_regions.dart';
import 'package:memolanes/common/async_load_token.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/common/region_preference.dart';
import 'package:memolanes/src/rust/achievement/region.dart' show RegionEntity;
import 'package:memolanes/src/rust/api/achievement.dart'
    show GeoEntityId, RegionGeometry, regionGeometry;
import 'package:memolanes/src/rust/api/api.dart' show MapRendererProxy;

/// Ancestors stay live so Back sees refreshes completed in a child.
class _RegionLevel {
  _RegionLevel([this.id]);

  final GeoEntityId? id;
  RegionGeometry? outline;
  AchievementRegionSort sort = AchievementRegionSort.area;
  Object? error;
  Future<RegionRows>? request;

  // The flag grid stays in area order even when the ranking is by coverage.
  RegionRows? byArea;
  RegionRows? byCoverage;

  RegionRows get rows {
    final areas = byArea;
    if (areas == null) return const {};
    if (sort == AchievementRegionSort.area) return areas;
    return byCoverage ??= sort.rank(areas);
  }
}

/// Keeps the region hierarchy and the shared map's selection in sync.
class AchievementRegionExplorerController extends ChangeNotifier {
  AchievementRegionExplorerController({
    WorldviewManager? worldviewManager,
    required this._loadRoot,
    RegionRows? initialCountries,
    this._loadGroundMap = loadAchievementGroundMap,
    this._loadChildren = loadAchievementRegionChildren,
    this._loadGeometry,
  }) : _worldview = worldviewManager ?? WorldviewManager.instance {
    _current.byArea = initialCountries;
    _worldview.activating.addListener(openRoot);
  }

  final WorldviewManager _worldview;
  // The store already filters and ranks the root for the flag grid.
  final Future<RegionRows> Function() _loadRoot;
  final Future<MapRendererProxy?> Function() _loadGroundMap;
  final Future<RegionRows> Function(GeoEntityId) _loadChildren;
  final Future<RegionGeometry?> Function(GeoEntityId)? _loadGeometry;

  final _mapLoad = AsyncLoadToken();
  final _geometryLoad = AsyncLoadToken();
  final _levels = [_RegionLevel()];
  bool _showCountryList = false;
  bool _collapsed = false;
  MapRendererProxy? _groundMap;
  Object? _geometryError;
  int _cameraRevision = 0;
  bool _disposed = false;
  Future<void>? _geometryRepair;

  bool get _activating => _worldview.activating.value;
  _RegionLevel get _current => _levels.last;

  // A leaf keeps its parent's list and sort order when opened.
  bool get _isLeaf => selectedEntity?.hasChildren == false;
  _RegionLevel get _list => _isLeaf ? _levels[depth - 1] : _current;

  String get worldviewId => _worldview.currentWorldview.id;
  int get depth => _levels.length - 1;
  GeoEntityId? get selectedId => _current.id;
  RegionEntity? get selectedEntity =>
      depth == 0 ? null : _levels[depth - 1].byArea![selectedId];
  GeoEntityId? get parent => _list.id;
  RegionRows? get countries => _levels.first.byArea;
  RegionRows get rows => _list.rows;
  AchievementRegionSort get sortMode => _list.sort;
  Object? get listError => _list.error;
  bool get isLoading => _list.request != null;

  RegionGeometry? get outline => _current.outline;
  MapRendererProxy? get groundMap => _groundMap;
  Object? get geometryError => _geometryError;
  bool get isGeometryLoading => _geometryLoad.hasActiveLoad;
  int get cameraRevision => _cameraRevision;

  bool get collapsed => _collapsed;
  bool get showingRegions => _showCountryList || depth > 0;
  bool get canTakeScreenshot =>
      collapsed && outline != null && _groundMap != null;

  void toggleCollapsed() {
    _collapsed = !_collapsed;
    if (outline != null) _cameraRevision++;
    notifyListeners();
  }

  bool requestBack() {
    if (_collapsed) {
      toggleCollapsed();
      return true;
    }
    if (!showingRegions) return false;
    if (depth > 0) {
      _levels.removeLast();
    } else {
      _showCountryList = false;
    }
    _focusCurrent();
    return true;
  }

  /// Browsing never selects a default region or moves the camera.
  void openRoot() {
    _levels
      ..clear()
      ..add(_RegionLevel());
    if (!_activating) _loadRows(_current);
    _focusCurrent();
  }

  /// Refresh the visible list and its ancestors without moving the camera.
  void refresh() {
    if (_disposed) return;
    _refreshGroundMap();
    if (_activating) return;
    final lists = _isLeaf ? _levels.take(depth) : _levels;
    for (final level in lists) {
      _loadRows(level);
    }
    notifyListeners();
  }

  Future<void> _refreshGroundMap() async {
    final token = _mapLoad.begin();
    try {
      final map = await _loadGroundMap();
      if (!_mapLoad.finish(token)) return;
      _groundMap = map;
      notifyListeners();
    } catch (error, stackTrace) {
      _mapLoad.finish(token);
      log.error('Loading achievement ground map failed: $error', stackTrace);
    }
  }

  void select(GeoEntityId id) {
    if (id == selectedId || _activating) return;
    // A refresh can remove a row between pointer down and tap.
    final row = _list.byArea?[id];
    if (row == null) return;
    if (_isLeaf) _levels.removeLast();
    _levels.add(_RegionLevel(id));
    if (row.hasChildren) _loadRows(_current);
    _focusCurrent();
  }

  void showCountryRanking() {
    _showCountryList = true;
    notifyListeners();
  }

  void _focusCurrent() {
    _geometryLoad.invalidate();
    _geometryError = null;
    if (outline != null) {
      _cameraRevision++;
    } else if (selectedId case final id?) {
      _readGeometry(id);
    }
    notifyListeners();
  }

  void changeSort(AchievementRegionSort mode) {
    if (sortMode == mode) return;
    _list.sort = mode;
    notifyListeners();
  }

  void retrySelectedGeometry() {
    if (_activating || geometryError == null) return;
    _geometryRepair = _worldview
        .repairGeoData(_worldview.currentWorldview)
        .whenComplete(() {
          _geometryRepair = null;
        });
    _focusCurrent();
  }

  Future<void> _readGeometry(GeoEntityId id) async {
    final token = _geometryLoad.begin();
    try {
      // A new selection shares an in-flight repair with the retried one.
      if (_geometryRepair case final pending?) {
        await pending;
        if (!_geometryLoad.isActive(token)) return;
      }
      final result =
          await (_loadGeometry?.call(id) ?? regionGeometry(entityId: id));
      if (!_geometryLoad.isActive(token)) return;
      if (result != null &&
          result.entityId == id &&
          result.worldview == _worldview.currentWorldview) {
        _current.outline = result;
        _cameraRevision++;
      }
    } catch (error, stackTrace) {
      log.error(
        'Loading boundary for region ${id.field0} failed: $error',
        stackTrace,
      );
      if (!_geometryLoad.isActive(token)) return;
      _geometryError = error;
    }
    _geometryLoad.finish(token);
    notifyListeners();
  }

  Future<void> _loadRows(_RegionLevel level) async {
    final parent = level.id;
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
      level.byArea = parent == null
          ? result
          : AchievementRegionSort.area.rank(result);
      level.byCoverage = null;
    } catch (error, stackTrace) {
      log.error(
        'Loading regions under ${parent?.field0 ?? 'root'} failed: $error',
        stackTrace,
      );
      if (!isCurrent()) return;
      level.error = error;
    }
    level.request = null;
    // A removed region invalidates its entire navigation subtree.
    final index = _levels.indexOf(level);
    if (index < depth && !level.rows.containsKey(_levels[index + 1].id)) {
      _levels.length = index + 1;
      _focusCurrent();
      return;
    }
    notifyListeners();
  }

  void retryList() {
    if (_activating || listError == null) return;
    _loadRows(_list);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _geometryLoad.invalidate();
    _mapLoad.invalidate();
    _worldview.activating.removeListener(openRoot);
    super.dispose();
  }
}
