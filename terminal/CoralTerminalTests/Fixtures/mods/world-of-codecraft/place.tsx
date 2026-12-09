// The village: the world with its heroes, the camera, the chronicle, and the command panel beside it.

import { Row, Stack, Layer, Shape, Text, Spacer, Toggle, Button } from "coral/jsx";
import { run, setShared } from "coral/host";
import { Paint, At, Swap, Swing } from "./paint.js";
import { drawHero, ring, glyph, type Pose } from "./sprites.js";
import { drawGround, drawBuildings } from "./monde.js";
import { life } from "./vie.js";
import { C, type Unit, type St, unitsOf, focusedId, words, langOf, nightAt, type Words, programOf } from "./kit.js";
import { WORLD_W, BAND_TOP, BAND_BOTTOM, FIRE, BUILDINGS, spotsOf, routeOf, buildingAt, placeOf, type Spot } from "./lieux.js";

export const PANEL_W = 236;
const MAP_W = 216, MAP_H = 56, MAP_X = 10, MAP_Y = 32;
const SPEED = 150; // points a second on foot

export interface Walker { x: number; y: number; route: [number, number][]; mv: [number, number] | null; n: number }
export interface Chron { id: string; txt: string }
export interface PlaceState {
  cam: number | null;
  camY: number | null;
  follow: boolean;
  sel: string | null;
  units: Record<string, Walker>;
  prev: Record<string, St> | null;
  chron: Chron[] | null;
  drag: { x: number; y: number; cx: number; cy: number } | null;
  last: { b: string; t: number } | null;
  gotoN: number;
  pub: string;
}

export const placeState: PlaceState = {
  cam: null, camY: null, follow: true, sel: null, units: {}, prev: null, chron: null, drag: null, last: null, gotoN: 0, pub: "",
};

export function animOn(d: any): boolean {
  const s = d.shared && d.shared["wocc.anim"];
  if (s === true || s === false) return s;
  const v = d.stored ? d.stored["wocc.anim"] : null;
  return v !== "0";
}

function hourOf(d: any): number {
  const h = d.props && typeof d.props.heure === "number" ? d.props.heure : new Date().getHours();
  return h as number;
}

interface Geo { W: number; H: number; PW: number; VW: number; VH: number; camX: number; camY: number; imm: boolean; top: number; bottom: number }

function clamp(v: number, a: number, b: number) { return Math.max(a, Math.min(b, v)); }

function geo(d: any, st: PlaceState, units: Unit[], at: Record<string, { x: number; y: number }>): Geo {
  const imm = !!(d.props && d.props.immersion);
  const W = (d.size && d.size.width) || 1100;
  const H = (d.size && d.size.height) || 400;
  const PW = imm ? 0 : PANEL_W;
  const VW = Math.max(120, W - PW), VH = H;
  const sel = focusedId(d, units);
  const following = st.follow || sel !== st.sel;
  let camX: number, camY: number;
  const target = sel && at[sel] ? at[sel] : null;
  if (following && target) camX = target.x - VW / 2;
  else if (st.cam != null) camX = st.cam;
  else camX = FIRE.x - VW / 2;
  camX = clamp(Math.round(camX), 0, Math.max(0, WORLD_W - VW));
  if (imm) {
    if (following && target) camY = target.y - VH / 2;
    else camY = st.camY != null ? st.camY : 200 - VH / 2;
    camY = clamp(Math.round(camY), BAND_TOP, Math.max(BAND_TOP, BAND_BOTTOM - VH));
  } else camY = 0;
  const top = imm ? BAND_TOP : 0;
  const bottom = imm ? BAND_BOTTOM : Math.max(400, VH);
  return { W, H, PW, VW, VH, camX, camY, imm, top, bottom };
}

/** Where each hero stands now: walking ones from state, the others at their spot. */
function positions(units: Unit[], spots: Record<string, Spot>, st: PlaceState) {
  const at: Record<string, { x: number; y: number; mv: [number, number] | null; n: number }> = {};
  for (const u of units) {
    const w = st.units[u.id];
    at[u.id] = w ? { x: w.x, y: w.y, mv: w.mv, n: w.n } : { x: spots[u.id].x, y: spots[u.id].y, mv: null, n: 0 };
  }
  return at;
}

