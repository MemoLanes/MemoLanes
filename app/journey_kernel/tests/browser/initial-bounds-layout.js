import { MapController } from "../../static/map-controller";
import { createReactiveParams } from "../../static/params";
import { createMapContainer, waitForIdle } from "./map-fixture";
import { encodeTileRangeResponse } from "../support/tile-range-fixture.js";

export async function checkInitialBoundsLayout(check) {
  const originalFetch = window.fetch;
  const previousParams = window.EXTERNAL_PARAMS;
  const endpoint = new URL("initial-bounds-test/", location.href).href;
  window.EXTERNAL_PARAMS = { cgi_endpoint: endpoint };
  window.fetch = async (input, options) => {
    const url = new URL(
      input instanceof Request ? input.url : input,
      location.href,
    );
    if (!url.href.startsWith(endpoint)) return originalFetch(input, options);
    const q = url.searchParams;
    const range = ["x", "y", "width", "height", "z"].map((key) =>
      Number(q.get(key)),
    );
    return new Response(
      encodeTileRangeResponse(range, [], Number(q.get("buffer_size_power"))),
      { headers: { "X-Tile-Version": "1" } },
    );
  };

  const container = createMapContainer(0, 0);
  check(
    container.clientWidth === 0 && container.clientHeight === 0,
    `test container must start at 0x0, got ${container.clientWidth}x${container.clientHeight}`,
  );

  const controller = new MapController({
    containerId: container.id,
    params: createReactiveParams({
      cgi_endpoint: endpoint,
      map_style: {
        version: 8,
        sources: {},
        layers: [
          {
            id: "base",
            type: "background",
            paint: { "background-color": "white" },
          },
        ],
      },
      projection: "globe",
      lat: "0",
      lng: "0",
      zoom: "2",
      west: 116.3,
      south: 39.9,
      east: 116.4,
      north: 40.0,
      fit_padding_top: 24,
      fit_padding_right: 24,
      fit_padding_bottom: 420,
      fit_padding_left: 24,
    }),
    DisableAutoRefresh: true,
  });

  const map = controller.getMap();
  try {
    const initialCenter = map.getCenter();
    const initialZoom = map.getZoom();
    check(
      Math.abs(initialCenter.lng) < 1 &&
        Math.abs(initialCenter.lat) < 1 &&
        Math.abs(initialZoom - 2) < 0.1,
      `expected constructor fitBounds on 0x0 fallback (400x300) to fail and stay near (0, 0) z2, got (${initialCenter.lng}, ${initialCenter.lat}) z${initialZoom}`,
    );

    map.once("load", () => {
      requestAnimationFrame(() => {
        requestAnimationFrame(() => {
          container.style.width = "406px";
          container.style.height = "904px";
        });
      });
    });

    await controller.initialize();
    await waitForIdle(map);

    check(
      container.clientWidth === 406 && container.clientHeight === 904,
      `container must resize to 406x904 during initialize(), got ${container.clientWidth}x${container.clientHeight}`,
    );

    const center = map.getCenter();
    const zoom = map.getZoom();
    check(
      Math.abs(center.lng - 116.35) < 0.05 &&
        Math.abs(center.lat - 39.91) < 0.05 &&
        zoom > 8,
      `initial bounds must be fitted after resize, got center (${center.lng}, ${center.lat}) z${zoom}`,
    );

    for (const lng of [116.3, 116.4]) {
      for (const lat of [39.9, 40.0]) {
        const p = map.project([lng, lat]);
        check(
          p.x >= 22 && p.x <= 384 && p.y >= 22 && p.y <= 486,
          `corner [${lng}, ${lat}] must project inside padded viewport [22..384, 22..486], got (${p.x}, ${p.y})`,
        );
      }
    }
    return "initial bounds fitted after container resizes from 0x0 during initialize()";
  } finally {
    controller.destroy();
    container.remove();
    window.fetch = originalFetch;
    window.EXTERNAL_PARAMS = previousParams;
  }
}
