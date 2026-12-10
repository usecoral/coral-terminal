// The PRs as GitHub's GraphQL search returns them, and what they mean: gates, next step, sections, stacks.

export type Tone = "ok" | "bad" | "warn" | "busy" | "merged" | "info" | "muted" | "dim";

export type Config = {
  repos: string[];
  trunkRepo: string;
  notify: Record<string, boolean>;
};

export const NOTIFY_KINDS: [string, string][] = [
  ["approved", "Approved"],
  ["changes", "Changes requested"],
  ["checks", "Checks failing"],
  ["stack", "Stack too deep"],
  ["visual", "Visual changes to approve"],
  ["queue", "Queue failed or cancelled"],
  ["review", "New direct review request"],
];

export const DEFAULT_CONFIG: Config = {
  repos: [],
  trunkRepo: "",
  notify: Object.fromEntries(NOTIFY_KINDS.map(([k]) => [k, true])),
};

export type Gate = { name: string; tone: Tone; state: string; icon: string };

export type Thread = {
  id: string;
  resolved: boolean;
  path: string;
  line: number | null;
  count: number;
  review: string | null;
  comments: { author: string; body: string; at: string }[];
};

export type PR = {
  id: string;
  url: string;
  number: number;
  title: string;
  repo: string;
  author: string;
  draft: boolean;
  createdAt: string;
  updatedAt: string;
  additions: number;
  deletions: number;
  files: number;
  head: string;
  headOid: string;
  base: string;
  mergeState: string;
  mergeable: string;
  decision: string;
  labels: string[];
  approvals: number;
  changesBy: string[];
  reviewers: { login: string; state: string }[];
  threads: Thread[];
  openThreads: number;
  hasQueue: boolean;
  trunk: boolean;
  queue: { position: number; state: string; at: string } | null;
  checks: { passed: number; failed: number; running: number; total: number };
  failedNames: string[];
  visual: { kind: "storybook" | "playwright"; count: number; url: string } | null;
  stackDeep: boolean;
  requestedAt: string | null;
  mine: boolean;
};

export type Info = {
  pr: PR;
  gates: Gate[];
  step: { text: string; tone: Tone };
  needs: string | null; // why it needs you, or null
  ready: boolean;
  rank: number;
  section: "needs" | "enqueued" | "waiting";
};

const FAILED = ["FAILURE", "TIMED_OUT", "CANCELLED", "STARTUP_FAILURE", "ACTION_REQUIRED", "ERROR"];
const RUNNING = ["IN_PROGRESS", "PENDING", "QUEUED", "WAITING", "EXPECTED", "REQUESTED"];

function counts(list: any[] | undefined, into: { passed: number; failed: number; running: number; total: number }) {
  for (const c of list ?? []) {
    const n = Number(c?.count) || 0;
    const s = String(c?.state ?? "");
    into.total += n;
    if (FAILED.includes(s)) into.failed += n;
    else if (RUNNING.includes(s)) into.running += n;
    else into.passed += n;
  }
}

const VISUAL = /storybook|chromatic|playwright|visual/i;
const STACK_DEPTH = /stack[- ]?depth/i;

