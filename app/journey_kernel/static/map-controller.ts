/**
 * MapController - Centralized map management
 *
 * This module encapsulates all map-centric logic:
 * - Map instance creation and configuration
 * - Journey layer management (switching between rendering modes)
 * - JourneyTileProvider management
 * - ReactiveParams hooks for map-related properties
 * - Map style management and retry logic
 */

import * as maplibregl from "maplibre-gl";
import type {
  Map as MaplibreMap,
  MapContextEvent,
  RequestTransformFunction,
  ResourceType,
  LngLatLike,
  LngLatBoundsLike,
  JumpToOptions,
  EaseToOptions,
  FlyToOptions,
  FitBoundsOptions,
  PaddingOptions,
} from "maplibre-gl";
import "maplibre-gl/dist/maplibre-gl.css";
import {
  isMapboxURL,
  transformMapboxUrl,
} from "maplibregl-mapbox-request-transformer";
import { AVAILABLE_LAYERS, type ReactiveParams } from "./params";
import { JourneyTileProvider } from "./journey-tile-provider";
import { getFogStyle } from "./fog-style";
import { detectMapLocale, type MapLocale } from "./map-locale";
import { transformStyleWithProjection } from "./utils";
import { JOURNEY_LAYER_ID } from "./layers/journey-layer-interface";
import type { JourneyLayer } from "./layers/journey-layer-interface";
import { MAX_MAP_ZOOM } from "./layer-config";
import { waitForRenderedFrame } from "./display-ready";
import { prepareAchievementRegionStyle } from "./achievement-region-overlay";
import { captureMapScreenshot } from "./map-screenshot";
import {
  PLACEHOLDER_STYLE_METADATA_KEY,
  StyleLoadRetry,
} from "./style-load-retry";

import {
  createPolarCameraConstrain,
  resolvePolarGlobeLock,
} from "./polar-camera-policy";
import { getPolarBoundsCamera } from "./polar-camera-bounds";
const DATA_POLL_INTERVAL_MS = 1_000;

interface WebGLContextMessageChannel {
  postMessage: (message: string) => void;
}

declare global {
  interface Window {
    onWebGLContextEvent?: WebGLContextMessageChannel;
  }
}

maplibregl.setWorkerUrl(
  new URL("./maplibre-gl-worker.js", window.location.href).toString(),
);

/**
 * Configuration options for MapController
 */
export interface MapControllerConfig {
  /** Container element ID for the map */
  containerId: string;
  attributionLabel?: string;
  zoomInOnTapDragUp?: boolean;
  /** ReactiveParams instance with validated parameters */
  params: ReactiveParams;
  /**
   * Disable Mapdata automatic render loop.
   * Default: false
   */
  DisableAutoRefresh?: boolean;
}

/**
 * MapController manages the MapLibre map instance and related components
 */
export class MapController {
  private map: MaplibreMap;
  private params: ReactiveParams;
  private readonly mapLocale: MapLocale;
  private DisableAutoRefresh: boolean;
  private currentJourneyLayer: JourneyLayer | null = null;
  private journeyTileProvider: JourneyTileProvider | null = null;
  private styleLoadRetry: StyleLoadRetry | null = null;
  private pollIntervalId: ReturnType<typeof setInterval> | null = null;
  private polarGlobeLocked = false;
  private polarCameraTargetLatitude: number | null = null;
  private originalBoundsPadding: PaddingOptions | null = null;
  private webGLContextLost = false;
  private webGLContextLossCount = 0;
  private webGLContextLostAt: number | null = null;

