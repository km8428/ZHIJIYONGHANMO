import { describe, expect, it } from 'vitest';
import type { GL } from './gl';
import type { Box, PaperRenderer } from './paper';
import { mergeDirtyBoxes, SNOW_SOLID, SnowGrid, SnowLayer } from './snow';

/** Deterministic PRNG (mulberry32) so oracle tests never flake. */
function mulberry32(seed: number) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

/**
 * Verbatim naive reference implementation of SnowGrid (original full-scan algorithms + iOS f39839b
 * `raise`) used as a differential oracle to prove bit-exact mask and floating-point snow/room
 * equivalence of the sparse-indexed SnowGrid.
 */
class ReferenceSnowGrid {
  readonly cols: number;
  readonly rows: number;
  readonly cellW: number;
  readonly cellH: number;
  readonly depth: number;
  ink: Uint8Array;
  snow: Float32Array;
  mask: Uint8Array;
  hasSnow = false;
  fallenCount = 0;
  private shedding: { x: number; y: number; first: number; sum: number; top: number } | null = null;

  constructor(readonly sheetW: number, readonly sheetH: number, depthPx: number) {
    const { cols, rows } = SnowGrid.dimensions(sheetW, sheetH, depthPx);
    this.cols = cols;
    this.rows = rows;
    this.cellW = sheetW / cols;
    this.cellH = sheetH / rows;
    this.depth = depthPx / this.cellH;
    const n = cols * rows;
    this.ink = new Uint8Array(n);
    this.snow = new Float32Array(n);
    this.mask = new Uint8Array(n);
  }

  isLedge(x: number, y: number) {
    return this.ink[y * this.cols + x] >= SNOW_SOLID && (y === 0 || this.ink[(y - 1) * this.cols + x] < SNOW_SOLID);
  }

  private ledge(y: number, x: number, reach: number): number {
    const { cols, rows } = this;
    if (x < 0 || x >= cols) return -1;
    if (y >= 0 && y < rows && this.isLedge(x, y)) return y;
    for (let d = 1; d <= reach; d++) {
      if (y - d >= 0 && y - d < rows && this.isLedge(x, y - d)) return y - d;
      if (y + d >= 0 && y + d < rows && this.isLedge(x, y + d)) return y + d;
    }
    return -1;
  }

  private lattice(i: number, j: number) {
    let n = (Math.imul(i, 374761393) + Math.imul(j, 668265263)) >>> 0;
    n = Math.imul(n ^ (n >>> 13), 1274126177) >>> 0;
    return ((n ^ (n >>> 16)) & 0xffff) / 65535;
  }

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

  private across(x: number, y: number, far: number) {
    const { ink, cols, rows } = this;
    if (y >= rows) return far;
    const row = y * cols;
    let n = 1, l = x - 1, r = x + 1;
    while (n < far && l >= 0 && ink[row + l] >= SNOW_SOLID) (n += 1), (l -= 1);
    while (n < far && r < cols && ink[row + r] >= SNOW_SOLID) (n += 1), (r += 1);
    return n;
  }

  private girth(x: number, y: number) {
    const { ink, cols, rows } = this;
    const far = Math.floor(this.depth / 0.68) + 2;
    let down = 1;
    while (down < far && y + down < rows && ink[(y + down) * cols + x] >= SNOW_SOLID) down += 1;
    if (down >= far) return Math.min(far, this.across(x, y + (far >> 1), far));
    return Math.min(down, this.across(x, y + (down >> 1), far));
  }

  room(x: number, y: number) {
    if (!this.isLedge(x, y)) return 0;
    const steep = (dx: number) => {
      const other = this.ledge(y, x + dx, 7);
      return other < 0 ? 3 : Math.abs(other - y) / 2;
    };
    const flat = Math.min(1, 1 - (0.26 * (steep(-2) + steep(2))) / 2);
    if (flat < 0.3) return 0;
    return Math.min(this.depth * flat * (0.66 + 0.5 * this.swell(x, y)), Math.max(1.3, 0.68 * this.girth(x, y)));
  }

  fillIn(cover: Uint8Array, settled: number) {
    const { cols, rows, ink } = this;
    for (let i = 0, n = cols * rows; i < n; i++) ink[i] = cover[i * 4];
    this.snow.fill(0);
    this.mask.fill(0);
    this.hasSnow = false;
    if (settled > 0) {
      for (let y = 0; y < rows; y++) {
        for (let x = 0; x < cols; x++) {
          if (!this.isLedge(x, y)) continue;
          const h = this.room(x, y) * settled;
          if (h > 0) {
            this.snow[y * cols + x] = h;
            this.hasSnow = true;
          }
        }
      }
      if (this.hasSnow) this.repaint(0, 0, cols, rows);
    }
  }

  fill(): number {
    if (!this.hasSnow) return 0;
    let lying = 0, most = 0;
    for (let y = 0; y < this.rows; y++) {
      for (let x = 0; x < this.cols; x++) {
        if (!this.isLedge(x, y)) continue;
        lying += this.snow[y * this.cols + x];
        most += this.room(x, y);
      }
    }
    return most > 0 ? Math.min(1, lying / most) : 0;
  }

