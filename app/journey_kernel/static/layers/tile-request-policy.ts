import type { Map as MaplibreMap } from "maplibre-gl";
import { getScreenResolvedSourceTileZoom } from "./source-tile-zoom";
import {
  getBoundedViewportPrefetchRange,
  tileRangeContains,
  type TileRange,
} from "./tile-range";
import { getViewportTileRangeAtZoom } from "./utils";
import { getMapSamplingZoom } from "./map-resolution";

// The existing native tile_range endpoint accepts at most 20 × 20 tiles.
const MAX_SOURCE_RANGE_SIDE = 20;

export interface ViewportPrefetchPolicy {
  /** Align to complete parent tiles before adding their source halo. */
  alignmentLevels?: number;
  padding: number;
  maxTileCount: number;
  maxExtraTileCount: number;
}

/** Data-resolution and coverage policy for one rendering layer. */
export interface TileRequestPolicy {
  maxSourceZoom: number;
  /**
   * Desired source-cell width in CSS pixels, capped by native world detail
   * and the endpoint's maximum request dimensions.
   */
  maxSourceCellWidthCss?: number;
  prefetch?: ViewportPrefetchPolicy;
}

/** Resolve the complete tile request range from the active layer's policy. */
export function getTileRequestRange(
  map: MaplibreMap,
  isGlobeProjection: boolean,
  bufferSizePower: number,
  policy: TileRequestPolicy,
  previousRange: TileRange | null = null,
): TileRange | null {
  return getTileRangeAtSourceZoom(
    map,
    isGlobeProjection,
    getSourceZoom(map, bufferSizePower, policy),
    policy.prefetch,
    previousRange,
  );
}

export function getSourceZoom(
  map: MaplibreMap,
  bufferSizePower: number,
  policy: TileRequestPolicy,
): number {
  const mapZoom = getMapSamplingZoom(map);
  return policy.maxSourceCellWidthCss === undefined
    ? Math.min(
        Math.max(0, Math.floor(mapZoom)),
        Math.max(0, Math.floor(policy.maxSourceZoom)),
      )
    : getScreenResolvedSourceTileZoom(
        mapZoom,
        bufferSizePower,
        policy.maxSourceZoom,
        policy.maxSourceCellWidthCss,
      );
}

export function getTileRangeAtSourceZoom(
  map: MaplibreMap,
  isGlobeProjection: boolean,
  sourceZoom: number,
  prefetch: ViewportPrefetchPolicy | undefined,
  previousRange: TileRange | null,
  reuseVisible = false,
): TileRange | null {
  const sourceWindow = (zoom: number) => {
    const alignedZoom = Math.max(0, zoom - (prefetch?.alignmentLevels ?? 0));
    const range = getViewportTileRangeAtZoom(
      map,
      isGlobeProjection,
      alignedZoom,
    );
    if (!range) return null;
    const [x, y, width, height] = range;
    const factor = 2 ** (zoom - alignedZoom);
    const visible: TileRange = [
      x * factor,
      y * factor,
      width * factor,
      height * factor,
      zoom,
    ];
    const required = prefetch
      ? getBoundedViewportPrefetchRange(
          visible,
          Math.min(1, prefetch.padding),
          Infinity,
          Infinity,
        )
      : visible;
    return { visible, required };
  };

  if (reuseVisible && previousRange && previousRange[4] >= sourceZoom) {
    const previous = sourceWindow(previousRange[4]);
    if (previous && tileRangeContains(previousRange, previous.visible))
      return previousRange;
  }
  let window = sourceWindow(sourceZoom);
  if (!window) return null;
  let { visible: visibleRange, required: requiredRange } = window;
  // Zoom sets desired precision. Very large viewports must still fit the
  // unchanged endpoint contract; this bound follows visible source coverage.
  while (sourceZoom > 0 && !fitsSourceRequest(requiredRange)) {
    sourceZoom--;
    window = sourceWindow(sourceZoom);
    if (!window) return null;
    ({ visible: visibleRange, required: requiredRange } = window);
  }
  if (!prefetch) return visibleRange;
  if (
    previousRange?.[4] === sourceZoom &&
    tileRangeContains(previousRange, requiredRange)
  ) {
    return previousRange;
  }
  const prefetched = getBoundedViewportPrefetchRange(
    visibleRange,
    prefetch.padding,
    prefetch.maxTileCount,
    prefetch.maxExtraTileCount,
  );
  return fitsSourceRequest(prefetched) &&
    tileRangeContains(prefetched, requiredRange)
    ? prefetched
    : requiredRange;
}

function fitsSourceRequest(range: TileRange): boolean {
  return range[2] <= MAX_SOURCE_RANGE_SIDE && range[3] <= MAX_SOURCE_RANGE_SIDE;
}
