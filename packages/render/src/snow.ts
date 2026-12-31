// WebGL2 port of apps/ios/Hanmo/Ink/SnowLayer.swift and Shaders/Snow.metal. 特效：雪. Flakes fall
// down the sheet and settle on the upper edges of whatever is written there, piling up into
// drifts that lap a little way over the ink. The snow is a layer of its own, drawn over the
// finished picture: the sheet's ink never knows about it.
//
// The sheet is divided into a coarse grid, a few cells to the depth of the deepest drift. `ink`
// says which cells are written on (read back from the sheet when it changes), `snow` how deep the
// snow lies on each cell that is the top of a stroke, and `mask` is the picture of all that snow
// which the shader smooths, cuts out and lights. A sparse per-column ledge index with cached
// `room` heights keeps `fill()` O(1) and confines `dust`, `raise`, `read`, and `repaint` to actual
// stroke ledges rather than empty paper.
import { fence, formats, FULLSCREEN_VS, NOISE_GLSL, Program, Target, drawFullscreen, type GL } from './gl';
import type { IRect } from './glass';
import type { Box, PaperRenderer } from './paper';

const HEAD = /* glsl */ `#version 300 es
precision highp float;
precision highp sampler2D;
${NOISE_GLSL}
float saturate(float x) { return clamp(x, 0.0, 1.0); }
`;

/** The snow lying on the strokes: see `snow_cap_frag`. */
export const CAP_FS = HEAD + /* glsl */ `
uniform sampler2D uMask;
uniform vec4 uRect;   // the sheet in target px (y down): origin, size
uniform vec4 uView;   // target size, opacity, 0
uniform vec4 uGrid;   // grid size, sheet size in sheet px
out vec4 outColor;
void main() {
  vec2 fp = vec2(gl_FragCoord.x, uView.y - gl_FragCoord.y);
  vec2 uv = (fp - uRect.xy) / uRect.zw;
  if (any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0)))) { outColor = vec4(0.0); return; }
  vec2 cell = 1.0 / uGrid.xy;
  vec2 d = cell;
  float m00 = texture(uMask, uv + vec2(-d.x, -d.y)).r;
  float m10 = texture(uMask, uv + vec2(d.x, -d.y)).r;
  float m01 = texture(uMask, uv + vec2(-d.x, d.y)).r;
  float m11 = texture(uMask, uv + vec2(d.x, d.y)).r;
  // The shadow falls down and to the right, a little way off.
  vec2 off = vec2(0.9, 1.5) * cell;
  float ms = 0.5 * (texture(uMask, uv - off).r + texture(uMask, uv - off * 0.55).r);
  float m = 0.25 * (m00 + m10 + m01 + m11);
  // Early-exit before the 8 value-noise hashes on empty paper. Checking fwidth(m) uniformly before
  // branching ensures every 2x2 quad touching a snow edge keeps all 4 lanes active for fwidth(edge),
  // preserving exact antialiasing even under heavy thumbnail minification.
  if (m <= 0.001 && ms <= 0.001 && fwidth(m) <= 0.001) { outColor = vec4(0.0); return; }
  vec2 g = uv * uGrid.xy;
  // A ragged edge: packed snow does not end in a clean line.
  float edge = m + 0.11 * (vnoise(g * 0.8) - 0.5) + 0.05 * (vnoise(g * 2.6) - 0.5);
  float w = max(fwidth(edge) * 0.8, 0.02);
  float a = smoothstep(0.5 - w, 0.5 + w, edge);

  vec2 slope = vec2(m10 + m11 - m00 - m01, m01 + m11 - m00 - m10);
  vec3 n = normalize(vec3(-slope, 0.55));
  float lit = saturate(dot(n, normalize(vec3(-0.45, -0.65, 0.62))));
  // Blue-grey where it turns away from the light, white where it faces it.
  vec3 col = mix(vec3(0.76, 0.82, 0.92), vec3(1.0), smoothstep(0.18, 0.66, lit));
  // Deep in the drift it is a touch brighter than at its thin rim.
  col *= 0.94 + 0.06 * smoothstep(0.5, 1.0, m);
  col *= 0.975 + 0.025 * hash21(floor(fp));

  float shadow = 0.34 * smoothstep(0.25, 0.85, ms) * (1.0 - a);
  outColor = vec4(col * a, a + shadow) * uView.z;
}`;

/** A flake in the air, or a lump of snow knocked off a stroke: see `snow_speck_vert`. */
export const SPECK_VS = /* glsl */ `#version 300 es
precision highp float;
layout(location = 0) in vec4 aA;   // sheet x, y, radius (sheet px), opacity
layout(location = 1) in vec4 aB;   // softness, seed, defocus, 0
layout(location = 2) in vec2 aCorner;
uniform vec4 uRect;
uniform vec4 uView;
uniform vec4 uGrid;
out vec2 vQ;
flat out float vAlpha;
flat out float vSoft;
flat out float vSeed;
flat out float vDefocus;
void main() {
  vec2 corner = aCorner * 2.0 - 1.0;
  float k = uRect.z / uGrid.z;
  // Never thinner than the screen can show.
  float r = max(aA.z * k, 0.9) + 1.0;
  vec2 p = uRect.xy + aA.xy * k + corner * r;
  gl_Position = vec4(p.x / uView.x * 2.0 - 1.0, 1.0 - p.y / uView.y * 2.0, 0.0, 1.0);
  vQ = corner * r / (r - 1.0);
  vAlpha = aA.w * uView.z;
  vSoft = aB.x;
  vSeed = aB.y;
  vDefocus = aB.z;
}`;

export const SPECK_FS = /* glsl */ `#version 300 es
precision highp float;
in vec2 vQ;
flat in float vAlpha;
flat in float vSoft;
flat in float vSeed;
flat in float vDefocus;
out vec4 outColor;
void main() {
  float len = length(vQ);
  if (len >= 1.0) discard;
  // Not quite round, while it is sharp enough to tell.
  if (vSoft < 0.9) len *= 1.0 + 0.12 * sin(atan(vQ.y, vQ.x) * 3.0 + vSeed * 6.283) * (1.0 - vSoft);
  float a = (1.0 - smoothstep(1.0 - vSoft, 1.0, len)) * vAlpha;
  // Shaded underneath, so that it shows against white paper too.
  vec3 col = mix(vec3(1.0), vec3(0.76, 0.83, 0.94), clamp(vQ.y * 0.55 + vQ.x * 0.25 + 0.2, 0.0, 1.0));
  if (vDefocus > 0.0) {
    // Out of focus, close to the lens: no edge and no shading left, only a soft haze of light
    // that thins out from the middle.
    float haze = (exp(-4.0 * len * len) - 0.0183) / 0.9817;
    a = mix(a, haze * vAlpha, vDefocus);
    col = mix(col, vec3(0.97, 0.98, 1.0), vDefocus);
  }
  outColor = vec4(col * a, a);
}`;

export const snowShaders = (): [string, string][] => [
  [FULLSCREEN_VS, CAP_FS],
  [SPECK_VS, SPECK_FS],
];

/** A cell with this much ink over it holds snow up. */
export const SNOW_SOLID = 90;
const SOLID = SNOW_SOLID;
/** The most cells a grid has: fewer than on an iPad, since the grid is gone over in script. */
const MAX_CELLS = 600_000;
const MAX_SPECKS = 2048;
const MAX_FLAKES = 256;
const MAX_DRIFTS = 64;
const MAX_CLUMPS = 900;
const CLUMP_STRIDE = 7;
const RAISE_BANDS = 16;

const rand = (lo: number, hi: number) => lo + Math.random() * (hi - lo);

