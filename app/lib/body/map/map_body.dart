import 'dart:async';
import 'dart:convert';

import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:json_annotation/json_annotation.dart';
import 'package:memolanes/body/achievement/achievement_region_explorer_controller.dart';
import 'package:memolanes/body/journey/journey_body.dart';
import 'package:memolanes/body/journey/list/journey_list_controller.dart'
    show JourneyDayMap;
import 'package:memolanes/body/map/overlay/journey_overlay.dart';
import 'package:memolanes/body/map/journey_flow_controller.dart';
import 'package:memolanes/body/map/main_map_updates.dart';
import 'package:memolanes/body/map/overlay/journey_detail_overlay.dart';
import 'package:memolanes/body/map/overlay/normal_map_overlay.dart';
import 'package:memolanes/body/map/overlay/time_machine_overlay.dart';
import 'package:memolanes/body/map/screenshot/map_screenshot_flow.dart';
import 'package:memolanes/body/map/screenshot/screenshot_composition.dart';
import 'package:memolanes/common/component/base_map_webview.dart';
import 'package:memolanes/common/app_layout.dart';
import 'package:memolanes/common/async_load_token.dart';
import 'package:memolanes/common/component/fading_overlay.dart';
import 'package:memolanes/common/component/map_controls/map_overlay_actions.dart';
import 'package:memolanes/common/component/map_controls/screenshot_button.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/common/component/map_overlay_panel.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/common/loading_manager.dart';
import 'package:memolanes/common/mmkv_util.dart';
import 'package:memolanes/common/utils.dart';
import 'package:memolanes/src/rust/journey_header.dart';
import 'package:memolanes/utils/nav_helper.dart';
import 'package:memolanes/src/rust/api/api.dart' as api;
import 'package:provider/provider.dart';

part 'map.g.dart';

enum MapMode {
  /// NormalMapOverlay
  normal,

  /// TimeMachineOverlay
  timeMachine,

  /// JourneyOverlay
  journeys,

  achievements,
}

enum RecordOverlay { normal, screenshot, hidden }

// TODO: `dart run build_runner build` is needed for generating `map.g.dart`,
// we should automate this.
@JsonSerializable()
class MapState {
  MapState(this.trackingMode, this.zoom, this.lng, this.lat, this.bearing);

  TrackingMode trackingMode;
  double zoom;
  double lng;
  double lat;
  double bearing;

  factory MapState.fromJson(Map<String, dynamic> json) =>
      _$MapStateFromJson(json);

  Map<String, dynamic> toJson() => _$MapStateToJson(this);
}

class MapBody extends StatefulWidget {
  const MapBody({
    super.key,
    this.mode = MapMode.normal,
    required this.journeys,
    this.achievement,
    required this.onMapAttributionChanged,
    this.recordOverlay = RecordOverlay.normal,
    this.onRecordMapTap,
  }) : assert((mode == MapMode.achievements) == (achievement != null));

  final MapMode mode;

  final JourneyFlowController journeys;
  final ({AchievementRegionExplorerController controller, Widget overlay})?
  achievement;
  final ValueChanged<bool> onMapAttributionChanged;
  final RecordOverlay recordOverlay;
  final VoidCallback? onRecordMapTap;

  @override
  State<StatefulWidget> createState() => MapBodyState();
}

class MapBodyState extends State<MapBody> with WidgetsBindingObserver {
  // Rust stores one listener. Keep it across MapBody recreations.
  static final Stream<api.MainMapUpdate> _mainMapChanges = api
      .subscribeToMainMapUpdates()
      .handleError((Object error) {
        log.warning('Main map change notifications failed: $error');
      })
      .asBroadcastStream();

  /// Main map proxy; initialized only here (main holds MapBody instance via
  /// GlobalKey).
  final _mapRendererProxy = api.getMapRendererProxyForMainMap();
  late final MainMapUpdates _mainMapUpdates;
  late final _emptyMap = api.getEmptyMapRendererProxy();
  // Journeys temporarily moves the shared WebView without changing this camera.
  MapView? _roughMapView;
  final _cameraRead = AsyncLoadToken();
  JourneyDayMap? _dayMap;
  MapView? _returnFromJourneys;
  final _detailPanelKey = GlobalKey<MapOverlayPanelState>();
  ({api.MapRendererProxy proxy, DateTimeRange range})? _timelineMap;
  TrackingMode _currentTrackingMode = TrackingMode.off;