export function parsePR(n: any, cfg: Config, mine: boolean): PR | null {
  if (!n || typeof n.number !== "number") return null;
  const repo = String(n.repository?.nameWithOwner ?? "");
  const trunk = !!cfg.trunkRepo && cfg.trunkRepo.toLowerCase() === repo.toLowerCase();
  const rollup = n.commits?.nodes?.[0]?.commit?.statusCheckRollup ?? null;
  const ctx = rollup?.contexts ?? {};
  const checks = { passed: 0, failed: 0, running: 0, total: 0 };
  counts(ctx.checkRunCountsByState, checks);
  counts(ctx.statusContextCountsByState, checks);
  const failedNames: string[] = [];
  let visual: PR["visual"] = null;
  for (const c of ctx.nodes ?? []) {
    if (c.__typename === "StatusContext") {
      const name = String(c.context ?? "");
      if (VISUAL.test(name) && (c.state === "PENDING" || c.state === "FAILURE")) {
        const m = /(\d+)\s+(?:visual\s+)?(?:change|snapshot|diff)/i.exec(String(c.description ?? ""));
        visual = { kind: /playwright/i.test(name) ? "playwright" : "storybook", count: m ? Number(m[1]) : 0, url: String(c.targetUrl ?? "") };
        checks.total -= 1;
        if (c.state === "PENDING") checks.running -= 1;
        else checks.failed -= 1;
        continue;
      }
      if (FAILED.includes(c.state)) failedNames.push(name);
    } else if (c.__typename === "CheckRun") {
      if (c.status === "COMPLETED" && FAILED.includes(String(c.conclusion))) failedNames.push(String(c.name ?? ""));
    }
  }
  let stackDeep = false;
  if (trunk && failedNames.length === 1 && checks.failed === 1 && STACK_DEPTH.test(failedNames[0])) {
    stackDeep = true;
    checks.failed = 0;
    checks.total -= 1;
  }
  const reviews: { login: string; state: string }[] = (n.latestOpinionatedReviews?.nodes ?? []).map((r: any) => ({
    login: String(r?.author?.login ?? "ghost"),
    state: String(r?.state ?? ""),
  }));
  const threads: Thread[] = (n.reviewThreads?.nodes ?? []).map((t: any) => ({
    id: String(t.id),
    resolved: !!t.isResolved,
    path: String(t.path ?? ""),
    line: typeof t.line === "number" ? t.line : null,
    count: Number(t.comments?.totalCount) || 0,
    review: t.comments?.nodes?.[0]?.pullRequestReview?.id ?? null,
    comments: (t.comments?.nodes ?? []).map((c: any) => ({ author: String(c?.author?.login ?? "ghost"), body: String(c?.body ?? ""), at: String(c?.createdAt ?? "") })),
  }));
  const q = n.mergeQueueEntry;
  return {
    id: String(n.id ?? n.url),
    url: String(n.url),
    number: n.number,
    title: String(n.title ?? ""),
    repo,
    author: String(n.author?.login ?? "ghost"),
    draft: !!n.isDraft,
    createdAt: String(n.createdAt ?? ""),
    updatedAt: String(n.updatedAt ?? ""),
    additions: Number(n.additions) || 0,
    deletions: Number(n.deletions) || 0,
    files: Number(n.changedFiles) || 0,
    head: String(n.headRefName ?? ""),
    headOid: String(n.headRefOid ?? ""),
    base: String(n.baseRefName ?? ""),
    mergeState: String(n.mergeStateStatus ?? "UNKNOWN"),
    mergeable: String(n.mergeable ?? "UNKNOWN"),
    decision: String(n.reviewDecision ?? ""),
    labels: (n.labels?.nodes ?? []).map((l: any) => String(l?.name ?? "")),
    approvals: reviews.filter((r) => r.state === "APPROVED").length,
    changesBy: reviews.filter((r) => r.state === "CHANGES_REQUESTED").map((r) => r.login),
    reviewers: reviews,
    threads,
    openThreads: threads.filter((t) => !t.resolved).length,
    hasQueue: trunk || !!n.repository?.mergeQueue,
    trunk,
    queue: q ? { position: Number(q.position) || 0, state: String(q.state ?? ""), at: String(q.enqueuedAt ?? "") } : null,
    checks,
    failedNames,
    visual,
    stackDeep,
    requestedAt: n.timelineItems?.nodes?.[0]?.createdAt ?? null,
    mine,
  };
}

export function inRepos(pr: PR, cfg: Config): boolean {
  if (!cfg.repos.length) return true;
  const r = pr.repo.toLowerCase();
  return cfg.repos.some((x) => {
    const p = x.trim().toLowerCase();
    return p.endsWith("/*") ? r.startsWith(p.slice(0, -1)) : r === p;
  });
}

export function repoLabel(pr: PR, cfg: Config): string {
  const first = (cfg.repos[0] ?? "").toLowerCase();
  return first && first === pr.repo.toLowerCase() ? `#${pr.number}` : `${pr.repo.split("/")[1] ?? pr.repo}#${pr.number}`;
}

export function ordinal(n: number): string {
  const s = n % 100 >= 11 && n % 100 <= 13 ? "th" : ["th", "st", "nd", "rd"][n % 10] ?? "th";
  return `${n}${s || "th"}`;
}

export function ago(iso: string | null, now: number): string {
  if (!iso) return "";
  const t = Date.parse(iso);
  if (!isFinite(t)) return "";
  const s = Math.max(0, Math.round((now - t) / 1000));
  if (s < 60) return `${s}s`;
  if (s < 3600) return `${Math.floor(s / 60)}m`;
  if (s < 86400 * 2) return `${Math.floor(s / 3600)}h`;
  return `${Math.floor(s / 86400)}d`;
}

