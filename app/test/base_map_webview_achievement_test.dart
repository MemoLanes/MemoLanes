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
import 'package:memolanes/src/rust/api/achievement.dart';
import 'package:memolanes/src/rust/api/api.dart' as api;
import 'package:memolanes/src/rust/frb_generated.dart';
import 'package:memolanes/src/rust/journey_header.dart';
import 'package:provider/provider.dart';

import 'support/fake_preferences.dart';
import 'support/localized_test_app.dart';
import 'support/no_location_gps.dart';

const _bounds = MapBounds(west: 120, south: 30, east: 121, north: 31);
const _feature = '{"type":"Feature","id":1,"properties":{},"geometry":null}';
const _outline = RegionGeometry(
  entityId: GeoEntityId(field0: 1),
  worldview: Worldview.iso,
  bounds: _bounds,
  featureGeojson: _feature,
);

class _Renderer extends Fake implements api.MapRendererProxy {}

class _MapApi extends Fake implements RustLibApi {
  final main = _Renderer();
  final timeline = _Renderer();
  final empty = _Renderer();
  final ground = _Renderer();
  final dates = <DateTime>[];
  final ranges = <(DateTime, DateTime, Set<JourneyKind>)>[];
  Set<JourneyKind>? requestedKinds;

  @override
  api.MapRendererProxy crateApiApiGetEmptyMapRendererProxy() => empty;

  @override
  Future<List<DateTime>> crateApiApiJourneyDates({
    Set<JourneyKind>? journeyKinds,
  }) async {
    requestedKinds = journeyKinds;
    return dates.toList();
  }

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
  Future<api.MapRendererProxy>
  crateApiApiGetMapRendererProxyForJourneyDateRange({
    required DateTime fromDateInclusive,
    required DateTime toDateInclusive,
    required Set<JourneyKind> journeyKinds,
  }) async {
    ranges.add((fromDateInclusive, toDateInclusive, journeyKinds));
    return journeyKinds.contains(JourneyKind.flight) ? timeline : ground;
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
  Completer<bool>? nextReply;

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
    const prefix = 'window.applyAchievementRegionCommand(';
    if (!source.startsWith(prefix)) return null;
    final command = jsonDecode(
      source.substring(prefix.length, source.length - 1),
    );
    commands.add(command);
    final reply = nextReply;
    nextReply = null;
    if (reply != null && !await reply.future) return false;
    return {
      'document': command['document'],
      'generation': command['generation'],
    };
  }
}

class _Fixture {
  _Fixture(this.tester) {
    addTearDown(gps.dispose);
  }

  final WidgetTester tester;
  final gps = NoLocationGps();
  final renderer = _Renderer();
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
  setUpAll(initializeTestLocalization);
  setUp(() async {
    await FakePreferences().install();
    InAppWebViewPlatform.instance = _Platform();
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
    'Achievements uses only saved ground journeys and preserves the main layers',
    (tester) async {
      final maps = _MapApi();
      RustLib.initMock(api: maps);
      addTearDown(RustLib.dispose);
      final journeys = JourneyFlowController();
      addTearDown(journeys.dispose);
      final regions = AchievementRegionExplorerController(
        loadRoot: () async => {},
      );
      addTearDown(regions.dispose);
      final mode = ValueNotifier(MapMode.timeMachine);
      addTearDown(mode.dispose);
      await pumpLocalizedApp(
        tester,
        MultiProvider(
          providers: [
            ChangeNotifierProvider<GpsManager>(create: (_) => _MapGps()),
            ChangeNotifierProvider(create: (_) => MainMapLayers()),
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
      final map = find.byType(BaseMapWebview);
      final state = tester.state(map);
      await tester.pumpAndSettle();
      expect(
        tester.widget<BaseMapWebview>(map).mapRendererProxy,
        same(maps.timeline),
      );
      maps.ranges.clear();
      mode.value = MapMode.achievements;
      await tester.pump();
      expect(tester.state(map), same(state));
      expect(
        tester.widget<BaseMapWebview>(map).mapRendererProxy,
        same(maps.empty),
      );
      regions.refresh();
      await tester.pumpAndSettle();
      expect(maps.requestedKinds, {JourneyKind.defaultKind});
      expect(maps.ranges, isEmpty);
      expect(
        tester.widget<BaseMapWebview>(map).mapRendererProxy,
        same(maps.empty),
      );

      final first = DateTime.utc(2020, 1, 1);
      final last = DateTime.utc(2026, 2, 1);
      maps.dates.addAll([last, first, DateTime.utc(2025)]);
      regions.refresh();
      await tester.pumpAndSettle();
      expect(maps.ranges.single.$1, first);
      expect(maps.ranges.single.$2, last);
      expect(maps.ranges.single.$3, {JourneyKind.defaultKind});
      expect(
        tester.widget<BaseMapWebview>(map).mapRendererProxy,
        same(maps.ground),
      );

      mode.value = MapMode.normal;
      await tester.pumpAndSettle();
      expect(tester.state(map), same(state));
      final layers = tester.element(map).read<MainMapLayers>().selection;
      expect(layers.defaultKind, isFalse);
      expect(layers.flightKind, isTrue);
      expect(layers.currentJourney, isTrue);
      expect(
        tester.widget<BaseMapWebview>(map).mapRendererProxy,
        same(maps.main),
      );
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
    expect(commands.last['featureGeoJson'], isNull);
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
    expect(commands.single['featureGeoJson'], _feature);
    expect(commands.single['bounds'], {
      'west': 120,
      'south': 30,
      'east': 121,
      'north': 31,
    });
    expect(commands.single['padding']['bottom'], 300);
    await map.show(revision: 1, bottom: 200);
    expect(commands, hasLength(2));
    expect(commands.last['padding']['bottom'], 200);
    await map.show(revision: 2, bottom: 60);
    expect(commands, hasLength(3));
    expect(commands.last['padding']['bottom'], 60);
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
    expect(commands.last['featureGeoJson'], _feature);
    expect(commands.last['bounds'], isNull, reason: 'preserve manual panning');
    await map.show(revision: 3, bottom: 300);
    expect(commands.last['bounds'], isNotNull, reason: 'explicit card resize');
    expect(
      map.controller.scripts.any((s) => s.contains('flyToBounds')),
      isFalse,
    );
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
    await map.show(revision: 2);
    expect(commands.map((command) => command['revision']), [1, 2]);

    // A missing boundary or leaving the tab must still clear the old mask.
    await map.show(revision: 2, loading: true);
    await map.show();
    expect(commands, hasLength(3));
    expect(commands.last['featureGeoJson'], isNull);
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
      expect(bridge.commands.last['featureGeoJson'], isNull);
      expect(bridge.commands.last['bounds'], isNull);
      expect(
        bridge.commands.last['generation'],
        greaterThan(bridge.commands.first['generation']),
      );
      pending.complete(false);
      await map.show(journey: _bounds);
      expect(bridge.commands, hasLength(2));
      expect(bridge.scripts.last, contains('flyToBounds({"west":120'));
    },
  );
}
