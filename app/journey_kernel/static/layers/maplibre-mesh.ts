import * as maplibregl from "maplibre-gl";
import type { ProjectionData } from "maplibre-gl";

export interface MaplibreProjectionUniforms {
  clippingPlane: WebGLUniformLocation | null;
  transition: WebGLUniformLocation | null;
  tileMercatorCoords: WebGLUniformLocation | null;
  matrix: WebGLUniformLocation | null;
  fallbackMatrix: WebGLUniformLocation | null;
}

export function getMaplibreProjectionUniforms(
  gl: WebGLRenderingContext | WebGL2RenderingContext,
  program: WebGLProgram,
): MaplibreProjectionUniforms {
  return {
    clippingPlane: gl.getUniformLocation(
      program,
      "u_projection_clipping_plane",
    ),
    transition: gl.getUniformLocation(program, "u_projection_transition"),
    tileMercatorCoords: gl.getUniformLocation(
      program,
      "u_projection_tile_mercator_coords",
    ),
    matrix: gl.getUniformLocation(program, "u_projection_matrix"),
    fallbackMatrix: gl.getUniformLocation(
      program,
      "u_projection_fallback_matrix",
    ),
  };
}

export function fillMaplibreProjectionData(
  gl: WebGLRenderingContext | WebGL2RenderingContext,
  uniforms: MaplibreProjectionUniforms,
  projectionData: ProjectionData,
) {
  gl.uniform4f(
    uniforms.clippingPlane,
    ...projectionData.clippingPlane, // vec4
  );
  gl.uniform1f(
    uniforms.transition,
    projectionData.projectionTransition, // float
  );
  gl.uniform4f(
    uniforms.tileMercatorCoords,
    ...projectionData.tileMercatorCoords, // vec4
  );
  gl.uniformMatrix4fv(uniforms.matrix, false, projectionData.mainMatrix);
  gl.uniformMatrix4fv(
    uniforms.fallbackMatrix,
    false,
    projectionData.fallbackMatrix,
  );
}

export class Mesh {
  vbo: WebGLBuffer;
  ibo: WebGLBuffer;
  indexCount: number;

  constructor(vbo: WebGLBuffer, ibo: WebGLBuffer, indexCount: number) {
    this.vbo = vbo;
    this.ibo = ibo;
    this.indexCount = indexCount;
  }

  bindInt16(gl: WebGLRenderingContext, position: number): void {
    gl.bindBuffer(gl.ARRAY_BUFFER, this.vbo);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, this.ibo);
    gl.enableVertexAttribArray(position);
    gl.vertexAttribPointer(position, 2, gl.SHORT, false, 0, 0);
  }
}

export class TileMeshManager {
  private failures = 0;
  protected readonly meshMap = new Map<string, Mesh>();
  private readonly map: maplibregl.Map;

  constructor(map: maplibregl.Map) {
    this.map = map;
  }

  getTileMesh(
    gl: WebGLRenderingContext | WebGL2RenderingContext,
    y: number,
    z: number,
    includePoles = false,
    subdivision: "tile" | "stencil" = "tile",
  ): Mesh | null {
    const granularity =
      this.map.style.projection!.subdivisionGranularity[
        subdivision
      ].getGranularityForZoomLevel(z);
    const north = y === 0;
    const south = y === (1 << z) - 1;
    const key = `${granularity}_${north}_${south}_${includePoles}`;

    const cached = this.meshMap.get(key);
    if (cached) return cached;

    const meshBuffers = maplibregl.createTileMesh(
      {
        granularity,
        generateBorders: false,
        extendToNorthPole: includePoles && north,
        extendToSouthPole: includePoles && south,
      },
      "16bit",
    );

    return this.upload(gl, key, meshBuffers.vertices, meshBuffers.indices);
  }

  protected upload(
    gl: WebGLRenderingContext,
    key: string,
    vertices: ArrayBuffer,
    indices: ArrayBuffer,
  ): Mesh | null {
    const vbo = gl.createBuffer();
    const ibo = gl.createBuffer();
    if (!vbo || !ibo) {
      if (vbo) gl.deleteBuffer(vbo);
      if (ibo) gl.deleteBuffer(ibo);
      if (++this.failures <= 3) this.map.triggerRepaint();
      return null;
    }
    this.failures = 0;
    gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
    gl.bufferData(gl.ARRAY_BUFFER, vertices, gl.STATIC_DRAW);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, ibo);
    gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, indices, gl.STATIC_DRAW);
    const mesh = new Mesh(vbo, ibo, indices.byteLength / 2);
    this.meshMap.set(key, mesh);
    return mesh;
  }

  dispose(gl: WebGLRenderingContext | WebGL2RenderingContext): void {
    for (const mesh of this.meshMap.values()) {
      gl.deleteBuffer(mesh.vbo);
      gl.deleteBuffer(mesh.ibo);
    }
    this.meshMap.clear();
    this.failures = 0;
  }
}
