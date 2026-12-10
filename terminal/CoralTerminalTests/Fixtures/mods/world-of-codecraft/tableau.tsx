// The districts column: one heraldic card per space, with its quests and heroes.

import { Stack, Row, Layer, Text, Spacer, Scroll, Button, Shape } from "coral/jsx";
import { run } from "coral/host";
import { Paint } from "./paint.js";
import { drawHero } from "./sprites.js";
import { C, hash, heroOf, roman, words, langOf, type Words } from "./kit.js";

const CLOTH = ["#8c2a2a", "#2f5a9a", "#3f7a3a", "#6a3fb5", "#8a5a2b", "#2a6a6a", "#7a2a5a"];
const CHARGES: string[][] = [
  ["0000110000", "0000110000", "0011111100", "1111111111", "0111111110", "0011111100", "0011001100", "0110000110"], // star
  ["0001111000", "0001111000", "1111111111", "1111111111", "0001111000", "0001111000", "0001111000", "0001111000"], // cross
  ["0000110000", "0001111000", "0011001100", "0110000110", "1100110011", "1001111001", "0011001100", "0110000110"], // chevrons
  ["1010110101", "1111111111", "0111111110", "0110110110", "0110110110", "0111111110", "0111001110", "0111001110"], // tower
  ["0001111000", "0011000000", "0110000000", "0110000000", "0110000000", "0110000000", "0011000000", "0001111000"], // crescent
  ["1111111100", "1111111100", "0001100000", "0001100000", "0001100000", "0001100000", "0001100000", "0001100000"], // hammer
];

function banner(seed: string) {
  const h = hash(seed);
  const p = new Paint(26, 36);
  const cloth = CLOTH[h % CLOTH.length];
  p.r(0, 0, 26, 3, "#7a4f26");
  p.r(2, 3, 22, 26, cloth);
  p.r(2, 29, 9, 3, cloth); p.r(15, 29, 9, 3, cloth);
  p.r(2, 32, 5, 3, cloth); p.r(19, 32, 5, 3, cloth);
  p.r(2, 3, 22, 1, "#00000040");
  p.r(3, 5, 1, 22, "#ffffff22");
  const ch = CHARGES[(h >>> 7) % CHARGES.length];
  ch.forEach((row, j) => { for (let i = 0; i < row.length; i++) if (row[i] === "1") p.r(3 + i * 2, 9 + j * 2, 2, 2, C.gold); });
  return <Layer width={26} height={36} label="banner">{p.nodes("bn")}</Layer>;
}

function face(id: string, agent: string, kind: string) {
  const p = new Paint(22, 22);
  drawHero(p, -1, 3, 2, heroOf(id, agent, kind), "stand");
  return <Layer width={22} height={22} fill="#3a2716" radius={2} label="portrait">{p.nodes("f")}</Layer>;
}

/** A row that is pressed as a whole: the look below, a nearly clear button over it. */
function Pressable(p: { k: string; label: string; onPress: string; payload: unknown; height: number; children?: any }) {
  return (
    <Layer key={p.k} grow height={p.height}>
      {p.children}
      <Button label={p.label} onPress={p.onPress} payload={p.payload} grow height={p.height} opacity={0.02} />
    </Layer>
  );
}

function chip(text: string, n: number, c: string, k: string) {
  if (!n) return null;
  return (
    <Row key={k} gap={4} padding={{ x: 6, y: 2 }} fill={(c + "33") as any} stroke={c as any} strokeWidth={1} radius={8}>
      <Text size={10} weight="semibold" color={c as any} lines={1}>{`${n} ${text}`}</Text>
    </Row>
  );
}

interface Space { id: string; name: string; open: boolean; tabs: { id: string; name: string; title: string; agent: string; kind: string; status: string | null; open: boolean }[] }

function spacesOf(d: any): Space[] {
  if (d.props && d.props.demo) {
    const t = (id: string, name: string, agent: string, status: string | null, title: string, open = false, kind = "agent") => ({ id, name, agent, kind, status, title, open });
    return [
      { id: "d1", name: "citadel", open: true, tabs: [t("demo-1", "Claude 1", "claudeCode", "working", "Refactor the spell book", true), t("demo-3", "Claude 2", "claudeCode", "needsYou", "Review the migration"), t("demo-7", "zsh", "shell", null, "~/citadel", false, "terminal")] },
      { id: "d2", name: "harbour", open: false, tabs: [t("demo-2", "Codex 1", "codex", "working", "Forge the API client"), t("demo-4", "OpenCode 1", "openCode", "done", "Tend the test fields")] },
      { id: "d3", name: "old-mill", open: false, tabs: [t("demo-5", "Gemini 1", "gemini", "idle", ""), t("demo-6", "Copilot 1", "copilot", "working", "Trade in dependencies")] },
    ];
  }
  const ws = d.ws as Coral.Workspace | null;
  if (ws && Array.isArray(ws.projects) && ws.projects.length) {
    return ws.projects.map((p) => ({
      id: p.id, name: p.name, open: p.open,
      tabs: (p.tabs || []).map((t) => ({ id: t.id, name: t.name, title: t.title, agent: t.agent, kind: t.kind, status: t.status, open: t.open })),
    }));
  }
  const ag = (d.agents || []) as Coral.Agent[];
  return [{ id: "", name: (d.project && d.project.name) || "Valbrume", open: true, tabs: ag.map((a, i) => ({ id: a.id, name: a.name, title: a.title, agent: a.agent, kind: a.agent === "shell" ? "terminal" : "agent", status: a.status, open: i === 0 })) }];
}

