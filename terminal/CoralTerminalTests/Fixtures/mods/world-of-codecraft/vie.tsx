// Village life: walkers on the road, hens, the tavern cat, a stag, sparrows and leaping fish.
// Every motion is a Coral loop, so nothing here needs a timer.

import { Paint, Swing, Swap } from "./paint.js";
import { hash } from "./kit.js";

interface Look { skin: string; top: string; bottom: string; hat: string; lantern?: boolean; basket?: boolean }

function villager(p: Paint, x: number, y: number, l: Look, step: 0 | 1) {
  const R = (ax: number, ay: number, w: number, h: number, c: string) => p.r(x - 10 + ax * 2, y - 32 + ay * 2, w * 2, h * 2, c);
  R(3, 13, 2, 3 - step, l.bottom); R(6, 13, 2, 2 + step, l.bottom);
  R(2, 7, 6, 7, l.top); R(1, 7, 1, 4, l.top); R(8, 7, 1, 4, l.top);
  R(3, 2, 4, 5, l.skin); R(4, 4, 1, 1, "#2a1a10"); R(6, 4, 1, 1, "#2a1a10");
  R(2, 1, 6, 2, l.hat);
  if (l.lantern) { R(9, 9, 1, 2, "#3a3a3a"); R(9, 11, 2, 2, "#ffcf6a"); }
  if (l.basket) { R(-1, 9, 3, 3, "#a0743a"); R(-1, 9, 3, 1, "#c23a2a"); }
}

const PEASANT: Look = { skin: "#d9a77c", top: "#a33a4a", bottom: "#6b3a2a", hat: "#e9d8b0", basket: true };
const FARMER: Look = { skin: "#c48f66", top: "#8a7a3a", bottom: "#4a3a2a", hat: "#d9c25a" };
const MERCHANT: Look = { skin: "#e3b48a", top: "#2f5a9a", bottom: "#3a2a4a", hat: "#b3263e", basket: true };
const GUARD: Look = { skin: "#d9a77c", top: "#8d99a6", bottom: "#5d6875", hat: "#c9d1d9", lantern: true };

export interface LifeCtx { W: number; H: number; ox: number; oy: number; night: number; working: number; anim: boolean; camX: number }