function queueStep(pr: PR, now: number): { text: string; tone: Tone } | null {
  const q = pr.queue;
  if (!q) return null;
  switch (q.state) {
    case "AWAITING_CHECKS":
      return { text: `Testing ${ago(q.at, now)}`, tone: "busy" };
    case "MERGEABLE":
    case "LOCKED":
      return { text: "Merging", tone: "busy" };
    case "UNMERGEABLE":
      return { text: "Queue failed", tone: "bad" };
    default:
      return q.position > 1 ? { text: `${ordinal(q.position)} in line`, tone: "busy" } : { text: `Queued, waiting: ${ago(q.at, now)}`, tone: "busy" };
  }
}

export function gatesOf(pr: PR, ready: boolean, removed: boolean): Gate[] {
  const c = pr.checks;
  const checks: Gate = pr.stackDeep
    ? { name: "Checks", tone: "bad", state: "Stack too deep", icon: "✕" }
    : c.failed
      ? { name: "Checks", tone: "bad", state: `${c.failed} failed`, icon: "✕" }
      : c.running
        ? { name: "Checks", tone: "busy", state: `${c.passed}/${c.total}`, icon: "◐" }
        : c.total
          ? { name: "Checks", tone: "ok", state: `${c.passed} passed`, icon: "✓" }
          : { name: "Checks", tone: "muted", state: "None", icon: "○" };
  const review: Gate =
    pr.decision === "CHANGES_REQUESTED"
      ? { name: "Review", tone: "bad", state: "Changes requested", icon: "✕" }
      : pr.decision === "APPROVED"
        ? { name: "Review", tone: "ok", state: `${pr.approvals} approved`, icon: "✓" }
        : pr.decision === "REVIEW_REQUIRED"
          ? { name: "Review", tone: "warn", state: pr.approvals ? `${pr.approvals} approved, more needed` : "Waiting", icon: "○" }
          : { name: "Review", tone: pr.approvals ? "ok" : "muted", state: pr.approvals ? `${pr.approvals} approved` : "Not required", icon: pr.approvals ? "✓" : "○" };
  const threads: Gate = pr.openThreads
    ? { name: "Threads", tone: "warn", state: `${pr.openThreads} open`, icon: "💬" }
    : { name: "Threads", tone: "ok", state: "None open", icon: "✓" };
  const conflicts: Gate =
    pr.mergeable === "CONFLICTING"
      ? { name: "Conflicts", tone: "bad", state: "Conflicts", icon: "✕" }
      : pr.mergeState === "BEHIND"
        ? { name: "Conflicts", tone: "warn", state: "Behind base", icon: "↓" }
        : pr.mergeable === "MERGEABLE"
          ? { name: "Conflicts", tone: "ok", state: "None", icon: "✓" }
          : { name: "Conflicts", tone: "muted", state: "Checking", icon: "○" };
  const qname = pr.hasQueue ? "Queue" : "Merge";
  const via = pr.trunk ? "Trunk" : "GitHub";
  let last: Gate;
  if (removed) last = { name: qname, tone: "bad", state: "Removed from queue", icon: "✕" };
  else if (pr.queue) {
    const s = pr.queue.state;
    last =
      s === "UNMERGEABLE"
        ? { name: qname, tone: "bad", state: `${via}, failed`, icon: "✕" }
        : s === "AWAITING_CHECKS"
          ? { name: qname, tone: "busy", state: `${via}, testing`, icon: "◐" }
          : s === "MERGEABLE" || s === "LOCKED"
            ? { name: qname, tone: "busy", state: `${via}, merging`, icon: "◐" }
            : { name: qname, tone: "busy", state: `${via}, ${ordinal(pr.queue.position || 1)}`, icon: "◐" };
  } else if (ready) last = { name: qname, tone: "ok", state: "Ready", icon: "✓" };
  else last = { name: qname, tone: "muted", state: pr.hasQueue ? "Not queued" : "Blocked", icon: "○" };
  return [checks, review, threads, conflicts, last];
}