  dustAt(x: number, yStart: number, amount: number, spread: number): boolean {
    let y = yStart;
    for (let n = 0; n < this.rows; n++) {
      if (this.isLedge(x, y) && this.settle(x, y, amount, spread)) return true;
      y = y + 1 === this.rows ? 0 : y + 1;
    }
    return false;
  }

  settle(x: number, y: number, amount: number, spread: number): boolean {
    if (!this.isLedge(x, y)) return false;
    const most = this.room(x, y);
    if (!(most > 0) || this.snow[y * this.cols + x] >= most * 0.97) return false;
    let lowest = y, highest = y;
    for (const side of [-1, 1]) {
      let at = y;
      for (let step = side === -1 ? 0 : 1; step <= spread; step++) {
        const xx = x + side * step;
        const yy = this.ledge(at, xx, 2);
        if (yy < 0) break;
        at = yy;
        const t = step / (spread + 1);
        const j = yy * this.cols + xx;
        const full = this.room(xx, yy);
        if (this.snow[j] < full) this.snow[j] = Math.min(full, this.snow[j] + amount * (0.5 + 0.5 * Math.cos(t * Math.PI)));
        lowest = Math.max(lowest, yy);
        highest = Math.min(highest, yy);
      }
    }
    this.hasSnow = true;
    this.repaint(x - spread - 2, highest - Math.floor(this.depth) - 3, x + spread + 3, lowest + 5);
    return true;
  }

  raise(x0: number, x1: number, share: number): boolean {
    const cx0 = Math.max(0, x0), cx1 = Math.min(this.cols, x1);
    let left = Infinity, right = -1, highest = Infinity, lowest = -1;
    const s = Math.min(1, share);
    for (let y = 0; y < this.rows; y++) {
      for (let x = cx0; x < cx1; x++) {
        if (!this.isLedge(x, y)) continue;
        const i = y * this.cols + x;
        const full = this.room(x, y), missing = full - this.snow[i];
        if (!(missing > 0)) continue;
        this.snow[i] = missing < 0.03 * full ? full : this.snow[i] + missing * s;
        left = Math.min(left, x);
        right = Math.max(right, x);
        highest = Math.min(highest, y);
        lowest = y;
      }
    }
    if (lowest < 0) return false;
    this.hasSnow = true;
    this.repaint(left - 2, highest - Math.floor(this.depth) - 3, right + 3, lowest + 5);
    return true;
  }

  read(box: Box, cover: Uint8Array) {
    const { cols, rows, ink, snow } = this;
    const w = box.x1 - box.x0, h = box.y1 - box.y0;
    let x0 = Infinity, x1 = -1, y0 = Infinity, bottom = -1;
    for (let r = 0; r < h; r++) {
      const o = (box.y0 + r) * cols + box.x0, n = r * w * 4;
      let first = -1, last = -1;
      for (let c = 0; c < w; c++) {
        const now = cover[n + c * 4], was = ink[o + c];
        if (now === was) continue;
        if (now >= SNOW_SOLID !== was >= SNOW_SOLID) {
          if (first < 0) first = c;
          last = c;
        }
        ink[o + c] = now;
      }
      if (first < 0) continue;
      x0 = Math.min(x0, box.x0 + first);
      x1 = Math.max(x1, box.x0 + last + 1);
      y0 = Math.min(y0, box.y0 + r);
      bottom = box.y0 + r + 1;
    }
    if (bottom <= y0 || !this.hasSnow) return;
    const y1 = Math.min(rows, bottom + 1);
    let lost = false;
    for (let x = x0; x < x1; x++) {
      for (let y = y0; y < y1; y++) {
        const i = y * cols + x;
        const height = snow[i];
        if (!(height > 0) || this.isLedge(x, y)) continue;
        snow[i] = 0;
        lost = true;
        let kept = false;
        for (const dy of [-1, 1, -2, 2]) {
          if (y + dy < 0 || y + dy >= rows) continue;
          const j = (y + dy) * cols + x;
          if (this.isLedge(x, y + dy) && snow[j] === 0) {
            snow[j] = height;
            kept = true;
            break;
          }
        }
        if (!kept) {
          const s = this.shedding;
          if (s && x - s.x <= 1 && Math.abs(y - s.y) <= 3 && x - s.first < 3) {
            this.shedding = { x, y, first: s.first, sum: s.sum + height, top: Math.min(s.top, y - height) };
          } else {
            if (s) this.fallenCount++;
            this.shedding = { x, y, first: x, sum: height, top: y - height };
          }
        }
      }
    }
    if (this.shedding) {
      this.fallenCount++;
      this.shedding = null;
    }
    if (lost) this.repaint(x0 - 2, y0 - Math.floor(this.depth * 1.2) - 3, x1 + 2, y1 + Math.floor(0.3 * this.depth) + 3);
  }

