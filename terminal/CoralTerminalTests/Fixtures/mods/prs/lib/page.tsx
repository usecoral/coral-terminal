// The full page: nav, then My PRs, Review requests, Code review, Workflows, Status or Settings.
import { Row, Stack, Text, Scroll, Spacer as VSpacer, Button, Divider, Input, Select, Toggle, Layer } from "coral/jsx";
import { EmptyState } from "coral/empty-state";
import { Ctx, Filter, Page, sections, visibleGroups } from "./ctx.js";
import { Group, Info, NOTIFY_KINDS, ReviewItem, ago, repoLabel } from "./model.js";
import { GateBar, Icon, MetaLine, Progress, SectionHead, StateIcon, Strip, Title, Spacer, color } from "./ui.js";
import { StackHead, actions, hoverIcons, menu } from "./rows.js";
import { Sheet as DetailSheet } from "./sheet.js";

const GUTTER = 20;
const GATE_W = 78;

const NAV: [Page, string][] = [
  ["mine", "My PRs"],
  ["review", "Review requests"],
  ["code", "Code review"],
  ["workflows", "Workflows"],
  ["status", "Status"],
  ["settings", "Settings"],
];

function Nav({ c }: { c: Ctx }) {
  return (
    <Stack width={230} gap={2} padding={{ x: 10, y: 14 }} fill="surface" stroke="hairline" strokeWidth={1}>
      <Text style="section" color="textMuted" padding={{ x: 8, bottom: 6 }}>
        Pull requests
      </Text>
      {NAV.map(([id, title]) => {
        const on = c.st.page === id;
        const count = id === "mine" ? c.counts.mine : id === "review" ? c.counts.review : null;
        return (
          <Row key={`nav:${id}`} pointer height={30} padding={{ x: 8 }} radius={6} fill={on ? "overlay" : undefined} tooltip={title}>
            <Text weight={on ? "semibold" : "regular"} color={on ? "textStrong" : "text"} lines={1} grow>
              {title}
            </Text>
            {count != null ? (
              <Text style="small" color="textFaint">
                {String(count)}
              </Text>
            ) : null}
          </Row>
        );
      })}
      <VSpacer />
      <Button onPress="back" tooltip="Back to terminals">
        Back to terminals ⌘⇧G
      </Button>
    </Stack>
  );
}

type Mode = { wide: boolean; hover: boolean };

function modeOf(c: Ctx): Mode {
  const w = c.width - 230;
  return { wide: w >= 900, hover: w >= 640 };
}

function matches(c: Ctx, i: Info, f: Filter, via?: string): boolean {
  const p = i.pr;
  if (f.q) {
    const q = f.q.toLowerCase();
    if (!`${p.title} ${p.repo}#${p.number} ${p.author} ${p.head}`.toLowerCase().includes(q)) return false;
  }
  if (f.repo && p.repo !== f.repo) return false;
  if (f.needsReview && p.decision !== "REVIEW_REQUIRED") return false;
  if (f.ready && !i.ready) return false;
  if (f.watching && !c.prefs.watched.includes(p.url)) return false;
  if (f.via && via && f.via !== via) return false;
  return true;
}

function groupMatches(c: Ctx, g: Group, f: Filter): boolean {
  const layers = g.kind === "single" ? [g.info] : g.layers;
  if (f.needsYou && !layers.some((l) => l.section === "needs")) return false;
  return layers.some((l) => matches(c, l, f));
}