function chronTags(chron: Chron[] | null, VW: number) {
  const list = (chron || []).slice(-4);
  return list.map((c, i) => ({ c, x: 8, y: 8 + i * 19, w: Math.min(VW - 16, 14 + c.txt.length * 5.6), h: 16 }));
}

function placeLabel(T: Words, u: Unit) {
  const p = placeOf(u);
  if (p === "fire") return T.place.fire;
  return T.place[u.hero.cls];
}

function describe(T: Words, u: Unit) {
  return `${u.hero.name}, ${T.race[u.hero.race]} ${T.cls[u.hero.cls]} (${programOf(u.agent, u.kind)})`;
}

// ---------- drawing ----------

// The ground and the buildings only change with the camera: the last one drawn is kept.
let cache: { key: string; v: { nodes: any[]; glow: Paint; chimneys: { x: number; y: number }[] } } | null = null;

function staticWorld(g: Geo) {
  const key = [g.camX, g.camY, g.VW, g.VH, g.top, g.bottom].join(",");
  if (cache && cache.key === key) return cache.v;
  const ground = new Paint(g.VW, g.VH, -g.camX, -g.camY, 1, true);
  drawGround(ground, g.top, g.bottom);
  const glow = new Paint(g.VW, g.VH, -g.camX, -g.camY, 1, true);
  const { parts, chimneys } = drawBuildings(() => new Paint(g.VW, g.VH, -g.camX, -g.camY), glow);
  glow.r(FIRE.x - 40, FIRE.y - 20, 80, 36, "#ff9a3a33");
  glow.r(FIRE.x - 26, FIRE.y - 28, 52, 52, "#ff9a3a33");
  const nodes = ground.nodes("g");
  parts.forEach((p, i) => nodes.push(...p.nodes("b" + i + "-")));
  cache = { key, v: { nodes, glow, chimneys } };
  return cache.v;
}

