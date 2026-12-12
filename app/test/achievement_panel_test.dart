import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/achievement/achievement_body.dart';
import 'package:memolanes/body/achievement/achievement_panel_layout.dart';
import 'package:memolanes/body/achievement/achievement_region_explorer_controller.dart';
import 'package:memolanes/body/achievement/achievement_region_ranking.dart';
import 'package:memolanes/body/achievement/shared/achievement_common.dart';
import 'package:memolanes/body/achievement/shared/achievement_region_rows.dart';
import 'package:memolanes/common/achievement_stats_store.dart';
import 'package:memolanes/common/app_layout.dart';
import 'package:memolanes/common/app_translation_loader.dart';
import 'package:memolanes/common/component/app_dialog.dart';
import 'package:memolanes/common/component/app_navigation_shell.dart';
import 'package:memolanes/common/component/capsule_style_bar_content.dart';
import 'package:memolanes/common/component/cards/option_card.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/src/rust/api/achievement.dart';
import 'package:memolanes/src/rust/frb_generated.dart';
import 'package:memolanes/theme/app_theme.dart';
import 'package:provider/provider.dart';

import 'support/achievement_region_fixtures.dart';
import 'support/no_location_gps.dart';

const _country = GeoEntityId(field0: 1);
const _province = GeoEntityId(field0: 2);
const _locked = GeoEntityId(field0: 3);
const _header = ValueKey('achievement-panel-header');
const _toggle = ValueKey('achievement-panel-toggle');
const _fade = ValueKey('achievement-top-fade');

