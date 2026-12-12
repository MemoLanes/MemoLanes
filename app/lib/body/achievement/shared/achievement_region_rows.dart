import 'package:memolanes/src/rust/achievement/layer.dart';
import 'package:memolanes/src/rust/achievement/region.dart';
import 'package:memolanes/src/rust/api/achievement.dart';

typedef RegionRows = Map<GeoEntityId, RegionEntity>;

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
