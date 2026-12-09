// Row parts the sidebar and the page share: actions, hover icons, menus, PR rows and stack headers.
import { Row, Stack, Text } from "coral/jsx";
import type { MenuItem } from "coral/primitives";
import { Info, Group, repoLabel, stackState, ago } from "./model.js";
import { Ctx } from "./ctx.js";
import { Icon, MetaLine, StateIcon, Strip, Title, Progress, Spacer, color } from "./ui.js";

/** The buttons for what waits on you, at the row's right edge. */
export function actions(i: Info, tile: boolean) {
  const p = i.pr;
  const out = [];
  if (!p.mine) return out;
  if (p.visual)
    out.push(
      <Icon key="vis" tile={tile} glyph={p.visual.kind === "playwright" ? "🎭" : "📖"} tip="Open the visual review" on="openUrl" payload={p.visual.url || p.url} />,
    );
  if (i.needs === "fix") out.push(<Icon key="fix" tile={tile} glyph="🔧" tip="Fix with Claude" on="fix" payload={p.url} />);
  if (i.needs === "behind") out.push(<Icon key="upd" tile={tile} glyph="⇡" tip="Update branch" on="update" payload={p.url} />);
  if ((i.needs === "ready" || i.needs === "removed") && !stacked(i))
    out.push(<Icon key="merge" tile={tile} glyph="⤵" tip={p.hasQueue ? "Send to queue" : "Merge"} on="merge" payload={p.url} />);
  return out;
}

function stacked(i: Info) {
  return i.step.text.startsWith("Waiting on #");
}

export function hoverIcons(i: Info, tile: boolean) {
  const p = i.pr;
  return [
    <Icon key="cc" tile={tile} glyph="✳" tip="Claude Code on this PR" on="claude" payload={p.url} />,
    <Icon key="cp" tile={tile} glyph="⧉" tip="Copy a Markdown link" on="copy" payload={p.url} />,
    <Icon key="op" tile={tile} glyph="↗" tip="Open on GitHub" on="openUrl" payload={p.url} />,
  ];
}

export function menu(c: Ctx, i: Info): MenuItem[] {
  const p = i.pr;
  const watched = c.prefs.watched.includes(p.url);
  const items: MenuItem[] = [{ label: "Details", onPress: "open", payload: p.url }, { label: "Claude Code on this PR", onPress: "claude", payload: p.url }];
  if (p.mine) {
    if (i.needs === "fix") items.push({ label: "Fix with Claude", onPress: "fix", payload: p.url });
    if (i.needs === "ready" || i.needs === "removed") items.push({ label: p.hasQueue ? "Send to queue" : "Merge", onPress: "merge", payload: p.url });
    if (p.mergeState === "BEHIND") items.push({ label: "Update branch", onPress: "update", payload: p.url });
    if (p.draft) items.push({ label: "Ready for review", onPress: "ready", payload: p.url });
  } else {
    items.push({ label: "Review in Claude", onPress: "claude", payload: p.url });
    items.push({ label: "Approve", onPress: "approve", payload: p.url });
    const hidden = c.prefs.hidden.includes(p.url);
    items.push({ label: hidden ? "Show this request" : "Hide this request", onPress: hidden ? "unhide" : "hide", payload: p.url });
  }
  items.push({ label: watched ? "Stop watching" : "Watch", onPress: "watch", payload: p.url });
  items.push({ label: "Copy link", onPress: "copy", payload: p.url });
  items.push({ label: "Open on GitHub", onPress: "openUrl", payload: p.url });
  return items;
}

/** A PR in the sidebar: state icon and title, the readiness strip, then the meta line. */
export function SideRow({ c, i, indent, reason }: { c: Ctx; i: Info; indent?: boolean; reason?: string }) {
  const p = i.pr;
  const key = `pr:${p.url}`;
  const hovered = c.st.hover === key;
  const dim = p.mine && i.section === "waiting";
  const testing = p.queue?.state === "AWAITING_CHECKS";
  const right = hovered ? hoverIcons(i, false) : actions(i, false);
  return (
    <Stack key={key} pointer gap={3} padding={{ top: 5, bottom: 5, leading: indent ? 18 : 4, trailing: 4 }} radius={6} fill={hovered ? "overlay" : undefined} menu={menu(c, i)}>
      <Row gap={6} align="start">
        <StateIcon info={i} />
        <Title title={p.title} dim={dim} lines={2} />
      </Row>
      <Row gap={6} padding={{ leading: 20 }}>
        <Strip gates={i.gates} width={14} />
      </Row>
      {testing ? (
        <Row gap={6} padding={{ leading: 20 }}>
          <Progress done={p.checks.passed + p.checks.failed} total={p.checks.total} width={90} />
          <Text style="small" color="textFaint">
            {ago(p.queue?.at ?? null, c.now)}
          </Text>
        </Row>
      ) : null}
      <Row gap={4} padding={{ leading: 20 }}>
        <MetaLine info={i} label={repoLabel(p, c.cfg)} extra={reason} />
        {right}
      </Row>
    </Stack>
  );
}

export function StackHead({ c, g, page }: { c: Ctx; g: Extract<Group, { kind: "stack" }>; page?: boolean }) {
  const s = stackState(g.layers);
  const key = `stk:${g.top.pr.url}`;
  const folded = !!c.prefs.folded[key];
  return (
    <Row key={key} pointer gap={6} padding={{ top: 6, bottom: 2, leading: page ? 20 : 4, trailing: page ? 20 : 4 }}>
      <Text style="small" color="textFaint" width={10}>
        {folded ? "▸" : "▾"}
      </Text>
      <Text style="small" weight="semibold" color="textMuted" lines={1}>
        {`Stack of ${g.layers.length} · ${g.top.pr.head}`}
      </Text>
      <Text style="small" color={color(s.tone)}>
        {s.text}
      </Text>
      <Spacer />
      {s.all ? <Icon key="ms" tile={!!page} glyph="⤵ Merge stack" tip="Merge stack" on="mergeStack" payload={g.top.pr.url} /> : null}
    </Row>
  );
}