/** First index in sorted `ys[0..count-1]` with `ys[i] >= target`, or `count`. */
function findFirstGE(ys: Int32Array, count: number, target: number): number {
  if (count <= 16) {
    let i = 0;
    while (i < count && ys[i] < target) i++;
    return i;
  }
  let lo = 0, hi = count;
  while (lo < hi) {
    const mid = (lo + hi) >>> 1;
    if (ys[mid] < target) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}

const boxArea = (b: Box) => Math.max(0, b.x1 - b.x0) * Math.max(0, b.y1 - b.y0);

/**
 * Merges overlapping or nearby dirty cell boxes into at most `maxBoxes` compact boxes using
 * minimum-area-growth pairing, avoiding the full-sheet union collapse of distant strokes.
 */
export function mergeDirtyBoxes(boxes: Box[], maxBoxes = 16, pad = 4): Box[] {
  if (boxes.length <= 1) return boxes;
  const out: Box[] = boxes.map((b) => ({ x0: b.x0, y0: b.y0, x1: b.x1, y1: b.y1 }));
  let changed = true;
  while (changed && out.length > 1) {
    changed = false;
    outer: for (let i = 0; i < out.length; i++) {
      const a = out[i];
      for (let j = i + 1; j < out.length; j++) {
        const b = out[j];
        if (a.x0 - pad <= b.x1 && b.x0 - pad <= a.x1 && a.y0 - pad <= b.y1 && b.y0 - pad <= a.y1) {
          a.x0 = Math.min(a.x0, b.x0);
          a.y0 = Math.min(a.y0, b.y0);
          a.x1 = Math.max(a.x1, b.x1);
          a.y1 = Math.max(a.y1, b.y1);
          out.splice(j, 1);
          changed = true;
          break outer;
        }
      }
    }
  }
  while (out.length > maxBoxes) {
    let bi = 0, bj = 1, best = Infinity;
    for (let i = 0; i < out.length; i++) {
      const a = out[i], areaA = boxArea(a);
      for (let j = i + 1; j < out.length; j++) {
        const b = out[j];
        const ux0 = Math.min(a.x0, b.x0), uy0 = Math.min(a.y0, b.y0);
        const ux1 = Math.max(a.x1, b.x1), uy1 = Math.max(a.y1, b.y1);
        const grow = (ux1 - ux0) * (uy1 - uy0) - areaA - boxArea(b);
        if (grow < best) {
          best = grow;
          bi = i;
          bj = j;
        }
      }
    }
    const a = out[bi], b = out[bj];
    a.x0 = Math.min(a.x0, b.x0);
    a.y0 = Math.min(a.y0, b.y0);
    a.x1 = Math.max(a.x1, b.x1);
    a.y1 = Math.max(a.y1, b.y1);
    out.splice(bj, 1);
  }
  return out;
}

/** The snow lying on one sheet at one size: the grid, what is written under it, and its mask. */
export class SnowGrid {
  readonly cols: number;
  readonly rows: number;
  /** Sheet pixels to a cell. */
  cellW: number;
  cellH: number;
  /** The deepest the snow lies, in cells. */
  depth: number;
  sheetW: number;
  sheetH: number;
  ink: Uint8Array;
  private snow: Float32Array;
  mask: Uint8Array;
  hasSnow = false;
  /** Cells of the mask drawn again and not yet sent to the GPU. */
  dirty: Box[] = [];
  /** Bounding box of all ledges that currently hold snow (cells). */
  snowX0 = Infinity;
  snowY0 = Infinity;
  snowX1 = -1;
  snowY1 = -1;

  // Sparse per-column ledge index (sorted ascending by y) + cached `room` heights.
  private colCount: Int32Array;
  private colFull: Uint8Array;
  private colY: (Int32Array | null)[];
  private colRoom: (Float32Array | null)[];
  private ledgeTotal = 0;
  private totalSnow = 0;
  private totalRoom = 0;
  private far: number;
  private scratchY: Int32Array;
  private bandL = new Int32Array(RAISE_BANDS);
  private bandR = new Int32Array(RAISE_BANDS);
  private bandT = new Int32Array(RAISE_BANDS);
  private bandB = new Int32Array(RAISE_BANDS);
  /** Deferred cell-space repaint boxes coalesced once per frame in `flushMask()`. */
  private pendingRepaint: Box[] = [];
  /** True when `mask` is guaranteed all-zero across the entire grid. */
  private maskClean = true;

  private shedding: { x: number; y: number; first: number; sum: number; top: number } | null = null;
  /** Compact flat buffer of fallen clumps (stride 7: x, y, vx, vy, radius, wait, seed). */
  fallenData = new Float32Array(256 * CLUMP_STRIDE);
  fallenCount = 0;

  static dimensions(sheetW: number, sheetH: number, depthPx: number): { cols: number; rows: number } {
    if (!(sheetW > 0 && sheetH > 0 && depthPx > 0)) return { cols: 0, rows: 0 };
    // Eight cells to the deepest drift, or fewer on a sheet that would need too many.
    let cell = depthPx / 8;
    const wanted = (sheetW / cell) * (sheetH / cell);
    if (wanted > MAX_CELLS) cell *= Math.sqrt(wanted / MAX_CELLS);
    return {
      cols: Math.max(8, Math.round(sheetW / cell)),
      rows: Math.max(8, Math.round(sheetH / cell)),
    };
  }

  constructor(sheetW: number, sheetH: number, depthPx: number) {
    const safeW = Math.max(1, sheetW);
    const safeH = Math.max(1, sheetH);
    const safeD = Math.max(1e-3, depthPx);
    const { cols, rows } = SnowGrid.dimensions(safeW, safeH, safeD);
    this.sheetW = safeW;
    this.sheetH = safeH;
    this.cols = cols;
    this.rows = rows;
    this.cellW = safeW / cols;
    this.cellH = safeH / rows;
    this.depth = safeD / this.cellH;
    this.far = Math.floor(this.depth / 0.68) + 2;
    const n = cols * rows;
    this.ink = new Uint8Array(n);
    this.snow = new Float32Array(n);
    this.mask = new Uint8Array(n);
    this.colCount = new Int32Array(cols);
    this.colFull = new Uint8Array(cols);
    this.colY = new Array(cols).fill(null);
    this.colRoom = new Array(cols).fill(null);
    this.scratchY = new Int32Array(rows);
  }

  /** Resets all ink, snow, mask, and sparse index in-place for zero-allocation blank restarts. */
  reset(sheetW = this.sheetW, sheetH = this.sheetH, depthPx = this.depth * this.cellH) {
    const safeW = Math.max(1, sheetW);
    const safeH = Math.max(1, sheetH);
    const safeD = Math.max(1e-3, depthPx);
    this.sheetW = safeW;
    this.sheetH = safeH;
    this.cellW = safeW / this.cols;
    this.cellH = safeH / this.rows;
    this.depth = safeD / this.cellH;
    this.far = Math.floor(this.depth / 0.68) + 2;
    if (this.ledgeTotal > 0) {
      this.ink.fill(0);
      this.colCount.fill(0);
      this.colFull.fill(0);
    } else {
      // Ink may still hold sub-SOLID values without ledges.
      this.ink.fill(0);
      this.colFull.fill(0);
    }
    if (!this.maskClean || this.hasSnow || this.totalSnow > 0) {
      this.snow.fill(0);
      this.mask.fill(0);
      this.maskClean = true;
    }
    this.ledgeTotal = 0;
    this.totalSnow = 0;
    this.totalRoom = 0;
    this.hasSnow = false;
    this.snowX0 = Infinity;
    this.snowY0 = Infinity;
    this.snowX1 = -1;
    this.snowY1 = -1;
    this.dirty.length = 0;
    this.pendingRepaint.length = 0;
    this.shedding = null;
    this.fallenCount = 0;
  }

  /** Tight bounding box covering all lying snow and its shader shadow (sheet px), or null. */
  get snowBounds(): Box | null {
    if (!this.hasSnow || this.snowX1 < this.snowX0) return null;
    const padTop = Math.ceil(this.depth * 1.2) + 5;
    const padBot = Math.ceil(0.3 * this.depth) + 6;
    const x0 = Math.max(0, this.snowX0 - 5) * this.cellW;
    const y0 = Math.max(0, this.snowY0 - padTop) * this.cellH;
    const x1 = Math.min(this.cols, this.snowX1 + 6) * this.cellW;
    const y1 = Math.min(this.rows, this.snowY1 + padBot) * this.cellH;
    return x1 > x0 && y1 > y0 ? { x0, y0, x1, y1 } : null;
  }

  /** Number of indexed ledges currently on the sheet (useful for diagnostics and tests). */
  get ledges(): number {
    return this.ledgeTotal;
  }

  /** Snow height at grid cell `(x, y)` in cells. */
  snowAt(x: number, y: number): number {
    if (x < 0 || x >= this.cols || y < 0 || y >= this.rows) return 0;
    return this.snow[y * this.cols + x];
  }

  /** Cached maximum snow room at `(x, y)` if it is a ledge, else 0. */
  roomAt(x: number, y: number): number {
    if (x < 0 || x >= this.cols || y < 0 || y >= this.rows) return 0;
    const count = this.colCount[x];
    if (count === 0) return 0;
    const ys = this.colY[x]!;
    const k = findFirstGE(ys, count, y);
    return k < count && ys[k] === y ? this.colRoom[x]![k] : 0;
  }

  private ensureColCap(x: number, needed: number) {
    const ys = this.colY[x];
    if (!ys) {
      const cap = Math.max(8, needed);
      this.colY[x] = new Int32Array(cap);
      this.colRoom[x] = new Float32Array(cap);
      return;
    }
    if (ys.length >= needed) return;
    let cap = ys.length;
    while (cap < needed) cap *= 2;
    const nextY = new Int32Array(cap);
    const nextR = new Float32Array(cap);
    nextY.set(ys);
    nextR.set(this.colRoom[x]!);
    this.colY[x] = nextY;
    this.colRoom[x] = nextR;
  }

  private noteSnowCell(x: number, y: number) {
    if (x < this.snowX0) this.snowX0 = x;
    if (x > this.snowX1) this.snowX1 = x;
    if (y < this.snowY0) this.snowY0 = y;
    if (y > this.snowY1) this.snowY1 = y;
  }

  /** Takes the whole sheet's ink (RGBA, a cell to a pixel) and heaps the drifts `settled` full on it. */
  fillIn(cover: Uint8Array, settled: number) {
    const { cols, rows, ink, snow, mask } = this;
    const n = cols * rows;
    for (let i = 0; i < n; i++) ink[i] = cover[i * 4];
    if (!this.maskClean || this.hasSnow || this.totalSnow > 0) {
      snow.fill(0);
      mask.fill(0);
      this.maskClean = true;
    }
    this.colCount.fill(0);
    this.colFull.fill(0);
    this.ledgeTotal = 0;
    this.totalSnow = 0;
    this.totalRoom = 0;
    this.hasSnow = false;
    this.snowX0 = Infinity;
    this.snowY0 = Infinity;
    this.snowX1 = -1;
    this.snowY1 = -1;
    this.dirty.length = 0;
    this.pendingRepaint.length = 0;
    this.shedding = null;
    this.fallenCount = 0;

    // Row-major single pass to build all sparse column ledge lists with sequential memory access.
    for (let y = 0; y < rows; y++) {
      const row = y * cols;
      const prevRow = (y - 1) * cols;
      for (let x = 0; x < cols; x++) {
        if (ink[row + x] >= SOLID && (y === 0 || ink[prevRow + x] < SOLID)) {
          const c = this.colCount[x];
          this.ensureColCap(x, c + 1);
          this.colY[x]![c] = y;
          this.colCount[x] = c + 1;
          this.ledgeTotal++;
        }
      }
    }

    // Populate cached rooms for all ledges (and optionally settle initial drifts).
    for (let x = 0; x < cols; x++) {
      const count = this.colCount[x];
      if (count === 0) continue;
      const ys = this.colY[x]!;
      const rooms = this.colRoom[x]!;
      let anyNeed = false;
      for (let k = 0; k < count; k++) {
        const y = ys[k];
        const r = Math.fround(this.computeRoom(x, y));
        rooms[k] = r;
        this.totalRoom += r;
        if (settled > 0 && r > 0) {
          const h = Math.fround(r * settled);
          snow[y * cols + x] = h;
          this.totalSnow += h;
          this.hasSnow = true;
          this.noteSnowCell(x, y);
          if (h < r) anyNeed = true;
        } else if (r > 0) {
          anyNeed = true;
        }
      }
      if (!anyNeed) this.colFull[x] = 1;
    }
    if (this.hasSnow) {
      this.queueRepaint(0, 0, cols, rows);
      this.flushMask();
    }
    this.dirty = [{ x0: 0, y0: 0, x1: cols, y1: rows }];
  }

  /** How full the drifts are, taken all together, 0…1. O(1). */
  fill(): number {
    if (!this.hasSnow || this.totalRoom <= 0) return 0;
    return Math.min(1, Math.max(0, this.totalSnow / this.totalRoom));
  }

  isLedge(x: number, y: number) {
    const { ink, cols } = this;
    return ink[y * cols + x] >= SOLID && (y === 0 || ink[(y - 1) * cols + x] < SOLID);
  }

  /** Index in `colY[x]` of the ledge at `y` or within `reach` cells of it; -1 if none. */
  private ledgeIndex(y: number, x: number, reach: number): number {
    if (x < 0 || x >= this.cols) return -1;
    const count = this.colCount[x];
    if (count === 0) return -1;
    const ys = this.colY[x]!;
    const k = findFirstGE(ys, count, y);
    if (k < count && ys[k] === y) return k;
    const dLo = k > 0 ? y - ys[k - 1] : reach + 1;
    const dHi = k < count ? ys[k] - y : reach + 1;
    // Tie-break matches the reference scan order: y - d is checked before y + d.
    if (dLo <= dHi) return dLo <= reach ? k - 1 : -1;
    return dHi <= reach ? k : -1;
  }

  /** The top of a stroke in column `x`, at `y` or within `reach` cells of it; -1 if there is none. */
  private ledge(y: number, x: number, reach: number): number {
    const idx = this.ledgeIndex(y, x, reach);
    return idx >= 0 ? this.colY[x]![idx] : -1;
  }

  private lattice(i: number, j: number) {
    let n = (Math.imul(i, 374761393) + Math.imul(j, 668265263)) >>> 0;
    n = Math.imul(n ^ (n >>> 13), 1274126177) >>> 0;
    return ((n ^ (n >>> 16)) & 0xffff) / 65535;
  }

  /** A slow wave over the sheet, 0…1: drifts are deeper in some places than in others. */
  private swell(x: number, y: number) {
    const k = 1 / (this.depth * 1.7);
    const fx = x * k, fy = y * k;
    const ix = Math.floor(fx), iy = Math.floor(fy);
    let tx = fx - ix, ty = fy - iy;
    tx = tx * tx * (3 - 2 * tx);
    ty = ty * ty * (3 - 2 * ty);
    const a = this.lattice(ix, iy), b = this.lattice(ix + 1, iy), c = this.lattice(ix, iy + 1), d = this.lattice(ix + 1, iy + 1);
    const top = a + (b - a) * tx;
    return top + (c + (d - c) * tx - top) * ty;
  }

  /** How many cells of ink lie in a row through (x, y), counted no further than `far`. */
  private across(x: number, y: number, far: number) {
    const { ink, cols, rows } = this;
    if (y >= rows) return far;
    const row = y * cols;
    let n = 1, l = x - 1, r = x + 1;
    while (n < far && l >= 0 && ink[row + l] >= SOLID) (n += 1), (l -= 1);
    while (n < far && r < cols && ink[row + r] >= SOLID) (n += 1), (r += 1);
    return n;
  }

  /** How thick the stroke is under the ledge at (x, y), in cells: the lesser of how far it runs
   *  down from there and how far across, half way down. */
  private girth(x: number, y: number) {
    const { ink, cols, rows, far } = this;
    let down = 1;
    while (down < far && y + down < rows && ink[(y + down) * cols + x] >= SOLID) down += 1;
    // Deep enough: it is as thick as it is wide.
    if (down >= far) return Math.min(far, this.across(x, y + (far >> 1), far));
    return Math.min(down, this.across(x, y + (down >> 1), far));
  }

  /** How deep the snow can lie on the ledge at (x, y), in cells: the full depth on a level top,
   *  less the steeper the edge runs and towards the end of a stroke. */
  private computeRoom(x: number, y: number) {
    const oL = this.ledge(y, x - 2, 7);
    const sL = oL < 0 ? 3 : Math.abs(oL - y) / 2;
    const oR = this.ledge(y, x + 2, 7);
    const sR = oR < 0 ? 3 : Math.abs(oR - y) / 2;
    const flat = Math.min(1, 1 - (0.26 * (sL + sR)) / 2);
    // Nothing stays on an edge that is all but upright.
    if (flat < 0.3) return 0;
    // A thin stroke carries a thin drift: about two thirds of its own width, so that heavy snow
    // does not bury fine writing.
    return Math.min(this.depth * flat * (0.66 + 0.5 * this.swell(x, y)), Math.max(1.3, 0.68 * this.girth(x, y)));
  }

  /** Drops one fine-snow grain into column `x` starting from `yStart` (wrapping to 0), settling on
   *  the first ledge with room. Exact equivalent of scanning all `rows`, in O(ledges in column). */
  dustAt(x: number, yStart: number, amount: number, spread: number): boolean {
    if (this.colFull[x]) return false;
    const count = this.colCount[x];
    if (count === 0) return false;
    const ys = this.colY[x]!;
    const rooms = this.colRoom[x]!;
    const { cols, snow } = this;
    const start = findFirstGE(ys, count, yStart);
    for (let n = 0; n < count; n++) {
      const idx = start + n < count ? start + n : start + n - count;
      const y = ys[idx];
      const most = rooms[idx];
      if (most > 0 && snow[y * cols + x] < most * 0.97) {
        return this.settleAt(x, y, most, amount, spread);
      }
    }
    return false;
  }

  /** Lays `amount` cells of snow on the ledge at (x, y) and, thinning out, on the ledges beside
   *  it. False when the ledge is full or not a ledge. */
  settle(x: number, y: number, amount: number, spread: number): boolean {
    const idx = this.ledgeIndex(y, x, 0);
    if (idx < 0) return false;
    const most = this.colRoom[x]![idx];
    if (!(most > 0) || this.snow[y * this.cols + x] >= most * 0.97) return false;
    return this.settleAt(x, y, most, amount, spread);
  }

  private settleAt(x: number, y: number, most: number, amount: number, spread: number): boolean {
    const { cols, snow } = this;
    let lowest = y, highest = y;
    for (const side of [-1, 1]) {
      let at = y;
      for (let step = side === -1 ? 0 : 1; step <= spread; step++) {
        const xx = x + side * step;
        let yy: number, full: number;
        if (step === 0) {
          yy = y;
          full = most;
        } else {
          const idx = this.ledgeIndex(at, xx, 2);
          if (idx < 0) break;
          yy = this.colY[xx]![idx];
          full = this.colRoom[xx]![idx];
        }
        at = yy;
        const t = step / (spread + 1);
        const j = yy * cols + xx;
        const prev = snow[j];
        if (prev < full) {
          const next = Math.fround(Math.min(full, prev + amount * (0.5 + 0.5 * Math.cos(t * Math.PI))));
          if (next !== prev) {
            snow[j] = next;
            this.totalSnow += next - prev;
            this.noteSnowCell(xx, yy);
          }
        }
        if (yy > lowest) lowest = yy;
        if (yy < highest) highest = yy;
      }
    }
    this.hasSnow = true;
    this.queueRepaint(x - spread - 2, highest - Math.floor(this.depth) - 3, x + spread + 3, lowest + 5);
    return true;
  }

  /**
   * Brings the snow on every ledge in columns `x0..<x1` nearer to full by `share` of what is
   * missing. Iterates only indexed ledges and emits compact vertical bands so empty paper between
   * characters is neither repainted nor re-composited.
   */
  raise(x0: number, x1: number, share: number): boolean {
    const cx0 = Math.max(0, x0), cx1 = Math.min(this.cols, x1);
    if (cx1 <= cx0 || !(share > 0) || this.ledgeTotal === 0) return false;
    const { cols, rows, snow, colCount, colFull, colY, colRoom, bandL, bandR, bandT, bandB } = this;
    const clampedShare = Math.min(1, share);
    let touchedMask = 0;

    for (let x = cx0; x < cx1; x++) {
      if (colFull[x]) continue;
      const count = colCount[x];
      if (count === 0) continue;
      const ys = colY[x]!;
      const rooms = colRoom[x]!;
      let stillNeed = false;
      for (let k = 0; k < count; k++) {
        const full = rooms[k];
        if (!(full > 0)) continue;
        const y = ys[k];
        const i = y * cols + x;
        const cur = snow[i];
        const missing = full - cur;
        if (!(missing > 0)) continue;
        const next = missing < 0.03 * full ? full : Math.fround(cur + missing * clampedShare);
        if (next !== cur) {
          snow[i] = next;
          this.totalSnow += next - cur;
          this.noteSnowCell(x, y);
        }
        if (next < full) stillNeed = true;
        const b = Math.min(RAISE_BANDS - 1, ((y * RAISE_BANDS) / rows) | 0);
        const bit = 1 << b;
        if ((touchedMask & bit) === 0) {
          touchedMask |= bit;
          bandL[b] = x;
          bandR[b] = x;
          bandT[b] = y;
          bandB[b] = y;
        } else {
          if (x < bandL[b]) bandL[b] = x;
          if (x > bandR[b]) bandR[b] = x;
          if (y < bandT[b]) bandT[b] = y;
          if (y > bandB[b]) bandB[b] = y;
        }
      }
      if (!stillNeed) colFull[x] = 1;
    }
    if (touchedMask === 0) return false;
    this.hasSnow = true;

    // Coalesce vertically adjacent bands whose padded repaint windows overlap.
    const padTop = Math.floor(this.depth) + 3;
    const padBot = 5;
    let curX0 = 0, curX1 = 0, curY0 = 0, curY1 = 0, open = false;
    for (let b = 0; b < RAISE_BANDS; b++) {
      if ((touchedMask & (1 << b)) === 0) continue;
      const bx0 = bandL[b] - 2;
      const bx1 = bandR[b] + 3;
      const by0 = bandT[b] - padTop;
      const by1 = bandB[b] + padBot;
      if (!open) {
        curX0 = bx0;
        curX1 = bx1;
        curY0 = by0;
        curY1 = by1;
        open = true;
      } else if (by0 <= curY1) {
        if (bx0 < curX0) curX0 = bx0;
        if (bx1 > curX1) curX1 = bx1;
        if (by1 > curY1) curY1 = by1;
      } else {
        this.queueRepaint(curX0, curY0, curX1, curY1);
        curX0 = bx0;
        curX1 = bx1;
        curY0 = by0;
        curY1 = by1;
      }
    }
    if (open) this.queueRepaint(curX0, curY0, curX1, curY1);
    return true;
  }

  /** Queues a cell-space repaint region to be coalesced and rasterized in `flushMask()`. */
  private queueRepaint(bx0: number, by0: number, bx1: number, by1: number) {
    const x0 = Math.max(0, bx0), y0 = Math.max(0, by0), x1 = Math.min(this.cols, bx1), y1 = Math.min(this.rows, by1);
    if (x1 <= x0 || y1 <= y0) return;
    this.pendingRepaint.push({ x0, y0, x1, y1 });
  }

  /** Coalesces all queued repaint regions and rasterizes them into `mask` once per disjoint box. */
  flushMask() {
    if (!this.pendingRepaint.length) return;
    const boxes = this.pendingRepaint.length > 1 ? mergeDirtyBoxes(this.pendingRepaint, 16, 4) : this.pendingRepaint;
    this.pendingRepaint = [];
    for (const b of boxes) this.repaintBox(b.x0, b.y0, b.x1, b.y1);
  }

  /** Draws the snow inside the clamped box (cells) into the mask again. */
  private repaintBox(x0: number, y0: number, x1: number, y1: number) {
    const { cols, rows, snow, mask, depth, colCount, colY } = this;
    if (x1 <= x0 || y1 <= y0) return;
    this.maskClean = false;
    const lap = 0.3 * depth;
    const width = x1 - x0;
    if (width >= 32) {
      for (let y = y0; y < y1; y++) mask.fill(0, y * cols + x0, y * cols + x1);
    } else {
      for (let y = y0; y < y1; y++) {
        const base = y * cols;
        for (let x = x0; x < x1; x++) mask[base + x] = 0;
      }
    }
    // Ledges outside the box whose snow reaches into it.
    const from = Math.max(0, y0 - Math.floor(lap) - 3), to = Math.min(rows, y1 + Math.floor(depth * 1.2) + 4);
    for (let x = x0; x < x1; x++) {
      const count = colCount[x];
      if (count === 0) continue;
      const ys = colY[x]!;
      let k = findFirstGE(ys, count, from);
      for (; k < count; k++) {
        const y = ys[k];
        if (y >= to) break;
        const h = snow[y * cols + x];
        if (!(h > 0)) continue;
        // From the top of the drift down to a little way over the ink. Both run with their
        // neighbours': a stroke's edge climbs a cell at a time, the snow on it does not.
        let top = (y - h) * 2, base = y * 2, weight = 2;
        let left = y, right = y;
        for (let d = 1; d <= 2; d++) {
          const w = d === 1 ? 1.5 : 0.75;
          let yy = this.ledge(left, x - d, 2);
          if (yy >= 0) {
            const hs = snow[yy * cols + x - d];
            if (hs > 0) {
              left = yy;
              top += (yy - hs) * w;
              base += yy * w;
              weight += w;
            }
          }
          yy = this.ledge(right, x + d, 2);
          if (yy >= 0) {
            const hs = snow[yy * cols + x + d];
            if (hs > 0) {
              right = yy;
              top += (yy - hs) * w;
              base += yy * w;
              weight += w;
            }
          }
        }
        top /= weight;
        const bottom = Math.max(base / weight, y) + Math.min(0.3 * h + 0.2, lap);
        const a = Math.max(y0, Math.floor(top)), b = Math.min(y1, Math.ceil(bottom));
        for (let c = a; c < b; c++) {
          const covered = Math.min(bottom, c + 1) - Math.max(top, c);
          const value = Math.max(0, Math.min(255, Math.floor(covered * 255)));
          const idx = c * cols + x;
          if (value > mask[idx]) mask[idx] = value;
        }
      }
    }
    this.dirty.push({ x0, y0, x1, y1 });
  }

  /** Splices column `x`'s sparse ledge list over `[y0, y1)` to match updated `ink`. Returns true if any ledge changed. */
  private spliceColumn(x: number, y0: number, y1: number): boolean {
    const { cols, ink, scratchY } = this;
    let newLen = 0;
    for (let y = y0; y < y1; y++) {
      if (ink[y * cols + x] >= SOLID && (y === 0 || ink[(y - 1) * cols + x] < SOLID)) {
        scratchY[newLen++] = y;
      }
    }
    const oldCount = this.colCount[x];
    if (oldCount === 0 && newLen === 0) return false;

    const ys = this.colY[x];
    const lo = ys ? findFirstGE(ys, oldCount, y0) : 0;
    const hi = ys ? findFirstGE(ys, oldCount, y1) : 0;
    const oldSlice = hi - lo;
    if (oldSlice === 0 && newLen === 0) return false;
    const nextCount = oldCount - oldSlice + newLen;

    // Subtract old cached rooms for the replaced slice; Pass 4 will add all recomputed rooms back.
    if (oldSlice > 0) {
      const rooms = this.colRoom[x]!;
      for (let k = lo; k < hi; k++) this.totalRoom -= rooms[k];
    }
    this.ledgeTotal += newLen - oldSlice;
    if (this.ledgeTotal === 0 || this.totalRoom <= 1e-6) this.totalRoom = 0;

    if (nextCount === 0) {
      this.colCount[x] = 0;
      return true;
    }
    this.ensureColCap(x, nextCount);
    const dstY = this.colY[x]!;
    const dstR = this.colRoom[x]!;
    const tail = oldCount - hi;
    if (tail > 0 && newLen !== oldSlice) {
      dstY.copyWithin(lo + newLen, hi, oldCount);
      dstR.copyWithin(lo + newLen, hi, oldCount);
    }
    for (let i = 0; i < newLen; i++) {
      dstY[lo + i] = scratchY[i];
      dstR[lo + i] = 0;
    }
    this.colCount[x] = nextCount;
    return true;
  }

  /**
   * Takes the ink's cover inside `box` (cells; `cover` is RGBA, the box's rows only) as just
   * drawn, updates the sparse ledge index & cached `room` heights, and deals with snow whose
   * stroke is no longer under it: rubbed out, taken back, or written over.
   */
  read(box: Box, cover: Uint8Array) {
    const { cols, rows, ink, snow } = this;
    const w = box.x1 - box.x0, h = box.y1 - box.y0;
    if (w <= 0 || h <= 0) return;
    let x0 = Infinity, x1 = -1, y0 = Infinity, bottom = -1;
    for (let r = 0; r < h; r++) {
      const o = (box.y0 + r) * cols + box.x0, n = r * w * 4;
      let first = -1, last = -1;
      for (let c = 0; c < w; c++) {
        const now = cover[n + c * 4], was = ink[o + c];
        if (now === was) continue;
        if (now >= SOLID !== was >= SOLID) {
          if (first < 0) first = c;
          last = c;
        }
        ink[o + c] = now;
      }
      if (first < 0) continue;
      if (box.x0 + first < x0) x0 = box.x0 + first;
      if (box.x0 + last + 1 > x1) x1 = box.x0 + last + 1;
      if (box.y0 + r < y0) y0 = box.y0 + r;
      bottom = box.y0 + r + 1;
    }
    if (bottom <= y0) return;

    // A cell is a ledge by the cell above it, so the row under the change may have changed too.
    const y1 = Math.min(rows, bottom + 1);
    let lost = false;

    // Handle snow on old ledges that ceased to be ledges before splicing them out of colY.
    if (this.hasSnow) {
      for (let x = x0; x < x1; x++) {
        const count = this.colCount[x];
        if (count === 0) continue;
        const ys = this.colY[x]!;
        let k = findFirstGE(ys, count, y0);
        for (; k < count; k++) {
          const y = ys[k];
          if (y >= y1) break;
          const i = y * cols + x;
          const height = snow[i];
          if (!(height > 0) || this.isLedge(x, y)) continue;
          snow[i] = 0;
          this.totalSnow -= height;
          lost = true;
          // Wet ink creeps: an edge that moved by a cell or two keeps its snow.
          let kept = false;
          for (const dy of [-1, 1, -2, 2]) {
            const ny = y + dy;
            if (ny < 0 || ny >= rows) continue;
            const j = ny * cols + x;
            if (this.isLedge(x, ny) && snow[j] === 0) {
              snow[j] = height;
              this.totalSnow += height;
              this.noteSnowCell(x, ny);
              kept = true;
              break;
            }
          }
          if (!kept) this.shed(x, y, height);
        }
      }
      this.dropShed();
    }

    // Splice updated ledges in dirty columns and only clear colFull where ledges actually changed.
    for (let x = x0; x < x1; x++) {
      if (this.spliceColumn(x, y0, y1)) this.colFull[x] = 0;
    }

    // Recompute cached `room` only where `girth`/`across` (±far, rows [y0-far, y1)) or
    // `steep` (±2, rows [y0-7, y1+8)) could change. Note `far` may be < 7 on small snow sizes.
    const far = this.far;
    const rx0 = Math.max(0, x0 - far);
    const rx1 = Math.min(cols, x1 + far);
    const sx0 = Math.max(0, x0 - 2);
    const sx1 = Math.min(cols, x1 + 2);
    const ry0 = Math.max(0, y0 - far);
    const sy0 = Math.max(0, y0 - Math.max(far, 7));
    const sy1 = Math.min(rows, y1 + 8);
    for (let x = rx0; x < rx1; x++) {
      const count = this.colCount[x];
      if (count === 0) continue;
      const ys = this.colY[x]!;
      const rooms = this.colRoom[x]!;
      const inSteep = x >= sx0 && x < sx1;
      const startY = inSteep ? sy0 : ry0;
      const endY = inSteep ? sy1 : y1;
      let k = findFirstGE(ys, count, startY);
      for (; k < count; k++) {
        const y = ys[k];
        if (y >= endY) break;
        const prev = rooms[k];
        const next = Math.fround(this.computeRoom(x, y));
        if (next !== prev) {
          rooms[k] = next;
          this.totalRoom += next - prev;
          if (next > prev) this.colFull[x] = 0;
        }
      }
    }

    if (this.ledgeTotal === 0) {
      this.totalRoom = 0;
      this.totalSnow = 0;
      this.hasSnow = false;
      this.snowX0 = Infinity;
      this.snowY0 = Infinity;
      this.snowX1 = -1;
      this.snowY1 = -1;
    } else if (this.totalSnow <= 1e-6) {
      this.totalSnow = 0;
      this.hasSnow = false;
      this.snowX0 = Infinity;
      this.snowY0 = Infinity;
      this.snowX1 = -1;
      this.snowY1 = -1;
    }

    if (lost) this.queueRepaint(x0 - 2, y0 - Math.floor(this.depth * 1.2) - 3, x1 + 2, y1 + Math.floor(0.3 * this.depth) + 3);
  }

  /** The snow on (x, y) has nothing under it any more: it goes into a lump with its neighbours'
   *  and falls. */
  private shed(x: number, y: number, height: number) {
    const s = this.shedding;
    if (s && x - s.x <= 1 && Math.abs(y - s.y) <= 3 && x - s.first < 3) {
      s.x = x;
      s.y = y;
      s.sum += height;
      if (y - height < s.top) s.top = y - height;
    } else {
      this.dropShed();
      this.shedding = { x, y, first: x, sum: height, top: y - height };
    }
  }

  private dropShed() {
    const s = this.shedding;
    if (!s) return;
    this.shedding = null;
    if (this.fallenCount >= MAX_CLUMPS) return;
    if ((this.fallenCount + 1) * CLUMP_STRIDE > this.fallenData.length) {
      const next = new Float32Array(Math.min(MAX_CLUMPS, this.fallenCount * 2) * CLUMP_STRIDE);
      next.set(this.fallenData);
      this.fallenData = next;
    }
    const radius = Math.max(1.1, Math.min(this.depth * 0.9, Math.sqrt(s.sum / Math.PI) * 1.5));
    const o = this.fallenCount * CLUMP_STRIDE;
    const d = this.fallenData;
    d[o] = ((s.first + s.x) / 2 + 0.5) * this.cellW;
    d[o + 1] = ((s.top + s.y) / 2) * this.cellH;
    d[o + 2] = rand(-0.035, 0.035) * Math.min(this.sheetW, this.sheetH);
    d[o + 3] = 0;
    d[o + 4] = radius * this.cellW * rand(0.8, 1.1);
    d[o + 5] = rand(0, 0.18);
    d[o + 6] = Math.random();
    this.fallenCount++;
  }
}

/** A reading of the ink on its way back from the GPU. */
interface Reading {
  grid: SnowGrid;
  box: Box;
  buffer: WebGLBuffer;
  sync: WebGLSync | null;
  /** The first look at a new grid: how full its drifts are to start. */
  settled: number | null;
}

export class SnowLayer {
  private capP: Program;
  private speckP: Program;
  private emptyVAO: WebGLVertexArrayObject;
  private speckVAO: WebGLVertexArrayObject;
  private speckBuffer: WebGLBuffer;
  private cornerBuffer: WebGLBuffer;
  private specks = new Float32Array(MAX_SPECKS * 8);
  private maskTex: WebGLTexture | null = null;
  private coverTarget: Target | null = null;
  private maskDirtyOnGpu = false;

  /** Snowing, or stopped and melting away. */
  on = true;
  /** How many times as fast as it was written a playback goes: the snow keeps up with it. */
  times = 1;
  /** Seconds left until drifts should be full; null where they take their time. */
  due: number | null = null;
  private static readonly STRIPS = 8;
  private strip = 0;
  private sinceRaised = 0;

  private opacity = 0;
  private sheetW = 0;
  private sheetH = 0;
  /** The deepest the snow lies, in sheet pixels. */
  private depthPx = 0;
  /** The snow as it lies, once the sheet's ink has first been read (or initialized blank). */
  private grid: SnowGrid | null = null;
  /** Pooled grid kept across same-dimension non-blank `layOut` calls to avoid reallocations. */
  private pooledGrid: SnowGrid | null = null;
  /** A sheet was laid out and has no grid yet: how full its drifts are to start. */
  private awaiting: number | null = null;
  private reading: Reading | null = null;
  private lastSense = -Infinity;
  /** Sheet pixels whose ink may have changed since it was last read. */
  private inkDirty: Box | null = null;
  /** The ink changed while a new grid was being laid out. */
  private stale = false;

  // Pre-allocated SoA particle storage: zero per-frame JS object allocation.
  private flakeX = new Float32Array(MAX_FLAKES);
  private flakeY = new Float32Array(MAX_FLAKES);
  private flakeR = new Float32Array(MAX_FLAKES);
  private flakeFall = new Float32Array(MAX_FLAKES);
  private flakePhase = new Float32Array(MAX_FLAKES);
  private flakeSwing = new Float32Array(MAX_FLAKES);
  private flakeReach = new Float32Array(MAX_FLAKES);
  private flakeAlpha = new Float32Array(MAX_FLAKES);
  private flakeSeed = new Float32Array(MAX_FLAKES);
  private flakePassing = new Uint8Array(MAX_FLAKES);
  private flakeCount = 0;

  /** Nearest last, so that they are drawn over the ones behind them. */
  private driftU = new Float32Array(MAX_DRIFTS);
  private driftV = new Float32Array(MAX_DRIFTS);
  private driftZ = new Float32Array(MAX_DRIFTS);
  private driftR = new Float32Array(MAX_DRIFTS);
  private driftFall = new Float32Array(MAX_DRIFTS);
  private driftPhase = new Float32Array(MAX_DRIFTS);
  private driftSwing = new Float32Array(MAX_DRIFTS);
  private driftReach = new Float32Array(MAX_DRIFTS);
  private driftAlpha = new Float32Array(MAX_DRIFTS);
  private driftSoft = new Float32Array(MAX_DRIFTS);
  private driftDefocus = new Float32Array(MAX_DRIFTS);
  private driftSeed = new Float32Array(MAX_DRIFTS);
  private driftCount = 0;

  /** The whole view, in sheet px, as of the last step: where the drifts are drawn. */
  private view: Box = { x0: 0, y0: 0, x1: 0, y1: 0 };

  private clumpX = new Float32Array(MAX_CLUMPS);
  private clumpY = new Float32Array(MAX_CLUMPS);
  private clumpVx = new Float32Array(MAX_CLUMPS);
  private clumpVy = new Float32Array(MAX_CLUMPS);
  private clumpR = new Float32Array(MAX_CLUMPS);
  private clumpWait = new Float32Array(MAX_CLUMPS);
  private clumpSeed = new Float32Array(MAX_CLUMPS);
  private clumpCount = 0;

  private needsFlakes = true;
  /** Fine snow too small to see falling, owed to the sheet. */
  private dust = 0;
  /** Where the snow lying on the sheet has changed since `takeChanged` (sheet px). */
  private changed: Box[] = [];

  private pbo: WebGLBuffer | null = null;
  private pboCap = 0;
  private coverScratch: Uint8Array | null = null;
  private uViewBuf = new Float32Array(4);
  private uGridBuf = new Float32Array(4);
  private static readonly EMPTY_BOXES: Box[] = [];

  /** `size` 0…1: how big the flakes are and how deep the snow can lie. */
  constructor(private gl: GL, private renderer: PaperRenderer, readonly size: number) {
    this.capP = new Program(gl, FULLSCREEN_VS, CAP_FS);
    this.speckP = new Program(gl, SPECK_VS, SPECK_FS);
    this.emptyVAO = gl.createVertexArray()!;
    this.speckVAO = gl.createVertexArray()!;
    this.speckBuffer = gl.createBuffer()!;
    this.cornerBuffer = gl.createBuffer()!;
    gl.bindVertexArray(this.speckVAO);
    gl.bindBuffer(gl.ARRAY_BUFFER, this.speckBuffer);
    gl.bufferData(gl.ARRAY_BUFFER, this.specks.byteLength, gl.DYNAMIC_DRAW);
    for (let i = 0; i < 2; i++) {
      gl.enableVertexAttribArray(i);
      gl.vertexAttribPointer(i, 4, gl.FLOAT, false, 32, i * 16);
      gl.vertexAttribDivisor(i, 1);
    }
    // Some implementations refuse to draw when every attribute is per instance.
    gl.bindBuffer(gl.ARRAY_BUFFER, this.cornerBuffer);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([0, 0, 1, 0, 0, 1, 1, 1]), gl.STATIC_DRAW);
    gl.enableVertexAttribArray(2);
    gl.vertexAttribPointer(2, 2, gl.FLOAT, false, 0, 0);
    gl.bindVertexArray(null);
    gl.bindBuffer(gl.ARRAY_BUFFER, null);
  }

  /** Still to be drawn: snowing, or not yet melted. */
  get isLive() {
    return this.on || this.opacity > 0;
  }

  /** Snow lies on the sheet and can be drawn. */
  get hasSnow() {
    return !!this.grid?.hasSnow;
  }

  /** Tight sheet-px bounding box of lying snow + shader shadow, or null if none. */
  get snowBounds(): Box | null {
    return this.grid?.snowBounds ?? null;
  }

  dispose() {
    const gl = this.gl;
    this.dropReading();
    this.dropGrid();
    if (this.pbo) {
      gl.deleteBuffer(this.pbo);
      this.pbo = null;
    }
    this.pboCap = 0;
    this.coverScratch = null;
    gl.deleteBuffer(this.speckBuffer);
    gl.deleteBuffer(this.cornerBuffer);
    gl.deleteVertexArray(this.speckVAO);
    gl.deleteVertexArray(this.emptyVAO);
  }

  private dropReading() {
    const r = this.reading;
    if (!r) return;
    if (r.sync && !this.gl.isContextLost()) this.gl.deleteSync(r.sync);
    this.reading = null;
  }

  private dropGrid() {
    if (this.maskTex) this.gl.deleteTexture(this.maskTex);
    this.coverTarget?.dispose();
    this.maskTex = null;
    this.coverTarget = null;
    this.grid = null;
    this.pooledGrid = null;
    this.maskDirtyOnGpu = false;
  }

  private allocMaskTex(cols: number, rows: number) {
    const gl = this.gl;
    if (gl.isContextLost()) return;
    this.maskTex = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_2D, this.maskTex);
    gl.texStorage2D(gl.TEXTURE_2D, 1, gl.R8, cols, rows);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    this.maskDirtyOnGpu = false;
  }

  private ensureCoverTarget(cols: number, rows: number) {
    if (this.coverTarget && this.coverTarget.width === cols && this.coverTarget.height === rows) return;
    this.coverTarget?.dispose();
    this.coverTarget = this.gl.isContextLost() ? null : new Target(this.gl, cols, rows, formats(this.gl).rgba8);
  }

  // MARK: Laying out

  /**
   * A sheet of `width` by `height` sheet pixels. `settled` 0…1 is how full its drifts are to
   * begin with: none on a fresh sheet, as they were left on one that was put away.
   * When `blank` is true, the sheet is known to have no ink yet: the grid initializes synchronously
   * at zero without a full-sheet GPU `inkCover` + `readPixels` round-trip, and existing same-size
   * grid/textures are reused in-place on replay restarts.
   */
  layOut(width: number, height: number, settled = 0, blank = false) {
    this.dropReading();
    this.inkDirty = null;
    this.stale = false;
    this.lastSense = -Infinity;
    this.flakeCount = 0;
    this.driftCount = 0;
    this.clumpCount = 0;
    this.needsFlakes = true;
    this.dust = 0;
    this.sinceRaised = 0;
    this.strip = 0;
    this.changed.length = 0;

    if (!(width > 0 && height > 0)) {
      this.sheetW = 0;
      this.sheetH = 0;
      this.depthPx = 0;
      this.awaiting = null;
      this.dropGrid();
      return;
    }

    this.sheetW = width;
    this.sheetH = height;
    this.depthPx = Math.min(width, height) * (0.005 + 0.023 * this.size);
    const clampedSettled = Math.max(0, Math.min(1, settled));
    const { cols, rows } = SnowGrid.dimensions(width, height, this.depthPx);
    const existing = this.grid ?? this.pooledGrid;
    const canReuse = !!existing && existing.cols === cols && existing.rows === rows && !!this.maskTex;

    if (blank) {
      this.awaiting = null;
      this.pooledGrid = null;
      if (canReuse) {
        const needClearTex = existing.hasSnow || this.maskDirtyOnGpu;
        existing.reset(width, height, this.depthPx);
        this.grid = existing;
        if (needClearTex && this.maskTex && !this.gl.isContextLost()) {
          const gl = this.gl;
          gl.bindTexture(gl.TEXTURE_2D, this.maskTex);
          gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
          gl.pixelStorei(gl.UNPACK_ROW_LENGTH, 0);
          gl.pixelStorei(gl.UNPACK_SKIP_PIXELS, 0);
          gl.pixelStorei(gl.UNPACK_SKIP_ROWS, 0);
          gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, cols, rows, gl.RED, gl.UNSIGNED_BYTE, existing.mask);
          gl.pixelStorei(gl.UNPACK_ALIGNMENT, 4);
          this.maskDirtyOnGpu = false;
        }
      } else {
        this.dropGrid();
        const made = new SnowGrid(width, height, this.depthPx);
        this.allocMaskTex(made.cols, made.rows);
        this.grid = made;
      }
      return;
    }

    this.awaiting = clampedSettled;
    if (canReuse) {
      this.pooledGrid = existing;
      this.grid = null;
    } else {
      this.dropGrid();
    }
  }

  /** Updates the lens view box (sheet px) without advancing simulation (e.g. zoom/pan while paused). */
  setView(view: Box) {
    this.view.x0 = view.x0;
    this.view.y0 = view.y0;
    this.view.x1 = view.x1;
    this.view.y1 = view.y1;
  }

  /** How full the drifts are, taken all together, 0…1. */
  get fill(): number {
    // Laid out and not yet read: as full as it is about to be made.
    if (!this.grid) return this.awaiting ?? this.reading?.settled ?? 0;
    return this.grid.fill();
  }

  /** The ink inside `box` (sheet pixels) may have changed; nothing for the whole sheet. */
  inkChanged(box?: Box) {
    if (this.sheetW <= 0) return;
    if (!this.grid) {
      this.stale = true;
      return;
    }
    const b = box ?? { x0: 0, y0: 0, x1: this.sheetW, y1: this.sheetH };
    const old = this.inkDirty;
    if (old) {
      if (b.x0 < old.x0) old.x0 = b.x0;
      if (b.y0 < old.y0) old.y0 = b.y0;
      if (b.x1 > old.x1) old.x1 = b.x1;
      if (b.y1 > old.y1) old.y1 = b.y1;
    } else {
      this.inkDirty = { x0: b.x0, y0: b.y0, x1: b.x1, y1: b.y1 };
    }
  }

  // MARK: Reading the ink

  /** Has the sheet's ink drawn into the grid's cover inside `box` (cells) and asks for it back,
   *  without holding the page up: it is fetched on a later frame, once the GPU has got that far. */
  private sense(grid: SnowGrid, box: Box, settled: number | null) {
    const gl = this.gl;
    if (gl.isContextLost()) return;
    this.ensureCoverTarget(grid.cols, grid.rows);
    const target = this.coverTarget;
    if (!target) return;
    this.renderer.inkCover(target, box);
    const bytes = (box.x1 - box.x0) * (box.y1 - box.y0) * 4;
    if (bytes <= 0) return;
    gl.bindFramebuffer(gl.FRAMEBUFFER, target.fbo);
    if (!this.pbo) this.pbo = gl.createBuffer()!;
    gl.bindBuffer(gl.PIXEL_PACK_BUFFER, this.pbo);
    if (bytes > this.pboCap) {
      gl.bufferData(gl.PIXEL_PACK_BUFFER, bytes, gl.STREAM_READ);
      this.pboCap = bytes;
    }
    gl.readPixels(box.x0, box.y0, box.x1 - box.x0, box.y1 - box.y0, gl.RGBA, gl.UNSIGNED_BYTE, 0);
    gl.bindBuffer(gl.PIXEL_PACK_BUFFER, null);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    const sync = fence(gl);
    this.reading = { grid, box, buffer: this.pbo, sync, settled };
  }

  /** Takes a reading that has come back. */
  private collect() {
    const gl = this.gl;
    const r = this.reading;
    if (!r) return;
    if (gl.isContextLost()) {
      this.reading = null;
      return;
    }
    if (r.sync) {
      const status = gl.clientWaitSync(r.sync, 0, 0);
      if (status === gl.TIMEOUT_EXPIRED) return;
      if (status === gl.WAIT_FAILED) {
        this.dropReading();
        return;
      }
      gl.deleteSync(r.sync);
    }
    this.reading = null;
    const { box, grid } = r;
    const bytes = (box.x1 - box.x0) * (box.y1 - box.y0) * 4;
    if (!this.coverScratch || this.coverScratch.length < bytes) {
      this.coverScratch = new Uint8Array(bytes);
    }
    const cover = this.coverScratch.subarray(0, bytes);
    gl.bindBuffer(gl.PIXEL_PACK_BUFFER, r.buffer);
    gl.getBufferSubData(gl.PIXEL_PACK_BUFFER, 0, cover);
    gl.bindBuffer(gl.PIXEL_PACK_BUFFER, null);
    if (r.settled !== null) {
      grid.fillIn(cover, r.settled);
      this.grid = grid;
      // Whatever was written or rubbed out meanwhile is looked at again.
      this.inkDirty = this.stale ? { x0: 0, y0: 0, x1: this.sheetW, y1: this.sheetH } : null;
      this.stale = false;
    } else if (grid === this.grid) {
      grid.read(box, cover);
      if (grid.fallenCount > 0) {
        const take = Math.min(grid.fallenCount, MAX_CLUMPS - this.clumpCount);
        const src = grid.fallenData;
        for (let i = 0; i < take; i++) {
          const o = i * CLUMP_STRIDE;
          const k = this.clumpCount++;
          this.clumpX[k] = src[o];
          this.clumpY[k] = src[o + 1];
          this.clumpVx[k] = src[o + 2];
          this.clumpVy[k] = src[o + 3];
          this.clumpR[k] = src[o + 4];
          this.clumpWait[k] = src[o + 5];
          this.clumpSeed[k] = src[o + 6];
        }
        grid.fallenCount = 0;
      }
    }
  }

  /** Sends the cells of the mask that were drawn again to the GPU. */
  private flush() {
    const gl = this.gl;
    const grid = this.grid;
    if (!grid || !this.maskTex || gl.isContextLost()) return;
    grid.flushMask();
    if (!grid.dirty.length) return;
    const boxes = grid.dirty.length > 1 ? mergeDirtyBoxes(grid.dirty, 16, 4) : grid.dirty;
    grid.dirty = [];
    gl.bindTexture(gl.TEXTURE_2D, this.maskTex);
    gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
    gl.pixelStorei(gl.UNPACK_ROW_LENGTH, grid.cols);
    for (const b of boxes) {
      // The shader smooths the mask and throws its shadow a few cells further.
      this.changed.push({
        x0: Math.max(0, (b.x0 - 3) * grid.cellW),
        y0: Math.max(0, (b.y0 - 3) * grid.cellH),
        x1: Math.min(this.sheetW, (b.x1 + 3) * grid.cellW),
        y1: Math.min(this.sheetH, (b.y1 + 3) * grid.cellH),
      });
      gl.pixelStorei(gl.UNPACK_SKIP_PIXELS, b.x0);
      gl.pixelStorei(gl.UNPACK_SKIP_ROWS, b.y0);
      gl.texSubImage2D(gl.TEXTURE_2D, 0, b.x0, b.y0, b.x1 - b.x0, b.y1 - b.y0, gl.RED, gl.UNSIGNED_BYTE, grid.mask);
    }
    gl.pixelStorei(gl.UNPACK_SKIP_PIXELS, 0);
    gl.pixelStorei(gl.UNPACK_SKIP_ROWS, 0);
    gl.pixelStorei(gl.UNPACK_ROW_LENGTH, 0);
    gl.pixelStorei(gl.UNPACK_ALIGNMENT, 4);
    this.maskDirtyOnGpu = true;
  }

  /** Where the snow lying on the sheet has changed since this was last asked (sheet px): whoever
   *  keeps a picture of it draws those parts again. */
  takeChanged(): Box[] {
    if (!this.changed.length) return SnowLayer.EMPTY_BOXES;
    const out = this.changed;
    this.changed = [];
    return out;
  }

  // MARK: Each frame

  private spawnFlake(i: number, loX: number, loY: number, hiX: number, hiY: number, anywhere: boolean) {
    const short = Math.min(this.sheetW, this.sheetH);
    const big = Math.random();
    const radius = this.depthPx * (0.17 + 0.23 * big * big);
    const span = hiY - loY;
    this.flakeX[i] = rand(loX - 0.06 * short, hiX + 0.06 * short);
    this.flakeY[i] = anywhere ? rand(loY - span, loY) : loY - radius - rand(0, 0.05 * span);
    this.flakeR[i] = radius;
    this.flakeFall[i] = short * (0.075 + 0.085 * big + 0.03 * Math.random()) * (0.85 + 0.5 * this.size);
    this.flakePhase[i] = rand(0, 2 * Math.PI);
    this.flakeSwing[i] = rand(0.6, 1.8);
    this.flakeReach[i] = short * rand(0.006, 0.03);
    this.flakeAlpha[i] = 0.78 + 0.22 * big;
    this.flakeSeed[i] = Math.random();
    this.flakePassing[i] = 0;
  }

  private spawnDrift(i: number, z: number, w: number, h: number, anywhere: boolean) {
    const near = z * z;
    const radius = (0.004 + 0.014 * z + 0.11 * near * z) * (0.75 + 0.5 * this.size) * rand(0.8, 1.2);
    // Blurred the more the further it is from the sheet it is focused on.
    const defocus = Math.min(1, Math.max(0, (z - 0.12) / 0.7));
    // Seen from closer, the same fall crosses more of the view: one by the lens is gone in a blink.
    const pace = 1 / (1 - 0.9 * z);
    this.driftU[i] = rand(-0.1, w + 0.1);
    this.driftV[i] = anywhere ? rand(-radius, h) : -radius - rand(0, 0.15 * h);
    this.driftZ[i] = z;
    this.driftR[i] = radius;
    this.driftFall[i] = (0.11 + 0.05 * Math.random()) * pace * (0.85 + 0.5 * this.size);
    this.driftPhase[i] = rand(0, 2 * Math.PI);
    this.driftSwing[i] = rand(0.5, 1.5);
    this.driftReach[i] = rand(0.008, 0.03) * pace;
    // A big blur spreads the same light thin.
    this.driftAlpha[i] = (0.9 / (1 + 4.5 * defocus * defocus)) * rand(0.85, 1);
    this.driftSoft[i] = 0.6 + 0.4 * defocus;
    this.driftDefocus[i] = defocus;
    this.driftSeed[i] = Math.random();
  }

  /** Moves the flakes out of focus on by `step` seconds, in a view `w` by `h` view units. */
  private drift(step: number, now: number, w: number, h: number) {
    if (this.on && this.driftCount === 0) {
      const wanted = Math.min(MAX_DRIFTS, Math.max(0, Math.round(42 - 14 * this.size)));
      // Most of them far back, a few close to the lens. Sort depths ascending once at init.
      const zs = new Float32Array(wanted);
      for (let i = 0; i < wanted; i++) zs[i] = 0.14 + 0.86 * Math.pow(Math.random(), 1.35);
      zs.sort();
      for (let i = 0; i < wanted; i++) this.spawnDrift(i, zs[i], w, h, true);
      this.driftCount = wanted;
    }
    const wind = 0.02 * Math.sin(now * 0.23);
    const { driftU, driftV, driftZ, driftR, driftFall, driftPhase, driftSwing, driftReach, driftAlpha, driftSoft, driftDefocus, driftSeed } = this;
    let out = 0;
    for (let i = 0; i < this.driftCount; i++) {
      const z = driftZ[i];
      const phase = driftPhase[i] + driftSwing[i] * step;
      const u = driftU[i] + (wind / (1 - 0.9 * z) + driftReach[i] * Math.sin(phase)) * step;
      const v = driftV[i] + driftFall[i] * step;
      if (v - driftR[i] > h || u < -0.3 || u > w + 0.3) {
        if (!this.on) continue;
        // Back in at the top, as near as it was: the z-order they are drawn in holds.
        this.spawnDrift(out, z, w, h, false);
        out++;
        continue;
      }
      driftPhase[out] = phase;
      driftU[out] = u;
      driftV[out] = v;
      if (out !== i) {
        driftZ[out] = z;
        driftR[out] = driftR[i];
        driftFall[out] = driftFall[i];
        driftSwing[out] = driftSwing[i];
        driftReach[out] = driftReach[i];
        driftAlpha[out] = driftAlpha[i];
        driftSoft[out] = driftSoft[i];
        driftDefocus[out] = driftDefocus[i];
        driftSeed[out] = driftSeed[i];
      }
      out++;
    }
    this.driftCount = out;
  }

  /**
   * Snow lands where it will, and some ledges would never be full: in a playback all of them
   * rise besides, by as much as has them full when it is due.
   */
  private raise(g: SnowGrid, step: number, due: number) {
    this.sinceRaised += step;
    const strips = SnowLayer.STRIPS;
    // A round over the sheet: no more often than there is something to see of it.
    const round = Math.max(0.1, Math.min(0.8, due / 40));
    if (this.sinceRaised * strips < round) return;
    const share = (this.sinceRaised * strips) / Math.max(0.18, due);
    this.sinceRaised = 0;
    const from = Math.floor((g.cols * this.strip) / strips);
    const to = Math.floor((g.cols * (this.strip + 1)) / strips);
    g.raise(from, to, Math.min(1, share));
    this.strip = (this.strip + 1) % strips;
  }

  /**
   * Moves the snow on by `dt` seconds. `visible` is the part of the sheet's plane on screen, in
   * sheet pixels (it runs past the sheet where the desk shows): flakes fall through all of it.
   * `view` is the whole view, in sheet pixels, which flakes out of focus fall through; the
   * visible part when not given. Reads the ink again when it has changed.
   */
  advance(dt: number, now: number, visible: Box, view: Box = visible) {
    if (this.sheetW <= 0 || this.sheetH <= 0) return;
    const step = Math.min(Math.max(0, dt), 0.05);
    const speed = Number.isFinite(this.times) && this.times > 0 ? this.times : 1;
    // What is in the air hurries less than what lies: at a playback's full speed it would be a blur.
    const airy = step * Math.min(2.5, Math.sqrt(Math.max(1, speed)));

    this.collect();
    if (!this.reading && this.awaiting !== null && this.renderer.width > 0 && !this.gl.isContextLost()) {
      // The first look at a non-blank sheet: a grid is laid out (or reused), and filled once its ink is back.
      const settled = this.awaiting;
      this.awaiting = null;
      let made = this.pooledGrid;
      this.pooledGrid = null;
      if (made) {
        made.reset(this.sheetW, this.sheetH, this.depthPx);
      } else {
        made = new SnowGrid(this.sheetW, this.sheetH, this.depthPx);
        this.allocMaskTex(made.cols, made.rows);
      }
      this.stale = false;
      this.sense(made, { x0: 0, y0: 0, x1: made.cols, y1: made.rows }, settled);
      this.lastSense = now;
    }
    this.opacity = Math.max(0, Math.min(1, this.opacity + (step / (this.on ? 0.4 : 0.7)) * (this.on ? 1 : -1)));

    const g = this.grid;
    const dirty = this.inkDirty;
    if (g && dirty && !this.reading && now - this.lastSense > 0.08) {
      const box = {
        x0: Math.max(0, Math.floor(dirty.x0 / g.cellW) - 1),
        y0: Math.max(0, Math.floor(dirty.y0 / g.cellH) - 1),
        x1: Math.min(g.cols, Math.ceil(dirty.x1 / g.cellW) + 1),
        y1: Math.min(g.rows, Math.ceil(dirty.y1 / g.cellH) + 1),
      };
      this.inkDirty = null;
      if (box.x1 > box.x0 && box.y1 > box.y0) {
        this.sense(g, box, null);
        this.lastSense = now;
      }
    }

    const loX = visible.x0, loY = visible.y0, hiX = visible.x1, hiY = visible.y1;
    if (hiX <= loX || hiY <= loY) return;
    const short = Math.min(this.sheetW, this.sheetH);

    this.setView(view);
    const unit = Math.min(view.x1 - view.x0, view.y1 - view.y0);
    if (unit > 0) this.drift(airy, now, (view.x1 - view.x0) / unit, (view.y1 - view.y0) / unit);

    if (this.on) {
      const wanted = Math.min(MAX_FLAKES, Math.max(0, Math.floor(240 - 110 * this.size)));
      if (this.needsFlakes) {
        this.needsFlakes = false;
        this.flakeCount = wanted;
        for (let i = 0; i < wanted; i++) this.spawnFlake(i, loX, loY, hiX, hiY, true);
      }
      while (this.flakeCount < wanted) {
        this.spawnFlake(this.flakeCount++, loX, loY, hiX, hiY, false);
      }
      if (this.flakeCount > wanted) this.flakeCount = wanted;

      // The fine snow nobody sees falling: it finds a ledge straight down from somewhere on the
      // sheet, so a stroke under open paper gathers more than one under another. Past the bottom
      // it comes round to the top again: none of it is lost while a ledge in its column has room.
      if (g) {
        this.dust += step * g.cols * 0.3 * Math.min(4, Math.max(1, speed));
        while (this.dust >= 1) {
          this.dust -= 1;
          const x = Math.floor(Math.random() * g.cols);
          const y = Math.floor(Math.random() * g.rows);
          g.dustAt(x, y, g.depth * 0.075, 3);
        }
        if (this.due !== null && Number.isFinite(this.due)) {
          this.raise(g, step, Math.max(0, this.due));
        }
      }
    }

    const wind = short * 0.018 * Math.sin(now * 0.23);
    const { flakeX, flakeY, flakeR, flakeFall, flakePhase, flakeSwing, flakeReach, flakeAlpha, flakeSeed, flakePassing } = this;
    const minX = loX - 0.2 * short, maxX = hiX + 0.2 * short, minY = loY - 1.3 * (hiY - loY);
    const invCellW = g ? 1 / g.cellW : 0;
    const invCellH = g ? 1 / g.cellH : 0;
    let i = 0;
    while (i < this.flakeCount) {
      const phase = flakePhase[i] + flakeSwing[i] * airy;
      flakePhase[i] = phase;
      const fx = flakeX[i] + (wind + flakeReach[i] * Math.sin(phase)) * airy;
      const fy = flakeY[i] + flakeFall[i] * airy;
      flakeX[i] = fx;
      flakeY[i] = fy;
      const radius = flakeR[i];
      let gone = fy - radius > hiY;
      // The sheet was slid or zoomed from under it.
      const astray = fx < minX || fx > maxX || fy < minY;
      if (!gone && this.on && g) {
        const cx = Math.floor(fx * invCellW), cy = Math.floor(fy * invCellH);
        if (cx >= 0 && cx < g.cols && cy >= 0 && cy < g.rows) {
          const c = cy * g.cols + cx;
          const onInk = g.ink[c] >= SOLID;
          if (onInk || g.mask[c] > 128) {
            if (!flakePassing[i]) {
              // Up to the top of the stroke it fell into, or down through the snow to the stroke
              // that holds it.
              let y = cy;
              let tries = Math.floor(g.depth) + 4;
              if (onInk) {
                while (y > 0 && g.ink[(y - 1) * g.cols + cx] >= SOLID && tries > 0) (y -= 1), (tries -= 1);
              } else {
                while (y < g.rows - 1 && g.ink[y * g.cols + cx] < SOLID && tries > 0) (y += 1), (tries -= 1);
              }
              if (g.isLedge(cx, y) && g.settle(cx, y, g.depth * 0.12, Math.max(2, Math.floor((radius * invCellW) * 1.6 + 0.5)))) gone = true;
              else flakePassing[i] = 1;
            }
          } else {
            flakePassing[i] = 0;
          }
        }
      }
      if (gone || astray) {
        if (this.on) {
          this.spawnFlake(i, loX, loY, hiX, hiY, false);
          // One that strayed comes back anywhere, not in a row along the top.
          if (astray && !gone) flakeY[i] = rand(loY, hiY);
          i += 1;
        } else {
          // Swap-pop removal in O(1), zero allocation.
          const last = --this.flakeCount;
          if (i < last) {
            flakeX[i] = flakeX[last];
            flakeY[i] = flakeY[last];
            flakeR[i] = flakeR[last];
            flakeFall[i] = flakeFall[last];
            flakePhase[i] = flakePhase[last];
            flakeSwing[i] = flakeSwing[last];
            flakeReach[i] = flakeReach[last];
            flakeAlpha[i] = flakeAlpha[last];
            flakeSeed[i] = flakeSeed[last];
            flakePassing[i] = flakePassing[last];
          }
        }
      } else {
        i += 1;
      }
    }

    if (this.clumpCount > 0) {
      const gravity = 2.6 * short;
      const floor = Math.max(hiY, this.sheetH);
      const { clumpX, clumpY, clumpVx, clumpVy, clumpR, clumpWait, clumpSeed } = this;
      let j = 0;
      while (j < this.clumpCount) {
        if (clumpWait[j] > 0) {
          clumpWait[j] -= step;
          j++;
          continue;
        }
        clumpVy[j] += gravity * step;
        clumpX[j] += clumpVx[j] * step;
        clumpY[j] += clumpVy[j] * step;
        if (clumpY[j] - clumpR[j] > floor) {
          const last = --this.clumpCount;
          if (j < last) {
            clumpX[j] = clumpX[last];
            clumpY[j] = clumpY[last];
            clumpVx[j] = clumpVx[last];
            clumpVy[j] = clumpVy[last];
            clumpR[j] = clumpR[last];
            clumpWait[j] = clumpWait[last];
            clumpSeed[j] = clumpSeed[last];
          }
        } else {
          j++;
        }
      }
    }
    this.flush();
  }

  private uniforms(p: Program, rect: ArrayLike<number>, viewW: number, viewH: number, opacity: number) {
    this.uViewBuf[0] = viewW;
    this.uViewBuf[1] = viewH;
    this.uViewBuf[2] = opacity;
    this.uViewBuf[3] = 0;
    this.uGridBuf[0] = this.grid?.cols ?? 1;
    this.uGridBuf[1] = this.grid?.rows ?? 1;
    this.uGridBuf[2] = this.sheetW;
    this.uGridBuf[3] = this.sheetH;
    p.f4('uRect', rect).f4('uView', this.uViewBuf).f4('uGrid', this.uGridBuf);
  }

  /**
   * Draws the snow lying on the strokes over the picture already in the bound framebuffer, whose
   * size is `viewW` by `viewH`; `rect` is where the sheet lies in it, in its pixels with y running
   * down. It changes only where `takeChanged` says, so it can be kept with the picture under it.
   * When `scissors` is provided, binds pipeline state once and draws every scissor box in one batch.
   */
  drawLying(rect: ArrayLike<number>, viewW: number, viewH: number, opacity = 1, scissors?: IRect[]) {
    const gl = this.gl;
    if (!this.grid?.hasSnow || !this.maskTex || opacity <= 0) return;
    if (scissors && scissors.length === 0) return;
    gl.viewport(0, 0, viewW, viewH);
    // Premultiplied, like the picture under it.
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    gl.bindVertexArray(this.emptyVAO);
    this.capP.use().tex('uMask', 0, this.maskTex);
    this.uniforms(this.capP, rect, viewW, viewH, opacity);
    if (scissors) {
      gl.enable(gl.SCISSOR_TEST);
      for (const q of scissors) {
        gl.scissor(q.x0, viewH - q.y1, q.x1 - q.x0, q.y1 - q.y0);
        drawFullscreen(gl);
      }
    } else {
      drawFullscreen(gl);
    }
    gl.bindVertexArray(null);
    gl.disable(gl.BLEND);
  }

  /** How much of the snow shows, 0…1: it comes and goes over a moment. */
  get shown() {
    return this.opacity;
  }

  /** Flakes are in the air, or lumps on their way down: `drawFalling` has something to draw. */
  get falling() {
    return this.opacity > 0 && this.flakeCount + this.driftCount + this.clumpCount > 0;
  }

  /**
   * Draws what is in the air (flakes, and lumps knocked off a stroke) over the picture already in
   * the bound framebuffer; `rect` as for `drawLying`. This is all of the snow that moves from one
   * frame to the next. The caller sets the scissor.
   */
  drawFalling(rect: ArrayLike<number>, viewW: number, viewH: number) {
    const gl = this.gl;
    if (this.sheetW <= 0 || this.opacity <= 0) return;
    const count = Math.min(MAX_SPECKS, this.flakeCount + this.driftCount + this.clumpCount);
    if (count === 0) return;
    gl.viewport(0, 0, viewW, viewH);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    {
      const s = this.specks;
      let n = 0;
      const { clumpX, clumpY, clumpR, clumpSeed } = this;
      for (let i = 0; i < this.clumpCount && n < count; i++) {
        const o = n * 8;
        s[o] = clumpX[i];
        s[o + 1] = clumpY[i];
        s[o + 2] = clumpR[i];
        s[o + 3] = 1;
        s[o + 4] = 0.3;
        s[o + 5] = clumpSeed[i];
        s[o + 6] = 0;
        n += 1;
      }
      const { flakeX, flakeY, flakeR, flakeAlpha, flakeSeed } = this;
      for (let i = 0; i < this.flakeCount && n < count; i++) {
        const o = n * 8;
        s[o] = flakeX[i];
        s[o + 1] = flakeY[i];
        s[o + 2] = flakeR[i];
        s[o + 3] = flakeAlpha[i];
        s[o + 4] = 0.45;
        s[o + 5] = flakeSeed[i];
        s[o + 6] = 0;
        n += 1;
      }
      // Out of focus, in front of the sheet: drawn last, the nearest over the rest.
      const v = this.view;
      const unit = Math.min(v.x1 - v.x0, v.y1 - v.y0);
      const { driftU, driftV, driftR, driftAlpha, driftSoft, driftSeed, driftDefocus } = this;
      for (let i = 0; i < this.driftCount && n < count; i++) {
        const o = n * 8;
        s[o] = v.x0 + driftU[i] * unit;
        s[o + 1] = v.y0 + driftV[i] * unit;
        s[o + 2] = driftR[i] * unit;
        s[o + 3] = driftAlpha[i];
        s[o + 4] = driftSoft[i];
        s[o + 5] = driftSeed[i];
        s[o + 6] = driftDefocus[i];
        n += 1;
      }
      gl.bindVertexArray(this.speckVAO);
      gl.bindBuffer(gl.ARRAY_BUFFER, this.speckBuffer);
      gl.bufferSubData(gl.ARRAY_BUFFER, 0, s, 0, n * 8);
      this.speckP.use();
      this.uniforms(this.speckP, rect, viewW, viewH, this.opacity);
      gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, n);
      gl.bindBuffer(gl.ARRAY_BUFFER, null);
    }
    gl.bindVertexArray(null);
    gl.disable(gl.BLEND);
  }

  /** The snow lying on the sheet, over a picture of the whole sheet `w` by `h` in the bound
   *  framebuffer. Flakes in the air are left out. */
  drawStill(w: number, h: number) {
    this.gl.disable(this.gl.SCISSOR_TEST);
    this.drawLying([0, 0, w, h], w, h);
  }
}
