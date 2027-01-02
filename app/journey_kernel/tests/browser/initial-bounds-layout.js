import { MapController } from "../../static/map-controller";
import { createReactiveParams } from "../../static/params";
import {
  BLANK_STYLE,
  createMapContainer,
  waitForIdle,
  withEmptyTileEndpoint,
} from "./map-fixture";

export async function checkInitialBoundsLayout(check) {
  return await withEmptyTileEndpoint(
    "initial-bounds-test/",
    async ({ endpoint, requests }) => {
      const container = createMapContainer(0, 0);
      let controller;
      try {
        check(
          container.clientWidth === 0 && container.clientHeight === 0,
          `test container must start at 0x0, got ${container.clientWidth}x${container.clientHeight}`,
        );

        controller = new MapController({
          containerId: container.id,
          params: createReactiveParams({
            cgi_endpoint: endpoint,
            map_style: BLANK_STYLE,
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

        const zoom = map.getZoom();
        check(
          zoom > 8,
          `initial bounds must be fitted after resize, got z${zoom}`,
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

        const mercatorRequests = requests.filter(
          ({ plane }) => plane === "mercator",
        );
        check(
          mercatorRequests.length > 0 &&
            mercatorRequests.every(({ range }) => range[4] >= 8),
          `journey tile requests must wait for fitted bounds, got zooms ${mercatorRequests.map(({ range }) => range[4]).join(", ")}`,
        );

        return "initial bounds fitted after container resizes from 0x0 during initialize()";
      } finally {
        controller?.destroy();
        container.remove();
      }
    },
  );
}
