// The Crew Board: one mod in three roles, by its block's props.role: "topbar", "wall" and "header"
// (the van's rail as a block, or each pane's tape when Coral draws it as a pane header).
import { run, setShared } from "coral/host";
import { build, readRecords, remember, sameRecords } from "./lib/model.js";
import type { Board } from "./lib/model.js";
import { hit, plan } from "./lib/geometry.js";
import type { View } from "./lib/geometry.js";
import { Wall } from "./lib/wall.js";
import { TopBar, Rail, Tape } from "./lib/bars.js";

type State = { page: number; desk: number; list: number; expanded: Record<string, boolean>; folded: boolean | null; wheel: number; now: number | null; savedAt: number };

export const state: State = { page: 0, desk: 0, list: 0, expanded: {}, folded: null, wheel: 0, now: null, savedAt: 0 };
export const every = "5s";
export const data = { ws: { subscribe: "workspace" }, focus: { subscribe: "focus" } };

type Data = Coral.ViewData<State> & {
  ws?: Coral.Workspace | null;
  focus?: Coral.Focus | null;
  size?: Coral.Size;
};

function roleOf(d: { slot: string; props: Record<string, unknown> }): string {
  if (d.slot === "header") return "tape";
  const r = d.props && d.props.role;
  return typeof r === "string" ? r : "wall";
}

// Without the workspace (not yet granted, or not yet arrived), the open project's own agents make one job.
function workspaceOf(d: Data): Coral.Workspace | null {
  if (d.ws && d.ws.projects && d.ws.projects.length > 0) return d.ws;
  if (!d.agents || d.agents.length === 0) return d.ws ?? null;
  const id = d.project.name || "this-project";
  const tabs: Coral.Tab[] = d.agents.map((a, i) => ({
    id: a.id, project: id, group: null, index: i, kind: a.agent === "shell" ? "terminal" : "agent", agent: a.agent, name: a.name,
    title: a.title, model: null, status: a.status, since: null, pinned: false, branch: a.branch, worktree: null, folder: null,
    open: d.focus?.tab === a.id, pair: null, ask: null, servers: [], handedOffTo: null, continuedFrom: null,
  }));
  const project: Coral.Project = {
    id, name: d.project.name || "This project", path: "", color: "#7a999d", pinned: false, home: false, open: true,
    status: null, needsYou: 0, branch: null, groups: [], tabs,
  };
  return { seq: 0, projects: [project], truncated: false };
}

function boardOf(d: Data): Board {
  const records = readRecords(localStorage.getItem("seen"));
  return build(workspaceOf(d), records, []);
}

function isStill(d: Data): boolean {
  const s = d.shared && d.shared.still;
  if (typeof s === "boolean") return s;
  return localStorage.getItem("still") === "1";
}

// Motion runs only while the window is active and Still is off.
function motionOf(d: Data): boolean {
  return !isStill(d) && !(d.focus && d.focus.window && d.focus.window.active === false);
}

function planOf(d: Data, s: State, board: Board) {
  // Before Coral reports the block's size: three fifths of the window under the bar, or a pane's room.
  const win = d.focus?.window;
  const inWindow = d.slot === "window" && win && win.width > 0;
  const W = d.size?.width || (inWindow ? Math.round(win.width * 0.6) : 480);
  const H = d.size?.height || (inWindow ? win.height - 58 : 640);
  const windowW = win?.width || 0;
  const folded = s.folded ?? localStorage.getItem("folded") === "1";
  const v: View = { page: s.page, desk: s.desk, list: s.list, expanded: s.expanded, folded, narrow: false };
  return plan(board, W, H, windowW, v);
}

export function view(d: Data) {
  const role = roleOf(d);
  const board = boardOf(d);
  if (role === "topbar") return <TopBar board={board} still={isStill(d)} motion={motionOf(d)} />;
  if (role === "tape" && d.pane) return <Tape pane={d.pane} />;
  if (role === "tape" || role === "header" || role === "rail") {
    let name = "";
    for (const p of d.ws?.projects ?? []) for (const t of p.tabs) if (t.open && p.open) name = `${p.name} › ${t.title || t.name}`;
    return <Rail name={name} />;
  }
  const p = planOf(d, d.state, board);
  return <Wall plan={p} board={board} look={{ motion: motionOf(d), now: d.state.now }} />;
}