  constructor(config: MapControllerConfig) {
    this.params = config.params;
    this.mapLocale = detectMapLocale();
    this.DisableAutoRefresh = config.DisableAutoRefresh ?? false;
    this.polarGlobeLocked = resolvePolarGlobeLock(
      this.params.projection,
      this.params.initialBounds
        ? (this.params.initialBounds.south + this.params.initialBounds.north) /
            2
        : this.params.lat,
      false,
    );

    // Build transform request function for Mapbox styles
    const transformRequest = this.buildTransformRequest();

    // Create the map instance
    this.map = new maplibregl.Map({
      container: config.containerId,
      center: [this.params.lng, this.params.lat],
      zoom: this.params.zoom,
      bounds:
        this.params.initialBounds && !this.polarGlobeLocked
          ? [
              [this.params.initialBounds.west, this.params.initialBounds.south],
              [this.params.initialBounds.east, this.params.initialBounds.north],
            ]
          : undefined,
      fitBoundsOptions:
        this.params.initialBounds && !this.polarGlobeLocked
          ? {
              padding: this.params.initialBoundsPadding,
              maxZoom: MAX_MAP_ZOOM,
              duration: 0,
            }
          : undefined,
      maxZoom: MAX_MAP_ZOOM,
      transformConstrain: this.polarGlobeLocked
        ? createPolarCameraConstrain(0, MAX_MAP_ZOOM)
        : null,
      style: {
        version: 8,
        metadata: { [PLACEHOLDER_STYLE_METADATA_KEY]: true },
        sources: {},
        layers: [
          {
            id: "background",
            type: "background",
            paint: {
              "background-color": "#e8e4df", // Light beige background contrasting black universe
            },
          },
        ],
        projection: {
          type: this.polarGlobeLocked
            ? "vertical-perspective"
            : this.params.projection,
        },
      },
      // TODO: maplibre brings more canvas settings, we may fine tune them later
      canvasContextAttributes: {
        antialias: true,
      },
      transformRequest,
      pitchWithRotate: false,
      touchPitch: false,
      attributionControl: { compact: true },
      locale: config.attributionLabel
        ? { "AttributionControl.ToggleAttribution": config.attributionLabel }
        : undefined,
    });
    this.applyPolarCameraConstraint();

    // Disable rotation controls
    this.map.dragRotate.disable();
    this.map.touchZoomRotate.disableRotation();

    if (config.zoomInOnTapDragUp) {
      // MapLibre's public zoom rate also affects pinch zoom.
      const tapDragZoom = this.map.touchZoomRotate._tapDragZoom;
      if (typeof tapDragZoom?.setZoomRate === "function") {
        tapDragZoom.setZoomRate(-1);
      } else {
        console.warn(
          "[MapController] MapLibre tap-and-drag zoom rate is unavailable",
        );
      }
    }

    this.map.on("move", () => this.updatePolarProjectionMode());
    this.map.on("moveend", () => {
      this.polarCameraTargetLatitude = null;
      this.updatePolarProjectionMode();
    });
    this.map.on("idle", () => this.updatePolarProjectionMode());
    if (this.params.initialBounds && this.polarGlobeLocked) {
      const bounds = this.params.initialBounds;
      // The built-in initial-bounds path shares Mercator's polar clipping.
      // Run our spherical fit before initialize() starts loading journey data.
      this.map.once("load", () =>
        this.fitBounds(
          [
            [bounds.west, bounds.south],
            [bounds.east, bounds.north],
          ],
          {
            padding: this.params.initialBoundsPadding,
            maxZoom: MAX_MAP_ZOOM,
            duration: 0,
          },
        ),
      );
    }
    this.setupWebGLContextMonitoring();
  }

  private readonly handleWebGLContextLost = (event: MapContextEvent): void => {
    // Ignore duplicate notifications for the same loss. The native side
    // should issue only one WebView reload attempt.
    if (this.webGLContextLostAt !== null) return;

    this.webGLContextLossCount++;
    this.webGLContextLostAt = Date.now();
    this.webGLContextLost = true;
    // MapLibre can already have detached the mesh. The layer still owns
    // the tile provider callback, which survives a context restoration.
    this.currentJourneyLayer?.remove();
    this.currentJourneyLayer = null;
    this.reportWebGLContextEvent("lost", event.originalEvent.statusMessage);
  };

  private readonly handleWebGLContextRestored = (
    event: MapContextEvent,
  ): void => {
    const elapsedMs =
      this.webGLContextLostAt === null
        ? undefined
        : Date.now() - this.webGLContextLostAt;

    this.webGLContextLostAt = null;
    this.webGLContextLost = false;

    // MapLibre fires this after creating the replacement painter, but before
    // its asynchronously restored style is guaranteed to accept custom
    // layers. The styledata handler remains the single rebuild point.
    this.currentJourneyLayer = null;

    // This is useful for browser diagnostics. The Flutter app reloads the
    // complete WebView immediately on context loss because MapLibre cannot
    // restore custom layers reliably.
    this.map.resize();
    this.map.triggerRepaint();
    this.reportWebGLContextEvent(
      "restored",
      event.originalEvent.statusMessage,
      elapsedMs,
    );
  };

