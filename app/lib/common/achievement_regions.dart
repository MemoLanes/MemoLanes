import 'package:memolanes/src/rust/achievement/layer.dart';
import 'package:memolanes/src/rust/achievement/region.dart';
import 'package:memolanes/src/rust/api/achievement.dart';
import 'package:memolanes/src/rust/api/api.dart' as api;
import 'package:memolanes/src/rust/journey_header.dart';

typedef RegionRows = Map<GeoEntityId, RegionEntity>;

/// Region statistics count saved ground journeys, independent of Record's layers.
Future<api.MapRendererProxy?> loadAchievementGroundMap() async {
  const ground = {JourneyKind.defaultKind};
  final dates = await api.journeyDates(journeyKinds: ground);
  if (dates.isEmpty) return null;
  dates.sort();
  return api.getMapRendererProxyForJourneyDateRange(
    fromDateInclusive: dates.first,
    toDateInclusive: dates.last,
    journeyKinds: ground,
  );
}

double areaFraction(double area, double total) =>
    total > 0 ? (area / total).clamp(0.0, 1.0) : 0;

enum AchievementRegionSort {
  area,
  coverage;

  RegionRows rank(RegionRows rows) {
    final visited =
        rows.entries
            .where((entry) => entry.value.visitedAreaM2 > BigInt.zero)
            .toList()
          ..sort((a, b) => _compare(a.value, b.value));
    return Map.fromEntries(visited);
  }

  int _compare(RegionEntity a, RegionEntity b) {
    double fraction(RegionEntity region) => areaFraction(
      region.visitedAreaM2.toDouble(),
      region.totalAreaM2.toDouble(),
    );
    final order = switch (this) {
      area => b.visitedAreaM2.compareTo(a.visitedAreaM2),
      coverage => fraction(b).compareTo(fraction(a)),
    };
    if (order != 0) return order;
    return (a.isoA3Eh ?? a.nameKey.value).compareTo(
      b.isoA3Eh ?? b.nameKey.value,
    );
  }
}

Future<RegionRows> loadAchievementRegionChildren(GeoEntityId parent) async {
  final detail = await regionDetail(
    entityId: parent,
    layer: AchievementLayer.default_,
  );
  if (detail == null) {
    throw StateError('Achievement region is unavailable: $parent');
  }
  return detail.children;
}