export function analyze(pr: PR, now: number, removed: boolean, below: Info | null): Info {
  const c = pr.checks;
  const conflicts = pr.mergeable === "CONFLICTING";
  const behind = pr.mergeState === "BEHIND";
  const changes = pr.decision === "CHANGES_REQUESTED";
  const reviewOk = pr.decision === "APPROVED" || (!pr.decision && true);
  const ready =
    !pr.draft &&
    !c.failed &&
    !c.running &&
    !pr.stackDeep &&
    !pr.visual &&
    reviewOk &&
    !pr.openThreads &&
    !conflicts &&
    !behind &&
    !["BLOCKED", "DIRTY", "DRAFT"].includes(pr.mergeState);
  const gates = gatesOf(pr, ready, removed);
  let step: { text: string; tone: Tone };
  let needs: string | null = null;
  let rank = 9;
  const qs = queueStep(pr, now);
  if (qs && pr.queue?.state !== "UNMERGEABLE") step = qs;
  else if (removed || pr.queue?.state === "UNMERGEABLE") (step = { text: "Queue failed", tone: "bad" }), (needs = "removed"), (rank = 0);
  else if (pr.draft) (step = { text: "Draft", tone: "dim" }), (needs = "draft"), (rank = 7);
  else if (pr.stackDeep) (step = { text: "Stack too deep", tone: "bad" }), (needs = "fix"), (rank = 1);
  else if (conflicts) (step = { text: "Conflicts", tone: "bad" }), (needs = "fix"), (rank = 1);
  else if (c.failed) (step = { text: `${c.failed} check${c.failed > 1 ? "s" : ""} failing`, tone: "bad" }), (needs = "fix"), (rank = 1);
  else if (changes) (step = { text: "Changes requested", tone: "bad" }), (needs = "fix"), (rank = 1);
  else if (pr.openThreads) (step = { text: `${pr.openThreads} open thread${pr.openThreads > 1 ? "s" : ""}`, tone: "warn" }), (needs = "fix"), (rank = 2);
  else if (pr.visual) (step = { text: `Visuals: ${pr.visual.count || "?"} changed`, tone: "warn" }), (needs = "visual"), (rank = 3);
  else if (c.running) step = { text: `CI ${c.passed}/${c.total}`, tone: "busy" };
  else if (behind) (step = { text: "Behind base", tone: "warn" }), (needs = "behind"), (rank = 4);
  else if (below && !below.ready && !below.pr.queue) step = { text: `Waiting on #${below.pr.number} below`, tone: "muted" };
  else if (ready) (step = { text: "Ready to merge", tone: "ok" }), (needs = "ready"), (rank = 5);
  else if (pr.decision === "REVIEW_REQUIRED") step = { text: "Needs review", tone: "warn" };
  else step = { text: "Waiting", tone: "muted" };
  if (!pr.mine) needs = null;
  const section = pr.queue && !needs ? "enqueued" : needs ? "needs" : "waiting";
  return { pr, gates, step, needs, ready: ready && !(below && !below.ready), rank, section };
}

// Stacks: a PR whose base is another open PR's head branch in the same repo sits on it.
export type Group = { kind: "single"; info: Info } | { kind: "stack"; layers: Info[]; top: Info };

export function group(prs: PR[], now: number, removed: Record<string, boolean>): Group[] {
  const byHead = new Map<string, PR>();
  for (const p of prs) byHead.set(`${p.repo}:${p.head}`, p);
  const below = (p: PR) => byHead.get(`${p.repo}:${p.base}`) ?? null;
  const hasAbove = new Set<string>();
  for (const p of prs) {
    const b = below(p);
    if (b) hasAbove.add(b.url);
  }
  const infos = new Map<string, Info>();
  const info = (p: PR, seen = 0): Info => {
    const k = infos.get(p.url);
    if (k) return k;
    const b = seen < 20 ? below(p) : null;
    const i = analyze(p, now, !!removed[p.url], b ? info(b, seen + 1) : null);
    infos.set(p.url, i);
    return i;
  };
  const out: Group[] = [];
  const used = new Set<string>();
  // Tops are PRs nothing sits on; walk down from each.
  for (const p of prs) {
    if (hasAbove.has(p.url)) continue;
    const chain: Info[] = [];
    let cur: PR | null = p;
    while (cur && !used.has(cur.url) && chain.length < 20) {
      used.add(cur.url);
      chain.push(info(cur));
      cur = below(cur);
    }
    if (chain.length === 1) out.push({ kind: "single", info: chain[0] });
    else if (chain.length > 1) out.push({ kind: "stack", layers: chain, top: chain[0] });
  }
  for (const p of prs) if (!used.has(p.url)) out.push({ kind: "single", info: info(p) });
  return out;
}

