// Palette, hero identity, hours and words shared by every role.

export const C = {
  night: "#120c0e",
  oak: "#1a1411",
  oakMid: "#2b1c12",
  plank: "#3a2716",
  plankHi: "#4d3520",
  iron: "#4a4038",
  ironHi: "#6d6258",
  gold: "#d9b25a",
  goldHi: "#f3d98a",
  goldLo: "#8a6a24",
  ruby: "#b3263e",
  parch: "#e9d8b0",
  parchLo: "#c9b07a",
  ink: "#2a1a10",
  cream: "#f1e6c8",
  muted: "#b9a582",
  faint: "#8a785c",
  green: "#5ec46a",
};

export type Cls = "mage" | "artificer" | "priest" | "ranger" | "rogue" | "warrior";
export type Race = "elf" | "orc" | "human" | "undead" | "dwarf";
export type St = "needsYou" | "working" | "done" | "idle";

export const RACES: Race[] = ["elf", "orc", "human", "undead", "dwarf"];

export function hash(s: string): number {
  let h = 2166136261;
  for (let i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return h >>> 0;
}

export function classOf(agent: string | null | undefined, kind?: string): Cls {
  const a = (agent || "").toLowerCase();
  if (kind === "terminal" || a === "shell" || a === "") return "warrior";
  if (a.startsWith("claude")) return "mage";
  if (a.startsWith("codex")) return "artificer";
  if (a.startsWith("gemini")) return "priest";
  if (a.startsWith("opencode") || a === "pi" || a === "amp" || a.startsWith("cursor")) return "ranger";
  return "rogue";
}

export function programOf(agent: string | null | undefined, kind?: string): string {
  const a = (agent || "").toLowerCase();
  if (kind === "terminal" || a === "shell" || a === "") return "shell";
  if (a.startsWith("claude")) return "Claude Code";
  if (a.startsWith("codex")) return "Codex";
  if (a.startsWith("gemini")) return "Gemini";
  if (a.startsWith("opencode")) return "OpenCode";
  if (a.startsWith("copilot")) return "Copilot";
  return agent || "?";
}

const NA = ["Grom", "Ael", "Thra", "Mor", "Bel", "Kael", "Ys", "Dor", "Fen", "Ul", "Sar", "Vor", "Ili", "Bran", "Hes", "Oda", "Tor", "Wyn"];
const NB = ["dal", "wen", "gar", "ric", "is", "eth", "ok", "ira", "an", "mund", "ys", "ora", "ith", "ulf", "enna", "rak"];

export interface Hero { name: string; race: Race; cls: Cls }

/** Name and race from the terminal's address; class from its program. */
export function heroOf(id: string, agent: string | null | undefined, kind?: string): Hero {
  const h = hash(id || "?");
  return {
    name: NA[h % NA.length] + NB[(h >>> 8) % NB.length],
    race: RACES[(h >>> 16) % RACES.length],
    cls: classOf(agent, kind),
  };
}

export function roman(n: number): string {
  const t: [number, string][] = [[10, "X"], [9, "IX"], [5, "V"], [4, "IV"], [1, "I"]];
  let s = "";
  for (const [v, r] of t) while (n >= v) { s += r; n -= v; }
  return s || "0";
}

/** 1 at night, 0.55 at dawn and dusk, 0 by day. */
export function nightAt(h: number): number {
  if (h >= 21 || h < 5) return 1;
  if (h < 7 || h >= 18) return 0.55;
  return 0;
}

export function hourIndex(h: number): number {
  if (h < 5) return 0; // Matins
  if (h < 8) return 1; // Lauds
  if (h < 11) return 2; // Terce
  if (h < 14) return 3; // Sext
  if (h < 17) return 4; // None
  if (h < 20) return 5; // Vespers
  return 6; // Compline
}

export function clock(d: Date): string {
  return String(d.getHours()).padStart(2, "0") + ":" + String(d.getMinutes()).padStart(2, "0");
}

// ---------- words ----------

export type Lang = "en" | "fr";

const EN = {
  village: "village of Valbrume",
  heroes: "Heroes",
  districts: "Districts",
  sessions: (n: number) => `${n} session${n === 1 ? "" : "s"}`,
  heroesN: (n: number) => `${n} hero${n === 1 ? "" : "es"}`,
  onQuest: "on a quest",
  resting: "resting",
  needHelp: "need help",
  toTurnIn: "to turn in",
  newQuest: "+ Quest",
  newDistrict: "+ District",
  map: "Map of Valbrume",
  selected: "Selected unit",
  go: "Go",
  next: "Next",
  animations: "Animations",
  noUnit: "No hero selected",
  noQuest: "no quest",
  waits: (n: string) => `${n} waits`,
  immersion: "Immersion",
  workshop: "Workshop",
  hours: ["Matins", "Lauds", "Terce", "Sext", "None", "Vespers", "Compline"],
  cls: { mage: "mage", artificer: "artificer", priest: "priest", ranger: "ranger", rogue: "rogue", warrior: "warrior" } as Record<Cls, string>,
  Cls: { mage: "Mage", artificer: "Artificer", priest: "Priest", ranger: "Ranger", rogue: "Rogue", warrior: "Warrior" } as Record<Cls, string>,
  race: { elf: "Elf", orc: "Orc", human: "Human", undead: "Undead", dwarf: "Dwarf" } as Record<Race, string>,
  st: { working: "on a quest", idle: "resting", needsYou: "needs help", done: "quest done" } as Record<St, string>,
  guard: "on guard",
  place: { mage: "Mage Tower", artificer: "Forge Workshop", priest: "Temple of Dawn", ranger: "Barn", rogue: "Market", warrior: "Barracks", fire: "Campfire" } as Record<string, string>,
  ev: {
    arrive: "arrives in Valbrume",
    leave: "leaves Valbrume",
    working: "sets out on a quest",
    idle: "rests by the campfire",
    needsYou: "calls for help",
    done: "comes back to turn in a quest",
  } as Record<string, string>,
  bubble: "Help!",
  tip: { split: "Split right", zoom: "Zoom", close: "Close", face: "Chat or terminal" },
  demoQuest: "Slay the flaky test",
};

const FR: typeof EN = {
  village: "village de Valbrume",
  heroes: "Héros",
  districts: "Quartiers",
  sessions: (n: number) => `${n} session${n > 1 ? "s" : ""}`,
  heroesN: (n: number) => `${n} héros`,
  onQuest: "en quête",
  resting: "au repos",
  needHelp: "à l'aide",
  toTurnIn: "à rendre",
  newQuest: "+ Quête",
  newDistrict: "+ Quartier",
  map: "Carte de Valbrume",
  selected: "Unité choisie",
  go: "Aller",
  next: "Suivant",
  animations: "Animations",
  noUnit: "Aucun héros choisi",
  noQuest: "aucune quête",
  waits: (n: string) => `${n} attend`,
  immersion: "Immersion",
  workshop: "Atelier",
  hours: ["Matines", "Laudes", "Tierce", "Sexte", "None", "Vêpres", "Complies"],
  cls: { mage: "mage", artificer: "artificier", priest: "prêtre", ranger: "rôdeur", rogue: "voleur", warrior: "guerrier" },
  Cls: { mage: "Mage", artificer: "Artificier", priest: "Prêtre", ranger: "Rôdeur", rogue: "Voleur", warrior: "Guerrier" },
  race: { elf: "Elfe", orc: "Orque", human: "Humain", undead: "Mort-vivant", dwarf: "Nain" },
  st: { working: "en quête", idle: "au repos", needsYou: "à l'aide", done: "quête finie" },
  guard: "de garde",
  place: { mage: "Tour des mages", artificer: "Forge", priest: "Temple de l'Aube", ranger: "Grange", rogue: "Marché", warrior: "Caserne", fire: "Feu de camp" },
  ev: {
    arrive: "arrive à Valbrume",
    leave: "quitte Valbrume",
    working: "part en quête",
    idle: "se repose au feu de camp",
    needsYou: "appelle à l'aide",
    done: "revient rendre une quête",
  },
  bubble: "À l'aide !",
  tip: { split: "Diviser à droite", zoom: "Zoom", close: "Fermer", face: "Chat ou terminal" },
  demoQuest: "Terrasser le test instable",
};

export type Words = typeof EN;

/** props.lang forces it; else the language the copies share; else English. */
export function langOf(props: Record<string, unknown>, shared?: Record<string, unknown>): Lang {
  const p = props && props.lang;
  if (p === "fr" || p === "en") return p;
  const s = shared && shared["wocc.lang"];
  if (s === "fr" || s === "en") return s;
  return "en";
}

export function words(lang: Lang): Words {
  return lang === "fr" ? FR : EN;
}

// ---------- heroes from Coral's data ----------

export interface Unit {
  id: string;
  name: string; // the tab's own name
  agent: string;
  kind: "agent" | "terminal";
  status: St;
  title: string;
  project: string;
  projectName: string;
  hero: Hero;
}

/** Every hero of every district, from the workspace when there is one, else this project's agents. */
export function unitsOf(d: any): Unit[] {
  if (d.props && d.props.demo) return demoUnits();
  const out: Unit[] = [];
  const ws = d.ws as Coral.Workspace | null | undefined;
  if (ws && Array.isArray(ws.projects) && ws.projects.length) {
    for (const p of ws.projects) {
      for (const t of p.tabs || []) {
        const kind = t.kind === "terminal" ? "terminal" : "agent";
        out.push({
          id: t.id,
          name: t.name,
          agent: t.agent,
          kind,
          status: (t.status || "idle") as St,
          title: t.title || "",
          project: p.id,
          projectName: p.name,
          hero: heroOf(t.id, t.agent, kind),
        });
      }
    }
    return out;
  }
  for (const a of (d.agents || []) as Coral.Agent[]) {
    const kind = a.agent === "shell" ? "terminal" : "agent";
    out.push({
      id: a.id, name: a.name, agent: a.agent, kind, status: a.status, title: a.title || "",
      project: "", projectName: d.project ? d.project.name : "", hero: heroOf(a.id, a.agent, kind),
    });
  }
  return out;
}

export function focusedId(d: any, units: Unit[]): string | null {
  if (d.props && d.props.demo) return units[0] ? units[0].id : null;
  const f = d.focus as Coral.Focus | null | undefined;
  const id = (f && (f.agent || f.tab)) || null;
  if (id && units.some((u) => u.id === id)) return id;
  return null;
}

export function demoUnits(): Unit[] {
  const mk = (id: string, agent: string, status: St, title: string, kind: "agent" | "terminal" = "agent"): Unit => ({
    id, name: id, agent, kind, status, title, project: "demo", projectName: "Valbrume", hero: heroOf(id, agent, kind),
  });
  return [
    mk("demo-1", "claudeCode", "working", "Refactor the spell book"),
    mk("demo-2", "codex", "working", "Forge the API client"),
    mk("demo-3", "claudeCode", "needsYou", "Review the migration"),
    mk("demo-4", "openCode", "done", "Tend the test fields"),
    mk("demo-5", "gemini", "idle", ""),
    mk("demo-6", "copilot", "working", "Trade in dependencies"),
    mk("demo-7", "shell", "idle", "", "terminal"),
  ];
}
