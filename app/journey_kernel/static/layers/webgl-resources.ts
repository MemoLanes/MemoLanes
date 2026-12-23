function setLinearClampedFiltering(gl: WebGLRenderingContext) {
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
}

export function createLinearClampedTexture2D(gl: WebGLRenderingContext) {
  const texture = gl.createTexture();
  if (!texture) return null;
  gl.bindTexture(gl.TEXTURE_2D, texture);
  setLinearClampedFiltering(gl);
  return texture;
}

/** Allocate the single-channel texture used by track and region masks. */
export function allocateMaskTarget(
  gl: WebGLRenderingContext,
  texture: WebGLTexture,
  framebuffer: WebGLFramebuffer,
  width: number,
  height: number,
): boolean {
  const gl2 = gl as WebGL2RenderingContext;
  gl.bindTexture(gl.TEXTURE_2D, texture);
  gl.texImage2D(
    gl.TEXTURE_2D,
    0,
    gl2.R8,
    width,
    height,
    0,
    gl2.RED,
    gl.UNSIGNED_BYTE,
    null,
  );
  setLinearClampedFiltering(gl);
  gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer);
  gl.framebufferTexture2D(
    gl.FRAMEBUFFER,
    gl.COLOR_ATTACHMENT0,
    gl.TEXTURE_2D,
    texture,
    0,
  );
  return gl.checkFramebufferStatus(gl.FRAMEBUFFER) === gl.FRAMEBUFFER_COMPLETE;
}

export function createShaderProgram(
  gl: WebGLRenderingContext | WebGL2RenderingContext,
  vertexSource: string,
  fragmentSource: string,
): WebGLProgram | null {
  const linked = linkShaderProgram(gl, vertexSource, fragmentSource);
  return linked && finishShaderProgram(gl, linked);
}

export interface LinkedShaderProgram {
  program: WebGLProgram;
  vertexShader: WebGLShader;
  fragmentShader: WebGLShader;
}

export function linkShaderProgram(
  gl: WebGLRenderingContext | WebGL2RenderingContext,
  vertexSource: string,
  fragmentSource: string,
): LinkedShaderProgram | null {
  const vertexShader = gl.createShader(gl.VERTEX_SHADER);
  if (!vertexShader) {
    console.error("Failed to create vertex shader");
    return null;
  }
  gl.shaderSource(vertexShader, vertexSource);
  gl.compileShader(vertexShader);

  const fragmentShader = gl.createShader(gl.FRAGMENT_SHADER);
  if (!fragmentShader) {
    console.error("Failed to create fragment shader");
    gl.deleteShader(vertexShader);
    return null;
  }
  gl.shaderSource(fragmentShader, fragmentSource);
  gl.compileShader(fragmentShader);

  const program = gl.createProgram();
  if (!program) {
    gl.deleteShader(vertexShader);
    gl.deleteShader(fragmentShader);
    return null;
  }
  gl.attachShader(program, vertexShader);
  gl.attachShader(program, fragmentShader);
  gl.linkProgram(program);
  return { program, vertexShader, fragmentShader };
}

export function finishShaderProgram(
  gl: WebGLRenderingContext | WebGL2RenderingContext,
  linked: LinkedShaderProgram,
): WebGLProgram | null {
  const { program, vertexShader, fragmentShader } = linked;
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
    if (!gl.getShaderParameter(vertexShader, gl.COMPILE_STATUS)) {
      console.error(
        "Vertex shader compilation failed:",
        gl.getShaderInfoLog(vertexShader),
      );
    }
    if (!gl.getShaderParameter(fragmentShader, gl.COMPILE_STATUS)) {
      console.error(
        "Fragment shader compilation failed:",
        gl.getShaderInfoLog(fragmentShader),
      );
    }
    console.error("Program linking failed:", gl.getProgramInfoLog(program));
    discardShaderProgram(gl, linked);
    return null;
  }

  gl.detachShader(program, vertexShader);
  gl.detachShader(program, fragmentShader);
  gl.deleteShader(vertexShader);
  gl.deleteShader(fragmentShader);
  return program;
}

export function discardShaderProgram(
  gl: WebGLRenderingContext | WebGL2RenderingContext,
  { program, vertexShader, fragmentShader }: LinkedShaderProgram,
): void {
  gl.deleteProgram(program);
  gl.deleteShader(vertexShader);
  gl.deleteShader(fragmentShader);
}