  /**
   * Observe MapLibre's public context events. Flutter uses the lost event to
   * reload the complete WebView; restored remains useful in browser tooling
   * and when no Flutter channel is installed.
   */
  private setupWebGLContextMonitoring(): void {
    this.map.on("webglcontextlost", this.handleWebGLContextLost);
    this.map.on("webglcontextrestored", this.handleWebGLContextRestored);
  }

  private reportWebGLContextEvent(
    state: "lost" | "restored",
    statusMessage: string,
    elapsedMs?: number,
  ): void {
    const center = this.map.getCenter();
    const canvas = this.map.getCanvas();
    const payload = {
      state,
      timestamp: new Date().toISOString(),
      lossCount: this.webGLContextLossCount,
      elapsedMs,
      statusMessage: statusMessage || undefined,
      renderMode: this.params.renderMode,
      view: {
        lng: Number(center.lng.toFixed(6)),
        lat: Number(center.lat.toFixed(6)),
        zoom: Number(this.map.getZoom().toFixed(2)),
      },
      canvas: {
        width: canvas.width,
        height: canvas.height,
        clientWidth: canvas.clientWidth,
        clientHeight: canvas.clientHeight,
        devicePixelRatio: window.devicePixelRatio || 1,
      },
    };
    const message = JSON.stringify(payload);

    if (state === "lost") {
      console.warn(`[MapController] WebGL context lost: ${message}`);
    } else {
      console.log(`[MapController] WebGL context restored: ${message}`);
    }

    try {
      window.onWebGLContextEvent?.postMessage(message);
    } catch (error) {
      console.warn(
        "[MapController] Failed to report WebGL context event to Flutter:",
        error,
      );
    }
  }

  /**
   * Build the transform request function for Mapbox URL transformation
   */
  private buildTransformRequest(): RequestTransformFunction {
    return (url: string, resourceType?: ResourceType) => {
      return this.params.accessKey && isMapboxURL(url)
        ? transformMapboxUrl(url, resourceType as any, this.params.accessKey)
        : { url };
    };
  }

  /**
   * Initialize the map controller
   * This sets up the tile provider, layers, and event handlers
   *
   * @returns Promise that resolves when initialization is complete
   */
  async initialize(): Promise<void> {
    return new Promise((resolve) => {
      this.map.on("load", async () => {
        // Create JourneyTileProvider (it registers its own hooks for renderMode)
        this.journeyTileProvider = new JourneyTileProvider(
          this.map,
          this.params,
        );

        // Register hooks for reactive property changes
        this.registerParamsHooks();

        // Create and initialize journey layer with selected rendering mode
        this.currentJourneyLayer = this.switchRenderingLayer();

        // Handle style changes to maintain journey layer position
        this.setupStyleDataHandler();

        // Set up polling for tile updates
        if (!this.DisableAutoRefresh) {
          this.pollIntervalId = setInterval(
            () => this.journeyTileProvider?.pollForJourneyUpdates(false),
            DATA_POLL_INTERVAL_MS,
          );
        }

        // Apply the actual map style (deferred until journey layer is added)
        if (!this.params.customBasemap) {
          this.styleLoadRetry = new StyleLoadRetry(
            this.map,
            () => this.applyMapStyle(),
            () => !this.webGLContextLost,
          );
        }
        this.applyMapStyle();

        // The provider has already started loading. Let the basemap load
        // overlap tile-buffer preparation before waiting for the initial data.
        await this.journeyTileProvider.waitForTileBufferUpdate();
        console.log("initial tile buffer loaded");

        // Workaround: WebView may report stale GL surface dimensions
        // when the app starts, causing the canvas to
        // initialize at the wrong size. This blocks until the canvas matches
        // the container, keeping the Flutter overlay visible during the fix.
        await this.ensureCorrectCanvasDimensions();

        resolve();
      });
    });
  }

  /**
   * Get the underlying MapLibre map instance
   */
  getMap(): MaplibreMap {
    return this.map;
  }

  cancelCamera({ keepPadding = false } = {}): void {
    this.map.stop();
    this.polarCameraTargetLatitude = null;
    if (!keepPadding) this.restoreBoundsPadding();
  }

  captureScreenshot(): Promise<string> {
    return captureMapScreenshot(this.map);
  }