function Toolbar({ c, review }: { c: Ctx; review: boolean }) {
  const f = c.st.filter;
  const repos = Array.from(new Set((review ? [...c.review.direct, ...c.review.team].map((r) => r.info.pr.repo) : c.minePRs.map((p) => p.repo)))).sort();
  // Each control with the width it asks for; they flow into as many rows as the page needs.
  const items: [number, any][] = [];
  const btn = (key: string, label: string, on: string, payload: unknown, active: boolean, tip: string, extra?: any) =>
    items.push([
      label.length * 7 + 30,
      <Button key={key} onPress={on} payload={payload} style={active ? "accent" : undefined} tooltip={tip} {...(extra ?? {})}>
        {label}
      </Button>,
    ]);
  const sortLabel = { newest: "Newest", oldest: "Oldest", priority: "Priority" }[c.prefs.sort];
  btn("sort", `↕ ${sortLabel}`, "sort", null, false, "Sort: cycles Newest, Oldest and Priority");
  items.push([170, <Select key="repo" label="Repository" value={f.repo} onChange="repo" options={[{ value: "", label: "All repos" }, ...repos.map((r) => ({ value: r, label: r }))]} width={160} />]);
  if (!review) btn("needsYou", "Needs you", "chip", "needsYou", f.needsYou, "Needs you");
  btn("needsReview", "Needs review", "chip", "needsReview", f.needsReview, "Needs review");
  if (!review) btn("ready", "Ready to merge", "chip", "ready", f.ready, "Ready to merge");
  if (c.prefs.watched.length) btn("watching", "Watching", "chip", "watching", f.watching, "Watching");
  if (!review) btn("drafts", "Hide drafts", "drafts", null, c.prefs.hideDrafts, "Hide drafts");
  if (review)
    items.push([
      140,
      <Select
        key="via"
        label="Requested via"
        value={f.via}
        onChange="via"
        options={[
          { value: "", label: "Any request" },
          { value: "direct", label: "Direct" },
          { value: "team", label: "A team" },
        ]}
        width={130}
      />,
    ]);
  c.prefs.filters.forEach((sf, n) => btn(`sf${n}`, sf.name, "applyFilter", n, false, `Apply "${sf.name}"`, { menu: [{ label: "Delete filter", onPress: "delFilter", payload: n, destructive: true }] }));
  btn("addf", "+ Filter", "askFilter", null, false, "Save these filters");
  btn("addpr", "+ Add PR", "askAddPR", null, false, "Watch a PR by its link");
  btn("copy", "Copy list", "copyList", null, false, "Copy the shown PRs as a Markdown list");
  const room = c.width - 230 - GUTTER * 2;
  const lines: any[][] = [[]];
  let used = 0;
  for (const [w, node] of items) {
    if (used + w > room && lines[lines.length - 1].length) {
      lines.push([]);
      used = 0;
    }
    lines[lines.length - 1].push(node);
    used += w + 6;
  }
  return (
    <Stack gap={6} padding={{ x: GUTTER }}>
      <Input label="Search pull requests" placeholder="Search titles, numbers, authors, branches" value={f.q} onChange="search" />
      {lines.map((l, n) => (
        <Row key={`tl${n}`} gap={6}>
          {l}
          <Spacer />
        </Row>
      ))}
    </Stack>
  );
}

function ColumnHeads({ m }: { m: Mode }) {
  const h = (t: string, w?: number) => (
    <Text key={t} style="small" weight="semibold" color="textFaint" width={w}>
      {t}
    </Text>
  );
  return (
    <Row gap={8} padding={{ x: GUTTER, y: 4 }}>
      <Text style="small" weight="semibold" color="textFaint" grow>
        Title
      </Text>
      {m.wide ? ["Checks", "Review", "Threads", "Conflicts", "Queue"].map((g) => h(g, GATE_W)) : h("Readiness", 96)}
      <Text style="small" weight="semibold" color="textFaint" width={m.hover ? 168 : 72} align="end">
        {" "}
      </Text>
    </Row>
  );
}

function PageRow({ c, i, m, indent, reason }: { c: Ctx; i: Info; m: Mode; indent?: boolean; reason?: string }) {
  const p = i.pr;
  const key = `pr:${p.url}`;
  const hovered = c.st.hover === key;
  const dim = p.mine && i.section === "waiting";
  const meta = [p.author, `opened ${ago(p.createdAt, c.now)} ago`, `updated ${ago(p.updatedAt, c.now)} ago`];
  return (
    <Row key={key} pointer gap={8} padding={{ y: 7, leading: GUTTER + (indent ? 18 : 0), trailing: GUTTER }} fill={hovered ? "overlay" : undefined} menu={menu(c, i)}>
      <Stack gap={3} grow>
        <Row gap={6}>
          <StateIcon info={i} />
          <Title title={p.title} dim={dim} lines={1} size={13} />
        </Row>
        <Row padding={{ leading: 20 }} gap={6}>
          <MetaLine info={i} label={repoLabel(p, c.cfg)} extra={reason} />
          {p.queue?.state === "AWAITING_CHECKS" ? <Progress done={p.checks.passed + p.checks.failed} total={p.checks.total} width={80} /> : null}
        </Row>
        <Text style="small" color="textFaint" padding={{ leading: 20 }} lines={1}>
          {meta.join(" · ")}
        </Text>
      </Stack>
      {m.wide ? (
        i.gates.map((g) => (
          <Stack key={g.name} width={GATE_W} gap={3}>
            <GateBar gate={g} width={GATE_W - 10} />
            <Text style="small" color={color(g.tone)} lines={1}>
              {g.state}
            </Text>
          </Stack>
        ))
      ) : (
        <Stack width={96}>
          <Strip gates={i.gates} width={16} />
        </Stack>
      )}
      <Row width={m.hover ? 168 : 72} gap={4}>
        <Spacer />
        {m.hover && hovered ? hoverIcons(i, true) : null}
        {actions(i, true)}
      </Row>
    </Row>
  );
}

