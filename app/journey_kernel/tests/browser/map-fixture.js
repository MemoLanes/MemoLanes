import { MapController } from "../../static/map-controller";
import { createReactiveParams } from "../../static/params";
import { encodeTileRangeResponse } from "../support/tile-range-fixture.js";

export const BLANK_STYLE = {
  version: 8,
  sources: {},
  layers: [
    {
      id: "base",
      type: "background",
      paint: { "background-color": "white" },
    },
  ],
};

export async function withEmptyTileEndpoint(prefix, run) {
  const originalFetch = window.fetch;
  const previousParams = window.EXTERNAL_PARAMS;
  const endpoint = new URL(prefix, location.href).href;
  const requests = [];
  window.EXTERNAL_PARAMS = { cgi_endpoint: endpoint };
  window.fetch = async (input, options) => {
    const url = new URL(
      input instanceof Request ? input.url : input,
      location.href,
    );
    if (!url.href.startsWith(endpoint)) return originalFetch(input, options);
    const q = url.searchParams;
    const plane = q.get("plane") ?? "mercator";
    const range = ["x", "y", "width", "height", "z"].map((key) =>
      Number(q.get(key)),
    );
    requests.push({ plane, range });
    return new Response(
      encodeTileRangeResponse(range, [], Number(q.get("buffer_size_power"))),
      { headers: { "X-Tile-Version": "1" } },
    );
  };
  try {
    return await run({ endpoint, requests });
  } finally {
    window.fetch = originalFetch;
    window.EXTERNAL_PARAMS = previousParams;
  }
}

/** Small shared pieces for tests that need a real MapLibre camera. */
export function createMapContainer(width = 256, height = 256) {
  const element = document.createElement("div");
  element.id = "rendering-regression";
  element.style.cssText = `width:${width}px;height:${height}px;position:fixed;left:0;top:0`;
  document.body.append(element);
  return element;
}

export function createMapControllerFixture(params) {
  const container = createMapContainer(360, 240);
  try {
    const controller = new MapController({
      containerId: container.id,
      params: createReactiveParams({ cgi_endpoint: ".", ...params }),
      DisableAutoRefresh: true,
    });
    return {
      container,
      controller,
      map: controller.getMap(),
      dispose() {
        try {
          controller.destroy();
        } finally {
          container.remove();
        }
      },
    };
  } catch (error) {
    container.remove();
    throw error;
  }
}

export function waitForIdle(map) {
  return new Promise((resolve) => {
    map.once("idle", resolve);
    map.triggerRepaint();
  });
}

export function waitForRender(map) {
  return new Promise((resolve) => {
    map.once("render", resolve);
    map.triggerRepaint();
  });
}
