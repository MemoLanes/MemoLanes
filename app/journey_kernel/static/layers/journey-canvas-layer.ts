import {
  createCanvasTrackColors,
  drawCanvasTileRange,
  type CanvasRaster,
} from "./canvas-raster";
import type * as maplibregl from "maplibre-gl";
import type { TileBuffer } from "../../pkg/journey_kernel.js";
import type {
  JourneyTileProvider,
  TileBufferCallback,
} from "../journey-tile-provider";
import { DEFAULT_FOG_RGBA } from "../fog-style";
import { JOURNEY_LAYER_ID } from "./journey-layer-interface";
import { MainThreadTileBufferBackend } from "../tile-buffer-backend";
import { getTileRequestRange } from "./tile-request-policy";
import type {
  JourneyLayer,
  LayerConfig,
  RGBAColor,
} from "./journey-layer-interface";
import { CanvasMeshLayer } from "./canvas-mesh-layer";

export class JourneyCanvasLayer implements JourneyLayer {
  private map: maplibregl.Map;
  private journeyTileProvider: JourneyTileProvider;
  private layerId: string;
  private meshLayer: CanvasMeshLayer;
  private installedLayer?: ReturnType<maplibregl.Map["getLayer"]>;
  private readonly trackColors: Uint32Array;
  private canvas: HTMLCanvasElement;
  private ctx: CanvasRenderingContext2D;
  private raster?: CanvasRaster;
  private readonly repaint: TileBufferCallback = (loaded) => {
    if (!loaded) {
      this.meshLayer.setMercator(null);
      return;
    }
    this.redrawCanvas(
      ...loaded.range,
      loaded.bufferSizePower,
      loaded.source.mainThreadBuffer,
    );
  };

  constructor(
    map: maplibregl.Map,
    journeyTileProvider: JourneyTileProvider,
    layerId: string = JOURNEY_LAYER_ID,
    bgColor: RGBAColor = [...DEFAULT_FOG_RGBA],
    fgColor: RGBAColor = [1.0, 1.0, 1.0, 0.0],
  ) {
    this.map = map;
    this.journeyTileProvider = journeyTileProvider;
    this.layerId = layerId;
    this.meshLayer = new CanvasMeshLayer(
      map,
      layerId,
      bgColor,
      fgColor,
      journeyTileProvider,
    );

    this.trackColors = createCanvasTrackColors(bgColor, fgColor);

    this.canvas = document.createElement("canvas");
    const ctx = this.canvas.getContext("2d");
    if (!ctx) {
      throw new Error("Failed to get 2D context from canvas");
    }
    this.ctx = ctx;
  }

  initialize(): void {
    if (this.map.getLayer(this.layerId)) return;
    this.map.addLayer(this.meshLayer);
    this.installedLayer = this.map.getLayer(this.layerId);

    this.journeyTileProvider.registerTileBufferCallback(this.repaint);
  }

  private get replaced(): boolean {
    return this.map.getLayer(this.layerId) !== this.installedLayer;
  }

  isReadyForDisplay(): boolean {
    if (this.replaced) return false;
    return (
      !!this.map.getLayer(this.layerId) &&
      this.journeyTileProvider.hasVisibleData() &&
      this.meshLayer.isReadyForDisplay()
    );
  }

  redrawCanvas(
    x_raw: number,
    y: number,
    w_raw: number,
    h: number,
    z: number,
    bufferSizePower: number,
    tileBuffer: TileBuffer | null,
  ): void {
    if (!tileBuffer) {
      return;
    }

    let x = x_raw;
    let w = w_raw;

    // Repeated worlds share one Canvas image; the mesh wraps its UV coordinates.
    if (w > 1 << z) {
      x = 0;
      w = 1 << z;
    }
    this.raster = drawCanvasTileRange(
      this.canvas,
      this.ctx,
      this.trackColors,
      this.raster,
      [x, y, w, h, z],
      bufferSizePower,
      tileBuffer,
      w === 2 ** z,
    );

    this.meshLayer.setMercator({ canvas: this.canvas, range: [x, y, w, h, z] });
  }

  remove(): void {
    if (this.map.getLayer(this.layerId)) {
      if (!this.replaced) this.map.removeLayer(this.layerId);
    }
    // A full style replacement can detach our mesh without calling onRemove.
    this.meshLayer.onRemove();
    this.installedLayer = undefined;

    this.journeyTileProvider.unregisterTileBufferCallback(this.repaint);
    this.raster = undefined;
  }
}

export const canvasLayerConfig: LayerConfig = {
  name: "Canvas",
  description: "Uses Canvas API for rendering",
  // z13 + bitmap exponent 9 covers the native 22-bit grid.
  bufferSizePower: 9,
  createTileBufferBackend: () => new MainThreadTileBufferBackend(),
  createRenderer(map, provider) {
    return {
      createLayer: (color, id) =>
        new JourneyCanvasLayer(map, provider, id, color),
      updateViewport: (globe) =>
        getTileRequestRange(map, globe, this.bufferSizePower, {
          maxSourceZoom: 13,
        }),
    };
  },
};
