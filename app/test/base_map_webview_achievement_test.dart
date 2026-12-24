import 'dart:async';
import 'dart:convert';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/body/achievement/achievement_region_explorer_controller.dart';
import 'package:memolanes/body/map/journey_flow_controller.dart';
import 'package:memolanes/body/map/map_body.dart';
import 'package:memolanes/common/app_layout.dart';
import 'package:memolanes/common/component/base_map_webview.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/common/main_map_layers.dart';
import 'package:memolanes/common/update_notifier.dart';
import 'package:memolanes/src/rust/api/achievement.dart';
import 'package:memolanes/src/rust/api/api.dart' as api;
import 'package:memolanes/src/rust/frb_generated.dart';
import 'package:memolanes/src/rust/journey_header.dart';
import 'package:provider/provider.dart';

import 'support/achievement_region_fixtures.dart';
import 'support/fake_preferences.dart';
import 'support/localized_test_app.dart';
import 'support/no_location_gps.dart';

final _outline = regionGeometryFixture(const GeoEntityId(field0: 1));

class _MapApi extends Fake implements RustLibApi {
  final main = FakeGroundMap();
  final timeline = FakeGroundMap();
  final empty = FakeGroundMap();
  final ground = FakeGroundMap();
  Set<JourneyKind>? requestedKinds;

  @override
  api.MapRendererProxy crateApiApiGetEmptyMapRendererProxy() => empty;

  @override
  api.MapRendererProxy crateApiApiGetMapRendererProxyForMainMap() => main;

  @override
  Stream<api.MainMapUpdate> crateApiApiSubscribeToMainMapUpdates() =>
      const Stream.empty();

  @override
  api.LayerFilter crateApiApiGetCurrentMainMapLayerFilter() => api.LayerFilter(
    currentJourney: true,
    defaultKind: false,
    flightKind: true,
  );

  @override
  Future<DateTime?> crateApiApiEarliestJourneyDate() async =>
      DateTime(2026, 1, 1);

  @override
  Future<List<DateTime>> crateApiApiJourneyDates({
    Set<JourneyKind>? journeyKinds,
  }) async => [DateTime.now()];

  @override
  Future<List<JourneyHeader>> crateApiApiListJourneysOnDate({
    required int year,
    required int month,
    required int day,
    Set<JourneyKind>? journeyKinds,
  }) async => [
    JourneyHeader(
      id: 'day',
      revision: '1',
      journeyDate: DateTime.utc(year, month, day),
      createdAt: DateTime.utc(year, month, day),
      journeyType: JourneyType.vector,
      journeyKind: JourneyKind.defaultKind,
      hasRawData: false,
    ),
  ];

  @override
  Future<(api.MapRendererProxy, MapBounds?)> crateApiApiGetJourneyDayMap({
    required DateTime date,
    required Set<JourneyKind> journeyKinds,
  }) async => (FakeGroundMap(), regionBounds);

  @override
  Future<api.MapRendererProxy>
  crateApiApiGetMapRendererProxyForJourneyDateRange({
    (DateTime, DateTime)? range,
    required Set<JourneyKind> journeyKinds,
  }) async {
    requestedKinds = journeyKinds;
    return range == null ? ground : timeline;
  }
}

class _MapGps extends NoLocationGps {
  @override
  Future<bool> toggleMapTracking(bool enable) async => true;
}

class _Platform extends InAppWebViewPlatform {
  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(
    PlatformInAppWebViewWidgetCreationParams params,
  ) => _WebView(params);

  @override
  PlatformWebMessageListener createPlatformWebMessageListener(
    PlatformWebMessageListenerCreationParams params,
  ) => _Listener(params);
}

class _WebView extends PlatformInAppWebViewWidget {
  _WebView(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) => const SizedBox.expand();

  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) =>
      InAppWebViewController.fromPlatform(platform: controller) as T;

  @override
  void dispose() {}
}

class _Listener extends PlatformWebMessageListener {
  _Listener(super.params) : super.implementation();
}

class _Reply extends Fake implements PlatformJavaScriptReplyProxy {}

