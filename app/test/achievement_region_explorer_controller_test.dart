import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:memolanes/body/achievement/achievement_region_explorer_controller.dart';
import 'package:memolanes/common/achievement_regions.dart';
import 'package:memolanes/src/rust/achievement/region.dart';
import 'package:memolanes/src/rust/api/achievement.dart';
import 'package:memolanes/src/rust/api/api.dart' show MapRendererProxy;

import 'support/achievement_region_fixtures.dart';

const a = GeoEntityId(field0: 1);
const b = GeoEntityId(field0: 2);
const leaf = GeoEntityId(field0: 3);

const row = regionRow;
const geometry = regionGeometryFixture;

Future<void> flush() => Future<void>.delayed(Duration.zero);

class _Fixture {
  final root = <GeoEntityId, RegionEntity>{
    a: row('A'),
    b: row('B', children: true),
  };
  final child = <GeoEntityId, RegionEntity>{leaf: row('Leaf')};
  final geometryRequests = <GeoEntityId>[];
  final geometryPending = <GeoEntityId, Completer<RegionGeometry?>>{};
  final rootPending = <Completer<RegionRows>>[];
  final childPending = <Completer<RegionRows>>[];
  final activation = <Completer<void>>[];
  late final manager = regionWorldviewManager(
    activate: (_) {
      final pending = Completer<void>();
      activation.add(pending);
      return pending.future;
    },
  );

