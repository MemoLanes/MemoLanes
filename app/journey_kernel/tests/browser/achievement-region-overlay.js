import { feature, readPixelsAt } from "./achievement-region-fixture";
import { Map as MapLibreMap } from "maplibre-gl";
import { JourneyCanvasLayer } from "../../static/layers/journey-canvas-layer";
import { JOURNEY_LAYER_ID } from "../../static/layers/journey-layer-interface";
import {
  createAchievementRegionOverlay,
  getRegionMask as regionMask,
} from "../../static/achievement-region-overlay";
import { getFogStyle } from "../../static/fog-style";
import { createPolarCameraConstrain } from "../../static/polar-camera-policy";
import { createMapContainer, waitForIdle, waitForRender } from "./map-fixture";

function multiPolygon(first, second) {
  return {
    ...first,
    geometry: {
      type: "MultiPolygon",
      coordinates: [first.geometry.coordinates, second.geometry.coordinates],
    },
  };
}

export async function checkAchievementRevealPixels(check) {
  const reports = [];
  // Exercise both projections and palettes.
  for (const [type, palette] of [
    ["mercator", "dark"],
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
          registerRefreshCallback: (callback) => refreshes.add(callback),
          unregisterRefreshCallback: (callback) => refreshes.delete(callback),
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
      set(multiPolygon(thin, left));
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
      set(multiPolygon(east, west));
      const positions = project([177, 0], [180, 0], [183, 0]);
      const dateline = await readPixelsAt(map, positions);
      dateline.forEach((pixel, i) =>
        assertPixel(
          pixel,
          core,
          `joined dateline pieces have no inner seam at sample ${i}`,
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
        !window.matchMedia("(prefers-reduced-motion: reduce)").matches
      ) {
        // Sample real composited pixels, including an uncovered track inside.
        for (const target of [box, null]) {
          const samples = [];
          set(target, 300);
          do {
            const [inside, exterior] = await readPixelsAt(map, probes);
            assertPixel(inside, base, "a fade preserves the interior track");
            samples.push(exterior[0]);
            if (!target && samples.length === 1) set(null, 300);
            if (!target && samples.length === 2) {
              check(
                (regionMask(map)?.opacity ?? 0) < 1,
                "clearing again does not restart the fade-out",
              );
            }
          } while (target ? regionMask(map)?.opacity !== 1 : regionMask(map));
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
      const oldMask = regionMask(map)?.texture;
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
