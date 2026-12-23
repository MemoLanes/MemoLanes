import type { Feature, MultiPolygon, Polygon } from "geojson";
import type { Map as MapLibreMap, CustomRenderMethodInput } from "maplibre-gl";
import { AchievementRegionMask } from "./layers/achievement-region-mask";

const masks = new WeakMap<MapLibreMap, AchievementRegionMask>();

export function getRegionMask(map: MapLibreMap):
  | Readonly<{
      texture: WebGLTexture | null;
      opacity: number;
    }>
  | undefined {
  return masks.get(map);
}

export function prepareRegionMask(
  map: MapLibreMap,
  gl: WebGL2RenderingContext,
  args: CustomRenderMethodInput,
) {
  masks.get(map)?.prerender(gl, args);
}

// Style changes discard GPU resources while keeping the selection.
export function releaseRegionResources(map: MapLibreMap) {
  masks.get(map)?.release();
}

export type AchievementRegionFeature = Feature<Polygon | MultiPolygon>;

export function createAchievementRegionOverlay(map: MapLibreMap) {
  let fade: { frame: () => void; to: number } | undefined;
  const stopFade = () => {
    if (fade) map.off("render", fade.frame);
    fade = undefined;
  };
  const clear = () => {
    masks.get(map)?.release();
    masks.delete(map);
  };
  map.once("remove", () => {
    stopFade();
    clear();
  });

  return (feature: AchievementRegionFeature | null, durationMs = 0) => {
    // Switching again must not restart a fade-out. Leaving the tab clears immediately.
    if (!feature && durationMs > 0 && fade?.to === 0) return;
    stopFade();
    if (feature) {
      clear();
      masks.set(map, new AchievementRegionMask(map, feature));
    }
    const mask = masks.get(map);
    if (!mask) return;
    const from = feature ? 0 : mask.opacity;
    const to = feature ? 1 : 0;
    mask.opacity = from;
    const update = (t: number) => {
      mask.opacity = from + (to - from) * t * t * (3 - 2 * t);
      if (!feature && t === 1) clear();
      map.triggerRepaint();
    };
    if (
      durationMs <= 0 ||
      from === to ||
      window.matchMedia("(prefers-reduced-motion: reduce)").matches
    ) {
      update(1);
      return;
    }

    // Let the first render build the mask before timing the fade.
    let start: number | undefined;
    const frame = () => {
      const now = performance.now();
      start ??= now;
      const t = Math.min(1, (now - start) / durationMs);
      update(t);
      if (t === 1) stopFade();
    };
    fade = { frame, to };
    map.on("render", frame);
    map.triggerRepaint();
  };
}
