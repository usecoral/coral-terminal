// Joins the workspace's tabs with the wall's remembered records into jobs, index cards and photos.

export type Mood = "working" | "done" | "needsYou" | "idle" | "unavailable";

export type Photo = {
  key: string;
  tab: string;
  project: string;
  projectName: string;
  card: string;
  cardName: string;
  title: string;
  agent: string;
  mood: Mood;
  role: string;
  address: string;
  ask: string | null;
  since: string | null;
  open: boolean;
  remembered: boolean;
};

export type Card = {
  key: string;
  name: string;
  project: string;
  firstTab: string | null;
  active: boolean;
  settled: boolean;
  photos: Photo[];
};

export type Job = {
  id: string;
  name: string;
  branch: string | null;
  open: boolean;
  cards: Card[];
  crew: number;
};

export type Rec = {
  id: string;
  project: string;
  projectName: string;
  card: string;
  cardName: string;
  title: string;
  agent: string;
  index: number;
  seen: number;
};

export type Board = { jobs: Job[]; requests: Photo[]; crew: number; order: string[] };

const ROLES = ["THE HACKER", "THE DRIVER", "THE INSIDE MAN", "THE FORGER", "THE MUSCLE", "THE NEW GUY"];
const PROGRAMS: Record<string, string> = {
  claudeCode: "claude",
  codex: "codex",
  copilot: "copilot",
  openCode: "opencode",
  shell: "shell",
};
export const MAX_RECORDS = 128;
const LOOSE = "loose";

export function roleFor(address: string): string {
  let h = 2166136261;
  for (let i = 0; i < address.length; i++) {
    h ^= address.charCodeAt(i);
    h = Math.imul(h, 16777619) >>> 0;
  }
  return ROLES[h % ROLES.length];
}

export function program(agent: string): string {
  return PROGRAMS[agent] || agent || "";
}

function addressOf(projectName: string, index: number): string {
  return `${projectName || "job"}#${index + 1}`;
}

function titleOf(tab: { title?: string; name?: string; agent?: string }, address: string): string {
  return (tab.title || "").trim() || (tab.name || "").trim() || program(tab.agent || "") || address;
}

export function readRecords(stored: string | null | undefined): Rec[] {
  if (!stored) return [];
  try {
    const list = JSON.parse(stored);
    return Array.isArray(list) ? list.filter((r) => r && typeof r.id === "string") : [];
  } catch {
    return [];
  }
}

// Records every agent tab seen now; keeps the newest MAX_RECORDS.
export function remember(records: Rec[], ws: Coral.Workspace | null, now: number): Rec[] {
  if (!ws) return records;
  const byId = new Map(records.map((r) => [r.id, r]));
  for (const p of ws.projects) {
    for (const t of p.tabs) {
      if (t.kind !== "agent") continue;
      const g = p.groups.find((x) => x.id === t.group);
      byId.set(t.id, {
        id: t.id,
        project: p.id,
        projectName: p.name,
        card: g ? g.id : LOOSE,
        cardName: g ? g.name : "Loose ends",
        title: titleOf(t, addressOf(p.name, t.index)),
        agent: t.agent,
        index: t.index,
        seen: now,
      });
    }
  }
  return [...byId.values()].sort((a, b) => b.seen - a.seen).slice(0, MAX_RECORDS);
}

export function sameRecords(a: Rec[], b: Rec[]): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    const x = a[i], y = b[i];
    if (x.id !== y.id || x.title !== y.title || x.card !== y.card || x.cardName !== y.cardName) return false;
  }
  return true;
}