export function placeView(d: any, st: PlaceState) {
  const T = words(langOf(d.props || {}, d.shared));
  const units = unitsOf(d);
  const spots = spotsOf(units);
  const at = positions(units, spots, st);
  const g = geo(d, st, units, at);
  const sel = focusedId(d, units);
  const anim = animOn(d);
  const night = nightAt(hourOf(d));
  const P = () => new Paint(g.VW, g.VH, -g.camX, -g.camY);

  const { nodes: staticNodes, glow, chimneys } = staticWorld(g);

  // the fire's flames, two frames
  const fa = P(), fb = P();
  fa.r(FIRE.x - 8, FIRE.y - 14, 16, 12, "#e0702a"); fa.r(FIRE.x - 4, FIRE.y - 22, 8, 10, "#ffb050"); fa.r(FIRE.x - 2, FIRE.y - 12, 4, 8, "#fff2b0");
  fb.r(FIRE.x - 6, FIRE.y - 16, 14, 14, "#e0702a"); fb.r(FIRE.x - 2, FIRE.y - 24, 6, 12, "#ffb050"); fb.r(FIRE.x, FIRE.y - 12, 4, 8, "#fff2b0");

  const working = units.filter((u) => u.status === "working").length;
  const world: any[] = [];
  world.push(...staticNodes);
  world.push(<Swap k="fire" a={fa.nodes("fa")} b={fb.nodes("fb")} period={360} on={anim} />);
  world.push(...life({ W: g.VW, H: g.VH, ox: -g.camX, oy: -g.camY, night, working, anim, camX: g.camX }));

  // heroes, back to front
  const order = units.slice().sort((a, b) => at[a.id].y - at[b.id].y);
  const texts: any[] = [];
  for (const u of order) {
    const p = at[u.id];
    if (p.x < g.camX - 60 || p.x > g.camX + g.VW + 60 || p.y < g.camY - 20 || p.y > g.camY + g.VH + 70) continue;
    world.push(unitNode(u, p, sel === u.id, anim, P, g, texts, T));
  }

  // night
  if (night > 0) {
    world.push(<Shape key="night" width={g.VW} height={g.VH} fill="#0b1233" opacity={0.5 * night} decorative />);
    world.push(<Swing k="glow" prop="opacity" from={night} to={night * 0.6} period={2600} on={anim}>{glow.nodes("gl")}</Swing>);
  }

  // chimney smoke
  if (anim) {
    chimneys.forEach((ch, i) => {
      if (ch.x < g.camX - 20 || ch.x > g.camX + g.VW + 20) return;
      for (let j = 0; j < 2; j++) {
        const s = P();
        s.r(ch.x - 4 + j * 3, ch.y - 8 - j * 10, 8 - j * 2, 6 - j, "#c8c4be");
        world.push(
          <Swing k={`sm${i}-${j}`} prop="y" from={0} to={-18} period={2600 + j * 700} on>
            <Swing k={`smo${i}-${j}`} prop="opacity" from={0.8} to={0.05} period={2600 + j * 700} on>{s.nodes(`s${i}${j}`)}</Swing>
          </Swing>,
        );
      }
    });
  }

  // the chronicle, top left, on dark tags
  const tags = chronTags(st.chron, g.VW);
  if (tags.length) {
    const tp = new Paint(g.VW, g.VH);
    for (const t of tags) tp.r(t.x, t.y, t.w, t.h, "#000000b0");
    world.push(...tp.nodes("ct"));
    tags.forEach((t, i) => texts.push(
      <At k={"ctt" + i} x={t.x + 6} y={t.y + 2} h={g.VH}><Text size={10} color={C.cream} lines={1}>{t.c.txt}</Text></At>,
    ));
  }
  world.push(...texts);

  const worldNode = (
    <Layer key="world" width={g.VW} height={g.VH} label="Valbrume">
      {world}
    </Layer>
  );

  if (g.imm) {
    return (
      <Layer key="village" pointer width={g.VW} height={g.VH} onWheel="wheel" fill={C.night as any} label="Valbrume">
        {world}
      </Layer>
    );
  }
  return (
    <Row key="village" pointer gap={0} padding={0} width={g.W} height={g.H} onWheel="wheel" fill={C.night as any}>
      {panel(d, units, sel, at, g, T, anim)}
      {worldNode}
    </Row>
  );
}

