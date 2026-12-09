// Coral's own GitHub mod (I3): each agent tab's PR and its checks as a mark on the tab, and "CI failed. Tell the
// agent?" when a check fails on the PR's head. It ships with the app, off until the person turns it on, and asks on
// the consent card like any mod. Everything here reads gh's JSON and returns plain values: Coral draws the marks,
// words the message and asks before anything is sent. Titles, check names, branches and logs are other people's
// text: nothing here builds a message from them, it only passes them on as fields.
import { stack, text } from "coral/primitives";

type Check = {
  __typename?: string;
  name?: string;
  context?: string;
  status?: string;
  conclusion?: string;
  state?: string;
  startedAt?: string;
  completedAt?: string;
  detailsUrl?: string;
  targetUrl?: string;
};

type PR = {
  number: number;
  title?: string;
  state: string;
  isDraft?: boolean;
  headRefName?: string;
  headRepositoryOwner?: { login?: string } | null;
  reviewDecision?: string | null;
  statusCheckRollup?: Check[] | null;
  url: string;
  headRefOid?: string;
};

type RunStatus = { loading: boolean; error: string | null; updatedAt: string | null };

type Data = {
  prs?: Record<string, PR[] | null> | null;
  logs?: Record<string, string | null> | null;
  runs?: { logs?: { tabs?: Record<string, RunStatus> } };
  /** Coral's own: each tab's local HEAD and upstream tip. */
  heads?: Record<string, string[]>;
  /** Coral's own: the gh login, when Coral knows it. */
  login?: string;
};

// One poll per agent tab every 20 s: one GraphQL point a call, at most 16 tabs (Coral's cap for `each`).
export const data = {
  prs: { run: "gh pr list", parse: "json", each: "agents", values: { b: "$branch" } },
  // The failed job's log, fetched only for a tab whose offer names a job (Coral fills $job), its end kept. Coral reads
// it from here itself and makes the excerpt: the mod never passes a log on.
  logs: { run: "gh run view", parse: "text", keep: "tail", each: "agents", values: { job: "$job" } },
};

/** gh's own buckets (pkg/cmd/pr/checks/aggregate.go): a status context's state, else a finished run's conclusion,
 *  else its status. Cancelled is neutral: neither failing nor running. */
export function bucket(check: Check): "pass" | "fail" | "pending" | "skip" | "cancel" {
  const word = String(check.state || (check.status === "COMPLETED" ? check.conclusion : check.status) || "").toUpperCase();
  if (word === "SUCCESS") return "pass";
  if (word === "SKIPPED" || word === "NEUTRAL") return "skip";
  if (word === "ERROR" || word === "FAILURE" || word === "TIMED_OUT" || word === "ACTION_REQUIRED" || word === "STARTUP_FAILURE") return "fail";
  if (word === "CANCELLED") return "cancel";
  return "pending";
}

function checkName(check: Check): string {
  return String(check.name || check.context || "check");
}

/** One per name, the latest run of it: a rerun replaces the one before (gh drops duplicates by name too). */
export function latest(checks: Check[] | null | undefined): Check[] {
  const byName: Record<string, Check> = {};
  for (const check of checks || []) {
    const name = checkName(check);
    const seen = byName[name];
    const when = (c: Check) => String(c.startedAt || c.completedAt || "");
    if (!seen || when(check) > when(seen)) byName[name] = check;
  }
  return Object.keys(byName).sort().map((name) => byName[name]);
}

/** The PR a tab's branch stands for: an open one from the base repo's owner or from the person (gh's login), the
 *  newest first; else the newest merged one, shown quietly. A fork's PR that only shares the branch's name, and a
 *  closed one, show nothing. */