export function build(ws: Coral.Workspace | null, records: Rec[], burned: string[]): Board {
  const jobs: Job[] = [];
  const requests: Photo[] = [];
  const live = new Set<string>();
  const burnedSet = new Set(burned);
  if (!ws) return { jobs, requests, crew: 0, order: [] };

  for (const p of ws.projects) {
    const cards = new Map<string, Card>();
    const cardFor = (id: string, name: string): Card => {
      let c = cards.get(id);
      if (!c) {
        c = { key: `${p.id}/${id}`, name, project: p.id, firstTab: null, active: false, settled: true, photos: [] };
        cards.set(id, c);
      }
      return c;
    };
    for (const g of p.groups) cardFor(g.id, g.name || "Untitled");
    for (const t of p.tabs) {
      const g = p.groups.find((x) => x.id === t.group);
      const card = cardFor(g ? g.id : LOOSE, g ? g.name || "Untitled" : "Loose ends");
      if (!card.firstTab) card.firstTab = t.id;
      if (t.open) card.active = true;
      if (t.kind !== "agent") continue; // Unreported shells stay in the van.
      live.add(t.id);
      const address = addressOf(p.name, t.index);
      const mood: Mood = t.status === "needsYou" ? "needsYou" : t.status === "working" ? "working" : t.status === "done" ? "done" : "idle";
      if (mood === "working" || mood === "needsYou") card.settled = false;
      const photo: Photo = {
        key: t.id,
        tab: t.id,
        project: p.id,
        projectName: p.name,
        card: card.key,
        cardName: card.name,
        title: titleOf(t, address),
        agent: t.agent,
        mood,
        role: roleFor(t.id),
        address,
        ask: t.ask ? t.ask.kind : null,
        since: t.ask ? t.ask.since : null,
        open: t.open,
        remembered: false,
      };
      card.photos.push(photo);
      if (mood === "needsYou") requests.push(photo);
    }
    // Remembered agents of this job that are no longer reported: missing, never called an exit.
    for (const r of records) {
      if (r.project !== p.id || live.has(r.id) || burnedSet.has(r.id)) continue;
      const card = cardFor(r.card, r.cardName);
      card.photos.push({
        key: r.id,
        tab: r.id,
        project: p.id,
        projectName: p.name,
        card: card.key,
        cardName: card.name,
        title: r.title,
        agent: r.agent,
        mood: "unavailable",
        role: roleFor(r.id),
        address: addressOf(p.name, r.index),
        ask: null,
        since: null,
        open: false,
        remembered: true,
      });
    }
    const list = [...cards.values()].filter((c) => c.photos.length > 0 || c.firstTab !== null || p.groups.length > 0);
    const crew = list.reduce((n, c) => n + c.photos.filter((x) => !x.remembered).length, 0);
    if (list.length === 0) continue;
    jobs.push({ id: p.id, name: p.name || "Unnamed job", branch: p.branch || null, open: p.open, cards: list, crew });
  }
  const crew = jobs.reduce((n, j) => n + j.crew, 0);
  const rest: string[] = [];
  for (const j of jobs) for (const c of j.cards) for (const ph of c.photos) if (!ph.remembered && ph.mood !== "needsYou") rest.push(ph.tab);
  return { jobs, requests, crew, order: [...requests.map((r) => r.tab), ...rest] };
}

export function age(since: string | null, now: number | null): string | null {
  if (!since || !now) return null;
  const t = Date.parse(since);
  if (!isFinite(t)) return null;
  const s = Math.max(0, Math.round((now - t) / 1000));
  if (s < 60) return `${s}s`;
  if (s < 3600) return `${Math.floor(s / 60)}m`;
  if (s < 86400) return `${Math.floor(s / 3600)}h`;
  return `${Math.floor(s / 86400)}d`;
}

export const ASK_WORDS: Record<string, string> = {
  perm: "PERMISSION",
  q: "QUESTION",
  plan: "PLAN",
  form: "FORM",
  net: "NETWORK",
  secret: "SECRET",
};

export function identity(p: Photo): string {
  return `${p.title} · ${p.role} · ${p.projectName} / ${p.cardName} · ${p.address} · ${program(p.agent)}`.slice(0, 200);
}
