import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';

import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:memolanes/common/gps_manager.dart';
import 'package:memolanes/common/log.dart';
import 'package:memolanes/common/map_fog_style.dart';
import 'package:memolanes/common/map_style_store.dart';
import 'package:memolanes/common/map_webview_resources.dart';
import 'package:memolanes/common/component/map_overlay_panel.dart';
import 'package:memolanes/common/app_layout.dart';
import 'package:memolanes/common/mmkv_util.dart';
import 'package:memolanes/src/rust/api/achievement.dart' show RegionGeometry;
import 'package:memolanes/src/rust/api/api.dart' as api;
import 'package:memolanes/src/rust/utils.dart' as rust_utils show MapBounds;
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

typedef MapView = ({double lng, double lat, double zoom});
typedef MapBounds = rust_utils.MapBounds;

typedef BaseMapJavaScriptMessageHandler = void Function(String message);

class BaseMapJavaScriptChannel {
  final String name;
  final BaseMapJavaScriptMessageHandler onMessageReceived;

  const BaseMapJavaScriptChannel({
    required this.name,
    required this.onMessageReceived,
  });
}

enum TrackingMode { displayAndTracking, displayOnly, off }

class BaseMapWebview extends StatefulWidget {
  final api.MapRendererProxy mapRendererProxy;
  final MapView? initialMapView;
  final MapBounds? initialMapBounds;
  final EdgeInsets? boundsPadding;
  final ValueChanged<bool>? onMapAttributionChanged;

  /// Reuse the existing panel's current footprint when fitting map bounds.
  final GlobalKey<MapOverlayPanelState>? overlayPanel;
  final MapBounds? flyToBounds;
  final MapView? flyToView;

  /// An empty outline clears the mask. Leaving achievements also releases the
  /// viewport padding. The journey camera is independent of region fits.
  final ({
    int revision,
    RegionGeometry? outline,
    bool loading,
    EdgeInsets padding,
  })?
  achievementRegion;
  final TrackingMode trackingMode;
  final bool isEditor;
  final void Function()? onMapMoved;
  final VoidCallback? onMapTap;
  final void Function(MapView)? onRoughMapViewUpdate;
  final void Function(int)? onMapZoomChanged;
  final List<BaseMapJavaScriptChannel> extraJavaScriptChannels;

  const BaseMapWebview({
    super.key,
    required this.mapRendererProxy,
    this.initialMapView,
    this.initialMapBounds,
    this.boundsPadding,
    this.onMapAttributionChanged,
    this.overlayPanel,
    this.flyToBounds,
    this.flyToView,
    this.achievementRegion,
    this.trackingMode = TrackingMode.off,
    this.isEditor = false,
    this.onMapMoved,
    this.onMapTap,
    this.onRoughMapViewUpdate,
    this.onMapZoomChanged,
    this.extraJavaScriptChannels = const [],
  });

  @override
  State<StatefulWidget> createState() => BaseMapWebviewState();
}

class BaseMapWebviewState extends State<BaseMapWebview> {
  static const _webGlRecoveryWindow = Duration(minutes: 1);
  static const _maxWebGlRecoveryReloads = 2;

  InAppWebViewController? _webViewController;
  late GpsManager _gpsManager;
  bool _readyForDisplay = false;
  Timer? _startupTimer;
  bool _offerRetry = false;
  bool _reloadInProgress = false;
  bool _pendingMapDataSync = false;
  bool _mapSyncScheduled = false;
  AppLayout? _mapLayout;
  int _mapDocument = 0;
  int _regionGeneration = 0;
  bool _userMovedRegion = false;

  EdgeInsets get _boundsPadding =>
      widget.overlayPanel?.currentState?.mapFitPadding ??
      widget.boundsPadding ??
      const EdgeInsets.all(24);

  MapBounds? get _cameraBounds =>
      widget.flyToBounds ??
      (widget.overlayPanel != null ? widget.initialMapBounds : null);

