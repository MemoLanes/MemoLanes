import 'dart:convert';
import 'dart:io';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/journey/list/journey_list_calendar.dart';
import 'package:memolanes/body/map/overlay/journey_overlay.dart';
import 'package:memolanes/body/map/overlay/update_banner.dart';
import 'package:memolanes/body/onboarding/onboarding_controller.dart';
import 'package:memolanes/body/onboarding/onboarding_overlay.dart';
import 'package:memolanes/body/onboarding/onboarding_page.dart';
import 'package:memolanes/common/component/app_navigation_shell.dart';
import 'package:memolanes/common/component/bottom_nav_bar.dart';
import 'package:memolanes/common/component/map_controls/screenshot_button.dart';
import 'package:memolanes/common/duo_device.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/common/main_map_layers.dart';
import 'package:memolanes/common/simple_date_utils.dart';
import 'package:memolanes/src/rust/frb_generated.dart';
import 'package:memolanes/src/rust/journey_header.dart';
import 'package:memolanes/theme/app_theme.dart';
import 'package:provider/provider.dart';

import 'support/duo_hardware_test_data.dart';
import 'support/no_location_gps.dart';

const _homeKey = ValueKey('test-home');
const _tour = OnboardingPage(map: SizedBox.expand());
final _skip = find.byKey(const ValueKey('onboarding-skip'));
final _next = find.byKey(const ValueKey('onboarding-next'));
final _card = find.byKey(const ValueKey('onboarding-coach-card'));

class _Translations extends AssetLoader {
  const _Translations();

  @override
  Future<Map<String, dynamic>> load(String path, Locale locale) async =>
      jsonDecode(
        File('$path/${locale.toLanguageTag()}.json').readAsStringSync(),
      ) as Map<String, dynamic>;
}

Future<void> _pumpApp(
  WidgetTester tester, {
  Widget home = const Scaffold(key: _homeKey),
  Locale locale = const Locale('en', 'US'),
  double textScale = 1,
  DuoBarEdge barEdge = DuoBarEdge.unknown,
  DuoHardware hardware = DuoHardware.none,
  GpsManager Function() createGps = NoLocationGps.new,
}) async {
  await tester.runAsync(() async {
    await tester.pumpWidget(
      EasyLocalization(
        supportedLocales: [locale],
        startLocale: locale,
        saveLocale: false,
        path: 'assets/translations',
        assetLoader: const _Translations(),
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider<GpsManager>(create: (_) => createGps()),
            ChangeNotifierProvider(create: (_) => MainMapLayers()),
          ],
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
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(textScale)),
                child: DuoHardwareScope(
                  hardware: hardware,
                  child: DuoBarScope(edge: barEdge, child: child!),
                ),
              ),
              home: home,
            ),
          ),
        ),
      ),
    );
  });
  await tester.pumpAndSettle();
}

OnboardingController _controller(WidgetTester tester) =>
    tester.widget<OnboardingOverlay>(find.byType(OnboardingOverlay)).controller;

Future<void> _advanceTo(WidgetTester tester, OnboardingStep step) async {
  final controller = _controller(tester);
  while (controller.step.index < step.index) {
    controller.next();
  }
  await tester.pumpAndSettle();
  expect(controller.step, step);
}

