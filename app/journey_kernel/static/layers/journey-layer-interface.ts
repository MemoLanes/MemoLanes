import type { Map } from "maplibre-gl";
import type { JourneyTileProvider } from "../journey-tile-provider";
import type { TileBufferBackend } from "../tile-buffer-backend";
import type { RGBAColor } from "../fog-style";
import type { TileRange } from "./tile-range";
export type { RGBAColor } from "../fog-style";

export const JOURNEY_LAYER_ID = "memolanes-journey-layer";

export interface JourneyLayer {
  isReadyForDisplay(): boolean;
  initialize(): void;
  remove(): void;
}

/** Per-map state survives style and palette changes until the renderer changes. */
export interface JourneyRenderer {
  createLayer(color: RGBAColor, layerId?: string): JourneyLayer;
  /** Update renderer state and return the required Mercator coverage. */
  updateViewport(
    globe: boolean,
    previous: TileRange | null,
    zoomingOut: boolean,
  ): TileRange | null;
  /** Allow a finer intermediate response while the final source is pending. */
  canPreview?(
    loadedZoom: number,
    incomingZoom: number,
    zoomingOut: boolean,
  ): boolean;
  hasVisibleData?(): boolean;
  dispose?(): void;
}

export interface LayerConfig {
  name: string;
  description: string;
  bufferSizePower: number;
  createRenderer(map: Map, provider: JourneyTileProvider): JourneyRenderer;
  createTileBufferBackend(onInvalidated: () => void): TileBufferBackend;
}
