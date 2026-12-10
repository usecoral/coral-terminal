// The detail sheet: a 900×820 dialog over the page.
import { Row, Stack, Text, Scroll, Spacer as VSpacer, Button, Divider, Shape, Layer, Loading } from "coral/jsx";
import { Markdown } from "coral/markdown";
import { Ctx, findInfo } from "./ctx.js";
import { Gate, Info, Tone, ago } from "./model.js";
import { Icon, Pill, StateIcon, Title, Spacer, color } from "./ui.js";

type Check = { name: string; group: string; state: "failed" | "running" | "passed"; url: string; shard: string | null };

const FAILED = ["FAILURE", "TIMED_OUT", "CANCELLED", "STARTUP_FAILURE", "ACTION_REQUIRED", "ERROR"];

export function checksOf(d: any): Check[] {
  return ((d?.statusCheckRollup ?? []) as any[]).map((r) => {
    const name = String(r.name ?? r.context ?? "");
    const concl = String(r.conclusion ?? r.state ?? "");
    const done = r.__typename === "StatusContext" ? r.state !== "PENDING" && r.state !== "EXPECTED" : r.status === "COMPLETED";
    const state = !done ? "running" : FAILED.includes(concl) ? "failed" : "passed";
    const m = /^(.*) \((\d+)\/(\d+)\)$/.exec(name);
    return { name, group: String(r.workflowName || (name.includes(" / ") ? name.split(" / ")[0] : "Other")), state, url: String(r.detailsUrl ?? r.targetUrl ?? ""), shard: m ? m[1] : null };
  });
}

export function runIdOf(d: any): number | null {
  for (const c of checksOf(d)) {
    if (c.state !== "failed") continue;
    const m = /\/actions\/runs\/(\d+)/.exec(c.url);
    if (m) return Number(m[1]);
  }
  return null;
}

function verdict(i: Info): { text: string; tone: Tone } {
  if (!i.pr.mine) {
    return i.pr.decision === "APPROVED" ? { text: "Approved; your review is optional", tone: "ok" } : { text: "Waiting on your review", tone: "warn" };
  }
  if (i.needs === "ready") return { text: "Ready to merge: nothing blocks it", tone: "ok" };
  if (i.needs) return { text: `${i.step.text}: needs you`, tone: i.step.tone };
  return { text: `${i.step.text}: nothing for you to do`, tone: i.step.tone };
}

function GateCell({ g }: { g: Gate }) {
  return (
    <Stack gap={4} grow>
      <Shape kind="capsule" height={4} fill={color(g.tone)} grow />
      <Row gap={4}>
        <Text style="small" color={color(g.tone)}>
          {g.icon}
        </Text>
        <Text style="small" weight="semibold">
          {g.name}
        </Text>
      </Row>
      <Text style="small" color="textMuted" lines={1}>
        {g.state}
      </Text>
    </Stack>
  );
}

function TabBtn({ c, id, label, tone }: { c: Ctx; id: string; label: string; tone?: Tone }) {
  return (
    <Button onPress="sheetTab" payload={id} style={c.st.sheetTab === id ? "accent" : undefined} tooltip={label}>
      {label}
    </Button>
  );
}

