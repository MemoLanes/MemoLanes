import {
  tileRangeContains,
  tileRangeIntersect,
  type TileRange,
} from "./layers/tile-range";
import type * as maplibregl from "maplibre-gl";
import { AVAILABLE_LAYERS, type LayerConfig } from "./layer-config";
import type { ReactiveParams } from "./params";
import type {
  JourneyLayer,
  JourneyRenderer,
  RGBAColor,
} from "./layers/journey-layer-interface";
import {
  resolveZoomingOutInteractionState,
  shouldDeferDataViewportUpdate,
} from "./viewport-interaction-policy";
import { getMapWorldSize } from "./layers/utils";
import type {
  TileBufferBackend,
  TileBufferSource,
} from "./tile-buffer-backend";
import {
  advanceTileBufferDemand,
  canCommitActiveTileBufferRequest,
  createTileBufferRequestState,
  revokeActiveTileBufferRequest,
  settleTileBufferRequest,
  shouldPreserveActiveTileBufferRequest,
  startTileBufferRequest,
  type ActiveRequestDisposition,
  type TileBufferDemand,
} from "./tile-buffer-request-state";

import { readTileBody, TileRequestRetry, tileRequestUrl } from "./tile-request";

export type { TileBufferSource };

const WORLD_SIZE_CHANGE_EPSILON = 1e-6;
type RefreshCallback = (force: boolean) => void | Promise<void | boolean>;

export interface LoadedTileBuffer {
  source: TileBufferSource;
  /** Changes with the data, not with the viewport. */
  generation: number;
  // Unlike `viewRange`, this does not advance while a replacement buffer is
  // still downloading, so it always describes `source` itself.
  range: TileRange;
  bufferSizePower: number;
}

/** A null snapshot invalidates the displayed data after a failed refresh. */
export type TileBufferCallback = (loaded: LoadedTileBuffer | null) => void;

declare global {
  interface Window {
    EXTERNAL_PARAMS: {
      cgi_endpoint?: string;
      [key: string]: any;
    };
  }
}

export class JourneyTileProvider {
  private readonly map: maplibregl.Map;
  private config: LayerConfig;
  private renderer: JourneyRenderer;
  private currentVersion: string | null = null;
  private viewRange: TileRange | null = null;
  private loadedTileBuffer: LoadedTileBuffer | null = null;
  private dataGeneration = 0;
  private refreshPending = false;
  private tileBufferUpdatePromise: Promise<boolean> | null = null;
  private checkAfterFetch = false;
  private tileBufferRequestState = createTileBufferRequestState();
  private tileBufferBackend: TileBufferBackend | null = null;
  private nextTileBufferSourceId = 1;
  private isGlobeProjection: boolean;
  private readonly tileBufferCallbacks = new Set<TileBufferCallback>();
  readonly cgiEndpoint: string;
  private readonly mercatorRetry = new TileRequestRetry();
  private viewportUpdateDeferred = false;
  private lastObservedWorldSize: number;
  private zoomingOutInProgress = false;
  private disposed = false;
  private readonly unsubscribeRenderMode: () => void;
  private readonly unsubscribeProjection: () => void;
  private readonly refreshCallbacks = new Set<RefreshCallback>();
  private readonly handleMapMove = (): void => {
    this.tryUpdateViewRange();
  };

