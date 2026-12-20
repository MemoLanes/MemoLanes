import { GeoJSONVT } from "@maplibre/geojson-vt";
import {
  createTileMesh,
  type CustomLayerInterface,
  type CustomRenderMethodInput,
  type Map as MapLibreMap,
  type UnwrappedTileIDLiteral,
} from "maplibre-gl";
import type { AchievementRegionFeature } from "../achievement-region-overlay";
import { JOURNEY_LAYER_ID } from "./journey-layer-interface";
import { tileXYZToKey } from "./utils";
import {
  createLinearClampedTexture2D,
  createShaderProgram,
} from "./webgl-resources";

const extent = 8192;
const tileSize = 512;
const maxZoom = 24;
const tileCacheSize = 64;
const maximumMaskPixels = 2_000_000;
const gridStep = 2;
export const maskFeatherRadiusPx = 10;
// Keep a 4 px margin for smoothing beyond both ends of the transition.
export const maskDistanceRangePx = maskFeatherRadiusPx + 4;

const masks = new WeakMap<MapLibreMap, AchievementRegionMask>();

export function achievementFogMask(
  map: MapLibreMap,
  gl: WebGLRenderingContext,
) {
  return masks.get(map)?.textureFor(gl) ?? null;
}

const maskFragment = `#version 300 es
precision mediump float;
in vec2 v_uv;
uniform sampler2D u_tile;
out vec4 fragColor;
void main() {
  fragColor = vec4(texture(u_tile, v_uv).a, 0.0, 0.0, 1.0);
}`;

const screenVertex = `#version 300 es
out vec2 v_uv;
void main() {
  v_uv = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2);
  gl_Position = vec4(2.0 * v_uv - 1.0, 0.0, 1.0);
}`;

const filterFragment = `#version 300 es
precision highp float;
in vec2 v_uv;
uniform sampler2D u_source;
uniform vec2 u_step;
out vec4 color;
void main() {
  float sum = 0.0;
  for (int y = -1; y <= 1; y++) {
    for (int x = -1; x <= 1; x++) {
      sum += texture(u_source, v_uv + vec2(x, y) * u_step).r;
    }
  }
  color = vec4(sum / 9.0, 0.0, 0.0, 1.0);
}`;

// Bounded Euclidean distance transform. First find the nearest opposite
// sample in each row, then minimize dx² + dy² across the surrounding rows.
const distanceFragment = `#version 300 es
precision highp float;
in vec2 v_uv;
uniform sampler2D u_source;
uniform vec2 u_step;
out vec4 color;
void main() {
  const int radius = ${maskDistanceRangePx / gridStep};
  const float farthest = float(radius + 1);
  bool horizontal = u_step.x > 0.0;
  float side = sign(texture(u_source, v_uv).r - 0.5);
  float nearest2 = farthest * farthest;
  for (int i = -radius; i <= radius; i++) {
    float sampleSide = texture(u_source, v_uv + float(i) * u_step).r - 0.5;
    float dx = 0.0;
    if (side * sampleSide > 0.0) {
      if (horizontal) continue;
      dx = round(abs(sampleSide) * 2.0 * farthest);
    }
    nearest2 = min(nearest2, dx * dx + float(i * i));
  }
  // R8 encodes the side of the edge as well as distance. The boundary is
  // halfway between the last inside and first outside sample.
  float d = sqrt(nearest2);
  float normalized = horizontal ? d / farthest : (d - 0.5) / float(radius);
  color = vec4(0.5 + 0.5 * side * normalized, 0.0, 0.0, 1.0);
}`;

type MaskTarget = {
  texture: WebGLTexture;
  framebuffer: WebGLFramebuffer;
  width: number;
  height: number;
};

