import { Map as MapLibreMap } from "maplibre-gl";
import { CanvasMeshLayer } from "../../static/layers/canvas-mesh-layer";
import { JOURNEY_LAYER_ID } from "../../static/layers/journey-layer-interface";
import { createAchievementRegionOverlay } from "../../static/achievement-region-overlay";
import { FlutterBridge } from "../../static/flutter-bridge";
import {
  createMapContainer,
  createMapControllerFixture,
  waitForIdle,
  waitForRender,
} from "./map-fixture";

function feature(id, west, south, east, north) {
  return {
    type: "Feature",
    id,
    properties: { region: id },
    geometry: {
      type: "Polygon",
      coordinates: [
        [
          [west, south],
          [east, south],
          [east, north],
          [west, north],
          [west, south],
        ],
      ],
    },
  };
}

const highlight = (map) =>
  map
    .getLayersOrder()
    .map((id) => map.getLayer(id))
    .find(
      (layer) =>
        layer?.type === "custom" &&
        layer.id.startsWith("memolanes-achievement-region-mask"),
    );

async function readPixelsAt(map, points) {
  let result;
  map.once("render", () => {
    const canvas = map.getCanvas();
    const gl = canvas.getContext("webgl2");
    result = points.map(({ x, y }) => {
      const rgba = new Uint8Array(4);
      gl.readPixels(
        Math.floor((x * gl.drawingBufferWidth) / canvas.clientWidth),
        gl.drawingBufferHeight -
          1 -
          Math.floor((y * gl.drawingBufferHeight) / canvas.clientHeight),
        1,
        1,
        gl.RGBA,
        gl.UNSIGNED_BYTE,
        rgba,
      );
      return Array.from(rgba);
    });
  });
  await waitForRender(map);
  return result;
}

export async function checkAchievementRevealPixels(check) {
  const reports = [];
  for (const type of ["mercator", "globe"]) {
    const container = createMapContainer(360, 240);
    const map = new MapLibreMap({
      container,
      center: [0, 0],
      zoom: 2,
      pixelRatio: 3,
      attributionControl: false,
      style: {
        version: 8,
        projection: { type },
        sources: {},
        layers: [
          {
            id: "background",
            type: "background",
            paint: { "background-color": "#304050" },
          },
        ],
      },
    });
    const project = (...positions) =>
      positions.map((position) => map.project(position));
    const assertPixel = (actual, expected, label) =>
      check(
        actual.every((v, i) => Math.abs(v - expected[i]) <= 1),
        `${type}: ${label}: expected ${expected}, got ${actual}`,
      );
    const params = window.EXTERNAL_PARAMS;
    window.EXTERNAL_PARAMS = { ...params, cgi_endpoint: "." };
    try {
      await waitForIdle(map);
      map.addLayer(
        new CanvasMeshLayer(
          map,
          JOURNEY_LAYER_ID,
          [0, 0, 0, 0.5],
          [0, 0, 0, 0],
          {
            registerRefreshCallback() {},
            unregisterRefreshCallback() {},
          },
        ),
      );
      const set = createAchievementRegionOverlay(map);
      const box = feature("box", -18, -15, 18, 15);
      box.geometry.coordinates.push(
        feature("hole", 4, -4, 9, 4).geometry.coordinates[0].slice().reverse(),
      );
      set(box);
      const boundary = map.project([-18, 0]);
      const [core, hole, outside, edge, shoulder] = await readPixelsAt(map, [
        ...project([0, 0], [6, 0], [24, 0]),
        { x: boundary.x + 3, y: boundary.y },
        { x: boundary.x + 9, y: boundary.y },
      ]);
      check(
        shoulder[2] - outside[2] < (core[2] - outside[2]) * 0.6,
        `${type}: the coast is not traced by a bright shoulder (${outside}, ${shoulder}, ${core})`,
      );
      assertPixel(
        core,
        [33, 44, 54, 255],
        "selection reduces existing fog without tinting the basemap",
      );
      assertPixel(hole, [24, 32, 40, 255], "a hole remains unchanged");
      assertPixel(
        outside,
        [24, 32, 40, 255],
        "the unselected fog remains unchanged",
      );
      check(
        edge[2] > outside[2] && edge[2] < core[2],
        `${type}: the lift tapers inside the boundary (${edge})`,
      );

      const thin = feature("thin", -11, -0.45, 11, 0.45);
      const left = feature("clipped", -70, -14, -20, 14);
      set({
        ...thin,
        geometry: {
          type: "MultiPolygon",
          coordinates: [thin.geometry.coordinates, left.geometry.coordinates],
        },
      });
      const [narrow, clipped] = await readPixelsAt(map, [
        map.project([0, 0]),
        { x: 1, y: 120 },
      ]);
      check(
        narrow[2] > outside[2] && narrow[2] < core[2],
        `${type}: a narrow component keeps some lift (${narrow})`,
      );
      assertPixel(
        clipped,
        core,
        "the edge of the viewport is not a region boundary",
      );
      const strip = feature("thin-high-dpr", -11, -0.09, 11, 0.09);
      set(strip);
      const [stripCore, stripOutside] = await readPixelsAt(
        map,
        project([0, 0], [0, 0.3]),
      );
      assertPixel(
        stripCore,
        outside,
        "a one-CSS-pixel strip does not become a bright line at DPR 3",
      );
      assertPixel(
        stripOutside,
        outside,
        "thin selections do not brighten outside their edge",
      );

      map.jumpTo({ center: [180, 0] });
      const east = feature("date", 155, -18, 180, 18);
      const west = feature("date", -180, -18, -155, 18);
      set({
        ...east,
        geometry: {
          type: "MultiPolygon",
          coordinates: [east.geometry.coordinates, west.geometry.coordinates],
        },
      });
      const positions = project([177, 0], [180, 0], [183, 0]);
      const dateline = await readPixelsAt(map, positions);
      dateline.forEach((pixel, i) =>
        assertPixel(
          pixel,
          core,
          `the joined dateline pieces have no inner seam (${JSON.stringify({ i, positions, dateline, visible: map.coveringTiles({ tileSize: 512 }).map((t) => [t.canonical.x, t.canonical.y, t.wrap]) })})`,
        ),
      );
      if (type === "globe") {
        map.jumpTo({ center: [0, 0] });
        const [front] = await readPixelsAt(map, project([0, 0]));
        assertPixel(
          front,
          outside,
          "geometry behind the globe cannot brighten its front",
        );
        map.jumpTo({ center: [20, 87], zoom: 2 });
        set(feature("south", -15, -37, 15, -17));
        const poles = project([45, 87], [-85, 87]);
        const [polarBase, unselectedBase] = await readPixelsAt(map, poles);
        set(feature("polar", 0, 73, 90, 90));
        const [polar, unselected] = await readPixelsAt(map, poles);
        check(
          polar[2] > polarBase[2],
          `the polar cap follows the selected meridians (${polarBase} → ${polar})`,
        );
        assertPixel(
          unselected,
          unselectedBase,
          "the other side of the pole remains unchanged",
        );
      }

      map.setStyle(
        { version: 8, projection: { type }, sources: {}, layers: [] },
        { diff: false },
      );
      await waitForIdle(map);
      set(feature("empty", -18, -15, 18, 15));
      map.jumpTo({ center: [0, 0] });
      const [transparent] = await readPixelsAt(map, project([0, 0]));
      assertPixel(
        transparent,
        [0, 0, 0, 0],
        "an empty style remains transparent",
      );
      reports.push(
        `Achievement ${type} fog reveal: boundaries, holes, islands, and seams`,
      );
    } finally {
      map.remove();
      container.remove();
      window.EXTERNAL_PARAMS = params;
    }
  }
  return reports;
}

