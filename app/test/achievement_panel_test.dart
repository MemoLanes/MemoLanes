import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/achievement/achievement_body.dart';
import 'package:memolanes/body/achievement/achievement_panel_layout.dart';
import 'package:memolanes/body/achievement/achievement_region_area_list_page.dart';
import 'package:memolanes/body/achievement/achievement_region_explorer_controller.dart';
import 'package:memolanes/body/achievement/shared/achievement_common.dart';
import 'package:memolanes/common/achievement_regions.dart';
import 'package:memolanes/common/achievement_stats_store.dart';
import 'package:memolanes/common/app_layout.dart';
import 'package:memolanes/common/component/app_dialog.dart';
import 'package:memolanes/common/component/app_navigation_shell.dart';
import 'package:memolanes/common/component/capsule_style_bar_content.dart';
import 'package:memolanes/common/component/cards/empty_state_card.dart';
import 'package:memolanes/common/component/cards/option_card.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/src/rust/api/achievement.dart';
import 'package:memolanes/src/rust/frb_generated.dart';
import 'package:memolanes/theme/app_colors.dart';
import 'package:provider/provider.dart';

import 'support/achievement_region_fixtures.dart';
import 'support/localized_test_app.dart';
import 'support/no_location_gps.dart';

const _country = GeoEntityId(field0: 1);
const _province = GeoEntityId(field0: 2);
const _locked = GeoEntityId(field0: 3);
const _header = ValueKey('achievement-panel-header');
const _toggle = ValueKey('achievement-panel-toggle');
const _fade = ValueKey('achievement-top-fade');
const _bottomFade = ValueKey('achievement-bottom-fade');

class _Api extends Fake implements RustLibApi {
  @override
  String crateApiAchievementWorldviewId({required Worldview that}) => that.name;
}

class _Stats extends AchievementStatsStore {
  @override
  AchievementAreaStats get stats =>
      const AchievementAreaStats(totalKm2: 3, groundKm2: 2, flightKm2: 1);

  @override
  Future<void> refreshAreaStats() async {}
}

class _Gps extends NoLocationGps {
  @override
  Stream<void> get journeyFinalized => const Stream.empty();
}

Future<AchievementRegionExplorerController> _pumpPanel(
  WidgetTester tester, {
  Size size = const Size(390, 780),
  Locale locale = const Locale('en', 'US'),
  VoidCallback? onMapTap,
  Future<RegionRows> Function()? loadRoot,
  RegionRows? subdivisions,
  RegionRows? initialCountries,
  bool empty = false,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final manager = regionWorldviewManager();
  await manager.initialize();
  final controller = AchievementRegionExplorerController(
    worldviewManager: manager,
    initialCountries: initialCountries,
    loadGroundMap: () async => FakeGroundMap(),
    loadRoot:
        loadRoot ??
        () async => {
          if (!empty)
            _country: regionRow('country.CAN', children: true, iso: 'CAN'),
        },
    loadChildren: (id) async =>
        subdivisions ??
        {
          _province: regionRow('Ontario'),
          _locked: regionRow('Quebec', area: 0),
        },
    loadGeometry: (id) async => regionGeometryFixture(id),
  );
  addTearDown(controller.dispose);
  final shell = MultiProvider(
    providers: [
      ChangeNotifierProvider<GpsManager>(create: (_) => _Gps()),
      ChangeNotifierProvider<AchievementStatsStore>(create: (_) => _Stats()),
    ],
    child: AppNavigationShell(
      navigationBuilder: (_, {required axis}) => const SizedBox(),
      bodyBuilder: ({required topSafeArea, required bottomSafeArea}) => Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(behavior: HitTestBehavior.opaque, onTap: onMapTap),
          ListenableBuilder(
            listenable: controller,
            builder: (_, _) => AchievementBody(controller: controller),
          ),
        ],
      ),
    ),
  );
  await pumpLocalizedApp(tester, shell, locale: locale);
  await tester.pumpAndSettle();
  return controller;
}

