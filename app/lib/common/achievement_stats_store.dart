import 'package:flutter/foundation.dart';
import 'package:memolanes/common/achievement_regions.dart';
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
  int _countryGeneration = 0;
  AchievementAreaStats? _stats;
  RegionRows? _countries;
  Object? _areaStatsError;
  Future<void>? _areaInFlight;
  Future<RegionRows>? _countryInFlight;

  AchievementAreaStats? get stats => _stats;
  RegionRows? get countries => _countries;
  Object? get areaStatsError => _areaStatsError;
  bool get isAreaStatsLoading => _areaInFlight != null;

  // Invalidate both cached rows and pending reads before switching.
  void _onActivation() {
    if (!_worldview.activating.value) return;
    _countryGeneration++;
    _countryInFlight = null;
    _countries = null;
  }

  @override
  void dispose() {
    _worldview.activating.removeListener(_onActivation);
    _countryGeneration++;
    _areaInFlight = null;
    super.dispose();
  }

  Future<void> refreshAreaStats() {
    final inFlight = _areaInFlight;
    if (inFlight != null) return inFlight;

    _areaStatsError = null;
    final future = _loadAreaStats();
    _areaInFlight = future;
    notifyListeners();
    return future;
  }

  /// The overview and ranking share the same visited countries in area order.
  Future<RegionRows> loadCountryRows() {
    return _countryInFlight ??= _loadCountries(_countryGeneration);
  }

  Future<void> _loadAreaStats() async {
    try {
      _stats = await _fetchAreaStats();
    } catch (error, stackTrace) {
      log.error('Loading achievement area failed: $error', stackTrace);
      _areaStatsError = error;
    }
    if (_areaInFlight == null) return; // Disposed during the read.
    _areaInFlight = null;
    notifyListeners();
  }

  Future<RegionRows> _loadCountries(int generation) async {
    try {
      final view = await achievement_api.regionLevelView(
        layer: AchievementLayer.default_,
        level: RegionKind.admin0,
      );
      if (generation != _countryGeneration) return const {};
      return _countries = Map.unmodifiable(
        AchievementRegionSort.area.rank(view.entries),
      );
    } finally {
      if (generation == _countryGeneration) _countryInFlight = null;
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