class _Controller extends PlatformInAppWebViewController {
  _Controller()
    : super.implementation(
        const PlatformInAppWebViewControllerCreationParams(id: 0),
      );

  final listeners = <String, PlatformWebMessageListener>{};
  final commands = <Map<String, dynamic>>[];
  final scripts = <String>[];
  final refreshes = <Map<String, dynamic>?>[];
  Completer<bool>? nextReply;
  Future<String>? cameraRead;

  @override
  Future<void> addWebMessageListener(
    PlatformWebMessageListener listener,
  ) async {
    listeners[listener.jsObjectName] = listener;
  }

  void push(String name, [Object? payload]) => listeners[name]!.onPostMessage!(
    WebMessage(data: payload is String ? payload : jsonEncode(payload)),
    null,
    true,
    _Reply(),
  );

  @override
  Future<void> loadFile({required String assetFilePath}) async {}

  @override
  Future<dynamic> evaluateJavascript({
    required String source,
    ContentWorld? contentWorld,
  }) async {
    scripts.add(source);
    if (source == 'window.getCurrentMapView()') return cameraRead;
    Map<String, dynamic>? argument() => jsonDecode(
      source.substring(source.indexOf('(') + 1, source.lastIndexOf(')')),
    );

    if (source.startsWith('void window.refreshMapData(')) {
      refreshes.add(argument());
      return null;
    }
    if (!source.startsWith('window.applyAchievementRegionCommand(')) {
      return null;
    }
    commands.add(argument()!);
    final reply = nextReply;
    nextReply = null;
    return reply == null || await reply.future;
  }
}

class _Fixture {
  _Fixture(this.tester) {
    addTearDown(gps.dispose);
  }

  final WidgetTester tester;
  final gps = NoLocationGps();
  var renderer = FakeGroundMap();
  final controller = _Controller();
  InAppWebView get webView => tester.widget(find.byType(InAppWebView));
  InAppWebViewController get native =>
      InAppWebViewController.fromPlatform(platform: controller);

  Future<void> show({
    int? revision,
    bool hasRegion = true,
    bool loading = false,
    double bottom = 300,
    VoidCallback? recordTap,
    MapBounds? journey,
    MapView? restore,
  }) async {
    final map = BaseMapWebview(
      mapRendererProxy: renderer,
      achievementRegion: revision == null
          ? null
          : (
              revision: revision,
              outline: hasRegion && !loading ? _outline : null,
              loading: loading,
              padding: EdgeInsets.only(bottom: bottom),
            ),
      flyToBounds: journey,
      flyToView: restore,
      onMapTap: recordTap,
    );
    await pumpLocalizedApp(
      tester,
      ChangeNotifierProvider<GpsManager>.value(value: gps, child: map),
    );
    await tester.pumpAndSettle();
  }

  Future<void> connect({bool ready = true}) async {
    webView.platform.params.onWebViewCreated!(native);
    await tester.pump();
    if (ready) controller.push('readyForDisplay', 0);
    await tester.pumpAndSettle();
  }

