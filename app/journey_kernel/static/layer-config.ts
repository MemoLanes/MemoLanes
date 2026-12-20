import { canvasLayerConfig } from "./layers/journey-canvas-layer";
import type { LayerConfig } from "./layers/journey-layer-interface";

export type { LayerConfig } from "./layers/journey-layer-interface";

export const AVAILABLE_LAYERS: Record<string, LayerConfig> = {
  canvas: canvasLayerConfig,
};

export const DEFAULT_RENDER_MODE = "canvas";
export const APP_RENDER_MODE = DEFAULT_RENDER_MODE;
// MapLibre creates one map and graphics context for all layer switches.
export const MAX_MAP_ZOOM = 14;
export const MAP_ANTIALIAS = true;

export function resolveRenderMode(mode: string): string {
  return Object.prototype.hasOwnProperty.call(AVAILABLE_LAYERS, mode)
    ? mode
    : DEFAULT_RENDER_MODE;
}