function createMaskTarget(
  gl: WebGL2RenderingContext,
  width: number,
  height: number,
): MaskTarget | undefined {
  const mask = createLinearClampedTexture2D(gl);
  if (!mask) return;
  gl.texImage2D(
    gl.TEXTURE_2D,
    0,
    gl.R8,
    width,
    height,
    0,
    gl.RED,
    gl.UNSIGNED_BYTE,
    null,
  );
  const framebuffer = gl.createFramebuffer();
  if (!framebuffer) {
    gl.deleteTexture(mask);
    return;
  }
  gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer);
  gl.framebufferTexture2D(
    gl.FRAMEBUFFER,
    gl.COLOR_ATTACHMENT0,
    gl.TEXTURE_2D,
    mask,
    0,
  );
  if (gl.checkFramebufferStatus(gl.FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE) {
    gl.deleteFramebuffer(framebuffer);
    gl.deleteTexture(mask);
    return;
  }
  return { texture: mask, framebuffer, width, height };
}

function deleteMaskTarget(
  gl: WebGL2RenderingContext,
  target?: MaskTarget,
): void {
  if (!target) return;
  gl.deleteFramebuffer(target.framebuffer);
  gl.deleteTexture(target.texture);
}

type ScreenProgram = NonNullable<ReturnType<typeof screenProgram>>;
function screenProgram(gl: WebGL2RenderingContext, fragment: string) {
  const program = createShaderProgram(gl, screenVertex, fragment);
  if (!program) return;
  return {
    program,
    source: gl.getUniformLocation(program, "u_source"),
    offset: gl.getUniformLocation(program, "u_step"),
  };
}

type ProjectionProgram = NonNullable<ReturnType<typeof projectionProgram>>;
function projectionProgram(
  gl: WebGL2RenderingContext,
  args: CustomRenderMethodInput,
) {
  const program = createShaderProgram(
    gl,
    `#version 300 es
${args.shaderData.vertexShaderPrelude}
${args.shaderData.define}
layout(location = 0) in vec2 a_position;
out vec2 v_uv;
void main() {
  gl_Position = projectTile(a_position, a_position);
  v_uv = clamp(a_position / ${extent}.0, 0.0, 1.0);
}`,
    maskFragment,
  );
  if (!program) return;
  const uniform = (name: string) => gl.getUniformLocation(program, name);
  return {
    program,
    tile: uniform("u_tile"),
    matrix: uniform("u_projection_matrix"),
    fallback: uniform("u_projection_fallback_matrix"),
    transition: uniform("u_projection_transition"),
    clippingPlane: uniform("u_projection_clipping_plane"),
    tileMercatorCoords: uniform("u_projection_tile_mercator_coords"),
    tileOrigin: uniform("u_projection_tile_origin"),
    tileOriginPosition: uniform("u_projection_tile_origin_position"),
  };
}

function createMesh(
  gl: WebGL2RenderingContext,
  granularity: number,
  north: boolean,
  south: boolean,
) {
  const { vertices, indices } = createTileMesh(
    {
      granularity,
      extendToNorthPole: north,
      extendToSouthPole: south,
    },
    "16bit",
  );
  const vao = gl.createVertexArray();
  const vertexBuffer = gl.createBuffer();
  const indexBuffer = gl.createBuffer();
  gl.bindVertexArray(vao);
  gl.bindBuffer(gl.ARRAY_BUFFER, vertexBuffer);
  gl.bufferData(gl.ARRAY_BUFFER, vertices, gl.STATIC_DRAW);
  gl.enableVertexAttribArray(0);
  gl.vertexAttribPointer(0, 2, gl.SHORT, false, 0, 0);
  gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, indexBuffer);
  gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, indices, gl.STATIC_DRAW);
  return { vao, vertexBuffer, indexBuffer, count: indices.byteLength / 2 };
}