  /** Prepare the spherical camera before MapLibre computes a destination.
   * Mercator animation helpers clamp polar coordinates during interpolation,
   * even when a custom transform constraint preserves the original target. */
  jumpTo(options: JumpToOptions): MaplibreMap {
    this.restoreBoundsPadding();
    this.preparePolarCamera(options.center);
    return this.map.jumpTo(options);
  }

  easeTo(options: EaseToOptions): MaplibreMap {
    this.restoreBoundsPadding();
    this.preparePolarCamera(options.center);
    return this.map.easeTo(options);
  }

  flyTo(options: FlyToOptions): MaplibreMap {
    this.restoreBoundsPadding();
    this.preparePolarCamera(options.center);
    return this.map.flyTo(options);
  }

  fitBounds(bounds: LngLatBoundsLike, options?: FitBoundsOptions): MaplibreMap {
    // Consecutive absolute fits must start at the current viewport, without
    // snapping the globe back to the middle of the screen between selections.
    if (options?.absolutePadding) {
      this.originalBoundsPadding ??= this.map.getPadding();
    } else {
      this.restoreBoundsPadding();
    }
    this.preparePolarCamera(
      maplibregl.LngLatBounds.convert(bounds).getCenter(),
    );
    if (this.params.projection === "globe") {
      const camera = getPolarBoundsCamera(this.map, bounds, options);
      if (camera) {
        this.originalBoundsPadding ??= this.map.getPadding();
        const movement = { ...options, ...camera };
        return options?.linear
          ? this.map.easeTo(movement)
          : this.map.flyTo(movement);
      }
    }
    return this.map.fitBounds(bounds, options);
  }

  setTemporaryBoundsPadding(padding: PaddingOptions): void {
    this.originalBoundsPadding ??= this.map.getPadding();
    this.map.setPadding(padding);
  }

  private restoreBoundsPadding(): void {
    if (!this.originalBoundsPadding) return;
    const padding = this.originalBoundsPadding;
    this.originalBoundsPadding = null;
    this.map.setPadding(padding);
  }

  private preparePolarCamera(center?: LngLatLike): void {
    if (this.params.projection !== "globe" || !this.map.getStyle()) return;
    // Finish the previous camera before its moveend can clear the new target.
    this.map.stop();
    this.polarCameraTargetLatitude = center
      ? maplibregl.LngLat.convert(center).lat
      : this.map.getCenter().lat;
    this.setPolarGlobeLock(
      resolvePolarGlobeLock(
        this.params.projection,
        Math.max(
          Math.abs(this.polarCameraTargetLatitude),
          Math.abs(this.map.getCenter().lat),
        ),
        this.polarGlobeLocked,
      ),
    );
  }

  /** Wait for a displayable frame from whichever renderer is currently active. */
  waitForDisplay(): Promise<void> {
    return waitForRenderedFrame(this.map, () => {
      const layer = this.currentJourneyLayer;
      return (
        !this.webGLContextLost &&
        !!this.map.getLayer(JOURNEY_LAYER_ID) &&
        layer !== null &&
        layer.isReadyForDisplay()
      );
    });
  }

  /**
   * Get the ReactiveParams instance
   */
  getParams(): ReactiveParams {
    return this.params;
  }

  /**
   * Get the JourneyTileProvider instance
   */
  getTileProvider(): JourneyTileProvider | null {
    return this.journeyTileProvider;
  }

  /**
   * Disable periodic journey-data polling.
   *
   * This can be called before initialization to prevent the polling timer from
   * being created, or afterwards to stop an existing timer.
   */
  disableAutoRefresh(): void {
    this.DisableAutoRefresh = true;
    this.clearAutoRefreshInterval();
  }

  /**
   * Refresh map data by forcing a tile buffer update
   * This is called when the underlying data has changed (e.g., new journey data imported)
   * @returns Promise<boolean | null> - true if data was updated, false if no change, null on error
   */
  async refreshMapData(): Promise<boolean | null> {
    if (!this.journeyTileProvider) {
      console.warn(
        "[MapController] Cannot refresh: tile provider not initialized",
      );
      return null;
    }
    console.log("[MapController] Refreshing map data");
    return await this.journeyTileProvider.pollForJourneyUpdates(true);
  }

