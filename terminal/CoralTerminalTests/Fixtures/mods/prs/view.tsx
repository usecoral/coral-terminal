// Pull requests: the panel under the agents list, and (props.page) the full page beside the terminals.
import { Stack, Sheet } from "coral/jsx";
import { run, setShared, shared, copy, notify } from "coral/host";
import { Ctx, Prefs, START, State, EMPTY_FILTER, Filter, build, findInfo, prefsOf, visibleGroups, sections, allInfos } from "./lib/ctx.js";
import { fixPrompt, repoLabel, Info } from "./lib/model.js";
import { Sidebar } from "./lib/sidebar.js";
import { PageView } from "./lib/page.js";
import { runIdOf } from "./lib/sheet.js";
import { SAMPLE_MINE, SAMPLE_REVIEW } from "./lib/sample.js";

export const data = {
  mine: { run: "gh api graphql -H X-Prs:mine", parse: "json", sample: SAMPLE_MINE },
  review: { run: "gh api graphql -H X-Prs:review", parse: "json", sample: SAMPLE_REVIEW },
  ws: { subscribe: "workspace" },
};

export const every = "30s";

export const state: State = START;

const STACK = "pr-center";

function savePrefs(d: any, change: (p: Prefs) => Prefs) {
  const p = { ...change(prefsOf(d)), t: Date.now() };
  setShared("prefs", p);
  localStorage.setItem("prefs", JSON.stringify(p));
}

function showPage(show: boolean) {
  run("layout.select", { stack: STACK, child: show ? "prs-page" : "work" });
  setShared("pageShown", show);
}

function ctxOf(d: any, s: State): Ctx {
  return build(d, s);
}

function openDetail(url: string) {
  setShared("open", url);
  const cur = shared("detail") as any;
  setShared("detail", { url, loading: true, d: cur && cur.url === url ? cur.d : null });
  run("command.run", { run: "gh pr view", values: { url }, onResult: "detail" });
}

function agentTabFor(c: Ctx, i: Info): string | null {
  const p = i.pr;
  const names = [`PR #${p.number}`, `fix #${p.number}`, `review #${p.number}`, `${p.repo}#${p.number}`];
  for (const proj of c.ws?.projects ?? []) {
    for (const t of proj.tabs ?? []) {
      if (names.some((n) => t.name === n || t.title === n)) return t.id;
    }
  }
  if (["main", "master"].includes(p.head)) return null;
  for (const proj of c.ws?.projects ?? []) {
    for (const t of proj.tabs ?? []) {
      if (t.kind === "agent" && (t.branch === p.head || t.worktree?.branch === p.head)) return t.id;
    }
  }
  return null;
}

function claudeOn(c: Ctx, url: string) {
  const i = findInfo(c, url);
  const tab = i ? agentTabFor(c, i) : null;
  if (tab) run("tab.focus", { tab });
  else run("command.run", { run: "claude", onResult: "res_claude" });
}

function flash(s: State, text: string, bad = false): State {
  return { ...s, flash: { text, bad } };
}

function firstLine(t: string): string {
  return (t || "").trim().split("\n").filter(Boolean).slice(-1)[0]?.slice(0, 200) ?? "";
}

function shownMarkdown(c: Ctx): string {
  const infos: Info[] = [];
  if (c.st.page === "review" || (!c.isPage && c.st.tab === "review")) for (const r of [...c.review.direct, ...c.review.team]) infos.push(r.info);
  else {
    const s = sections(c, visibleGroups(c));
    for (const g of [...s.needs, ...s.enqueued, ...s.waiting]) infos.push(...(g.kind === "single" ? [g.info] : g.layers));
  }
  return infos.map((i) => `- [${i.pr.title} (${repoLabel(i.pr, c.cfg)})](${i.pr.url}): ${i.step.text}`).join("\n");
}

function snapOf(i: Info): string {
  const p = i.pr;
  return [p.decision, p.checks.failed > 0 ? "F" : "", p.stackDeep ? "D" : "", p.visual ? "V" : "", p.queue?.state ?? ""].join("|");
}

