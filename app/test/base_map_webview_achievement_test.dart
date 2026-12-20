import 'dart:async';
import 'dart:convert';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memolanes/common/component/base_map_webview.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/src/rust/api/achievement.dart';
import 'package:memolanes/src/rust/api/api.dart' as api;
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
    WebMessage(data: jsonEncode(payload)),
    null,
    true,
    _Reply(),
  );

  @override
  Future<void> loadFile({required String assetFilePath}) async {
    push('readyForDisplay', 0);
  }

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
    InAppWebViewPlatform.instance = _Platform();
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

  Future<void> connect() async {
    webView.platform.params.onWebViewCreated!(native);
    await tester.pumpAndSettle();
  }

  Future<void> reload(int document) async {
    webView.platform.params.onLoadStop!(native, WebUri('about:blank'));
    controller.push('readyForDisplay', document);
    await tester.pumpAndSettle();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initializeTestLocalization);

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
    await FakePreferences().install();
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