function unitNode(u: Unit, p: { x: number; y: number; mv: [number, number] | null; n: number }, selected: boolean, anim: boolean,
  P: () => Paint, g: Geo, texts: any[], T: Words) {
  const k = "u" + u.id;
  const x = p.x, y = p.y;
  const moving = !!p.mv && anim;
  const marks = P();
  const blocked = u.status === "needsYou", done = u.status === "done";
  if (selected) ring(marks, x, y - 1, 9, 4, 2, C.green);
  if (blocked) ring(marks, x, y - 1, 8, 3, 2, "#e0303a");
  else if (done) ring(marks, x, y - 1, 8, 3, 2, "#f0c040");
  if (selected) {
    marks.r(x - 14, y - 48, 28, 6, "#1a1411");
    marks.r(x - 13, y - 47, 26, 4, "#3fbf4a");
    marks.r(x - 13, y - 47, 26, 1, "#8fef8a");
  }

  let pose: Pose = "stand";
  const atFire = placeOf(u) === "fire";
  if (u.status === "working" && u.hero.cls !== "warrior") pose = "workA";
  else if (atFire) pose = "rest";

  const fA = P(), fB = P();
  if (moving) {
    drawHero(fA, x - 12, y - 36, 2, u.hero, "walkA");
    drawHero(fB, x - 12, y - 36, 2, u.hero, "walkB");
  } else if (pose === "workA") {
    drawHero(fA, x - 12, y - 36, 2, u.hero, "workA");
    drawHero(fB, x - 12, y - 36, 2, u.hero, "workB");
  } else drawHero(fA, x - 12, y - 36, 2, u.hero, pose);

  const top = P(), flash = P();
  if (blocked) {
    top.r(x + 6, y - 66, 46, 16, "#f4efe0");
    top.r(x + 6, y - 50, 4, 4, "#f4efe0");
    top.r(x + 6, y - 66, 46, 1, "#8a785c");
    glyph(flash, "!", x - 2, y - 58, 2, "#e0303a");
    texts.push(
      <At k={k + "bub"} x={x - g.camX + 10} y={y - g.camY - 65} h={g.VH}><Text size={10} weight="bold" color="#8c1a2a" lines={1}>{T.bubble}</Text></At>,
    );
  } else if (done) {
    glyph(flash, "?", x - 3, y - 58, 2, "#f0c040");
    for (const [sx, sy] of [[-16, -30], [14, -38], [16, -18], [-14, -10]]) flash.r(x + sx, y + sy, 2, 2, "#fff2b0");
  }

  const body = !fB.empty
    ? <Swap k={k + "f"} a={fA.nodes(k + "a")} b={fB.nodes(k + "b")} period={moving ? 420 : 760} on={anim} />
    : <Swing k={k + "br"} prop="y" from={0} to={-1} period={1800} on={anim}>{fA.nodes(k + "a")}</Swing>;

  const inner = (
    <Layer key={k + "in"}>
      {marks.nodes(k + "m")}
      {body}
      {top.nodes(k + "t")}
      <Swing k={k + "fl"} prop="opacity" from={1} to={blocked ? 0 : 0.3} period={700} on={anim && (blocked || done)}>{flash.nodes(k + "x")}</Swing>
    </Layer>
  );
  if (!moving || !p.mv) return <Layer key={k}>{inner}</Layer>;
  // One leg a second: Coral glides it there while the next tick computes the next.
  const [dx, dy] = p.mv;
  const kk = k + "mv" + p.n;
  return (
    <Swing k={kk} prop="x" from={0} to={dx} period={2000} on>
      <Swing k={kk + "y"} prop="y" from={0} to={dy} period={2000} on>{inner}</Swing>
    </Swing>
  );
}

// ---------- the command panel ----------

interface View { cam: [number, number, number, number]; units: [number, number, string][] }

function minimap(units: [number, number, string][], cam: [number, number, number, number] | null) {
  const p = new Paint(MAP_W, MAP_H);
  const sx = MAP_W / WORLD_W, sy = MAP_H / 400;
  p.r(0, 0, MAP_W, MAP_H, "#3f6a2c");
  p.r(0, 0, MAP_W, 8, "#2a4a22");
  p.r(0, 236 * sy, MAP_W, 28 * sy, "#b8945e");
  p.r(0, 340 * sy, MAP_W, 32 * sy, "#3a6ea5");
  p.r(2660 * sx, 90 * sy, 300 * sx, 120 * sy, "#b8a04a");
  for (const b of BUILDINGS) p.r(b.x * sx, b.y * sy, Math.max(2, b.w * sx), Math.max(2, b.h * sy), b.id === "tower" ? "#8a6ad0" : "#d8c8a0");
  p.r(FIRE.x * sx - 1, FIRE.y * sy - 1, 3, 3, "#ff9a3a");
  for (const [x, y, s] of units) {
    const c = s === "needsYou" ? "#ff4050" : s === "working" ? "#7fe08a" : s === "done" ? "#f0c040" : "#f1e6c8";
    p.r(x * sx - 1.5, y * sy - 3, 3, 3, c);
  }
  if (cam) {
    const [cx, cy, cw, ch] = cam;
    const x0 = cx * sx, y0 = Math.max(0, cy * sy), w = cw * sx, h = Math.min(MAP_H, ch * sy);
    p.r(x0, y0, w, 1, "#ffffff"); p.r(x0, y0 + h - 1, w, 1, "#ffffff");
    p.r(x0, y0, 1, h, "#ffffff"); p.r(x0 + w - 1, y0, 1, h, "#ffffff");
  }
  return <Layer width={MAP_W} height={MAP_H} label="Map of Valbrume">{p.nodes("mm")}</Layer>;
}