function Overview({ c, i, d }: { c: Ctx; i: Info; d: any }) {
  const failing = checksOf(d).filter((x) => x.state === "failed");
  const body = String(d?.body ?? "").replace(/<!--[\s\S]*?-->/g, "").trim();
  const files: { path: string; additions: number; deletions: number }[] = d?.files ?? [];
  const folders = new Map<string, number>();
  let tests = 0;
  let total = 0;
  for (const f of files) {
    const n = (f.additions || 0) + (f.deletions || 0);
    total += n;
    const dir = f.path.includes("/") ? f.path.slice(0, f.path.lastIndexOf("/")) : ".";
    folders.set(dir, (folders.get(dir) ?? 0) + n);
    if (/(^|\/)(tests?|__tests__|__snapshots__|spec)\/|\.(test|spec)\.|\.snap$/.test(f.path)) tests += n;
  }
  const top = Array.from(folders.entries()).sort((a, b) => b[1] - a[1])[0];
  const largest = files.slice().sort((a, b) => b.additions + b.deletions - (a.additions + a.deletions)).slice(0, 4);
  const latest = new Map<string, string>();
  for (const r of (d?.reviews ?? []) as any[]) if (r?.state && r.state !== "COMMENTED") latest.set(String(r.author?.login ?? "ghost"), String(r.state));
  for (const rq of (d?.reviewRequests ?? []) as any[]) {
    const n = String(rq.login ?? rq.slug ?? rq.name ?? "");
    if (n && !latest.has(n)) latest.set(n, "REQUESTED");
  }
  return (
    <Row gap={20} align="start" grow>
      <Stack gap={12} grow>
        {failing.length ? (
          <Stack gap={4} padding={10} radius={8} stroke="error" strokeWidth={1}>
            <Text style="small" weight="semibold" color="error">
              {`${failing.length} failing check${failing.length > 1 ? "s" : ""}`}
            </Text>
            {failing.slice(0, 8).map((f) => (
              <Row key={f.name + f.url} gap={6}>
                <Text style="small" lines={1} grow>
                  {f.name}
                </Text>
                {f.url ? <Icon glyph="↗" tip="Open the check" on="openUrl" payload={f.url} /> : null}
              </Row>
            ))}
          </Stack>
        ) : null}
        {body ? <Markdown text={body} grow /> : <Text color="textMuted">No description.</Text>}
      </Stack>
      <Stack width={240} gap={14}>
        <Stack gap={4}>
          <Text style="section">Reviewers</Text>
          {latest.size ? (
            Array.from(latest.entries()).map(([who, s]) => (
              <Row key={who} gap={6}>
                <Text style="small" grow>
                  {who}
                </Text>
                <Text style="small" color={s === "APPROVED" ? "done" : s === "CHANGES_REQUESTED" ? "error" : "textMuted"}>
                  {s === "APPROVED" ? "Approved" : s === "CHANGES_REQUESTED" ? "Changes" : s === "REQUESTED" ? "Requested" : s.toLowerCase()}
                </Text>
              </Row>
            ))
          ) : (
            <Text style="small" color="textMuted">
              None yet
            </Text>
          )}
        </Stack>
        <Stack gap={4}>
          <Text style="section">Change</Text>
          <Text style="small">{`+${i.pr.additions} −${i.pr.deletions} in ${i.pr.files} files`}</Text>
          {top ? <Text style="small" color="textMuted" lines={1}>{`Mostly ${top[0]}`}</Text> : null}
          {total ? <Text style="small" color="textMuted">{`${Math.round((tests / total) * 100)}% tests or snapshots`}</Text> : null}
          {largest.map((f) => (
            <Row key={f.path} gap={6}>
              <Text style="small" font="mono" lines={1} grow>
                {f.path.split("/").pop() ?? f.path}
              </Text>
              <Text style="small" color="textFaint">{`+${f.additions} −${f.deletions}`}</Text>
            </Row>
          ))}
          <Button onPress="openUrl" payload={`${i.pr.url}/files`} tooltip="The diff on GitHub">
            Diff on GitHub ↗
          </Button>
        </Stack>
        {i.pr.labels.length ? (
          <Stack gap={4}>
            <Text style="section">Labels</Text>
            <Text style="small" color="textMuted">
              {i.pr.labels.join(", ")}
            </Text>
          </Stack>
        ) : null}
        <Stack gap={4}>
          <Text style="section">GitHub</Text>
          <Text style="small" color="textMuted">{`Merge state ${d?.mergeStateStatus ?? i.pr.mergeState}`}</Text>
          <Text style="small" color="textMuted">{`Mergeable ${d?.mergeable ?? i.pr.mergeable}`}</Text>
        </Stack>
      </Stack>
    </Row>
  );
}

