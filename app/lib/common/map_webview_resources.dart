import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:memolanes/src/rust/api/achievement.dart' show RegionGeometry;
import 'package:memolanes/src/rust/api/api.dart' as api;
import 'package:memolanes/src/rust/renderer/internal_server.dart';

extension MapRegionResource on RegionGeometry {
  String get regionKey => '${worldview.name}:${entityId.field0}';
}

/// Serves bundled map assets, region outlines and Rust API resources.
///
/// Android needs WebViewAssetLoader's virtual HTTPS origin for MapLibre module
/// workers, while WKWebView can load the same bundle directly from Flutter
/// assets. The platform difference stays isolated in this adapter.
class MapWebViewResources {
  MapWebViewResources._();

  static const _assetRoot = 'assets/map_webview';
  static const _androidAssetDomain = 'appassets.androidplatform.net';
  static const _androidAssetBaseUrl =
      'https://$_androidAssetDomain/assets/flutter_assets/$_assetRoot/';

  static WebViewAssetLoader? createAssetLoader() {
    if (!Platform.isAndroid) return null;
    return WebViewAssetLoader(
      domain: _androidAssetDomain,
      pathHandlers: [AssetsPathHandler(path: '/assets/')],
    );
  }

  static Future<void> load(
    InAppWebViewController controller,
    String fileName,
  ) async {
    if (Platform.isAndroid) {
      await controller.loadUrl(
        urlRequest: URLRequest(url: WebUri('$_androidAssetBaseUrl$fileName')),
      );
      return;
    }

    await controller.loadFile(assetFilePath: '$_assetRoot/$fileName');
  }

  static bool owns(WebUri url) => Platform.isAndroid
      ? url.toString().startsWith(_androidAssetBaseUrl)
      : url.scheme == 'file';

  static const androidApiEndpoint = 'https://memolanes.local/api';
  static const androidApiRequestPrefix = '$androidApiEndpoint/';
  static final _apiPathPrefix = RegExp(r'^/?(api/)?');
  static String get apiEndpoint =>
      Platform.isIOS ? 'memolanes://api' : androidApiEndpoint;

  static Future<WebviewResponse> _request(
    api.MapRendererProxy proxy,
    WebUri url,
    RegionGeometry? outline,
  ) async {
    final path = url.path.replaceFirst(_apiPathPrefix, '');
    if (path != 'region') {
      return proxy.handleRequest(path: path, queryParams: url.queryParameters);
    }
    final bytes =
        outline != null && url.queryParameters['key'] == outline.regionKey
        ? outline.featureGeojson
        : null;
    return WebviewResponse(
      status: bytes == null ? 404 : 200,
      contentType: 'application/geo+json',
      body: bytes ?? Uint8List(0),
      headers: const {'Cache-Control': 'no-store'},
    );
  }

  static Map<String, String> _headers(WebviewResponse response) => {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Expose-Headers': 'X-Tile-Version, X-Not-Modified',
    'Content-Type': response.contentType,
    ...response.headers,
  };

  static Future<CustomSchemeResponse> loadApiResource(
    api.MapRendererProxy proxy,
    WebUri url, {
    RegionGeometry? outline,
  }) async {
    final response = await _request(proxy, url, outline);
    return CustomSchemeResponse(
      data: response.body,
      contentType: response.contentType,
      contentEncoding: 'utf-8',
      statusCode: response.status,
      headers: _headers(response),
    );
  }

  static Future<WebResourceResponse?> interceptApiRequest(
    api.MapRendererProxy proxy,
    WebUri url, {
    RegionGeometry? outline,
  }) async {
    if (!url.toString().startsWith(androidApiRequestPrefix)) return null;
    final response = await _request(proxy, url, outline);
    return WebResourceResponse(
      data: response.body,
      contentType: response.contentType,
      contentEncoding: 'utf-8',
      statusCode: response.status,
      reasonPhrase: switch (response.status) {
        200 => 'OK',
        304 => 'Not Modified',
        404 => 'Not Found',
        _ => 'Internal Server Error',
      },
      headers: _headers(response),
    );
  }
}
