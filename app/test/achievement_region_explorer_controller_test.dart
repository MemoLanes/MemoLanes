import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:memolanes/body/achievement/achievement_region_explorer_controller.dart';
import 'package:memolanes/common/achievement_regions.dart';
import 'package:memolanes/src/rust/achievement/region.dart';
import 'package:memolanes/src/rust/api/achievement.dart';

import 'support/achievement_region_fixtures.dart';

const a = GeoEntityId(field0: 1);
const b = GeoEntityId(field0: 2);
const leaf = GeoEntityId(field0: 3);

const row = regionRow;
const geometry = regionGeometryFixture;

Future<void> flush() async {
  await Future<void>.delayed(Duration.zero);
}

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

  AchievementRegionExplorerController controller() {
    final controller = AchievementRegionExplorerController(
      worldviewManager: manager,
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

  test('refresh keeps the selection and updates both levels on back', () async {
    final c = f.controller();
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
    expect(c.sortMode, AchievementRegionSort.coverage);
    expect(c.selectedId, isNull);
    expect(c.outline, isNull);
  });

  test(
    'a refreshed root discards a removed country and late replies',
    () async {
      final c = f.controller();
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

  test('a cached flag tap waits for the list unless superseded', () async {
    final c = f.controller();
    c.refresh();
    c.select(b);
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

  test('a slow parent boundary cannot replace the selected child', () async {
    final c = f.controller();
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
      final c = f.controller();
      c.openRoot();
      f.rootPending.last.complete(f.root);
      await flush();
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
    final c = f.controller();
    c.openRoot();
    f.rootPending.last.complete(f.root);
    await flush();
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
    test('late explorer waits for activation (failure: $fails)', () async {
      final change = f.manager.update(Worldview.usa);
      await flush();
      final c = f.controller();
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

  for (final fails in [false, true]) {
    test(
      'activation ${fails ? 'failure' : 'success'} invalidates pending reads and reloads settled root',
      () async {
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