void _expectSpotlight(WidgetTester tester, OnboardingController controller) {
  final step = controller.step;
  final target = find.byKey(controller.keyFor(step));
  var actual = tester.getRect(target);
  if (step == OnboardingStep.journeyRecord) {
    // Large text can make the sample row taller than the viewport.
    final list = find
        .ancestor(of: target, matching: find.byType(Scrollable))
        .first;
    actual = actual.intersect(tester.getRect(list));
    expect(actual.isEmpty, isFalse);
  }
  expect(
    find.byType(OnboardingOverlay),
    paints..rrect(
      rrect: RRect.fromRectAndRadius(
        actual.inflate(6),
        const Radius.circular(20),
      ),
    ),
    reason: step.name,
  );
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
  });

  testWidgets('startup and replay never show the map update banner', (
    tester,
  ) async {
    await _pumpApp(tester);
    for (final tour in [const OnboardingPage.overHomeMap(), _tour]) {
      final result = tour.show(tester.element(find.byKey(_homeKey)));
      await tester.pumpAndSettle();
      expect(find.byType(UpdateBanner), findsNothing);
      await _advanceTo(tester, OnboardingStep.mapControls);
      expect(find.byType(UpdateBanner), findsNothing);
      _controller(tester).finish();
      await tester.pumpAndSettle();
      expect(await result, isTrue);
    }
  });

  for (final (size, textScale, day) in const [
    (Size(360, 640), 1.0, 31),
    (Size(844, 390), 1.0, 31),
    (Size(320, 568), 1.3, 28),
  ]) {
    testWidgets(
      'the coach card is in place on the first frame of each step at $size',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);
        await _pumpApp(tester, textScale: textScale);
        final home = tester.element(find.byKey(_homeKey));
        final tour = OnboardingPage.overHomeMap(
          sampleDate: SimpleDate.raw(2026, 3, day),
        );
        final result = tour.show(home);
        await tester.pump();
        // The navigator lays out the incoming route offstage on its first frame.
        expect(
          find.text(home.tr('onboarding.recording.body'), skipOffstage: false),
          findsOneWidget,
        );
        await tester.pumpAndSettle();
        final controller = _controller(tester);
        for (final step in [
          ...OnboardingStep.values.skip(1),
          ...OnboardingStep.values.reversed.skip(1),
        ]) {
          if (step.index > controller.index) {
            controller.next();
          } else {
            controller.previous();
          }
          await tester.pump();
          expect(
            find.text(home.tr('onboarding.${step.translationKey}.body')),
            findsOneWidget,
            reason: step.name,
          );
          final first = tester.getRect(_card);
          if (step != OnboardingStep.achievements &&
              step != OnboardingStep.settings) {
            _expectSpotlight(tester, controller);
          }
          await tester.pumpAndSettle();
          expect(tester.getRect(_card), first, reason: step.name);
        }
        controller.finish();
        await tester.pumpAndSettle();
        await result;
      },
    );
  }

  testWidgets('journey highlights fit at large text sizes', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(260, 420);
    addTearDown(tester.view.reset);
    await _pumpApp(tester, textScale: 2);
    const tour = OnboardingPage.overHomeMap(
      sampleDate: SimpleDate.raw(2026, 3, 1),
    );
    final result = tour.show(tester.element(find.byKey(_homeKey)));
    await tester.pumpAndSettle();
    await _advanceTo(tester, OnboardingStep.timeRange);
    final controller = _controller(tester);
    for (final advance in [
      controller.next,
      controller.next,
      controller.previous,
    ]) {
      advance();
      await tester.pump();
      _expectSpotlight(tester, controller);
    }
    controller.finish();
    await tester.pumpAndSettle();
    await result;
  });

  testWidgets('rapid steps keep the spotlight on the selected date', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(260, 420);
    addTearDown(tester.view.reset);
    await _pumpApp(tester, textScale: 2);
    const tour = OnboardingPage.overHomeMap(
      sampleDate: SimpleDate.raw(2026, 3, 28),
    );
    final result = tour.show(tester.element(find.byKey(_homeKey)));
    await tester.pumpAndSettle();
    final controller = _controller(tester);
    while (controller.step != OnboardingStep.journeys) {
      controller.next();
      await tester.pump();
    }
    _expectSpotlight(tester, controller);
    final first = tester.getRect(_card);
    await tester.pumpAndSettle();
    expect(tester.getRect(_card), first);
    controller.finish();
    await tester.pumpAndSettle();
    await result;
  });

  testWidgets('the tour leaves the live journey page and its data alone', (
    tester,
  ) async {
    final api = _EmptyJourneyApi();
    RustLib.initMock(api: api);
    addTearDown(RustLib.dispose);
    await _pumpApp(
      tester,
      createGps: _RecordingGps.new,
      home: AppNavigationShell(
        key: _homeKey,
        navigationBuilder: (_, {required axis}) => const SizedBox.expand(),
        bodyBuilder: ({required topSafeArea, required bottomSafeArea}) =>
            JourneyOverlay(
              onJourneySelected: (_) async => fail('Unexpected live journey'),
              isLoading: false,
              refreshRevision: 0,
            ),
      ),
    );
    final home = tester.element(find.byKey(_homeKey));
    final emptyState = find.text('No journeys yet');
    final example = find.text('Example journey · For this tour only');
    expect(emptyState, findsOneWidget);
    final reads = api.reads;
    final result = _tour.show(home);
    await tester.pumpAndSettle();
    expect(_controller(tester).step, OnboardingStep.recording);
    expect(find.text(home.tr('home.start_new_journey')), findsOneWidget);
    expect(find.text('REC'), findsOneWidget);
    expect(_controller(tester).targetBounds, isNotNull);
    await tester.tap(_next);
    await tester.pumpAndSettle();
    expect(_controller(tester).step, OnboardingStep.mapControls);
    expect(find.byKey(const ValueKey('record-active')), findsOneWidget);
    await tester.tap(_next);
    await tester.pumpAndSettle();
    expect(_controller(tester).step, OnboardingStep.mapScreenshot);
    expect(find.text('Map screenshots'), findsOneWidget);
    expect(find.byType(BottomNavBar), findsNothing);
    final camera = tester.getRect(find.byType(MapScreenshotButton));
    expect(_controller(tester).targetBounds, camera);
    expect(tester.getRect(_skip).overlaps(camera), isFalse);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_controller(tester).step, OnboardingStep.mapControls);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_controller(tester).step, OnboardingStep.recording);
    await _advanceTo(tester, OnboardingStep.journeys);
    expect(example, findsOneWidget);
    await _advanceTo(tester, OnboardingStep.settings);
    await tester.tap(_next);
    await tester.pumpAndSettle();
    expect(await result, isTrue);
    expect(emptyState, findsOneWidget);
    expect(example, findsNothing);
    expect(api.reads, reads);
    expect(tester.element(find.byKey(_homeKey)), same(home));

    final replay = _tour.show(home);
    await tester.pumpAndSettle();
    expect(_controller(tester).step, OnboardingStep.recording);
    await tester.tap(_skip);
    await tester.pumpAndSettle();
    expect(await replay, isTrue);
  });

  testWidgets('the screenshot guide highlights a camera in the Duo rail', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(678, 466);
    tester.view.viewPadding = const FakeViewPadding(left: 84, bottom: 34);
    addTearDown(tester.view.reset);
    await _pumpApp(
      tester,
      barEdge: DuoBarEdge.left,
      hardware: const DuoHardware(
        hasHinge: true,
        status: DuoHingeStatus.closed,
        cameras: [DuoRegion(Rect.fromLTWH(0, 0, 84, 64), isActive: true)],
      ),
    );
    final home = tester.element(find.byKey(_homeKey));
    final result = _tour.show(home);
    await tester.pumpAndSettle();
    await _advanceTo(tester, OnboardingStep.mapScreenshot);
    final camera = tester.getRect(find.byType(MapScreenshotButton));
    expect(camera.right, lessThanOrEqualTo(84));
    expect(find.text('Map screenshots'), findsOneWidget);
    _expectSpotlight(tester, _controller(tester));
    expect(tester.getRect(_skip).overlaps(camera), isFalse);
    expect(find.textContaining('Tap the map once'), findsOneWidget);
    _controller(tester).finish();
    await tester.pumpAndSettle();
    expect(await result, isTrue);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  for (final (size, barEdge) in [
    (const Size(678, 466), DuoBarEdge.right),
    (const Size(360, 640), DuoBarEdge.unknown),
  ]) {
    testWidgets(
      'month-end date stays visible before and after visiting its record at $size',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 16);
        tester.view.systemGestureInsets = const FakeViewPadding(bottom: 24);
        addTearDown(tester.view.reset);
        await _pumpApp(
          tester,
          locale: const Locale('zh', 'CN'),
          barEdge: barEdge,
        );
        const tour = OnboardingPage(
          map: SizedBox.expand(),
          sampleDate: SimpleDate.raw(2026, 3, 31),
        );
        final result = tour.show(tester.element(find.byKey(_homeKey)));
        await tester.pumpAndSettle();
        await _advanceTo(tester, OnboardingStep.journeys);
        final controller = _controller(tester);
        void expectDateVisible() {
          final calendar = find.byType(JourneyListCalendar);
          final date = find.descendant(of: calendar, matching: find.text('31'));
          final day = tester.getRect(date);
          final bounds = controller.targetBounds!;
          expect(bounds.intersect(day), day);
          final scrollView = find
              .ancestor(of: calendar, matching: find.byType(Scrollable))
              .first;
          expect(tester.getRect(scrollView).intersect(bounds), bounds);
          expect(tester.getRect(_card).overlaps(bounds), isFalse);
        }

        expectDateVisible();

        await _advanceTo(tester, OnboardingStep.journeyRecord);
        _expectSpotlight(tester, controller);
        controller.previous();
        await tester.pumpAndSettle();
        expectDateVisible();

        if (barEdge == DuoBarEdge.unknown) {
          tester.view.physicalSize = const Size(844, 390);
          await tester.pumpAndSettle();
          _expectSpotlight(tester, controller);
        }
        await tester.tap(_skip);
        await tester.pumpAndSettle();
        expect(await result, isTrue);
      },
      variant: const TargetPlatformVariant({TargetPlatform.iOS}),
    );
  }

  testWidgets('short coach card actions stay reachable after rotation', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(260, 420);
    tester.view.viewPadding = const FakeViewPadding(top: 24, right: 8);
    addTearDown(tester.view.reset);
    await _pumpApp(tester, textScale: 2);
    final result = _tour.show(tester.element(find.byKey(_homeKey)));
    await tester.pumpAndSettle();
    await _advanceTo(tester, OnboardingStep.timeRange);
    tester.view.physicalSize = const Size(420, 260);
    await tester.pumpAndSettle();
    final skipBounds = tester.getRect(_skip);
    expect(_skip.hitTestable(), findsOneWidget);
    await tester.scrollUntilVisible(
      _next.hitTestable(),
      80,
      scrollable: find.descendant(of: _card, matching: find.byType(Scrollable)),
    );
    expect(tester.getRect(_skip), skipBounds);
    await tester.tap(_next);
    await tester.pumpAndSettle();
    expect(_controller(tester).step, OnboardingStep.journeys);
    await tester.tap(_skip);
    await tester.pumpAndSettle();
    expect(await result, isTrue);
  });
}

class _RecordingGps extends NoLocationGps {
  @override
  GpsRecordingStatus get recordingStatus => GpsRecordingStatus.recording;
}

class _EmptyJourneyApi extends Fake implements RustLibApi {
  int reads = 0;

  @override
  Future<DateTime?> crateApiApiEarliestJourneyDate() async {
    reads++;
    return null;
  }

  @override
  Future<List<DateTime>> crateApiApiJourneyDates({
    Set<JourneyKind>? journeyKinds,
  }) async {
    reads++;
    return [];
  }
}