export class AchievementRegionMask implements CustomLayerInterface {
  readonly type = "custom" as const;
  readonly id: string;
  opacity = 1;
  private map?: MapLibreMap;
  private gl?: WebGL2RenderingContext;
  private readonly index: GeoJSONVT;
  private readonly tileTextures = new Map<string, WebGLTexture | null>();
  private readonly programs = new Map<string, ProjectionProgram>();
  private readonly meshes = new Map<number, ReturnType<typeof createMesh>>();
  private tileCanvas?: CanvasRenderingContext2D;
  private target?: MaskTarget;
  private feathered?: MaskTarget;
  private scratch?: MaskTarget;
  private filter?: ScreenProgram;
  private distance?: ScreenProgram;
  private regionTexture: WebGLTexture | null = null;
  private renderedView?: string;

  constructor(id: string, feature: AchievementRegionFeature) {
    this.id = id;
    this.index = new GeoJSONVT(feature, {
      extent,
      maxZoom,
      indexMaxZoom: 0,
      tolerance: 1,
      buffer: 0,
      wrap: false,
    });
  }

  onAdd(map: MapLibreMap): void {
    this.map = map;
    masks.set(map, this);
    map.on("webglcontextlost", this.release);
  }

  onRemove(): void {
    if (this.map && masks.get(this.map) === this) masks.delete(this.map);
    this.map?.off("webglcontextlost", this.release);
    this.release();
    this.map = undefined;
  }

  textureFor(gl: WebGLRenderingContext) {
    return this.gl === gl && this.regionTexture
      ? { texture: this.regionTexture, opacity: this.opacity }
      : null;
  }

  private release = (): void => {
    const gl = this.gl;
    if (gl && !gl.isContextLost()) {
      for (const tile of this.tileTextures.values()) gl.deleteTexture(tile);
      for (const shader of this.programs.values())
        gl.deleteProgram(shader.program);
      for (const { vao, vertexBuffer, indexBuffer } of this.meshes.values()) {
        gl.deleteVertexArray(vao);
        gl.deleteBuffer(vertexBuffer);
        gl.deleteBuffer(indexBuffer);
      }
      deleteMaskTarget(gl, this.target);
      deleteMaskTarget(gl, this.feathered);
      deleteMaskTarget(gl, this.scratch);
      if (this.filter) gl.deleteProgram(this.filter.program);
      if (this.distance) gl.deleteProgram(this.distance.program);
    }
    this.tileTextures.clear();
    this.programs.clear();
    this.meshes.clear();
    this.target = this.feathered = this.scratch = this.gl = undefined;
    this.filter = this.distance = undefined;
    this.regionTexture = null;
  };

  private tileTexture(
    gl: WebGL2RenderingContext,
    { x, y, z }: UnwrappedTileIDLiteral["canonical"],
  ) {
    const key = tileXYZToKey(x, y, z);
    const cached = this.tileTextures.get(key);
    if (cached !== undefined) {
      this.tileTextures.delete(key);
      this.tileTextures.set(key, cached);
      return cached;
    }
    const tile = this.index.getTile(z, x, y);
    let result: WebGLTexture | null = null;
    if (tile?.features.length) {
      if (!this.tileCanvas) {
        const canvas = document.createElement("canvas");
        canvas.width = canvas.height = tileSize;
        this.tileCanvas = canvas.getContext("2d")!;
      }
      const ctx = this.tileCanvas;
      ctx.clearRect(0, 0, tileSize, tileSize);
      const scale = tileSize / extent;
      for (const feature of tile.features) {
        if (feature.type !== 3) continue;
        ctx.beginPath();
        for (const ring of feature.geometry) {
          for (let i = 0; i < ring.length; i++) {
            const [x, y] = ring[i];
            if (i === 0) ctx.moveTo(x * scale, y * scale);
            else ctx.lineTo(x * scale, y * scale);
          }
          ctx.closePath();
        }
        ctx.fill("evenodd");
      }
      result = createLinearClampedTexture2D(gl);
      if (!result) return null;
      gl.texImage2D(
        gl.TEXTURE_2D,
        0,
        gl.RGBA,
        gl.RGBA,
        gl.UNSIGNED_BYTE,
        ctx.canvas,
      );
    }
    this.tileTextures.set(key, result);
    if (this.tileTextures.size > tileCacheSize) {
      const oldest = this.tileTextures.keys().next().value!;
      gl.deleteTexture(this.tileTextures.get(oldest) ?? null);
      this.tileTextures.delete(oldest);
    }
    return result;
  }

