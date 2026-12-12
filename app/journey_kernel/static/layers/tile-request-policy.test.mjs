import assert from "node:assert/strict";
import test from "node:test";
import "../test-support/register-typescript.mjs";
const { getTileRequestRange } = await import("./tile-request-policy.ts");
const { tileXYToLngLat } = await import("./utils.ts");

import { getScreenResolvedSourceTileZoom } from "./source-tile-zoom.ts";

test("prefetches a finer source LOD before fractional cells become jagged", () => {
  assert.equal(getScreenResolvedSourceTileZoom(8, 10, 12, 0.7), 8);
  assert.equal(getScreenResolvedSourceTileZoom(8.4, 10, 12, 0.7), 8);
  assert.equal(getScreenResolvedSourceTileZoom(8.9, 10, 12, 0.7), 9);
  assert.equal(getScreenResolvedSourceTileZoom(9.12, 10, 12, 0.7), 9);
  assert.equal(getScreenResolvedSourceTileZoom(11.9, 10, 12, 0.7), 12);
  assert.equal(getScreenResolvedSourceTileZoom(12.9, 10, 12, 0.7), 12);
});

const policy = {
  maxSourceZoom: 12,
  maxSourceCellWidthCss: 0.25,
  prefetch: {
    alignmentLevels: 0,
    padding: 2,
    maxTileCount: 96,
    maxExtraTileCount: 64,
  },
};

function mapFixture(zoom, bounds) {
  return {
    zoom,
    bounds,
    getZoom() {
      return this.zoom;
    },
    getBounds() {
      const [x, y, width, height] = this.bounds;
      return {
        getSouthWest: () => tileXYToLngLat(x, y + height, 0),
        getNorthEast: () => tileXYToLngLat(x + width, y, 0),
      };
    },
  };
}

test("prefetched source window survives a small pan and refreshes before its guard is consumed", () => {
  const worldSize = 512 * 2 ** 4.6;
  const bounds = [11.999 / 32, 11.9 / 32, 200 / worldSize, 400 / worldSize];
  const map = mapFixture(4.6, bounds);
  const initial = getTileRequestRange(map, false, 10, policy);
  assert.deepEqual(initial, [21, 21, 7, 7, 6]);

  map.bounds = [bounds[0] + 1 / 64, ...bounds.slice(1)];
  assert.equal(
    getTileRequestRange(map, false, 10, policy, initial),
    initial,
    "reuse the existing request while a one-tile guard still fits",
  );
  map.bounds = [bounds[0] + 2 / 64, ...bounds.slice(1)];
  assert.deepEqual(
    getTileRequestRange(map, false, 10, policy, initial),
    [23, 21, 7, 7, 6],
    "recenter the request before the viewport reaches the loaded edge",
  );
});

test("source-resolution changes replace a prefetched window even when it covers the view", () => {
  const map = mapFixture(4.6, [0.5, 0.5, 0.01, 0.02]);
  const initial = getTileRequestRange(map, false, 10, policy);
  for (const zoom of [3.9, 5.1]) {
    map.zoom = zoom;
    assert.deepEqual(
      getTileRequestRange(map, false, 10, policy, initial),
      getTileRequestRange(map, false, 10, policy),
      "the live zoom continues to choose the source detail",
    );
  }
});

test("required source context survives the optional prefetch budget", () => {
  const z = 8;
  const map = {
    getZoom: () => 4.49,
    getBounds: () => ({
      getSouthWest: () => tileXYToLngLat(100.1, 170.9, z),
      getNorthEast: () => tileXYToLngLat(110.9, 150.1, z),
    }),
  };
  const expected = [23, 35, 7, 10, 6];
  assert.deepEqual(getTileRequestRange(map, false, 10, policy), expected);
  assert.equal(getTileRequestRange(map, false, 10, policy, expected), expected);
});

test("large viewports keep source requests within the native endpoint contract", () => {
  const map = {
    getZoom: () => 4.49,
    getBounds: () => ({
      getSouthWest: () => tileXYToLngLat(100.1, 190.9, 8),
      getNorthEast: () => tileXYToLngLat(110.9, 150.1, 8),
    }),
  };
  assert.deepEqual(
    getTileRequestRange(map, false, 10, policy),
    [24, 36, 5, 13, 6],
  );
});