extension on WidgetTester {
  Future<void> tapAndSettle(Finder finder) async {
    await tap(finder);
    await pumpAndSettle();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await initializeTestLocalization();
    RustLib.initMock(api: _Api());
  });
  tearDownAll(RustLib.dispose);
  final sort = find.byType(SegmentedButton<AchievementRegionSort>);

  testWidgets('the panel opens without moving the map and drags both ways', (
    tester,
  ) async {
    var mapTaps = 0;
    final controller = await _pumpPanel(tester, onMapTap: () => mapTaps++);
    expect(controller.collapsed, isFalse);
    expect(controller.selectedId, isNull);
    expect(controller.cameraRevision, 0);
    final header = find.byKey(_header);
    final expandedCenter = tester.getCenter(header);
    await tester.drag(header, const Offset(0, 120));
    await tester.pumpAndSettle();
    expect(controller.collapsed, isTrue);
    expect(find.text('Expand all'), findsOneWidget);
    expect(find.text('Achievements'), findsNothing);
    expect(tester.getSize(header).width, lessThanOrEqualTo(120));
    expect(tester.getSize(header).height, lessThanOrEqualTo(44));
    expect(tester.getCenter(header).dx, expandedCenter.dx);
    expect(tester.getCenter(header).dy, greaterThan(expandedCenter.dy));
    await tester.tapAt(expandedCenter);
    await tester.tapAt(tester.getCenter(header) + const Offset(90, 0));
    expect(mapTaps, 2);
    await tester.drag(header, const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(controller.collapsed, isFalse);
    expect(tester.getCenter(header), expandedCenter);
    expect(controller.cameraRevision, 0);
  });

  testWidgets('the panel reverses smoothly without resizing the list', (
    tester,
  ) async {
    final controller = await _pumpPanel(tester);
    final surface = find.byType(AppDialogSurface);
    final expanded = tester.getRect(surface);
    final list = find.byType(RawScrollbar);
    final listSize = tester.getSize(list);
    await tester.tap(find.byKey(_toggle));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final halfway = tester.getRect(surface);
    expect(halfway.bottomCenter, offsetMoreOrLessEquals(expanded.bottomCenter));
    expect(halfway.height, inExclusiveRange(44, expanded.height));
    expect(halfway.width, inExclusiveRange(116, expanded.width));
    expect(tester.getSize(list), listSize);

    expect(controller.requestBack(), isTrue);
    await tester.pump();
    expect(tester.getRect(surface), halfway);
    await tester.pumpAndSettle();
    expect(tester.getRect(surface), expanded);
    expect(tester.getSize(list), listSize);
    expect(controller.cameraRevision, 0);
  });

  testWidgets('reduced motion switches directly between panel sizes', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final controller = await _pumpPanel(tester);
    controller.toggleCollapsed();
    await tester.pump();
    expect(find.text('Expand all'), findsOneWidget);
    expect(find.text('Achievements'), findsNothing);
    controller.toggleCollapsed();
    await tester.pump();
    expect(find.text('Achievements'), findsOneWidget);
    expect(find.text('Expand all'), findsNothing);
  });

  testWidgets('overview keeps the main cards in order and restores scrolling', (
    tester,
  ) async {
    await _pumpPanel(tester, locale: const Locale('zh', 'CN'));
    final cards = find.byType(OptionCard);
    final titles = ['探索面积', '国家与地区', '更多统计与成就敬请期待'];
    for (var i = 0; i < titles.length; i++) {
      expect(
        find.descendant(of: cards.at(i), matching: find.text(titles[i])),
        findsOneWidget,
      );
    }
    final flag = find.text('加拿大');
    await tester.ensureVisible(flag);
    await tester.pumpAndSettle();
    final position = tester.getCenter(flag);
    await tester.tapAndSettle(find.byKey(_toggle));
    expect(find.text('成就'), findsNothing);
    await tester.tapAndSettle(find.text('展开全部'));
    expect(tester.getCenter(flag), position);
  });

  testWidgets('scroll fades follow the visible edges and survive reopening', (
    tester,
  ) async {
    final controller = await _pumpPanel(tester);
    final top = find.byKey(_fade);
    final bottom = find.byKey(_bottomFade);
    final area = find.text('Explored Area');
    ScrollPosition position() => Scrollable.of(tester.element(area)).position;

    expect(top, findsNothing);
    expect(bottom, findsOneWidget);
    position().jumpTo(48);
    await tester.pumpAndSettle();
    controller.toggleCollapsed();
    await tester.pumpAndSettle();
    controller.toggleCollapsed();
    await tester.pumpAndSettle();
    expect(position().pixels, 48);
    expect(top, findsOneWidget);

    // A gesture starting on the fade should still reach the list.
    await tester.dragFrom(tester.getCenter(top), const Offset(0, 110));
    await tester.pumpAndSettle();
    expect(top, findsNothing);
    position().jumpTo(position().maxScrollExtent);
    await tester.pumpAndSettle();
    expect(bottom, findsNothing);
    controller.showCountryRanking();
    await tester.pumpAndSettle();
    expect(top, findsNothing);
    expect(bottom, findsNothing);
  });

  testWidgets(
    'region lists fade below the fixed summary and reset on navigation',
    (tester) async {
      final controller = await _pumpPanel(
        tester,
        subdivisions: {
          for (var i = 1; i <= 10; i++)
            GeoEntityId(field0: i + 10): regionRow('Province $i'),
        },
      );
      controller.showCountryRanking();
      await tester.pumpAndSettle();
      controller.select(_country);
      await tester.pumpAndSettle();
      final fade = find.byKey(_fade);
      final listTop = tester.getTopLeft(find.byType(AchievementScrollFade)).dy;
      expect(fade, findsNothing);
      expect(find.byKey(_bottomFade), findsOneWidget);
      expect(
        listTop,
        greaterThan(tester.getBottomLeft(find.byKey(_header)).dy),
      );
      Scrollable.of(tester.element(sort)).position.jumpTo(40);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(fade).dy, listTop);

      await tester.tapAndSettle(find.text('Province 2'));
      expect(sort, findsNothing);
      controller.requestBack();
      await tester.pumpAndSettle();
      expect(Scrollable.of(tester.element(sort)).position.pixels, 40);

      controller.requestBack();
      await tester.pumpAndSettle();
      expect(fade, findsNothing);
      controller.select(_country);
      await tester.pumpAndSettle();
      expect(Scrollable.of(tester.element(sort)).position.pixels, 40);
      expect(tester.getTopLeft(fade).dy, listTop);
    },
  );

  testWidgets('the right scrollbar scrolls the overview below its header', (
    tester,
  ) async {
    final controller = await _pumpPanel(tester);
    final bar = find.byType(RawScrollbar);
    final scrollbar = tester.widget<RawScrollbar>(bar);
    expect(scrollbar.scrollbarOrientation, ScrollbarOrientation.right);
    expect(scrollbar.thumbVisibility, isTrue);
    expect(scrollbar.trackVisibility, isTrue);
    final direction = Directionality.of(tester.element(bar));
    final inset = scrollbar.padding!.resolve(direction).right;
    final thickness = scrollbar.thickness!;
    expect(inset, greaterThanOrEqualTo(6));
    final trackLeft = tester.getTopRight(bar).dx - inset - thickness;
    final contentRight = tester.getTopRight(find.byType(OptionCard).first).dx;
    expect(trackLeft - contentRight, greaterThanOrEqualTo(5));
    final header = find.byKey(_header);
    final headerPosition = tester.getCenter(header);
    final area = find.text('Explored Area');
    final initialTop = tester.getTopLeft(area).dy;

    // Drag the thumb down. A content drag in this direction would stay at zero.
    await tester.dragFrom(
      tester.getTopRight(bar) + Offset(-inset - thickness / 2, 36),
      const Offset(0, 90),
    );
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(area).dy, lessThan(initialTop));
    expect(tester.getCenter(header), headerPosition);
    expect(controller.cameraRevision, 0);
    await tester.tapAndSettle(find.byKey(_toggle));
    expect(bar, findsNothing);
  });

  testWidgets('country rows share a bordered card below the sort control', (
    tester,
  ) async {
    final controller = await _pumpPanel(
      tester,
      size: const Size(320, 480),
      locale: const Locale('zh', 'CN'),
      loadRoot: () async => {
        _country: regionRow(
          'country.CAN',
          children: true,
          iso: 'CAN',
          area: 12345670000,
          total: 98765430000,
        ),
        const GeoEntityId(field0: 4): regionRow(
          'country.NZL',
          iso: 'NZL',
          area: 5,
          total: 5,
        ),
      },
    );
    controller.showCountryRanking();
    await tester.pumpAndSettle();
    final card = find.byType(OptionCard);
    final flags = find.byType(AchievementCountryFlagBadge);
    expect(find.byType(CapsuleBarContent), findsOneWidget);
    expect(find.text('国家与地区'), findsOneWidget);
    expect(card, findsOneWidget);
    final options = tester.widget<OptionCard>(card);
    expect(options.embedded, isFalse);
    expect(options.separators, isTrue);
    expect(options.children, hasLength(2));
    expect(tester.getTopLeft(card).dy - tester.getBottomLeft(sort).dy, 12);
    expect(tester.getTopLeft(card).dx, tester.getTopLeft(sort).dx);
    expect(tester.getSize(card).width, tester.getSize(sort).width);
    expect(find.descendant(of: card, matching: flags), findsNWidgets(2));
    expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);
    expect(tester.getCenter(flags.first).dx, tester.getCenter(flags.last).dx);
    expect(find.byType(AchievementProgressLine), findsNothing);
    final area = tester.getRect(find.text('12345.67'));
    final rate = tester.getRect(find.text('12.500%'));
    expect(rate.left, greaterThan(tester.getTopRight(find.text('km²')).dx));
    expect(rate.center.dy, inInclusiveRange(area.top, area.bottom));
    await tester.tapAndSettle(find.text('解锁率'));
    expect(
      tester.widget<AchievementCountryFlagBadge>(flags.first).countryCode,
      'NZL',
    );
    expect(controller.outline, isNull);
    await tester.tapAndSettle(find.byIcon(Icons.arrow_back_ios_new));
    expect(controller.showingRegions, isFalse);
  });

  testWidgets('locked subdivisions are distinct from unavailable statistics', (
    tester,
  ) async {
    final controller = await _pumpPanel(
      tester,
      subdivisions: {_locked: regionRow('Quebec', area: 0)},
    );
    controller.select(_country);
    await tester.pumpAndSettle();
    expect(find.text('No subdivisions unlocked yet.'), findsOneWidget);
    expect(find.text('Quebec'), findsNothing);
  });

  testWidgets('leaf regions report unavailable subdivision statistics', (
    tester,
  ) async {
    const uk = GeoEntityId(field0: 4);
    const ningbo = GeoEntityId(field0: 5);
    final controller = await _pumpPanel(
      tester,
      loadRoot: () async => {
        uk: regionRow('United Kingdom'),
        _country: regionRow('China', children: true),
      },
      subdivisions: {
        _province: regionRow('Hangzhou'),
        ningbo: regionRow('Ningbo'),
      },
    );
    controller.showCountryRanking();
    await tester.pumpAndSettle();
    Future<void> checkLeaf(String name, String sibling) async {
      expect(find.text(sibling), findsOneWidget);
      final listWidth = tester.getSize(find.byType(OptionCard)).width;
      await tester.tapAndSettle(find.text(name));
      expect(find.text(name), findsOneWidget);
      expect(find.text(sibling), findsNothing);
      expect(sort, findsNothing);
      expect(find.text(' / 20.00 m²'), findsOneWidget);
      const message =
          'Subdivision statistics are not yet available for this region.';
      final card = tester.getRect(find.widgetWithText(EmptyStateCard, message));
      final viewport = tester.getRect(find.byType(AchievementRegionList));
      expect(card.width, listWidth);
      expect(card.height, greaterThan(viewport.height / 2));
      expect(viewport.bottom - card.bottom, closeTo(24, .01));
      expect(find.byKey(_bottomFade), findsNothing);
      expect(
        tester.getCenter(find.byIcon(Icons.map_outlined)).dy,
        lessThan(card.center.dy),
      );
      expect(
        tester.getCenter(find.text(message)).dy,
        greaterThan(card.center.dy),
      );
      expect(find.text(message).hitTestable(), findsOneWidget);
      await tester.tapAndSettle(find.byIcon(Icons.arrow_back_ios_new));
      expect(find.text(message), findsNothing);
      expect(find.text(sibling), findsOneWidget);
      expect(sort, findsOneWidget);
    }

    await checkLeaf('United Kingdom', 'China');
    await tester.tapAndSettle(find.text('China'));
    await checkLeaf('Hangzhou', 'Ningbo');
  });

  testWidgets('English region totals use K and M before the area unit', (
    tester,
  ) async {
    final controller = await _pumpPanel(
      tester,
      loadRoot: () async => {
        _country: regionRow(
          'country.CHN',
          children: true,
          area: 25000000,
          total: 9600000000000,
        ),
      },
      subdivisions: {_province: regionRow('Province', total: 250000000000)},
    );
    controller.select(_country);
    await tester.pumpAndSettle();
    expect(find.text('25.00 km²'), findsOneWidget);
    expect(find.text(' / 9.6M km²'), findsOneWidget);

    controller.select(_province);
    await tester.pumpAndSettle();
    expect(find.text(' / 250K km²'), findsOneWidget);
  });

  testWidgets(
    'region details keep the back button above the left-aligned summary',
    (tester) async {
      final controller = await _pumpPanel(
        tester,
        size: const Size(320, 480),
        locale: const Locale('zh', 'CN'),
        loadRoot: () async => {
          _country: regionRow(
            'country.CAN',
            children: true,
            area: 25000000,
            total: 250000000000,
          ),
        },
      );
      controller.select(_country);
      await tester.pumpAndSettle();
      void checkHeader(Finder name) {
        final bar = tester.widget<CapsuleBarContent>(
          find.byType(CapsuleBarContent),
        );
        expect(bar.title, isNull);
        expect(bar.showTitleBackground, isFalse);
        final header = tester.getRect(find.byKey(_header));
        final back = tester.getCenter(find.byIcon(Icons.arrow_back_ios_new));
        final toggle = tester.getCenter(find.byKey(_toggle));
        expect(back.dx - header.left, lessThan(48));
        expect(header.right - toggle.dx, lessThan(48));
        expect(back.dy, toggle.dy);
        expect(
          tester.getTopLeft(name).dy - header.bottom,
          greaterThanOrEqualTo(8),
        );
        expect(tester.getTopLeft(name).dx, header.left + 24);
      }

      expect(find.byType(AchievementProgressLine), findsNothing);
      final name = find.text('加拿大');
      checkHeader(name);
      final visited = find.text('25.00 km²');
      final total = find.text(' / 25.00 万 km²');
      final rate = find.text('0.010%');
      final left = tester.getTopLeft(name).dx;
      expect(tester.getTopLeft(visited).dx, left);
      expect(tester.getTopLeft(rate).dx, left);
      expect(rate.hitTestable(), findsOneWidget);
      expect(
        tester.getBottomLeft(name).dy,
        lessThan(tester.getTopLeft(visited).dy),
      );
      expect(
        tester.getTopLeft(total).dx,
        greaterThanOrEqualTo(tester.getTopRight(visited).dx),
      );
      expect(
        tester.getBottomLeft(visited).dy,
        lessThan(tester.getTopLeft(rate).dy),
      );

      final colors = tester.element(name).appColors;
      final primary = tester.widget<Text>(visited).style!;
      expect(primary.color, colors.deepGreen);
      expect(
        primary.fontWeight!.value,
        greaterThanOrEqualTo(FontWeight.w700.value),
      );
      for (final field in [total, rate]) {
        final secondary = tester.widget<Text>(field).style!;
        expect(secondary.color, colors.mutedInkColor);
        expect(secondary.fontSize, lessThan(primary.fontSize!));
      }

      controller.select(_province);
      await tester.pumpAndSettle();
      checkHeader(find.text('Ontario'));
      expect(find.text('10.00 m²'), findsOneWidget);
      expect(find.text(' / 20.00 m²'), findsOneWidget);
      expect(find.text('暂不支持该地区的下辖地区统计。').hitTestable(), findsOneWidget);
      await tester.tapAndSettle(find.byIcon(Icons.arrow_back_ios_new));
      expect(name, findsOneWidget);
      expect(rate, findsOneWidget);
    },
  );

  testWidgets('loading, error and empty country lists use the same card', (
    tester,
  ) async {
    final pending = Completer<RegionRows>();
    final controller = await _pumpPanel(
      tester,
      size: const Size(320, 480),
      loadRoot: () async {
        if (!pending.isCompleted) return pending.future;
        return {};
      },
    );
    controller.showCountryRanking();
    await tester.pumpAndSettle();
    final card = find.byType(OptionCard);
    expect(find.byType(AchievementSkeletonBlock), findsWidgets);
    pending.completeError(StateError('Test load failure'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: card, matching: find.text('Retry')),
      findsOneWidget,
    );
    await tester.tapAndSettle(find.text('Retry'));
    expect(
      find.descendant(
        of: card,
        matching: find.text('No countries unlocked yet.'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('a cached flag opens before refresh and closes if removed', (
    tester,
  ) async {
    final refresh = Completer<RegionRows>();
    final controller = await _pumpPanel(
      tester,
      initialCountries: {
        _country: regionRow('country.CAN', children: true, iso: 'CAN'),
      },
      loadRoot: () => refresh.future,
    );
    final flag = find.text('Canada');
    await tester.ensureVisible(flag);
    await tester.pumpAndSettle();
    await tester.tapAndSettle(flag);
    expect(find.text('Ontario'), findsOneWidget);
    expect(controller.outline?.entityId, _country);

    refresh.complete({});
    await tester.pumpAndSettle();
    expect(controller.showingRegions, isFalse);
    expect(controller.outline, isNull);
    expect(flag, findsNothing);
    expect(find.text('No countries unlocked yet.'), findsOneWidget);
    expect(find.text('Achievements'), findsOneWidget);
  });

  testWidgets('one tap focuses the region and opens its subdivisions', (
    tester,
  ) async {
    final controller = await _pumpPanel(tester);
    await tester.ensureVisible(find.text('View all'));
    await tester.pumpAndSettle();
    await tester.tapAndSettle(find.text('View all'));
    expect(controller.outline, isNull);
    await tester.tapAndSettle(find.text('Canada'));
    expect(controller.outline?.entityId, _country);
    final countryRevision = controller.cameraRevision;
    expect(controller.parent, _country);
    expect(countryRevision, 1);
    expect(find.text('Quebec'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(OptionCard),
        matching: find.text('Ontario'),
      ),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
    await tester.tapAndSettle(find.text('Ontario'));
    final province = controller.outline;
    expect(province?.entityId, _province);
    expect(controller.cameraRevision, greaterThan(countryRevision));

    final header = find.byKey(_header);
    final layout = AppLayoutScope.of(tester.element(header));
    final expandedPadding = layout.achievementFitPadding(false);
    final collapsedPadding = layout.achievementFitPadding(true);
    expect(collapsedPadding.bottom, lessThan(expandedPadding.bottom));
    for (final collapsed in [true, false]) {
      final revision = controller.cameraRevision;
      await tester.tapAndSettle(find.byKey(_toggle));
      expect(controller.collapsed, collapsed);
      expect(controller.canTakeScreenshot, collapsed);
      if (collapsed) {
        expect(
          controller.selectedEntity?.displayName(controller.worldviewId),
          'Ontario',
        );
        expect(find.text('Expand all'), findsOneWidget);
        expect(find.text('Ontario'), findsNothing);
      }
      expect(controller.outline, same(province));
      expect(controller.cameraRevision, greaterThan(revision));
      final padding = collapsed ? collapsedPadding : expandedPadding;
      expect(
        layout.size.height - padding.bottom,
        lessThanOrEqualTo(tester.getTopLeft(header).dy),
      );
    }
    expect(find.text('Ontario').hitTestable(), findsOneWidget);
    expect(controller.requestBack(), isTrue);
    await tester.pumpAndSettle();
    expect(controller.outline?.entityId, _country);
    expect(find.text('Ontario'), findsOneWidget);
    final beforeBack = controller.cameraRevision;
    await tester.tapAndSettle(find.byIcon(Icons.arrow_back_ios_new));
    expect(find.text('Countries & Regions'), findsOneWidget);
    expect(controller.cameraRevision, beforeBack);
    expect(controller.outline, isNull);
    expect(controller.parent, isNull);
  });

  testWidgets('empty achievements can still collapse on a small screen', (
    tester,
  ) async {
    final controller = await _pumpPanel(
      tester,
      size: const Size(320, 480),
      empty: true,
    );
    expect(find.text('No countries unlocked yet.'), findsOneWidget);
    await tester.tapAndSettle(find.byKey(_toggle));
    expect(controller.collapsed, isTrue);
    expect(find.byKey(_toggle).hitTestable(), findsOneWidget);
    expect(controller.canTakeScreenshot, isFalse);
    expect(controller.outline, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('landscape flag tap focuses above the navigation bar', (
    tester,
  ) async {
    final controller = await _pumpPanel(tester, size: const Size(640, 360));
    await tester.ensureVisible(find.text('Canada'));
    await tester.pumpAndSettle();
    await tester.tapAndSettle(find.text('Canada'));
    expect(controller.outline?.entityId, _country);
    expect(controller.parent, _country);
    expect(find.text('Ontario'), findsOneWidget);
    expect(find.text('50.000%').first.hitTestable(), findsOneWidget);
    final back = find.byIcon(Icons.arrow_back_ios_new);
    final backPosition = tester.getCenter(back);
    await tester.ensureVisible(find.text('Ontario'));
    await tester.pumpAndSettle();
    expect(tester.getCenter(back), backPosition);
    await tester.tapAndSettle(find.text('Ontario'));
    expect(controller.selectedId, _province);
    expect(find.text('Ontario').hitTestable(), findsOneWidget);
    await tester.tapAndSettle(back);
    expect(controller.selectedId, _country);
    final layout = AppLayoutScope.of(tester.element(find.byKey(_header)));
    final padding = layout.achievementFitPadding(false);
    expect(
      layout.size.height - padding.bottom,
      lessThan(layout.navigationBounds.top),
    );
    await tester.tapAndSettle(find.byKey(_toggle));
    expect(controller.collapsed, isTrue);
    expect(layout.achievementFitPadding(true).bottom, lessThan(padding.bottom));
    expect(controller.requestBack(), isTrue);
    expect(controller.requestBack(), isTrue);
    await tester.pumpAndSettle();
    expect(controller.outline, isNull);
    expect(controller.showingRegions, isFalse);
  });
}
