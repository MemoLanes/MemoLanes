import 'package:flutter/foundation.dart';
import 'package:memolanes/common/achievement_regions.dart';
import 'package:memolanes/common/async_load_token.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/common/region_preference.dart';
import 'package:memolanes/src/rust/achievement/layer.dart';
import 'package:memolanes/src/rust/achievement/region.dart';
import 'package:memolanes/src/rust/api/achievement.dart' as achievement_api;

@immutable
class AchievementAreaStats {
  const AchievementAreaStats({
    required this.totalKm2,
    required this.groundKm2,
    required this.flightKm2,
  });

  final double totalKm2;
  final double groundKm2;
  final double flightKm2;

  double get groundShare => areaFraction(groundKm2, totalKm2);
  double get flightShare => areaFraction(flightKm2, totalKm2);
}

class AchievementStatsStore extends ChangeNotifier {
  AchievementStatsStore({WorldviewManager? worldviewManager})
    : _worldview = worldviewManager ?? WorldviewManager.instance {
    _worldview.activating.addListener(_onActivation);
  }

  final WorldviewManager _worldview;
  final _areaLoad = AsyncLoadToken();
  final _countryLoad = AsyncLoadToken();
  AchievementAreaStats? _stats;
  RegionRows? _countries;
  Object? _areaStatsError;

  AchievementAreaStats? get stats => _stats;
  RegionRows? get countries => _countries;
  Object? get areaStatsError => _areaStatsError;
  bool get isAreaStatsLoading => _areaLoad.hasActiveLoad;

  // Invalidate both cached rows and pending reads before switching.
  void _onActivation() {
    if (!_worldview.activating.value) return;
    _countryLoad.invalidate();
    _countries = null;
  }

  @override
  void dispose() {
    _worldview.activating.removeListener(_onActivation);
    _countryLoad.invalidate();
    _areaLoad.invalidate();
    super.dispose();
  }

  // A journey may finish during a read. Always start a fresh snapshot.
  Future<void> refreshAreaStats() async {
    final token = _areaLoad.begin();
    _areaStatsError = null;
    notifyListeners();
    try {
      final stats = await _fetchAreaStats();
      if (!_areaLoad.finish(token)) return;
      _stats = stats;
    } catch (error, stackTrace) {
      log.error('Loading achievement area failed: $error', stackTrace);
      if (!_areaLoad.finish(token)) return;
      _areaStatsError = error;
    }
    notifyListeners();
  }

  Future<RegionRows> loadCountryRows() async {
    final token = _countryLoad.begin();
    try {
      final view = await achievement_api.regionLevelView(
        layer: AchievementLayer.default_,
        level: RegionKind.admin0,
      );
      if (!_countryLoad.isActive(token)) return const {};
      return _countries = Map.unmodifiable(
        AchievementRegionSort.area.rank(view.entries),
      );
    } finally {
      _countryLoad.finish(token);
    }
  }

  Future<AchievementAreaStats> _fetchAreaStats() async {
    final areasByLayer = await achievement_api.getExploredAreaByLayer();
    double km2For(AchievementLayer layer) {
      return (areasByLayer[layer]?.toDouble() ?? 0) / 1000000;
    }

    return AchievementAreaStats(
      totalKm2: km2For(AchievementLayer.all),
      groundKm2: km2For(AchievementLayer.default_),
      flightKm2: km2For(AchievementLayer.flight),
    );
  }
}