function MinePage({ c, m }: { c: Ctx; m: Mode }) {
  const f = c.st.filter;
  const gs = visibleGroups(c).filter((g) => groupMatches(c, g, f));
  const s = sections(c, gs);
  const out = [];
  let n = 0;
  const add = (id: string, title: string, list: Group[]) => {
    if (!list.length) return;
    const key = `p${id}`;
    const folded = !!c.prefs.folded[key];
    out.push(
      <Stack key={`h${id}`} padding={{ x: GUTTER }}>
        <SectionHead id={key} title={title} count={list.length} folded={folded} />
      </Stack>,
    );
    if (folded) return;
    for (const g of list) {
      if (n++ > 40) return;
      if (g.kind === "single") out.push(<PageRow key={g.info.pr.url} c={c} i={g.info} m={m} />);
      else {
        out.push(<StackHead key={`s${g.top.pr.url}`} c={c} g={g} page />);
        if (!c.prefs.folded[`stk:${g.top.pr.url}`]) for (const l of g.layers) out.push(<PageRow key={l.pr.url} c={c} i={l} m={m} indent />);
      }
    }
  };
  add("needs", "Needs you", s.needs);
  add("enqueued", "Enqueued", s.enqueued);
  add("waiting", "Waiting on others", s.waiting);
  const ext = f.watching ? c.prefs.watched.filter((u) => !c.minePRs.some((p) => p.url === u)) : [];
  if (ext.length) {
    out.push(
      <Stack key="hw" padding={{ x: GUTTER }}>
        <SectionHead id="pwatch" title="Watching" count={ext.length} folded={false} />
      </Stack>,
    );
    for (const u of ext) {
      const w = c.prefs.watchedInfo[u];
      out.push(
        <Row key={`w${u}`} gap={8} padding={{ x: GUTTER, y: 6 }} menu={[{ label: "Details", onPress: "open", payload: u }, { label: "Stop watching", onPress: "watch", payload: u }]}>
          <Text style="small" font="mono" color="textMuted">
            {w ? `${w.repo}#${w.number}` : u}
          </Text>
          <Text lines={1} grow>
            {w?.title ?? ""}
          </Text>
          <Text style="small" color="textFaint">
            {w?.state ?? ""}
          </Text>
          <Icon glyph="↗" tip="Open on GitHub" on="openUrl" payload={u} tile />
        </Row>,
      );
    }
  }
  if (!out.length) return <EmptyState title={c.loading ? "Loading" : "No pull requests"} line={c.loading ? "Fetching your open PRs." : "Nothing matches these filters."} />;
  return <>{out}</>;
}

function ReviewPage({ c, m }: { c: Ctx; m: Mode }) {
  const f = c.st.filter;
  const sortList = (l: ReviewItem[]) =>
    c.prefs.sort === "priority"
      ? l
      : l.slice().sort((a, b) => (c.prefs.sort === "oldest" ? (a.info.pr.createdAt < b.info.pr.createdAt ? -1 : 1) : a.info.pr.createdAt > b.info.pr.createdAt ? -1 : 1));
  const out = [];
  const add = (id: string, title: string, list: ReviewItem[]) => {
    const shown = sortList(list.filter((r) => matches(c, r.info, f, r.via)));
    if (!shown.length) return;
    const key = id === "direct" ? "direct" : id;
    const folded = !!c.prefs.folded[key];
    out.push(
      <Stack key={`h${id}`} padding={{ x: GUTTER }}>
        <SectionHead id={key} title={title} count={shown.length} folded={folded} />
      </Stack>,
    );
    if (!folded) for (const r of shown.slice(0, 40)) out.push(<PageRow key={r.info.pr.url} c={c} i={r.info} m={m} reason={r.reason} />);
  };
  add("direct", "Requested from you", c.review.direct);
  add("team", "Your teams", c.review.team);
  add("hidden", "Hidden", c.review.hidden);
  if (!out.length) return <EmptyState title="No review requests" line="Nothing matches these filters." />;
  return <>{out}</>;
}

function Capped({ children }: { children?: any }) {
  return (
    <Row grow>
      <Spacer />
      <Stack width={1280} gap={14} padding={GUTTER}>
        {children}
      </Stack>
      <Spacer />
    </Row>
  );
}

function NotHere({ title, line }: { title: string; line: string }) {
  return (
    <Stack grow gap={14} padding={GUTTER}>
      <Text style="title">{title}</Text>
      <EmptyState title="Not in this build of Coral yet" line={line} />
    </Stack>
  );
}