  /// Map tracking controls only belong to Record mode. Other map tabs
  /// keep the current viewport but do not follow the user's live location.
  TrackingMode get _effectiveTrackingMode =>
      widget.mode == MapMode.normal ? _currentTrackingMode : TrackingMode.off;

  /// GlobalKey pins the main map WebView's State so map tab switches do not
  /// cause a mistaken rebuild and reload.
  final GlobalKey<BaseMapWebviewState> _mainMapKey =
      GlobalKey<BaseMapWebviewState>();
  bool _screenshotInProgress = false;

  bool get _canTakeScreenshot => switch (widget.mode) {
    MapMode.achievements => widget.achievement!.controller.canTakeScreenshot,
    MapMode.journeys =>
      !_cameraRead.hasActiveLoad &&
          widget.journeys.session != null &&
          widget.journeys.phase == JourneyPhase.viewing,
    MapMode.normal || MapMode.timeMachine => true,
  };

  bool get _isCurrentRoute => ModalRoute.of(context)?.isCurrent == true;

  Future<void> takeScreenshot() async {
    if (_screenshotInProgress || !_canTakeScreenshot || !_isCurrentRoute) {
      return;
    }
    final mode = widget.mode;
    final regions = widget.achievement?.controller;
    final selectedId = regions?.selectedId;
    setState(() => _screenshotInProgress = true);
    try {
      await showMapScreenshotPreview(
        context,
        map: _mainMapKey.currentState,
        isActive: () =>
            widget.mode == mode &&
            _isCurrentRoute &&
            _canTakeScreenshot &&
            widget.achievement?.controller.selectedId == selectedId,
        info: switch (mode) {
          MapMode.achievements => ScreenshotInfo.region(
            context,
            regions!.selectedEntity!,
            regions.worldviewId,
          ),
          MapMode.journeys => ScreenshotInfo.journey(
            context,
            widget.journeys.session!.journey,
          ),
          MapMode.timeMachine when _timelineMap != null =>
            ScreenshotInfo.timeRange(context, _timelineMap!.range),
          _ => null,
        },
      );
    } finally {
      if (mounted) setState(() => _screenshotInProgress = false);
    }
  }

  Future<String?>? getMapAttribution() =>
      _mainMapKey.currentState?.getMapAttribution();

  Future<void> _openJourneyDetails(JourneyHeader journey) async {
    try {
      await widget.journeys.open(journey);
    } catch (error, stackTrace) {
      log.error('Loading journey map failed: $error', stackTrace);
      if (!mounted) return;
      await showCommonDialog(
        context,
        context.tr('journey.editor.operation_failed'),
      );
    }
  }

  Future<void> _syncTrackingModeWithGpsManager() async {
    final enable = _effectiveTrackingMode != TrackingMode.off;
    final applied = await Provider.of<GpsManager>(
      context,
      listen: false,
    ).toggleMapTracking(enable);

    // When we requested tracking but GpsManager could not enable (e.g. no
    // permission), set UI and MMKV to off so we do not persist invalid state.
    if (enable && !applied && mounted) {
      setState(() => _currentTrackingMode = TrackingMode.off);
      _saveMapState();
    }
  }

  Future<void> _trackingModeButton() async {
    final newMode = _currentTrackingMode == TrackingMode.off
        ? TrackingMode.displayAndTracking
        : TrackingMode.off;
    if (newMode != TrackingMode.off) {
      if (!await checkAndRequestPermission()) {
        return;
      }
    }
    if (!mounted) return;
    setState(() {
      _currentTrackingMode = newMode;
    });
    await _syncTrackingModeWithGpsManager();
    _saveMapState();
  }

