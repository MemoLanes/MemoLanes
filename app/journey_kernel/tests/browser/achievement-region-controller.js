import { LngLat } from "maplibre-gl";
import { feature } from "./achievement-region-fixture";
import { JOURNEY_LAYER_ID } from "../../static/layers/journey-layer-interface";
import { getRegionMask as regionMask } from "../../static/achievement-region-overlay";
import { waitForRenderedFrame } from "../../static/display-ready";
import { FlutterBridge } from "../../static/flutter-bridge";
import {
  createMapControllerFixture,
  waitForIdle,
  waitForRender,
} from "./map-fixture";

function serveRegions() {
  const original = window.fetch;
  const features = new Map();
  const requests = [];
  window.fetch = async (input, options) => {
    const url = new URL(input, location.href);
    if (!url.pathname.endsWith("/region")) return original(input, options);
    const key = url.searchParams.get("key");
    requests.push(key);
    if (!features.has(key)) return new Response(null, { status: 404 });
    return Response.json(await features.get(key));
  };
  return {
    requests,
    add(id, value) {
      const key = `iso:${id}`;
      features.set(key, value);
      return key;
    },
    region(id, [west, south, east, north]) {
      return {
        regionKey: this.add(id, feature(id, west, south, east, north)),
        bounds: { west, south, east, north },
      };
    },
    restore() {
      window.fetch = original;
    },
  };
}

const regionMapStyle = {
  version: 8,
  sources: {},
  layers: [{ id: "base", type: "background" }],
};

const clearedRegion = { regionKey: null, bounds: null };
const documentId = 21;
const apply = (command) =>
  window.applyAchievementRegionCommand({ document: documentId, ...command });

async function withRegionMap(projection, run) {
  const previous = window.EXTERNAL_PARAMS;
  const previousView = window.onMapViewChanged;
  const { controller, map, container, dispose } = createMapControllerFixture({
    projection,
    custom_basemap: true,
    map_style: regionMapStyle,
  });
  const regions = serveRegions();
  try {
    window.EXTERNAL_PARAMS = {
      cgi_endpoint: ".",
      achievement_map_document: documentId,
    };
    await controller.initialize();
    new FlutterBridge(controller).initialize();
    return await run({ map, container, regions });
  } finally {
    regions.restore();
    dispose();
    window.onMapViewChanged = previousView;
    window.EXTERNAL_PARAMS = previous;
  }
}

