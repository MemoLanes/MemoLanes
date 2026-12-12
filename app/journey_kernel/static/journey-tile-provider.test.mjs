import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { setImmediate } from "node:timers/promises";
import test from "node:test";

import "./test-support/register-typescript.mjs";
import { deferred, FakeMap, until } from "./test-support/tile-provider.mjs";

const { JourneyTileProvider } = await import("./journey-tile-provider.ts");
const { AVAILABLE_LAYERS } = await import("./layer-config.ts");
const { MainThreadTileBufferBackend } =
  await import("./tile-buffer-backend.ts");

function fixture(t, projection = "mercator") {
  const previousWindow = globalThis.window;
  const previousFetch = globalThis.fetch;
  globalThis.window = {
    EXTERNAL_PARAMS: {},
    location: { href: "http://localhost/" },
    dispatchEvent() {},
  };
  const requests = [];
  const decodes = [];
  let backendDisposals = 0;
  let unsubscribeCount = 0;
  let invalidate, switchMode;
  const backend = {
    decode(id) {
      const pending = deferred();
      const source = {
        id,
        mainThreadBuffer: { id },
        releases: 0,
        release() {
          this.releases++;
        },
      };
      decodes.push({ ...pending, source });
      return pending.promise;
    },
    dispose() {
      backendDisposals++;
    },
  };
  AVAILABLE_LAYERS.test = {
    ...AVAILABLE_LAYERS.canvas,
    createTileBufferBackend(callback) {
      invalidate = callback;
      return { ...backend };
    },
  };
  globalThis.fetch = (url) => {
    const pending = deferred();
    requests.push({ ...pending, url });
    return pending.promise;
  };
  const map = new FakeMap();
  const provider = new JourneyTileProvider(map, {
    renderMode: "test",
    projection,
    on(property, callback) {
      if (property === "renderMode") switchMode = callback;
      return () => {
        unsubscribeCount++;
      };
    },
  });
  t.after(() => {
    provider.dispose();
    delete AVAILABLE_LAYERS.test;
    globalThis.window = previousWindow;
    globalThis.fetch = previousFetch;
  });
  function respond(index, version = "1", unchanged = false) {
    requests[index].resolve(
      new Response(unchanged ? null : new Uint8Array([1]), {
        headers: unchanged
          ? { "X-Not-Modified": "true" }
          : { "X-Tile-Version": version },
      }),
    );
  }
  async function commit(index, version = "1") {
    respond(index, version);
    await until(() => decodes.length > index);
    decodes[index].resolve(decodes[index].source);
    await provider.waitForTileBufferUpdate();
  }
  return {
    provider,
    map,
    requests,
    decodes,
    respond,
    commit,
    get invalidate() {
      return invalidate;
    },
    switchMode,
    backendDisposals: () => backendDisposals,
    unsubscribeCount: () => unsubscribeCount,
  };
}

test("superseded decoded sources are released and callbacks describe committed coverage", async (t) => {
  const f = fixture(t);
  const callbacks = [];
  f.provider.registerTileBufferCallback((...args) => callbacks.push(args));
  assert.equal(callbacks.length, 0);
  f.respond(0);
  await until(() => f.decodes.length === 1);
  f.map.x = 110;
  f.provider.tryUpdateViewRange();
  f.decodes[0].resolve(f.decodes[0].source);
  await until(() => f.requests.length === 2);
  assert.equal(f.decodes[0].source.releases, 1);
  assert.equal(callbacks.length, 0);
  await f.commit(1, "2");
  assert.deepEqual(callbacks[0].slice(0, 6), [110, 100, 1, 1, 8, 9]);
  assert.equal(callbacks[0][6], f.decodes[1].source.mainThreadBuffer);
  assert.equal(f.provider.getLoadedTileBuffer().generation, 1);
});

test("switching renderers at equal resolution rejects late decodes and old backend events", async (t) => {
  const f = fixture(t);
  AVAILABLE_LAYERS.other = { ...AVAILABLE_LAYERS.test };
  t.after(() => delete AVAILABLE_LAYERS.other);
  f.respond(0);
  await until(() => f.decodes.length === 1);
  const invalidateOldBackend = f.invalidate;
  f.switchMode("other");
  assert.equal(f.backendDisposals(), 1);
  f.decodes[0].resolve(f.decodes[0].source);
  await until(() => f.requests.length === 2);
  assert.equal(f.decodes[0].source.releases, 1);
  assert.equal(f.provider.getLoadedTileBuffer(), null);
  await f.commit(1);
  invalidateOldBackend();
  assert.equal(f.requests.length, 2);
  assert.equal(f.provider.getLoadedTileBuffer().source, f.decodes[1].source);
});