function tick(s: State, d: any): State {
  const now = Date.now();
  let next: State = { ...s, now };
  const c = ctxOf(d, next);
  if (c.isPage || !d.mine) return next;
  const cfg = c.cfg;
  const infos = allInfos(c).filter((i) => i.pr.mine);
  const snap: Record<string, string> = {};
  for (const i of infos) snap[i.pr.url] = snapOf(i);
  const removed = { ...s.removed };
  if (s.snap) {
    let sent = 0;
    const say = (kind: string, title: string, body: string, level: "info" | "success" | "warning" | "error") => {
      if (cfg.notify[kind] === false || sent >= 3) return;
      sent++;
      notify({ title: title.slice(0, 80), body: body.slice(0, 240), level });
    };
    for (const i of infos) {
      const p = i.pr;
      const old = s.snap[p.url];
      if (old == null) continue;
      const [dec, f, deep, vis, q] = old.split("|");
      const label = repoLabel(p, cfg);
      if (p.decision === "APPROVED" && dec !== "APPROVED") say("approved", `Review passed on ${label}`, p.title, "success");
      if (p.decision === "CHANGES_REQUESTED" && dec !== "CHANGES_REQUESTED") say("changes", `Changes requested on ${label}`, p.title, "warning");
      if (p.checks.failed > 0 && !f) say("checks", `Checks failing on ${label}`, p.title, "error");
      if (p.stackDeep && !deep) say("stack", `Stack too deep: ${label}`, p.title, "warning");
      if (p.visual && !vis) say("visual", `Visual changes to accept on ${label}`, p.title, "info");
      if (q && !p.queue) {
        removed[p.url] = true;
        say("queue", `Queue dropped ${label}`, p.title, "error");
      }
      if (p.queue) delete removed[p.url];
      if (p.queue?.state === "UNMERGEABLE" && q !== "UNMERGEABLE") say("queue", `Queue failed for ${label}`, p.title, "error");
    }
    const direct = c.review.direct.map((r) => r.info.pr.url);
    if (s.directSeen)
      for (const r of c.review.direct)
        if (!s.directSeen.includes(r.info.pr.url)) say("review", `Review request: ${repoLabel(r.info.pr, cfg)} from ${r.info.pr.author}`, r.info.pr.title, "info");
    next = { ...next, directSeen: d.review ? direct : s.directSeen };
  } else next = { ...next, directSeen: d.review ? c.review.direct.map((r) => r.info.pr.url) : null };
  for (const u of Object.keys(removed)) if (!snap[u]) delete removed[u];
  if (JSON.stringify(removed) !== JSON.stringify(s.removed)) setShared("removed", removed);
  return { ...next, snap, removed };
}

