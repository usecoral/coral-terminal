// Everything a view draws from, built once per draw from the data, the kept settings and the state.
import {
  Config, DEFAULT_CONFIG, Group, Info, PR, ReviewItem, SortKey,
  group, groupSection, inRepos, parsePR, reviewItem, sortGroups,
} from "./model.js";

export type Page = "mine" | "review" | "code" | "workflows" | "status" | "settings";

/** Kept across restarts (localStorage) and shared by both copies (setShared). */
export type Prefs = {
  t: number;
  cfg: Config;
  hideDrafts: boolean;
  folded: Record<string, boolean>;
  sort: SortKey;
  hidden: string[];
  watched: string[];
  watchedInfo: Record<string, { title: string; number: number; repo: string; state: string; author: string }>;
  filters: { name: string; f: Filter }[];
};

export type Filter = { q: string; repo: string; needsYou: boolean; needsReview: boolean; ready: boolean; watching: boolean; via: "" | "direct" | "team" };

export const EMPTY_FILTER: Filter = { q: "", repo: "", needsYou: false, needsReview: false, ready: false, watching: false, via: "" };

export const DEFAULT_PREFS: Prefs = {
  t: 0,
  cfg: DEFAULT_CONFIG,
  hideDrafts: false,
  folded: { team: true, hidden: true },
  sort: "newest",
  hidden: [],
  watched: [],
  watchedInfo: {},
  filters: [],
};

export type State = {
  tab: "mine" | "review";
  page: Page;
  hover: string | null;
  filter: Filter;
  now: number;
  sheetFor: string | null;
  sheetTab: "overview" | "findings" | "checks" | "reviews";
  checkFilter: "all" | "failed" | "running" | "passed";
  sheetFold: Record<string, boolean>;
  confirm: { kind: "merge" | "approve" | "mergeStack" | "trunk"; url: string; urls?: string[] } | null;
  ask: "filter" | "addpr" | null;
  pendingDetail: string | null;
  flash: { text: string; bad: boolean } | null;
  snap: Record<string, string> | null;
  directSeen: string[] | null;
  removed: Record<string, boolean>;
  repoDraft: string;
  pointerLogged: boolean;
};

export const START: State = {
  tab: "mine",
  page: "mine",
  hover: null,
  filter: EMPTY_FILTER,
  now: Date.parse("2026-11-15T12:00:00Z"),
  sheetFor: null,
  sheetTab: "overview",
  checkFilter: "all",
  sheetFold: {},
  confirm: null,
  ask: null,
  pendingDetail: null,
  flash: null,
  snap: null,
  directSeen: null,
  removed: {},
  repoDraft: "",
  pointerLogged: false,
};

export function prefsOf(data: any): Prefs {
  const shared = data?.shared?.["prefs"] as Prefs | undefined;
  let stored: Prefs | undefined;
  try {
    const s = data?.stored?.["prefs"];
    if (s) stored = JSON.parse(s);
  } catch {
    stored = undefined;
  }
  const pick = shared && (!stored || shared.t >= stored.t) ? shared : stored;
  const p = { ...DEFAULT_PREFS, ...(pick ?? {}) };
  p.cfg = { ...DEFAULT_CONFIG, ...(p.cfg ?? {}), notify: { ...DEFAULT_CONFIG.notify, ...(p.cfg?.notify ?? {}) } };
  return p;
}

export type Ctx = {
  st: State;
  prefs: Prefs;
  cfg: Config;
  isPage: boolean;
  width: number;
  height: number;
  now: number;
  login: string;
  mine: Group[];
  minePRs: PR[];
  review: { direct: ReviewItem[]; team: ReviewItem[]; hidden: ReviewItem[] };
  counts: { mine: number; review: number; needs: number };
  runs: Record<string, Coral.RunStatus>;
  loading: boolean;
  error: string | null;
  removed: Record<string, boolean>;
  open: string | null;
  detail: any;
  ws: Coral.Workspace | null;
};