async function revisitSupersededRange(f) {
  await f.commit(0);
  const loaded = f.provider.getLoadedTileBuffer();
  f.map.x = 110;
  f.provider.tryUpdateViewRange();
  f.respond(1);
  await until(() => f.decodes.length === 2);

  // Reverse twice while the first visit to x=110 is still decoding.
  f.map.x = 120;
  f.provider.tryUpdateViewRange();
  f.map.x = 110;
  f.provider.tryUpdateViewRange();
  const superseded = f.decodes[1].source;
  f.decodes[1].resolve(superseded);
  await until(() => f.requests.length === 3);
  assert.equal(f.provider.getLoadedTileBuffer(), loaded);
  assert.equal(superseded.releases, 0);
  assert.equal(
    new URL(f.requests[2].url).searchParams.get("cached_version"),
    "1",
  );
  return superseded;
}

test("an exact revisit can commit the superseded decode after version validation", async (t) => {
  const f = fixture(t);
  const reused = await revisitSupersededRange(f);
  f.respond(2, "1", true);
  await f.provider.waitForTileBufferUpdate();

  const loaded = f.provider.getLoadedTileBuffer();
  assert.deepEqual(loaded.range, [110, 100, 1, 1, 8]);
  assert.equal(loaded.source, reused);
  assert.equal(loaded.generation, 1);
  assert.equal(f.decodes.length, 2);
  assert.equal(f.decodes[0].source.releases, 1);
  f.provider.dispose();
  assert.equal(reused.releases, 1);
});

test("a changed renderer version decodes fresh data and releases the retained source", async (t) => {
  const f = fixture(t);
  const stale = await revisitSupersededRange(f);
  await f.commit(2, "2");
  assert.equal(stale.releases, 1);
  assert.equal(f.provider.getLoadedTileBuffer().source, f.decodes[2].source);
  assert.equal(f.provider.getLoadedTileBuffer().generation, 2);
});

test("a conditional revisit fetches fresh bytes if the retained decode expires", async (t) => {
  const f = fixture(t);
  const schedule = globalThis.setTimeout;
  let expire;
  t.mock.method(globalThis, "setTimeout", (callback, ms, ...args) => {
    if (ms > 1_000) expire = () => callback(...args);
    return schedule(callback, ms, ...args);
  });
  const expired = await revisitSupersededRange(f);
  assert.ok(expire);
  expire();
  assert.equal(expired.releases, 1);

  f.respond(2, "1", true);
  await until(() => f.requests.length === 4);
  assert.equal(
    new URL(f.requests[3].url).searchParams.has("cached_version"),
    false,
  );
  f.respond(3);
  await until(() => f.decodes.length === 3);
  f.decodes[2].resolve(f.decodes[2].source);
  await f.provider.waitForTileBufferUpdate();
  assert.equal(f.provider.getLoadedTileBuffer().source, f.decodes[2].source);
  assert.equal(f.provider.getLoadedTileBuffer().generation, 1);
});

test("an explicit refresh discards retained sources even with the same renderer version", async (t) => {
  const f = fixture(t);
  const stale = await revisitSupersededRange(f);
  const refresh = f.provider.pollForJourneyUpdates(true);
  assert.equal(stale.releases, 1);
  f.respond(2, "1", true);
  await until(() => f.requests.length === 4);
  assert.equal(
    new URL(f.requests[3].url).searchParams.has("cached_version"),
    false,
  );
  f.respond(3);
  await until(() => f.decodes.length === 3);
  f.decodes[2].resolve(f.decodes[2].source);
  assert.equal(await refresh, true);
  assert.equal(f.provider.getLoadedTileBuffer().source, f.decodes[2].source);
  assert.equal(f.provider.getLoadedTileBuffer().generation, 2);
});

