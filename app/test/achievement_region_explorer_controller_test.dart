import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:memolanes/body/achievement/achievement_region_explorer_controller.dart';
import 'package:memolanes/body/achievement/achievement_region_sort.dart';
import 'package:memolanes/src/rust/achievement/region.dart';
import 'package:memolanes/src/rust/api/achievement.dart';
import 'package:memolanes/src/rust/frb_generated.dart';

import 'support/achievement_region_fixtures.dart';

const a = GeoEntityId(field0: 1);
const b = GeoEntityId(field0: 2);
const leaf = GeoEntityId(field0: 3);

const row = regionRow;
const geometry = regionGeometryFixture;

Future<void> flush() async {
  await Future<void>.delayed(Duration.zero);
}

class Fixture {
  final root = <GeoEntityId, RegionEntity>{
    a: row('A'),
    b: row('B', children: true),
  };
  final child = <GeoEntityId, RegionEntity>{leaf: row('Leaf')};
  final geometryRequests = <GeoEntityId>[];
  final geometryPending = <GeoEntityId, Completer<RegionGeometry?>>{};
  final rootPending = <Completer<Map<GeoEntityId, RegionEntity>>>[];
  final childPending = <Completer<Map<GeoEntityId, RegionEntity>>>[];
  final activation = <Completer<void>>[];
  late final manager = regionWorldviewManager(
    activate: (_) {
      final pending = Completer<void>();
      activation.add(pending);
      return pending.future;
    },
  );

  AchievementRegionExplorerController controller({
    Future<List<GeoEntityId>> Function({
          required double lng,
          required double lat,
        })
        locate =
        regionPathAt,
  }) => AchievementRegionExplorerController(
    worldviewManager: manager,
    locate: locate,
    loadRoot: () {
      final pending = Completer<Map<GeoEntityId, RegionEntity>>();
      rootPending.add(pending);
      return pending.future;
    },
    loadChildren: (id) {
      expect(id, b);
      final pending = Completer<Map<GeoEntityId, RegionEntity>>();
      childPending.add(pending);
      return pending.future;
    },
    loadGeometry: (id) {
      geometryRequests.add(id);
      final pending = Completer<RegionGeometry?>();
      geometryPending[id] = pending;
      return pending.future;
    },
  );

  Future<void> initialize() async {
    final init = manager.initialize();
    await flush();
    activation.last.complete();
    await init;
  }
}

class _PendingGeometryApi implements RustLibApi {
  final reads = <GeoEntityId>[];
  final pending = <Completer<RegionGeometry?>>[];