class _Api implements RustLibApi {
  @override
  String crateApiAchievementWorldviewId({required Worldview that}) => that.name;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Stats extends AchievementStatsStore {
  _Stats(this.empty);

  final bool empty;

  @override
  AchievementAreaStats get stats =>
      const AchievementAreaStats(totalKm2: 3, groundKm2: 2, flightKm2: 1);

  @override
  List<AchievementCountryStats> get countries => [
    if (!empty)
      AchievementCountryStats(
        entityId: _country,
        entity: regionRow('country.CAN', children: true, iso: 'CAN'),
        visitedKm2: 1,
        totalKm2: 2,
      ),
  ];

  @override
  Future<void> refresh() async {}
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
  bool empty = false,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final manager = regionWorldviewManager();
  await manager.initialize();
  final controller = AchievementRegionExplorerController(
    worldviewManager: manager,
    loadRoot:
        loadRoot ??
        () async => {if (!empty) _country: regionRow('Canada', children: true)},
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
      ChangeNotifierProvider<AchievementStatsStore>(
        create: (_) => _Stats(empty),
      ),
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
  const loader = AppTranslationLoader();
  await tester.runAsync(() async {
    await loader.load('assets/translations', locale);
    await tester.pumpWidget(
      EasyLocalization(
        supportedLocales: [locale],
        startLocale: locale,
        path: 'assets/translations',
        assetLoader: loader,
        saveLocale: false,
        child: Builder(
          builder: (context) => MaterialApp(
            theme: AppTheme.light,
            localizationsDelegates: [
              ...GlobalMaterialLocalizations.delegates,
              ...context.localizationDelegates,
            ],
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            home: shell,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
  });
  await tester.pumpAndSettle();
  return controller;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/shared_preferences'),
          (call) async => call.method == 'getAll' ? <String, Object>{} : null,
        );
    await EasyLocalization.ensureInitialized();
    RustLib.initMock(api: _Api());
  });
  tearDownAll(RustLib.dispose);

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
    expect(find.text('成就'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('成就')).dx -
          tester.getTopLeft(find.byKey(_header)).dx,
      24,
    );
    final cards = find.byType(OptionCard);
    expect(cards, findsNWidgets(3));
    for (final card in tester.widgetList<OptionCard>(cards)) {
      expect(card.embedded, isFalse);
    }
    final titles = ['探索面积', '国家与地区', '更多统计与成就敬请期待'];
    for (var i = 0; i < titles.length; i++) {
      expect(
        find.descendant(of: cards.at(i), matching: find.text(titles[i])),
        findsOneWidget,
      );
      if (i > 0) {
        expect(
          tester.getTopLeft(cards.at(i)).dy -
              tester.getBottomLeft(cards.at(i - 1)).dy,
          closeTo(14, 0.01),
        );
      }
    }
    final flag = find.text('加拿大');
    await tester.ensureVisible(flag);
    await tester.pumpAndSettle();
    final position = tester.getCenter(flag);
    await tester.tap(find.byKey(_toggle));
    await tester.pumpAndSettle();
    expect(find.text('成就'), findsNothing);
    await tester.tap(find.text('展开全部'));
    await tester.pumpAndSettle();
    expect(tester.getCenter(flag), position);
  });

  testWidgets(
    'the top fade follows the first 16 pixels and restores with the overview',
    (tester) async {
      final controller = await _pumpPanel(tester);
      final fade = find.byKey(_fade);
      final area = find.text('Explored Area');
      ScrollPosition position() => Scrollable.of(tester.element(area)).position;
      LinearGradient gradient() {
        final box = tester.widget<DecoratedBox>(fade);
        return (box.decoration as BoxDecoration).gradient! as LinearGradient;
      }

      expect(fade, findsNothing);
      position().jumpTo(8);
      await tester.pumpAndSettle();
      expect(tester.getSize(fade).height, 16);
      expect(
        tester.getTopLeft(fade).dy,
        tester.getBottomLeft(find.byKey(_header)).dy,
      );
      expect(gradient().colors.first.a, .5);
      expect(gradient().colors.last.a, 0);
      position().jumpTo(48);
      await tester.pumpAndSettle();
      expect(gradient().colors.first.a, 1);

      controller.toggleCollapsed();
      await tester.pumpAndSettle();
      controller.toggleCollapsed();
      await tester.pumpAndSettle();
      expect(position().pixels, 48);
      expect(gradient().colors.first.a, 1);
      await tester.dragFrom(tester.getCenter(fade), const Offset(0, 110));
      await tester.pumpAndSettle();
      expect(position().pixels, 0);
      expect(fade, findsNothing);
    },
  );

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
      final sort = find.byType(AchievementRegionSortControl);
      final listTop = tester.getTopLeft(find.byType(AchievementScrollFade)).dy;
      expect(fade, findsNothing);
      expect(
        listTop,
        greaterThan(tester.getBottomLeft(find.byKey(_header)).dy),
      );
      Scrollable.of(tester.element(sort)).position.jumpTo(40);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(fade).dy, listTop);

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
    await tester.tap(find.byKey(_toggle));
    await tester.pumpAndSettle();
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
    final sort = find.byType(AchievementRegionSortControl);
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
    expect(find.text('1'), findsNothing);
    expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);
    expect(tester.getCenter(flags.first).dx, tester.getCenter(flags.last).dx);
    await tester.tap(find.text('解锁率'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<AchievementCountryFlagBadge>(flags.first).countryCode,
      'NZL',
    );
    expect(controller.outline, isNull);
    await tester.tap(find.byIcon(Icons.arrow_back_ios_new));
    await tester.pumpAndSettle();
    expect(controller.showingRegions, isFalse);
  });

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
    expect(tester.widget<OptionCard>(card).children, hasLength(6));
    expect(find.byType(AchievementSkeletonBlock), findsWidgets);
    pending.completeError(StateError('Test load failure'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: card, matching: find.text('Retry')),
      findsOneWidget,
    );
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: card,
        matching: find.text('No countries unlocked yet.'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('one tap focuses the region and opens its subdivisions', (
    tester,
  ) async {
    final controller = await _pumpPanel(tester);
    await tester.ensureVisible(find.text('View all'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('View all'));
    await tester.pumpAndSettle();
    expect(controller.outline, isNull);
    await tester.tap(find.text('Canada'));
    await tester.pumpAndSettle();
    expect(controller.outline?.entityId, _country);
    final countryRevision = controller.cameraRevision;
    expect(find.text('Subdivisions'), findsNothing);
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
    await tester.tap(find.text('Ontario'));
    await tester.pumpAndSettle();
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
      await tester.tap(find.byKey(_toggle));
      await tester.pumpAndSettle();
      expect(controller.collapsed, collapsed);
      if (collapsed) {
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
    expect(find.text('Ontario').hitTestable(), findsWidgets);
    expect(controller.requestBack(), isTrue);
    await tester.pumpAndSettle();
    expect(controller.outline?.entityId, _country);
    expect(find.text('Ontario'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back_ios_new));
    await tester.pumpAndSettle();
    expect(find.text('Countries & Regions'), findsOneWidget);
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
    await tester.tap(find.byKey(_toggle));
    await tester.pumpAndSettle();
    expect(controller.collapsed, isTrue);
    expect(find.byKey(_toggle).hitTestable(), findsOneWidget);
    expect(controller.outline, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('landscape flag tap focuses above the navigation bar', (
    tester,
  ) async {
    final controller = await _pumpPanel(tester, size: const Size(640, 360));
    await tester.ensureVisible(find.text('Canada'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Canada'));
    await tester.pumpAndSettle();
    expect(controller.outline?.entityId, _country);
    expect(controller.parent, _country);
    expect(find.text('Ontario'), findsOneWidget);
    final layout = AppLayoutScope.of(tester.element(find.byKey(_header)));
    final padding = layout.achievementFitPadding(false);
    expect(
      layout.size.height - padding.bottom,
      lessThan(layout.navigationBounds.top),
    );
    await tester.tap(find.byKey(_toggle));
    await tester.pumpAndSettle();
    expect(controller.collapsed, isTrue);
    expect(layout.achievementFitPadding(true).bottom, lessThan(padding.bottom));
    expect(controller.requestBack(), isTrue);
    expect(controller.requestBack(), isTrue);
    await tester.pumpAndSettle();
    expect(controller.outline, isNull);
    expect(controller.showingRegions, isFalse);
  });
}
