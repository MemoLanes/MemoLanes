import { LngLat, Map as MapLibreMap } from "maplibre-gl";
import { achievementFogMask } from "../../static/layers/achievement-region-mask";
import { JourneyCanvasLayer } from "../../static/layers/journey-canvas-layer";
import { JOURNEY_LAYER_ID } from "../../static/layers/journey-layer-interface";
import { createAchievementRegionOverlay } from "../../static/achievement-region-overlay";
import { waitForRenderedFrame } from "../../static/display-ready";
import { FlutterBridge } from "../../static/flutter-bridge";
import { getFogStyle } from "../../static/fog-style";
import { createPolarCameraConstrain } from "../../static/polar-camera-policy";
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

const regionMask = (map) =>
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
  for (const [type, palette] of [
    ["mercator", "dark"],
    ["mercator", "light"],
    ["globe", "dark"],
    ["globe", "light"],
  ]) {
    const fog = getFogStyle(palette).rgba;
    const base = [208, 216, 224, 255];
    const fogged = (opacity) => [
      ...base
        .slice(0, 3)
        .map((v, i) => Math.round(v * (1 - opacity) + 255 * fog[i] * opacity)),
      255,
    ];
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
            paint: { "background-color": "#d0d8e0" },
          },
        ],
      },
    });
    const project = (...positions) =>
      positions.map((position) => map.project(position));
    const assertPixel = (actual, expected, label) =>
      check(
        actual.every((v, i) => Math.abs(v - expected[i]) <= 1),
        `${type} ${palette}: ${label}: expected ${expected}, got ${actual}`,
      );
    const params = window.EXTERNAL_PARAMS;
    window.EXTERNAL_PARAMS = { ...params, cgi_endpoint: "." };
    try {
      await waitForIdle(map);
      const refreshes = new Set();
      const paints = new Set();
      const layer = new JourneyCanvasLayer(
        map,
        {
          registerTileBufferCallback: (callback) => paints.add(callback),
          unregisterTileBufferCallback: (callback) => paints.delete(callback),
          registerRefreshCallback(callback) {
            refreshes.add(callback);
          },
          unregisterRefreshCallback(callback) {
            refreshes.delete(callback);
          },
        },
        JOURNEY_LAYER_ID,
        fog,
        [0, 0, 0, 0],
      );
      layer.initialize();
      const set = createAchievementRegionOverlay(map);
      const box = feature("box", -18, -15, 18, 15);
      box.geometry.coordinates.push(
        feature("hole", 2, -7, 14, 7).geometry.coordinates[0].slice().reverse(),
      );
      const probes = project([-8, 0], [8, 0], [27, 0]);
      const [baseline] = await readPixelsAt(map, probes);
      assertPixel(baseline, fogged(fog[3]), "original fog");
      set(box);
      const boundary = map.project([-18, 0]);
      const [core, hole, outside, ...edge] = await readPixelsAt(map, [
        ...probes,
        ...Array.from({ length: 21 }, (_, i) => ({
          x: boundary.x + i - 10,
          y: boundary.y,
        })),
      ]);
      assertPixel(core, baseline, "the selected interior keeps one fog layer");
      assertPixel(
        outside,
        fogged(1 - (1 - fog[3]) ** 2),
        "two fog layers outside",
      );
      assertPixel(hole, outside, "holes receive the exterior fog");
      const reds = edge.map((pixel) => pixel[0]);
      const stops = [
        [10, 0],
        [0, 0.5],
        [-10, 1],
      ];
      // Positive offsets point inside along both the western and northern edges.
      const north = map.project([-8, 15]);
      const northPixels = await readPixelsAt(
        map,
        stops.map(([offset]) => ({
          x: north.x,
          y: north.y + offset,
        })),
      );
      stops.forEach(([offset, expected], index) => {
        for (const red of [reds[10 + offset], northPixels[index][0]]) {
          const strength = (core[0] - red) / (core[0] - outside[0]);
          check(
            Math.abs(strength - expected) <= 0.05,
            `${type} ${palette}: expected ${expected} extra fog at ${offset}px inside, got ${strength}`,
          );
        }
      });
      check(
        reds.every((v, i) => i === 0 || v >= reds[i - 1] - 1) &&
          reds.filter((v) => v > outside[0] + 1 && v < core[0] - 1).length >= 3,
        `${type} ${palette}: fog feathers smoothly across the coast (${reds})`,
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
        narrow[0] > outside[0] && narrow[0] <= core[0] + 1,
        `${type}: a narrow island remains visible (${narrow})`,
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
      check(
        stripCore[0] <= core[0] + 1 &&
          stripOutside[0] >= outside[0] - 1 &&
          Math.abs(stripCore[0] - stripOutside[0]) < (core[0] - outside[0]) / 2,
        `${type}: a one-CSS-pixel strip stays soft at DPR 3 (${stripCore}, ${stripOutside})`,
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
      map.jumpTo({ center: [0, 0] });
      const [front] = await readPixelsAt(map, project([0, 0]));
      assertPixel(
        front,
        outside,
        "an off-screen selection still doubles the fog",
      );
      if (type === "globe") {
        map.setTransformConstrain(createPolarCameraConstrain(0, 14));
        map.jumpTo({ center: [0, 87], zoom: 2 });
        set(feature("polar", 0, 73, 90, 90));
        const [polar, unselected] = await readPixelsAt(
          map,
          project([16, 87], [-16, 87]),
        );
        assertPixel(polar, core, "selected polar meridians retain one layer");
        assertPixel(
          unselected,
          outside,
          "other polar meridians have two layers",
        );
        map.setProjection({ type: "vertical-perspective" });
        map.jumpTo({ center: [0, 81], zoom: 11 });
        set(feature("polar-detail", -1, 80, 0, 82));
        const [west, east] = await readPixelsAt(map, [
          { x: 140, y: 120 },
          { x: 220, y: 120 },
        ]);
        assertPixel(west, core, "the enlarged globe keeps the selected tile");
        assertPixel(east, outside, "the enlarged globe aligns the region edge");
        map.setProjection({ type });
        map.setTransformConstrain(null);
        map.jumpTo({ center: [0, 0], zoom: 2 });
      }

      // The equatorial track is a transparent opening in the fog texture.
      const track = [];
      for (let y = 254; y < 258; y++) {
        for (let x = 0; x < 512; x++) track.push(x, y);
      }
      layer.redrawCanvas(0, 0, 1, 1, 0, 9, {
        get_tile_pixels: () => new Uint16Array(track),
      });
      set(box);
      const [inTrack, inHole, outTrack, nearby] = await readPixelsAt(map, [
        ...probes,
        map.project([27, 6]),
      ]);
      assertPixel(inTrack, base, "the selected track stays unchanged");
      assertPixel(inHole, baseline, "the overlay covers tracks in holes");
      assertPixel(outTrack, baseline, "the overlay covers exterior tracks");
      assertPixel(
        nearby,
        outside,
        "the texture outside the track gets two layers",
      );
      set(null);
      const [restored, originalTrack] = await readPixelsAt(
        map,
        project([27, 6], [27, 0]),
      );
      assertPixel(restored, baseline, "clearing restores the original fog");
      assertPixel(originalTrack, base, "clearing preserves the track");

      if (
        type === "mercator" &&
        palette === "dark" &&
        !window.matchMedia("(prefers-reduced-motion: reduce)").matches
      ) {
        // Sample real composited pixels, including an uncovered track inside.
        for (const target of [box, null]) {
          const samples = [];
          let finished = false;
          set(target, 300).then(() => (finished = true));
          do {
            const [inside, exterior] = await readPixelsAt(map, probes);
            assertPixel(inside, base, "a fade preserves the interior track");
            samples.push(exterior[0]);
          } while (!finished);
          const [last] = await readPixelsAt(map, [probes[2]]);
          assertPixel(
            last,
            target ? baseline : base,
            "fade reaches its target",
          );
          samples.push(last[0]);
          if (target) samples.reverse();
          check(
            samples.some((value) => value > baseline[0] && value < base[0]) &&
              samples.every((value, i) => !i || value >= samples[i - 1]),
            `the exterior track fades smoothly (${samples})`,
          );
        }
      }

      set(box);
      await waitForRender(map);
      const gl = map.getCanvas().getContext("webgl2");
      const oldMask = achievementFogMask(map, gl)?.texture;
      check(
        gl.isTexture(oldMask) && refreshes.size === 1 && paints.size === 1,
        "the old style owns a mask and both listeners",
      );
      map.setStyle(
        {
          version: 8,
          projection: { type },
          sources: {},
          layers: [{ id: JOURNEY_LAYER_ID, type: "background" }],
        },
        { diff: false },
      );
      await waitForIdle(map);
      check(
        !layer.isReadyForDisplay(),
        "the replacement is not the old canvas",
      );
      layer.remove();
      layer.remove(); // A later cleanup must still leave the new style alone.
      check(
        !gl.isTexture(oldMask) && refreshes.size === 0 && paints.size === 0,
        "replacing a style releases its mask and both listeners",
      );
      check(
        map.getLayer(JOURNEY_LAYER_ID)?.type === "background",
        "cleanup preserves the replacement style's layer of the same name",
      );
      map.removeLayer(JOURNEY_LAYER_ID);
      set(feature("empty", -18, -15, 18, 15));
      map.jumpTo({ center: [0, 0] });
      const [transparent] = await readPixelsAt(map, project([0, 0]));
      assertPixel(
        transparent,
        [0, 0, 0, 0],
        "an empty style remains transparent",
      );
      reports.push(
        `Achievement ${type} ${palette} fog: feathered overlay covers exterior tracks`,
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
  const previousView = window.onMapViewChanged;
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
        !regionMask(map),
      "the replacement flies to its bounds before showing the mask",
    );
    check(
      !request(1, 1, -60) && !request(10, 3, 67, 20),
      "stale document and command cannot supersede a newer flight",
    );
    await window.captureMapScreenshot(true);
    const gl = map.getCanvas().getContext("webgl2");
    check(
      achievementFogMask(map, gl)?.opacity === 1 &&
        Math.abs(map.getCenter().lng - 33) < 0.01,
      "an immediate screenshot waits for the latest destination and its fade",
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
    map.setStyle(style, { diff: false });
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
    request(6, 3, -60, 21, false);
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
    window.flyToView({ lng: 55, lat: 4, zoom: 7 });
    request(10, null, null);
    await waitForIdle(map);
    check(
      Math.abs(map.getCenter().lng - 55) < 0.01 && !regionMask(map),
      "retrying a clear does not stop a new journey animation",
    );
    request(11, 4, 33);
    await waitForIdle(map);
    const mask = regionMask(map);
    window.applyAchievementRegionCommand({
      document: 21,
      generation: 12,
      revision: 5,
      featureGeoJson: JSON.stringify(feature(4, 29, 20, 37, 28)),
      bounds: { west: 29, south: 20, east: 37, north: 28 },
      padding: { top: 24, right: 24, bottom: 24, left: 24 },
    });
    check(
      !!mask && regionMask(map) === mask && map.isMoving(),
      "collapsing the card keeps the mask visible while refitting",
    );
    const screenshot = await window.captureMapScreenshot(true);
    check(
      !map.isMoving() && screenshot.startsWith("data:image/png;base64,"),
      "an immediate screenshot waits for the collapsed region to finish fitting",
    );
    await waitForIdle(map);
    check(regionMask(map) === mask, "a refit reuses the same region mask");
    // Resizing a split-screen map can leave the card's padding unchanged.
    container.style.width = "160px";
    map.resize();
    await waitForIdle(map);
    for (const corner of [
      [29, 20],
      [37, 28],
    ]) {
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
  } finally {
    dispose();
    window.onMapViewChanged = previousView;
    window.EXTERNAL_PARAMS = previous;
  }
}

export async function checkAchievementGlobeTransition(check) {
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
      achievement_map_document: 33,
    };
    container.style.width = "390px";
    container.style.height = "780px";
    map.resize();
    await controller.initialize();
    new FlutterBridge(controller).initialize();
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
      window.applyAchievementRegionCommand({
        document: 33,
        generation,
        revision: generation,
        featureGeoJson: JSON.stringify(feature(west, ...box)),
        bounds: { west, south, east, north },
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
    async function showList(padding) {
      window.applyAchievementRegionCommand({
        document: 33,
        generation: ++generation,
        revision,
        featureGeoJson: null,
        bounds: null,
        padding,
      });
      await waitForIdle(map);
      if (regionMask(map))
        await waitForRenderedFrame(map, () => !regionMask(map));
    }
    await showList(open);
    check(
      !regionMask(map) &&
        window.getCurrentMapView() === beforeBack &&
        map.project([116.4, 39.9]).dist(point) < 0.01,
      "back from China clears the mask without shifting the visible map",
    );
    const smallGlobe = globeZoom();
    await showList(closed);
    check(
      !regionMask(map) &&
        map.getPadding().bottom === closed.bottom &&
        map.project([116.4, 39.9]).y > point.y + 80 &&
        globeZoom() > smallGlobe + 0.5,
      "collapsing the list moves China down and enlarges it without a mask",
    );
    await showList(open);
    check(
      !regionMask(map) && map.project([116.4, 39.9]).dist(point) < 1,
      "expanding the list restores the unobstructed view above it",
    );
    map.fire("dragstart");
    map.jumpTo({ center: [10, 25], zoom: 3 });
    const manualCenter = map.getCenter();
    const manualZoom = map.getZoom();
    await showList(closed);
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
    window.applyAchievementRegionCommand({
      document: 33,
      generation: ++generation,
      revision: null,
      featureGeoJson: null,
      bounds: null,
      padding: open,
    });
    await waitForIdle(map);
    check(
      !regionMask(map) &&
        Object.values(map.getPadding()).every((value) => value === 0),
      "leaving Achievements restores normal navigation",
    );
    return "Achievement globe transitions preserve apparent scale and card clearance";
  } finally {
    dispose();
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
    window.applyAchievementRegionCommand({
      ...request,
      generation: 2,
      featureGeoJson: null,
      bounds: null,
    });
    await waitForRenderedFrame(map, () => !regionMask(map));
    check(
      !regionMask(map) && map.getPadding().bottom === padding.bottom,
      "back from a polar region preserves the viewport",
    );
    window.applyAchievementRegionCommand({
      ...request,
      generation: 3,
      revision: null,
      featureGeoJson: null,
      bounds: null,
    });
    check(
      !regionMask(map) && map.getPadding().bottom === 0,
      "leaving a polar region removes its special padding",
    );
    return "Achievement polar region fit and camera cleanup";
  } finally {
    dispose();
    window.EXTERNAL_PARAMS = previous;
  }
}