export function checkAchievementRegionCommands(check) {
  return withRegionMap("mercator", async ({ map, container, regions }) => {
    await waitForIdle(map);
    const baseline = map.getLayersOrder().join();
    const request = (generation, revision, lng, overrides = {}) =>
      apply({
        generation,
        revision,
        ...(lng == null
          ? clearedRegion
          : regions.region(revision, [lng - 4, 20, lng + 4, 28])),
        padding: { top: 24, right: 24, bottom: 72, left: 24 },
        ...overrides,
      });
    request(1, 1, -60);
    const ack = request(2, 2, 33);
    check(
      ack === true && map.isMoving() && !regionMask(map),
      "the replacement flies to its bounds before showing the mask",
    );
    check(
      !request(1, 1, -60) && !request(10, 3, 67, { document: 20 }),
      "stale document and command cannot supersede a newer flight",
    );
    await waitForRenderedFrame(map, () => regionMask(map)?.opacity === 1);
    check(
      Math.abs(map.getCenter().lng - 33) < 0.01,
      "only the latest destination is revealed",
    );
    const corners = [
      [29, 20],
      [37, 28],
    ];
    for (const corner of corners) {
      const { x, y } = map.project(corner);
      check(
        x >= 23 && x <= 337 && y >= 23 && y <= 169,
        "the entire region is visible above the card",
      );
    }
    const views = [];
    window.onMapViewChanged = {
      postMessage: (value) => views.push(JSON.parse(value)),
    };
    map.fire("idle");
    map.jumpTo({ center: [1, 2], zoom: 4 });
    map.fire("idle");
    map.fire("idle");
    check(
      views.length === 2 && views[1].lng === 1 && views[1].lat === 2,
      "a quick manual pan saves its final position once for WebView recovery",
    );
    const manual = window.getCurrentMapView();
    request(3, 2, 33);
    map.setStyle(regionMapStyle, { diff: false });
    await waitForIdle(map);
    check(
      window.getCurrentMapView() === manual && !!regionMask(map),
      "retry and style restoration preserve the manual camera and polygon",
    );
    const previousMask = regionMask(map);
    request(4, 3, -60);
    if (!window.matchMedia("(prefers-reduced-motion: reduce)").matches) {
      check(
        regionMask(map) === previousMask,
        "the old mask remains attached while it fades out",
      );
    }
    request(5, null, null);
    check(!regionMask(map), "leaving the tab interrupts an unfinished fade");
    await waitForIdle(map);
    check(
      !regionMask(map) && map.getLayersOrder().join() === baseline,
      "leaving the tab cancels an in-flight reveal and keeps the basemap",
    );
    const cleared = window.getCurrentMapView();
    request(6, 3, -60, { bounds: null });
    await waitForRenderedFrame(map, () => !!regionMask(map));
    check(
      !!regionMask(map) &&
        map.getPadding().bottom === 72 &&
        window.getCurrentMapView() === cleared,
      "a recovered document restores the drawing and padding without refitting",
    );
    request(7, null, null);
    container.style.height = "80px";
    map.resize();
    request(8, 3, -60);
    check(
      !map.isMoving() && !regionMask(map),
      "the WebView is too small to fit",
    );
    container.style.height = "380px";
    map.resize();
    await waitForIdle(map);
    check(
      Math.abs(map.getCenter().lng + 60) < 0.01 && !!regionMask(map),
      "a previously cleared revision can fit after a pending resize",
    );
    request(9, null, null);
    window.refreshMapData({
      type: "view",
      view: { lng: 55, lat: 4, zoom: 7 },
    });
    request(10, null, null);
    await waitForIdle(map);
    check(
      Math.abs(map.getCenter().lng - 55) < 0.01 && !regionMask(map),
      "retrying a clear does not stop a new journey animation",
    );
    request(11, 4, 33);
    await waitForIdle(map);
    const mask = regionMask(map);
    apply({
      generation: 12,
      revision: 5,
      regionKey: "iso:4",
      bounds: { west: 29, south: 20, east: 37, north: 28 },
      padding: { top: 24, right: 24, bottom: 24, left: 24 },
    });
    check(
      !!mask && regionMask(map) === mask && map.isMoving(),
      "collapsing the card keeps the mask visible while refitting",
    );
    const screenshot = await window.captureMapScreenshot();
    check(
      map.isMoving() && screenshot.startsWith("data:image/png;base64,"),
      "a screenshot captures the current frame during a refit",
    );
    container.style.height = "400px";
    map.resize();
    await waitForIdle(map);
    check(
      regionMask(map) === mask &&
        regions.requests.filter((key) => key === "iso:4").length === 1,
      "a refit reuses the same region mask without fetching it again",
    );
    // Resizing a split-screen map can leave the card's padding unchanged.
    container.style.width = "160px";
    map.resize();
    await waitForIdle(map);
    for (const corner of corners) {
      const { x } = map.project(corner);
      check(
        x >= 23 && x <= 137,
        "the narrowed map must still fit both sides of the region",
      );
    }
    check(
      regionMask(map) === mask,
      "a viewport resize keeps the selected mask",
    );
    map.fire("dragstart");
    map.jumpTo({ center: [1, 2], zoom: 4 });
    const panned = window.getCurrentMapView();
    container.style.width = "320px";
    map.resize();
    await waitForIdle(map);
    check(
      window.getCurrentMapView() === panned && regionMask(map) === mask,
      "resizing after a manual pan preserves the camera and the mask",
    );
    const delayed = Promise.withResolvers();
    const select = (generation, regionKey, revision = generation) =>
      apply({
        generation,
        revision,
        regionKey,
        bounds: null,
        padding: { top: 24, right: 24, bottom: 24, left: 24 },
      });
    select(13, regions.add(5, delayed.promise));
    select(14, "iso:5");
    check(
      (await window.captureMapScreenshot()).startsWith(
        "data:image/png;base64,",
      ),
      "a pending boundary does not block a screenshot",
    );
    select(15, regions.add(6, feature(6, -1, -1, 2, 3)));
    await waitForRenderedFrame(
      map,
      () => !!regionMask(map) && regionMask(map) !== mask,
    );
    const latest = regionMask(map);
    delayed.resolve(feature(5, 1, 2, 3, 4));
    await waitForRender(map);
    check(
      !!latest &&
        regionMask(map) === latest &&
        regions.requests.filter((key) => key === "iso:5").length === 1,
      "a pending refit shares its request and a late response cannot replace the latest mask",
    );
    select(16, "iso:7");
    await waitForRenderedFrame(map, () => !regionMask(map));
    select(17, regions.add(7, feature(7, -1, -1, 2, 3)), 16);
    await waitForRenderedFrame(map, () => !!regionMask(map));
    check(
      regions.requests.filter((key) => key === "iso:7").length === 2,
      "a repeated command retries a failed fetch without a new camera revision",
    );
    // MapLibre also signals context loss before a worker restart, while
    // the previous style is still attached.
    map.fire("webglcontextlost", {
      originalEvent: new Event("webglcontextlost"),
    });
    check(
      !map.getLayer(JOURNEY_LAYER_ID),
      "loss retires the old journey layer",
    );
    return "Achievement camera fitting, reveal, screenshot and cleanup";
  });
}

