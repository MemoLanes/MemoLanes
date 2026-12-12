# Journey Kernel Library


```
⚠️ When making changes to this library, remember to run `just pre-build` in the `app` folder.
This ensures the frontend assets are up to date before building the app.
```

This library is used to render journey bitmaps in the app. It supports both native and WASM.

## JavaScript APIs

> 📖 For the most up-to-date API definitions, refer to [`static/flutter-bridge.ts`](static/flutter-bridge.ts).

| API | Description | Parameters | Return Value |
|-----|-------------|------------|--------------|
| `window.updateLocationMarker(lng, lat, show, flyto)` | Updates the current location marker | `lng`: longitude (number)<br>`lat`: latitude (number)<br>`show`: visibility (boolean, default: true)<br>`flyto`: animate to location (boolean, default: false) | void |
| `window.getCurrentMapView()` | Gets current map position | none | `{lng: number, lat: number, zoom: number}` (JSON string) |
| `window.checkMapData()` | Checks for changed tile versions after an edit | none | void |
| `window.refreshMapData()` | Forces fresh data after changing the map source | none | `Promise<boolean \| null>` |

### Initialization Parameters

> 📖 For the most up-to-date parameter definitions, refer to the `ExternalParams` interface in [`static/params.ts`](static/params.ts).

Parameters can be provided in two ways - what matters is that `window.EXTERNAL_PARAMS` gets populated before `trySetup()` is called:

**1. URL Hash (for web development)**

```
https://example.com/#cgi_endpoint=.&lng=100.0&lat=30.0&zoom=19&map_style=https://...
```

If `window.EXTERNAL_PARAMS` is empty when the page initializes, the hash will be parsed automatically.

**2. Flutter JS Injection (for production)**

Flutter injects parameters via JavaScript after page load, then calls `trySetup()`:

```javascript
window.EXTERNAL_PARAMS = {
  cgi_endpoint: "flutter://TileProviderChannel",
  disable_auto_refresh: true,
  // ... other params
};
trySetup();
```

See [`static/index.ts`](static/index.ts) for the complete setup flow.

**Available Parameters:**

All parameters are optional except `cgi_endpoint` which is required.

| Parameter | Description | Type | Default |
|-----------|-------------|------|---------|
| `cgi_endpoint` | CGI endpoint URL | string | Required |
| `access_key` | Token used to resolve `mapbox://` resource URLs when provided | string | - |
| `lng` | Initial longitude | number | 0 |
| `lat` | Initial latitude | number | 0 |
| `zoom` | Initial zoom level | number | 2 |
| `disable_auto_refresh` | Disable periodic version checks when the host sends change notifications | boolean | `false` |
| `render` | Render method | `'canvas'` | `'canvas'` |
| `map_style` | MapLibre style URL or inline style | string or object | OpenFreeMap Liberty |
| `custom_basemap` | Whether Flutter selected a custom basemap | boolean | `false` |
| `fog_style` | Fog palette ID (`dark` or `light`) | string | `dark` |
| `fog_density` | Fog density (0-1) | number | Style default (0.5 dark, 0.6 light) |
| `projection` | Map projection | `'mercator'` \| `'globe'` | `'globe'` |
| `debug` | Show debug panel | `'true'` \| `'false'` | `'false'` |

Flutter stores the selection in MMKV's `mapStyle`: a built-in ID or
`custom:<id>`. Custom configurations are stored separately in
`Settings.custom_basemaps` as a `styles` array inside a JSON object; their IDs
have no `custom:` prefix. When the map opens,
MapLibre loads either the selected style URL or the inline raster style Flutter
builds from a raster tile template. Custom styles should use absolute resource
URLs.
Flutter supplies its built-in token only for non-custom `mapbox://` styles.
Standalone browser callers can pass `access_key` explicitly; without it,
Mapbox resource URLs are left unchanged.
MapLibre's attribution control collects visible source attribution from the
style or TileJSON. The Flutter home map shows its Data Source button when
attribution is available and reads the credits, including links, on demand.
Built-in styles retry every eight seconds while the placeholder is active.
If a custom style fails, the saved selection is kept and the user can reopen
the map or choose another style.

## Web Development

The webpack project contains two special files that is handled differently in development and production:

- `journey_bitmap.bin`
- `token.json`

These two files are statically generated in dev mode, but will be hosted dynamically in production.

### Development

Run the development server from `app/journey_kernel`:

```bash
yarn dev
```

This performs an initial debug WASM build and starts the webpack development server. JavaScript and TypeScript changes are rebuilt automatically.

Rust source files are not watched automatically. After changing Rust code in `app/journey_kernel`, run the following command in another terminal:

```bash
yarn wasm:dev
```

Webpack will detect the regenerated files in `pkg` and refresh the bundle.

#### Testing with Flutter App

To test the webpack dev server with the Flutter app (useful for hot-reload during web development):

```bash
flutter run --dart-define=DEV_SERVER=http://<your-ip>:8080
```

This will make the app load the map webview from the dev server instead of the bundled assets.

**Enabling Debug Panel in Flutter:**

To enable the frontend debug panel when running in Flutter, set `debug: "true"` in the `window.EXTERNAL_PARAMS` object in `base_map_webview.dart`:

```dart
window.EXTERNAL_PARAMS = {
  // ... other params ...
  debug: "true",
};
```

#### Testing with Rust Demo Server

The Rust demo server only handles dynamic requests (e.g., tile data). You need to host the static resources separately with the webpack development server.

1. Start the webpack development server by running `yarn dev` in the `app/journey_kernel` folder.
2. After modifying Journey Kernel Rust code, run `yarn wasm:dev` in `app/journey_kernel` to regenerate the WASM package.
3. Start the Rust demo server in the `app/rust` folder:

```bash
cargo run --example server
```

By default, the server assumes static resources are available at `http://localhost:8080`. You can override this with the `DEV_SERVER` environment variable:

```bash
DEV_SERVER=http://localhost:8080 cargo run --example server
```

The Rust demo server logic is the same as the one in the app. You may check the file at `app/rust/src/renderer/map_server.rs`.

### Production Build

To generate the production build for the Flutter app:

```bash
# In the app folder
just pre-build
```

This command will:
1. Run `yarn build` to compile the release WASM package into `pkg` and generate the production webpack bundle in `dist`
2. Copy the assets to Flutter's `assets/map_webview` folder
3. Generate the FRB code

## Tile data and renderer backends

`layer-config.ts` registers the renderer and its tile decoder. The renderer
selects the viewport range and creates a new layer when the style changes.
Canvas uses 512-pixel tiles up to source zoom 13.

`JourneyTileProvider` checks versions and discards obsolete responses.
It can retain one superseded source for up to two seconds if its estimated
size fits 16 MiB. A matching viewport can reuse it after a version check.
Disposal releases both active and retained sources.

Flutter calls `checkMapData()` after edits and layer changes. Switching the
map source requires `refreshMapData()` because different sources can share a
version number.

## Tests

Run `just journey-kernel-test` from `app` to build the WASM bindings and run
both Rust (including the WASM-facing pixel queries) and frontend tests. After
`yarn wasm:dev` or `yarn build`, `yarn test` runs the frontend suite alone.
The provider integration tests use the generated WASM package and deferred
backends to exercise stale responses, disposal and version negotiation.


### Polar maps

The tile API accepts `plane=mercator`, `plane=north`, or `plane=south`; omitted
`plane` means Mercator. Each plane has an independent cache version, and polar
requests stay within their finite square chart instead of wrapping longitude.
The Rust GPX example can serve these endpoints with `--gpx` (see
[the examples](../rust/examples/README.md)).

Globe navigation preserves polar destinations and fits polar journey bounds
without Mercator clipping. The shared source sampling policy also retains
visible lower-latitude detail while the camera moves toward a pole.
Canvas draws Mercator and polar track pixels through the same rasterizer. On a
globe, a continuous image mesh joins all three charts at the Mercator limits;
CPU projection keeps positions precise near the poles, and a WebGL shader places
the Canvas images on the globe. Flat maps retain the MapLibre Canvas source.

Each cap downloads independently, retains its previous image while loading,
and rejects stale responses after a camera change, forced refresh or disposal.
Polar image dimensions are bounded to 2048 pixels per side.
Mercator requests are clipped to their latitude band and bounded to the tile
endpoint's 20-by-20 limit; polar-only views skip them. The first display waits
for image coverage of every visible plane, while hidden caps can keep loading.
Explicit refreshes wait for both the Mercator and polar update pipelines.

After building WASM, run `yarn test:browser` for navigation, Canvas pixel and
asynchronous update regressions. See [browser tests](tests/browser/README.md) and
[the performance benchmark](benchmark/README.md) for their separate purposes.