function Checks({ c, d, width }: { c: Ctx; d: any; width: number }) {
  const all = checksOf(d);
  const n = { failed: 0, running: 0, passed: 0 };
  for (const x of all) n[x.state]++;
  const f = c.st.checkFilter;
  const shown = all.filter((x) => f === "all" || x.state === f);
  const groups = new Map<string, Check[]>();
  for (const x of shown) groups.set(x.group, [...(groups.get(x.group) ?? []), x]);
  const order = (s: Check["state"]) => (s === "failed" ? 0 : s === "running" ? 1 : 2);
  const tone = (s: Check["state"]): Tone => (s === "failed" ? "bad" : s === "running" ? "busy" : "ok");
  const barW = Math.max(100, width);
  const seg = (k: keyof typeof n, col: any) => (n[k] ? <Shape key={k} height={6} width={Math.max(2, Math.round((barW * n[k]) / Math.max(1, all.length)))} fill={col} /> : null);
  const out = [];
  for (const [g, list] of Array.from(groups.entries()).sort((a, b) => Math.min(...a[1].map((x) => order(x.state))) - Math.min(...b[1].map((x) => order(x.state))))) {
    const fk = `grp:${g}`;
    const allPassed = list.every((x) => x.state === "passed");
    const folded = c.st.sheetFold[fk] ?? allPassed;
    const fails = list.filter((x) => x.state === "failed").length;
    const runs = list.filter((x) => x.state === "running").length;
    out.push(
      <Row key={fk} pointer gap={6} padding={{ y: 4 }}>
        <Text style="small" color="textFaint" width={10}>
          {folded ? "▸" : "▾"}
        </Text>
        <Text style="small" weight="semibold" grow lines={1}>
          {g}
        </Text>
        <Text style="small" color={fails ? "error" : runs ? "working" : "done"}>
          {fails ? `${fails} failed` : runs ? `${runs} running` : `${list.length} passed`}
        </Text>
      </Row>,
    );
    if (folded) continue;
    const shards = new Map<string, Check[]>();
    const rows: (Check | Check[])[] = [];
    for (const x of list.slice().sort((a, b) => order(a.state) - order(b.state))) {
      if (x.shard) {
        if (!shards.has(x.shard)) {
          shards.set(x.shard, []);
          rows.push(shards.get(x.shard)!);
        }
        shards.get(x.shard)!.push(x);
      } else rows.push(x);
    }
    for (const r of rows.slice(0, 60)) {
      if (Array.isArray(r)) {
        const failed = r.filter((x) => x.state === "failed").length;
        const target = r.find((x) => x.state === "failed") ?? r.find((x) => x.state === "running") ?? r[0];
        out.push(
          <Row key={`sh:${g}:${r[0].shard}`} gap={6} padding={{ leading: 16, y: 2 }}>
            <Text style="small" lines={1} grow>
              {r[0].shard ?? ""}
            </Text>
            <Row gap={2}>
              {r.map((x, k) => (
                <Shape key={String(k)} width={7} height={7} radius={1} fill={color(tone(x.state))} tooltip={x.name} />
              ))}
            </Row>
            <Text style="small" color={failed ? "error" : "textMuted"}>
              {failed ? `${failed}/${r.length} failed` : `${r.length} shards`}
            </Text>
            {target.url ? <Icon glyph="↗" tip="Open the check" on="openUrl" payload={target.url} /> : null}
          </Row>,
        );
      } else {
        out.push(
          <Row key={`ck:${g}:${r.name}:${r.url}`} gap={6} padding={{ leading: 16, y: 2 }}>
            <Text style="small" color={color(tone(r.state))} width={12}>
              {r.state === "failed" ? "✕" : r.state === "running" ? "◐" : "✓"}
            </Text>
            <Text style="small" lines={1} grow>
              {r.name}
            </Text>
            {r.url ? <Icon glyph="↗" tip="Open the check" on="openUrl" payload={r.url} /> : null}
          </Row>,
        );
      }
    }
  }
  const chip = (id: string, label: string) => (
    <Button key={id} onPress="checkFilter" payload={id} style={f === id ? "accent" : undefined} tooltip={label}>
      {label}
    </Button>
  );
  return (
    <Stack gap={8} grow>
      <Row gap={6}>
        {chip("all", `All ${all.length}`)}
        {chip("failed", `Failed ${n.failed}`)}
        {chip("running", `Running ${n.running}`)}
        {chip("passed", `Passed ${n.passed}`)}
        <Spacer />
      </Row>
      <Row gap={0} radius={3}>
        {seg("failed", "error")}
        {seg("running", "working")}
        {seg("passed", "done")}
      </Row>
      {out.length ? out : <Text color="textMuted">No checks.</Text>}
    </Stack>
  );
}

