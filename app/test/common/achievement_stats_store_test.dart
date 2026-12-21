import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:memolanes/common/achievement_stats_store.dart';
import 'package:memolanes/common/region_preference.dart' show WorldviewManager;
import 'package:memolanes/src/rust/achievement/layer.dart';
import 'package:memolanes/src/rust/achievement/region.dart';
import 'package:memolanes/src/rust/api/achievement.dart';
import 'package:memolanes/src/rust/frb_generated.dart';

import '../support/achievement_region_fixtures.dart';

class _Api extends Fake implements RustLibApi {
  final requests = <Completer<RegionLevelView>>[];
  final areas = Completer<Map<AchievementLayer, BigInt>>();

  @override
  Future<Map<AchievementLayer, BigInt>>
  crateApiAchievementGetExploredAreaByLayer() => areas.future;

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
  late _Api api;
  late WorldviewManager manager;
  late AchievementStatsStore store;

  setUp(() async {
    api = _Api();
    RustLib.initMock(api: api);
    addTearDown(RustLib.dispose);
    manager = regionWorldviewManager();
    await manager.initialize();
    store = AchievementStatsStore(worldviewManager: manager);
    addTearDown(store.dispose);
  });

  test(
    'concurrent area reads share a request and publish both shares',
    () async {
      final first = store.refreshAreaStats();
      expect(store.refreshAreaStats(), same(first));
      expect(store.isAreaStatsLoading, isTrue);
      api.areas.complete({
        AchievementLayer.all: BigInt.from(4000000),
        AchievementLayer.default_: BigInt.from(3000000),
        AchievementLayer.flight: BigInt.from(1000000),
      });
      await first;
      expect(store.isAreaStatsLoading, isFalse);
      expect(store.stats!.totalKm2, 4);
      expect(store.stats!.groundShare, .75);
      expect(store.stats!.flightShare, .25);
    },
  );

  test(
    'initial failure is retryable and later failure keeps cached countries',
    () async {
      final first = store.loadCountryRows();
      final error = StateError('initial load failed');
      api.requests.single.completeError(error);
      await expectLater(first, throwsA(same(error)));
      expect(store.countries, isNull);

      const id = GeoEntityId(field0: 1);
      final retry = store.loadCountryRows();
      api.requests.last.complete(_countries(id));
      expect((await retry).keys, [id]);
      expect(store.countries!.keys, [id]);

      final refresh = store.loadCountryRows();
      api.requests.last.completeError(StateError('refresh failed'));
      await expectLater(refresh, throwsStateError);
      expect(store.countries!.keys, [id]);
    },
  );

  test('country cache and pending reads stay within one worldview', () async {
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
    expect(store.countries!.keys, [oldId, other]);

    final stale = store.loadCountryRows();
    await manager.update(Worldview.chn);
    expect(store.countries, isNull);
    final current = store.loadCountryRows();
    api.requests[1].complete(_countries(oldId));
    await stale;
    expect(store.countries, isNull);
    final shared = store.loadCountryRows();
    expect(api.requests, hasLength(3));
    api.requests.last.complete(_countries(newId));
    expect((await current).keys, [newId]);
    expect((await shared).keys, [newId]);
    expect(store.countries!.keys, [newId]);
  });
}
