import assert from "node:assert/strict";
import test from "node:test";

import {
  getBoundedViewportPrefetchRange,
  tileRangeContains,
  tileRangeIntersect,
} from "./tile-range.ts";

test("adds a one-tile guard band inside the resource limits", () => {
  assert.deepEqual(
    getBoundedViewportPrefetchRange([100, 200, 2, 3, 9], 1, 24, 16),
    [99, 199, 4, 5, 9],
  );
});

test("falls back to the visible range when total tiles exceed the cap", () => {
  assert.deepEqual(
    getBoundedViewportPrefetchRange([100, 200, 3, 4, 9], 1, 24, 16),
    [100, 200, 3, 4, 9],
  );
});

test("falls back when the guard band adds too many tiles", () => {
  assert.deepEqual(
    getBoundedViewportPrefetchRange([100, 200, 2, 3, 9], 1, 24, 12),
    [100, 200, 2, 3, 9],
  );
});

test("does not request duplicate world copies at low zoom", () => {
  assert.deepEqual(
    getBoundedViewportPrefetchRange([1, 0, 1, 1, 1], 1, 24, 16),
    [1, 0, 2, 2, 1],
  );
  assert.deepEqual(
    getBoundedViewportPrefetchRange([0, 0, 1, 1, 0], 1, 24, 16),
    [0, 0, 1, 1, 0],
  );
});

test("one complete world covers the storage seam, including shifted and finer copies", () => {
  const world = [0, 0, 4, 4, 2];
  for (const requested of [
    [3, 1, 2, 1, 2],
    [-9, 1, 2, 1, 2],
    [15, 2, 2, 2, 3],
  ]) {
    assert.ok(tileRangeContains(world, requested));
    assert.deepEqual(tileRangeIntersect(world, requested), requested);
  }
  assert.deepEqual(
    tileRangeIntersect([1, 1, 4, 1, 2], [-1, 0, 2, 2, 2]),
    [-1, 1, 2, 1, 2],
  );
  assert.equal(tileRangeContains([0, 0, 3, 4, 2], [3, 1, 2, 1, 2]), false);
});