export function panel(d: any, units: Unit[], sel: string | null, at: Record<string, { x: number; y: number }> | null, g: Geo | null, T: Words, anim: boolean) {
  let mapUnits: [number, number, string][];
  let cam: [number, number, number, number] | null = null;
  if (at && g) {
    mapUnits = units.map((u) => [at[u.id].x, at[u.id].y, u.status] as [number, number, string]);
    cam = [g.camX, g.camY, g.VW, g.VH];
  } else {
    const v = d.shared && (d.shared["wocc.view"] as View | undefined);
    mapUnits = v ? v.units : [];
    cam = v ? v.cam : null;
  }
  const u = sel ? units.find((x) => x.id === sel) || null : null;
  const H = (d.size && d.size.height) || 400;
  const portrait = new Paint(36, 54);
  if (u) drawHero(portrait, 0, 0, 3, u.hero, "stand");
  const state = u ? (u.kind === "terminal" ? T.guard : T.st[u.status]) : "";
  const stColor = u && u.status === "needsYou" ? "#ff6070" : u && u.status === "working" ? "#7fe08a" : u && u.status === "done" ? "#f0c040" : C.muted;

  return (
    <Stack key="panel" width={PANEL_W} height={H} padding={10} gap={6} fill="#1c1410" stroke="#8a6a24" strokeWidth={1} radius={3}>
      <Row grow height={16} gap={0} padding={0}><Text size={12} weight="bold" color={C.gold as any} lines={1}>{T.map}</Text><Spacer /></Row>
      {minimap(mapUnits, cam)}
      <Row grow height={22} gap={6} padding={0}>
        <Toggle label={T.animations} value={anim} onChange="anim" />
        <Spacer />
      </Row>
      <Shape width={MAP_W} height={1} fill="#5a4020" decorative />
      <Row grow height={16} gap={0} padding={0}><Text size={12} weight="bold" color={C.gold as any} lines={1}>{T.selected}</Text><Spacer /></Row>
      {u ? (
        <Row grow gap={8} padding={0} align="start">
          <Layer width={36} height={54} fill="#2b1c12" radius={2} label={u.hero.name}>{portrait.nodes("pt")}</Layer>
          <Stack grow gap={2} padding={0} align="start">
            <Text size={13} weight="bold" color={C.cream as any} lines={1}>{u.hero.name}</Text>
            <Text size={11} color={C.muted as any} lines={1}>{T.Cls[u.hero.cls]} · {T.race[u.hero.race]}</Text>
            <Text size={11} color={C.muted as any} lines={1}>{programOf(u.agent, u.kind)}</Text>
            <Text size={11} weight="semibold" color={stColor as any} lines={1}>{state}</Text>
          </Stack>
        </Row>
      ) : (
        <Row grow height={54} padding={0}><Text size={11} color={C.faint as any}>{T.noUnit}</Text><Spacer /></Row>
      )}
      {u && <Row grow padding={0}><Text size={11} color={C.cream as any} lines={2}>{u.title || T.noQuest}</Text><Spacer /></Row>}
      <Row grow gap={6} padding={0}>
        <Button label={T.go} onPress="go" payload={u ? { id: u.id, kind: u.kind } : null} disabled={!u} />
        <Button label={T.next} onPress="next" />
        <Spacer />
      </Row>
      <Spacer />
    </Stack>
  );
}

export function commandeView(d: any) {
  const T = words(langOf(d.props || {}, d.shared));
  const units = unitsOf(d);
  const sel = focusedId(d, units);
  return (
    <Stack key="village" pointer gap={0} padding={0} fill={C.night as any}>
      {panel(d, units, sel, null, null, T, animOn(d))}
    </Stack>
  );
}

// ---------- events ----------