  constructor(
    map: maplibregl.Map,
    params: ReactiveParams,
    isGlobeProjection?: boolean,
  ) {
    this.map = map;
    this.config = AVAILABLE_LAYERS[params.renderMode];
    this.isGlobeProjection = isGlobeProjection ?? params.projection === "globe";

    this.cgiEndpoint = window.EXTERNAL_PARAMS.cgi_endpoint || ".";
    this.renderer = this.config.createRenderer(map, this);
    this.lastObservedWorldSize = getMapWorldSize(this.map);
    console.log(`JourneyTileProvider: endpoint: ${this.cgiEndpoint}`);

    this.unsubscribeRenderMode = params.on("renderMode", (newMode) => {
      const config = AVAILABLE_LAYERS[newMode];
      if (this.disposed || config === this.config) return;
      this.disposeRenderer();
      this.config = config;
      this.renderer = this.config.createRenderer(map, this);
      // The new renderer starts its own requests on the first viewport update.
      this.refreshPending = true;
      this.tryUpdateViewRange();
    });
    this.unsubscribeProjection = params.on("projection", (newProjection) => {
      this.isGlobeProjection = newProjection === "globe";
      this.tryUpdateViewRange();
      void this.pollForJourneyUpdates(true);
    });

    this.map.on("move", this.handleMapMove);
    this.map.on("moveend", this.handleMapMove);
    // Projection migration can change geographic bounds without a move event.
    this.map.on("projectiontransition", this.handleMapMove);
    this.tryUpdateViewRange();
  }

  private disposeRenderer(): void {
    this.renderer.dispose?.();
    this.clearViewRange();
    this.dropLoadedSource();
    const backend = this.tileBufferBackend;
    this.tileBufferBackend = null;
    backend?.dispose();
  }

  createLayer(color: RGBAColor, layerId?: string): JourneyLayer {
    return this.renderer.createLayer(color, layerId);
  }

  /** Edits after a snapshot need one trailing version check. */
  checkForChanges(): void {
    if (this.tileBufferUpdatePromise) this.checkAfterFetch = true;
    void this.pollForJourneyUpdates();
  }

  /** Only explicit data refreshes bypass version checks. */
  async pollForJourneyUpdates(
    forceUpdate: boolean = false,
  ): Promise<boolean | null> {
    if (this.disposed) return null;
    try {
      const refreshes = Array.from(this.refreshCallbacks, (callback) =>
        callback(forceUpdate),
      );
      if (forceUpdate) {
        this.mercatorRetry.reset();
        this.refreshPending = true;
      }
      // Keep in-flight Mercator work on periodic polls. Other planes refresh independently.
      let update = Promise.resolve(false);
      if (this.viewRange && (forceUpdate || !this.tileBufferUpdatePromise)) {
        this.queueTileBufferUpdate();
        update = this.checkAndFetchTileBuffer(forceUpdate);
      }
      const updates = await Promise.all([update, ...refreshes]);
      return updates.some(Boolean);
    } catch (error) {
      console.error("Error while checking for journey updates:", error);
      return null;
    }
  }

  /** Wait for queued Mercator requests, including trailing version checks. */
  async waitForTileBufferUpdate(): Promise<void> {
    await this.checkAndFetchTileBuffer(true);
  }

  hasVisibleData(): boolean {
    if (this.disposed) return false;
    if (
      this.viewRange &&
      (!this.loadedTileBuffer ||
        !tileRangeContains(this.loadedTileBuffer.range, this.viewRange))
    )
      return false;
    return this.renderer.hasVisibleData?.() ?? true;
  }

  get bufferSizePower(): number {
    return this.config.bufferSizePower;
  }

  private clearViewRange(): void {
    this.viewRange = null;
    this.mercatorRetry.reset();
    this.viewportUpdateDeferred = false;
    this.tileBufferRequestState = {
      ...advanceTileBufferDemand(this.tileBufferRequestState, {
        queueRequest: false,
        activeRequest: "supersede",
      }),
      requestQueued: false,
    };
  }

