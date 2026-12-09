// The panel under the agents list: Mine and Review.
import { Row, Stack, Text, Scroll, Button, Divider } from "coral/jsx";
import { Ctx, visibleGroups, sections } from "./ctx.js";
import { Group } from "./model.js";
import { Icon, SectionHead, Spacer } from "./ui.js";
import { SideRow, StackHead } from "./rows.js";

function groupRows(c: Ctx, g: Group) {
  if (g.kind === "single") return [<SideRow key={g.info.pr.url} c={c} i={g.info} />];
  const key = `stk:${g.top.pr.url}`;
  const out = [<StackHead key={key} c={c} g={g} />];
  if (!c.prefs.folded[key]) for (const l of g.layers) out.push(<SideRow key={l.pr.url} c={c} i={l} indent />);
  return out;
}

function section(c: Ctx, id: string, title: string, gs: Group[]) {
  if (!gs.length) return [];
  const folded = !!c.prefs.folded[id];
  const out = [<SectionHead key={`sec:${id}`} id={id} title={title} count={gs.length} folded={folded} />];
  if (!folded) for (const g of gs) out.push(...groupRows(c, g));
  return out;
}

function Mine({ c }: { c: Ctx }) {
  const s = sections(c, visibleGroups(c));
  const rows = [...section(c, "needs", "Needs you", s.needs), ...section(c, "enqueued", "Enqueued", s.enqueued), ...section(c, "waiting", "Waiting on others", s.waiting)];
  if (!rows.length) return <Text style="small" color="textMuted" padding={8}>{c.loading ? "Loading your pull requests…" : "No open pull requests."}</Text>;
  return <>{rows}</>;
}

function Review({ c }: { c: Ctx }) {
  const out = [];
  const add = (id: string, title: string, list: typeof c.review.direct) => {
    if (!list.length) return;
    const folded = !!c.prefs.folded[id];
    out.push(<SectionHead key={`sec:${id}`} id={id} title={title} count={list.length} folded={folded} />);
    if (!folded) for (const r of list) out.push(<SideRow key={r.info.pr.url} c={c} i={r.info} reason={r.reason} />);
  };
  add("direct", "Requested from you", c.review.direct);
  add("team", "Your teams", c.review.team);
  add("hidden", "Hidden", c.review.hidden);
  if (!out.length) return <Text style="small" color="textMuted" padding={8}>{c.runs.review?.loading ? "Loading review requests…" : "Nothing waits on your review."}</Text>;
  return <>{out}</>;
}

function TabButton({ c, id, title, count }: { c: Ctx; id: "mine" | "review"; title: string; count: number }) {
  const on = c.st.tab === id;
  const short = c.width < 300;
  return (
    <Button onPress="tab" payload={id} style={on ? "accent" : undefined} tooltip={title}>
      {short ? `${id === "mine" ? "◉" : "◎"} ${count}` : `${title} ${count}`}
    </Button>
  );
}

export function Sidebar({ c }: { c: Ctx }) {
  if (c.width < 160) return <Rail c={c} />;
  const failed = !!c.error;
  return (
    <Stack gap={4} padding={{ x: 6, y: 6 }} grow>
      <Row gap={4}>
        <TabButton c={c} id="mine" title="Mine" count={c.counts.mine} />
        <TabButton c={c} id="review" title="Review" count={c.counts.review} />
        <Spacer />
        {c.st.tab === "mine" ? <Icon glyph={c.prefs.hideDrafts ? "✎̸" : "✎"} tip={c.prefs.hideDrafts ? "Show drafts" : "Hide drafts"} on="drafts" /> : null}
        <Icon glyph={failed ? "⚠︎↻" : "↻"} tip={failed ? `Refresh (last one failed)` : "Refresh"} on="refresh" />
        <Icon glyph="⤢" tip="Open the full page" on="expand" />
      </Row>
      {c.error && c.st.flash == null ? (
        <Text style="small" color="needsYou" lines={2}>
          {`Refresh failed: ${c.error}`}
        </Text>
      ) : null}
      {c.st.flash ? (
        <Text style="small" color={c.st.flash.bad ? "error" : "textMuted"} lines={2}>
          {c.st.flash.text}
        </Text>
      ) : null}
      <Divider />
      <Scroll grow gap={0}>
        {c.st.tab === "mine" ? <Mine c={c} /> : <Review c={c} />}
      </Scroll>
    </Stack>
  );
}

function Rail({ c }: { c: Ctx }) {
  return (
    <Stack gap={6} padding={6} align="center">
      <Button onPress="tab" payload="mine" style={c.st.tab === "mine" ? "accent" : undefined} tooltip="Mine">
        {`◉ ${c.counts.mine}`}
      </Button>
      <Button onPress="tab" payload="review" style={c.st.tab === "review" ? "accent" : undefined} tooltip="Review">
        {`◎ ${c.counts.review}`}
      </Button>
      <Icon glyph="⤢" tip="Open the full page" on="expand" />
    </Stack>
  );
}