  /**
   * Switch between rendering layers based on current params.renderMode
   * This handles cleanup of the old layer and creation of a new one
   *
   * @returns The newly created journey layer instance
   */
  private switchRenderingLayer(): JourneyLayer | null {
    // MapLibre restores its style before it creates the replacement painter.
    // During that window, styledata and reactive hooks must not initialize a
    // custom layer against the context that has just been lost.
    if (this.webGLContextLost) {
      this.currentJourneyLayer = null;
      return null;
    }
    if (!this.journeyTileProvider || !this.hasUsableStyle()) {
      return null;
    }

    let renderingMode = this.params.renderMode;

    if (!AVAILABLE_LAYERS[renderingMode]) {
      console.warn(
        `Rendering mode '${renderingMode}' not available, using canvas instead.`,
      );
      renderingMode = "canvas";
      // Note: We don't update params.renderMode here to avoid recursive hook calls
    }

    // Clean up existing layer if present
    if (this.currentJourneyLayer) {
      this.currentJourneyLayer.remove();
    }

    // Resolve a private copy of the selected palette. Density is a runtime
    // override (debug panel), so update the RGBA value directly before passing
    // it to the layer; the canonical palette remains unchanged.
    const LayerClass = AVAILABLE_LAYERS[renderingMode].layerClass;
    const fogStyle = getFogStyle(this.params.fogStyle);
    fogStyle.rgba[3] = this.params.fogDensity;

    const newLayer = new LayerClass(
      this.map,
      this.journeyTileProvider!,
      undefined, // use default layerId
      fogStyle.rgba,
    );
    newLayer.initialize();

    this.currentJourneyLayer = newLayer;
    return newLayer;
  }

  /**
   * Register hooks on ReactiveParams to handle property changes
   * These hooks automatically respond to changes in rendering and map properties.
   */
  private registerParamsHooks(): void {
    // Hook for renderMode changes - switch rendering layer
    this.params.on("renderMode", (newMode, oldMode) => {
      console.log(
        `[MapController] renderMode changed: ${oldMode} -> ${newMode}`,
      );
      this.switchRenderingLayer();
    });

    // Recreate the layer when switching between light and dark fog palettes.
    this.params.on("fogStyle", (newStyle, oldStyle) => {
      console.log(
        `[MapController] fogStyle changed: ${oldStyle} -> ${newStyle}`,
      );
      this.switchRenderingLayer();
    });

    // Hook for fogDensity changes - recreate layer with new bgColor alpha
    this.params.on("fogDensity", (newDensity, oldDensity) => {
      console.log(
        `[MapController] fogDensity changed: ${oldDensity} -> ${newDensity}`,
      );
      this.switchRenderingLayer();
    });

    // Hook for projection changes - update map style with new projection
    this.params.on("projection", (newProjection, oldProjection) => {
      console.log(
        `[MapController] projection changed: ${oldProjection} -> ${newProjection}`,
      );
      this.polarGlobeLocked = resolvePolarGlobeLock(
        newProjection,
        this.map.getCenter().lat,
        false,
      );
      this.applyPolarCameraConstraint();
      this.applyMapStyle();
    });
  }

  private updatePolarProjectionMode(): void {
    // getStyle() requires initialization; isStyleLoaded() also waits for tiles.
    // Source downloads must not delay switching the camera to the sphere.
    if (this.params.projection !== "globe" || !this.map.getStyle()) {
      return;
    }
    const shouldLock = resolvePolarGlobeLock(
      this.params.projection,
      Math.max(
        Math.abs(this.polarCameraTargetLatitude ?? 0),
        Math.abs(this.map.getCenter().lat),
      ),
      this.polarGlobeLocked,
    );
    this.setPolarGlobeLock(shouldLock);
  }

  private setPolarGlobeLock(shouldLock: boolean): void {
    if (shouldLock === this.polarGlobeLocked) {
      return;
    }

    this.polarGlobeLocked = shouldLock;
    this.applyPolarCameraConstraint();
    this.map.setProjection({
      type: shouldLock ? "vertical-perspective" : "globe",
    });
  }

  private applyPolarCameraConstraint(): void {
    this.map.setTransformConstrain(
      this.polarGlobeLocked
        ? createPolarCameraConstrain(
            this.map.getMinZoom(),
            this.map.getMaxZoom(),
          )
        : null,
    );
  }