export function build(d: any, st: State): Ctx {
  const prefs = prefsOf(d);
  const cfg = prefs.cfg;
  const now = st.now;
  const removed = { ...((d.shared?.["removed"] as Record<string, boolean>) ?? {}), ...st.removed };
  const mineRaw = d.mine?.data?.search?.nodes ?? [];
  const minePRs = (mineRaw as any[]).map((n) => parsePR(n, cfg, true)).filter((p): p is PR => !!p && inRepos(p, cfg));
  const mine = group(minePRs, now, removed);
  const rv = d.review?.data ?? {};
  const directPRs = ((rv.direct?.nodes ?? []) as any[]).map((n) => parsePR(n, cfg, false)).filter((p): p is PR => !!p && inRepos(p, cfg));
  const directUrls = new Set(directPRs.map((p) => p.url));
  const teamPRs = ((rv.team?.nodes ?? []) as any[])
    .map((n) => parsePR(n, cfg, false))
    .filter((p): p is PR => !!p && inRepos(p, cfg) && !directUrls.has(p.url));
  const allReview = [...directPRs, ...teamPRs];
  const hidden = new Set(prefs.hidden);
  const items = (list: PR[], via: "direct" | "team") => list.map((p) => reviewItem(p, allReview, now, via));
  const all = [...items(directPRs, "direct"), ...items(teamPRs, "team")].sort((a, b) => b.score - a.score);
  const review = {
    direct: all.filter((i) => i.via === "direct" && !hidden.has(i.info.pr.url)),
    team: all.filter((i) => i.via === "team" && !hidden.has(i.info.pr.url)),
    hidden: all.filter((i) => hidden.has(i.info.pr.url)),
  };
  const runs = (d.runs ?? {}) as Record<string, Coral.RunStatus>;
  const errs = [runs.mine?.error, runs.review?.error].filter(Boolean) as string[];
  return {
    st,
    prefs,
    cfg,
    // The page in its layout block, or whenever it is opened as a whole tab.
    isPage: d.props?.page === true || d.slot === "tab",
    width: d.size?.width ?? (d.slot === "sidebar" ? 244 : 800),
    height: d.size?.height ?? 600,
    now,
    login: d.mine?.data?.viewer?.login ?? "",
    mine,
    minePRs,
    review,
    counts: {
      mine: minePRs.length,
      review: review.direct.length + review.team.length,
      needs: mine.filter((g) => groupSection(g) === "needs").length,
    },
    runs,
    loading: !!(runs.mine?.loading && !d.mine),
    error: errs[0] ?? null,
    removed,
    open: (d.shared?.["open"] as string | null) ?? null,
    detail: d.shared?.["detail"] ?? null,
    ws: (d.ws as Coral.Workspace) ?? null,
  };
}

export function allInfos(c: Ctx): Info[] {
  const out: Info[] = [];
  for (const g of c.mine) {
    if (g.kind === "single") out.push(g.info);
    else out.push(...g.layers);
  }
  for (const r of [...c.review.direct, ...c.review.team, ...c.review.hidden]) out.push(r.info);
  return out;
}

export function findInfo(c: Ctx, url: string): Info | null {
  return allInfos(c).find((i) => i.pr.url === url) ?? null;
}

export function visibleGroups(c: Ctx): Group[] {
  return c.mine.filter((g) => {
    if (!c.prefs.hideDrafts) return true;
    return g.kind === "single" ? !g.info.pr.draft : !g.layers.every((l) => l.pr.draft);
  });
}

export function sections(c: Ctx, gs: Group[]) {
  const sorted = sortGroups(gs, c.prefs.sort);
  return {
    needs: sorted.filter((g) => groupSection(g) === "needs"),
    enqueued: sorted.filter((g) => groupSection(g) === "enqueued"),
    waiting: sorted.filter((g) => groupSection(g) === "waiting"),
  };
}