export async function checkAchievementRegionCommands(check) {
  const style = {
    version: 8,
    sources: {},
    layers: [{ id: "basemap", type: "background" }],
  };
  const previous = window.EXTERNAL_PARAMS;
  const previousTap = window.onMapTap;
  const { controller, map, container, dispose } = createMapControllerFixture({
    projection: "mercator",
    custom_basemap: true,
    map_style: style,
  });
  try {
    window.EXTERNAL_PARAMS = {
      cgi_endpoint: ".",
      achievement_map_document: 21,
    };
    await controller.initialize();
    new FlutterBridge(controller).initialize();
    await waitForIdle(map);
    const baseline = map.getLayersOrder().join();
    const start = window.getCurrentMapView();
    const taps = [];
    window.onMapTap = { postMessage: (value) => taps.push(JSON.parse(value)) };
    const tap = () => {
      for (const type of ["pointerdown", "pointerup"])
        map.getCanvas().dispatchEvent(
          new PointerEvent(type, {
            pointerId: 1,
            clientX: 180,
            clientY: 120,
          }),
        );
    };
    window.setMapTapEnabled(21, 1, true);
    tap();
    window.setMapTapEnabled(21, 2, true);
    window.setMapTapEnabled(21, 1, false);
    window.setMapTapEnabled(20, 3, false);
    tap();
    await new Promise((resolve) => setTimeout(resolve, 550));
    check(
      taps.length === 1 &&
        taps[0].document === 21 &&
        taps[0].lease === 2 &&
        Math.abs(taps[0].lng) < 1e-5 &&
        Math.abs(taps[0].lat) < 1e-5,
      "only the new tab receives a tap at its map coordinates",
    );
    check(
      window.getCurrentMapView() === start && !highlight(map),
      "opening Achievements does not select a region or move the camera",
    );

    const request = (generation, revision, lng, document = 21, fit = true) =>
      window.applyAchievementRegionCommand({
        document,
        generation,
        revision,
        featureGeoJson:
          lng == null
            ? null
            : JSON.stringify(feature(revision, lng - 4, 20, lng + 4, 28)),
        bounds:
          lng == null || !fit
            ? null
            : { west: lng - 4, south: 20, east: lng + 4, north: 28 },
        padding: { top: 24, right: 24, bottom: 72, left: 24 },
      });
    request(1, 1, -60);
    const ack = request(2, 2, 33);
    check(
      ack.document === 21 &&
        ack.generation === 2 &&
        map.isMoving() &&
        !highlight(map),
      "the replacement flies to its bounds before showing the mask",
    );
    check(
      !request(1, 1, -60) && !request(10, 3, 67, 20),
      "stale document and command cannot supersede a newer flight",
    );
    await waitForIdle(map);
    check(
      !!highlight(map) && Math.abs(map.getCenter().lng - 33) < 0.01,
      "the latest selection is highlighted at its destination",
    );
    for (const corner of [
      [29, 20],
      [37, 28],
    ]) {
      const { x, y } = map.project(corner);
      check(
        x >= 23 && x <= 337 && y >= 23 && y <= 169,
        "the entire region is visible above the card",
      );
    }
    map.jumpTo({ center: [1, 2], zoom: 4 });
    const manual = window.getCurrentMapView();
    request(3, 2, 33);
    map.setStyle(style, { diff: false });
    await waitForIdle(map);
    check(
      window.getCurrentMapView() === manual && !!highlight(map),
      "retry and style restoration preserve the manual camera and polygon",
    );
    request(4, 3, -60);
    request(5, 3, null);
    await waitForIdle(map);
    check(
      !highlight(map) && map.getLayersOrder().join() === baseline,
      "leaving the tab cancels an in-flight reveal and keeps the basemap",
    );
    const cleared = window.getCurrentMapView();
    request(6, 3, -60, 21, false);
    check(
      !!highlight(map) && window.getCurrentMapView() === cleared,
      "a recovered document can restore just the drawing",
    );
    request(7, 3, null);
    container.style.height = "80px";
    map.resize();
    request(8, 3, -60);
    check(
      !map.isMoving() && !highlight(map),
      "the WebView is too small to fit",
    );
    container.style.height = "380px";
    map.resize();
    await waitForIdle(map);
    check(
      Math.abs(map.getCenter().lng + 60) < 0.01 && !!highlight(map),
      "a previously cleared revision can fit after a pending resize",
    );
    request(9, 3, null);
    window.flyToView({ lng: 55, lat: 4, zoom: 7 });
    request(10, 3, null);
    await waitForIdle(map);
    check(
      Math.abs(map.getCenter().lng - 55) < 0.01 && !highlight(map),
      "retrying a clear does not stop a new journey animation",
    );
    request(11, 4, 33);
    await waitForIdle(map);
    const mask = highlight(map);
    window.applyAchievementRegionCommand({
      document: 21,
      generation: 12,
      revision: 5,
      featureGeoJson: JSON.stringify(feature(4, 29, 20, 37, 28)),
      bounds: { west: 29, south: 20, east: 37, north: 28 },
      padding: { top: 24, right: 24, bottom: 24, left: 24 },
    });
    check(
      !!mask && highlight(map) === mask && map.isMoving(),
      "collapsing the card keeps the highlight visible while refitting",
    );
    await waitForIdle(map);
    check(highlight(map) === mask, "a refit reuses the same region mask");
    return "Achievement map taps, camera fitting, reveal, replacement and cleanup";
  } finally {
    dispose();
    window.onMapTap = previousTap;
    window.EXTERNAL_PARAMS = previous;
  }
}

