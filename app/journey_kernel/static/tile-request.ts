import type { TileRange } from "./layers/tile-range";
import type { PolarHemisphere } from "./polar-projection";

/** The plane and its version are scoped to the active native renderer. */
export function tileRequestUrl(
  endpoint: string,
  [x, y, width, height, z]: TileRange,
  bufferSizePower: number,
  version?: string | null,
  plane?: PolarHemisphere,
): string {
  const url = new URL(`${endpoint}/tile_range`, window.location.href);
  if (plane) url.searchParams.set("plane", plane);
  for (const [key, value] of Object.entries({
    x,
    y,
    z,
    width,
    height,
    buffer_size_power: bufferSizePower,
  }))
    url.searchParams.set(key, String(value));
  if (version) url.searchParams.set("cached_version", version);
  return url.toString();
}

/** Android can return an empty 200 for an unchanged version. An empty
 * response without a cached version cannot satisfy the first frame. */
export async function readTileBody(
  response: Response,
  cachedVersion?: string | null,
): Promise<ArrayBuffer | null> {
  if (!response.ok) throw new Error(`Tile request failed: ${response.status}`);
  if (response.headers.get("X-Not-Modified") !== "true") {
    const bytes = await response.arrayBuffer();
    if (bytes.byteLength) return bytes;
  }
  if (!cachedVersion)
    throw new Error("Tile response has no data or cached version");
  return null;
}

/** Each plane retries its own failed demand. Static previews have no polling. */
export class TileRequestRetry {
  private timer: ReturnType<typeof setTimeout> | null = null;
  private attempts = 0;

  schedule(retry: () => void): void {
    if (this.timer !== null || this.attempts >= 3) return;
    const delay = 500 * 2 ** this.attempts++;
    this.timer = setTimeout(() => {
      this.timer = null;
      retry();
    }, delay);
  }

  reset(): void {
    if (this.timer !== null) clearTimeout(this.timer);
    this.timer = null;
    this.attempts = 0;
  }
}
