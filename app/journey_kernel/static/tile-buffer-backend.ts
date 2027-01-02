import type { TileBuffer } from "../pkg/journey_kernel.js";

type JourneyKernelModule = typeof import("../pkg/journey_kernel.js");

// Share initialization when multiple main-thread decodes start concurrently.
// Dynamic import keeps the WASM payload out of the initial main bundle.
let mainThreadWasm: Promise<JourneyKernelModule> | undefined;
export function ensureMainThreadWasm(): Promise<JourneyKernelModule> {
  return (mainThreadWasm ??= import("../pkg/journey_kernel.js")
    .then(async (wasm) => {
      await wasm.default();
      return wasm;
    })
    .catch((error) => {
      mainThreadWasm = undefined;
      throw error;
    }));
}

/** One decoded response. Renderer-specific backends may extend this handle. */
export interface TileBufferSource {
  readonly id: number;
  /** Available for Canvas callbacks; null when another backend owns the data. */
  readonly mainThreadBuffer: TileBuffer | null;
  /** Release this response exactly once; repeated calls must be harmless. */
  release(): void;
}

/** Owns decoding facilities, while the provider owns individual sources. */
export interface TileBufferBackend {
  decode(sourceId: number, bytes: ArrayBuffer): Promise<TileBufferSource>;
  /** Pending decodes must reject or return a releasable source after disposal. */
  dispose(): void;
}

export class MainThreadTileBufferBackend implements TileBufferBackend {
  async decode(id: number, bytes: ArrayBuffer): Promise<TileBufferSource> {
    const { TileBuffer } = await ensureMainThreadWasm();
    const buffer = TileBuffer.new_from_tile_range_response(
      new Uint8Array(bytes),
    );
    let released = false;
    return {
      id,
      mainThreadBuffer: buffer,
      release() {
        if (released) return;
        released = true;
        buffer.free();
      },
    };
  }

  dispose(): void {
    // Each source owns its allocation and is released by the provider.
  }
}