export function checkAchievementGlobeTransition(check) {
  return withRegionMap("globe", async ({ map, container, regions }) => {
    container.style.width = "390px";
    container.style.height = "780px";
    map.resize();
    await waitForIdle(map);

    // A 28px status inset and 90px navigation area leave 146px of clear
    // map above the expanded card on a 390 x 780 phone.
    const open = { top: 44, right: 28, bottom: 590, left: 28 };
    const closed = { ...open, bottom: 182 };
    // CHN display bounds, including the islands east of the antimeridian.
    const uk = [-13.69, 49.91, 1.77, 60.85];
    const china = [73.6, 9.68, 134.77, 53.57];
    const nz = [165.89, -52.6, 188.81, -8.54];
    // The globe's visible size at a fixed Mercator zoom varies by latitude.
    const globeZoom = () =>
      map.getZoom() -
      Math.log2(
        Math.cos(
          (Math.min(85.051129, Math.abs(map.getCenter().lat)) * Math.PI) / 180,
        ),
      );
    let generation = 0;
    async function select(box, padding) {
      const [west, south, east, north] = box;
      const samples = [globeZoom()];
      const minBottom = Math.min(map.getPadding().bottom, padding.bottom);
      let lowestBottom = minBottom;
      const onMove = () => {
        samples.push(globeZoom());
        lowestBottom = Math.min(lowestBottom, map.getPadding().bottom);
      };
      map.on("move", onMove);
      generation++;
      apply({
        generation,
        revision: generation,
        ...regions.region(west, box),
        padding,
      });
      await waitForIdle(map);
      map.off("move", onMove);
      const floor = Math.min(samples[0], globeZoom());
      check(
        lowestBottom >= minBottom - 1,
        `Region ${box} briefly reset the viewport padding to ${lowestBottom}px`,
      );
      check(
        samples.length > 2 && Math.min(...samples) >= floor - 0.05,
        `Region ${box} zoomed out to ${Math.min(...samples)} between ${samples[0]} and ${globeZoom()}`,
      );
      check(!!regionMask(map), `Region ${box} was not revealed after fitting`);

      // On a globe, parallels and meridians curve between the corners.
      const edge = [];
      for (let i = 0; i <= 8; i++) {
        const lng = west + ((east - west) * i) / 8;
        const lat = south + ((north - south) * i) / 8;
        edge.push([lng, south], [lng, north], [west, lat], [east, lat]);
      }
      const points = edge.map((point) => map.project(point));
      check(
        points.every(
          ({ x, y }, i) =>
            x >= padding.left - 2 &&
            x <= 390 - padding.right + 2 &&
            y >= padding.top - 2 &&
            y <= 780 - padding.bottom + 2 &&
            map.unproject(points[i]).distanceTo(LngLat.convert(edge[i])) < 1000,
        ),
        `Region ${box} is clipped by the horizon or the card`,
      );
      const ys = points.map((p) => p.y);
      const height = Math.max(...ys) - Math.min(...ys);
      check(
        height >= (780 - padding.top - padding.bottom) * 0.7,
        `Region ${box} only occupies ${height}px above the card`,
      );
      return height;
    }
    await select(uk, open);
    await select(china, open);
    const beforeBack = window.getCurrentMapView();
    const point = map.project([116.4, 39.9]);
    const revision = generation;
    async function clearRegion(padding, activeRevision = revision) {
      apply({
        generation: ++generation,
        revision: activeRevision,
        ...clearedRegion,
        padding,
      });
      await waitForIdle(map);
      if (activeRevision !== null && regionMask(map))
        await waitForRenderedFrame(map, () => !regionMask(map));
    }
    await clearRegion(open);
    check(
      !regionMask(map) &&
        window.getCurrentMapView() === beforeBack &&
        map.project([116.4, 39.9]).dist(point) < 0.01,
      "back from China clears the mask without shifting the visible map",
    );
    const smallGlobe = globeZoom();
    await clearRegion(closed);
    check(
      !regionMask(map) &&
        map.getPadding().bottom === closed.bottom &&
        map.project([116.4, 39.9]).y > point.y + 80 &&
        globeZoom() > smallGlobe + 0.5,
      "collapsing the list moves China down and enlarges it without a mask",
    );
    await clearRegion(open);
    check(
      !regionMask(map) && map.project([116.4, 39.9]).dist(point) < 1,
      "expanding the list restores the unobstructed view above it",
    );
    map.fire("dragstart");
    map.jumpTo({ center: [10, 25], zoom: 3 });
    const manualCenter = map.getCenter();
    const manualZoom = map.getZoom();
    await clearRegion(closed);
    check(
      !regionMask(map) &&
        map.getPadding().bottom === closed.bottom &&
        map.getCenter().distanceTo(manualCenter) < 1 &&
        Math.abs(map.getZoom() - manualZoom) < 0.001,
      "collapsing after a manual pan keeps the user's center and zoom",
    );
    const initialHeight = await select(nz, open);
    const largerHeight = await select(nz, closed);
    check(
      largerHeight > initialHeight * 2,
      "collapsing the card enlarges New Zealand",
    );
    await clearRegion(open, null);
    check(
      !regionMask(map) &&
        Object.values(map.getPadding()).every((value) => value === 0),
      "leaving Achievements restores normal navigation",
    );
    return "Achievement globe transitions preserve apparent scale and card clearance";
  });
}