  private repaint(bx0: number, by0: number, bx1: number, by1: number) {
    const { cols, rows, snow, mask, depth } = this;
    const x0 = Math.max(0, bx0), y0 = Math.max(0, by0), x1 = Math.min(cols, bx1), y1 = Math.min(rows, by1);
    if (x1 <= x0 || y1 <= y0) return;
    const lap = 0.3 * depth;
    const from = Math.max(0, y0 - Math.floor(lap) - 3), to = Math.min(rows, y1 + Math.floor(depth * 1.2) + 4);
    for (let x = x0; x < x1; x++) {
      for (let y = y0; y < y1; y++) mask[y * cols + x] = 0;
      for (let y = from; y < to; y++) {
        const h = snow[y * cols + x];
        if (!(h > 0)) continue;
        let top = (y - h) * 2, base = y * 2, weight = 2;
        let left = y, right = y;
        for (let d = 1; d <= 2; d++) {
          const k = d === 1 ? 1.5 : 0.75;
          let yy = this.ledge(left, x - d, 2);
          if (yy >= 0 && snow[yy * cols + x - d] > 0) {
            left = yy;
            top += (yy - snow[yy * cols + x - d]) * k;
            base += yy * k;
            weight += k;
          }
          yy = this.ledge(right, x + d, 2);
          if (yy >= 0 && snow[yy * cols + x + d] > 0) {
            right = yy;
            top += (yy - snow[yy * cols + x + d]) * k;
            base += yy * k;
            weight += k;
          }
        }
        top /= weight;
        const bottom = Math.max(base / weight, y) + Math.min(0.3 * h + 0.2, lap);
        const a = Math.max(y0, Math.floor(top)), b = Math.min(y1, Math.ceil(bottom));
        for (let c = a; c < b; c++) {
          const covered = Math.min(bottom, c + 1) - Math.max(top, c);
          const value = Math.max(0, Math.min(255, Math.floor(covered * 255)));
          if (value > mask[c * cols + x]) mask[c * cols + x] = value;
        }
      }
    }
  }
}

function paintRectCover(cols: number, rows: number, inkBuf: Uint8Array, box: Box, value: number): Uint8Array {
  const w = box.x1 - box.x0, h = box.y1 - box.y0;
  const cover = new Uint8Array(w * h * 4);
  for (let r = 0; r < h; r++) {
    for (let c = 0; c < w; c++) {
      const x = box.x0 + c, y = box.y0 + r;
      if (x >= 0 && x < cols && y >= 0 && y < rows) {
        inkBuf[y * cols + x] = value;
      }
      cover[(r * w + c) * 4] = value;
    }
  }
  return cover;
}

function assertGridMatchesOracle(fast: SnowGrid, ref: ReferenceSnowGrid) {
  expect(fast.cols).toBe(ref.cols);
  expect(fast.rows).toBe(ref.rows);
  let ledgeCount = 0;
  let firstMismatch: string | null = null;
  for (let y = 0; y < ref.rows; y++) {
    for (let x = 0; x < ref.cols; x++) {
      const isL = ref.isLedge(x, y);
      if (isL) ledgeCount++;
      if (fast.isLedge(x, y) !== isL) {
        firstMismatch = `isLedge(${x},${y}): fast=${fast.isLedge(x, y)} ref=${isL}`;
        break;
      }
      const refRoom = ref.room(x, y);
      const fastRoom = fast.roomAt(x, y);
      if (Math.abs(fastRoom - refRoom) >= 1e-5) {
        firstMismatch = `room(${x},${y}): fast=${fastRoom} ref=${refRoom}`;
        break;
      }
      const refSnow = ref.snow[y * ref.cols + x];
      const fastSnow = fast.snowAt(x, y);
      if (Math.abs(fastSnow - refSnow) >= 1e-5) {
        firstMismatch = `snow(${x},${y}): fast=${fastSnow} ref=${refSnow}`;
        break;
      }
    }
    if (firstMismatch) break;
  }
  expect(firstMismatch).toBeNull();
  expect(fast.ledges).toBe(ledgeCount);
  expect(Math.abs(fast.fill() - ref.fill())).toBeLessThan(1e-4);
  expect(fast.fallenCount).toBe(ref.fallenCount);
  // Bit-exact mask equality across every texel.
  for (let i = 0; i < ref.mask.length; i++) {
    if (fast.mask[i] !== ref.mask[i]) {
      const x = i % ref.cols, y = Math.floor(i / ref.cols);
      throw new Error(`Mask mismatch at (${x},${y}): fast=${fast.mask[i]} ref=${ref.mask[i]}`);
    }
  }
}