  private bindTarget(gl: WebGL2RenderingContext) {
    const { drawingBufferWidth: w, drawingBufferHeight: h } = gl;
    const scale = Math.min(1, Math.sqrt(maximumMaskPixels / (w * h)));
    const [width, height] = [
      Math.max(1, Math.round(w * scale)),
      Math.max(1, Math.round(h * scale)),
    ];
    if (this.target?.width === width && this.target.height === height) {
      gl.bindFramebuffer(gl.FRAMEBUFFER, this.target.framebuffer);
      return this.target;
    }
    deleteMaskTarget(gl, this.target);
    return (this.target = createMaskTarget(gl, width, height));
  }

  private featherMask(
    gl: WebGL2RenderingContext,
    raw: MaskTarget,
    canvas: HTMLCanvasElement,
  ): WebGLTexture | null {
    const w = canvas.clientWidth;
    const h = canvas.clientHeight;
    if (!w || !h) return null;
    const width = Math.min(raw.width, Math.ceil(w / gridStep));
    const height = Math.min(raw.height, Math.ceil(h / gridStep));
    if (
      this.feathered?.width !== width ||
      this.feathered.height !== height ||
      !this.scratch
    ) {
      deleteMaskTarget(gl, this.feathered);
      deleteMaskTarget(gl, this.scratch);
      this.feathered = createMaskTarget(gl, width, height);
      this.scratch = this.feathered
        ? createMaskTarget(gl, width, height)
        : undefined;
    }
    if (!this.feathered || !this.scratch) return null;
    const filter = (this.filter ??= screenProgram(gl, filterFragment));
    const distance = (this.distance ??= screenProgram(gl, distanceFragment));
    if (!filter || !distance) return null;
    gl.bindVertexArray(null);
    gl.viewport(0, 0, width, height);
    const pass = (
      from: MaskTarget,
      to: MaskTarget,
      shader: ScreenProgram,
      dx: number,
      dy: number,
    ) => {
      gl.bindFramebuffer(gl.FRAMEBUFFER, to.framebuffer);
      gl.bindTexture(gl.TEXTURE_2D, from.texture);
      gl.useProgram(shader.program);
      gl.uniform1i(shader.source, 0);
      gl.uniform2f(shader.offset, dx, dy);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
    };
    // Work on a 2 CSS pixel grid, independent of the display pixel ratio.
    pass(raw, this.scratch, filter, 1 / (3 * width), 1 / (3 * height));
    pass(this.scratch, this.feathered, distance, 1 / width, 0);
    pass(this.feathered, this.scratch, distance, 0, 1 / height);
    // Soften ridges at inlets and narrow islands before applying the opacity curve.
    pass(this.scratch, this.feathered, filter, 1.5 / width, 1.5 / height);
    return this.feathered.texture;
  }