  tryUpdateViewRange(): TileRange | null {
    if (this.disposed) return null;

    // Observe every move frame, including frames whose integer tile range is
    // unchanged. That lets us distinguish a continuing zoom-out from a pan
    // when the range eventually expands.
    const currentWorldSize = getMapWorldSize(this.map);
    const zooming = this.map.isZooming();
    this.zoomingOutInProgress = resolveZoomingOutInteractionState(
      zooming,
      this.zoomingOutInProgress,
      this.lastObservedWorldSize,
      currentWorldSize,
      WORLD_SIZE_CHANGE_EPSILON,
    );
    this.lastObservedWorldSize = currentWorldSize;

    const currentViewRange = this.renderer.updateViewport(
      this.isGlobeProjection,
      this.viewRange,
      this.zoomingOutInProgress,
    );
    if (!currentViewRange) {
      if (this.viewRange) this.clearViewRange();
      return null;
    }
    const [x, y, w, h, z] = currentViewRange;

    const rangeUnchanged =
      this.viewRange &&
      this.viewRange[0] === x &&
      this.viewRange[1] === y &&
      this.viewRange[2] === w &&
      this.viewRange[3] === h &&
      this.viewRange[4] === z;
    if (rangeUnchanged && !this.viewportUpdateDeferred) {
      const requestState = this.tileBufferRequestState;
      if (
        !this.map.isMoving() &&
        requestState.active !== null &&
        requestState.requestQueued &&
        requestState.active.requestId < requestState.desiredRequestId
      ) {
        this.tileBufferRequestState =
          revokeActiveTileBufferRequest(requestState);
      }
      return this.viewRange;
    }

    if (!rangeUnchanged) {
      this.mercatorRetry.reset();
      this.viewRange = [x, y, w, h, z];
    }
    const viewRange = this.viewRange;
    if (!viewRange) {
      return null;
    }

    const loaded = this.loadedTileBuffer;
    const loadedCoversDesiredRange =
      loaded !== null && tileRangeContains(loaded.range, viewRange);
    const loadedTileZoomIsSufficient =
      loaded !== null && loaded.range[4] >= viewRange[4];
    if (
      shouldDeferDataViewportUpdate(
        this.map.isMoving(),
        loaded !== null,
        loadedCoversDesiredRange,
        loadedTileZoomIsSufficient,
      )
    ) {
      if (!this.viewportUpdateDeferred && this.tileBufferRequestState.active) {
        this.tileBufferRequestState = advanceTileBufferDemand(
          this.tileBufferRequestState,
          { queueRequest: false, activeRequest: "supersede" },
        );
      }
      this.viewportUpdateDeferred = true;
      return this.viewRange;
    }

    this.viewportUpdateDeferred = false;
    console.log(`View range updated: x=${x}, y=${y}, w=${w}, h=${h}, z=${z}`);

    const preserveInFlightRequest = shouldPreserveActiveTileBufferRequest(
      this.tileBufferRequestState,
      this.getTileBufferDemand(viewRange),
    );
    this.queueTileBufferUpdate(
      preserveInFlightRequest ? "preserve" : "supersede",
    );

    if (!this.tileBufferUpdatePromise) {
      void this.checkAndFetchTileBuffer(true);
    }

    return this.viewRange;
  }

  /** The current Mercator demand, or null when the viewport is polar-only. */
  getViewRange(): TileRange | null {
    return this.viewRange;
  }

  registerRefreshCallback(callback: RefreshCallback): void {
    this.refreshCallbacks.add(callback);
  }

  unregisterRefreshCallback(callback: RefreshCallback): void {
    this.refreshCallbacks.delete(callback);
  }

  dispose(): void {
    if (this.disposed) return;
    this.disposed = true;
    this.unsubscribeRenderMode();
    this.unsubscribeProjection();
    this.refreshCallbacks.clear();
    this.map.off("move", this.handleMapMove);
    this.map.off("moveend", this.handleMapMove);
    this.map.off("projectiontransition", this.handleMapMove);
    this.tileBufferCallbacks.clear();
    this.disposeRenderer();
  }

  private checkAndFetchTileBuffer(
    forceUpdate: boolean = false,
  ): Promise<boolean> {
    if (this.disposed) return Promise.resolve(false);
    if (this.tileBufferUpdatePromise) {
      return this.tileBufferUpdatePromise;
    }

    if (!this.tileBufferRequestState.requestQueued) {
      return Promise.resolve(false);
    }

    this.tileBufferUpdatePromise =
      this.fetchPendingTileBufferUpdates(forceUpdate);
    return this.tileBufferUpdatePromise;
  }

