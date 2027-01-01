import 'dart:async';

import 'package:wolt_modal_sheet/wolt_modal_sheet.dart';

import 'package:easy_localization/easy_localization.dart';
import 'package:calendar_date_picker2/calendar_date_picker2.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/duo_hardware_test_data.dart';
import 'support/fake_preferences.dart';
import 'support/no_location_gps.dart';
import 'support/scrollbar.dart';

import 'package:memolanes/common/service/permission_service.dart';
import 'package:memolanes/common/simple_date_utils.dart';
import 'package:memolanes/common/update_notifier.dart';

import 'package:memolanes/body/journey/journey_body.dart';
import 'package:memolanes/body/journey/editor/journey_track_edit_mode_bar.dart';
import 'package:memolanes/body/journey/editor/top_persistent_toast.dart';
import 'package:memolanes/body/journey/list/journey_list_calendar.dart';
import 'package:memolanes/body/journey/list/journey_list_controller.dart'
    show JourneyDayMap, JourneyListController;
import 'package:memolanes/body/map/journey_flow_controller.dart';
import 'package:memolanes/body/map/overlay/journey_overlay.dart';
import 'package:memolanes/body/map/overlay/journey_detail_card.dart';
import 'package:memolanes/body/map/overlay/normal_map_overlay.dart';
import 'package:memolanes/body/map/overlay/update_banner.dart';
import 'package:memolanes/common/app_haptics.dart';
import 'package:memolanes/common/app_translation_loader.dart';
import 'package:memolanes/common/component/base_map_webview.dart';
import 'package:memolanes/common/component/app_dialog.dart';
import 'package:memolanes/common/component/common_dialog.dart';
import 'package:memolanes/common/component/recording_buttons.dart';
import 'package:memolanes/common/component/app_calendar_mode_picker.dart';
import 'package:memolanes/common/component/bottom_nav_bar.dart';
import 'package:memolanes/common/component/liquid_glass_surface.dart';
import 'package:memolanes/common/component/map_controls/layer_button.dart';
import 'package:memolanes/common/component/map_controls/map_popup_surface.dart';
import 'package:memolanes/common/component/map_controls/tracking_button.dart';
import 'package:memolanes/common/component/tiles/label_tile.dart';
import 'package:memolanes/common/duo_device.dart';
import 'package:memolanes/common/app_layout.dart';
import 'package:memolanes/common/component/map_overlay_panel.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/common/main_map_layers.dart';
import 'package:memolanes/constants/style_constants.dart';
import 'package:memolanes/src/rust/api/api.dart' as api;
import 'package:memolanes/src/rust/frb_generated.dart';
import 'package:memolanes/src/rust/journey_header.dart';
import 'package:memolanes/theme/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