export async function checkPolarAchievementRegion(check) {
  const previous = window.EXTERNAL_PARAMS;
  const { controller, map, container, dispose } = createMapControllerFixture({
    projection: "globe",
    custom_basemap: true,
    map_style: {
      version: 8,
      sources: {},
      layers: [{ id: "base", type: "background" }],
    },
  });
  try {
    window.EXTERNAL_PARAMS = {
      cgi_endpoint: ".",
      achievement_map_document: 32,
    };
    await controller.initialize();
    new FlutterBridge(controller).initialize();
    map.jumpTo({ center: [0, 20], zoom: 7 });
    const padding = { top: 24, right: 24, bottom: 232, left: 24 };
    const request = {
      document: 32,
      generation: 1,
      revision: 1,
      padding,
      featureGeoJson: JSON.stringify(feature("polar", 16, 82, 24, 87)),
      bounds: { west: 16, south: 82, east: 24, north: 87 },
    };
    window.applyAchievementRegionCommand(request);
    check(
      !map.isMoving() && !highlight(map),
      "a polar fit also waits for space",
    );
    container.style.height = "440px";
    map.resize();
    await waitForIdle(map);
    check(
      map.getCenter().lat > 80 &&
        map.getProjection().type === "vertical-perspective" &&
        !!highlight(map),
      "the deferred polar flight keeps its globe projection until reveal",
    );
    window.applyAchievementRegionCommand({
      ...request,
      generation: 2,
      featureGeoJson: null,
      bounds: null,
    });
    check(
      !highlight(map) && map.getPadding().bottom === 0,
      "leaving a polar region removes its special padding",
    );
    return "Achievement polar region fit and camera cleanup";
  } finally {
    dispose();
    window.EXTERNAL_PARAMS = previous;
  }
}