export function placeEvent(name: string, payload: any, st: PlaceState, d: any): PlaceState | undefined {
  if (name === "tick") return tick(st, d);
  if (name === "anim") {
    const v = payload && payload.value === true;
    setShared("wocc.anim", v);
    localStorage.setItem("wocc.anim", v ? "1" : "0");
    return { ...st };
  }
  if (name === "go" && payload) {
    run(payload.kind === "terminal" ? "tab.focus" : "agent.focus", { tab: payload.id });
    return { ...st, follow: true };
  }
  if (name === "next") { run("agent.next"); return { ...st, follow: true }; }

  const role = d.props && d.props.role;
  const units = unitsOf(d);
  const at = positions(units, spotsOf(units), st);

  if (role === "commande") {
    if (name === "pointer" && payload.kind === "down") {
      const H = (d.size && d.size.height) || 400, W = (d.size && d.size.width) || PANEL_W;
      const mx = payload.x * W - MAP_X, my = payload.y * H - MAP_Y;
      if (mx >= 0 && mx <= MAP_W && my >= 0 && my <= MAP_H) {
        setShared("wocc.goto", { x: (mx / MAP_W) * WORLD_W, y: (my / MAP_H) * 400, n: Date.now() });
      }
    }
    return undefined;
  }

  const g = geo(d, st, units, at);
  if (name === "wheel") {
    const dx = payload.dx || 0, dy = payload.dy || 0;
    if (g.imm) return { ...st, follow: false, sel: focusedId(d, units), cam: g.camX - dx, camY: g.camY - dy };
    return { ...st, follow: false, sel: focusedId(d, units), cam: g.camX - (dx !== 0 ? dx : dy), camY: g.camY };
  }
  if (name !== "pointer") return undefined;
  const px = payload.x * g.W, py = payload.y * g.H;
  if (payload.kind === "down") {
    // the minimap
    const mx = px - MAP_X, my = py - MAP_Y;
    if (!g.imm && mx >= 0 && mx <= MAP_W && my >= 0 && my <= MAP_H) {
      return { ...st, follow: false, sel: focusedId(d, units), cam: (mx / MAP_W) * WORLD_W - g.VW / 2, drag: null };
    }
    if (px < g.PW) return undefined;
    const sx = px - g.PW, sy = py;
    // a chronicle line: focus that hero
    for (const t of chronTags(st.chron, g.VW)) {
      if (sx >= t.x && sx <= t.x + t.w && sy >= t.y && sy <= t.y + t.h) {
        const u = units.find((x) => x.id === t.c.id);
        if (u) { run(u.kind === "terminal" ? "tab.focus" : "agent.focus", { tab: u.id }); return { ...st, follow: true }; }
      }
    }
    const wx = sx + g.camX, wy = sy + g.camY;
    // a unit: front ones first
    const hit = units.slice().sort((a, b) => at[b.id].y - at[a.id].y)
      .find((u) => wx >= at[u.id].x - 13 && wx <= at[u.id].x + 13 && wy >= at[u.id].y - 40 && wy <= at[u.id].y + 2);
    if (hit) {
      run(hit.kind === "terminal" ? "tab.focus" : "agent.focus", { tab: hit.id });
      return { ...st, follow: true, drag: null };
    }
    // a double-click on the tower, the forge or the barracks recruits
    const b = buildingAt(wx, wy);
    const now = Date.now();
    if (b && b.recruit && st.last && st.last.b === b.id && now - st.last.t < 450) {
      const ws = d.ws as Coral.Workspace | null;
      const open = ws && ws.projects ? ws.projects.find((p) => p.open) : null;
      run("tab.new", open ? { project: open.id } : {});
      return { ...st, last: null, drag: null };
    }
    return { ...st, drag: { x: px, y: py, cx: g.camX, cy: g.camY }, last: b ? { b: b.id, t: now } : null };
  }
  if (payload.kind === "drag" && st.drag) {
    const cam = st.drag.cx - (px - st.drag.x);
    const camY = g.imm ? st.drag.cy - (py - st.drag.y) : 0;
    if (Math.abs(px - st.drag.x) < 3 && Math.abs(py - st.drag.y) < 3) return undefined;
    return { ...st, follow: false, sel: focusedId(d, units), cam, camY };
  }
  if ((payload.kind === "up" || payload.kind === "leave") && st.drag) return { ...st, drag: null };
  return undefined;
}