export function onEvent(name: string, payload: any, s: State, d: any): State | undefined {
  const c = ctxOf(d, s);
  if (name === "tick") return tick(s, d);
  if (name === "pointer") {
    const key: string = payload?.key ?? payload?.node ?? payload?.id ?? "";
    let next = s;
    if (!s.pointerLogged) {
      console.log("pointer payload", JSON.stringify(payload));
      next = { ...s, pointerLogged: true };
    }
    if (payload.kind === "leave") return s.hover === key || !key ? { ...next, hover: null } : next;
    if (payload.kind === "move") return key.startsWith("pr:") && s.hover !== key ? { ...next, hover: key } : next;
    if (payload.kind !== "down" || (payload.button ?? 0) !== 0) return next;
    if (key.startsWith("pr:")) return onEvent("open", key.slice(3), next, d);
    if (key.startsWith("sec:") || key.startsWith("stk:")) {
      const id = key.startsWith("sec:") ? key.slice(4) : key;
      savePrefs(d, (p) => ({ ...p, folded: { ...p.folded, [id]: !p.folded[id] } }));
      return next;
    }
    if (key.startsWith("nav:")) return { ...next, page: key.slice(4) as State["page"], filter: EMPTY_FILTER, hover: null };
    if (key.startsWith("grp:") || key.startsWith("th:")) {
      const cur = s.sheetFold[key];
      return { ...next, sheetFold: { ...s.sheetFold, [key]: cur === undefined ? !defaultFold(c, key) : !cur } };
    }
    return next;
  }
  if (name === "command") {
    if (payload?.name !== "toggle" || c.isPage) return;
    showPage(!(shared("pageShown") === true));
    return;
  }
  switch (name) {
    case "tab":
      return { ...s, tab: payload };
    case "nav":
      return { ...s, page: payload, filter: EMPTY_FILTER };
    case "drafts":
      savePrefs(d, (p) => ({ ...p, hideDrafts: !p.hideDrafts }));
      return;
    case "refresh":
      run("data.refresh", { key: "mine" });
      run("data.refresh", { key: "review" });
      return { ...s, flash: null };
    case "expand":
      showPage(true);
      return { ...s, page: s.tab === "review" ? "review" : "mine" };
    case "back":
      showPage(false);
      return;
    case "open":
      if (!c.isPage) showPage(true);
      openDetail(payload);
      return { ...s, sheetTab: "overview", checkFilter: "all", sheetFold: {}, pendingDetail: payload, sheetFor: payload };
    case "close":
      setShared("open", null);
      return { ...s, sheetFor: null };
    case "detail": {
      const url = s.pendingDetail;
      if (!url) return;
      if (payload?.ok) {
        try {
          const raw = JSON.parse(payload.stdout);
          const dd = {
            ...raw,
            body: String(raw.body ?? "").slice(0, 40000),
            files: (raw.files ?? []).slice(0, 150),
            statusCheckRollup: (raw.statusCheckRollup ?? []).slice(0, 400).map((x: any) => ({
              __typename: x.__typename,
              name: x.name,
              context: x.context,
              workflowName: x.workflowName,
              status: x.status,
              conclusion: x.conclusion,
              state: x.state,
              detailsUrl: x.detailsUrl,
              targetUrl: x.targetUrl,
            })),
            reviews: (raw.reviews ?? []).slice(-40).map((r: any) => ({ ...r, body: String(r.body ?? "").slice(0, 4000) })),
          };
          setShared("detail", { url, d: dd });
          if (s.pendingDetail && prefsOf(d).watched.includes(url))
            savePrefs(d, (p) => ({
              ...p,
              watchedInfo: { ...p.watchedInfo, [url]: { title: String(raw.title ?? ""), number: Number(raw.number) || 0, repo: url.split("/").slice(3, 5).join("/"), state: String(raw.state ?? ""), author: String(raw.author?.login ?? "") } },
            }));
        } catch (e) {
          setShared("detail", { url, error: "the answer wasn't JSON" });
        }
      } else setShared("detail", { url, error: firstLine(payload?.stderr ?? payload?.error ?? "it failed") });
      return { ...s, pendingDetail: null };
    }
    case "sheetTab":
      return { ...s, sheetTab: payload };
    case "checkFilter":
      return { ...s, checkFilter: payload };
    case "claude":
      claudeOn(c, payload);
      return;
    case "fix": {
      const i = findInfo(c, payload);
      if (!i) return;
      copy(fixPrompt(i.pr, i));
      claudeOn(c, payload);
      return flash(s, `Fix prompt for #${i.pr.number} copied: paste it into Claude Code.`);
    }
    case "merge": {
      const i = findInfo(c, payload);
      if (!i) return;
      return { ...s, confirm: { kind: i.pr.trunk ? "trunk" : "merge", url: payload } };
    }
    case "mergeStack": {
      const g = c.mine.find((x) => x.kind === "stack" && x.top.pr.url === payload);
      if (!g || g.kind !== "stack") return;
      return { ...s, confirm: { kind: "mergeStack", url: payload, urls: g.layers.map((l) => l.pr.url).reverse() } };
    }
    case "approve":
      return { ...s, confirm: { kind: "approve", url: payload } };
    case "confirmNo":
      return { ...s, confirm: null };
    case "confirmYes": {
      const cf = s.confirm;
      if (!cf) return;
      const i = findInfo(c, cf.url);
      if (!i) return { ...s, confirm: null };
      const p = i.pr;
      if (cf.kind === "merge") run("command.run", { run: "gh pr merge", values: { sha: p.headOid, url: p.url }, onResult: "res_merge" });
      else if (cf.kind === "trunk") run("command.run", { run: "gh pr comment", values: { url: p.url }, onResult: "res_trunk" });
      else if (cf.kind === "approve") run("command.run", { run: "gh pr review", values: { repo: p.repo, n: p.number }, onResult: "res_approve" });
      else if (cf.kind === "mergeStack") {
        const layers = (cf.urls ?? []).map((u) => findInfo(c, u)).filter((x): x is Info => !!x);
        if (p.trunk) for (const l of layers.slice(0, 7)) run("command.run", { run: "gh pr comment", values: { url: l.pr.url }, onResult: "res_trunk" });
        else if (layers[0]) run("command.run", { run: "gh pr merge", values: { sha: layers[0].pr.headOid, url: layers[0].pr.url }, onResult: "res_merge" });
      }
      return { ...s, confirm: null, flash: { text: "Working…", bad: false } };
    }
    case "update":
      run("command.run", { run: "gh pr update-branch", values: { url: payload }, onResult: "res_update" });
      return flash(s, "Updating the branch…");
    case "ready":
      run("command.run", { run: "gh pr ready", values: { url: payload }, onResult: "res_ready" });
      return flash(s, "Marking it ready for review…");
    case "rerun": {
      const i = findInfo(c, payload);
      const id = c.detail?.url === payload ? runIdOf(c.detail.d) : null;
      if (!i || !id) return flash(s, "No failed workflow run to rerun.", true);
      run("command.run", { run: "gh run rerun", values: { repo: i.pr.repo, id }, onResult: "res_rerun" });
      return flash(s, "Rerunning the failed jobs…");
    }
    case "watch":
      savePrefs(d, (p) => ({ ...p, watched: p.watched.includes(payload) ? p.watched.filter((u) => u !== payload) : [...p.watched, payload] }));
      return;
    case "hide":
      savePrefs(d, (p) => ({ ...p, hidden: [...p.hidden.filter((u) => u !== payload), payload] }));
      return;
    case "unhide":
      savePrefs(d, (p) => ({ ...p, hidden: p.hidden.filter((u) => u !== payload) }));
      return;
    case "copy": {
      const i = findInfo(c, payload);
      copy(i ? `[${i.pr.title} (${i.pr.repo}#${i.pr.number})](${i.pr.url})` : payload);
      return;
    }
    case "openUrl":
      if (typeof payload === "string" && /^https:\/\//.test(payload)) run("url.open", { url: payload });
      return;
    case "copyList":
      copy(shownMarkdown(c) || "(no pull requests)");
      return;
    case "sort": {
      const order = ["newest", "oldest", "priority"] as const;
      savePrefs(d, (p) => ({ ...p, sort: order[(order.indexOf(p.sort) + 1) % 3] }));
      return;
    }
    case "chip": {
      const k = payload as keyof Filter;
      return { ...s, filter: { ...s.filter, [k]: !s.filter[k] } };
    }
    case "repo":
      return { ...s, filter: { ...s.filter, repo: String(payload?.value ?? "") } };
    case "via":
      return { ...s, filter: { ...s.filter, via: String(payload?.value ?? "") as Filter["via"] } };
    case "search":
      return { ...s, filter: { ...s.filter, q: String(payload?.value ?? "") } };
    case "askFilter":
      return { ...s, ask: "filter" };
    case "askAddPR":
      return { ...s, ask: "addpr" };
    case "askCancel":
      return { ...s, ask: null };
    case "saveFilter": {
      const nm = String(payload?.values?.name ?? "").trim().slice(0, 30);
      if (nm) savePrefs(d, (p) => ({ ...p, filters: [...p.filters, { name: nm, f: s.filter }].slice(-8) }));
      return { ...s, ask: null };
    }
    case "applyFilter": {
      const f = prefsOf(d).filters[payload];
      return f ? { ...s, filter: { ...EMPTY_FILTER, ...f.f } } : undefined;
    }
    case "delFilter":
      savePrefs(d, (p) => ({ ...p, filters: p.filters.filter((_, n) => n !== payload) }));
      return;
    case "addPR": {
      const url = String(payload?.values?.url ?? "").trim();
      if (!/^https:\/\/github\.com\/[^/]+\/[^/]+\/pull\/\d+/.test(url)) return flash({ ...s, ask: null }, "That isn't a GitHub pull request link.", true);
      const clean = url.replace(/(\/pull\/\d+).*$/, "$1");
      savePrefs(d, (p) => ({ ...p, watched: p.watched.includes(clean) ? p.watched : [...p.watched, clean] }));
      openDetail(clean);
      return { ...s, ask: null, pendingDetail: clean, filter: { ...s.filter, watching: true } };
    }
    case "repoDraft":
      return { ...s, repoDraft: String(payload?.value ?? "") };
    case "addRepo": {
      const r = String(payload?.value ?? s.repoDraft).trim();
      if (!/^[\w.-]+\/([\w.-]+|\*)$/.test(r)) return flash(s, "Write a repository as owner/repo or owner/*.", true);
      savePrefs(d, (p) => ({ ...p, cfg: { ...p.cfg, repos: p.cfg.repos.includes(r) ? p.cfg.repos : [...p.cfg.repos, r] } }));
      return { ...s, repoDraft: "", flash: null };
    }
    case "delRepo":
      savePrefs(d, (p) => ({ ...p, cfg: { ...p.cfg, repos: p.cfg.repos.filter((x) => x !== payload) } }));
      return;
    case "reorderRepos":
      savePrefs(d, (p) => {
        const repos = p.cfg.repos.slice();
        const [m] = repos.splice(payload.from, 1);
        repos.splice(payload.to, 0, m);
        return { ...p, cfg: { ...p.cfg, repos } };
      });
      return;
    case "trunkRepo":
      savePrefs(d, (p) => ({ ...p, cfg: { ...p.cfg, trunkRepo: String(payload?.value ?? "").trim() } }));
      return;
    case "notifyKind":
      savePrefs(d, (p) => ({ ...p, cfg: { ...p.cfg, notify: { ...p.cfg.notify, [payload.payload]: payload.value === true } } }));
      return;
  }
  if (name.startsWith("res_")) {
    const what: Record<string, string> = {
      res_merge: "Merge",
      res_trunk: "Sent to Trunk",
      res_approve: "Approve",
      res_update: "Update branch",
      res_ready: "Ready for review",
      res_rerun: "Rerun",
      res_claude: "Claude Code",
    };
    if (payload?.ok) return flash(s, `${what[name] ?? "Done"}: done. Refresh to see it.`);
    return flash(s, `${what[name] ?? "It"} failed: ${firstLine(payload?.stderr || payload?.error || "")}`, true);
  }
  return;
}

function defaultFold(c: Ctx, key: string): boolean {
  if (key.startsWith("th:")) {
    const i = c.open ? findInfo(c, c.open) : null;
    return !!i?.pr.threads.find((t) => `th:${t.id}` === key)?.resolved;
  }
  if (key.startsWith("grp:")) {
    const d = c.detail?.d;
    const g = key.slice(4);
    const rows = ((d?.statusCheckRollup ?? []) as any[]).filter((r) => String(r.workflowName || "Other") === g);
    return rows.length > 0 && rows.every((r) => r.conclusion === "SUCCESS" || r.conclusion === "SKIPPED" || r.conclusion === "NEUTRAL" || r.state === "SUCCESS");
  }
  return false;
}

function Asks({ c }: { c: Ctx }) {
  const cf = c.st.confirm;
  if (cf) {
    const i = findInfo(c, cf.url);
    if (!i) return null;
    const p = i.pr;
    const t =
      cf.kind === "merge"
        ? { title: p.hasQueue ? `Send #${p.number} to the queue?` : `Merge #${p.number}?`, line: `Squash-merges ${p.head} at ${p.headOid.slice(0, 7)}; a newer push isn't merged.`, go: p.hasQueue ? "Send to queue" : "Merge" }
        : cf.kind === "trunk"
          ? { title: `Send #${p.number} to Trunk?`, line: "Comments /trunk merge on the PR.", go: "Send to queue" }
          : cf.kind === "approve"
            ? { title: `Approve #${p.number}?`, line: `${p.title.slice(0, 80)}, by ${p.author}.`, go: "Approve" }
            : {
                title: `Merge the stack of ${cf.urls?.length ?? 0}?`,
                line: p.trunk ? "Comments /trunk merge on each layer." : "Merges the bottom layer now; the next one retargets to its base.",
                go: "Merge stack",
              };
    return (
      <Sheet
        title={t.title}
        line={t.line}
        actions={[
          { label: "Cancel", onPress: "confirmNo", cancel: true },
          { label: t.go, onPress: "confirmYes", primary: true },
        ]}
      />
    );
  }
  if (c.st.ask === "filter")
    return (
      <Sheet
        title="Save these filters"
        fields={[{ name: "name", label: "Name", placeholder: "Ready in api" }]}
        actions={[
          { label: "Cancel", onPress: "askCancel", cancel: true },
          { label: "Save", onPress: "saveFilter", primary: true },
        ]}
      />
    );
  if (c.st.ask === "addpr")
    return (
      <Sheet
        title="Watch a pull request"
        fields={[{ name: "url", label: "Link", placeholder: "https://github.com/owner/repo/pull/123" }]}
        actions={[
          { label: "Cancel", onPress: "askCancel", cancel: true },
          { label: "Watch", onPress: "addPR", primary: true },
        ]}
      />
    );
  return null;
}

export function view(d: any) {
  const c = ctxOf(d, d.state as State);
  return (
    <Stack grow gap={0}>
      {c.isPage ? <PageView c={c} /> : <Sidebar c={c} />}
      <Asks c={c} />
    </Stack>
  );
}