  @override
  void initState() {
    super.initState();
    _loadMapState();
    WidgetsBinding.instance.addObserver(this);
    _mainMapUpdates = MainMapUpdates(
      _mainMapChanges,
      () {
        final map = _mainMapKey.currentState;
        if (map != null &&
            identical(map.widget.mapRendererProxy, _mapRendererProxy)) {
          unawaited(map.checkMapData());
        }
      },
      active:
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
    );
  }

  @override
  void dispose() {
    _cameraRead.invalidate();
    _mainMapUpdates.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _saveMapState();
    super.dispose();
  }

  // The last idle event can predate a pan while tiles are loading.
  Future<void> _captureReturnView() async {
    final token = _cameraRead.begin();
    final view = await _mainMapKey.currentState?.getCurrentMapView();
    if (!_cameraRead.finish(token)) return;
    setState(() => _roughMapView = view ?? _roughMapView);
    if (view != null) _saveMapState();
  }

  @override
  void didUpdateWidget(covariant MapBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mode == widget.mode) return;
    _returnFromJourneys = null;
    if (widget.mode == MapMode.journeys) {
      unawaited(_captureReturnView());
    } else if (oldWidget.mode == MapMode.journeys) {
      // Leaving before the read finishes means no preview has moved the map.
      if (!_cameraRead.hasActiveLoad) _returnFromJourneys = _roughMapView;
      _cameraRead.invalidate();
    }
    _dayMap = null;
    final gpsManager = Provider.of<GpsManager>(context, listen: false);
    if (widget.mode != MapMode.normal) {
      gpsManager.toggleMapTracking(false);
    } else {
      _syncTrackingModeWithGpsManager();
    }
  }

  @override
  void deactivate() {
    Provider.of<GpsManager>(context, listen: false).toggleMapTracking(false);
    super.deactivate();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final gpsManager = Provider.of<GpsManager>(context, listen: false);
    switch (state) {
      case AppLifecycleState.resumed:
        _syncTrackingModeWithGpsManager();
        _mainMapUpdates.resume();
        break;

      case AppLifecycleState.paused:
        gpsManager.toggleMapTracking(false);
        _mainMapUpdates.pause();
        break;

      default:
        _mainMapUpdates.pause();
        break;
    }
  }

  void _saveMapState() {
    final mapView = _roughMapView;
    if (mapView == null) return;

    final mapState = MapState(
      _currentTrackingMode,
      mapView.zoom,
      mapView.lng,
      mapView.lat,
      0,
    );

    MMKVUtil.putString(MMKVKey.mainMapState, jsonEncode(mapState.toJson()));
  }

  void _loadMapState() {
    MapView mapView = (lat: 0, lng: 0, zoom: 2);
    TrackingMode trackingMode = _currentTrackingMode;
    final mapStateString = MMKVUtil.getString(MMKVKey.mainMapState);
    if (mapStateString.isNotEmpty) {
      try {
        final mapState = MapState.fromJson(jsonDecode(mapStateString));
        trackingMode = mapState.trackingMode;
        mapView = (lat: mapState.lat, lng: mapState.lng, zoom: mapState.zoom);
      } catch (_) {
        // best effort
      }
    }
    setState(() {
      _roughMapView = mapView;
      _currentTrackingMode = trackingMode;
    });
    _syncTrackingModeWithGpsManager();
  }

  void _handleRecordMapTap() {
    final loading = GlobalLoadingManager.instance;
    if (_screenshotInProgress ||
        loading.isLoading ||
        loading.isNavigationBlocked ||
        !_isCurrentRoute) {
      return;
    }
    widget.onRecordMapTap?.call();
  }

  Widget _buildMapLayer() {
    // After Time Machine date selection: reuse same WebView, only swap proxy;
    // didUpdateWidget triggers refreshMapData(), no full page reload.
    final layout = AppLayoutScope.of(context);
    final session = widget.journeys.session;
    final journeyMap = _cameraRead.hasActiveLoad
        ? null
        : session?.mapData ?? _dayMap;
    final previewingDay = session == null && journeyMap != null;
    final split = journeyMap == null ? null : layout.mapPanelSplit;
    final regions = widget.achievement?.controller;
    final proxy = switch (widget.mode) {
      MapMode.normal => _mapRendererProxy,
      MapMode.achievements => regions!.groundMap ?? _emptyMap,
      MapMode.timeMachine => _timelineMap?.proxy ?? _mapRendererProxy,
      MapMode.journeys => journeyMap?.$1 ?? _emptyMap,
    };
    return BaseMapWebview(
      key: _mainMapKey,
      mapRendererProxy: proxy,
      initialMapView: _roughMapView,
      flyToBounds: journeyMap?.$2,
      boundsPadding: previewingDay
          ? layout.pickerFitPadding(collapsed: widget.journeys.pickerCollapsed)
          : split?.mapPadding,
      achievementRegion: regions == null || regions.cameraRevision == 0
          ? null
          : (
              revision: regions.cameraRevision,
              outline: regions.outline,
              loading: regions.isGeometryLoading,
              padding: layout.pickerFitPadding(collapsed: regions.collapsed),
            ),
      flyToView: _returnFromJourneys,
      overlayPanel: session != null && split == null ? _detailPanelKey : null,
      onMapAttributionChanged: widget.onMapAttributionChanged,
      trackingMode: _effectiveTrackingMode,
      onMapTap: widget.mode == MapMode.normal && widget.onRecordMapTap != null
          ? _handleRecordMapTap
          : null,
      onRoughMapViewUpdate: (roughMapView) {
        if (widget.mode == MapMode.journeys) return;
        _roughMapView = roughMapView;
        _saveMapState();
      },
      onMapMoved: () {
        if (widget.mode == MapMode.normal &&
            _currentTrackingMode == TrackingMode.displayAndTracking) {
          setState(() {
            _currentTrackingMode = TrackingMode.displayOnly;
          });
          _syncTrackingModeWithGpsManager();
          _saveMapState();
        }
      },
    );
  }

  MapScreenshotButton _screenshotButton() => MapScreenshotButton(
    busy: _screenshotInProgress,
    onPressed: takeScreenshot,
  );

  Widget _buildOverlay(MapMode mode) {
    switch (mode) {
      case MapMode.normal:
        return NormalMapOverlay(
          showUpdateBanner: true,
          trackingMode: _effectiveTrackingMode,
          onTrackingPressed: _trackingModeButton,
        );
      case MapMode.timeMachine:
        return TimeMachineOverlay(
          onJourneyRangeLoaded: (proxy, range) {
            setState(() => _timelineMap = (proxy: proxy, range: range));
          },
        );
      case MapMode.achievements:
        return widget.achievement!.overlay;
      case MapMode.journeys:
        final session = widget.journeys.session;
        return JourneyOverlay(
          controller: widget.journeys,
          detail: session == null
              ? null
              : JourneyDetailOverlay(
                  key: ValueKey(session.journey.id),
                  controller: widget.journeys,
                  panelKey: _detailPanelKey,
                  screenshotAction: _canTakeScreenshot
                      ? _screenshotButton()
                      : null,
                ),
          child: JourneyBody(
            onJourneySelected: _openJourneyDetails,
            onDayMap: (map) => setState(() => _dayMap = map),
            refreshRevision: widget.journeys.pickerRevision,
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final mode = widget.mode;

    final children = <Widget>[
      _buildMapLayer(),
      if (mode == MapMode.normal) ...[
        FadingOverlay(
          child: widget.recordOverlay == RecordOverlay.normal
              ? _buildOverlay(mode)
              : null,
        ),
        FadingOverlay(
          child: widget.recordOverlay == RecordOverlay.screenshot
              ? MapOverlayActions(actions: [_screenshotButton()])
              : null,
        ),
      ] else
        _buildOverlay(mode),
      if ((mode == MapMode.timeMachine || mode == MapMode.achievements) &&
          _canTakeScreenshot)
        MapOverlayActions(actions: [_screenshotButton()]),
    ];

    return Stack(children: children);
  }
}