function card(s: Space, i: number, T: Words) {
  const heroes = s.tabs.filter((t) => t.kind !== "terminal");
  const count = (st: string) => heroes.filter((t) => t.status === st).length;
  const quests = count("working");
  const help = count("needsYou");
  const frame = help ? C.ruby : s.open ? C.gold : C.iron;
  return (
    <Stack key={"c" + s.id} grow gap={6} padding={8} fill={(s.open ? "#2a1e14" : "#211813") as any} stroke={frame as any} strokeWidth={s.open || help ? 2 : 1} radius={4}>
      <Pressable k={"h" + s.id} label={`${roman(i + 1)} · ${s.name}`} onPress="space" payload={s.id} height={38}>
        <Row grow height={38} gap={8} padding={0}>
          {banner(s.id || s.name)}
          <Stack grow gap={1} padding={0} align="start">
            <Text size={13} weight="bold" color={C.cream as any} lines={1}>{`${roman(i + 1)} · ${s.name}`}</Text>
            <Text size={10} color={C.muted as any} lines={1}>{`${T.sessions(s.tabs.length)} · ${T.heroesN(heroes.length)}`}</Text>
          </Stack>
          <Stack width={26} height={26} radius={13} padding={0} gap={0} fill={"#6a4a14" as any} stroke={C.gold as any} strokeWidth={2} align="center" tooltip={`${quests} ${T.onQuest}`}>
            <Spacer />
            <Text size={11} weight="bold" color={C.goldHi as any} lines={1}>{String(quests)}</Text>
            <Spacer />
          </Stack>
        </Row>
      </Pressable>
      {(quests || help || count("idle") || count("done")) ? (
        <Row grow gap={4} padding={0}>
          {chip(T.onQuest, quests, "#7fe08a", "q")}
          {chip(T.resting, count("idle"), "#c9b07a", "r")}
          {chip(T.needHelp, help, "#ff6070", "h")}
          {chip(T.toTurnIn, count("done"), "#f0c040", "d")}
          <Spacer />
        </Row>
      ) : null}
      {s.tabs.slice(0, 12).map((t) => {
        const gem = t.status === "needsYou" ? "#ff4050" : t.status === "working" ? "#7fe08a" : t.status === "done" ? "#f0c040" : "#8a785c";
        return (
          <Pressable k={"t" + t.id} label={t.name} onPress="tab" payload={t.id} height={26}>
            <Row grow height={26} gap={6} padding={{ x: 4 }} fill={(t.open ? "#4a3520" : "#00000000") as any} radius={3}>
              {face(t.id, t.agent, t.kind)}
              <Text size={11} weight={t.open ? "bold" : "regular"} color={(t.open ? C.goldHi : C.cream) as any} lines={1}>{t.name}</Text>
              <Text size={10} color={C.faint as any} lines={1}>{t.title}</Text>
              <Spacer />
              {t.status && <Shape kind="circle" width={7} height={7} fill={gem as any} decorative />}
            </Row>
          </Pressable>
        );
      })}
    </Stack>
  );
}

export function tableauView(d: any) {
  const T = words(langOf(d.props || {}, d.shared));
  const spaces = spacesOf(d);
  const sessions = spaces.reduce((n, s) => n + s.tabs.length, 0);
  return (
    <Stack key="tableau" grow gap={8} padding={10} fill="#16100d" stroke={C.iron as any} strokeWidth={2} radius={4}>
      <Row grow height={22} gap={8} padding={0}>
        <Text size={15} weight="bold" color={C.gold as any} lines={1}>{T.districts}</Text>
        <Spacer />
        <Text size={11} color={C.muted as any} lines={1}>{T.sessions(sessions)}</Text>
      </Row>
      <Shape width={240} height={1} fill="#5a4020" decorative />
      <Scroll grow gap={8} padding={0}>
        {spaces.slice(0, 16).map((s, i) => card(s, i, T))}
      </Scroll>
      <Row grow gap={6} padding={0}>
        <Button label={T.newQuest} onPress="quest" />
        <Button label={T.newDistrict} onPress="district" />
        <Spacer />
      </Row>
    </Stack>
  );
}

export function tableauEvent(name: string, payload: any, d: any) {
  if (name === "space" && payload) run("project.switch", { project: payload });
  if (name === "tab" && payload) run("tab.focus", { tab: payload });
  if (name === "quest") {
    const ws = d.ws as Coral.Workspace | null;
    const open = ws && ws.projects ? ws.projects.find((p) => p.open) : null;
    run("tab.new", open ? { project: open.id } : {});
  }
  if (name === "district") run("project.add", {});
  return undefined;
}