function focusAgent(board: Board, tab: string) {
  if (board.order.length > 0) run("agents.order", { tabs: board.order });
  run("agent.focus", { tab });
}

export function onEvent(name: string, payload: any, s: State, d: Data): State | undefined {
  const role = roleOf(d);
  if (name === "tick") {
    const at = typeof payload?.at === "string" ? Date.parse(payload.at) : typeof payload?.at === "number" ? payload.at : NaN;
    const now = isFinite(at) ? at : s.now;
    if (role === "topbar") {
      if (typeof d.shared?.still !== "boolean") setShared("still", localStorage.getItem("still") === "1");
      return undefined;
    }
    if (role !== "wall") return undefined;
    const before = readRecords(localStorage.getItem("seen"));
    const after = remember(before, workspaceOf(d), now ?? 0);
    // Save on a change, and once a minute so the oldest-seen record is the one evicted.
    const stale = now !== null && now - s.savedAt > 60000;
    if (!sameRecords(before, after) || stale) {
      localStorage.setItem("seen", JSON.stringify(after));
      return { ...s, now, savedAt: now ?? s.savedAt };
    }
    return { ...s, now };
  }
  if (name === "still") {
    const v = payload?.value === true;
    localStorage.setItem("still", v ? "1" : "0");
    setShared("still", v);
    return undefined;
  }
  if (role !== "wall") return undefined;
  const board = boardOf(d);
  const p = planOf(d, s, board);
  switch (name) {
    case "pointer": {
      if (payload?.kind !== "down") return undefined;
      const h = hit(p, payload.x * p.W, payload.y * p.H);
      if (!h) return undefined;
      if (h.kind === "photo" || h.kind === "request") {
        if (!h.photo.remembered) focusAgent(board, h.photo.tab);
        return undefined;
      }
      if (h.kind === "card") {
        if (h.card.firstTab) run("tab.focus", { tab: h.card.firstTab });
        else run("project.switch", { project: h.card.project });
        return undefined;
      }
      if (h.kind === "job") {
        run("project.switch", { project: h.job.id });
        return undefined;
      }
      if (h.kind === "more") return { ...s, expanded: { ...s.expanded, [h.card.key]: !h.expanded } };
      return undefined;
    }
    case "wheel": {
      const acc = s.wheel + (payload?.dy || 0);
      if (Math.abs(acc) < 40) return { ...s, wheel: acc };
      const step = acc > 0 ? -1 : 1; // dy > 0 is up.
      const onDesk = (payload?.y || 0) >= p.deskTop;
      if (onDesk) return { ...s, wheel: 0, desk: Math.max(0, Math.min(p.deskTotalRows - p.deskRows, p.deskOffset + step)) };
      if (p.compact) return { ...s, wheel: 0, list: Math.max(0, Math.min(p.rosterTotal - 1, p.rosterOffset + step * 3)) };
      return { ...s, wheel: 0, page: Math.max(0, Math.min(p.pages - 1, p.page + step)) };
    }
    case "pagePrev":
      return p.compact ? { ...s, list: Math.max(0, p.rosterOffset - p.roster.length) } : { ...s, page: Math.max(0, p.page - 1) };
    case "pageNext":
      return p.compact ? { ...s, list: p.rosterOffset + p.roster.length } : { ...s, page: Math.min(p.pages - 1, p.page + 1) };
    case "deskUp":
      return { ...s, desk: Math.max(0, p.deskOffset - 1) };
    case "deskDown":
      return { ...s, desk: p.deskOffset + 1 };
    case "fold": {
      const folded = !(s.folded ?? localStorage.getItem("folded") === "1");
      localStorage.setItem("folded", folded ? "1" : "0");
      run("layout.resize", folded ? { id: "wall", px: 340 } : { id: "wall", weight: 3 });
      return { ...s, folded };
    }
    case "burn": {
      const records = readRecords(localStorage.getItem("seen")).filter((r) => r.id !== payload);
      localStorage.setItem("seen", JSON.stringify(records));
      return { ...s };
    }
  }
  return undefined;
}