  @override
  Future<RegionGeometry?> crateApiAchievementRegionGeometry({
    required GeoEntityId entityId,
  }) {
    reads.add(entityId);
    final reply = Completer<RegionGeometry?>();
    pending.add(reply);
    return reply.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('refresh keeps the selection and updates both levels on back', () async {
    final f = Fixture();
    await f.initialize();
    final c = f.controller();
    addTearDown(c.dispose);
    c.refresh();
    f.rootPending.last.complete(f.root);
    await flush();
    c.showCountryRanking();
    c.changeSort(AchievementRegionSort.coverage);
    c.select(b);
    c.select(b);
    expect(c.parent, b);
    expect(c.isLoading, isTrue);
    expect(c.isGeometryLoading, isTrue);
    expect(f.childPending, hasLength(1));
    f.geometryPending[b]!.complete(geometry(b));
    f.childPending.last.complete(f.child);
    await flush();
    c.select(leaf);
    f.geometryPending[leaf]!.complete(geometry(leaf));
    await flush();
    final revision = c.cameraRevision;
    final outline = c.outline;

    c.refresh();
    final oldRoot = f.rootPending.last;
    final oldChild = f.childPending.last;
    c.refresh();
    final updatedCountry = row('B', children: true, area: 20);
    final updatedChild = row('Leaf', area: 15);
    f.childPending.last.complete({leaf: updatedChild});
    await flush();
    expect(c.selectedEntity, same(updatedChild));
    expect(c.outline, same(outline));
    expect(c.cameraRevision, revision);

    c.requestBack();
    expect(c.rows[leaf], same(updatedChild));
    expect(c.selectedId, b);
    f.rootPending.last.complete({...f.root, b: updatedCountry});
    await flush();
    oldRoot.complete(f.root);
    oldChild.completeError(StateError('stale child error'));
    await flush();
    expect(c.selectedEntity, same(updatedCountry));
    expect(c.listError, isNull);
    expect(c.outline?.entityId, b);
    expect(f.geometryRequests, [b, leaf]);
    c.requestBack();
    expect(c.showingRegions, isTrue);
    expect(c.rows.keys, [b, a]);
    expect(c.sortMode, AchievementRegionSort.coverage);
    expect(c.selectedId, isNull);
    expect(c.outline, isNull);
  });

  test(
    'a refreshed root discards a removed country and late replies',
    () async {
      final f = Fixture();
      await f.initialize();
      final c = f.controller();
      addTearDown(c.dispose);
      c.refresh();
      f.rootPending.last.complete(f.root);
      await flush();
      c.select(b);
      c.refresh();
      f.rootPending.last.complete({a: f.root[a]!});
      await flush();
      f.geometryPending[b]!.complete(geometry(b));
      for (final pending in f.childPending) {
        pending.complete(f.child);
      }
      await flush();
      expect(c.depth, 0);
      expect(c.rows.keys, [a]);
      expect(c.selectedId, isNull);
      expect(c.outline, isNull);
      expect(c.cameraRevision, 0);
    },
  );

  test(
    'map taps open the nearest matching list and back restores its parent',
    () async {
      final f = Fixture();
      await f.initialize();
      const east = GeoEntityId(field0: 4);
      const west = GeoEntityId(field0: 5);
      final provinces = {
        east: row('East', children: true),
        west: row('West', children: true),
      };
      var path = [leaf, east, b];
      final reads = <GeoEntityId>[];
      final c = AchievementRegionExplorerController(
        worldviewManager: f.manager,
        locate: ({required lng, required lat}) async => path,
        loadRoot: () async => f.root,
        loadChildren: (id) async => id == b ? provinces : f.child,
        loadGeometry: (id) async {
          reads.add(id);
          return geometry(id);
        },
      );
      addTearDown(c.dispose);
      c.refresh();
      await flush();
      await c.selectAt(lng: 1, lat: 1);
      await flush();
      expect(c.parent, b);
      expect(c.rows, provinces);
      c.select(east);
      await flush();
      expect(c.parent, east);
      expect(c.rows, f.child);
      path = [west, b];
      await c.selectAt(lng: 2, lat: 1);
      await flush();
      expect(c.parent, west);
      expect(c.depth, 2);
      expect(c.outline?.entityId, west);
      expect(c.cameraRevision, 3);
      expect(c.requestBack(), isTrue);
      expect(c.parent, b);
      expect(c.rows, provinces);
      expect(c.outline?.entityId, b);
      expect(reads, [b, east, west]);
      expect(c.requestBack(), isTrue);
      expect(c.showingRegions, isFalse);
      expect(c.outline, isNull);
    },
  );

  test('a cached flag tap waits for the list unless superseded', () async {
    final f = Fixture();
    await f.initialize();
    final c = f.controller();
    addTearDown(c.dispose);
    c.refresh();
    var publishedTap = c.tapRevision;
    c.addListener(() => publishedTap = c.tapRevision);
    c.select(b);
    expect(publishedTap, c.tapRevision);
    c.showCountryRanking();
    f.rootPending.last.complete(f.root);
    await flush();
    expect(f.geometryRequests, isEmpty);

    c.openRoot();
    c.select(b);
    c.select(a);
    expect(f.geometryRequests, isEmpty);
    f.rootPending.last.complete(f.root);
    await flush();
    expect(c.selectedId, a);
    expect(f.geometryRequests, [a]);
  });

  test(
    'card navigation cancels delayed map picks and picks awaiting rows',
    () async {
      final f = Fixture();
      await f.initialize();
      final pending = Completer<List<GeoEntityId>>();
      final c = f.controller(
        locate: ({required lng, required lat}) => pending.future,
      );
      addTearDown(c.dispose);
      c.refresh();
      f.rootPending.last.complete(f.root);
      await flush();
      final beforeCollapse = c.tapRevision;
      c.toggleCollapsed();
      expect(c.tapRevision, greaterThan(beforeCollapse));
      final lookup = c.selectAt(lng: 1, lat: 1);
      final tap = c.tapRevision;
      expect(c.requestBack(), isTrue);
      expect(c.tapRevision, greaterThan(tap));
      pending.complete([leaf, b]);
      await lookup;
      expect(c.selectedId, isNull);

      c.select(b);
      await c.selectAt(lng: 1, lat: 1);
      expect(c.requestBack(), isTrue);
      f.childPending.last.complete(f.child);
      await flush();
      expect(c.selectedId, isNull);
      expect(c.showingRegions, isFalse);
      expect(f.geometryRequests, [b]);

      c.select(b);
      await c.selectAt(lng: 1, lat: 1);
      f.childPending.last.complete(f.child);
      await flush();
      expect(c.selectedId, leaf);
      expect(f.geometryRequests, [b, b, leaf]);
    },
  );

  test('foreign map picks survive a loading child and replace the root selection in one fit', () async {
    final f = Fixture();
    await f.initialize();
    final lookups = <Completer<List<GeoEntityId>>>[];
    final c = f.controller(
      locate: ({required lng, required lat}) {
        final reply = Completer<List<GeoEntityId>>();
        lookups.add(reply);
        return reply.future;
      },
    );
    addTearDown(c.dispose);
    c.openRoot();
    f.rootPending.last.complete(f.root);
    await flush();
    c.changeSort(AchievementRegionSort.coverage);
    c.select(b);
    f.geometryPending[b]!.complete(geometry(b));
    await flush();
    const locked = GeoEntityId(field0: 77);
    for (final path in [
      <GeoEntityId>[],
      [locked],
      [locked, b],
    ]) {
      final pending = c.selectAt(lng: 10, lat: 10);
      lookups.last.complete(path);
      await pending;
      expect(c.depth, 1);
    }
    final stale = c.selectAt(lng: 10, lat: 10);
    final firstLookup = lookups.last;
    final pick = c.selectAt(lng: -120, lat: 38);
    f.childPending.last.complete(f.child);
    await flush();
    expect(c.selectedId, b);
    final revision = c.cameraRevision;
    lookups.last.complete([locked, a]);
    await pick;
    expect(c.depth, 0);
    expect(c.selectedId, a);
    expect(c.sortMode, AchievementRegionSort.coverage);
    expect(c.outline, isNull);
    expect(c.cameraRevision, revision);
    firstLookup.complete([leaf, b]);
    await stale;
    f.geometryPending[a]!.complete(geometry(a));
    await flush();
    expect(c.outline?.entityId, a);
    expect(c.cameraRevision, revision + 1);
    expect(f.geometryRequests, [b, a]);
    expect(c.canGoBack, isFalse);

    final beforeCardPick = c.selectAt(lng: -120, lat: 38);
    c.select(b);
    lookups.last.complete([a]);
    await beforeCardPick;
    expect(c.selectedId, b);
    f.geometryPending[b]!.complete(geometry(b));
    await flush();
  });

  test('browsing the ranking preserves the camera across loading, sorting and a late selection', () async {
    final f = Fixture();
    await f.initialize();
    final c = f.controller();
    addTearDown(c.dispose);
    c.openRoot();
    c.changeSort(AchievementRegionSort.coverage);
    f.rootPending.last.completeError(StateError('root failed'));
    await flush();
    c.retryList();
    f.rootPending.last.complete({
      a: row('A', area: 20, total: 200),
      b: row('B', area: 10, total: 10),
      leaf: row('Locked', area: 0),
    });
    await flush();
    expect(c.rows.keys, [b, a]);
    c.changeSort(AchievementRegionSort.area);
    expect(c.rows.keys, [a, b]);
    expect(c.selectedId, isNull);
    expect(f.geometryRequests, isEmpty);
    c.select(b);
    c.showCountryRanking();
    f.geometryPending[b]!.complete(geometry(b));
    await flush();
    expect(c.selectedId, isNull);
    expect(c.outline, isNull);
    expect(c.cameraRevision, 0);
  });

  test('loading countries keeps the camera still and tapping a ranked row fits once', () async {
    final f = Fixture();
    await f.initialize();
    final c = f.controller();
    addTearDown(c.dispose);
    c.openRoot();
    expect(c.selectedId, isNull);
    expect(f.geometryRequests, isEmpty);
    f.rootPending.last.complete({
      leaf: row('Zero', area: 0),
      b: row('B', area: 20),
      const GeoEntityId(field0: 4): row('Small', area: 1),
      a: row('Z name', area: 20, iso: 'AAA'),
    });
    await flush();
    expect(c.rows.keys.first, a);
    expect(c.selectedId, isNull);
    expect(f.geometryRequests, isEmpty);
    c.select(a);
    expect(f.geometryRequests, [a]);
    expect(c.cameraRevision, 0);
    f.geometryPending[a]!.complete(geometry(a));
    await flush();
    expect(c.outline?.entityId, a);
    expect(c.cameraRevision, 1);
    c.retryList();
    expect(f.rootPending, hasLength(1));
    expect(c.selectedId, a);
    expect(f.geometryRequests, [a]);
  });

  test(
    'successful root load notifies once, including an empty visited root',
    () async {
      final f = Fixture();
      await f.initialize();
      final c = f.controller();
      addTearDown(c.dispose);
      var notifications = 0;
      c.addListener(() => notifications++);

      c.openRoot();
      notifications = 0;
      f.rootPending.last.complete(f.root);
      await flush();
      expect(notifications, 1);
      expect(c.selectedId, isNull);
      expect(c.isLoading, isFalse);
      expect(c.cameraRevision, 0);
      expect(f.geometryRequests, isEmpty);

      c.openRoot();
      notifications = 0;
      f.rootPending.last.complete({leaf: row('Zero', area: 0)});
      await flush();
      expect(notifications, 1);
      expect(c.selectedId, isNull);
      expect(c.isLoading, isFalse);
    },
  );

  test('a slow parent outline cannot block navigation or replace the selected child', () async {
    final f = Fixture();
    await f.initialize();
    final c = f.controller();
    addTearDown(c.dispose);
    c.openRoot();
    f.rootPending.last.complete(f.root);
    await flush();
    c.select(b);
    final parentRead = f.geometryPending[b]!;
    f.childPending.last.complete(f.child);
    await flush();
    expect(c.selectedId, b);
    c.select(leaf);
    expect(c.selectedId, leaf);
    f.geometryPending[leaf]!.complete(geometry(leaf));
    await flush();
    parentRead.complete(geometry(b));
    await flush();
    expect(c.outline?.entityId, leaf);
    expect(c.cameraRevision, 1);
    c.requestBack();
    expect(c.rows.keys, [leaf]);
    expect(c.selectedId, b);
    f.geometryPending[b]!.complete(geometry(b));
    await flush();
    expect(c.outline?.entityId, b);
  });

  test('leaf focuses without a drill action; repeat selection refits cached result', () async {
    final f = Fixture();
    await f.initialize();
    final c = f.controller();
    c.openRoot();
    f.rootPending.last.complete(f.root);
    await flush();
    c.select(b);
    f.geometryPending[b]!.complete(geometry(b));
    await flush();
    f.childPending.last.complete(f.child);
    await flush();
    expect(c.rows[leaf]!.hasChildren, isFalse);
    expect(c.selectedId, b);
    c.select(leaf);
    expect(c.selectedId, leaf);
    expect(c.depth, 1);
    expect(f.childPending, hasLength(1));
    f.geometryPending[leaf]!.complete(geometry(leaf));
    await flush();
    final revision = c.cameraRevision;
    c.select(leaf);
    expect(c.cameraRevision, revision + 1);
    expect(f.geometryRequests, [b, leaf]);
    expect(c.outline?.entityId, leaf);
    c.requestBack();
    expect(c.outline?.entityId, b);
    expect(f.geometryRequests, [b, leaf]);
    c.dispose();
  });

  test(
    'unvisited stats rows are not navigable or fetched for geometry',
    () async {
      final f = Fixture();
      await f.initialize();
      final c = f.controller();
      c.openRoot();
      f.rootPending.last.complete({
        ...f.root,
        leaf: RegionEntity(
          kind: RegionKind.admin0,
          nameKey: const RegionNameKey(value: 'Not visited'),
          hasChildren: true,
          visitedAreaM2: BigInt.zero,
          totalAreaM2: BigInt.from(20),
        ),
      });
      await flush();
      expect(c.rows.keys, [a, b]);
      c.select(leaf);
      expect(c.selectedId, isNull);
      expect(f.geometryRequests, isEmpty);
      c.dispose();
    },
  );

  test('out-of-order completions never restore an old outline', () async {
    final f = Fixture();
    await f.initialize();
    final c = f.controller();
    c.openRoot();
    f.rootPending.last.complete(f.root);
    await flush();
    c.select(a);
    c.select(b);
    f.geometryPending[a]!.complete(geometry(a));
    await flush();
    expect(c.outline, isNull);
    f.geometryPending[b]!.complete(geometry(b));
    await flush();
    expect(c.outline?.entityId, b);
    c.dispose();
  });

  test(
    'missing or failed geometry keeps rows and lets current selection retry',
    () async {
      final f = Fixture();
      await f.initialize();
      final c = f.controller();
      c.openRoot();
      f.rootPending.last.complete(f.root);
      await flush();
      c.select(a);
      f.geometryPending[a]!.complete(null);
      await flush();
      expect(c.outline, isNull);
      expect(c.rows.keys, [a, b]);
      c.select(a);
      f.geometryPending[a]!.completeError(StateError('unreadable'));
      await flush();
      expect(c.geometryError, isNotNull);
      expect(c.rows.keys, [a, b]);
      c.retrySelectedGeometry();
      await flush();
      expect(f.activation, hasLength(2));
      expect(f.geometryRequests, [a, a]);
      f.activation.last.complete();
      await flush();
      expect(f.geometryRequests, [a, a, a]);
      f.geometryPending[a]!.complete(geometry(a));
      await flush();
      expect(c.outline?.entityId, a);
      c.dispose();
    },
  );

  test('a new selection waits for display repair and keeps the rows', () async {
    final f = Fixture();
    await f.initialize();
    final c = f.controller();
    addTearDown(c.dispose);
    c.openRoot();
    f.rootPending.last.complete(f.root);
    await flush();
    c.select(a);
    f.geometryPending[a]!.completeError(StateError('unreadable'));
    await flush();
    c.retrySelectedGeometry();
    c.select(b);
    f.childPending.single.complete(f.child);
    await flush();
    expect(c.rows.keys, [leaf]);
    expect(f.geometryRequests, [a]);
    f.activation.last.complete();
    await flush();
    expect(f.geometryRequests, [a, b]);
    f.geometryPending[b]!.complete(geometry(b));
    await flush();
    expect(c.outline?.entityId, b);
    expect(c.geometryError, isNull);
  });

  for (final fails in [false, true]) {
    test('late explorer waits for activation (failure: $fails)', () async {
      final f = Fixture();
      await f.initialize();
      final change = f.manager.update(Worldview.usa);
      await flush();
      final c = f.controller();
      addTearDown(c.dispose);
      c.openRoot();
      expect(f.rootPending, isEmpty);
      if (fails) {
        f.activation.last.completeError(StateError('activation failed'));
        await expectLater(change, throwsStateError);
      } else {
        f.activation.last.complete();
        await change;
      }
      expect(f.rootPending, hasLength(1));
    });
  }

  test(
    'default geometry bridge ignores stale replies across worldview switches',
    () async {
      final api = _PendingGeometryApi();
      RustLib.initMock(api: api);
      addTearDown(RustLib.dispose);
      final fixtures = [Fixture(), Fixture(), Fixture()];
      final controllers = <AchievementRegionExplorerController>[];
      final changes = <Future<void>>[];
      for (final f in fixtures) {
        await f.initialize();
        final c = AchievementRegionExplorerController(
          worldviewManager: f.manager,
          loadRoot: () async => f.root,
          loadChildren: (_) async => f.child,
        );
        controllers.add(c);
        addTearDown(c.dispose);
        c.openRoot();
        await flush();
        c.select(a);
        expect(c.selectedId, a);
        expect(c.isGeometryLoading, isTrue);
        changes.add(f.manager.update(Worldview.usa));
        await flush();
      }
      expect(api.reads, [a, a, a]);

      fixtures[0].activation.last.complete();
      await changes[0];
      fixtures[1].activation.last.completeError(
        StateError('activation failed'),
      );
      await expectLater(changes[1], throwsStateError);
      api.pending[0].completeError(StateError('stale geometry request'));
      api.pending[1].complete(geometry(a)); // the failed switch kept ISO
      api.pending[2].complete(geometry(a)); // switch still pending
      await flush();
      for (final c in controllers) {
        expect(c.outline, isNull);
        expect(c.geometryError, isNull);
        expect(c.cameraRevision, 0);
      }
      fixtures[2].activation.last.complete();
      await changes[2];
      await flush();
      expect(api.reads, [a, a, a]);
      for (final c in controllers) {
        expect(c.rows.keys, [a, b]);
        c.select(b);
        api.pending.last.complete(
          geometry(b, c.worldviewManager.currentWorldview),
        );
      }
      await flush();
      expect(api.reads, [a, a, a, b, b, b]);
      for (final c in controllers) {
        expect(c.selectedId, b);
        expect(c.outline?.entityId, b);
        expect(c.outline?.worldview, c.worldviewManager.currentWorldview);
        expect(c.isGeometryLoading, isFalse);
        expect(c.cameraRevision, 1);
      }
    },
  );

  for (final fails in [false, true]) {
    test(
      'activation ${fails ? 'failure' : 'success'} invalidates pending reads and reloads settled root',
      () async {
        final f = Fixture();
        await f.initialize();
        final c = f.controller();
        c.openRoot();
        f.rootPending.last.complete(f.root);
        await flush();
        c.select(a);
        final switchWorldview = f.manager.update(Worldview.usa);
        await flush();
        expect(c.rows, isEmpty);
        expect(c.outline, isNull);
        expect(c.selectedId, isNull);
        expect(f.rootPending.length, 1);
        f.geometryPending[a]!.complete(geometry(a));
        await flush();
        expect(c.outline, isNull);
        if (fails) {
          f.activation.last.completeError(StateError('activation failed'));
          await expectLater(switchWorldview, throwsStateError);
        } else {
          f.activation.last.complete();
          await switchWorldview;
        }
        await flush();
        expect(f.rootPending.length, 2);
        f.rootPending.last.complete({leaf: f.child[leaf]!});
        await flush();
        expect(c.rows.keys, [leaf]);
        expect(c.selectedId, isNull);
        c.select(leaf);
        expect(c.selectedId, leaf);
        expect(f.geometryRequests, [a, leaf]);
        expect(
          f.manager.currentWorldview,
          fails ? Worldview.iso : Worldview.usa,
        );
        c.dispose();
      },
    );
  }

  test(
    'old stats completion after activation cannot publish stale rows',
    () async {
      final f = Fixture();
      await f.initialize();
      final c = f.controller();
      c.openRoot();
      final old = f.rootPending.last;
      final change = f.manager.update(Worldview.usa);
      await flush();
      old.complete(f.root);
      await flush();
      expect(c.rows, isEmpty);
      f.activation.last.complete();
      await change;
      await flush();
      f.rootPending.last.complete({leaf: f.child[leaf]!});
      await flush();
      expect(c.rows.keys, [leaf]);
      c.dispose();
    },
  );
}
