// World of Codecraft: one mod, a role per block of the layout (props.role), and the pane header.
// Built from TypeScript sources into plain JavaScript, so Coral loads it without a transform.

import { placeView, commandeView, placeEvent, placeState, type PlaceState } from "./place.js";
import { tableauView, tableauEvent } from "./tableau.js";
import { frontonView, horlogeView, railView, headerView, frontonEvent } from "./fronton.js";

import { Stack, Row } from "coral/jsx";

export const every = "1s";

export const data = {
  ws: { subscribe: "workspace" },
  focus: { subscribe: "focus" },
};

type State = PlaceState & { minute: number };

export const state: State = { ...placeState, minute: -1 };

function roleOf(d: any): string {
  if (d.slot === "header") return "pane";
  const r = d.props && d.props.role;
  return typeof r === "string" ? r : "place";
}

export function onEvent(name: string, payload: any, st: State, d: any): State | undefined {
  const role = roleOf(d);
  if (name === "command") return frontonEvent(name, payload, st, d, role);
  switch (role) {
    case "place":
    case "commande": {
      const next = placeEvent(name, payload, st, d);
      return next ? { ...st, ...next } : undefined;
    }
    case "fronton":
    case "horloge":
      return frontonEvent(name, payload, st, d, role);
    case "tableau":
      return tableauEvent(name, payload, d);
  }
  return undefined;
}

// Draws several roles at once with sample data for `mods shot` ("A": bars and boards, "B": villages).
const DEV: string | null = null;

export function view(d: any) {
  if (DEV === "B") {
    return Stack({ gap: 4, padding: 0, children: [
      draw({ ...d, size: { width: 480, height: 300 }, props: { role: "place", demo: true, heure: 22, immersion: true } }),
      draw({ ...d, size: { width: 480, height: 300 }, props: { role: "place", demo: true, heure: 6, lang: "fr" }, state: { ...d.state, follow: false, sel: "demo-1", cam: 1500, chron: [{ id: "demo-2", txt: "[Forge] Ysdal, Humain artificier (Codex) part en quête" }, { id: "demo-3", txt: "[Tour des mages] Belric, Elfe mage (Claude Code) appelle à l'aide" }] } }),
    ] });
  }
  if (DEV === "A") {
    const pane = { tab: "claude-1", name: "Claude 1", line: "Opus · main", agent: "claudeCode", status: "working", title: "Search p95 under 200 ms", face: "terminal", switches: true, focused: true, side: "only", zoomed: false, compact: false, position: "top", changes: "+38 −12" };
    return Stack({ gap: 4, padding: 0, children: [
      draw({ ...d, size: { width: 480, height: 48 }, props: { role: "fronton", demo: true } }),
      draw({ ...d, size: { width: 340, height: 48 }, props: { role: "horloge", demo: true } }),
      draw({ ...d, slot: "header", size: { width: 480, height: 30 }, pane }),
      draw({ ...d, slot: "header", size: { width: 480, height: 30 }, pane: { ...pane, tab: "bench", agent: "shell", status: "idle", focused: false, switches: false, name: "Terminal", title: "bench --watch" } }),
      draw({ ...d, size: { width: 480, height: 14 }, props: { role: "rail", side: "top" } }),
      Row({ gap: 6, padding: 0, children: [
        Stack({ width: 262, height: 470, padding: 0, children: [draw({ ...d, size: { width: 262, height: 470 }, props: { role: "tableau", demo: true } })] }),
        Stack({ width: 212, height: 400, padding: 0, children: [draw({ ...d, size: { width: 236, height: 400 }, props: { role: "commande", demo: true } })] }),
      ] }),
    ] });
  }
  return draw(d);
}

function draw(d: any) {
  switch (roleOf(d)) {
    case "pane": return headerView(d);
    case "fronton": return frontonView(d);
    case "horloge": return horlogeView(d);
    case "tableau": return tableauView(d);
    case "commande": return commandeView(d);
    case "rail": return railView(d);
    default: return placeView(d, d.state);
  }
}