test("disposal releases late decodes and detaches the provider exactly once", async (t) => {
  const f = fixture(t);
  f.respond(0);
  await until(() => f.decodes.length === 1);
  f.provider.dispose();
  f.provider.dispose();
  f.decodes[0].resolve(f.decodes[0].source);
  await f.provider.waitForTileBufferUpdate();
  await until(() => f.decodes[0].source.releases === 1);
  assert.equal(f.provider.getLoadedTileBuffer(), null);
  assert.equal(f.backendDisposals(), 1);
  assert.equal(f.unsubscribeCount(), 2);
  assert.equal(f.map.listeners.size, 0);
});

test("a polar-only viewport cancels queued Mercator work and can resume later", async (t) => {
  const f = fixture(t);
  const ordinaryBounds = f.map.getBounds;
  f.map.x = 110;
  f.provider.tryUpdateViewRange();
  f.map.getBounds = () => ({
    getSouthWest: () => ({ lng: -180, lat: 89.99 }),
    getNorthEast: () => ({ lng: 180, lat: 90 }),
  });
  assert.equal(f.provider.tryUpdateViewRange(), null);
  f.respond(0);
  await f.provider.waitForTileBufferUpdate();
  await f.provider.pollForJourneyUpdates(true);
  assert.equal(
    f.requests.length,
    1,
    "obsolete queued coverage must not be fetched",
  );
  assert.equal(f.decodes.length, 0, "a late Mercator response must not commit");

  f.map.getBounds = ordinaryBounds;
  f.provider.tryUpdateViewRange();
  f.respond(1);
  await until(() => f.decodes.length === 1);
  f.decodes[0].resolve(f.decodes[0].source);
  await f.provider.waitForTileBufferUpdate();
  assert.equal(f.provider.getLoadedTileBuffer().range[0], 110);
});

test("unchanged polling retains the source and backend invalidation bypasses version caching", async (t) => {
  const f = fixture(t);
  await f.commit(0);
  const original = f.provider.getLoadedTileBuffer();
  const poll = f.provider.pollForJourneyUpdates();
  assert.equal(
    new URL(f.requests[1].url).searchParams.get("cached_version"),
    "1",
  );
  assert.equal(await f.provider.pollForJourneyUpdates(), false);
  assert.equal(f.requests.length, 2);
  f.respond(1, "1", true);
  await poll;
  assert.equal(f.provider.getLoadedTileBuffer(), original);
  assert.equal(f.decodes[0].source.releases, 0);
  f.invalidate();
  assert.equal(
    new URL(f.requests[2].url).searchParams.has("cached_version"),
    false,
  );
  f.requests[2].resolve(new Response(null, { status: 503 }));
  await f.provider.waitForTileBufferUpdate();
  assert.equal(f.decodes[0].source.releases, 1);
  assert.equal(f.provider.getLoadedTileBuffer(), null);

  // A released source cannot be reused after invalidation.
  const retry = f.provider.pollForJourneyUpdates();
  assert.ok(!new URL(f.requests[3].url).searchParams.has("cached_version"));
  f.respond(3, "1");
  await until(() => f.decodes.length === 2);
  f.decodes[1].resolve(f.decodes[1].source);
  await retry;
  assert.equal(f.provider.getLoadedTileBuffer().source, f.decodes[1].source);
});