void main() {
  final originalWakelock = wakelockPlusPlatformInstance;
  final originalHaptics = AppHaptics.debugHapticsEnabledOverride;
  final fixtureApi = _FixtureApi();
  final prefs = FakePreferences();
  setUpAll(() async {
    wakelockPlusPlatformInstance = _NoWakelock();
    AppHaptics.debugHapticsEnabledOverride = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/shared_preferences'),
          (call) async => call.method == 'getAll' ? <String, Object>{} : null,
        );
    await EasyLocalization.ensureInitialized();
    await const AppTranslationLoader().load(
      'assets/translations',
      const Locale('en', 'US'),
    );
    await prefs.install();
    RustLib.initMock(api: fixtureApi);
  });
  setUp(() {
    prefs.values.clear();
    PermissionService().markStartupSheetCompleted();
  });
  tearDownAll(() {
    wakelockPlusPlatformInstance = originalWakelock;
    AppHaptics.debugHapticsEnabledOverride = originalHaptics;
    RustLib.dispose();
  });

  const phone = _Viewport('phone', Size(375, 812), DuoBarEdge.unknown);
  final warning = api.AppUpdate(
    url: 'https://app.memolanes.com/',
    level: api.AppUpdateLevel.warning,
    banner: const {},
    message: const {},
  );
  final reminder = api.AppUpdate(
    url: 'https://app.memolanes.com/',
    level: api.AppUpdateLevel.recordingReminder,
    banner: const {'en-US': 'Recording fix available'},
    message: {
      'en-US':
          '**0.14.0**\n\nFixes **recording** on lock.\n\n'
          '[Release notes](https://example.com/notes)',
      'zh-CN': '${'长正文。' * 160}\n\n[更新详情](https://example.com/zh/notes)',
    },
  );
  final start = find.byType(StartJourneyButton);
  final banner = find.text('Recording fix available');
  Finder dialogText(String text) =>
      find.descendant(of: find.byType(CommonDialog), matching: find.text(text));
  final title = dialogText('Update available');

  Future<_NoLocation> pumpRecorder(
    WidgetTester tester,
    api.AppUpdate update,
  ) async {
    await _pumpScene(tester, phone, _OverlayMode.record, initialUpdate: update);
    return tester.element(start).read<GpsManager>() as _NoLocation;
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('map preview cannot start a journey', (tester) async {
    var requests = 0;
    await _pumpScene(
      tester,
      phone,
      _OverlayMode.record,
      initialUpdate: reminder,
      fetchUpdate: ({required force}) async {
        requests++;
        return null;
      },
    );
    final context = tester.element(start);
    await tap(tester, banner);
    expect(title, findsOneWidget);
    expect(find.text('0.14.0', findRichText: true), findsOneWidget);
    expect(find.text('Release notes', findRichText: true), findsOneWidget);
    expect(dialogText('Update now'), findsOneWidget);
    expect(dialogText('Start new journey'), findsNothing);
    await tap(tester, dialogText('Not now'));
    expect(context.read<GpsManager>().recordingStatus, GpsRecordingStatus.none);
    expect(requests, 0);
    await context.read<UpdateNotifier>().checkForUpdate();
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(banner, findsNothing);
  });

  testWidgets('a pending remote check does not delay recording', (
    tester,
  ) async {
    final response = Completer<api.AppUpdate?>();
    await _pumpScene(
      tester,
      phone,
      _OverlayMode.record,
      fetchUpdate: ({required force}) => response.future,
    );
    final context = tester.element(start);
    final gps = context.read<GpsManager>() as _NoLocation;
    final check = context.read<UpdateNotifier>().checkForUpdate();
    await tester.pump();
    await tap(tester, start);
    expect(gps.recordingStatus, GpsRecordingStatus.recording);

    response.complete(reminder);
    await check;
    await tester.pumpAndSettle();
    expect(title, findsNothing);
    expect(gps.recordingStatus, GpsRecordingStatus.recording);

    gps.setStatus(GpsRecordingStatus.none);
    await tester.pumpAndSettle();
    await tap(tester, start);
    expect(title, findsOneWidget);
    expect(gps.starts, 1);
  });

  testWidgets('warning opens from the banner and never blocks recording', (
    tester,
  ) async {
    final gps = await pumpRecorder(tester, warning);
    final label = find.text('Update available');
    expect(title, findsNothing);
    await tap(tester, label);
    expect(title, findsOneWidget);
    await tap(tester, dialogText('Not now'));
    expect(label, findsOneWidget);
    await tap(tester, start);
    expect(gps.starts, 1);
    expect(title, findsNothing);
  });

  testWidgets('only a new journey prompts, even on double tap', (tester) async {
    final gps = await pumpRecorder(tester, reminder);
    final onStart = tester.widget<StartJourneyButton>(start).onPressed!;
    onStart();
    onStart();
    await tester.pumpAndSettle();
    expect(gps.starts, 0);
    expect(title, findsOneWidget);
    expect(dialogText('Update now'), findsOneWidget);
    expect(dialogText('Not now'), findsNothing);
    await tester.tapAt(const Offset(6, 6));
    await tester.pumpAndSettle();
    expect(title, findsNothing);
    expect(gps.starts, 0);

    await tap(tester, start);
    await tap(tester, dialogText('Start new journey'));
    expect(gps.starts, 1);
    expect(banner, findsNothing);
    gps.setStatus(GpsRecordingStatus.paused);
    await tester.pumpAndSettle();
    await tap(tester, find.byIcon(Icons.play_arrow_rounded));
    expect(gps.starts, 2);
    expect(title, findsNothing);
  });

  testWidgets('long Chinese notes keep start visible', (tester) async {
    const small = _Viewport(
      'small',
      Size(320, 568),
      DuoBarEdge.unknown,
      textScale: 1.5,
    );
    await _pumpScene(
      tester,
      small,
      _OverlayMode.record,
      locale: const Locale('zh', 'CN'),
      initialUpdate: reminder,
    );
    expect(find.text('发现新版本'), findsOneWidget);
    await tap(tester, start);
    expect(dialogText('发现新版本'), findsOneWidget);
    final confirm = dialogText('开始新旅程').hitTestable();
    expect(confirm, findsOneWidget);
    final notesLink = find.text('更新详情', findRichText: true);
    await tester.ensureVisible(notesLink);
    await tester.pumpAndSettle();
    expect(notesLink.hitTestable(), findsOneWidget);
    expect(confirm, findsOneWidget);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('banner clears the controls at 320x240 and ${scale}x text', (
      tester,
    ) async {
      final layout = await _pumpScene(
        tester,
        _Viewport(
          'compact',
          const Size(320, 240),
          DuoBarEdge.unknown,
          padding: const EdgeInsets.symmetric(vertical: 24),
          textScale: scale,
        ),
        _OverlayMode.record,
        initialUpdate: reminder,
      );
      final bounds = tester.getRect(find.byType(UpdateBanner));
      expect(bounds.center.dx, layout.size.width / 2);
      expect(bounds.bottom, lessThanOrEqualTo(layout.mapControlsBounds.top));
      expect(banner.hitTestable(), findsOneWidget);
    });
  }

  testWidgets('hide the banner when tools leave too little room', (
    tester,
  ) async {
    await _pumpScene(
      tester,
      const _Viewport(
        'small',
        Size(360, 240),
        DuoBarEdge.unknown,
        padding: EdgeInsets.only(top: 24, bottom: 48),
      ),
      _OverlayMode.record,
      locale: const Locale('zh', 'CN'),
      initialUpdate: reminder,
    );
    expect(find.text('发现新版本'), findsNothing);
    expect(find.byType(TrackingButton).hitTestable(), findsOneWidget);
  });

  testWidgets('large landscape text keeps controls usable', (tester) async {
    const landscape = _Viewport(
      'landscape',
      Size(568, 320),
      DuoBarEdge.unknown,
      padding: EdgeInsets.symmetric(vertical: 24),
      textScale: 2,
    );
    await _pumpScene(
      tester,
      landscape,
      _OverlayMode.record,
      initialUpdate: reminder,
    );
    final tracking = find.byType(TrackingButton);
    final bannerBounds = tester.getRect(find.byType(UpdateBanner));
    expect(bannerBounds.overlaps(tester.getRect(tracking)), isFalse);
    expect(tracking.hitTestable(at: const Alignment(0, -.5)), findsOneWidget);
    await tap(tester, start);
    for (final target in [
      find.textContaining('Fixes recording', findRichText: true),
      dialogText('Start new journey'),
    ]) {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      expect(target.hitTestable(), findsOneWidget);
    }
  });

  testWidgets(
    'recording state changes keep actions clear and REC at the top left',
    (tester) async {
      final gps = _NoLocation();
      addTearDown(gps.dispose);
      for (final viewport in [
        _viewports.firstWhere((v) => v.name == 'book'),
        _viewports.firstWhere((v) => v.name == 'tabletop'),
        const _Viewport(
          'flat-side-status',
          Size(951, 669),
          DuoBarEdge.right,
          padding: EdgeInsets.only(right: 84, bottom: 34),
        ),
        const _Viewport(
          'ordinary',
          Size(393, 852),
          DuoBarEdge.unknown,
          padding: EdgeInsets.only(top: 59, bottom: 34),
        ),
      ]) {
        final layout = await _pumpScene(
          tester,
          viewport,
          _OverlayMode.record,
          overlayBuilder: (_) => ChangeNotifierProvider<GpsManager>.value(
            value: gps,
            child: NormalMapOverlay(
              trackingMode: TrackingMode.off,
              onTrackingPressed: () {},
            ),
          ),
        );
        for (final status in [
          GpsRecordingStatus.recording,
          GpsRecordingStatus.paused,
        ]) {
          gps.setStatus(status);
          await tester.pumpAndSettle();
          final action = find.byIcon(
            status == GpsRecordingStatus.recording
                ? Icons.pause_rounded
                : Icons.play_arrow_rounded,
          );
          final surface = find
              .ancestor(of: action, matching: find.byType(LiquidGlassSurface))
              .first;
          final bounds = tester.getRect(surface);
          expect(
            layout.regions.any((region) => _contains(region, bounds)),
            isTrue,
          );
          expect(action.hitTestable(), findsOneWidget);
          expect(find.byIcon(Icons.stop_rounded).hitTestable(), findsOneWidget);
          final badge = find.text('REC');
          if (status == GpsRecordingStatus.recording) {
            final bounds = tester.getRect(
              find.ancestor(of: badge, matching: find.byType(ClipRRect)).first,
            );
            expect(
              layout.regions.any((region) => _contains(region, bounds)),
              isTrue,
            );
            expect(bounds.center.dx, lessThan(layout.safeBounds.center.dx));
            expect(bounds.center.dy, lessThan(layout.safeBounds.center.dy));
            expect(bounds.top, greaterThan(viewport.padding.bottom));
          } else {
            expect(badge, findsNothing);
          }
          expect(tester.takeException(), isNull);
        }
      }
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'editor controls and persistent hints leave map gestures available',
    (tester) async {
      var mapTaps = 0;
      var saves = 0;
      var drawPresses = 0;
      await _pumpScene(
        tester,
        const _Viewport('ordinary-toolbar', Size(320, 600), DuoBarEdge.unknown),
        _OverlayMode.record,
        navigationVisible: false,
        overlayBuilder: (layout) => Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => mapTaps++,
              ),
            ),
            _editorModeBar(
              false,
              onSave: () => saves++,
              onDrawPressed: () => drawPresses++,
            ),
          ],
        ),
      );
      final toast = TopPersistentToast();
      addTearDown(toast.hide);
      toast.show(tester.element(find.byType(ModeSwitchBar)), 'Drawing enabled');
      await tester.pumpAndSettle();
      toast.show(tester.element(find.byType(ModeSwitchBar)), 'Draw on the map');
      await tester.pumpAndSettle();
      expect(find.text('Drawing enabled'), findsNothing);
      expect(find.text('Draw on the map'), findsOneWidget);
      final surface = tester.getRect(
        find
            .descendant(
              of: find.byType(ModeSwitchBar),
              matching: find.byType(LiquidGlassSurface),
            )
            .first,
      );
      await tester.tapAt(Offset(4, surface.center.dy));
      expect(mapTaps, 1);
      await tester.tap(find.byIcon(DrawEntryMode.linked.icon));
      expect(drawPresses, 1);
      final save = find.text(tr('journey.editor.save'));
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(saves, 1);
      expect(mapTaps, 1);
      await tester.tap(find.text(tr('common.ok')));
      await tester.pumpAndSettle();
      expect(find.text('Draw on the map'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  group('journey picker', () {
    final calendar = find.byType(JourneyListCalendar);
    final list = find.descendant(
      of: find.byType(JourneyBody),
      matching: find.byType(CustomScrollView),
    );
    final tiles = find.descendant(
      of: find.byType(JourneyBody),
      matching: find.byType(LabelTile),
    );
    late JourneyFlowController flow;

    setUp(() => flow = JourneyFlowController());
    tearDown(() {
      flow.dispose();
      fixtureApi.journeyCount = 1;
      fixtureApi.pendingPreview = null;
    });

    JourneyListController calendarController(
      WidgetTester tester, {
      bool skipOffstage = true,
    }) => tester
        .widget<JourneyListCalendar>(
          find.byType(JourneyListCalendar, skipOffstage: skipOffstage),
        )
        .controller;

    ScrollController listScroll(WidgetTester tester) =>
        PrimaryScrollController.of(tester.element(list));

    Future<AppLayout> pumpPicker(
      WidgetTester tester,
      _Viewport viewport, {
      Locale locale = const Locale('en', 'US'),
      Future<void> Function(JourneyHeader)? onJourneySelected,
      ValueChanged<JourneyDayMap?>? onDayMap,
      VoidCallback? onMapTap,
    }) => _pumpScene(
      tester,
      viewport,
      _OverlayMode.journeys,
      locale: locale,
      overlayBuilder: (_) => ListenableBuilder(
        listenable: flow,
        builder: (_, _) {
          final overlay = JourneyOverlay(
            controller: flow,
            child: JourneyBody(
              onJourneySelected: onJourneySelected,
              onDayMap: onDayMap,
            ),
          );
          if (onMapTap == null) return overlay;
          return Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onMapTap,
              ),
              overlay,
            ],
          );
        },
      ),
    );

    testWidgets('changing dates discards the previous day’s pending preview', (
      tester,
    ) async {
      final pending = Completer<JourneyDayMap>.sync();
      fixtureApi.pendingPreview = pending.future;
      final previews = <JourneyDayMap?>[];
      await pumpPicker(
        tester,
        _viewports.first,
        onJourneySelected: (_) => fail('Changing dates opened a journey'),
        onDayMap: previews.add,
      );
      final controller = calendarController(tester);
      final date = controller.selectedDate;
      final previous = DateTime.utc(date.year, date.month, date.day - 1);
      fixtureApi.pendingPreview = null;
      final switching = controller.selectDate(previous.toSimpleDate());
      pending.complete((
        _DayRenderer(date.toFrbNaiveDate()),
        _DayRenderer.bounds,
      ));
      expect(previews, isEmpty);
      await switching;
      await tester.pumpAndSettle();
      final preview = previews.single!;
      expect((preview.$1 as _DayRenderer).date, previous);
      expect(preview.$2, _DayRenderer.bounds);
    });

    testWidgets('dragging the scrollbar reaches the last journey', (
      tester,
    ) async {
      fixtureApi.journeyCount = 25;
      for (final (viewport, stacked) in [
        (const _Viewport('tablet', Size(1194, 834), DuoBarEdge.unknown), true),
        (const _Viewport('phone', Size(393, 852), DuoBarEdge.unknown), true),
        (const _Viewport('small', Size(320, 480), DuoBarEdge.unknown), true),
        (
          _viewports.firstWhere((scene) => scene.name == 'inner-portrait'),
          false,
        ),
        (
          const _Viewport('landscape', Size(667, 375), DuoBarEdge.unknown),
          true,
        ),
        (const _Viewport('short', Size(560, 360), DuoBarEdge.unknown), true),
      ]) {
        JourneyHeader? selected;
        final frame = await pumpPicker(
          tester,
          viewport,
          onJourneySelected: (journey) async => selected = journey,
        );
        final panel = tester.getRect(find.byType(AppDialogSurface));
        final split = frame.mapPanelSplit;
        final padding = frame.pickerFitPadding(collapsed: false);
        expect(panel, frame.pickerBoundsFor(split));
        expect(
          padding.deflateRect(Offset.zero & frame.size).overlaps(panel),
          isFalse,
        );
        if (split == null) {
          expect(
            panel.top - frame.safeBounds.top,
            greaterThanOrEqualTo(StyleConstants.minimumMapExtent),
          );
        }
        // Resizing can preserve the previous viewport's scroll position.
        listScroll(tester).jumpTo(0);
        await tester.pumpAndSettle();
        final bar = find.ancestor(
          of: list,
          matching: find.byType(RawScrollbar),
        );
        await tester.dragFrom(
          scrollbarThumbStart(tester, bar),
          Offset(0, tester.getSize(bar).height),
        );
        await tester.pumpAndSettle();
        if (stacked) {
          expect(calendar.hitTestable(), findsNothing);
        }
        await tap(tester, tiles.last);
        expect(selected?.id, 'fixture');
        expect(tester.takeException(), isNull);
      }
      fixtureApi.journeyCount = 0;
      await calendarController(tester, skipOffstage: false).refresh();
      await tester.pumpAndSettle();
      final emptyDescription = find.text(
        tr('journey.list.empty_all_description'),
      );
      await tester.ensureVisible(emptyDescription);
      await tester.pumpAndSettle();
      expect(emptyDescription.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

    testWidgets(
      'journey picker collapses to a pill and preserves its state on reopen',
      (tester) async {
        fixtureApi.journeyCount = 25;
        var mapTaps = 0;
        await pumpPicker(
          tester,
          phone,
          onJourneySelected: flow.open,
          onMapTap: () => mapTaps++,
        );
        final header = find.byKey(const ValueKey('map-panel-header'));
        final toggle = find.byKey(const ValueKey('map-panel-toggle'));
        final expandedCenter = tester.getCenter(header);
        final controller = calendarController(tester);
        final selectedDate = controller.selectedDate;
        listScroll(tester).jumpTo(48);
        await tester.pumpAndSettle();

        await tap(tester, toggle);
        expect(find.text(tr('common.expand_all')), findsOneWidget);
        expect(calendar, findsNothing);
        expect(find.byType(RawScrollbar), findsNothing);
        await tester.tapAt(expandedCenter);
        expect(mapTaps, 1);

        await tap(tester, toggle);
        expect(find.text(tr('common.expand_all')), findsNothing);
        expect(calendarController(tester), same(controller));
        expect(controller.selectedDate, selectedDate);
        expect(listScroll(tester).offset, 48);
        expect(tester.takeException(), isNull);
      },
      variant: const TargetPlatformVariant({TargetPlatform.iOS}),
    );

    const textScale = 1.8;
    testWidgets(
      'Chinese picker retains its mode and reachable rows after resizing at $textScale',
      (tester) async {
        final portrait = _Viewport(
          'inner-portrait',
          const Size(669, 951),
          DuoBarEdge.horizontal,
          padding: const EdgeInsets.fromLTRB(0, 24, 0, 34),
          textScale: textScale,
        );
        JourneyHeader? selected;
        await pumpPicker(
          tester,
          portrait,
          locale: const Locale('zh', 'CN'),
          onJourneySelected: (journey) async => selected = journey,
        );
        final controller = calendarController(tester);
        final date = controller.selectedDate;
        final next = find.descendant(
          of: calendar,
          matching: find.byIcon(Icons.chevron_right),
        );
        await tester.ensureVisible(next);
        await tester.pumpAndSettle();
        expect(next.hitTestable(), findsOneWidget);
        final year = find
            .descendant(
              of: calendar,
              matching: find.byType(AppCalendarModePicker),
            )
            .first;
        await tester.ensureVisible(year);
        await tester.pumpAndSettle();
        await tap(tester, year);
        expect(
          tester
              .widget<CalendarDatePicker2>(find.byType(CalendarDatePicker2))
              .config
              .calendarViewMode,
          CalendarDatePicker2Mode.year,
        );
        await pumpPicker(
          tester,
          _Viewport(
            'keyboard',
            Size(500, portrait.size.height),
            portrait.edge,
            padding: portrait.padding,
            keyboard: 300,
            textScale: textScale,
          ),
          locale: const Locale('zh', 'CN'),
          onJourneySelected: (journey) async => selected = journey,
        );
        expect(calendarController(tester), same(controller));
        expect(controller.selectedDate, date);
        expect(
          tester
              .widget<CalendarDatePicker2>(find.byType(CalendarDatePicker2))
              .config
              .calendarViewMode,
          CalendarDatePicker2Mode.year,
        );
        final position = listScroll(tester).position;
        position.jumpTo(position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(tiles.first.hitTestable(), findsOneWidget);
        await tap(tester, tiles.first);
        expect(selected?.id, 'fixture');
        expect(tester.takeException(), isNull);
      },
      variant: const TargetPlatformVariant({TargetPlatform.iOS}),
    );
  });

  group('layer popup', () {
    final button = find.byType(LayerButton);
    final popup = find.byType(LayerPopupContent);
    final options = find.descendant(of: popup, matching: find.byType(InkWell));
    const debounce = Duration(milliseconds: 450);

    api.LayerFilter selection(WidgetTester tester) =>
        tester.widget<LayerPopupContent>(popup).filter;

    Future<void> openPopup(
      WidgetTester tester, {
      ValueNotifier<bool>? visible,
    }) async {
      fixtureApi.layerChanges.clear();
      fixtureApi.savedLayers = null;
      fixtureApi.nextLayerChange = null;
      await _pumpScene(
        tester,
        _viewports.first,
        _OverlayMode.record,
        overlayBuilder: visible == null
            ? null
            : (_) => ValueListenableBuilder<bool>(
                valueListenable: visible,
                builder: (_, show, _) => show
                    ? const Center(child: LayerButton())
                    : const SizedBox.shrink(),
              ),
      );
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    testWidgets('reopening combines both taps into one delayed change', (
      tester,
    ) async {
      await openPopup(tester);
      await tester.tap(options.last);
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(popup, findsNothing);

      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(fixtureApi.layerChanges, isEmpty);
      expect(selection(tester).flightKind, isFalse);
      await tester.tap(options.first);
      await tester.tap(button);
      await tester.pump(const Duration(milliseconds: 449));
      expect(fixtureApi.layerChanges, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      final saved = fixtureApi.layerChanges.single;
      expect(saved.currentJourney, isFalse);
      expect(saved.defaultKind, isTrue);
      expect(saved.flightKind, isFalse);
    });

    testWidgets('leaving the map flushes a pending change once', (
      tester,
    ) async {
      final visible = ValueNotifier(true);
      addTearDown(visible.dispose);
      await openPopup(tester, visible: visible);
      await tester.tap(options.last);
      visible.value = false;
      await tester.pump();
      expect(button, findsNothing);
      expect(fixtureApi.layerChanges.single.flightKind, isFalse);
      await tester.pump(debounce);
      expect(fixtureApi.layerChanges, hasLength(1));
    });

    testWidgets('a slow layer change skips superseded selections', (
      tester,
    ) async {
      await openPopup(tester);
      final first = fixtureApi.nextLayerChange = Completer<void>();
      for (final option in [options.last, options.first, options.at(1)]) {
        await tester.tap(option);
        await tester.pump(debounce);
      }
      expect(fixtureApi.layerChanges, hasLength(1));
      first.complete();
      await tester.pump();
      expect(fixtureApi.layerChanges, hasLength(2));
      final saved = fixtureApi.savedLayers!;
      expect(saved.currentJourney, isFalse);
      expect(saved.defaultKind, isFalse);
      expect(saved.flightKind, isFalse);
    });

    testWidgets('recreated controls share the selection and pending writes', (
      tester,
    ) async {
      await openPopup(tester);
      final first = fixtureApi.nextLayerChange = Completer<void>();
      await tester.tap(options.last);
      await tester.pump(debounce);
      await tester.tap(options.first);

      await _pumpScene(tester, _viewports.first, _OverlayMode.journeys);
      expect(button, findsNothing);
      expect(fixtureApi.layerChanges, hasLength(1));
      final second = fixtureApi.nextLayerChange = Completer<void>();
      first.complete();
      await tester.pump();
      expect(fixtureApi.layerChanges, hasLength(2));

      await _pumpScene(tester, _viewports.first, _OverlayMode.record);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(selection(tester).currentJourney, isFalse);
      expect(selection(tester).flightKind, isFalse);

      await tester.tap(options.at(1));
      await tester.pump(debounce);
      expect(fixtureApi.layerChanges, hasLength(2));
      second.complete();
      await tester.pump();
      expect(fixtureApi.layerChanges, hasLength(3));
      final saved = fixtureApi.savedLayers!;
      expect(saved.currentJourney, isFalse);
      expect(saved.defaultKind, isFalse);
      expect(saved.flightKind, isFalse);
    });

    testWidgets('a failed change restores the last saved selection', (
      tester,
    ) async {
      await openPopup(tester);
      await tester.tap(options.first);
      await tester.pump(debounce);

      final save = fixtureApi.nextLayerChange = Completer<void>();
      await tester.tap(options.last);
      await tester.pump(debounce);
      expect(selection(tester).flightKind, isFalse);
      save.completeError(StateError('load failed'));
      await tester.pump();
      expect(selection(tester).currentJourney, isFalse);
      expect(selection(tester).flightKind, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a failed change leaves a newer selection intact', (
      tester,
    ) async {
      await openPopup(tester);
      final save = fixtureApi.nextLayerChange = Completer<void>();
      await tester.tap(options.last);
      await tester.pump(debounce);
      await tester.tap(options.first);
      save.completeError(StateError('load failed'));
      await tester.pump();
      expect(selection(tester).currentJourney, isFalse);
      expect(selection(tester).flightKind, isFalse);
      await tester.pump(debounce);
      expect(fixtureApi.layerChanges, hasLength(2));
      expect(fixtureApi.layerChanges.first.currentJourney, isTrue);
      expect(fixtureApi.layerChanges.last.currentJourney, isFalse);
      expect(fixtureApi.layerChanges.last.flightKind, isFalse);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('open layer popup clears navigation and follows native folds', (
    tester,
  ) async {
    final landscape = await _pumpScene(
      tester,
      const _Viewport('landscape', Size(852, 793), DuoBarEdge.unknown),
      _OverlayMode.record,
    );
    await tester.tap(find.byType(LayerButton));
    await tester.pumpAndSettle();
    expect(
      tester
          .getRect(find.byType(MapPopupSurface))
          .overlaps(landscape.navigationBounds),
      isFalse,
      reason:
          'Popup ${tester.getRect(find.byType(MapPopupSurface))} must clear '
          'navigation ${landscape.navigationBounds}',
    );
    await tester.tap(find.byType(LayerButton));
    await tester.pumpAndSettle();
    final layout = await _pumpScene(
      tester,
      _viewports.firstWhere((v) => v.name == 'book'),
      _OverlayMode.record,
    );
    await tester.tap(find.byType(LayerButton));
    await tester.pumpAndSettle();
    final popup = tester.getRect(find.byType(MapPopupSurface));
    expect(layout.regions.any((region) => _contains(region, popup)), isTrue);
    expect(popup.overlaps(layout.navigationBounds), isFalse);
    expect(
      popup.overlaps(
        _viewports.firstWhere((v) => v.name == 'book').regions.single.frame,
      ),
      isFalse,
    );
    final tabletopLayout = await _pumpScene(
      tester,
      _viewports.firstWhere((v) => v.name == 'tabletop'),
      _OverlayMode.record,
    );
    final movedPopup = tester.getRect(find.byType(MapPopupSurface));
    expect(
      tabletopLayout.regions.any((region) => _contains(region, movedPopup)),
      isTrue,
    );
    expect(movedPopup.overlaps(tabletopLayout.navigationBounds), isFalse);
    expect(
      movedPopup.overlaps(
        _viewports.firstWhere((v) => v.name == 'tabletop').regions.single.frame,
      ),
      isFalse,
    );
    expect(tester.takeException(), isNull);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets('journey date and time modals follow book and tabletop regions', (
    tester,
  ) async {
    final book = _viewports.firstWhere((v) => v.name == 'book');
    final tabletop = _viewports.firstWhere((v) => v.name == 'tabletop');
    const locale = Locale('zh', 'CN');
    await _pumpScene(
      tester,
      book,
      _OverlayMode.journeys,
      locale: locale,
      overlayBuilder: _editingCard,
    );
    await tester.enterText(find.byType(TextField), 'Duo draft');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.tap(find.text(tr('journey.start_time')));
    await tester.pumpAndSettle();
    final dateSurface = find.descendant(
      of: find.byWidgetPredicate((widget) => widget is WoltModalSheet),
      matching: find.byType(AppDialogSurface),
    );
    _expectModalFits(tester, book, dateSurface);
    await _pumpScene(
      tester,
      tabletop,
      _OverlayMode.journeys,
      locale: locale,
      overlayBuilder: _editingCard,
    );
    _expectModalFits(tester, tabletop, dateSurface);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Duo draft',
    );
    final ok = MaterialLocalizations.of(
      tester.element(
        find.byWidgetPredicate((widget) => widget is WoltModalSheet),
      ),
    ).okButtonLabel;
    await tester.tap(find.text(ok));
    await tester.pumpAndSettle();
    final timeSurface = find.descendant(
      of: find.byWidgetPredicate((widget) => widget is WoltModalSheet),
      matching: find.byType(MapPanelSurface),
    );
    _expectModalFits(tester, tabletop, timeSurface);
    await _pumpScene(
      tester,
      book,
      _OverlayMode.journeys,
      locale: locale,
      overlayBuilder: _editingCard,
    );
    _expectModalFits(tester, book, timeSurface);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Duo draft',
    );
    expect(tester.takeException(), isNull);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets('editor actions remain reachable when every region is short', (
    tester,
  ) async {
    const viewport = _Viewport(
      'all-regions-short',
      Size(600, 600),
      DuoBarEdge.right,
      status: DuoHingeStatus.partiallyOpen,
      keyboard: 300,
      folds: [DuoRegion(Rect.fromLTWH(0, 142, 600, 16), isActive: true)],
    );
    var saves = 0;
    DrawEntryMode? selectedDrawMode;
    await _pumpScene(
      tester,
      viewport,
      _OverlayMode.journeys,
      navigationVisible: false,
      locale: const Locale('zh', 'CN'),
      overlayBuilder: (_) => _editorModeBar(
        true,
        onSave: () => saves++,
        onDrawModeChanged: (mode) => selectedDrawMode = mode,
      ),
    );
    final bar = find.byType(ModeSwitchBar);
    final save = find.text(tr('journey.editor.save')).hitTestable();
    expect(save, findsOneWidget);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(saves, 1);
    final verticalScroll = find.descendant(
      of: bar,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable && widget.axisDirection == AxisDirection.up,
      ),
    );
    expect(verticalScroll, findsOneWidget);
    await tester.drag(verticalScroll, const Offset(0, 100));
    await tester.pumpAndSettle();
    final freehand = find.text(tr('journey.editor.free_draw')).hitTestable();
    expect(freehand, findsOneWidget);
    await tester.tap(freehand);
    await tester.pumpAndSettle();
    expect(selectedDrawMode, DrawEntryMode.freehand);
    expect(tester.takeException(), isNull);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
}

Widget _editorModeBar(
  bool menuOpen, {
  VoidCallback? onSave,
  VoidCallback? onDrawPressed,
  ValueChanged<DrawEntryMode>? onDrawModeChanged,
}) {
  return MapOverlayPanel.toolbar(
    minimumHeight:
        ModeSwitchBar.preferredHeight(isDrawMenuOpen: menuOpen) +
        ModeSwitchBar.safeAreaMinimum * 2,
    minimumPadding: ModeSwitchBar.safeAreaMinimum,
    child: ModeSwitchBar(
      currentMode: OperationMode.edit,
      onModeChanged: (_) {},
      currentDrawMode: DrawEntryMode.linked,
      isDrawMenuOpen: menuOpen,
      onDrawPressed: onDrawPressed ?? () {},
      onDrawModeChanged: onDrawModeChanged ?? (_) {},
      onUndo: () {},
      onSave: onSave ?? () {},
    ),
  );
}

Widget _editingCard(AppLayout _) {
  final date = DateTime.now();
  return MapOverlayPanel.detail(
    child: MapPanelSurface(
      child: SingleChildScrollView(
        child: JourneyDetailCard(
          journey: JourneyHeader(
            id: 'modal-fixture',
            revision: 'modal-fixture',
            journeyDate: date,
            createdAt: date,
            journeyType: JourneyType.vector,
            journeyKind: JourneyKind.defaultKind,
            hasRawData: false,
          ),
          isEditing: true,
          onExport: () {},
          onEdit: () {},
          onMore: () {},
          onCancel: () {},
          onSave: (_) async {},
        ),
      ),
    ),
  );
}

void _expectModalFits(WidgetTester tester, _Viewport viewport, Finder surface) {
  final bounds = tester.getRect(surface);
  _expectInRect(
    bounds,
    Rect.fromLTRB(
      viewport.padding.left,
      viewport.padding.top,
      viewport.size.width - viewport.padding.right,
      viewport.size.height - viewport.padding.bottom,
    ),
    'modal safe area',
  );
  for (final obstacle in viewport.regions) {
    expect(
      bounds.overlaps(obstacle.frame),
      isFalse,
      reason: 'Open modal crosses native region ${obstacle.frame}: $bounds',
    );
  }
}

bool _contains(Rect outer, Rect inner) =>
    inner.left >= outer.left - 0.1 &&
    inner.right <= outer.right + 0.1 &&
    inner.top >= outer.top - 0.1 &&
    inner.bottom <= outer.bottom + 0.1;

void _expectInRect(Rect inner, Rect outer, String reason) => expect(
  _contains(outer, inner),
  isTrue,
  reason: '$reason: $inner outside $outer',
);

enum _OverlayMode { record, journeys }

class _Viewport {
  const _Viewport(
    this.name,
    this.size,
    this.edge, {
    this.padding = const EdgeInsets.fromLTRB(12, 24, 12, 20),
    this.folds = const [],
    this.keyboard = 0,
    this.textScale = 1,
    this.status = DuoHingeStatus.fullyOpen,
  });

  final String name;
  final Size size;
  final DuoBarEdge edge;
  final EdgeInsets padding;
  final List<DuoRegion> folds;
  List<DuoRegion> get regions => folds;
  final double keyboard;
  final double textScale;
  final DuoHingeStatus status;
}

// Synthetic clear-region fixtures; hardware decoding has its own unit tests.
const _viewports = [
  _Viewport('inner-portrait', Size(793, 852), DuoBarEdge.horizontal),
  _Viewport(
    'book',
    Size(852, 793),
    DuoBarEdge.right,
    status: DuoHingeStatus.partiallyOpen,
    folds: [DuoRegion(Rect.fromLTWH(416, 0, 20, 793), isActive: true)],
  ),
  _Viewport(
    'tabletop',
    Size(852, 793),
    DuoBarEdge.right,
    status: DuoHingeStatus.partiallyOpen,
    folds: [DuoRegion(Rect.fromLTWH(0, 382, 852, 28), isActive: true)],
  ),
];

DuoHardware _foldFor(_Viewport viewport) => DuoHardware(
  supported: true,
  hasHinge: true,
  status: viewport.status,
  angle: null,
  folds: viewport.folds,
);

Future<AppLayout> _pumpScene(
  WidgetTester tester,
  _Viewport viewport,
  _OverlayMode mode, {
  Widget Function(AppLayout)? overlayBuilder,
  api.AppUpdate? initialUpdate,
  UpdateFetcher? fetchUpdate,
  Locale locale = const Locale('en', 'US'),
  bool navigationVisible = true,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = viewport.size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final media = MediaQueryData(
    size: viewport.size,
    viewPadding: viewport.padding,
    padding: viewport.padding.copyWith(
      bottom: viewport.keyboard > 0 ? 0 : viewport.padding.bottom,
    ),
    viewInsets: EdgeInsets.only(bottom: viewport.keyboard),
    textScaler: TextScaler.linear(viewport.textScale),
  );
  final updates = UpdateNotifier(
    initialUpdate: initialUpdate,
    fetch:
        fetchUpdate ??
        ({required force}) async => fail('Unexpected update request'),
  );
  addTearDown(updates.dispose);
  late AppLayout lastLayout;
  await tester.runAsync(() async {
    await const AppTranslationLoader().load('assets/translations', locale);
    await tester.pumpWidget(
      EasyLocalization(
        key: ValueKey(locale),
        supportedLocales: const [Locale('en', 'US'), Locale('zh', 'CN')],
        startLocale: locale,
        path: 'assets/translations',
        assetLoader: const AppTranslationLoader(),
        fallbackLocale: const Locale('en', 'US'),
        child: Builder(
          builder: (context) => MaterialApp(
            theme: AppTheme.light,
            localizationsDelegates: [
              ...GlobalMaterialLocalizations.delegates,
              ...context.localizationDelegates,
            ],
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            builder: (context, child) => MediaQuery(
              data: media,
              child: DuoHardwareScope(
                hardware: _foldFor(viewport),
                child: DuoBarScope(
                  edge: viewport.edge,
                  child: RepaintBoundary(child: child!),
                ),
              ),
            ),
            home: RepaintBoundary(
              child: Scaffold(
                body: AppLayoutBuilder(
                  navigationVisible: navigationVisible,
                  builder: (context, layout) {
                    lastLayout = layout;
                    return MultiProvider(
                      providers: [
                        ChangeNotifierProvider<GpsManager>(
                          create: (_) => _NoLocation(),
                        ),
                        ChangeNotifierProvider.value(value: updates),
                        ChangeNotifierProvider(create: (_) => MainMapLayers()),
                      ],
                      child: Stack(
                        children: [
                          const Positioned.fill(
                            child: ColoredBox(color: Color(0xFFE5EBDD)),
                          ),
                          overlayBuilder?.call(layout) ??
                              switch (mode) {
                                _OverlayMode.record => NormalMapOverlay(
                                  showUpdateBanner: true,
                                  trackingMode: TrackingMode.off,
                                  onTrackingPressed: () {},
                                ),
                                _OverlayMode.journeys => const JourneyOverlay(
                                  child: JourneyBody(onJourneySelected: null),
                                ),
                              },
                          if (navigationVisible)
                            Positioned.fromRect(
                              rect: layout.navigationBounds,
                              child: BottomNavBar(
                                axis: layout.navigationAxis,
                                selectedIndex: mode == _OverlayMode.record
                                    ? 0
                                    : 2,
                                onIndexChanged: (_) {},
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
  });
  await tester.pumpAndSettle();
  expect(
    lastLayout.size.height,
    closeTo(viewport.size.height - viewport.keyboard, 0.1),
  );
  return lastLayout;
}

class _NoLocation extends NoLocationGps {
  @override
  GpsRecordingStatus recordingStatus = GpsRecordingStatus.none;
  int starts = 0;

  @override
  Future<bool> changeRecordingState(GpsRecordingStatus to) async {
    if (to == GpsRecordingStatus.recording) starts++;
    setStatus(to);
    return true;
  }

  void setStatus(GpsRecordingStatus status) {
    recordingStatus = status;
    notifyListeners();
  }
}

class _DayRenderer extends Fake implements api.MapRendererProxy {
  _DayRenderer(this.date);
  final DateTime date;
  static const bounds = MapBounds(west: 110, south: 30, east: 120, north: 31);
}

class _FixtureApi extends Fake implements RustLibApi {
  Future<JourneyDayMap>? pendingPreview;

  @override
  Future<JourneyDayMap> crateApiApiGetJourneyDayMap({
    required DateTime date,
    required Set<JourneyKind> journeyKinds,
  }) =>
      pendingPreview ?? Future.value((_DayRenderer(date), _DayRenderer.bounds));

  final fixtureDate = DateTime.now();
  int journeyCount = 1;
  final layerChanges = <api.LayerFilter>[];
  api.LayerFilter? savedLayers;
  Completer<void>? nextLayerChange;

  @override
  Future<void> crateApiApiSetMainMapLayerFilter({
    required api.LayerFilter newLayerFilter,
  }) async {
    layerChanges.add(newLayerFilter);
    final change = nextLayerChange;
    nextLayerChange = null;
    if (change != null) await change.future;
    savedLayers = newLayerFilter;
  }

  @override
  api.LayerFilter crateApiApiGetCurrentMainMapLayerFilter() => api.LayerFilter(
    currentJourney: savedLayers?.currentJourney ?? true,
    defaultKind: savedLayers?.defaultKind ?? true,
    flightKind: savedLayers?.flightKind ?? true,
  );
  @override
  Future<DateTime?> crateApiApiEarliestJourneyDate() async =>
      journeyCount == 0 ? null : fixtureDate;
  @override
  Future<List<DateTime>> crateApiApiJourneyDates({
    Set<JourneyKind>? journeyKinds,
  }) async => journeyCount == 0 ? [] : [fixtureDate];
  @override
  Future<List<JourneyHeader>> crateApiApiListJourneysOnDate({
    required int year,
    required int month,
    required int day,
    Set<JourneyKind>? journeyKinds,
  }) async => [
    for (var index = 0; index < journeyCount; index++)
      JourneyHeader(
        id: index == 0 ? 'fixture' : 'fixture-$index',
        revision: 'fixture',
        journeyDate: fixtureDate,
        createdAt: fixtureDate,
        journeyType: JourneyType.vector,
        journeyKind: JourneyKind.defaultKind,
        hasRawData: false,
      ),
  ];
}

class _NoWakelock extends WakelockPlusMacOSPlugin {
  @override
  Future<void> toggle({required bool enable}) async {}
  @override
  Future<bool> get enabled async => false;
}