export function life(c: LifeCtx): any[] {
  const out: any[] = [];
  const P = () => new Paint(c.W, c.H, c.ox, c.oy);
  const seen = (x0: number, x1: number) => x1 > c.camX - 40 && x0 < c.camX + c.W + 40;

  // walkers: a road segment, walked there and back
  const walkers: { k: string; a: number; b: number; y: number; period: number; look: Look; on: boolean }[] = [
    { k: "peasant", a: 300, b: 1150, y: 246, period: 46000, look: PEASANT, on: c.night === 0 },
    { k: "farmer", a: 2150, b: 2900, y: 258, period: 38000, look: FARMER, on: c.night === 0 },
    { k: "merchant", a: 1450, b: 2350, y: 254, period: 42000, look: MERCHANT, on: c.working >= 2 },
    { k: "guard", a: 120, b: 1050, y: 250, period: 50000, look: GUARD, on: c.night === 1 },
  ];
  for (const w of walkers) {
    if (!w.on) continue;
    if (!c.anim) {
      const x = Math.round((w.a + w.b) / 2);
      if (!seen(x - 20, x + 20)) continue;
      const p = P(); villager(p, x, w.y, w.look, 0);
      out.push(...p.nodes("w" + w.k));
      continue;
    }
    if (!seen(w.a, w.b)) continue;
    const a = P(), b = P();
    villager(a, w.a, w.y, w.look, 0);
    villager(b, w.a, w.y, w.look, 1);
    out.push(
      <Swing k={"w" + w.k} prop="x" from={0} to={w.b - w.a} period={w.period} on>
        <Swap k={"ws" + w.k} a={a.nodes("wa" + w.k)} b={b.nodes("wb" + w.k)} period={500} on />
      </Swing>,
    );
  }

  // hens by the barn
  if (seen(2440, 2560)) {
    for (let i = 0; i < 3; i++) {
      const p = P(), x = 2448 + i * 18, y = 222 + (i % 2) * 6;
      p.r(x, y, 8, 6, "#f4f0e0"); p.r(x + 6, y - 3, 4, 4, "#f4f0e0"); p.r(x + 7, y - 5, 2, 2, "#c23a2a");
      p.r(x + 10, y - 1, 2, 1, "#e0a030"); p.r(x + 2, y + 6, 1, 2, "#e0a030"); p.r(x + 5, y + 6, 1, 2, "#e0a030");
      out.push(<Swing k={"hen" + i} prop="x" from={0} to={i % 2 ? -8 : 8} period={1600 + i * 500} on={c.anim}>{p.nodes("h" + i)}</Swing>);
    }
  }

  // the tavern cat, its tail swaying
  if (seen(1640, 1700)) {
    const body = P(), ta = P(), tb = P(), x = 1666, y = 204;
    body.r(x, y, 10, 6, "#2a2a2e"); body.r(x + 8, y - 4, 6, 6, "#2a2a2e"); body.r(x + 8, y - 6, 2, 2, "#2a2a2e"); body.r(x + 12, y - 6, 2, 2, "#2a2a2e");
    body.r(x + 9, y - 2, 1, 1, "#e0d050"); body.r(x + 12, y - 2, 1, 1, "#e0d050");
    ta.r(x - 4, y - 2, 4, 2, "#2a2a2e"); ta.r(x - 6, y - 6, 2, 4, "#2a2a2e");
    tb.r(x - 4, y + 2, 4, 2, "#2a2a2e"); tb.r(x - 8, y, 4, 2, "#2a2a2e");
    out.push(...body.nodes("cat"));
    out.push(<Swap k="cattail" a={ta.nodes("cta")} b={tb.nodes("ctb")} period={1800} on={c.anim} />);
  }

  // a stag at the forest edge, at dawn and dusk
  if (c.night === 0.55 && seen(1500, 1560)) {
    const p = P(), x = 1520, y = 84;
    p.r(x, y, 20, 8, "#8a5a2b"); p.r(x + 16, y - 8, 6, 10, "#8a5a2b"); p.r(x + 18, y - 6, 1, 1, "#1a1411");
    p.r(x + 2, y + 8, 2, 8, "#5e3c1b"); p.r(x + 15, y + 8, 2, 8, "#5e3c1b");
    p.r(x + 15, y - 14, 1, 6, "#e9d8b0"); p.r(x + 21, y - 14, 1, 6, "#e9d8b0"); p.r(x + 13, y - 14, 3, 1, "#e9d8b0"); p.r(x + 21, y - 14, 3, 1, "#e9d8b0");
    p.r(x + 20, y + 2, 2, 2, "#f1e6c8");
    out.push(<Swing k="stag" prop="y" from={0} to={-1} period={2200} on={c.anim}>{p.nodes("stag")}</Swing>);
  }

  // sparrows over the fields, by day
  if (c.night < 1 && seen(2660, 2960)) {
    for (let i = 0; i < 3; i++) {
      const p = P(), x = 2700 + i * 70, y = 60 + i * 9;
      p.r(x, y, 4, 2, "#3a2a20"); p.r(x - 3, y - 2, 3, 2, "#3a2a20"); p.r(x + 4, y - 2, 3, 2, "#3a2a20");
      out.push(
        <Swing k={"spx" + i} prop="x" from={0} to={60 - i * 30} period={5000 + i * 1300} on={c.anim}>
          <Swing k={"spy" + i} prop="y" from={0} to={-10} period={900 + i * 200} on={c.anim}>{p.nodes("sp" + i)}</Swing>
        </Swing>,
      );
    }
  }

  // fish leaping in the river
  if (c.anim) {
    for (const fx of [620, 1530, 2420]) {
      if (!seen(fx - 10, fx + 20)) continue;
      const p = P(), y = 352;
      p.r(fx, y, 10, 4, "#c9d1d9"); p.r(fx + 10, y - 2, 3, 3, "#c9d1d9"); p.r(fx - 2, y + 1, 2, 2, "#9aa6b2");
      const per = 2600 + (hash("fish" + fx) % 1400);
      out.push(
        <Swing k={"fo" + fx} prop="opacity" from={-3} to={1} period={per} on>
          <Swing k={"fy" + fx} prop="y" from={4} to={-12} period={per} on>{p.nodes("fish" + fx)}</Swing>
        </Swing>,
      );
    }
  }
  return out;
}
