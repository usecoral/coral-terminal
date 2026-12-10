// The palette and the small parts the panel, the page and the sheet share.
import { Row, Stack, Text, Shape, Button } from "coral/jsx";

/** Takes the width left in a row, and no height. */
export function Spacer() {
  return <Row grow height={1} gap={0} decorative />;
}
import type { Color } from "coral/primitives";
import { Gate, Info, Tone, splitTitle } from "./model.js";

const MERGED: Color = "#8957e5";
export const CLAUDE: Color = "#d97757";
export const STORYBOOK: Color = "#ff4785";
export const FIX: Color = "#8b5cf6";

export function color(t: Tone): Color {
  switch (t) {
    case "ok":
      return "done";
    case "bad":
      return "error";
    case "warn":
      return "needsYou";
    case "busy":
      return "working";
    case "merged":
      return MERGED;
    case "info":
      return "accent";
    case "muted":
      return "textMuted";
    default:
      return "textFaint";
  }
}

export function stateIcon(i: Info): { glyph: string; tone: Tone; tip: string } {
  const p = i.pr;
  if (p.draft) return { glyph: "◌", tone: "dim", tip: "Draft" };
  if (p.queue) return { glyph: "◐", tone: "busy", tip: "In the merge queue" };
  if (i.needs === "removed") return { glyph: "✕", tone: "bad", tip: "Removed from the queue" };
  if (i.step.tone === "bad") return { glyph: "✕", tone: "bad", tip: i.step.text };
  if (i.ready) return { glyph: "✓", tone: "ok", tip: "Ready to merge" };
  if (i.step.tone === "busy") return { glyph: "◐", tone: "busy", tip: i.step.text };
  if (i.step.tone === "warn") return { glyph: "●", tone: "warn", tip: i.step.text };
  return { glyph: "○", tone: "muted", tip: i.step.text };
}

export function StateIcon({ info, size }: { info: Info; size?: number }) {
  const s = stateIcon(info);
  return (
    <Text size={size ?? 12} color={color(s.tone)} tooltip={s.tip} width={14} align="center">
      {s.glyph}
    </Text>
  );
}

export function Title({ title, dim, lines, size }: { title: string; dim?: boolean; lines?: number; size?: number }) {
  const [prefix, rest] = splitTitle(title);
  return (
    <Row gap={0} grow>
      {prefix ? (
        <Text size={size ?? 12} color="textFaint">
          {prefix}
        </Text>
      ) : null}
      <Text size={size ?? 12} weight="medium" color={dim ? "textMuted" : "text"} lines={lines ?? 1} grow>
        {rest}
      </Text>
    </Row>
  );
}

/** The readiness strip: five bars, one per gate. */
export function Strip({ gates, width }: { gates: Gate[]; width?: number }) {
  const w = width ?? 18;
  return (
    <Row gap={3}>
      {gates.map((g) => (
        <Shape key={g.name} kind="capsule" width={w} height={4} fill={color(g.tone)} tooltip={`${g.name}: ${g.state}`} />
      ))}
    </Row>
  );
}

export function GateBar({ gate, width }: { gate: Gate; width: number }) {
  return <Shape kind="capsule" width={width} height={4} fill={color(gate.tone)} tooltip={`${gate.name}: ${gate.state}`} />;
}

export function StepChip({ text, tone }: { text: string; tone: Tone }) {
  return (
    <Text style="small" weight="medium" color={color(tone)} lines={1}>
      {text}
    </Text>
  );
}

/** The last line of a row: number, next step, then counts. */
export function MetaLine({ info, label, extra }: { info: Info; label: string; extra?: string }) {
  const p = info.pr;
  const bits: string[] = [];
  if (p.checks.failed) bits.push(`${p.checks.passed}/${p.checks.total}`);
  if (p.approvals) bits.push(`✓${p.approvals}`);
  if (p.openThreads) bits.push(`💬${p.openThreads}`);
  if (extra) bits.push(extra);
  return (
    <Row gap={6} grow>
      <Text style="small" font="mono" color="textMuted" lines={1}>
        {label}
      </Text>
      <StepChip text={info.step.text} tone={info.step.tone} />
      {bits.length ? (
        <Text style="small" color="textFaint" lines={1}>
          {bits.join("  ")}
        </Text>
      ) : null}
    </Row>
  );
}

/** A bare icon button with its action as the tooltip. */
export function Icon({ glyph, tip, on, payload, tile }: { glyph: string; tip: string; on: string; payload?: unknown; tile?: boolean }) {
  const b = (
    <Button onPress={on} payload={payload} tooltip={tip}>
      {glyph}
    </Button>
  );
  return tile ? (
    <Row padding={1} radius={6} stroke="hairline" strokeWidth={1}>
      {b}
    </Row>
  ) : (
    b
  );
}

export function Progress({ done, total, width }: { done: number; total: number; width: number }) {
  const f = total > 0 ? Math.max(0, Math.min(1, done / total)) : 0;
  return (
    <Row gap={0} width={width} height={3} fill="hairline" radius={2}>
      <Shape kind="capsule" width={Math.max(2, Math.round(width * f))} height={3} fill="working" />
      <Spacer />
    </Row>
  );
}

export function SectionHead({ id, title, count, folded }: { id: string; title: string; count: number; folded: boolean }) {
  return (
    <Row key={`sec:${id}`} pointer gap={6} padding={{ top: 6, bottom: 2 }} tooltip={folded ? "Unfold" : "Fold"}>
      <Text style="small" color="textFaint" width={10}>
        {folded ? "▸" : "▾"}
      </Text>
      <Text style="section" color="textMuted">
        {title}
      </Text>
      <Text style="small" color="textFaint">
        {String(count)}
      </Text>
      <Spacer />
    </Row>
  );
}

export function Pill({ text, tone }: { text: string; tone: Tone }) {
  return (
    <Text style="small" color={color(tone)} padding={{ x: 6, y: 1 }} radius={6} stroke={color(tone)} strokeWidth={1}>
      {text}
    </Text>
  );
}

export { Stack };