  Future<void> reload(int document) async {
    webView.platform.params.onLoadStart!(native, WebUri('about:blank'));
    webView.platform.params.onLoadStop!(native, WebUri('about:blank'));
    controller.push('readyForDisplay', document);
    await tester.pumpAndSettle();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // MMKV caches the fake's FFI callbacks for the lifetime of the test suite.
  final prefs = FakePreferences();
  setUpAll(() async {
    await initializeTestLocalization();
    await prefs.install();
  });
  setUp(() {
    prefs.values.clear();
    InAppWebViewPlatform.instance = _Platform();
  });

  Future<(_MapApi, ValueNotifier<MapMode>, AchievementRegionExplorerController)>
  showMap(WidgetTester tester, MapMode initialMode) async {
    final maps = _MapApi();
    RustLib.initMock(api: maps);
    addTearDown(RustLib.dispose);
    final journeys = JourneyFlowController();
    addTearDown(journeys.dispose);
    final regions = AchievementRegionExplorerController(
      loadRoot: () async => {},
    );
    addTearDown(regions.dispose);
    final mode = ValueNotifier(initialMode);
    addTearDown(mode.dispose);
    await pumpLocalizedApp(
      tester,
      MultiProvider(
        providers: [
          ChangeNotifierProvider<GpsManager>(create: (_) => _MapGps()),
          ChangeNotifierProvider(create: (_) => MainMapLayers()),
          ChangeNotifierProvider(create: (_) => UpdateNotifier()),
        ],
        child: AppLayoutBuilder(
          builder: (_, _) => ListenableBuilder(
            listenable: Listenable.merge([mode, regions]),
            builder: (_, _) => MapBody(
              mode: mode.value,
              journeys: journeys,
              onMapAttributionChanged: (_) {},
              achievement: mode.value == MapMode.achievements
                  ? (controller: regions, overlay: const SizedBox.shrink())
                  : null,
            ),
          ),
        ),
      ),
    );
    return (maps, mode, regions);
  }

  const homeView = (lng: 121.5, lat: 31.2, zoom: 11.0);
  const homeJson = '{"lng":121.5,"lat":31.2,"zoom":11}';

  testWidgets('a preview waits for the live camera even before idle', (
    tester,
  ) async {
    final (_, mode, _) = await showMap(tester, MapMode.normal);
    final map = _Fixture(tester);
    await map.connect();
    map.controller.push('onMapViewChanged', {'lng': 10, 'lat': 20, 'zoom': 4});
    final read = Completer<String>();
    map.controller.cameraRead = read.future;
    mode.value = MapMode.journeys;
    await tester.pumpAndSettle();
    BaseMapWebview current() => tester.widget(find.byType(BaseMapWebview));
    expect(current().flyToBounds, isNull);
    read.complete(homeJson);
    await tester.pumpAndSettle();
    expect(current().flyToBounds, regionBounds);
    map.controller.push('onMapViewChanged', {'lng': 116, 'lat': 40, 'zoom': 9});
    mode.value = MapMode.normal;
    await tester.pumpAndSettle();
    expect(current().flyToBounds, isNull);
    expect(current().flyToView, homeView);
  });

  testWidgets('a late camera read cannot replace a newer visit', (
    tester,
  ) async {
    final (_, mode, _) = await showMap(tester, MapMode.normal);
    final map = _Fixture(tester);
    await map.connect();
    final first = Completer<String>();
    map.controller.cameraRead = first.future;
    mode.value = MapMode.journeys;
    await tester.pumpAndSettle();
    mode.value = MapMode.normal;
    await tester.pumpAndSettle();
    expect(map.controller.refreshes, everyElement(isNull));

    map.controller.cameraRead = Future.value(homeJson);
    mode.value = MapMode.journeys;
    await tester.pumpAndSettle();
    first.complete('{"lng":10,"lat":20,"zoom":4}');
    await tester.pumpAndSettle();
    mode.value = MapMode.normal;
    await tester.pumpAndSettle();
    final current = tester.widget<BaseMapWebview>(find.byType(BaseMapWebview));
    expect(current.flyToView, homeView);
  });

  testWidgets('a stalled camera read falls back to the last idle view', (
    tester,
  ) async {
    final (_, mode, _) = await showMap(tester, MapMode.normal);
    final map = _Fixture(tester);
    await map.connect();
    map.controller.push('onMapViewChanged', homeJson);
    map.controller.cameraRead = Completer<String>().future;
    mode.value = MapMode.journeys;
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    BaseMapWebview current() => tester.widget(find.byType(BaseMapWebview));
    expect(current().flyToBounds, regionBounds);
    mode.value = MapMode.normal;
    await tester.pumpAndSettle();
    expect(current().flyToView, homeView);
  });

  testWidgets('refreshing region data does not replay a restored camera', (
    tester,
  ) async {
    final map = _Fixture(tester);
    await map.show(journey: regionBounds);
    await map.connect(ready: false);
    await map.show(restore: homeView);
    map.controller.push('readyForDisplay', 0);
    await tester.pumpAndSettle();
    final refreshes = map.controller.refreshes;
    expect(refreshes.single, {
      'type': 'view',
      'view': {'lng': homeView.lng, 'lat': homeView.lat, 'zoom': homeView.zoom},
    });

    // Refresh the overview, then refresh again after selecting a region.
    for (final revision in [null, 1]) {
      await map.show(restore: homeView, revision: revision);
      refreshes.clear();
      map.renderer = FakeGroundMap();
      await map.show(restore: homeView, revision: revision);
      expect(refreshes, [null]);
    }
  });

  testWidgets('a region selected before map readiness cancels restoration', (
    tester,
  ) async {
    final map = _Fixture(tester);
    await map.show(journey: regionBounds);
    await map.connect(ready: false);
    await map.show(restore: homeView);
    await map.show(restore: homeView, revision: 1);
    map.controller.push('readyForDisplay', 0);
    await tester.pumpAndSettle();
    expect(map.controller.commands.single['bounds'], isNotNull);
    expect(map.controller.refreshes, [null]);
  });

  testWidgets('an early platform error stays visible after load stop', (
    tester,
  ) async {
    final map = _Fixture(tester);
    await map.show();
    await map.connect(ready: false);
    final params = map.webView.platform.params;
    final url = WebUri('about:blank');
    params.onLoadStart!(map.native, url);
    map.controller.push('readyForDisplay', '');
    params.onLoadStop!(map.native, url);
    await tester.pumpAndSettle();
    expect(map.controller.scripts, isEmpty);
    expect(
      tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
      0,
    );
    await tester.pump(const Duration(seconds: 16));
    expect(find.byIcon(Icons.refresh_rounded), findsNothing);
  });

  testWidgets(
    'Achievements uses only finalized ground journeys and preserves the main layers',
    (tester) async {
      final (maps, mode, regions) = await showMap(tester, MapMode.timeMachine);
      final map = find.byType(BaseMapWebview);
      final state = tester.state(map);
      api.MapRendererProxy currentRenderer() =>
          tester.widget<BaseMapWebview>(map).mapRendererProxy;

      await tester.pumpAndSettle();
      expect(currentRenderer(), same(maps.timeline));
      mode.value = MapMode.achievements;
      await tester.pump();
      expect(tester.state(map), same(state));
      expect(currentRenderer(), same(maps.empty));
      regions.refresh();
      await tester.pumpAndSettle();
      expect(maps.requestedKinds, {JourneyKind.defaultKind});
      expect(currentRenderer(), same(maps.ground));

      mode.value = MapMode.normal;
      await tester.pumpAndSettle();
      expect(tester.state(map), same(state));
      final layers = tester.element(map).read<MainMapLayers>().selection;
      expect(layers.defaultKind, isFalse);
      expect(layers.flightKind, isTrue);
      expect(layers.currentJourney, isTrue);
      expect(currentRenderer(), same(maps.main));
    },
  );

  testWidgets('only Record handles taps on the shared map', (tester) async {
    final map = _Fixture(tester);
    var taps = 0;
    await map.show(recordTap: () => taps++);
    await map.connect();
    final state = tester.state(find.byType(InAppWebView));
    final bridge = map.controller;
    bridge.push('onMapTap');
    expect(taps, 1);
    bridge.scripts.clear();
    await map.show(); // Opening the overview has no region or camera request.
    expect(tester.state(find.byType(InAppWebView)), same(state));
    expect(bridge.scripts, contains(contains('setMapTapEnabled?.(false)')));
    expect(bridge.commands, isEmpty);
    await map.show(revision: 1);
    bridge.push('onMapTap');
    expect(taps, 1);
    expect(bridge.commands, hasLength(1));

    await map.show(recordTap: () => taps++);
    expect(bridge.scripts, contains(contains('setMapTapEnabled?.(true)')));
    bridge.push('onMapTap');
    expect(taps, 2);
  });

  testWidgets('back clears only the mask until the tab changes', (
    tester,
  ) async {
    final map = _Fixture(tester);
    await map.show(revision: 1);
    await map.connect();
    await map.show(revision: 1, hasRegion: false);
    final commands = map.controller.commands;
    expect(commands, hasLength(2));
    expect(commands.last['revision'], 1);
    expect(commands.last, containsPair('regionKey', isNull));
    expect(commands.last['bounds'], isNull);
    await map.show();
    expect(commands, hasLength(3));
    expect(commands.last['revision'], isNull);
    expect(commands.last['bounds'], isNull);
  });

  testWidgets('selection, padding changes and reloads respect manual panning', (
    tester,
  ) async {
    final map = _Fixture(tester);
    final commands = map.controller.commands;
    await map.show(revision: 1);
    await map.connect();
    expect(commands.single, {
      'document': 0,
      'generation': 1,
      'revision': 1,
      'regionKey': 'iso:1',
      'bounds': {'west': 120, 'south': 30, 'east': 121, 'north': 31},
      'padding': {'top': 0, 'right': 0, 'bottom': 300, 'left': 0},
    });
    await map.show(revision: 1, bottom: 200);
    expect(commands, hasLength(2));
    expect(commands.last['padding']['bottom'], 200);
    await map.show(revision: 2, bottom: 60);
    expect(commands, hasLength(3));
    expect(commands.last['padding']['bottom'], 60);
    expect(commands.last['regionKey'], commands.first['regionKey']);
    expect(commands.last['bounds'], isNotNull);
    await map.reload(0); // A delayed ready message from the old page.
    expect(commands, hasLength(3));
    map.controller.push('readyForDisplay', 1);
    await tester.pumpAndSettle();
    expect(commands.last['document'], 1);
    expect(
      commands.last['bounds'],
      isNotNull,
      reason: 'resume an interrupted fit',
    );
    map.controller.push('onMapMoved');
    await map.show(revision: 2, bottom: 80);
    expect(commands.last['padding']['bottom'], 80);
    expect(commands.last['bounds'], isNull, reason: 'resize after panning');
    await map.reload(2);
    expect(commands.last['document'], 2);
    expect(commands.last['regionKey'], 'iso:1');
    expect(commands.last['bounds'], isNull, reason: 'preserve manual panning');
    await map.show(revision: 3, bottom: 300);
    expect(commands.last['bounds'], isNotNull, reason: 'explicit card resize');
    expect(map.controller.refreshes, isEmpty);
  });

  testWidgets('loading a replacement keeps the previous map viewport', (
    tester,
  ) async {
    final map = _Fixture(tester);
    final commands = map.controller.commands;
    await map.show(revision: 1);
    await map.connect();
    await map.show(revision: 1, loading: true);
    expect(commands, hasLength(1));
    final request = WebResourceRequest(
      url: WebUri('memolanes://api/region?key=iso%3A1'),
    );
    final response = await map
        .webView
        .platform
        .params
        .onLoadResourceWithCustomScheme!(map.native, request);
    expect(response!.data, same(_outline.featureGeojson));
    await map.show(revision: 2);
    expect(commands.map((command) => command['revision']), [1, 2]);

    // A missing boundary or leaving the tab must still clear the old mask.
    await map.show(revision: 2, loading: true);
    await map.show();
    expect(commands, hasLength(3));
    expect(commands.last, containsPair('regionKey', isNull));
    final cleared = await map.webView.platform.params.shouldInterceptRequest!(
      map.native,
      WebResourceRequest(
        url: WebUri('https://memolanes.local/api/region?key=iso%3A1'),
      ),
    );
    expect(cleared!.statusCode, 404);
  });

  testWidgets(
    'clearing a pending selection does not block later journey fits',
    (tester) async {
      final map = _Fixture(tester);
      await map.show();
      await map.connect();
      final bridge = map.controller;
      final pending = Completer<bool>();
      bridge.nextReply = pending;
      await map.show(revision: 1);
      await map.show();
      expect(bridge.commands, hasLength(2));
      expect(bridge.commands.last, containsPair('regionKey', isNull));
      expect(bridge.commands.last['bounds'], isNull);
      expect(
        bridge.commands.last['generation'],
        greaterThan(bridge.commands.first['generation']),
      );
      pending.complete(false);
      await map.show(journey: regionBounds);
      expect(bridge.commands, hasLength(2));
      expect(bridge.refreshes.single, {
        'type': 'bounds',
        'bounds': {'west': 120, 'south': 30, 'east': 121, 'north': 31},
        'padding': {'top': 24, 'right': 24, 'bottom': 24, 'left': 24},
      });
    },
  );
}