  /**
   * Set up handler for styledata events to maintain journey layer position
   * After style reset, custom layers may need to be re-added or repositioned
   */
  private setupStyleDataHandler(): void {
    this.map.on("styledata", (_) => {
      console.log("styledata event received");
      if (this.webGLContextLost) {
        return;
      }

      const orderedLayerIds = this.map.getLayersOrder();

      // After style reset, layers may have different lifecycles:
      // 1. Style-spec layers get erased - need to re-add
      // 2. CustomLayerInterface layers stay but move to bottom - need to reorder

      const customIndex = orderedLayerIds.indexOf(JOURNEY_LAYER_ID);
      if (customIndex === -1) {
        console.log(`${JOURNEY_LAYER_ID} not found, adding to map`);
        this.switchRenderingLayer();
      } else if (customIndex !== orderedLayerIds.length - 1) {
        console.log(`${JOURNEY_LAYER_ID} is not frontmost, moving to front`);
        this.map.moveLayer(JOURNEY_LAYER_ID);
      }
    });
  }

  /**
   * Apply the map style with projection transform
   */
  private applyMapStyle(): void {
    this.map.setStyle(this.params.mapStyle, {
      transformStyle: (_previousStyle, nextStyle) => {
        const transformed = transformStyleWithProjection(
          nextStyle,
          this.params.projection,
          this.mapLocale,
          this.polarGlobeLocked,
        );
        prepareAchievementRegionStyle(this.map, transformed);
        return transformed;
      },
    });
  }

  /**
   * Workaround for WebView canvas size bug when app starts.
   * The GL surface may report stale dimensions, resulting in
   * a wrongly-sized canvas (e.g. 1100x825 instead of 1080x2400).
   *
   * Uses a rAF loop to compare actual canvas backing-store dimensions
   * against expected (container size * devicePixelRatio). Calls resize()
   * each frame until they match or a max retry count is reached.
   * The returned promise blocks initialize() so the Flutter overlay stays
   * visible during correction — no visual glitch.
   */
  private ensureCorrectCanvasDimensions(): Promise<void> {
    return new Promise((resolve) => {
      const MAX_ATTEMPTS = 60; // ~1s at 60fps
      let attempts = 0;

      const check = () => {
        const container = this.map.getContainer();
        const canvas = this.map.getCanvas();
        const dpr = window.devicePixelRatio || 1;
        const expectedW = Math.round(container.clientWidth * dpr);
        const expectedH = Math.round(container.clientHeight * dpr);

        // ±1px tolerance: MapLibre may floor/truncate the DPR scaling
        const wOk = Math.abs(canvas.width - expectedW) <= 1;
        const hOk = Math.abs(canvas.height - expectedH) <= 1;

        if (!wOk || !hOk) {
          attempts++;
          this.map.resize();

          if (attempts < MAX_ATTEMPTS) {
            requestAnimationFrame(check);
            return;
          }
          console.warn(
            `[MapController] Canvas dimensions still incorrect after ${MAX_ATTEMPTS} attempts: ` +
              `expected ${expectedW}x${expectedH}, got ${canvas.width}x${canvas.height}`,
          );
        } else if (attempts > 0) {
          console.log(
            `[MapController] Canvas dimensions corrected after ${attempts} resize(s)`,
          );
        } else {
          console.log("[MapController] Canvas dimensions are correct");
        }
        resolve();
      };

      requestAnimationFrame(check);
    });
  }

  /**
   * Clean up resources when the controller is destroyed
   */
  destroy(): void {
    this.map.off("webglcontextlost", this.handleWebGLContextLost);
    this.map.off("webglcontextrestored", this.handleWebGLContextRestored);
    this.styleLoadRetry?.dispose();
    this.styleLoadRetry = null;
    this.clearAutoRefreshInterval();
    if (this.currentJourneyLayer) {
      this.currentJourneyLayer.remove();
      this.currentJourneyLayer = null;
    }
    this.journeyTileProvider?.dispose();
    this.journeyTileProvider = null;
    this.map.remove();
  }

  private hasUsableStyle(): boolean {
    const style = this.map.getStyle() as
      { layers?: Array<{ id: string }> } | undefined;
    return Array.isArray(style?.layers) && style.layers.length > 0;
  }

  private clearAutoRefreshInterval(): void {
    if (this.pollIntervalId !== null) {
      clearInterval(this.pollIntervalId);
      this.pollIntervalId = null;
    }
  }
}