for (const change of ["finer resolution", "new coverage"]) {
  test(`a successful request drains ${change} queued at completion`, async (t) => {
    const f = fixture(t);
    let committed = false;
    f.provider.registerTileBufferCallback(() => {
      if (committed) return;
      committed = true;
      // Land after the async fetch loop checks its queue, at the old gap
      // before its outer Promise.finally cleared the busy state.
      queueMicrotask(() =>
        queueMicrotask(() => {
          if (change === "finer resolution") {
            f.map.zoom++;
            f.map.x *= 2;
            f.map.y *= 2;
          } else {
            f.map.x += 10;
          }
          f.provider.tryUpdateViewRange();
        }),
      );
    });
    await f.commit(0, "1");
    await until(() => f.requests.length === 2);
    assert.equal(
      new URL(f.requests[1].url).searchParams.has("cached_version"),
      false,
    );
    await f.commit(1, "1");
    assert.deepEqual(f.provider.getLoadedTileBuffer().range, [
      f.map.x,
      f.map.y,
      1,
      1,
      f.map.zoom,
    ]);
    assert.equal(f.provider.getLoadedTileBuffer().generation, 1);
    assert.equal(f.requests.length, 2, "no extra pan or poll is needed");
  });

  test(`polling recovers ${change} after a failed viewport request with unchanged data`, async (t) => {
    const f = fixture(t);
    await f.commit(0);
    const original = f.provider.getLoadedTileBuffer();
    if (change === "finer resolution") {
      // Stay inside the loaded tile, but require its higher-resolution data.
      f.map.zoom++;
      f.map.x *= 2;
      f.map.y *= 2;
    } else {
      f.map.x += 10;
    }
    f.provider.tryUpdateViewRange();
    f.requests[1].resolve(new Response(null, { status: 503 }));
    await f.provider.waitForTileBufferUpdate();
    assert.equal(f.provider.getLoadedTileBuffer(), original);

    // The camera remains still and the data version is unchanged. The next
    // periodic poll must fetch the missing viewport, not receive "unchanged".
    const poll = f.provider.pollForJourneyUpdates();
    assert.equal(
      new URL(f.requests[2].url).searchParams.has("cached_version"),
      false,
    );
    f.respond(2, "1");
    await until(() => f.decodes.length === 2);
    f.decodes[1].resolve(f.decodes[1].source);
    await poll;
    const loaded = f.provider.getLoadedTileBuffer();
    assert.deepEqual(loaded.range, [f.map.x, f.map.y, 1, 1, f.map.zoom]);
    assert.equal(loaded.generation, original.generation);

    const nextPoll = f.provider.pollForJourneyUpdates();
    assert.equal(
      new URL(f.requests[3].url).searchParams.get("cached_version"),
      "1",
      "version caching resumes once the requested viewport is loaded",
    );
    f.respond(3, "1", true);
    await nextPoll;
    assert.equal(f.provider.getLoadedTileBuffer(), loaded);
  });
}

test("Canvas backend decodes WASM pixels and permits idempotent release", async () => {
  const wasm = await import("../pkg/journey_kernel.js");
  await wasm.default({
    module_or_path: await readFile(
      new URL("../pkg/journey_kernel_bg.wasm", import.meta.url),
    ),
  });
  // One z2 tile with a 4x4 base bitmap and a complete OR-reduced pyramid.
  const bytes = new Uint8Array(39);
  const view = new DataView(bytes.buffer);
  bytes[0] = 2;
  bytes[1] = 2;
  for (const offset of [12, 14, 16, 18]) view.setUint16(offset, 1, true);
  bytes[20] = 1;
  view.setUint16(21, 3, true);
  view.setUint32(23, 16, true);
  bytes[28] = 2;
  view.setUint32(29, 4, true);
  bytes[33] = 4;
  view.setUint32(34, 1, true);
  bytes[38] = 1;
  const backend = new MainThreadTileBufferBackend();
  const source = await backend.decode(7, bytes.buffer);
  assert.equal(source.id, 7);
  assert.deepEqual(
    [...source.mainThreadBuffer.get_tile_pixels(0, 0, 2, 2)],
    [1, 2],
  );
  source.release();
  source.release();
  backend.dispose();
});

test("Canvas keeps native source detail through map zoom 14", async () => {
  const map = new FakeMap();
  map.zoom = 14;
  const canvas = AVAILABLE_LAYERS.canvas.createRenderer(map);
  assert.deepEqual(canvas.updateViewport(false), [50, 50, 1, 1, 13]);
});

test("failed renderer switches never revalidate the old snapshot even at version zero", async (t) => {
  const f = fixture(t);
  await f.commit(0, "0");
  const old = f.provider.getLoadedTileBuffer();
  const change = f.provider.pollForJourneyUpdates(true);
  f.requests[1].resolve(new Response(null, { status: 500 }));
  await change;
  assert.equal(f.provider.hasVisibleData(), false);
  assert.ok(f.provider.minimumDisplayGeneration > old.generation);
  const retry = f.provider.pollForJourneyUpdates(false);
  assert.ok(!new URL(f.requests[2].url).searchParams.has("cached_version"));
  f.respond(2, "0");
  await until(() => f.decodes.length === 2);
  f.decodes[1].resolve(f.decodes[1].source);
  await retry;
  assert.equal(f.provider.getLoadedTileBuffer().generation, old.generation + 1);
  assert.equal(old.source.releases, 1);
});