export function groupSection(g: Group): Info["section"] {
  if (g.kind === "single") return g.info.section;
  if (g.layers.some((l) => l.section === "needs")) return "needs";
  if (g.layers.some((l) => l.section === "enqueued")) return "enqueued";
  return "waiting";
}

export function groupRank(g: Group): number {
  return g.kind === "single" ? g.info.rank : Math.min(...g.layers.map((l) => l.rank));
}

export function groupUpdated(g: Group): string {
  return g.kind === "single" ? g.info.pr.updatedAt : g.layers.map((l) => l.pr.updatedAt).sort().reverse()[0];
}

export function groupCreated(g: Group): string {
  return g.kind === "single" ? g.info.pr.createdAt : g.layers.map((l) => l.pr.createdAt).sort()[0];
}

export function stackState(layers: Info[]): { text: string; tone: Tone; all: boolean } {
  const ready = layers.filter((l) => l.ready).length;
  const queued = layers.find((l) => l.pr.queue);
  if (queued) return { text: queued.step.text, tone: queued.step.tone, all: false };
  return { text: `${ready}/${layers.length} ready`, tone: ready === layers.length ? "ok" : "muted", all: ready === layers.length };
}

export type SortKey = "newest" | "oldest" | "priority";

export function sortGroups(gs: Group[], sort: SortKey): Group[] {
  const out = gs.slice();
  if (sort === "priority")
    out.sort((a, b) => groupRank(a) - groupRank(b) || (groupUpdated(b) > groupUpdated(a) ? 1 : -1));
  else if (sort === "oldest") out.sort((a, b) => (groupCreated(a) < groupCreated(b) ? -1 : 1));
  else out.sort((a, b) => (groupCreated(a) > groupCreated(b) ? -1 : 1));
  return out;
}

// Review requests: one reason label each, and a score to sort by.
export type ReviewItem = { info: Info; reason: string; score: number; via: "direct" | "team" };

export function reviewItem(pr: PR, all: PR[], now: number, via: "direct" | "team"): ReviewItem {
  const info = analyze(pr, now, false, null);
  const unblocks = all.filter((o) => o.repo === pr.repo && o.base === pr.head).length;
  const lines = pr.additions + pr.deletions;
  const since = Date.parse(pr.requestedAt ?? pr.createdAt);
  const hours = isFinite(since) ? Math.floor((now - since) / 3600000) : 0;
  const lastApproval = pr.decision === "REVIEW_REQUIRED" && pr.approvals > 0;
  const reasons: [number, string][] = [];
  if (unblocks) reasons.push([300 + unblocks * 10, `Unblocks others ${unblocks}`]);
  if (lastApproval) reasons.push([200, "Last approval"]);
  if (lines <= 60) reasons.push([120, `Quick (${lines} lines)`]);
  if (hours >= 24) reasons.push([100 + Math.min(hours, 99), `Waited ${hours}h`]);
  reasons.push([0, hours >= 1 ? `Waited ${hours}h` : `${lines} lines`]);
  reasons.sort((a, b) => b[0] - a[0]);
  const score = reasons.reduce((s, r) => s + r[0], 0) + Math.min(hours, 200);
  return { info, reason: reasons[0][1], score, via };
}

export function splitTitle(title: string): [string, string] {
  const m = /^([a-z]+(?:\([^)]*\))?!?:\s*)(.*)$/i.exec(title);
  return m ? [m[1], m[2]] : ["", title];
}

export function fixPrompt(pr: PR, info: Info): string {
  const lines = [
    `Fix ${pr.repo}#${pr.number} (${pr.url}).`,
    `Branch ${pr.head} into ${pr.base}. Next step: ${info.step.text}.`,
    `Checks: ${pr.checks.passed}/${pr.checks.total} passed, ${pr.checks.failed} failed${pr.failedNames.length ? ` (${pr.failedNames.slice(0, 8).join(", ")})` : ""}.`,
    `Review: ${pr.decision || "none"}, ${pr.approvals} approvals, ${pr.openThreads} unresolved threads.`,
    pr.mergeable === "CONFLICTING" ? "It conflicts with its base." : "",
    "Check out the PR branch in a worktree, resolve the threads, get CI green and merge the base in. Show me what you will push before pushing.",
  ];
  return lines.filter(Boolean).join("\n");
}