  // Bounds and panel measurements must belong to the same completed layout.
  // Coalesce a target change and a physical viewport change into one move.
  void _scheduleMapSync() {
    if (_mapSyncScheduled) return;
    _mapSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _mapSyncScheduled = false;
      if (!mounted) return;
      unawaited(_syncMapDataAndCamera());
    });
  }

  final List<DateTime> _webGlRecoveryReloads = [];

  late final MapFogStyle _selectedMapFogStyle = _loadMapFogStyleFromStorage();

  // Dev server URL for loading map webview from a local dev server.
  // Usage: flutter run --dart-define=DEV_SERVER=http://ip:port
  static const _devServer = String.fromEnvironment('DEV_SERVER');

  // It is rough because we don't update it frequently.
  MapView? _currentRoughMapView;

  Future<void> runJavaScript(String javaScript) async {
    await _webViewController?.evaluateJavascript(source: javaScript);
  }

  /// Export only the map canvas, without Flutter controls or system chrome.
  Future<({Uint8List png, Size logicalSize})> captureScreenshot() async {
    final controller = _webViewController;
    if (controller == null || !_readyForDisplay) {
      throw StateError('Map is not ready for a screenshot');
    }
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) {
      throw StateError('Map layout is unavailable');
    }
    final logicalSize = box.size;
    final waitForCamera = widget.achievementRegion?.outline != null;
    final result = await controller
        .callAsyncJavaScript(
          functionBody:
              'return await window.captureMapScreenshot($waitForCamera);',
        )
        .timeout(const Duration(seconds: 20));
    final value = result?.value;
    const prefix = 'data:image/png;base64,';
    if (result?.error != null ||
        value is! String ||
        !value.startsWith(prefix)) {
      throw StateError('Map screenshot failed: ${result?.error}');
    }
    // The map can still resize during a fold or rotation.
    if (!box.attached || box.size != logicalSize) {
      throw StateError('Map resized during screenshot');
    }
    return (
      png: base64Decode(value.substring(prefix.length)),
      logicalSize: logicalSize,
    );
  }

  Future<String?> getMapAttribution() async {
    final controller = _webViewController;
    if (controller == null || !_readyForDisplay) return null;
    try {
      final result = await controller.evaluateJavascript(
        source: 'window.getMapAttribution?.() ?? null',
      );
      return result as String?;
    } catch (error, stackTrace) {
      log.error(
        '[base_map_webview] Reading map attribution failed: $error',
        stackTrace,
      );
      return null;
    }
  }

  /// Read the live camera before opening a journey, including recent gestures
  /// that have not reached the throttled map-view callback yet.
  Future<MapView?> getCurrentMapView() async {
    final controller = _webViewController;
    if (controller == null || !_readyForDisplay) return _currentRoughMapView;
    try {
      final result = await controller.evaluateJavascript(
        source: 'getCurrentMapView()',
      );
      final view = jsonDecode(result as String);
      return (
        lng: (view['lng'] as num).toDouble(),
        lat: (view['lat'] as num).toDouble(),
        zoom: (view['zoom'] as num).toDouble(),
      );
    } catch (error, stackTrace) {
      log.error(
        '[base_map_webview] Reading map view failed: $error',
        stackTrace,
      );
      return _currentRoughMapView;
    }
  }

  void _setStateIfMounted(VoidCallback fn) {
    if (!mounted) return;
    setState(fn);
  }

  @override
  void didUpdateWidget(BaseMapWebview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.onMapTap != null) != (widget.onMapTap != null)) {
      unawaited(_syncMapTapListener());
    }
    // An in-flight replacement is not a clear. Keep the current viewport
    // until the next boundary is ready, even when loading takes several frames.
    if (widget.achievementRegion != oldWidget.achievementRegion &&
        widget.achievementRegion?.loading != true) {
      _userMovedRegion = false;
      unawaited(_syncAchievementRegion());
    }
    if (oldWidget.trackingMode != widget.trackingMode) {
      if (widget.trackingMode == TrackingMode.off) {
        _hideLocationMarker();
      } else {
        _updateLocationMarker();
      }
    }

    if (oldWidget.mapRendererProxy != widget.mapRendererProxy ||
        oldWidget.flyToBounds != widget.flyToBounds ||
        (widget.overlayPanel != null &&
            oldWidget.initialMapBounds != widget.initialMapBounds) ||
        oldWidget.flyToView != widget.flyToView ||
        oldWidget.boundsPadding != widget.boundsPadding ||
        oldWidget.overlayPanel != widget.overlayPanel) {
      _scheduleMapSync();
    }
  }

  Future<void> _syncMapTapListener() async {
    if (!mounted || !_readyForDisplay) return;
    try {
      await runJavaScript(
        'window.setMapTapEnabled?.(${widget.onMapTap != null});',
      );
    } catch (error, stackTrace) {
      log.error(
        '[base_map_webview] Updating map tap listener failed: $error',
        stackTrace,
      );
    }
  }

  static Map<String, double>? _boundsParams(MapBounds? bounds) => bounds == null
      ? null
      : {
          'west': bounds.west,
          'south': bounds.south,
          'east': bounds.east,
          'north': bounds.north,
        };

  static Map<String, double> _paddingParams(EdgeInsets padding) {
    return {
      'top': padding.top,
      'right': padding.right,
      'bottom': padding.bottom,
      'left': padding.left,
    };
  }

  /// Send a replacement or clear immediately, even if the last reply is
  /// pending. MapLibre uses the generation to reject out-of-order commands.
  Future<void> _syncAchievementRegion({bool retryClear = true}) async {
    final controller = _webViewController;
    if (controller == null || !_readyForDisplay) return;
    final document = _mapDocument;
    final generation = ++_regionGeneration;
    final region = widget.achievementRegion;
    final outline = region?.outline;
    // An acknowledgement only means JS accepted the command. A reload can
    // interrupt its animation, so refit unless the user moved the camera.
    final command = jsonEncode({
      'document': document,
      'generation': generation,
      'revision': region?.revision,
      'featureGeoJson': outline?.featureGeojson,
      'bounds': _boundsParams(_userMovedRegion ? null : outline?.bounds),
      'padding': _paddingParams(region?.padding ?? EdgeInsets.zero),
    });
    bool isCurrent() =>
        mounted && document == _mapDocument && generation == _regionGeneration;
    try {
      final reply = await controller
          .evaluateJavascript(
            source: 'window.applyAchievementRegionCommand($command)',
          )
          .timeout(const Duration(seconds: 2));
      if (!isCurrent()) return;
      if (reply is! Map ||
          reply['document'] != document ||
          reply['generation'] != generation) {
        throw StateError('Achievement region command not acknowledged');
      }
    } catch (error, stackTrace) {
      if (!isCurrent()) return;
      log.error('[base_map_webview] Region sync failed: $error', stackTrace);
      if (outline == null && retryClear) {
        unawaited(_syncAchievementRegion(retryClear: false));
      }
    }
  }

  /// Switch the renderer data and move the existing MapLibre map to a journey.
  /// The WebView and its WebGL context stay mounted throughout the transition.
  Future<void> _syncMapDataAndCamera() async {
    final controller = _webViewController;
    if (!mounted || controller == null || !_readyForDisplay) {
      _pendingMapDataSync = true;
      return;
    }
    _pendingMapDataSync = false;
    final view = widget.flyToView;
    final boundsJson = jsonEncode(_boundsParams(_cameraBounds));
    final paddingJson = jsonEncode(_paddingParams(_boundsPadding));
    final viewJson = view == null
        ? 'null'
        : jsonEncode({'lng': view.lng, 'lat': view.lat, 'zoom': view.zoom});
    try {
      await controller.evaluateJavascript(
        source:
            '''
        if (typeof refreshMapData === 'function') refreshMapData();
        if ($boundsJson !== null && typeof flyToBounds === 'function') {
          flyToBounds($boundsJson, $paddingJson);
        } else if ($viewJson !== null && typeof flyToView === 'function') {
          flyToView($viewJson);
        }
      ''',
      );
    } catch (error, stackTrace) {
      log.error('[base_map_webview] Map data sync failed: $error', stackTrace);
    }
  }

  /// A version check can recover a failed first frame.
  Future<void> checkMapData() async {
    if (!mounted) return;
    try {
      await runJavaScript('window.checkMapData?.();');
    } catch (error, stackTrace) {
      log.error('[base_map_webview] Version check failed: $error', stackTrace);
    }
  }

  @override
  void initState() {
    super.initState();
    _gpsManager = Provider.of<GpsManager>(context, listen: false);
    _gpsManager.addListener(_updateLocationMarker);
    _currentRoughMapView = widget.initialMapView;
  }

  @override
  void dispose() {
    _startupTimer?.cancel();
    _gpsManager.removeListener(_updateLocationMarker);
    _webViewController = null;
    super.dispose();
  }

  void _updateLocationMarker() {
    if (!mounted || widget.trackingMode == TrackingMode.off) return;

    // Prefer the live position; fall back to the OS-cached last known
    // location so the marker shows up immediately on cold start while the
    // GPS stream is still acquiring its first fix.
    final position =
        _gpsManager.latestPosition ?? _gpsManager.lastKnownPosition;
    final controller = _webViewController;
    if (position != null && controller != null) {
      unawaited(
        controller.evaluateJavascript(
          source:
              '''
        if (typeof updateLocationMarker === 'function') {
          updateLocationMarker(
            ${position.longitude}, 
            ${position.latitude}, 
            true, 
            ${widget.trackingMode == TrackingMode.displayAndTracking}
          );
        }
      ''',
        ),
      );
    } else if (position == null) {
      _hideLocationMarker();
    }
  }

  void _hideLocationMarker() {
    final controller = _webViewController;
    if (controller == null) return;
    unawaited(
      controller.evaluateJavascript(
        source: '''
        if (typeof updateLocationMarker === 'function') {
          updateLocationMarker(0, 0, false);
        }
      ''',
      ),
    );
  }

  Future<void> _onWebViewCreated(InAppWebViewController controller) async {
    if (!mounted) return;
    _webViewController = controller;

    WebMessageListener mapListener(
      String name, {
      bool Function(WebMessage?)? accept,
      required OnPostMessageCallback onPostMessage,
    }) => WebMessageListener(
      jsObjectName: name,
      allowedOriginRules: {'*'},
      onPostMessage: (message, origin, isMainFrame, reply) {
        if (!mounted || !isMainFrame || accept?.call(message) == false) return;
        onPostMessage(message, origin, isMainFrame, reply);
      },
    );

    // Add web message listeners (JS channels) before loading the page.
    // These create window.channelName.postMessage(str) objects on the JS side,
    // matching the calling convention of webview_flutter's addJavaScriptChannel.
    await Future.wait([
      if (widget.onMapAttributionChanged != null)
        controller.addWebMessageListener(
          mapListener(
            'onMapAttributionChanged',
            onPostMessage: (message, sourceOrigin, isMainFrame, replyProxy) {
              widget.onMapAttributionChanged?.call(message?.data == 'true');
            },
          ),
        ),
      controller.addWebMessageListener(
        mapListener(
          'onMapTap',
          accept: (_) => _readyForDisplay,
          onPostMessage: (message, sourceOrigin, isMainFrame, replyProxy) {
            widget.onMapTap?.call();
          },
        ),
      ),
      controller.addWebMessageListener(
        mapListener(
          'onMapMoved',
          accept: (_) => _readyForDisplay,
          onPostMessage: (message, sourceOrigin, isMainFrame, replyProxy) {
            if (widget.achievementRegion?.outline != null) {
              _userMovedRegion = true;
            }
            widget.onMapMoved?.call();
          },
        ),
      ),
      controller.addWebMessageListener(
        mapListener(
          'readyForDisplay',
          // A late message from the previous page must not finish a reload.
          // Early platform errors can arrive before the document ID is set.
          accept: (message) =>
              !_readyForDisplay &&
              (message?.data == '$_mapDocument' || message?.data == ''),
          onPostMessage: (message, sourceOrigin, isMainFrame, replyProxy) {
            _startupTimer?.cancel();
            final recoveredAfterReload = _reloadInProgress;
            _reloadInProgress = false;
            _updateLocationMarker();
            _setStateIfMounted(() {
              _readyForDisplay = true;
              _offerRetry = false;
            });
            unawaited(_syncMapTapListener());
            if (_pendingMapDataSync) unawaited(_syncMapDataAndCamera());
            if (widget.achievementRegion?.outline != null) {
              unawaited(_syncAchievementRegion());
            }
            if (recoveredAfterReload) {
              log.info('[base_map_webview] Map ready after WebView reload');
            }
          },
        ),
      ),
      controller.addWebMessageListener(
        mapListener(
          'onWebGLContextEvent',
          onPostMessage: (message, sourceOrigin, isMainFrame, replyProxy) {
            final data = message?.data;
            _handleWebGlContextEvent(data is String ? data : data.toString());
          },
        ),
      ),
      controller.addWebMessageListener(
        mapListener(
          'onMapViewChanged',
          onPostMessage: (message, sourceOrigin, isMainFrame, replyProxy) {
            final data = message?.data;
            if (data is String) {
              _handleMapViewPush(data);
            }
          },
        ),
      ),
      controller.addWebMessageListener(
        mapListener(
          'onMapZoomChanged',
          onPostMessage: (message, sourceOrigin, isMainFrame, replyProxy) {
            final data = message?.data;
            if (data is String) {
              _handleMapZoomPush(data);
            }
          },
        ),
      ),
      for (final channel in widget.extraJavaScriptChannels)
        controller.addWebMessageListener(
          WebMessageListener(
            jsObjectName: channel.name,
            allowedOriginRules: {'*'},
            onPostMessage: (message, sourceOrigin, isMainFrame, replyProxy) {
              if (!mounted) return;
              final data = message?.data;
              channel.onMessageReceived(
                data is String ? data : data.toString(),
              );
            },
          ),
        ),
    ]);

    if (!mounted) return;

    // Load the page after listeners are registered. Platform-specific asset
    // mechanics are isolated in MapWebViewResources.
    if (_devServer.isNotEmpty) {
      final pageUrl = _devServer.endsWith('/')
          ? '${_devServer}index.html'
          : '$_devServer/index.html';
      log.info('[base_map_webview] Loading map page: $pageUrl');
      await controller.loadUrl(urlRequest: URLRequest(url: WebUri(pageUrl)));
    } else {
      log.info('[base_map_webview] Loading bundled map page');
      await MapWebViewResources.load(controller, 'index.html');
    }
  }

  Future<void> _injectApiEndpoint() async {
    if (!mounted) return;
    final controller = _webViewController;
    if (controller == null) return;

    final mapView = _currentRoughMapView;
    final bounds = widget.flyToBounds ?? widget.initialMapBounds;
    final boundsPadding = _boundsPadding;

    final style = MapStyleStore.instance.selected;
    final mapStyle = style.mapLibreStyle;
    final useAppMapboxToken =
        !style.isCustom &&
        mapStyle is String &&
        mapStyle.startsWith('mapbox://');
    final accessKey = useAppMapboxToken ? api.getMapboxAccessToken() : null;
    final fogStyle = _selectedMapFogStyle;
    final params = <String, Object?>{
      'achievement_map_document': _mapDocument,
      'cgi_endpoint': MapWebViewResources.apiEndpoint,
      'map_style': mapStyle,
      'custom_basemap': style.isCustom,
      'attribution_label': context.tr(
        'general.map_settings.basemaps.attribution',
      ),
      'fog_style': fogStyle.id,
      'fog_density': style.fogOpacityByStyle[fogStyle] ?? 0.50,
      'access_key': accessKey,
      'lng': mapView?.lng,
      'lat': mapView?.lat,
      'zoom': mapView?.zoom,
      'west': bounds?.west,
      'south': bounds?.south,
      'east': bounds?.east,
      'north': bounds?.north,
      'fit_padding_top': boundsPadding.top,
      'fit_padding_right': boundsPadding.right,
      'fit_padding_bottom': boundsPadding.bottom,
      'fit_padding_left': boundsPadding.left,
      'editor': widget.isEditor,
      'zoom_in_on_tap_drag_up': Platform.isIOS,
      // Flutter pushes edits to the home map and the editor.
      'disable_auto_refresh': true,
    };
    await controller.evaluateJavascript(
      source:
          '''
      document.documentElement.classList.toggle('hide-map-attribution', ${widget.onMapAttributionChanged != null});
      window.EXTERNAL_PARAMS = ${jsonEncode(params)};
      
      // Check if JS is ready and trigger initialization if so
      if (typeof window.SETUP_PENDING !== 'undefined' && window.SETUP_PENDING) {
        console.log("JS already ready, triggering initialization");
        if (typeof trySetup === 'function') {
          trySetup();
        }
      } else {
        console.log("JS not ready yet, params stored for later");
      }
    ''',
    );

    debugPrint('Initialization completed');
  }

  MapFogStyle _loadMapFogStyleFromStorage() {
    final id = MMKVUtil.getStringOpt(MMKVKey.mapFogMode);
    return MapFogStyle.findById(id);
  }

  void _handleMapViewPush(String message) {
    try {
      final map = jsonDecode(message);

      double readNum(dynamic v, String key) {
        if (v is num) return v.toDouble();
        throw StateError('Invalid $key: $v');
      }

      final mapView = (
        lng: readNum(map['lng'], 'lng'),
        lat: readNum(map['lat'], 'lat'),
        zoom: readNum(map['zoom'], 'zoom'),
      );

      if (mapView != _currentRoughMapView) {
        _currentRoughMapView = mapView;
        widget.onRoughMapViewUpdate?.call(mapView);
      }
    } catch (e) {
      log.error('[base_map_webview] invalid mapView push: $message, error=$e');
    }
  }

  void _handleMapZoomPush(String message) {
    try {
      final int? zoom = int.tryParse(message);

      if (zoom == null) {
        log.error('[base_map_webview] zoom is not a valid integer: $message');
        return;
      }

      widget.onMapZoomChanged?.call(zoom);
    } catch (e) {
      log.error('[base_map_webview] error parsing zoom: $message, error=$e');
    }
  }

  void _handleWebGlContextEvent(String message) {
    try {
      final decoded = jsonDecode(message);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('expected a JSON object');
      }

      final state = decoded['state'];
      if (state == 'lost') {
        log.warning('[base_map_webview] WebGL context lost: $message');

        final view = decoded['view'];
        if (view is Map<String, dynamic>) {
          // Preserve the camera at the point of failure so a fallback reload
          // comes back at the same location.
          _handleMapViewPush(jsonEncode(view));
        }

        unawaited(_reloadAfterWebGlContextLoss());
        return;
      }

      if (state == 'restored') {
        log.info('[base_map_webview] WebGL context restored: $message');
        return;
      }

      log.warning('[base_map_webview] Unknown WebGL context event: $message');
    } catch (e) {
      log.error(
        '[base_map_webview] Invalid WebGL context event: $message, error=$e',
      );
    }
  }

  // Offer a retry without interrupting a slow first frame.
  void _watchStartup() {
    _startupTimer?.cancel();
    if (_offerRetry) _setStateIfMounted(() => _offerRetry = false);
    _startupTimer = Timer(const Duration(seconds: 15), () {
      if (!_readyForDisplay) _setStateIfMounted(() => _offerRetry = true);
    });
  }

  Future<void> _reloadAfterWebGlContextLoss() async {
    if (!mounted || _reloadInProgress) return;

    final now = DateTime.now();
    _webGlRecoveryReloads.removeWhere(
      (attempt) => now.difference(attempt) >= _webGlRecoveryWindow,
    );

    if (_webGlRecoveryReloads.length >= _maxWebGlRecoveryReloads) {
      log.error(
        '[base_map_webview] WebGL context recovery reload suppressed: '
        'already attempted $_maxWebGlRecoveryReloads times within '
        '${_webGlRecoveryWindow.inSeconds}s',
      );
      return;
    }

    _webGlRecoveryReloads.add(now);
    log.warning(
      '[base_map_webview] Reloading WebView after WebGL context loss '
      '(attempt ${_webGlRecoveryReloads.length}/$_maxWebGlRecoveryReloads)',
    );

    await _reloadMap();
  }

  Future<void> _reloadMap() async {
    final controller = _webViewController;
    if (!mounted || controller == null) return;
    _reloadInProgress = true;
    setState(() => _readyForDisplay = false);
    _watchStartup();
    try {
      await controller.reload();
    } catch (error, stackTrace) {
      _startupTimer?.cancel();
      _reloadInProgress = false;
      _setStateIfMounted(() => _offerRetry = true);
      log.error('[base_map_webview] Reload failed: $error', stackTrace);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.overlayPanel != null) {
      final layout = AppLayoutScope.of(context);
      if (_mapLayout case final previous?) {
        if (_cameraBounds != null && !layout.hasSameMapViewport(previous)) {
          _scheduleMapSync();
        }
      }
      _mapLayout = layout;
    }
    return Stack(
      children: [
        InAppWebView(
          key: const ValueKey('map_webview'),
          initialSettings: InAppWebViewSettings(
            topScrollEdgeEffectHidden: true,
            javaScriptEnabled: true,
            useShouldOverrideUrlLoading: true,
            allowFileAccessFromFileURLs: true,
            allowUniversalAccessFromFileURLs: true,
            resourceCustomSchemes: ['memolanes'],
            // Skip the Android → Dart round trip for ordinary map resources.
            shouldInterceptRequestUrlPrefixes: [
              MapWebViewResources.androidApiRequestPrefix,
            ],
            webViewAssetLoader: MapWebViewResources.createAssetLoader(),
          ),
          onWebViewCreated: (controller) {
            _onWebViewCreated(controller);
          },
          onContentSizeChanged: (controller, oldSize, newSize) {
            // Native WebView resizing can finish after Flutter's layout frame.
            // Fit again once the map can use the new content dimensions.
            if (oldSize != newSize &&
                _readyForDisplay &&
                _cameraBounds != null) {
              _scheduleMapSync();
              WidgetsBinding.instance.ensureVisualUpdate();
            }
          },
          // iOS: intercept custom scheme requests (memolanes://)
          onLoadResourceWithCustomScheme: (controller, request) async {
            if (!mounted) return null;
            return MapWebViewResources.loadApiResource(
              widget.mapRendererProxy,
              request.url,
            );
          },
          // Android: intercept URL pattern requests (https://memolanes.local/api/)
          shouldInterceptRequest: (controller, request) async {
            if (!mounted) return null;
            return MapWebViewResources.interceptApiRequest(
              widget.mapRendererProxy,
              request.url,
            );
          },
          shouldOverrideUrlLoading: (controller, navigationAction) async {
            if (!mounted) {
              return NavigationActionPolicy.CANCEL;
            }
            final url = navigationAction.request.url;
            if (url == null) {
              return NavigationActionPolicy.CANCEL;
            }
            final scheme = url.scheme;
            if (scheme == 'about') {
              return NavigationActionPolicy.ALLOW;
            }
            if (MapWebViewResources.owns(url)) {
              return NavigationActionPolicy.ALLOW;
            }
            if (_devServer.isNotEmpty &&
                url.toString().startsWith(_devServer)) {
              return NavigationActionPolicy.ALLOW;
            }
            launchUrl(
              Uri.parse(url.toString()),
              mode: LaunchMode.externalApplication,
            );
            return NavigationActionPolicy.CANCEL;
          },
          onLoadStart: (controller, url) {
            if (!mounted) return;
            widget.onMapAttributionChanged?.call(false);
            if (!_readyForDisplay) _watchStartup();
          },
          onLoadStop: (controller, url) {
            if (!mounted) return;
            _mapDocument++;
            if (_readyForDisplay) setState(() => _readyForDisplay = false);
            debugPrint('Page finished loading: $url');
            _injectApiEndpoint();
          },
          onReceivedError: (controller, request, error) async {
            if (!mounted) return;
            final host = request.url.host;
            if (host != 'events.mapbox.com') {
              log.error(
                '[base_map_webview] Resource load failed on $host (${error.type})',
              );
            }
          },
          onWebContentProcessDidTerminate: (_) async {
            if (!mounted) return;
            log.warning(
              '[base_map_webview] Web content process terminated; reloading WebView',
            );
            await _reloadMap();
          },
        ),
        IgnorePointer(
          ignoring: true,
          child: AnimatedOpacity(
            opacity: !_readyForDisplay ? 1 : 0.0,
            duration: const Duration(milliseconds: 200),
            child: Container(
              color: Color.fromARGB(255, 118, 116, 114),
              width: double.infinity,
              height: double.infinity,
            ),
          ),
        ),
        if (!_readyForDisplay && _offerRetry)
          Center(
            child: IconButton.filled(
              tooltip: MaterialLocalizations.of(context)
                  .refreshIndicatorSemanticLabel,
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _reloadMap,
            ),
          ),
        // This is to prevent actions to iOS home indicator affects the
        // underlying webview. (e.g. back to home gesture moves the map)
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: MediaQuery.of(context).padding.bottom,
          child: PointerInterceptor(
            intercepting: Platform.isIOS,
            child: const ColoredBox(color: Colors.transparent),
          ),
        ),
      ],
    );
  }
}
