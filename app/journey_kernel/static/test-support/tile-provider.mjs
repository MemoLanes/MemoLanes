import assert from "node:assert/strict";
import { setTimeout as delay } from "node:timers/promises";

export function deferred() {
  let resolve;
  const promise = new Promise((done) => {
    resolve = done;
  });
  return { promise, resolve };
}

export async function until(condition) {
  for (let i = 0; i < 100 && !condition(); i++) await delay(0);
  assert.ok(condition(), "asynchronous work did not reach the expected state");
}

export class FakeMap {
  x = 100;
  y = 100;
  zoom = 8;
  listeners = new Map();
  getZoom() {
    return this.zoom;
  }
  isMoving() {
    return false;
  }
  isZooming() {
    return false;
  }
  on(event, callback) {
    this.listeners.set(event, callback);
  }
  off(event, callback) {
    if (this.listeners.get(event) === callback) this.listeners.delete(event);
  }
  getBounds() {
    const lng = (x) => (x / 2 ** this.zoom) * 360 - 180;
    const lat = (y) =>
      (Math.atan(Math.sinh(Math.PI * (1 - (2 * y) / 2 ** this.zoom))) * 180) /
      Math.PI;
    return {
      getSouthWest: () => ({ lng: lng(this.x + 0.1), lat: lat(this.y + 0.9) }),
      getNorthEast: () => ({ lng: lng(this.x + 0.9), lat: lat(this.y + 0.1) }),
    };
  }
}