export function pick(prs: PR[] | null | undefined, login?: string | null): PR | null {
  const list = (prs || []).filter((pr) => pr && typeof pr.number === "number");
  const base = (url: string) => ((/github\.com\/([^/]+)\//.exec(url) || [])[1] || "").toLowerCase();
  const ours = (pr: PR) => {
    const owner = (pr.headRepositoryOwner?.login || "").toLowerCase();
    return owner !== "" && (owner === base(pr.url) || (!!login && owner === login.toLowerCase()));
  };
  const open = list.filter((pr) => pr.state === "OPEN" && ours(pr)).sort((a, b) => b.number - a.number);
  if (open.length) return open[0];
  const merged = list.filter((pr) => pr.state === "MERGED").sort((a, b) => b.number - a.number);
  return merged[0] || null;
}

/** The mark for a PR, or null for none: failing, else running, else changes requested, else draft, else passed. */
export function markFor(pr: PR | null): Coral.Mark | null {
  if (!pr) return null;
  const label = "#" + pr.number;
  const url = /^https:\/\//.test(pr.url) ? pr.url : undefined;
  if (pr.state === "MERGED") return { state: "merged", label, tip: "PR " + label + " · merged", url };
  if (pr.state !== "OPEN") return null;
  const checks = latest(pr.statusCheckRollup);
  const counted = checks.filter((c) => bucket(c) !== "skip" && bucket(c) !== "cancel");
  const failing = counted.filter((c) => bucket(c) === "fail").length;
  const pending = counted.filter((c) => bucket(c) === "pending").length;
  if (failing > 0) return { state: "failing", label, tip: "PR " + label + " · " + failing + " of " + checks.length + " checks failing", url };
  if (pending > 0) return { state: "running", label, tip: "PR " + label + " · checks running, " + (counted.length - pending) + " of " + counted.length + " done", url };
  if (pr.reviewDecision === "CHANGES_REQUESTED") return { state: "changes", label, tip: "PR " + label + " · changes requested", url };
  if (pr.isDraft) return { state: "draft", label, tip: "PR " + label + " · draft", url };
  if (counted.length > 0) return { state: "passed", label, tip: "PR " + label + " · checks passed", url };
  return null;
}

/** Whether the PR's head is the commit the tab's branch is at (its HEAD or its upstream's tip), as Coral read it. */
export function onHead(pr: PR, heads: string[] | undefined): boolean {
  const oid = String(pr.headRefOid || "").toLowerCase();
  return /^[0-9a-f]{40}$/.test(oid) && (heads || []).some((head) => head === oid);
}

/** The tab's own PR: picked, and at the commit the tab is at. */
function ownPR(data: Data, tab: string): PR | null {
  const pr = pick((data.prs || {})[tab], data.login);
  return pr && onHead(pr, (data.heads || {})[tab]) ? pr : null;
}

export function marks(data: Data): Record<string, Coral.Mark | null> {
  const out: Record<string, Coral.Mark | null> = {};
  for (const tab of Object.keys(data.prs || {})) out[tab] = markFor(ownPR(data, tab));
  return out;
}

/** An Actions job's id from its link (`…/actions/runs/<run>/job/<job>`); null for any other check. */
export function jobOf(check: Check): string | null {
  const match = /\/actions\/runs\/\d+\/job\/(\d{1,16})(?:[/?#]|$)/.exec(String(check.detailsUrl || ""));
  return match ? match[1] : null;
}

/** When a tab's own open PR has a failing check on its head commit: one offer, once per check per commit
 *  (`ci:<check>@<sha>`). An Actions job is named, and Coral fetches its log and words the message; any other check
 *  goes with no log. */
export function sends(data: Data): Record<string, Coral.SendOffer | null> {
  const out: Record<string, Coral.SendOffer | null> = {};
  for (const tab of Object.keys(data.prs || {})) {
    const pr = ownPR(data, tab);
    out[tab] = null;
    if (!pr || pr.state !== "OPEN" || !/^[0-9a-f]{7,40}$/i.test(String(pr.headRefOid || ""))) continue;
    const failing = latest(pr.statusCheckRollup).filter((c) => bucket(c) === "fail");
    if (!failing.length) continue;
    const check = failing[0];
    const job = jobOf(check);
    const commit = String(pr.headRefOid).toLowerCase();
    out[tab] = {
      // Plain and short: a key Coral can't read (hidden characters, over 256 bytes) is dropped.
      key: "ci:" + checkName(check).replace(/[\u0000-\u001f\u007f-\u009f\u00ad\u200b-\u200f\u202a-\u202e\u2060-\u206f\ufeff]/g, "").slice(0, 60) + "@" + commit,
      ciFailure: { pr: pr.number, check: checkName(check), step: null, commit, job, log: job ? null : "" },
    };
  }
  return out;
}

// Shown only if a layout puts it in a pane: the marks and asks are Coral's, on the tabs.
export function view() {
  return stack({ gap: 6 },
    text("GitHub", { style: "title" }),
    text("Each agent tab shows its PR and checks. When a check fails, Coral asks before telling the agent."));
}