function SettingsPage({ c }: { c: Ctx }) {
  const cfg = c.cfg;
  return (
    <Scroll grow>
      <Stack gap={16} padding={GUTTER}>
        <Text style="title">Settings</Text>
        <Stack gap={6}>
          <Text style="section">Repositories</Text>
          <Text style="small" color="textMuted">
            {cfg.repos.length ? "PRs outside these are left out. owner/* covers every repo of that owner. Drag to reorder; the first one drops its name before numbers." : "Every repository shows. Add one to narrow the list; owner/* covers every repo of that owner."}
          </Text>
          <Stack gap={2} reorder="reorderRepos">
            {cfg.repos.map((r) => (
              <Row key={r} gap={8} padding={{ x: 8, y: 4 }} radius={6} stroke="hairline" strokeWidth={1}>
                <Text font="mono" grow>
                  {r}
                </Text>
                <Button onPress="delRepo" payload={r} tooltip={`Remove ${r}`}>
                  Remove
                </Button>
              </Row>
            ))}
          </Stack>
          <Row gap={8}>
            <Input label="Add a repository" placeholder="owner/repo or owner/*" value={c.st.repoDraft} onChange="repoDraft" onSubmit="addRepo" font="mono" grow />
            <Button onPress="addRepo" payload={null}>
              Add
            </Button>
          </Row>
        </Stack>
        <Divider />
        <Stack gap={6}>
          <Text style="section">Trunk</Text>
          <Text style="small" color="textMuted">
            The repo merged through Trunk: Merge comments /trunk merge there, and its stack depth check reads as Stack too deep.
          </Text>
          <Input label="Trunk repository" placeholder="owner/repo" value={cfg.trunkRepo} onSubmit="trunkRepo" font="mono" />
        </Stack>
        <Divider />
        <Stack gap={6}>
          <Text style="section">Notifications</Text>
          {NOTIFY_KINDS.map(([k, label]) => (
            <Toggle key={k} label={label} value={cfg.notify[k] !== false} onChange="notifyKind" payload={k} />
          ))}
        </Stack>
        <Divider />
        <Text style="small" color="textMuted">
          Where agents run, checkout paths, the Trunk CLI's machine and agent models aren't in this build of Coral: agents start in this project's folder.
        </Text>
      </Stack>
    </Scroll>
  );
}

export function PageView({ c }: { c: Ctx }) {
  const m = modeOf(c);
  const pg = c.st.page;
  let body;
  if (pg === "mine" || pg === "review") {
    const review = pg === "review";
    body = (
      <Stack grow gap={10} padding={{ y: GUTTER }}>
        <Row gap={8} padding={{ x: GUTTER }}>
          <Text style="title">{review ? "Review requests" : "My PRs"}</Text>
          <Text color="textFaint">{String(review ? c.counts.review : c.counts.mine)}</Text>
          <Spacer />
          {c.error ? (
            <Text style="small" color="needsYou" lines={1}>
              {`Refresh failed: ${c.error}`}
            </Text>
          ) : null}
          <Icon glyph={c.error ? "⚠︎↻" : "↻"} tip="Refresh" on="refresh" tile />
        </Row>
        {c.st.flash ? (
          <Text style="small" color={c.st.flash.bad ? "error" : "textMuted"} padding={{ x: GUTTER }} lines={2}>
            {c.st.flash.text}
          </Text>
        ) : null}
        <Toolbar c={c} review={review} />
        <ColumnHeads m={m} />
        <Divider />
        <Scroll grow gap={0}>
          {review ? <ReviewPage c={c} m={m} /> : <MinePage c={c} m={m} />}
        </Scroll>
      </Stack>
    );
  } else if (pg === "settings") body = <SettingsPage c={c} />;
  else if (pg === "code")
    body = (
      <Capped>
        <NotHere title="Code review" line="Agent reviews run four Claude lenses in the background for minutes; commands here stop after 30 s, so there are no findings to list." />
      </Capped>
    );
  else if (pg === "workflows")
    body = (
      <Capped>
        <NotHere title="Workflows" line="Workflows run commands on their own after a refresh; here a command runs only on your press." />
      </Capped>
    );
  else
    body = (
      <Capped>
        <NotHere title="Status" line="Service status pages are read over the network, which mods can't reach in this build." />
      </Capped>
    );
  return (
    <Layer grow>
      <Row gap={0} grow align="start">
        <Nav c={c} />
        {body}
      </Row>
      {c.open ? <DetailSheet c={c} /> : null}
    </Layer>
  );
}