function zoomOut(f) {
  f.map.isMoving = () => true;
  f.map.isZooming = () => true;
  f.map.zoom = 7;
  f.map.x = 50;
  f.map.y = 50;
  f.provider.tryUpdateViewRange();
}

test("cross-zoom zoom-out commits useful finer coverage with its actual callback range", async (t) => {
  const f = fixture(t);
  const callbacks = [];
  f.provider.registerTileBufferCallback((...args) => callbacks.push(args));
  zoomOut(f);
  f.respond(0);
  await until(() => f.decodes.length === 1);
  f.decodes[0].resolve(f.decodes[0].source);
  await until(() => f.requests.length === 2);
  assert.deepEqual(f.provider.getLoadedTileBuffer().range, [100, 100, 1, 1, 8]);
  assert.deepEqual(callbacks[0].slice(0, 6), [100, 100, 1, 1, 8, 9]);
  assert.equal(new URL(f.requests[1].url).searchParams.get("z"), "7");
  await f.commit(1);
  assert.equal(f.provider.getLoadedTileBuffer().range[4], 7);
  assert.equal(f.provider.getLoadedTileBuffer().generation, 1);
});

test("moveend revokes a preserved finer source before it can commit", async (t) => {
  const f = fixture(t);
  zoomOut(f);
  f.map.isMoving = () => false;
  f.map.isZooming = () => false;
  f.provider.tryUpdateViewRange();
  f.respond(0);
  await until(() => f.requests.length === 2);
  assert.equal(f.decodes.length, 0);
  f.respond(1);
  await until(() => f.decodes.length === 1);
  f.decodes[0].resolve(f.decodes[0].source);
  await f.provider.waitForTileBufferUpdate();
  assert.equal(f.provider.getLoadedTileBuffer().range[4], 7);
});

test("zoom-out after forced refresh cannot revive a superseded old response", async (t) => {
  const f = fixture(t);
  await f.commit(0, "1");
  const refresh = f.provider.pollForJourneyUpdates(true);
  const newerRefresh = f.provider.pollForJourneyUpdates(true);
  zoomOut(f);
  f.respond(1, "old");
  await until(() => f.requests.length === 3);
  assert.equal(f.decodes.length, 1, "the superseded response must not decode");
  assert.equal(f.provider.getLoadedTileBuffer().generation, 1);
  f.respond(2, "1");
  await until(() => f.decodes.length === 2);
  f.decodes[1].resolve(f.decodes[1].source);
  await Promise.all([refresh, newerRefresh]);
  assert.equal(f.provider.getLoadedTileBuffer().range[4], 7);
  assert.equal(f.provider.getLoadedTileBuffer().generation, 2);
});

test("native notifications during a download trigger one trailing version check", async (t) => {
  const f = fixture(t);
  f.provider.checkForChanges();
  f.provider.checkForChanges();
  assert.equal(f.requests.length, 1);
  f.respond(0, "5");
  await until(() => f.decodes.length === 1);
  f.decodes[0].resolve(f.decodes[0].source);
  await until(() => f.requests.length === 2);
  assert.equal(
    new URL(f.requests[1].url).searchParams.get("cached_version"),
    "5",
  );
  await f.commit(1, "6");
  assert.equal(f.provider.getLoadedTileBuffer().generation, 2);
  assert.equal(f.requests.length, 2);
});

test("static previews retry transient errors with a bounded backoff", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const f = fixture(t);
  for (const [i, ms] of [500, 1000, 2000].entries()) {
    // The native renderer may report unchanged while suspended, even
    // when the reloaded WebView has no cached version yet.
    if (i === 0) f.respond(i, "0", true);
    else f.requests[i].resolve(new Response(null, { status: 500 }));
    await f.provider.waitForTileBufferUpdate();
    t.mock.timers.tick(ms - 1);
    assert.equal(f.requests.length, i + 1);
    t.mock.timers.tick(1);
    assert.equal(f.requests.length, i + 2);
  }
  f.requests[3].resolve(new Response(null, { status: 500 }));
  await f.provider.waitForTileBufferUpdate();
  t.mock.timers.tick(60000);
  assert.equal(f.requests.length, 4);

  f.provider.checkForChanges();
  f.respond(4, "2");
  await setImmediate();
  f.decodes[0].resolve(f.decodes[0].source);
  await f.provider.waitForTileBufferUpdate();
  assert.equal(f.provider.hasVisibleData(), true);
});
