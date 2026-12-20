import type { Feature, MultiPolygon, Polygon } from "geojson";
import type { Map as MapLibreMap, StyleSpecification } from "maplibre-gl";
import { AchievementRegionMask } from "./layers/achievement-region-mask";
import { JOURNEY_LAYER_ID } from "./layers/journey-layer-interface";

export type AchievementRegionFeature = Feature<Polygon | MultiPolygon>;

const preferredId = "memolanes-achievement-region-mask";
const reassignOnCollision = new WeakMap<
  MapLibreMap,
  (style: StyleSpecification) => void
>();

export function prepareAchievementRegionStyle(
  map: MapLibreMap,
  nextStyle: StyleSpecification,
): void {
  reassignOnCollision.get(map)?.(nextStyle);
}

/** A drawing-only overlay. Camera changes remain separate Flutter commands. */
export function createAchievementRegionOverlay(map: MapLibreMap) {
  let current: AchievementRegionFeature | null = null;
  let opacity = 0;
  let cancelFade: (() => void) | undefined;
  let installed: {
    mask: AchievementRegionMask;
    layer: NonNullable<ReturnType<MapLibreMap["getLayer"]>>;
  } | null = null;

  const retire = () => {
    if (!installed) return;
    const { mask, layer } = installed;
    installed = null;
    if (map.getLayer(mask.id) === layer) map.removeLayer(mask.id);
    // A full style replacement drops custom layers without calling onRemove.
    else mask.onRemove();
  };

  const sync = (reserved?: ReadonlySet<string>) => {
    if (!current || !map.getStyle()) return;
    const before = map.getLayer(JOURNEY_LAYER_ID)
      ? JOURNEY_LAYER_ID
      : undefined;
    if (installed) {
      const { id } = installed.mask;
      if (map.getLayer(id) === installed.layer && !reserved?.has(id)) {
        const layers = map.getLayersOrder();
        if (
          layers.indexOf(id) !==
          (before ? layers.indexOf(before) : layers.length) - 1
        ) {
          map.moveLayer(id, before);
        }
        return;
      }
      retire();
    }
    let id = preferredId;
    for (let i = 1; reserved?.has(id) || map.getLayer(id); i++) {
      id = `${preferredId}-${i}`;
    }
    const mask = new AchievementRegionMask(id, current);
    mask.opacity = opacity;
    map.addLayer(mask, before);
    const layer = map.getLayer(id);
    if (layer) installed = { mask, layer };
  };
  const restore = () => sync();

  reassignOnCollision.set(map, (nextStyle) => {
    const id = installed?.mask.id;
    if (id && nextStyle.layers.some((layer) => layer.id === id)) {
      // Custom layers aren't serialized for a style diff, so release the incoming
      // name before MapLibre tries to add a basemap layer with that name.
      sync(new Set(nextStyle.layers.map((layer) => layer.id)));
    }
  });
  map.on("style.load", restore);
  map.once("remove", () => {
    cancelFade?.();
    installed?.mask.onRemove();
    installed = current = null;
    map.off("style.load", restore);
    reassignOnCollision.delete(map);
  });

  return (feature: AchievementRegionFeature | null, durationMs = 0) => {
    cancelFade?.();
    if (feature) {
      retire();
      current = feature;
      opacity = 0;
      sync();
    }

    // Reuse the projected mask. Only the compositing strength changes.
    const from = opacity;
    const to = feature ? 1 : 0;
    const update = (t: number) => {
      opacity = from + (to - from) * t * t * (3 - 2 * t);
      if (!feature && t === 1) {
        current = null;
        retire();
      } else if (installed) {
        installed.mask.opacity = opacity;
      }
      map.triggerRepaint();
    };
    if (
      !installed ||
      durationMs <= 0 ||
      from === to ||
      window.matchMedia("(prefers-reduced-motion: reduce)").matches
    ) {
      update(1);
      return Promise.resolve();
    }

    return new Promise<void>((resolve) => {
      // Start after the first render so building a large mask doesn't
      // consume its fade-in time.
      let start: number | undefined;
      const frame = () => {
        const now = performance.now();
        start ??= now;
        const t = Math.min(1, (now - start) / durationMs);
        update(t);
        if (t === 1) stop();
      };
      const stop = () => {
        map.off("render", frame);
        cancelFade = undefined;
        resolve();
      };
      cancelFade = stop;
      map.on("render", frame);
      map.triggerRepaint();
    });
  };
}
