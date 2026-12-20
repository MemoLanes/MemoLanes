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

  double get groundShare => _safeShare(groundKm2, totalKm2);
  double get flightShare => _safeShare(flightKm2, totalKm2);

  bool approximatelyEquals(
    AchievementAreaStats other, {
    double epsilonKm2 = 0.000001,
  }) {
    return (totalKm2 - other.totalKm2).abs() < epsilonKm2 &&
        (groundKm2 - other.groundKm2).abs() < epsilonKm2 &&
        (flightKm2 - other.flightKm2).abs() < epsilonKm2;
  }

  static double _safeShare(double value, double total) {
    if (total <= 0) return 0;
    return (value / total).clamp(0, 1).toDouble();
  }

  @override
  bool operator ==(Object other) {
    return other is AchievementAreaStats &&
        totalKm2 == other.totalKm2 &&
        groundKm2 == other.groundKm2 &&
        flightKm2 == other.flightKm2;
  }

  @override
  int get hashCode => Object.hash(totalKm2, groundKm2, flightKm2);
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
  Object? _countryStatsError;
  Future<void>? _areaInFlight;
  Future<void>? _countryStatsInFlight;

  AchievementAreaStats? get stats => _stats;
  RegionRows get countries => _countries ?? const {};
  Object? get areaStatsError => _areaStatsError;
  Object? get countryStatsError => _countryStatsError;
  bool get isLoading => isAreaStatsLoading || isCountryStatsLoading;
  bool get isAreaStatsLoading => _areaInFlight != null;
  bool get isCountryStatsLoading => _countryStatsInFlight != null;
  bool get hasStats => _stats != null;
  bool get hasCountryStats => _countries != null;

  // Invalidate both cached rows and pending reads before switching.
  void _onActivation() {
    if (!_worldview.activating.value) return;
    _countryGeneration++;
    _countryStatsInFlight = null;
    _countries = null;
    _countryStatsError = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _worldview.activating.removeListener(_onActivation);
    _countryGeneration++;
    _areaInFlight = null;
    super.dispose();
  }

  /// The overview and ranking share the same visited countries in area order.
  Future<RegionRows> loadCountryRows() async {
    await _refreshCountryStats();
    if (!hasCountryStats && _countryStatsError != null) {
      throw _countryStatsError!;
    }
    return countries;
  }

  Future<void> refreshAreaStats() {
    final inFlight = _areaInFlight;
    if (inFlight != null) return inFlight;

    _areaStatsError = null;
    final future = _loadAndUpdateAreaStats();
    _areaInFlight = future;
    notifyListeners();
    return future;
  }

  Future<void> _refreshCountryStats() {
    if (_worldview.activating.value) return Future.value();
    final inFlight = _countryStatsInFlight;
    if (inFlight != null) return inFlight;

    _countryStatsError = null;
    final future = _loadAndUpdateCountryStats(_countryGeneration);
    _countryStatsInFlight = future;
    notifyListeners();
    return future;
  }

  Future<void> _loadAndUpdateAreaStats() async {
    var didChange = false;

    try {
      final nextStats = await _fetchAreaStats();
      final currentStats = _stats;
      if (currentStats == null ||
          !currentStats.approximatelyEquals(nextStats)) {
        _stats = nextStats;
        didChange = true;
      }
    } catch (error, stackTrace) {
      log.error('load achievement stats failed: $error', stackTrace);
      _areaStatsError = error;
      didChange = true;
    }

    if (_areaInFlight == null) return; // Disposed during the read.
    _areaInFlight = null;
    if (didChange) notifyListeners();
  }

  Future<void> _loadAndUpdateCountryStats(int generation) async {
    var didChange = false;

    try {
      final view = await achievement_api.regionLevelView(
        layer: AchievementLayer.default_,
        level: RegionKind.admin0,
      );
      if (generation != _countryGeneration) return;
      final next = AchievementRegionSort.area.rank(view.entries);
      if (!mapEquals(_countries, next)) {
        _countries = Map.unmodifiable(next);
        didChange = true;
      }
    } catch (error, stackTrace) {
      if (generation != _countryGeneration) return;
      log.error('load achievement countries failed: $error', stackTrace);
      _countryStatsError = error;
      didChange = true;
    }

    _countryStatsInFlight = null;
    if (didChange) notifyListeners();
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
