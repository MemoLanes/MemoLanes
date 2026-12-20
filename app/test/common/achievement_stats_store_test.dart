import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:memolanes/common/achievement_stats_store.dart';
import 'package:memolanes/src/rust/achievement/layer.dart';
import 'package:memolanes/src/rust/achievement/region.dart';
import 'package:memolanes/src/rust/api/achievement.dart';
import 'package:memolanes/src/rust/frb_generated.dart';

import '../support/achievement_region_fixtures.dart';

class _Api extends Fake implements RustLibApi {
  final requests = <Completer<RegionLevelView>>[];

  @override
  Future<RegionLevelView> crateApiAchievementRegionLevelView({
    required AchievementLayer layer,
    required RegionKind level,
  }) {
    final request = Completer<RegionLevelView>();
    requests.add(request);
    return request.future;
  }
}

RegionLevelView _countries(GeoEntityId id) => RegionLevelView(
  level: RegionKind.admin0,
  visitedCount: 1,
  regionCount: 1,
  entries: {id: regionRow('country')},
);

void main() {
  test('country cache and pending reads stay within one worldview', () async {
    final api = _Api();
    RustLib.initMock(api: api);
    addTearDown(RustLib.dispose);
    final manager = regionWorldviewManager();
    await manager.initialize();
    final store = AchievementStatsStore(worldviewManager: manager);
    addTearDown(store.dispose);

    const oldId = GeoEntityId(field0: 1);
    const newId = GeoEntityId(field0: 2);
    final first = store.loadCountryRows();
    const other = GeoEntityId(field0: 3);
    api.requests.single.complete(
      RegionLevelView(
        level: RegionKind.admin0,
        visitedCount: 2,
        regionCount: 3,
        entries: {
          other: regionRow('B'),
          newId: regionRow('Locked', area: 0),
          oldId: regionRow('Z', iso: 'AAA'),
        },
      ),
    );
    expect((await first).keys, [oldId, other]);
    expect(store.countries.keys, [oldId, other]);

    final stale = store.loadCountryRows();
    await manager.update(Worldview.chn);
    expect(store.hasCountryStats, isFalse);
    expect(store.countries, isEmpty);
    final current = store.loadCountryRows();
    api.requests[1].complete(_countries(oldId));
    await stale;
    expect(store.isCountryStatsLoading, isTrue);
    expect(store.countries, isEmpty);
    final shared = store.loadCountryRows();
    expect(api.requests, hasLength(3));
    api.requests.last.complete(_countries(newId));
    expect((await current).keys, [newId]);
    expect((await shared).keys, [newId]);
    expect(store.countries.keys, [newId]);
  });
}
