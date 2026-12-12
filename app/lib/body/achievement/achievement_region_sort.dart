import 'package:memolanes/src/rust/achievement/region.dart';

double regionUnlockFraction(double visited, double total) =>
    total > 0 ? (visited / total).clamp(0.0, 1.0).toDouble() : 0;

enum AchievementRegionSort {
  area,
  coverage;

  int compare(RegionEntity a, RegionEntity b) {
    double fraction(RegionEntity region) => regionUnlockFraction(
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
