import { waitForRender } from "./map-fixture";

export function feature(id, west, south, east, north) {
  return {
    type: "Feature",
    id,
    properties: { region: id },
    geometry: {
      type: "Polygon",
      coordinates: [
        [
          [west, south],
          [east, south],
          [east, north],
          [west, north],
          [west, south],
        ],
      ],
    },
  };
}

export async function readPixelsAt(map, points) {
  let result;
  map.once("render", () => {
    const canvas = map.getCanvas();
    const gl = canvas.getContext("webgl2");
    result = points.map(({ x, y }) => {
      const rgba = new Uint8Array(4);
      gl.readPixels(
        Math.floor((x * gl.drawingBufferWidth) / canvas.clientWidth),
        gl.drawingBufferHeight -
          1 -
          Math.floor((y * gl.drawingBufferHeight) / canvas.clientHeight),
        1,
        1,
        gl.RGBA,
        gl.UNSIGNED_BYTE,
        rgba,
      );
      return Array.from(rgba);
    });
  });
  await waitForRender(map);
  return result;
}
