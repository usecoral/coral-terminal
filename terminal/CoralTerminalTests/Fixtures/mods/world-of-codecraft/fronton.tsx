// The top bar (crest, plaques, the scroll; then the alert, the sky, the hour and the mode switch),
// the gilded rails around the terminal, and each pane's oak header.

import { Row, Stack, Layer, Text, Spacer, Button, Gradient, Shape } from "coral/jsx";
import { run } from "coral/host";
import { Paint } from "./paint.js";
import { drawHero } from "./sprites.js";
import { C, words, langOf, unitsOf, heroOf, hourIndex, nightAt, clock, programOf, type Words, type St } from "./kit.js";

function crest() {
  const p = new Paint(30, 36);
  const R = (x: number, y: number, w: number, h: number, c: string) => p.r(x * 2, y * 2, w * 2, h * 2, c);
  R(1, 1, 13, 10, C.gold); R(2, 11, 11, 3, C.gold); R(4, 14, 7, 2, C.gold); R(6, 16, 3, 1, C.gold);
  R(2, 2, 11, 9, "#8c2a2a"); R(3, 11, 9, 2, "#8c2a2a"); R(5, 13, 5, 2, "#8c2a2a");
  R(7, 3, 1, 10, C.goldHi); R(4, 6, 7, 1, C.goldHi); R(6, 2, 3, 2, "#b58cff");
  return <Layer width={30} height={36} label="crest">{p.nodes("cr")}</Layer>;
}

function helmet() {
  const p = new Paint(18, 18);
  p.r(3, 2, 12, 10, "#c9d1d9"); p.r(3, 2, 12, 2, "#e9eef2"); p.r(8, 8, 2, 6, "#c9d1d9"); p.r(3, 8, 4, 2, "#1a1411"); p.r(11, 8, 4, 2, "#1a1411");
  p.r(7, 0, 4, 2, "#b3263e");
  return <Layer width={18} height={18} label="heroes">{p.nodes("hm")}</Layer>;
}

function plaque(icon: any, value: string, caption: string, k: string) {
  return (
    <Row key={k} height={36} gap={6} padding={{ x: 8 }} fill={C.plank as any} stroke={C.goldLo as any} strokeWidth={1} radius={3}>
      {icon}
      <Stack gap={0} padding={0} align="start">
        <Text size={13} weight="bold" color={C.goldHi as any} lines={1}>{value}</Text>
        <Text size={9} color={C.muted as any} lines={1}>{caption}</Text>
      </Stack>
    </Row>
  );
}

function beam(W: number, H: number, children: any) {
  return (
    <Layer key="beam" width={W} height={H}>
      <Gradient width={W} height={H} colors={["#4a3220", "#2b1c12", "#1e130c"] as any} decorative />
      <Stack grow height={H} gap={0} padding={0}>
        <Spacer />
        <Shape width={W} height={2} fill={C.goldLo as any} decorative />
      </Stack>
      {children}
    </Layer>
  );
}

export function frontonView(d: any) {
  const T = words(langOf(d.props || {}, d.shared));
  const W = (d.size && d.size.width) || 900, H = (d.size && d.size.height) || 48;
  const units = unitsOf(d);
  const heroes = units.filter((u) => u.kind !== "terminal");
  const atWork = heroes.filter((u) => u.status === "working").length;
  let district = "", quest = "";
  const ws = d.ws as Coral.Workspace | null;
  if (d.props && d.props.demo) { district = "I · citadel"; quest = T.demoQuest; }
  else if (ws && ws.projects) {
    const i = ws.projects.findIndex((p) => p.open);
    if (i >= 0) {
      const p = ws.projects[i];
      district = p.name;
      const t = p.tabs.find((x) => x.open);
      if (t) quest = t.title || t.name;
    }
  } else district = (d.project && d.project.name) || "";

  return beam(W, H,
    <Row key="fr" grow height={H} gap={10} padding={{ leading: 84, trailing: 10 }}>
      {crest()}
      <Stack gap={0} padding={0} align="start">
        <Text size={15} weight="bold" color={C.gold as any} lines={1}>WORLD OF CODECRAFT</Text>
        <Text size={10} color={C.muted as any} lines={1}>{T.village}</Text>
      </Stack>
      {plaque(helmet(), `${atWork}/${heroes.length}`, T.heroes, "heroes")}
      <Spacer />
      {district ? (
        <Row height={30} gap={6} padding={{ x: 14 }} fill={C.parch as any} stroke={C.parchLo as any} strokeWidth={2} radius={6}>
          <Text size={12} weight="bold" color={C.ink as any} lines={1}>{district}</Text>
          {quest ? <Text size={11} color={"#5a4030" as any} lines={1}>{"· " + quest}</Text> : null}
        </Row>
      ) : null}
      <Spacer />
    </Row>,
  );
}