export function checkPolarAchievementRegion(check) {
  return withRegionMap("globe", async ({ map, container, regions }) => {
    map.jumpTo({ center: [0, 20], zoom: 7 });
    const padding = { top: 24, right: 24, bottom: 232, left: 24 };
    const request = {
      generation: 1,
      revision: 1,
      padding,
      ...regions.region("polar", [16, 82, 24, 87]),
    };
    apply(request);
    check(
      !map.isMoving() && !regionMask(map),
      "a polar fit also waits for space",
    );
    container.style.height = "440px";
    map.resize();
    await waitForIdle(map);
    check(
      map.getCenter().lat > 80 &&
        map.getProjection().type === "vertical-perspective" &&
        !!regionMask(map),
      "the deferred polar flight keeps its globe projection until reveal",
    );
    const back = { ...request, generation: 2, ...clearedRegion };
    apply(back);
    await waitForRenderedFrame(map, () => !regionMask(map));
    check(
      !regionMask(map) && map.getPadding().bottom === padding.bottom,
      "back from a polar region preserves the viewport",
    );
    apply({ ...back, generation: 3, revision: null });
    check(
      !regionMask(map) && map.getPadding().bottom === 0,
      "leaving a polar region removes its special padding",
    );
    return "Achievement polar region fit and camera cleanup";
  });
}