function tick(st: PlaceState, d: any): PlaceState | undefined {
  const units = unitsOf(d);
  const spots = spotsOf(units);
  const anim = animOn(d);
  const T = words(langOf(d.props || {}, d.shared));
  let s: PlaceState = st;
  let changed = false;
  const set = (patch: Partial<PlaceState>) => { s = { ...s, ...patch }; changed = true; };

  // the chronicle, kept across restarts
  if (s.chron == null) {
    let saved: Chron[] = [];
    try { saved = JSON.parse(localStorage.getItem("wocc.chronicle") || "[]"); } catch (e) { saved = []; }
    set({ chron: Array.isArray(saved) ? saved : [] });
  }
  const now: Record<string, St> = {};
  for (const u of units) now[u.id] = u.kind === "terminal" ? "idle" : u.status;
  if (s.prev) {
    const ev: Chron[] = [];
    for (const u of units) {
      const before = s.prev[u.id];
      if (before === undefined) ev.push({ id: u.id, txt: `[${placeLabel(T, u)}] ${describe(T, u)} ${T.ev.arrive}` });
      else if (before !== now[u.id]) ev.push({ id: u.id, txt: `[${placeLabel(T, u)}] ${describe(T, u)} ${T.ev[now[u.id]]}` });
    }
    for (const id of Object.keys(s.prev)) {
      if (now[id] === undefined) ev.push({ id, txt: `${T.ev.leave}: ${id}` });
    }
    if (ev.length) {
      const chron = (s.chron || []).concat(ev).slice(-20);
      localStorage.setItem("wocc.chronicle", JSON.stringify(chron));
      setShared("wocc.chronicle", chron);
      set({ chron });
    }
  }
  if (!s.prev || JSON.stringify(s.prev) !== JSON.stringify(now)) set({ prev: now });

  // walking: one straight leg a second
  const units2: Record<string, Walker> = {};
  let moved = false;
  for (const u of units) {
    const sp = spots[u.id];
    let w = s.units[u.id];
    if (!w || !anim) {
      units2[u.id] = { x: sp.x, y: sp.y, route: [], mv: null, n: 0 };
      if (!w || w.x !== sp.x || w.y !== sp.y || w.mv) moved = true;
      continue;
    }
    let x = w.x, y = w.y;
    if (w.mv) { x += w.mv[0]; y += w.mv[1]; }
    let route = w.route;
    const end = route.length ? route[route.length - 1] : [x, y];
    if (end[0] !== sp.x || end[1] !== sp.y) route = routeOf(x, y, sp.x, sp.y);
    while (route.length && route[0][0] === x && route[0][1] === y) route = route.slice(1);
    let mv: [number, number] | null = null;
    if (route.length) {
      const [tx, ty] = route[0];
      const dist = Math.hypot(tx - x, ty - y);
      const f = Math.min(1, SPEED / dist);
      mv = [Math.round((tx - x) * f), Math.round((ty - y) * f)];
      if (f === 1) mv = [tx - x, ty - y];
    }
    units2[u.id] = { x, y, route, mv, n: mv ? w.n + 1 : w.n };
    if (mv || w.mv) moved = true;
  }
  if (moved || Object.keys(s.units).length !== units.length) set({ units: units2 });

  // follow the focused hero; a new one brings the camera back
  const sel = focusedId(d, units);
  if (sel !== s.sel) set({ sel, follow: true });

  // a minimap click from the command panel
  const goto = d.shared && (d.shared["wocc.goto"] as { x: number; y: number; n: number } | undefined);
  if (goto && goto.n !== s.gotoN) {
    const imm = !!(d.props && d.props.immersion);
    const W = (d.size && d.size.width) || 1100, H = (d.size && d.size.height) || 400;
    const VW = imm ? W : W - PANEL_W;
    set({ gotoN: goto.n, follow: false, cam: goto.x - VW / 2, camY: imm ? goto.y - H / 2 : 0 });
  }

  // publish the camera and the units for the command panel
  const at = positions(units, spots, s);
  const g = geo(d, s, units, at);
  const view: View = { cam: [g.camX, g.camY, g.VW, g.VH], units: units.map((u) => [at[u.id].x, at[u.id].y, u.status]) };
  const pub = JSON.stringify(view);
  if (pub !== s.pub) { setShared("wocc.view", view); set({ pub }); }

  return changed ? s : undefined;
}
