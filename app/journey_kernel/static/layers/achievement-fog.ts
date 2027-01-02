import {
  maskFeatherRadiusPx,
  maskDistanceRangePx,
} from "./achievement-region-mask";
import type { Map as MapLibreMap } from "maplibre-gl";
import { getRegionMask } from "../achievement-region-overlay";

// All journey renderers composite premultiplied colors. Apply the same
// exterior fog after track coverage, preserving the existing globe silhouette.
export const achievementFogShader = `
uniform float u_achievementOpacity;
uniform vec2 u_maskBufferPixel;
uniform sampler2D u_achievementMask;
vec4 applyAchievementFog(vec4 color, vec4 fog) {
  if (u_achievementOpacity <= 0.0) return color;
  float mask = texture(u_achievementMask, gl_FragCoord.xy * u_maskBufferPixel).r;
  const float radius = ${maskFeatherRadiusPx}.0;
  float d = (1.0 - 2.0 * mask) * ${maskDistanceRangePx}.0;
  vec4 overlay = u_achievementOpacity * smoothstep(-radius, radius, d) * fog;
  return overlay + (1.0 - overlay.a) * color;
}`;

export function createAchievementFogBinding(
  gl: WebGLRenderingContext,
  program: WebGLProgram,
  textureUnit: number,
) {
  const opacity = gl.getUniformLocation(program, "u_achievementOpacity");
  const pixel = gl.getUniformLocation(program, "u_maskBufferPixel");
  const sampler = gl.getUniformLocation(program, "u_achievementMask");
  const unbind = () => {
    gl.activeTexture(gl.TEXTURE0 + textureUnit);
    gl.bindTexture(gl.TEXTURE_2D, null);
    gl.activeTexture(gl.TEXTURE0);
  };
  return (map: MapLibreMap) => {
    const mask = getRegionMask(map);
    if (!mask?.texture) {
      gl.uniform1f(opacity, 0);
      gl.uniform1i(sampler, 0);
      return;
    }
    gl.uniform1f(opacity, mask.opacity);
    gl.uniform1i(sampler, textureUnit);
    gl.uniform2f(pixel, 1 / gl.drawingBufferWidth, 1 / gl.drawingBufferHeight);
    gl.activeTexture(gl.TEXTURE0 + textureUnit);
    gl.bindTexture(gl.TEXTURE_2D, mask.texture);
    gl.activeTexture(gl.TEXTURE0);
    return unbind;
  };
}