describe('SnowGrid differential oracle', () => {
  it('matches naive reference bit-for-bit across random strokes, dust, settle, raise, creep, erase, and clear', () => {
    const rng = mulberry32(0x5a00f123);
    const fast = new SnowGrid(240, 320, 16);
    const ref = new ReferenceSnowGrid(240, 320, 16);
    const { cols, rows } = fast;
    const inkTruth = new Uint8Array(cols * rows);

    // 1. Initial fillIn with a couple of horizontal and diagonal strokes
    const initCover = new Uint8Array(cols * rows * 4);
    for (let y = 20; y < 32; y++) {
      for (let x = 10; x < 70; x++) {
        inkTruth[y * cols + x] = 200;
        initCover[(y * cols + x) * 4] = 200;
      }
    }
    fast.fillIn(initCover, 0.35);
    ref.fillIn(initCover, 0.35);
    assertGridMatchesOracle(fast, ref);

    // 2. Randomized fuzz sequence: strokes, creep, dust, settle, raise, erase
    for (let step = 0; step < 90; step++) {
      const op = rng();
      if (op < 0.35) {
        // Draw or erase a box (includes thin strokes, thick strokes, and partial overlaps)
        const x0 = Math.floor(rng() * (cols - 4));
        const y0 = Math.floor(rng() * (rows - 4));
        const bw = 1 + Math.floor(rng() * Math.min(28, cols - x0));
        const bh = 1 + Math.floor(rng() * Math.min(20, rows - y0));
        const box: Box = { x0, y0, x1: x0 + bw, y1: y0 + bh };
        const value = rng() < 0.65 ? 180 : 0;
        const cover = paintRectCover(cols, rows, inkTruth, box, value);
        fast.read(box, cover);
        ref.read(box, cover);
      } else if (op < 0.55) {
        // Wet-ink creep: extend top edge upward by 1 cell on an existing stroke band
        const x0 = Math.floor(rng() * (cols - 8));
        const y0 = 2 + Math.floor(rng() * (rows - 10));
        const box: Box = { x0, y0, x1: x0 + 8, y1: y0 + 6 };
        const w = box.x1 - box.x0, h = box.y1 - box.y0;
        const cover = new Uint8Array(w * h * 4);
        for (let r = 0; r < h; r++) {
          for (let c = 0; c < w; c++) {
            const x = box.x0 + c, y = box.y0 + r;
            const below = y + 1 < rows ? inkTruth[(y + 1) * cols + x] : 0;
            const v = r === 0 && below >= SNOW_SOLID ? 170 : inkTruth[y * cols + x];
            inkTruth[y * cols + x] = v;
            cover[(r * w + c) * 4] = v;
          }
        }
        fast.read(box, cover);
        ref.read(box, cover);
      } else if (op < 0.78) {
        // Fine snow dust drops
        for (let d = 0; d < 12; d++) {
          const x = Math.floor(rng() * cols);
          const y = Math.floor(rng() * rows);
          const rFast = fast.dustAt(x, y, fast.depth * 0.075, 3);
          const rRef = ref.dustAt(x, y, ref.depth * 0.075, 3);
          expect(rFast).toBe(rRef);
        }
      } else if (op < 0.9) {
        // Direct flake settle attempts
        for (let d = 0; d < 5; d++) {
          const x = Math.floor(rng() * cols);
          const y = Math.floor(rng() * rows);
          expect(fast.settle(x, y, fast.depth * 0.12, 3)).toBe(ref.settle(x, y, ref.depth * 0.12, 3));
        }
      } else {
        // Strip raise
        const strip = Math.floor(rng() * 8);
        const rx0 = Math.floor((cols * strip) / 8);
        const rx1 = Math.floor((cols * (strip + 1)) / 8);
        const share = 0.15 + rng() * 0.4;
        expect(fast.raise(rx0, rx1, share)).toBe(ref.raise(rx0, rx1, share));
      }
      fast.flushMask();
      assertGridMatchesOracle(fast, ref);
    }

    // 3. Multi-op deferred batch before a single flushMask() -> still bit-exact mask match
    for (let b = 0; b < 5; b++) {
      const bx0 = 12 + b * 8, by0 = 18 + b * 6;
      const box: Box = { x0: bx0, y0: by0, x1: Math.min(cols, bx0 + 18), y1: Math.min(rows, by0 + 10) };
      const cover = paintRectCover(cols, rows, inkTruth, box, 210);
      fast.read(box, cover);
      ref.read(box, cover);
      for (let d = 0; d < 20; d++) {
        const x = Math.floor(rng() * cols);
        const y = Math.floor(rng() * rows);
        expect(fast.dustAt(x, y, fast.depth * 0.08, 3)).toBe(ref.dustAt(x, y, ref.depth * 0.08, 3));
      }
      expect(fast.raise(0, cols, 0.25)).toBe(ref.raise(0, cols, 0.25));
    }
    fast.flushMask();
    assertGridMatchesOracle(fast, ref);

    // 4. Full clear via read -> everything sheds, fill returns to 0, ledges === 0
    const allBox: Box = { x0: 0, y0: 0, x1: cols, y1: rows };
    const clearCover = paintRectCover(cols, rows, inkTruth, allBox, 0);
    fast.read(allBox, clearCover);
    ref.read(allBox, clearCover);
    fast.flushMask();
    assertGridMatchesOracle(fast, ref);
    expect(fast.ledges).toBe(0);
    expect(fast.hasSnow).toBe(false);
    expect(fast.fill()).toBe(0);
  });

  it('refreshes ledges 7 rows above a change even when far < 7 (1340x1865, size = 0)', () => {
    const depthPx = Math.min(1340, 1865) * 0.005; // size = 0 -> depth ~3.28, far = 6 < 7
    const inc = new SnowGrid(1340, 1865, depthPx);
    const full = new SnowGrid(1340, 1865, depthPx);
    const { cols, rows } = inc;
    const ink = new Uint8Array(cols * rows);

    // Place a ledge at (x=100, y=50), then incrementally add a steep-neighbor ledge at (x=102, y=57) (7 rows below!)
    const b1: Box = { x0: 96, y0: 50, x1: 101, y1: 60 };
    inc.read(b1, paintRectCover(cols, rows, ink, b1, 200));
    const b2: Box = { x0: 102, y0: 57, x1: 106, y1: 65 };
    inc.read(b2, paintRectCover(cols, rows, ink, b2, 200));

    const allCover = new Uint8Array(cols * rows * 4);
    for (let i = 0; i < ink.length; i++) allCover[i * 4] = ink[i];
    full.fillIn(allCover, 0);

    for (let y = 45; y < 70; y++) {
      for (let x = 90; x < 115; x++) {
        expect(inc.roomAt(x, y)).toBe(full.roomAt(x, y));
      }
    }
    // Settle both to 100% via raise and verify fill() matches identically
    inc.raise(0, cols, 1);
    full.raise(0, cols, 1);
    inc.flushMask();
    full.flushMask();
    expect(inc.fill()).toBe(full.fill());

    // Now erase (x=102, y=57) incrementally -> (x=100, y=50) must revert roomAt identically to fillIn
    inc.read(b2, paintRectCover(cols, rows, ink, b2, 0));
    for (let i = 0; i < ink.length; i++) allCover[i * 4] = ink[i];
    full.fillIn(allCover, 0);
    expect(inc.roomAt(100, 50)).toBe(full.roomAt(100, 50));
  });

  it('keeps totalRoom drift-free and preserves colFull across repeated non-ledge flips and draw/erase cycles', () => {
    const depthPx = Math.min(1340, 1865) * (0.005 + 0.023 * 0.442);
    const grid = new SnowGrid(1340, 1865, depthPx);
    const { cols, rows } = grid;
    const ink = new Uint8Array(cols * rows);

    // 1. Thick horizontal stroke filled 100% with snow; flip a bottom-edge cell across SOLID 500 times
    const stroke: Box = { x0: 80, y0: 100, x1: 220, y1: 124 };
    const cover0 = new Uint8Array(cols * rows * 4);
    paintRectCover(cols, rows, ink, stroke, 220);
    for (let i = 0; i < ink.length; i++) cover0[i * 4] = ink[i];
    grid.fillIn(cover0, 1);
    const initialFill = grid.fill();
    expect(initialFill).toBe(1);

    const bottomFlip: Box = { x0: 150, y0: 123, x1: 151, y1: 124 };
    for (let i = 0; i < 500; i++) {
      const val = i % 2 === 0 ? 0 : 220;
      grid.read(bottomFlip, paintRectCover(cols, rows, ink, bottomFlip, val));
    }
    // Upper ledge columns stay marked full (colFull === 1) and totalRoom has zero float32/float64 drift
    expect(grid.dustAt(150, 0, grid.depth * 0.075, 3)).toBe(false);
    expect(grid.raise(80, 220, 0.5)).toBe(false);
    const colFullArr = (grid as unknown as { colFull: Uint8Array }).colFull;
    for (let x = 80; x < 220; x++) expect(colFullArr[x]).toBe(1);
    expect(grid.fill()).toBe(1);

    // 2. 200 draw/erase cycles of the same stroke -> totalRoom exact 0 error
    const cycleGrid = new SnowGrid(240, 320, 16);
    const cInk = new Uint8Array(cycleGrid.cols * cycleGrid.rows);
    const box: Box = { x0: 20, y0: 30, x1: 70, y1: 42 };
    for (let i = 0; i < 200; i++) {
      cycleGrid.read(box, paintRectCover(cycleGrid.cols, cycleGrid.rows, cInk, box, 210));
      cycleGrid.read(box, paintRectCover(cycleGrid.cols, cycleGrid.rows, cInk, box, 0));
    }
    expect((cycleGrid as unknown as { totalRoom: number }).totalRoom).toBe(0);
    expect(cycleGrid.ledges).toBe(0);
    cycleGrid.read(box, paintRectCover(cycleGrid.cols, cycleGrid.rows, cInk, box, 210));
    let exactRoom = 0;
    for (let y = 0; y < cycleGrid.rows; y++) {
      for (let x = 0; x < cycleGrid.cols; x++) exactRoom += cycleGrid.roomAt(x, y);
    }
    expect((cycleGrid as unknown as { totalRoom: number }).totalRoom).toBe(exactRoom);
  });

  it('handles edge cases: empty ink, solid full ink, maskClean invariant, and in-place reset', () => {
    const grid = new SnowGrid(200, 200, 12);
    expect(grid.fill()).toBe(0);
    expect(grid.hasSnow).toBe(false);
    expect(grid.dustAt(0, 0, 1, 3)).toBe(false);
    expect(grid.raise(0, grid.cols, 0.5)).toBe(false);

    // 100% solid ink: only row y=0 is a ledge across every column
    const full = new Uint8Array(grid.cols * grid.rows * 4);
    for (let i = 0; i < grid.cols * grid.rows; i++) full[i * 4] = 255;
    grid.fillIn(full, 1);
    expect(grid.ledges).toBe(grid.cols);
    expect(grid.hasSnow).toBe(true);
    expect(grid.fill()).toBeCloseTo(1, 5);
    expect(grid.snowBounds).not.toBeNull();

    // Clear via read without flushing mask -> hasSnow becomes false while mask still holds old bytes!
    // reset() must use maskClean to guarantee mask is wiped all-zero anyway.
    const empty = new Uint8Array(grid.cols * grid.rows * 4);
    grid.read({ x0: 0, y0: 0, x1: grid.cols, y1: grid.rows }, empty);
    expect(grid.hasSnow).toBe(false);
    grid.reset();
    expect(grid.ledges).toBe(0);
    expect(grid.hasSnow).toBe(false);
    expect(grid.fill()).toBe(0);
    expect(grid.snowBounds).toBeNull();
    expect(grid.mask.every((v) => v === 0)).toBe(true);
  });
});

