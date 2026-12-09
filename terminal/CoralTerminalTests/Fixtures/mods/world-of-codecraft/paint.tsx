// Pixel art as Coral shapes: every rectangle of one color becomes one subpath of one full-size path,
// so a whole scene is a few dozen nodes. Rectangles are clipped here: a path never leaves its box.

import { Shape, Stack, Row, Spacer, Loop, Layer } from "coral/jsx";

interface Entry { c: string; d: string[]; r: number[]; g: Record<number, number[]> }

export class Paint {
  private es: Entry[] = [];
  constructor(
    public W: number,
    public H: number,
    public ox = 0, // screen x of paint x = 0
    public oy = 0,
    public s = 1,
    /** Merge each color into one path with no overlap check: for layers whose order is safe. */
    public loose = false,
  ) {}
  private byColor: Record<string, Entry> = {};

  /** A rectangle in paint units. */
  r(x: number, y: number, w: number, h: number, c: string) {
    let x0 = this.ox + x * this.s, y0 = this.oy + y * this.s;
    let x1 = x0 + w * this.s, y1 = y0 + h * this.s;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > this.W) x1 = this.W;
    if (y1 > this.H) y1 = this.H;
    x0 = Math.round(x0); y0 = Math.round(y0); x1 = Math.round(x1); y1 = Math.round(y1);
    if (x1 <= x0 || y1 <= y0) return;
    if (this.loose) {
      let e = this.byColor[c];
      if (!e) { e = { c, d: [], r: [], g: {} }; this.byColor[c] = e; this.es.push(e); }
      e.d.push("M" + x0 + " " + y0 + "h" + (x1 - x0) + "v" + (y1 - y0) + "h" + (x0 - x1) + "Z");
      return;
    }
    // Join the latest entry of this color unless something drawn since lies over the spot.
    let target: Entry | null = null;
    for (let i = this.es.length - 1; i >= 0; i--) {
      const e = this.es[i];
      if (e.c === c) { target = e; break; }
      if (hits(e, x0, y0, x1, y1)) break;
    }
    if (!target) { target = { c, d: [], r: [], g: {} }; this.es.push(target); }
    target.d.push(`M${x0} ${y0}h${x1 - x0}v${y1 - y0}h${x0 - x1}Z`);
    const n = target.r.length;
    target.r.push(x0, y0, x1, y1);
    for (let cx = x0 >> CELL; cx <= (x1 - 1) >> CELL; cx++) {
      for (let cy = y0 >> CELL; cy <= (y1 - 1) >> CELL; cy++) {
        const k = cx * 4096 + cy;
        (target.g[k] = target.g[k] || []).push(n);
      }
    }
  }

  /** Whether a rectangle in paint units would show at all. */
  sees(x: number, y: number, w: number, h: number): boolean {
    const x0 = this.ox + x * this.s, y0 = this.oy + y * this.s;
    return x0 + w * this.s > 0 && y0 + h * this.s > 0 && x0 < this.W && y0 < this.H;
  }

  get empty() { return this.es.length === 0; }

  nodes(key: string): any[] {
    return this.es.map((e, i) => (
      <Shape key={`${key}${i}`} kind="path" width={this.W} height={this.H} fill={e.c as any} d={e.d.join("")} decorative />
    ));
  }
}

const CELL = 6; // 64-point cells index each color's rectangles

function hits(e: Entry, x0: number, y0: number, x1: number, y1: number): boolean {
  const r = e.r;
  for (let cx = x0 >> CELL; cx <= (x1 - 1) >> CELL; cx++) {
    for (let cy = y0 >> CELL; cy <= (y1 - 1) >> CELL; cy++) {
      const list = e.g[cx * 4096 + cy];
      if (!list) continue;
      for (const i of list) if (r[i] < x1 && r[i + 2] > x0 && r[i + 1] < y1 && r[i + 3] > y0) return true;
    }
  }
  return false;
}

/** Puts children at x, y inside a Layer of the given height. Padding stops at 200 a side, so the offsets are empty shapes. */
export function At(p: { x: number; y: number; h: number; children?: any; k?: string }) {
  return (
    <Stack key={p.k} grow height={p.h} padding={0} gap={0}>
      <Shape width={1} height={Math.max(0, Math.round(p.y))} fill="#00000000" decorative />
      <Row grow gap={0} padding={0} align="start">
        <Shape width={Math.max(0, Math.round(p.x))} height={1} fill="#00000000" decorative />
        {p.children}
        <Spacer />
      </Row>
      <Spacer />
    </Stack>
  );
}

/** A two-frame swap: a shows, then b, run by Coral (clamped opacity loops). */
export function Swap(p: { a: any[]; b: any[]; period: number; on: boolean; k: string }) {
  if (!p.on) return <Layer key={p.k}>{p.a}</Layer>;
  return (
    <Layer key={p.k}>
      <Loop property="opacity" from={7} to={-6} period={p.period}><Layer>{p.a}</Layer></Loop>
      <Loop property="opacity" from={-6} to={7} period={p.period}><Layer>{p.b}</Layer></Loop>
    </Layer>
  );
}

/** Full-size shapes that swing on one property, or stand still. */
export function Swing(p: { prop: "opacity" | "x" | "y" | "scale" | "rotate"; from: number; to: number; period: number; on: boolean; k: string; children?: any }) {
  if (!p.on) return <Layer key={p.k}>{p.children}</Layer>;
  return (
    <Loop key={p.k} property={p.prop} from={p.from} to={p.to} period={p.period}>
      <Layer>{p.children}</Layer>
    </Loop>
  );
}