function sky(night: boolean) {
  const p = new Paint(20, 20);
  if (night) { p.r(6, 3, 8, 14, "#e9e2c8"); p.r(10, 3, 6, 12, "#2b1c12"); p.r(9, 5, 2, 2, "#c9c0a0"); }
  else {
    p.r(6, 6, 8, 8, "#f3c94a"); p.r(8, 4, 4, 12, "#f3c94a"); p.r(4, 8, 12, 4, "#f3c94a");
    p.r(9, 0, 2, 3, "#f3d98a"); p.r(9, 17, 2, 3, "#f3d98a"); p.r(0, 9, 3, 2, "#f3d98a"); p.r(17, 9, 3, 2, "#f3d98a");
  }
  return <Layer width={20} height={20} label={night ? "moon" : "sun"}>{p.nodes("sky")}</Layer>;
}

export function horlogeView(d: any) {
  const T = words(langOf(d.props || {}, d.shared));
  const W = (d.size && d.size.width) || 330, H = (d.size && d.size.height) || 48;
  const units = unitsOf(d);
  const waiting = units.find((u) => u.status === "needsYou" && u.kind !== "terminal");
  const now = new Date();
  const h = d.props && typeof d.props.heure === "number" ? (d.props.heure as number) : now.getHours();
  const mode = d.stored && d.stored["wocc.mode"] === "immersion" ? "immersion" : "workshop";
  return beam(W, H,
    <Row key="hr" grow height={H} gap={10} padding={{ x: 10 }}>
      <Spacer />
      {waiting ? <Button label={T.waits(waiting.hero.name)} style="destructive" onPress="alert" payload={waiting.id} tooltip={waiting.title} /> : null}
      {sky(nightAt(h) === 1)}
      <Stack gap={0} padding={0} align="end">
        <Text size={12} weight="bold" color={C.gold as any} lines={1}>{T.hours[hourIndex(h)]}</Text>
        <Text size={11} font="mono" color={C.muted as any} lines={1}>{d.props && d.props.heure != null ? `${String(h).padStart(2, "0")}:00` : clock(now)}</Text>
      </Stack>
      <Button label={mode === "immersion" ? T.workshop : T.immersion} onPress="mode" />
    </Row>,
  );
}

const IMMERSE = [
  { action: "layout.hide", args: { id: "place" } },
  { action: "layout.show", args: { id: "place-immersion" } },
  { action: "layout.show", args: { id: "commande" } },
  { action: "layout.resize", args: { id: "arene", px: 400 } },
];
const WORKSHOP = [
  { action: "layout.show", args: { id: "place" } },
  { action: "layout.hide", args: { id: "place-immersion" } },
  { action: "layout.hide", args: { id: "commande" } },
  { action: "layout.resize", args: { id: "arene", weight: 1 } },
];

/** The top bar's events, and the mod's key commands (the right half of the bar runs them, once). */
export function frontonEvent(name: string, payload: any, st: any, d: any, role: string) {
  if (name === "tick") {
    const m = new Date().getMinutes();
    return m !== st.minute ? { ...st, minute: m } : undefined;
  }
  if (name === "alert" && payload) { run("agent.focus", { tab: payload }); return undefined; }
  const cmd = name === "command" && payload ? payload.name : name === "mode" ? "immersive" : null;
  if (!cmd || role !== "horloge") return undefined;
  if (cmd === "immersive") {
    const imm = localStorage.getItem("wocc.mode") === "immersion";
    for (const a of imm ? WORKSHOP : IMMERSE) run(a.action, a.args);
    localStorage.setItem("wocc.mode", imm ? "workshop" : "immersion");
    return { ...st };
  }
  if (cmd === "village") {
    const imm = localStorage.getItem("wocc.mode") === "immersion";
    run("layout.toggle", { id: imm ? "place-immersion" : "place" });
  }
  if (cmd === "districts") run("layout.toggle", { id: "gauche" });
  return undefined;
}