describe('mergeDirtyBoxes', () => {
  it('keeps distant strokes separate instead of collapsing to a full-sheet box', () => {
    const boxes: Box[] = [];
    for (let i = 0; i < 15; i++) boxes.push({ x0: 10 + i, y0: 10, x1: 20 + i, y1: 20 });
    for (let i = 0; i < 15; i++) boxes.push({ x0: 450 + i, y0: 650, x1: 460 + i, y1: 660 });
    const merged = mergeDirtyBoxes(boxes, 16, 4);
    expect(merged.length).toBe(2);
    const totalArea = merged.reduce((sum, b) => sum + (b.x1 - b.x0) * (b.y1 - b.y0), 0);
    expect(totalArea).toBeLessThan(2000);
  });

  it('caps output boxes to maxBoxes via minimum area growth', () => {
    const boxes: Box[] = [];
    for (let i = 0; i < 30; i++) {
      boxes.push({ x0: i * 20, y0: 10, x1: i * 20 + 6, y1: 20 });
    }
    const merged = mergeDirtyBoxes(boxes, 8, 2);
    expect(merged.length).toBe(8);
  });
});

/** Minimal WebGL2 mock that records resource lifecycle, readbacks, and draw calls. */
function makeMockGL(coverPixels?: (box: Box) => Uint8Array) {
  let lost = false;
  let nextId = 1;
  let lastBox: Box = { x0: 0, y0: 0, x1: 0, y1: 0 };
  const stats = {
    createTexture: 0,
    deleteTexture: 0,
    createBuffer: 0,
    deleteBuffer: 0,
    createVertexArray: 0,
    deleteVertexArray: 0,
    readPixels: 0,
    readPixelsBytes: 0,
    texSubImage2D: 0,
    useProgram: 0,
    drawArrays: 0,
    drawArraysInstanced: 0,
    inkCover: 0,
    deleteSync: 0,
  };
  const gl = {
    VERTEX_SHADER: 0x8b31,
    FRAGMENT_SHADER: 0x8b30,
    LINK_STATUS: 0x8b82,
    COMPILE_STATUS: 0x8b81,
    ARRAY_BUFFER: 0x8892,
    DYNAMIC_DRAW: 0x88e8,
    STATIC_DRAW: 0x88e4,
    STREAM_READ: 0x88e1,
    FLOAT: 0x1406,
    TEXTURE_2D: 0x0de1,
    TEXTURE0: 0x84c0,
    R8: 0x8229,
    RGBA8: 0x8058,
    RGBA16F: 0x881a,
    RG16F: 0x822f,
    R16F: 0x822d,
    RGBA: 0x1908,
    RG: 0x8227,
    RED: 0x1903,
    HALF_FLOAT: 0x140b,
    UNSIGNED_BYTE: 0x1401,
    TEXTURE_MIN_FILTER: 0x2801,
    TEXTURE_MAG_FILTER: 0x2800,
    TEXTURE_WRAP_S: 0x2802,
    TEXTURE_WRAP_T: 0x2803,
    LINEAR: 0x2601,
    CLAMP_TO_EDGE: 0x812f,
    FRAMEBUFFER: 0x8d40,
    COLOR_ATTACHMENT0: 0x8ce0,
    FRAMEBUFFER_COMPLETE: 0x8cd5,
    PIXEL_PACK_BUFFER: 0x88eb,
    UNPACK_ALIGNMENT: 0x0cf5,
    UNPACK_ROW_LENGTH: 0x0cf2,
    UNPACK_SKIP_PIXELS: 0x0cf4,
    UNPACK_SKIP_ROWS: 0x0cf3,
    SYNC_GPU_COMMANDS_COMPLETE: 0x9117,
    ALREADY_SIGNALED: 0x911a,
    TIMEOUT_EXPIRED: 0x911b,
    WAIT_FAILED: 0x911d,
    MAX_TEXTURE_SIZE: 0x0d33,
    BLEND: 0x0be2,
    SCISSOR_TEST: 0x0c11,
    ONE: 1,
    ONE_MINUS_SRC_ALPHA: 0x0303,
    TRIANGLES: 4,
    TRIANGLE_STRIP: 5,
    isContextLost: () => lost,
    setLost: (v: boolean) => {
      lost = v;
    },
    getParameter: (p: number) => (p === 0x0d33 ? 4096 : 0),
    createShader: () => ({ id: nextId++ }),
    shaderSource: () => {},
    compileShader: () => {},
    getShaderParameter: () => true,
    deleteShader: () => {},
    createProgram: () => ({ id: nextId++ }),
    attachShader: () => {},
    linkProgram: () => {},
    isProgram: () => true,
    getProgramParameter: () => true,
    deleteProgram: () => {},
    getUniformLocation: (_p: unknown, name: string) => ({ name }),
    useProgram: () => {
      stats.useProgram++;
    },
    uniform1i: () => {},
    uniform1f: () => {},
    uniform2f: () => {},
    uniform3f: () => {},
    uniform4f: () => {},
    activeTexture: () => {},
    createVertexArray: () => {
      stats.createVertexArray++;
      return { id: nextId++ };
    },
    deleteVertexArray: () => {
      stats.deleteVertexArray++;
    },
    bindVertexArray: () => {},
    enableVertexAttribArray: () => {},
    vertexAttribPointer: () => {},
    vertexAttribDivisor: () => {},
    createBuffer: () => {
      stats.createBuffer++;
      return { id: nextId++ };
    },
    deleteBuffer: () => {
      stats.deleteBuffer++;
    },
    bindBuffer: () => {},
    bufferData: () => {},
    bufferSubData: () => {},
    createTexture: () => {
      stats.createTexture++;
      return { id: nextId++ };
    },
    deleteTexture: () => {
      stats.deleteTexture++;
    },
    bindTexture: () => {},
    texStorage2D: () => {},
    texParameteri: () => {},
    texSubImage2D: () => {
      stats.texSubImage2D++;
    },
    pixelStorei: () => {},
    createFramebuffer: () => ({ id: nextId++ }),
    deleteFramebuffer: () => {},
    bindFramebuffer: () => {},
    framebufferTexture2D: () => {},
    checkFramebufferStatus: () => 0x8cd5,
    viewport: () => {},
    enable: () => {},
    disable: () => {},
    blendFunc: () => {},
    scissor: () => {},
    drawArrays: () => {
      stats.drawArrays++;
    },
    drawArraysInstanced: () => {
      stats.drawArraysInstanced++;
    },
    readPixels: (x: number, y: number, w: number, h: number) => {
      stats.readPixels++;
      stats.readPixelsBytes += w * h * 4;
      lastBox = { x0: x, y0: y, x1: x + w, y1: y + h };
    },
    getBufferSubData: (_target: number, _off: number, dst: Uint8Array) => {
      if (coverPixels) {
        dst.set(coverPixels(lastBox));
      } else {
        dst.fill(0);
      }
    },
    fenceSync: () => ({ id: nextId++ }),
    clientWaitSync: () => 0x911a,
    deleteSync: () => {
      stats.deleteSync++;
    },
    flush: () => {},
  };

  const renderer = {
    width: 600,
    height: 800,
    inkCover: () => {
      stats.inkCover++;
    },
  } as unknown as PaperRenderer;

  return { gl: gl as unknown as GL & { setLost(v: boolean): void }, renderer, stats };
}

