import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/achievement/achievement_body.dart';
import 'package:memolanes/body/achievement/achievement_region_explorer_controller.dart';
import 'package:memolanes/body/achievement/shared/achievement_common.dart';
import 'package:memolanes/common/achievement_regions.dart';
import 'package:memolanes/common/achievement_stats_store.dart';
import 'package:memolanes/common/app_layout.dart';
import 'package:memolanes/common/component/app_dialog.dart';
import 'package:memolanes/common/component/app_navigation_shell.dart';
import 'package:memolanes/common/component/cards/empty_state_card.dart';
import 'package:memolanes/common/component/scroll_views/scrollbar.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/constants/style_constants.dart';
import 'package:memolanes/src/rust/api/achievement.dart';
import 'package:memolanes/src/rust/frb_generated.dart';
import 'package:provider/provider.dart';

import 'support/achievement_region_fixtures.dart';
import 'support/localized_test_app.dart';
import 'support/no_location_gps.dart';
import 'support/scrollbar.dart';

const _country = GeoEntityId(field0: 1);
const _province = GeoEntityId(field0: 2);
const _locked = GeoEntityId(field0: 3);
const _header = ValueKey('map-panel-header');
const _toggle = ValueKey('map-panel-toggle');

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

Future<void> _expectScrollFades(
  WidgetTester tester, {
  Finder? fade,
  bool top = false,
  bool bottom = false,
}) async {
  // Apply the panel's mask to a solid strip so list padding and text don't
  // affect the alpha samples.
  final mask = tester.renderObject<RenderShaderMask>(
    fade ?? find.byType(MlScrollFade),
  );
  const bounds = Rect.fromLTWH(0, 0, 1, 64);
  ui.Shader? shader;
  ui.Picture? picture;
  ui.Image? image;
  try {
    shader = mask.shaderCallback(bounds);
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..drawRect(bounds, Paint())
      ..drawRect(
        bounds,
        Paint()
          ..shader = shader
          ..blendMode = mask.blendMode,
      );
    picture = recorder.endRecording();
    final renderedImage = picture.toImageSync(1, 64);
    image = renderedImage;
    final bytes = (await tester.runAsync(() => renderedImage.toByteData()))!;
    int alpha(int y) => bytes.getUint8(4 * y + 3);
    expect(alpha(0) < 255, top, reason: 'top fade');
    expect(alpha(32), 255);
    expect(alpha(63) < 255, bottom, reason: 'bottom fade');
  } finally {
    image?.dispose();
    picture?.dispose();
    shader?.dispose();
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
    expect(
      tester.getSemantics(find.text('Expand all')),
      isSemantics(isButton: true, hasTapAction: true),
    );
    expect(find.text('Achievements'), findsNothing);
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

  testWidgets('keyboard reopens the card without activating hidden regions', (
    tester,
  ) async {
    final controller = await _pumpPanel(tester);
    controller.select(_country);
    await tester.pumpAndSettle();
    final row = Focus.of(tester.element(find.text('Ontario')));
    row.requestFocus();
    await tester.pumpAndSettle();
    expect(row.hasPrimaryFocus, isTrue);

    await tester.tapAndSettle(find.byKey(_toggle));
    expect(row.hasFocus, isFalse);
    expect(row.canRequestFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(find.text('Expand all'))).hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(controller.collapsed, isFalse);
    expect(controller.selectedId, _country);

    row.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(controller.selectedId, _province);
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

  testWidgets('scroll fades follow the visible edges and survive reopening', (
    tester,
  ) async {
    final controller = await _pumpPanel(tester);
    final fade = find.byType(MlScrollFade);
    final area = find.text('Explored Area');
    ScrollPosition position() => Scrollable.of(tester.element(area)).position;

    await _expectScrollFades(tester, bottom: true);
    position().jumpTo(48);
    await tester.pumpAndSettle();
    controller.toggleCollapsed();
    await tester.pumpAndSettle();
    controller.toggleCollapsed();
    await tester.pumpAndSettle();
    expect(position().pixels, 48);
    await _expectScrollFades(tester, top: true, bottom: true);

    // A gesture starting on the faded edge should still reach the list.
    await tester.dragFrom(
      tester.getRect(fade).topCenter + const Offset(0, 8),
      const Offset(0, 110),
    );
    await tester.pumpAndSettle();
    expect(position().pixels, 0);
    await _expectScrollFades(tester, bottom: true);
    position().jumpTo(position().maxScrollExtent);
    await tester.pumpAndSettle();
    await _expectScrollFades(tester, top: true);
    controller.showCountryRanking();
    await tester.pumpAndSettle();
    await _expectScrollFades(tester);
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
      final fade = find.byType(MlScrollFade);
      final listTop = tester.getTopLeft(fade).dy;
      await _expectScrollFades(tester, bottom: true);
      expect(
        listTop,
        greaterThan(tester.getBottomLeft(find.byKey(_header)).dy),
      );
      Scrollable.of(tester.element(sort)).position.jumpTo(40);
      await tester.pumpAndSettle();
      await _expectScrollFades(tester, top: true, bottom: true);

      await tester.tapAndSettle(find.text('Province 2'));
      expect(sort, findsNothing);
      controller.requestBack();
      await tester.pumpAndSettle();
      expect(Scrollable.of(tester.element(sort)).position.pixels, 40);

      controller.requestBack();
      await tester.pumpAndSettle();
      await _expectScrollFades(tester);
      controller.select(_country);
      await tester.pumpAndSettle();
      expect(Scrollable.of(tester.element(sort)).position.pixels, 40);
      await _expectScrollFades(tester, top: true, bottom: true);
    },
  );

  testWidgets('the right scrollbar scrolls the overview below its header', (
    tester,
  ) async {
    final controller = await _pumpPanel(tester);
    final bar = find.byType(RawScrollbar);
    final header = find.byKey(_header);
    final headerPosition = tester.getCenter(header);
    final area = find.text('Explored Area');
    final initialTop = tester.getTopLeft(area).dy;

    // Drag the thumb down. A content drag in this direction would stay at zero.
    await tester.dragFrom(
      scrollbarThumbStart(tester, bar),
      const Offset(0, 90),
    );
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(area).dy, lessThan(initialTop));
    expect(tester.getCenter(header), headerPosition);
    expect(controller.cameraRevision, 0);
    await tester.tapAndSettle(find.byKey(_toggle));
    expect(bar, findsNothing);
  });

  testWidgets('country ranking switches from area to unlock rate', (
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
    final flags = find.byType(AchievementCountryFlagBadge);
    expect(find.text('国家与地区'), findsOneWidget);
    expect(
      tester.widget<AchievementCountryFlagBadge>(flags.first).countryCode,
      'CAN',
    );
    expect(find.text('12345.67'), findsOneWidget);
    expect(find.text('12.500%'), findsOneWidget);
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
      await tester.tapAndSettle(find.text(name));
      expect(find.text(name), findsOneWidget);
      expect(find.text(sibling), findsNothing);
      expect(sort, findsNothing);
      expect(find.text(' / 20.00 m²'), findsOneWidget);
      const message =
          'Subdivision statistics are not yet available for this region.';
      expect(find.widgetWithText(EmptyStateCard, message), findsOneWidget);
      expect(find.text(message).hitTestable(), findsOneWidget);
      await _expectScrollFades(tester);
      await tester.tapAndSettle(find.byIcon(Icons.arrow_back_ios_new));
      expect(find.text(message), findsNothing);
      expect(find.text(sibling), findsOneWidget);
      expect(sort, findsOneWidget);
    }

    await checkLeaf('United Kingdom', 'China');
    await tester.tapAndSettle(find.text('China'));
    await checkLeaf('Hangzhou', 'Ningbo');
  });

  testWidgets('English areas use compact units for large totals', (
    tester,
  ) async {
    const home = SizedBox.shrink(key: ValueKey('home'));
    await pumpLocalizedApp(tester, home);
    final context = tester.element(find.byWidget(home));
    expect(formatArea(context, 9600000).text, '9.6M km²');
    expect(formatArea(context, 250000).text, '250K km²');
  });

  testWidgets(
    'small screens keep region statistics and back navigation accessible',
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
      final header = find.byKey(_header);
      final layout = AppLayoutScope.of(tester.element(header));
      final panelTop = tester.getTopLeft(header).dy;
      final map = layout
          .pickerFitPadding(collapsed: false)
          .deflateRect(Offset.zero & layout.size);
      expect(
        panelTop - layout.safeBounds.top,
        greaterThanOrEqualTo(StyleConstants.minimumMapExtent),
      );
      expect(map.bottom, lessThan(panelTop));
      final name = find.text('加拿大');
      final rate = find.text('0.010%');
      final back = find.byIcon(Icons.arrow_back_ios_new).hitTestable();
      expect(back, findsOneWidget);
      expect(name.hitTestable(), findsOneWidget);
      expect(find.text('25.00 km²'), findsOneWidget);
      expect(find.text(' / 25.00 万 km²'), findsOneWidget);
      expect(rate.hitTestable(), findsOneWidget);

      controller.select(_province);
      await tester.pumpAndSettle();
      expect(find.text('Ontario').hitTestable(), findsOneWidget);
      expect(find.text('10.00 m²'), findsOneWidget);
      expect(find.text(' / 20.00 m²'), findsOneWidget);
      expect(find.text('暂不支持该地区的下辖地区统计。').hitTestable(), findsOneWidget);
      await tester.tapAndSettle(back);
      expect(name, findsOneWidget);
      expect(rate, findsOneWidget);
    },
  );

  testWidgets('retrying a failed country list can return an empty result', (
    tester,
  ) async {
    final pending = Completer<RegionRows>();
    final controller = await _pumpPanel(
      tester,
      size: const Size(320, 480),
      loadRoot: () async => pending.isCompleted ? const {} : pending.future,
    );
    controller.showCountryRanking();
    await tester.pumpAndSettle();
    expect(find.byType(AchievementSkeletonBlock), findsWidgets);
    pending.completeError(StateError('Test load failure'));
    await tester.pumpAndSettle();
    await tester.tapAndSettle(find.text('Retry'));
    expect(find.text('No countries unlocked yet.'), findsOneWidget);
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
    expect(controller.cameraRevision, 1);
    expect(find.text('Quebec'), findsNothing);
    expect(find.text('Ontario'), findsOneWidget);
    expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
    await tester.tapAndSettle(find.text('Ontario'));
    final province = controller.outline;
    expect(province?.entityId, _province);
    expect(controller.cameraRevision, greaterThan(1));

    final header = find.byKey(_header);
    final layout = AppLayoutScope.of(tester.element(header));
    final expandedPadding = layout.pickerFitPadding(collapsed: false);
    final collapsedPadding = layout.pickerFitPadding(collapsed: true);
    expect(collapsedPadding.bottom, lessThan(expandedPadding.bottom));
    for (final collapsed in [true, false]) {
      final revision = controller.cameraRevision;
      await tester.tapAndSettle(find.byKey(_toggle));
      expect(controller.collapsed, collapsed);
      expect(controller.canTakeScreenshot, collapsed);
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
  });

  testWidgets('wide achievements share the journey panel and map viewport', (
    tester,
  ) async {
    var mapTaps = 0;
    final controller = await _pumpPanel(
      tester,
      size: const Size(1194, 834),
      onMapTap: () => mapTaps++,
    );
    final header = find.byKey(_header);
    final layout = AppLayoutScope.of(tester.element(header));
    final split = layout.mapPanelSplit!;
    final surface = find.byType(AppDialogSurface);
    await tester.ensureVisible(find.text('Canada'));
    await tester.pumpAndSettle();
    await tester.tapAndSettle(find.text('Canada'));
    expect(controller.outline?.entityId, _country);
    expect(tester.getRect(surface), split.panel);
    expect(layout.pickerFitPadding(collapsed: false), split.mapPadding);
    final viewport = Offset.zero & layout.size;
    final visible = split.mapPadding.deflateRect(viewport);
    await tester.tapAt(visible.center);
    expect(mapTaps, 1);

    await tester.tapAndSettle(find.byKey(_toggle));
    final button = tester.getRect(header);
    expect(button.bottomCenter, split.panel.bottomCenter);
    final fullMap = layout
        .pickerFitPadding(collapsed: true)
        .deflateRect(viewport);
    expect(fullMap.width, greaterThan(visible.width));
    expect(fullMap.overlaps(button), isFalse);
    expect(controller.canTakeScreenshot, isTrue);
    await tester.tapAt(split.panel.center);
    expect(mapTaps, 2);

    await tester.tapAndSettle(header);
    expect(tester.getRect(surface), split.panel);
    expect(controller.outline?.entityId, _country);
    await tester.binding.setSurfaceSize(const Size(390, 780));
    await tester.pumpAndSettle();
    final portrait = AppLayoutScope.of(tester.element(header));
    expect(portrait.mapPanelSplit, isNull);
    expect(tester.getRect(surface), portrait.pickerBounds);
    expect(controller.outline?.entityId, _country);
  });

  testWidgets('the selected region stays visible as landscape narrows', (
    tester,
  ) async {
    final controller = await _pumpPanel(tester, size: const Size(640, 360));
    await tester.ensureVisible(find.text('Canada'));
    await tester.pumpAndSettle();
    await tester.tapAndSettle(find.text('Canada'));
    expect(controller.outline?.entityId, _country);
    expect(find.text('Ontario'), findsOneWidget);
    expect(find.text('50.000%').first.hitTestable(), findsOneWidget);
    final surface = find.byType(AppDialogSurface);
    final phone = AppLayoutScope.of(tester.element(surface));
    expect(tester.getRect(surface), phone.mapPanelSplit!.panel);

    await tester.binding.setSurfaceSize(const Size(560, 360));
    await tester.pumpAndSettle();
    final layout = AppLayoutScope.of(tester.element(surface));
    final padding = layout.pickerFitPadding(collapsed: false);
    expect(
      layout.size.height - padding.bottom,
      lessThan(tester.getTopLeft(surface).dy),
    );
    final back = find.byIcon(Icons.arrow_back_ios_new);
    final backPosition = tester.getCenter(back);
    await tester.ensureVisible(find.text('Ontario'));
    await tester.pumpAndSettle();
    expect(tester.getCenter(back), backPosition);
    await tester.tapAndSettle(find.text('Ontario'));
    expect(find.text('Ontario').hitTestable(), findsOneWidget);
    expect(sort, findsNothing);
    await tester.tapAndSettle(back);
    expect(sort, findsOneWidget);
    await tester.tapAndSettle(find.byKey(_toggle));
    expect(controller.collapsed, isTrue);
    expect(
      layout.pickerFitPadding(collapsed: true).bottom,
      lessThan(padding.bottom),
    );
    expect(controller.requestBack(), isTrue);
    expect(controller.requestBack(), isTrue);
    await tester.pumpAndSettle();
    expect(controller.outline, isNull);
    expect(controller.showingRegions, isFalse);
  });
}