  AchievementRegionExplorerController controller({
    RegionRows? initialCountries,
  }) {
    final controller = AchievementRegionExplorerController(
      worldviewManager: manager,
      initialCountries: initialCountries,
      loadGroundMap: () async => FakeGroundMap(),
      loadRoot: () {
        final pending = Completer<RegionRows>();
        rootPending.add(pending);
        return pending.future;
      },
      loadChildren: (id) {
        expect(id, b);
        final pending = Completer<RegionRows>();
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
    addTearDown(controller.dispose);
    return controller;
  }

  Future<AchievementRegionExplorerController> loadedController() async {
    final c = controller()..refresh();
    rootPending.single.complete(root);
    await flush();
    return c;
  }

  Future<void> initialize() async {
    final init = manager.initialize();
    await flush();
    activation.last.complete();
    await init;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Fixture f;
  setUp(() async {
    f = _Fixture();
    await f.initialize();
  });

  test('a late initial map cannot hide a newly finalized journey', () async {
    final first = Completer<MapRendererProxy>();
    final latest = FakeGroundMap();
    final loads = [first.future, Future<MapRendererProxy>.value(latest)];
    final controller = AchievementRegionExplorerController(
      worldviewManager: f.manager,
      loadRoot: () async => f.root,
      loadGroundMap: () => loads.removeAt(0),
    );
    addTearDown(controller.dispose);
    controller.refresh();
    controller.refresh();
    await flush();
    expect(controller.groundMap, same(latest));
    first.complete(FakeGroundMap());
    await flush();
    expect(controller.groundMap, same(latest));
  });

  test('refresh keeps the selection and updates both levels on back', () async {
    final c = await f.loadedController();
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
    c.select(leaf);
    expect(c.cameraRevision, revision);
    expect(f.childPending, hasLength(1));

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
    expect(c.countries!.keys, [a, b]);
    expect(c.sortMode, AchievementRegionSort.coverage);
    expect(c.selectedId, isNull);
    expect(c.outline, isNull);
  });

  test(
    'a refreshed root discards a removed country and late replies',
    () async {
      final c = await f.loadedController();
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
    'cached selection survives a failed refresh and follows new stats',
    () async {
      final c = f.controller(initialCountries: f.root)..refresh();
      c.select(a);
      expect(c.selectedEntity, same(f.root[a]));
      expect(f.geometryRequests, [a]);
      f.geometryPending[a]!.complete(geometry(a));
      f.rootPending.single.completeError(StateError('refresh failed'));
      await flush();
      expect(c.selectedId, a);
      expect(c.outline?.entityId, a);
      c.refresh();
      final updated = row('A', area: 15);
      f.rootPending.last.complete({a: updated});
      await flush();
      expect(c.selectedEntity, same(updated));
      expect(f.geometryRequests, [a]);
    },
  );

  test('back cancels a pending fit after sorting and retry', () async {
    final c = f.controller();
    c.openRoot();
    c.showCountryRanking();
    c.changeSort(AchievementRegionSort.coverage);
    f.rootPending.last.completeError(StateError('root failed'));
    await flush();
    c.retryList();
    f.rootPending.last.complete({
      a: row('A', area: 20, total: 200),
      b: row('B', area: 10, total: 10),
    });
    await flush();
    expect(c.rows.keys, [b, a]);
    c.changeSort(AchievementRegionSort.area);
    expect(c.rows.keys, [a, b]);
    expect(c.selectedId, isNull);
    expect(f.geometryRequests, isEmpty);
    c.select(b);
    c.requestBack();
    f.geometryPending[b]!.complete(geometry(b));
    await flush();
    expect(c.selectedId, isNull);
    expect(c.outline, isNull);
    expect(c.cameraRevision, 0);
  });

  test('stale load errors are logged without changing the selection', () async {
    final records = <LogRecord>[];
    final subscription = Logger.root.onRecord.listen(records.add);
    addTearDown(subscription.cancel);
    final c = await f.loadedController();
    c.select(b);
    c.requestBack();
    c.select(a);
    final stack = StackTrace.current;
    f.childPending.single.completeError(StateError('children failed'), stack);
    f.geometryPending[b]!.completeError(StateError('boundary failed'), stack);
    await flush();

    expect(c.selectedId, a);
    expect(c.listError, isNull);
    expect(c.geometryError, isNull);
    for (final failure in ['children failed', 'boundary failed']) {
      final record = records.singleWhere((r) => r.message.contains(failure));
      expect(record.message, contains(b.field0.toString()));
      expect(record.stackTrace, same(stack));
    }
  });

  test('a slow parent boundary cannot replace the selected child', () async {
    final c = await f.loadedController();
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

  test('returning to the same region rejects its earlier boundary', () async {
    final c = await f.loadedController();
    c.select(b);
    final first = f.geometryPending[b]!;
    f.childPending.single.complete(f.child);
    await flush();
    c.select(leaf);
    c.requestBack();
    first.complete(geometry(b));
    await flush();
    expect(c.isGeometryLoading, isTrue);
    expect(c.outline, isNull);
    expect(c.cameraRevision, 0);
    f.geometryPending[b]!.complete(geometry(b));
    await flush();
    expect(c.outline?.entityId, b);
    expect(c.cameraRevision, 1);
  });

  test('back through three levels ignores a late city boundary', () async {
    const province = GeoEntityId(field0: 4);
    final city = Completer<RegionGeometry?>();
    final controller = AchievementRegionExplorerController(
      worldviewManager: f.manager,
      loadRoot: () async => f.root,
      loadChildren: (id) async =>
          id == b ? {province: row('Province', children: true)} : f.child,
      loadGeometry: (id) async => id == leaf ? await city.future : geometry(id),
    );
    addTearDown(controller.dispose);
    controller.openRoot();
    await flush();
    controller.select(b);
    await flush();
    controller.select(province);
    await flush();
    controller.select(leaf);
    controller.requestBack();
    expect(controller.outline?.entityId, province);
    controller.requestBack();
    city.complete(geometry(leaf));
    await flush();
    expect(controller.outline?.entityId, b);
    expect(controller.rows.keys, [province]);
    controller.requestBack();
    expect(controller.showingRegions, isFalse);
  });

  test(
    'missing or failed geometry keeps rows and lets current selection retry',
    () async {
      final c = await f.loadedController();
      c.select(a);
      f.geometryPending[a]!.complete(null);
      await flush();
      expect(c.outline, isNull);
      expect(c.rows.keys, [a, b]);
      c.requestBack();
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
    },
  );

  test('a new selection waits for display repair and keeps the rows', () async {
    final c = await f.loadedController();
    c.select(a);
    f.geometryPending[a]!.completeError(StateError('unreadable'));
    await flush();
    c.retrySelectedGeometry();
    c.requestBack();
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
    Future<void> finishActivation(Future<void> change) async {
      if (fails) {
        f.activation.last.completeError(StateError('activation failed'));
        await expectLater(change, throwsStateError);
      } else {
        f.activation.last.complete();
        await change;
      }
    }

    test('late explorer waits for activation (failure: $fails)', () async {
      final change = f.manager.update(Worldview.usa);
      await flush();
      final c = f.controller();
      c.openRoot();
      expect(f.rootPending, isEmpty);
      await finishActivation(change);
      expect(f.rootPending, hasLength(1));
    });

    test(
      'activation ${fails ? 'failure' : 'success'} invalidates pending reads and reloads settled root',
      () async {
        final c = await f.loadedController();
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
        await finishActivation(switchWorldview);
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
      },
    );
  }

  test(
    'old stats completion after activation cannot publish stale rows',
    () async {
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
    },
  );
}