function Reviews({ c, i, d }: { c: Ctx; i: Info; d: any }) {
  const reviews = ((d?.reviews ?? []) as any[]).slice().sort((a, b) => (String(b.submittedAt) > String(a.submittedAt) ? 1 : -1));
  const threads = i.pr.threads;
  const used = new Set<string>();
  const thread = (t: (typeof threads)[number]) => {
    used.add(t.id);
    const fk = `th:${t.id}`;
    const folded = c.st.sheetFold[fk] ?? t.resolved;
    return (
      <Stack key={fk} gap={4} padding={8} radius={6} stroke={t.resolved ? "hairline" : "needsYou"} strokeWidth={1} opacity={t.resolved ? 0.6 : 1}>
        <Row key={fk} pointer gap={6}>
          <Text style="small" color="textFaint" width={10}>
            {folded ? "▸" : "▾"}
          </Text>
          <Text style="small" font="mono" lines={1} grow>
            {`${t.path}${t.line ? `:${t.line}` : ""}`}
          </Text>
          <Text style="small" color={t.resolved ? "textFaint" : "needsYou"}>
            {t.resolved ? "Resolved" : `Open · ${t.count}`}
          </Text>
        </Row>
        {folded
          ? null
          : t.comments.map((cm, k) => (
              <Stack key={String(k)} gap={2} padding={{ leading: 16 }}>
                <Text style="small" weight="semibold">{`${cm.author} · ${ago(cm.at, c.now)} ago`}</Text>
                <Text style="small" lines={12}>
                  {cm.body.replace(/<!--[\s\S]*?-->/g, "").trim()}
                </Text>
              </Stack>
            ))}
        {!folded && !t.resolved ? (
          <Row gap={6} padding={{ leading: 16 }}>
            <Button onPress="openUrl" payload={`${i.pr.url}/files`} tooltip="Resolve it on GitHub">
              Resolve on GitHub ↗
            </Button>
          </Row>
        ) : null}
      </Stack>
    );
  };
  const byOpen = (a: (typeof threads)[number], b: (typeof threads)[number]) => Number(a.resolved) - Number(b.resolved);
  const approvals = reviews.filter((r) => r.state === "APPROVED").length;
  const changes = reviews.filter((r) => r.state === "CHANGES_REQUESTED").length;
  const out = reviews.slice(0, 30).map((r) => {
    const who = String(r.author?.login ?? "ghost");
    const st = String(r.state);
    const badge = st === "APPROVED" ? { g: "✓", t: "ok" as Tone } : st === "CHANGES_REQUESTED" ? { g: "✕", t: "bad" as Tone } : { g: "•", t: "muted" as Tone };
    const mine = threads.filter((t) => t.review && t.review === r.id).sort(byOpen);
    const body = String(r.body ?? "").replace(/<!--[\s\S]*?-->/g, "").trim();
    return (
      <Row key={String(r.id ?? who + r.submittedAt)} gap={10} align="start">
        <Layer width={26} height={26}>
          <Shape kind="circle" width={24} height={24} fill="overlay" />
          <Text weight="semibold" align="center" width={24}>
            {who.slice(0, 1).toUpperCase()}
          </Text>
          <Text style="small" color={color(badge.t)} x={16} y={14}>
            {badge.g}
          </Text>
        </Layer>
        <Stack gap={4} grow>
          <Text style="small" weight="semibold">{`${who} · ${st === "APPROVED" ? "approved" : st === "CHANGES_REQUESTED" ? "requested changes" : "commented"} · ${ago(r.submittedAt, c.now)} ago`}</Text>
          {body ? (
            <Text style="small" lines={20}>
              {body}
            </Text>
          ) : null}
          {mine.map(thread)}
        </Stack>
      </Row>
    );
  });
  const loose = threads.filter((t) => !used.has(t.id) && !reviews.some((r) => r.id === t.review)).sort(byOpen);
  return (
    <Stack gap={12} grow>
      <Row gap={8}>
        <Pill text={`${approvals} approvals`} tone={approvals ? "ok" : "muted"} />
        <Pill text={`${changes} changes requested`} tone={changes ? "bad" : "muted"} />
        <Pill text={`${i.pr.openThreads} open threads`} tone={i.pr.openThreads ? "warn" : "muted"} />
      </Row>
      {loose.map(thread)}
      {out}
      {!out.length && !loose.length ? <Text color="textMuted">No reviews yet.</Text> : null}
    </Stack>
  );
}

