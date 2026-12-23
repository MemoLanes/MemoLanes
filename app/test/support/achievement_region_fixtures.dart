import 'dart:convert';

import 'package:flutter_test/flutter_test.dart' show Fake;
import 'package:memolanes/common/region_preference.dart';
import 'package:memolanes/src/rust/achievement/region.dart';
import 'package:memolanes/src/rust/api/achievement.dart';
import 'package:memolanes/src/rust/api/api.dart' show MapRendererProxy;
import 'package:memolanes/src/rust/utils.dart' show MapBounds;

class FakeGroundMap extends Fake implements MapRendererProxy {}

const regionBounds = MapBounds(west: 120, south: 30, east: 121, north: 31);
const regionPolygon =
    '{"type":"Feature","id":"1","properties":{},'
    '"geometry":{"type":"Polygon","coordinates":[[[120,30],[121,30],[120,31],[120,30]]]}}';

RegionEntity regionRow(
  String name, {
  bool children = false,
  int area = 10,
  int total = 20,
  String? iso,
}) => RegionEntity(
  kind: RegionKind.admin0,
  nameKey: RegionNameKey(value: name),
  hasChildren: children,
  isoA3Eh: iso,
  visitedAreaM2: BigInt.from(area),
  totalAreaM2: BigInt.from(total),
);

RegionGeometry regionGeometryFixture(
  GeoEntityId id, [
  Worldview worldview = Worldview.iso,
]) => RegionGeometry(
  entityId: id,
  worldview: worldview,
  bounds: regionBounds,
  featureGeojson: utf8.encode(regionPolygon),
);

WorldviewManager regionWorldviewManager({
  Future<void> Function(Worldview)? activate,
}) => WorldviewManager.forTesting(
  readSavedWorldview: () => Worldview.iso,
  readDeviceRegion: () async => null,
  activateGeoData: activate ?? (_) async {},
  persistWorldview: (_) {},
);