  private async fetchPendingTileBufferUpdates(
    forceUpdate: boolean,
  ): Promise<boolean> {
    let tileBufferUpdated = false;
    try {
      while (
        !this.disposed &&
        this.viewRange &&
        this.tileBufferRequestState.requestQueued
      ) {
        if (await this.fetchTileBuffer(forceUpdate)) {
          tileBufferUpdated = true;
        }
        // A queued viewport change already includes any pending edits.
        forceUpdate = this.tileBufferRequestState.requestQueued;
        if (this.checkAfterFetch && !forceUpdate) this.queueTileBufferUpdate();
        this.checkAfterFetch = false;
      }
      return tileBufferUpdated;
    } finally {
      // Clear in the same microtask as the last queue check to avoid losing work.
      this.tileBufferUpdatePromise = null;
    }
  }

  private dropLoadedSource(): void {
    this.releaseTileBufferSource(this.loadedTileBuffer?.source ?? null);
    this.loadedTileBuffer = null;
  }

  /** The loaded tile buffer and the range it covers, if any. */
  getLoadedTileBuffer(): LoadedTileBuffer | null {
    return this.loadedTileBuffer;
  }

  registerTileBufferCallback(callback: TileBufferCallback): void {
    this.tileBufferCallbacks.add(callback);
    if (this.loadedTileBuffer) this.invokeTileBufferCallback(callback);
  }

  unregisterTileBufferCallback(callback: TileBufferCallback): void {
    this.tileBufferCallbacks.delete(callback);
  }

  private notifyTileBufferChanged(): void {
    for (const callback of this.tileBufferCallbacks) {
      this.invokeTileBufferCallback(callback);
    }
  }

  private invokeTileBufferCallback(callback: TileBufferCallback): void {
    try {
      callback(this.loadedTileBuffer);
    } catch (error) {
      console.error("Error in tile buffer callback:", error);
    }
  }

  private async fetchTileBuffer(
    forceUpdate: boolean = false,
  ): Promise<boolean> {
    if (this.disposed || !this.viewRange) return false;

    const [x, y, w, h, z] = this.viewRange;
    const requestRange: TileRange = [x, y, w, h, z];
    const startedRequest = startTileBufferRequest(
      this.tileBufferRequestState,
      requestRange,
      this.bufferSizePower,
    );
    this.tileBufferRequestState = startedRequest.state;
    const activeRequest = startedRequest.active;
    const requestId = activeRequest.requestId;
    // Different data sources can share the same version number.
    const refreshing = this.refreshPending;

    // A matching version is useful only if the loaded range covers this request.
    const loaded = this.loadedTileBuffer;
    const version =
      !forceUpdate &&
      !refreshing &&
      loaded &&
      loaded.bufferSizePower === activeRequest.bufferSizePower &&
      loaded.range[4] >= z &&
      tileRangeContains(loaded.range, requestRange)
        ? this.currentVersion
        : null;

    const startTime = performance.now();
    try {
      const url = tileRequestUrl(
        this.cgiEndpoint,
        requestRange,
        activeRequest.bufferSizePower,
        version,
      );
      const response = await fetch(url, { cache: "no-cache" });
      if (this.disposed || !this.canCommitTileBufferRequest(requestId))
        return false;
      const buffer = await readTileBody(response, version);
      if (this.disposed || !this.canCommitTileBufferRequest(requestId))
        return false;
      if (!buffer) {
        this.mercatorRetry.reset();
        return false;
      }

      const newVersion = response.headers.get("X-Tile-Version");
      const endTime = performance.now();
      const duration = Math.round(endTime - startTime);
      window.dispatchEvent(
        new CustomEvent("tileDownloadTiming", {
          detail: {
            duration: duration,
            timestamp: endTime,
            url: url,
            status: 200,
          },
        }),
      );

      const source = await this.decodeTileBuffer(buffer);
      if (this.disposed || !this.canCommitTileBufferRequest(requestId)) {
        this.releaseTileBufferSource(source);
        return false;
      }

      const rendererVersionChanged =
        newVersion === null || newVersion !== this.currentVersion;
      if (refreshing) this.refreshPending = false;
      if (this.dataGeneration === 0 || rendererVersionChanged || refreshing) {
        this.dataGeneration += 1;
      }
      this.currentVersion = newVersion;

      this.releaseTileBufferSource(this.loadedTileBuffer?.source ?? null);
      this.loadedTileBuffer = {
        source,
        generation: this.dataGeneration,
        range: requestRange,
        bufferSizePower: activeRequest.bufferSizePower,
      };

      this.mercatorRetry.reset();
      this.notifyTileBufferChanged();
      return true;
    } catch (error) {
      if (this.disposed) return false;
      if (
        !this.canCommitTileBufferRequest(requestId) ||
        this.tileBufferRequestState.requestQueued
      )
        return false;

      console.error("Error fetching or deserializing tile buffer:", error);
      if (refreshing) {
        this.dropLoadedSource();
        this.notifyTileBufferChanged();
      }
      this.mercatorRetry.schedule(() => {
        if (!this.viewRange || this.tileBufferUpdatePromise) return;
        this.queueTileBufferUpdate();
        void this.checkAndFetchTileBuffer();
      });
      return false;
    } finally {
      this.tileBufferRequestState = settleTileBufferRequest(
        this.tileBufferRequestState,
        activeRequest.requestId,
      );
    }
  }