function ActionBar({ c, i, d }: { c: Ctx; i: Info; d: any }) {
  const p = i.pr;
  const watched = c.prefs.watched.includes(p.url);
  const left = [];
  if (p.mine) {
    if (i.needs === "fix")
      left.push(
        <Button key="fix" style="primary" onPress="fix" payload={p.url}>
          🔧 Fix with Claude
        </Button>,
      );
    else if (i.needs === "ready" || i.needs === "removed")
      left.push(
        <Button key="merge" style="primary" onPress="merge" payload={p.url}>
          {p.hasQueue ? "Send to queue" : "Merge"}
        </Button>,
      );
    else if (i.needs === "visual" && p.visual)
      left.push(
        <Button key="vis" style="primary" onPress="openUrl" payload={p.visual.url || p.url}>
          {p.visual.kind === "playwright" ? "🎭 Open visual review" : "📖 Open visual review"}
        </Button>,
      );
    else if (p.draft)
      left.push(
        <Button key="ready" style="primary" onPress="ready" payload={p.url}>
          Ready for review
        </Button>,
      );
    if (p.checks.failed && runIdOf(d))
      left.push(
        <Button key="rerun" onPress="rerun" payload={p.url}>
          Rerun failed
        </Button>,
      );
    if (i.needs === "behind")
      left.push(
        <Button key="upd" style="primary" onPress="update" payload={p.url}>
          Update branch
        </Button>,
      );
  } else {
    left.push(
      <Button key="rc" style="primary" onPress="claude" payload={p.url}>
        ✳ Review in Claude
      </Button>,
    );
    left.push(
      <Button key="ap" onPress="approve" payload={p.url}>
        Approve
      </Button>,
    );
  }
  return (
    <Row gap={8} padding={{ x: 20, y: 12 }}>
      {left}
      <Spacer />
      <Button onPress="watch" payload={p.url}>
        {watched ? "Watching" : "Watch"}
      </Button>
      <Button onPress="copy" payload={p.url}>
        Copy link
      </Button>
    </Row>
  );
}