describe('SnowLayer lifecycle, fast-start, speed/settling, and batching', () => {
  it('blank fast-start performs zero GPU readPixels and reuses maskTex on restart', () => {
    const { gl, renderer, stats } = makeMockGL((box) => {
      const w = box.x1 - box.x0, h = box.y1 - box.y0;
      const out = new Uint8Array(w * h * 4);
      // Paint a horizontal stroke band across the box
      for (let r = 0; r < h; r++) {
        for (let c = 0; c < w; c++) {
          const y = box.y0 + r;
          if (y >= 55 && y < 70) out[(r * w + c) * 4] = 220;
        }
      }
      return out;
    });

    const layer = new SnowLayer(gl, renderer, 0.442);
    const vis: Box = { x0: 0, y0: 0, x1: 600, y1: 800 };

    // Blank start: synchronous grid, 0 readPixels, 0 inkCover!
    layer.layOut(600, 800, 0, true);
    layer.advance(1 / 60, 0.016, vis);
    expect(stats.readPixels).toBe(0);
    expect(stats.inkCover).toBe(0);
    expect(stats.createTexture).toBe(1);
    expect(layer.fill).toBe(0);
    expect(layer.hasSnow).toBe(false);

    // Stroke arrives -> tight readback + raise accumulates snow
    layer.inkChanged({ x0: 100, y0: 50, x1: 400, y1: 140 });
    layer.times = 4;
    layer.due = 1.2;
    let t = 0.032;
    for (let i = 0; i < 60; i++) {
      t += 1 / 60;
      layer.advance(1 / 60, t, vis);
    }
    expect(stats.readPixels).toBe(1);
    expect(layer.hasSnow).toBe(true);
    expect(layer.fill).toBeGreaterThan(0.5);

    // Non-blank layOut reuses existing maskTex/grid when dimensions match and reads GPU cover
    const texBeforeNonBlank = stats.createTexture;
    const readsBeforeNonBlank = stats.readPixels;
    layer.times = 1;
    layer.due = null;
    layer.layOut(600, 800, 0.6, false);
    expect(layer.fill).toBeCloseTo(0.6, 5);
    layer.advance(1 / 60, t + 0.02, vis);
    layer.advance(1 / 60, t + 0.04, vis);
    expect(stats.createTexture).toBe(texBeforeNonBlank);
    expect(stats.readPixels).toBe(readsBeforeNonBlank + 1);
    expect(layer.hasSnow).toBe(true);
    expect(layer.fill).toBeGreaterThanOrEqual(0.6);
    expect(layer.fill).toBeLessThan(0.63);

    // Restart (same dimensions, blank = true): reuses maskTex & grid in-place, zero readPixels, clears snow
    const texBefore = stats.createTexture;
    const delBefore = stats.deleteTexture;
    const readsBefore = stats.readPixels;
    layer.layOut(600, 800, 0, true);
    expect(stats.createTexture).toBe(texBefore);
    expect(stats.deleteTexture).toBe(delBefore);
    expect(stats.readPixels).toBe(readsBefore);
    expect(layer.hasSnow).toBe(false);
    expect(layer.fill).toBe(0);

    layer.dispose();
    expect(stats.deleteTexture).toBe(stats.createTexture);
    expect(stats.deleteBuffer).toBe(stats.createBuffer);
    expect(stats.deleteVertexArray).toBe(stats.createVertexArray);
  });

  it('converges to full drifts within 1.2s settling tail across 1x, 2x, 4x, and 8x speeds', () => {
    for (const speed of [1, 2, 4, 8]) {
      // Simulate strokes appearing progressively over a 6-second recording
      const strokeCount = 4;
      let writtenStrokes = 0;
      const { gl, renderer } = makeMockGL((box) => {
        const w = box.x1 - box.x0, h = box.y1 - box.y0;
        const out = new Uint8Array(w * h * 4);
        for (let r = 0; r < h; r++) {
          for (let c = 0; c < w; c++) {
            const x = box.x0 + c, y = box.y0 + r;
            for (let s = 0; s < writtenStrokes; s++) {
              const sy = 20 + s * 45;
              if (x >= 20 && x < 180 && y >= sy && y < sy + 12) out[(r * w + c) * 4] = 220;
            }
          }
        }
        return out;
      });

      const layer = new SnowLayer(gl, renderer, 0.442);
      const vis: Box = { x0: 0, y0: 0, x1: 600, y1: 800 };
      layer.layOut(600, 800, 0, true);

      const duration = 6.0;
      const dt = 1 / 60;
      let playClock = 0;
      let now = 0;
      let over = 0;

      while (over < 1.2 + 1e-6) {
        now += dt;
        const prevStrokes = writtenStrokes;
        if (playClock < duration) {
          playClock = Math.min(duration, playClock + dt * speed);
          writtenStrokes = Math.min(strokeCount, Math.floor((playClock / duration) * strokeCount) + 1);
          if (writtenStrokes > prevStrokes) layer.inkChanged();
          layer.times = speed;
          layer.due = Math.max(0, duration - playClock) / speed + 1.2;
        } else {
          over += dt;
          layer.times = speed + (1 - speed) * Math.min(1, over / 1.2);
          layer.due = Math.max(0, 1.2 - over);
        }
        layer.advance(dt, now, vis);
      }
      expect(layer.fill).toBeGreaterThanOrEqual(0.985);
      layer.dispose();
    }
  });

  it('batches multiple scissor boxes in drawLying with a single program bind', () => {
    const { gl, renderer, stats } = makeMockGL((box) => {
      const w = box.x1 - box.x0, h = box.y1 - box.y0;
      const out = new Uint8Array(w * h * 4);
      for (let i = 0; i < w * h; i++) out[i * 4] = 240;
      return out;
    });
    const layer = new SnowLayer(gl, renderer, 0.5);
    layer.layOut(600, 800, 1, false);
    layer.advance(1 / 60, 0.016, { x0: 0, y0: 0, x1: 600, y1: 800 });
    layer.advance(1 / 60, 0.032, { x0: 0, y0: 0, x1: 600, y1: 800 });
    expect(layer.hasSnow).toBe(true);

    stats.useProgram = 0;
    stats.drawArrays = 0;
    layer.drawLying([0, 0, 600, 800], 600, 800, 1, [
      { x0: 0, y0: 0, x1: 100, y1: 100 },
      { x0: 150, y0: 150, x1: 250, y1: 250 },
      { x0: 300, y0: 300, x1: 400, y1: 400 },
      { x0: 450, y0: 450, x1: 550, y1: 550 },
    ]);
    expect(stats.useProgram).toBe(1);
    expect(stats.drawArrays).toBe(4);
    layer.dispose();
  });

  it('survives zero dimensions, invalid speed/due, and WebGL context loss without throwing', () => {
    const { gl, renderer } = makeMockGL();
    const layer = new SnowLayer(gl, renderer, 0.5);
    layer.layOut(0, 0, 0, true);
    layer.times = Number.NaN;
    layer.due = Number.NaN;
    layer.advance(1 / 60, 0.016, { x0: 0, y0: 0, x1: 0, y1: 0 });
    expect(layer.fill).toBe(0);
    expect(layer.hasSnow).toBe(false);

    layer.layOut(400, 400, 0, true);
    layer.inkChanged();
    gl.setLost(true);
    layer.advance(1 / 60, 0.032, { x0: 0, y0: 0, x1: 400, y1: 400 });
    layer.layOut(400, 400, 0, true);
    layer.dispose();
  });
});