  private decodeTileBuffer(buffer: ArrayBuffer): Promise<TileBufferSource> {
    if (!this.tileBufferBackend) {
      const backend = this.config.createTileBufferBackend(() => {
        if (this.disposed || this.tileBufferBackend !== backend) return;
        // A lost backend needs fresh bytes even if the version is unchanged.
        this.dropLoadedSource();
        this.mercatorRetry.reset();
        this.queueTileBufferUpdate();
        void this.checkAndFetchTileBuffer(true);
      });
      this.tileBufferBackend = backend;
    }
    return this.tileBufferBackend.decode(this.nextTileBufferSourceId++, buffer);
  }

  private releaseTileBufferSource(source: TileBufferSource | null): void {
    try {
      source?.release();
    } catch (error) {
      console.warn("Unable to release a tile buffer source", error);
    }
  }

  private getTileBufferDemand(viewRange: TileRange): TileBufferDemand {
    const active = this.tileBufferRequestState.active;
    const loaded = this.loadedTileBuffer;
    const compatible = active?.bufferSizePower === this.bufferSizePower;
    return {
      mapMoving: this.map.isMoving(),
      zoomingOut: this.zoomingOutInProgress,
      // A finer source still supplies useful coverage during zoom-out.
      activeRequestHasSufficientResolution:
        compatible && active.range[4] >= viewRange[4],
      activeRequestImprovesResolution:
        compatible &&
        loaded !== null &&
        (this.renderer.canPreview?.(
          loaded.range[4],
          active.range[4],
          this.zoomingOutInProgress,
        ) ??
          false),
      activeRequestCoversDesiredRange:
        active !== null && tileRangeContains(active.range, viewRange),
      activeRequestOverlapsDesiredRange:
        active !== null && tileRangeIntersect(active.range, viewRange) !== null,
    };
  }

  private canCommitTileBufferRequest(requestId: number): boolean {
    return (
      this.viewRange !== null &&
      canCommitActiveTileBufferRequest(
        this.tileBufferRequestState,
        requestId,
        this.getTileBufferDemand(this.viewRange),
      )
    );
  }

  private queueTileBufferUpdate(
    activeRequest: ActiveRequestDisposition = "supersede",
  ): void {
    if (!this.viewRange) return;
    this.tileBufferRequestState = advanceTileBufferDemand(
      this.tileBufferRequestState,
      {
        queueRequest: true,
        activeRequest,
      },
    );
  }
}