export function Sheet({ c }: { c: Ctx }) {
  const url = c.open!;
  const i = findInfo(c, url);
  const det = c.detail && c.detail.url === url ? c.detail : null;
  const d = det?.d ?? null;
  const w = Math.min(900, c.width - 40);
  const h = Math.min(820, c.height - 40);
  const head = (
    <Stack gap={6} padding={{ x: 20, top: 16, bottom: 10 }}>
      <Row gap={8}>
        {i ? <StateIcon info={i} size={15} /> : null}
        <Title title={i?.pr.title ?? d?.title ?? url} lines={2} size={16} />
        <Icon glyph="↻" tip="Refresh" on="open" payload={url} />
        <Icon glyph="↗" tip="Open on GitHub" on="openUrl" payload={url} />
        <Icon glyph="✕" tip="Close" on="close" />
      </Row>
      {i ? (
        <Text style="small" color="textMuted" lines={1}>
          {`${i.pr.repo}#${i.pr.number} · ${i.pr.author} · ${i.pr.head} → ${i.pr.base}`}
        </Text>
      ) : null}
    </Stack>
  );
  let content;
  if (!i) {
    content = (
      <Stack grow padding={20} gap={8}>
        {d ? <Markdown text={String(d.body ?? "")} grow /> : <Text color="textMuted">This PR isn't in your lists; open it on GitHub.</Text>}
      </Stack>
    );
  } else {
    const v = verdict(i);
    const all = d ? checksOf(d) : [];
    const worst: Tone = all.some((x) => x.state === "failed") ? "bad" : all.some((x) => x.state === "running") ? "busy" : "ok";
    const tab = c.st.sheetTab;
    content = (
      <Stack grow gap={0}>
        <Row gap={14} padding={{ x: 20, y: 10 }} align="start">
          <Stack width={190} gap={4}>
            <Text style="small" weight="semibold" color={color(v.tone)} lines={3}>
              {v.text}
            </Text>
          </Stack>
          {i.gates.map((g) => (
            <GateCell key={g.name} g={g} />
          ))}
        </Row>
        <Row gap={6} padding={{ x: 20, bottom: 8 }}>
          <TabBtn c={c} id="overview" label="Overview" />
          <TabBtn c={c} id="findings" label="Findings 0" />
          <Button onPress="sheetTab" payload="checks" style={tab === "checks" ? "accent" : undefined} tooltip="Checks">
            {`Checks ${d ? all.length : i.pr.checks.total}`}
          </Button>
          <Shape kind="circle" width={7} height={7} fill={color(d ? worst : i.pr.checks.failed ? "bad" : i.pr.checks.running ? "busy" : "ok")} tooltip="Worst check state" />
          <TabBtn c={c} id="reviews" label={`Reviews ${i.pr.reviewers.length + i.pr.openThreads}`} />
          <Spacer />
          {det?.loading ? <Loading label="Loading details" /> : null}
        </Row>
        <Divider />
        <Scroll grow>
          <Stack padding={20} gap={10}>
            {det?.error ? (
              <Text style="small" color="error">
                {`Couldn't load details: ${det.error}`}
              </Text>
            ) : null}
            {tab === "overview" ? (
              d ? <Overview c={c} i={i} d={d} /> : <Text color="textMuted">{det?.loading ? "Loading…" : "Press ↻ to load the details."}</Text>
            ) : tab === "checks" ? (
              d ? <Checks c={c} d={d} width={w - 40} /> : <Text color="textMuted">Loading…</Text>
            ) : tab === "reviews" ? (
              <Reviews c={c} i={i} d={d} />
            ) : (
              <Text color="textMuted">Agent reviews aren't in this build of Coral: commands here stop after 30 s, and four Claude lenses take minutes.</Text>
            )}
          </Stack>
        </Scroll>
        <Divider />
        <ActionBar c={c} i={i} d={d} />
      </Stack>
    );
  }
  return (
    <Layer grow>
      <Shape grow fill="overlay" />
      <Stack grow align="center">
        <VSpacer />
        <Stack width={w} height={h} fill="surface" radius={12} shadow={20} stroke="hairline" strokeWidth={1} gap={0}>
          {head}
          <Divider />
          {content}
        </Stack>
        <VSpacer />
      </Stack>
    </Layer>
  );
}