// ---------- the rails ----------

export function railView(d: any) {
  const side = (d.props && d.props.side) || "top";
  const W = (d.size && d.size.width) || 14, H = (d.size && d.size.height) || 14;
  const across = side === "left" || side === "right";
  const cols = ["#6b4a14", "#f3d27a", "#d9b25a", "#a07a28", "#4a3210"];
  return (
    <Layer key="rail" width={W} height={H}>
      <Gradient width={W} height={H} colors={(side === "bottom" || side === "right" ? cols.slice().reverse() : cols) as any} direction={across ? "right" : "down"} decorative />
    </Layer>
  );
}

// ---------- each pane's header ----------

export function headerView(d: any) {
  const T = words(langOf(d.props || {}, d.shared));
  const pane = d.pane as Coral.Pane | undefined;
  const W = (d.size && d.size.width) || 600;
  if (!pane) return <Row key="hd" grow height={30} fill={C.plank as any}><Spacer /></Row>;
  const kind = pane.agent && pane.agent !== "shell" && pane.agent !== "" ? "agent" : "terminal";
  const hero = heroOf(pane.tab, pane.agent, kind);
  const p = new Paint(22, 22);
  drawHero(p, -1, 3, 2, hero, "stand");
  const st = (pane.status || "idle") as St;
  const gem = kind === "terminal" ? "#8d99a6" : st === "needsYou" ? "#ff4050" : st === "working" ? "#7fe08a" : st === "done" ? "#f0c040" : "#c9b07a";
  const label = kind === "terminal" ? T.guard : T.st[st];
  const rivet = (k: string) => <Shape key={k} kind="circle" width={5} height={5} fill={C.ironHi as any} stroke={"#2a1a10" as any} strokeWidth={1} decorative />;
  return (
    <Layer key="hd" width={W} height={30}>
      <Gradient width={W} height={30} colors={(pane.focused ? ["#5a3e24", "#3a2716"] : ["#3f2b19", "#2b1c12"]) as any} decorative />
      <Row grow height={30} gap={7} padding={{ x: 6 }}>
        {rivet("r1")}
        <Layer width={22} height={22} fill="#1a1411" radius={2} label={hero.name}>{p.nodes("hp")}</Layer>
        <Text size={12} weight="bold" color={(pane.focused ? C.goldHi : C.cream) as any} lines={1}>{`${hero.name}, ${T.race[hero.race]} ${T.cls[hero.cls]}`}</Text>
        {!pane.compact && <Text size={10} color={C.muted as any} lines={1}>{programOf(pane.agent, kind)}</Text>}
        <Shape kind="circle" width={8} height={8} fill={gem as any} stroke={"#1a1411" as any} strokeWidth={1} decorative />
        {!pane.compact && <Text size={10} color={gem as any} lines={1}>{label}</Text>}
        {!pane.compact && <Text size={10} color={C.faint as any} lines={1}>{[pane.title || pane.name, pane.line].filter(Boolean).join(" · ")}</Text>}
        <Spacer />
        {pane.changes ? <Text size={10} font="mono" color={C.muted as any} lines={1}>{pane.changes}</Text> : null}
        {pane.switches ? <Button label={pane.face === "chat" ? "Terminal" : "Chat"} tooltip={T.tip.face} action={{ action: "agent.face" }} /> : null}
        <Button label="◫" tooltip={T.tip.split} action={{ action: "split.new" }} />
        <Button label="⤢" tooltip={T.tip.zoom} action={{ action: "split.zoom" }} />
        <Button label="✕" tooltip={T.tip.close} action={{ action: "tab.close" }} />
        {rivet("r2")}
      </Row>
    </Layer>
  );
}
