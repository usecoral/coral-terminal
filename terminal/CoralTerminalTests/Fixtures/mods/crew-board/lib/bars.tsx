// The olive top bar, the van's rail and the paper-tape pane headers.
import { Stack, Row, Text, Toggle, Button, Spacer, Shape } from "coral/jsx";
import { C, Phone, Pin } from "./art.js";
import { roleFor } from "./model.js";
import type { Board } from "./model.js";

export function TopBar({ board, still, motion }: { board: Board; still: boolean; motion: boolean }) {
  const needs = board.requests.length;
  return (
    <Row height={58} gap={12} padding={{ leading: 86, trailing: 12 }} grow label="The Crew Board top bar">
      <Stack gap={1} align="start">
        <Text size={16} weight="bold" color={C.paper}>THE CREW BOARD</Text>
        <Text size={10} color="#c9c4a2">
          {board.jobs.length} {board.jobs.length === 1 ? "JOB" : "JOBS"} · {board.crew} CREW
        </Text>
      </Stack>
      <Spacer grow />
      <Row gap={6} tooltip={needs > 0 ? `${needs} on the desk: look down` : "The burner phone is quiet"}>
        <Phone ringing={needs > 0} />
        <Stack gap={0} align="start" width={92}>
          {needs > 0 ? (
            <Text size={11} weight="bold" color="#ff8a80" frames={motion ? ["RING", "RING RING"] : undefined} interval={800} label="Ringing">
              RING
            </Text>
          ) : (
            <Text size={11} weight="bold" color="#c9c4a2">QUIET</Text>
          )}
          <Text size={10} color="#c9c4a2">{needs > 0 ? `${needs} · LOOK DOWN` : "BURNER"}</Text>
        </Stack>
      </Row>
      <Toggle label="Still" value={still} onChange="still" />
      <Text size={10} color="#c9c4a2">STILL</Text>
    </Row>
  );
}

export function Rail({ name }: { name: string }) {
  return (
    <Row height={31} gap={8} padding={{ x: 10 }} fill={C.olive} grow label="The Van">
      <Shape kind="capsule" width={22} height={10} fill={C.brass} decorative />
      <Text size={11} weight="bold" color={C.paper}>THE VAN</Text>
      <Text size={10} color="#c9c4a2" lines={1}>{name || "no tab open"}</Text>
      <Spacer grow />
      <Text size={10} color="#c9c4a2">LIVE</Text>
    </Row>
  );
}

const STATUS: Record<string, string> = { working: "ON THE JOB", done: "GOT THE GOODS", needsYou: "NEEDS YOU", idle: "LAYING LOW" };
const STATUS_COLOR: Record<string, string> = { working: "#2f5d8a", done: C.green, needsYou: C.red, idle: C.inkSoft };

export function Tape({ pane }: { pane: Coral.Pane }) {
  const shell = !pane.agent || pane.agent === "shell" || !STATUS[pane.status];
  const title = (pane.title || "").trim() || pane.name;
  return (
    <Row height={31} gap={8} padding={{ x: 8 }} fill={C.tape} grow tooltip={`${title} · ${pane.name}`.slice(0, 200)}>
      {pane.focused ? <Pin color={C.brass} size={10} /> : <Shape kind="circle" width={6} height={6} fill="#00000035" decorative />}
      <Text size={10} weight="bold" color={C.ink} lines={1}>{shell ? "SHELL" : roleFor(pane.tab)}</Text>
      {!pane.compact && <Text size={11} color={C.ink} lines={1}>{title}</Text>}
      <Spacer grow />
      {!shell && <Text size={10} weight="bold" color={STATUS_COLOR[pane.status] as `#${string}`} lines={1}>{STATUS[pane.status]}</Text>}
      {pane.changes && !pane.compact && <Text size={10} font="mono" color={C.inkSoft}>{pane.changes}</Text>}
      {pane.switches && (
        <Button label={pane.face === "chat" ? "Show terminal" : "Show chat"} action={{ action: "agent.face" }}>
          {pane.face === "chat" ? "Terminal" : "Chat"}
        </Button>
      )}
    </Row>
  );
}