  prerender(gl: WebGL2RenderingContext, args: CustomRenderMethodInput): void {
    if (
      this.map?.getLayer(JOURNEY_LAYER_ID)?.type !== "custom" ||
      gl.isContextLost()
    ) {
      this.regionTexture = null;
      return;
    }
    if (this.gl !== gl) {
      this.release();
      this.gl = gl;
    }
    // Journey updates repaint the map even when the region's screen projection
    // is unchanged. Reuse the distance field until the camera or viewport moves.
    const canvas = this.map.getCanvas();
    const variant = args.shaderData.variantName;
    const view = args.defaultProjectionData;
    const viewKey = [
      variant,
      view.mainMatrix,
      view.fallbackMatrix,
      view.clippingPlane,
      view.projectionTransition,
      this.map.getRenderWorldCopies(),
      gl.drawingBufferWidth,
      gl.drawingBufferHeight,
      canvas.clientWidth,
      canvas.clientHeight,
    ].join("/");
    if (this.regionTexture && this.renderedView === viewKey) return;
    this.regionTexture = null;
    const viewport = gl.getParameter(gl.VIEWPORT) as Int32Array;
    const framebuffer = gl.getParameter(
      gl.FRAMEBUFFER_BINDING,
    ) as WebGLFramebuffer | null;
    const flip = gl.getParameter(gl.UNPACK_FLIP_Y_WEBGL) as boolean;
    try {
      gl.activeTexture(gl.TEXTURE0);
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
      const raw = this.bindTarget(gl);
      if (!raw) return;
      const { width, height } = raw;
      gl.viewport(0, 0, width, height);
      gl.disable(gl.DEPTH_TEST);
      gl.disable(gl.STENCIL_TEST);
      gl.disable(gl.SCISSOR_TEST);
      gl.disable(gl.CULL_FACE);
      gl.disable(gl.BLEND);
      gl.colorMask(true, true, true, true);
      gl.clearBufferfv(gl.COLOR, 0, zero);
      const shader = this.programs.get(variant) ?? projectionProgram(gl, args);
      if (!shader) return;
      this.programs.set(variant, shader);
      gl.useProgram(shader.program);
      gl.uniform1i(shader.tile, 0);
      const globe = variant === "globe";
      let hasCoverage = false;
      for (const tile of this.map.coveringTiles({
        tileSize,
        maxzoom: maxZoom,
      })) {
        const { canonical } = tile;
        const source = this.tileTexture(gl, canonical);
        if (!source) continue;
        const projection = args.getProjectionData({
          tileID: tile,
          applyGlobeMatrix: true,
        });
        gl.uniformMatrix4fv(shader.matrix, false, projection.mainMatrix);
        gl.uniformMatrix4fv(shader.fallback, false, projection.fallbackMatrix);
        gl.uniform4fv(shader.clippingPlane, projection.clippingPlane);
        gl.uniform4fv(shader.tileMercatorCoords, projection.tileMercatorCoords);
        // Detailed vertical-perspective views use a tile-relative matrix.
        gl.uniform4fv(shader.tileOrigin, projection.tileOrigin);
        gl.uniform2fv(shader.tileOriginPosition, projection.tileOriginPosition);
        gl.uniform1f(shader.transition, projection.projectionTransition);
        const granularity = globe ? Math.max(1, 128 >> canonical.z) : 1;
        const count = 2 ** canonical.z;
        const north = globe && canonical.y === 0;
        const south = globe && canonical.y === count - 1;
        const key = granularity * 4 + Number(north) + 2 * Number(south);
        let mesh = this.meshes.get(key);
        if (!mesh) {
          mesh = createMesh(gl, granularity, north, south);
          this.meshes.set(key, mesh);
        }
        gl.bindTexture(gl.TEXTURE_2D, source);
        gl.bindVertexArray(mesh.vao);
        gl.drawElements(gl.TRIANGLES, mesh.count, gl.UNSIGNED_SHORT, 0);
        hasCoverage = true;
      }
      // When the selection is offscreen the entire viewport is outside.
      // The cleared texture already has the correct coverage in that case.
      this.regionTexture = hasCoverage
        ? this.featherMask(gl, raw, canvas)
        : raw.texture;
      this.renderedView = viewKey;
    } finally {
      gl.bindVertexArray(null);
      gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer);
      gl.viewport(viewport[0], viewport[1], viewport[2], viewport[3]);
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, flip);
    }
  }

  render(): void {
    // Only the Journey shader reads the mask; the basemap is never repainted.
  }
}

const zero = new Float32Array(4);
