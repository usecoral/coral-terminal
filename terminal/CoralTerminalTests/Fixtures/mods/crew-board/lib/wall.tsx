// The cork wall (blueprints, index cards, photos), the compact roster and The Boss's Desk.
import { Stack, Row, Layer, Text, Shape, Image, Button, Loop, Spacer } from "coral/jsx";
import { C, Pin, Silhouette } from "./art.js";
import { ASK_WORDS, age, identity, program } from "./model.js";
import type { Board, Photo } from "./model.js";
import {
  BP_HEAD, BP_PAD, CARD_GAP, CARD_HEAD, CARD_PAD, DESK_HEAD, DGAP, DPAD, JOB_GAP, MORE_H, PAD, PHOTO_GAP, REQ_H, ROW_H, WALL_HEAD,
} from "./geometry.js";
import type { CardBox, JobBox, Plan, ReqBox, RosterRow } from "./geometry.js";

type Look = { motion: boolean; now: number | null };

const CAPTION: Record<string, string> = {
  working: "ON THE JOB",
  done: "GOT THE GOODS",
  needsYou: "NEEDS YOU",
  idle: "LAYING LOW",
  unavailable: "UNAVAILABLE",
};
const CAPTION_COLOR: Record<string, string> = {
  working: "#2f5d8a",
  done: C.green,
  needsYou: C.red,
  idle: C.inkSoft,
  unavailable: C.gray,
};

function PhotoCard({ photo, w, h, img, look }: { photo: Photo; w: number; h: number; img: number; look: Look }) {
  const tip = identity(photo);
  if (photo.mood === "needsYou") {
    // The photo went to the desk: an empty red pin keeps its place.
    return (
      <Stack key={photo.key} width={w} height={h} align="center" gap={4} padding={{ top: 4 }} radius={2} stroke="#00000040" strokeWidth={1} tooltip={tip}>
        <Pin color={C.red} />
        <Spacer grow />
        <Text size={10} weight="bold" color={C.red} lines={1}>ON THE DESK</Text>
        <Text size={10} color={C.ink} lines={1} padding={{ x: 3, bottom: 6 }}>{photo.role}</Text>
      </Stack>
    );
  }
  const iw = w - 8;
  const back = photo.mood === "idle";
  const picture = back ? (
    <Stack width={iw} height={img} fill={C.paperDim} align="center" gap={2} padding={{ top: 6 }}>
      <Text size={10} weight="bold" color={C.inkSoft} lines={1}>{photo.role}</Text>
      <Text size={10} font="mono" color={C.inkSoft} lines={1}>{photo.address}</Text>
      <Spacer grow />
    </Stack>
  ) : (
    <Layer width={iw} height={img} fill={C.photo}>
      <Silhouette w={iw} h={img} />
      {photo.mood === "done" && (
        <Text key="stamp" size={img > 40 ? 13 : 10} weight="bold" color={C.green} stroke={C.green} strokeWidth={2} radius={2} padding={{ x: 4, y: 1 }} fill="#f0e5c9cc" transition={look.motion ? "spring" : undefined}>
          CLEAN
        </Text>
      )}
    </Layer>
  );
  const body = (
    <Stack width={w} height={h} fill={C.paper} padding={4} gap={2} radius={2} shadow={2} align="start" opacity={photo.mood === "unavailable" ? 0.45 : 1} tooltip={tip}
      menu={photo.remembered ? [{ label: "Burn It", onPress: "burn", payload: photo.tab, destructive: true }] : undefined}>
      {picture}
      <Text size={10} weight="bold" color={C.ink} lines={1}>{photo.role}</Text>
      <Text size={10} color={C.ink} lines={1}>{photo.title}</Text>
      <Text size={10} weight="bold" color={CAPTION_COLOR[photo.mood] as `#${string}`} lines={1}>{CAPTION[photo.mood]}</Text>
      <Spacer grow />
    </Stack>
  );
  if (photo.mood === "working" && look.motion) {
    return <Loop key={photo.key} property="x" from={-2} to={2} period={2400}>{body}</Loop>;
  }
  return <Stack key={photo.key} width={w} height={h}>{body}</Stack>;
}

function IndexCard({ box, look }: { box: CardBox; look: Look }) {
  const { card, size } = box;
  const rows: CardBox["photos"][] = [];
  for (const p of box.photos) {
    const last = rows[rows.length - 1];
    if (last && last[0].y === p.y) last.push(p);
    else rows.push([p]);
  }
  const settled = card.settled && card.photos.length > 0;
  return (
    <Stack key={card.key} width={box.w} height={box.h} fill="#fbf7ea" radius={2} shadow={2} gap={0} align="start" tooltip={`${card.name} · ${card.photos.length} crew`}>
      <Row width={box.w} height={CARD_HEAD} gap={6} padding={{ x: 6 }} fill="#f3ead2" stroke="#c76b6b55" strokeWidth={1}>
        {card.active ? <Pin color={C.brass} size={11} /> : <Shape kind="circle" width={6} height={6} fill="#00000030" decorative />}
        <Text size={11} weight="bold" color={C.ink} lines={1}>{card.name}</Text>
        <Spacer grow />
        {settled && (
          <Text size={10} weight="bold" color={C.red} stroke={C.red} strokeWidth={1} radius={2} padding={{ x: 3 }}>FILED</Text>
        )}
      </Row>
      {rows.length > 0 && (
        <Stack gap={PHOTO_GAP} padding={CARD_PAD} align="start">
          {rows.map((r, i) => (
            <Row key={`r${i}`} gap={PHOTO_GAP} align="start">
              {r.map((p) => <PhotoCard key={p.photo.key} photo={p.photo} w={p.w} h={p.h} img={size.img} look={look} />)}
            </Row>
          ))}
        </Stack>
      )}
      {box.moreBox && (
        <Row width={box.w} height={MORE_H} padding={{ x: 8 }}>
          <Text size={10} weight="bold" color="#2f5d8a">{box.expanded ? "− show fewer" : `+${box.more} more`}</Text>
          <Spacer grow />
        </Row>
      )}
      <Spacer grow />
    </Stack>
  );
}

function Blueprint({ box, look }: { box: JobBox; look: Look }) {
  const { job } = box;
  return (
    <Layer key={job.id + (box.cont ? "+" : "")} width={box.w} height={box.h} radius={3} stroke={C.blueEdge} strokeWidth={2} fill={C.blue} shadow={4}>
      <Image src="assets/blueprint.png" fit="cover" width={box.w} height={box.h} decorative />
      <Stack width={box.w} height={box.h} gap={0} align="start">
        <Row width={box.w} height={BP_HEAD} gap={8} padding={{ x: 10 }}>
          <Text size={13} weight="bold" color={C.chalk} lines={1}>{job.name.toUpperCase()}{box.cont ? " (CONT.)" : ""}</Text>
          {job.branch && <Text size={10} font="mono" color="#a9c2bf" lines={1}>⎇ {job.branch}</Text>}
          <Spacer grow />
          <Text size={10} color="#a9c2bf">{job.crew} CREW</Text>
        </Row>
        <Stack gap={CARD_GAP} padding={{ x: BP_PAD, y: BP_PAD }} align="start">
          {box.cards.map((c) => <IndexCard key={c.card.key} box={c} look={look} />)}
        </Stack>
        <Spacer grow />
      </Stack>
    </Layer>
  );
}

function WallPage({ plan, look }: { plan: Plan; look: Look }) {
  // Rows of blueprints, in the plan's order and places.
  const rows: JobBox[][] = [];
  for (const j of plan.jobs) {
    const last = rows[rows.length - 1];
    if (last && last[0].y === j.y) last.push(j);
    else rows.push([j]);
  }
  return (
    <Stack width={plan.W} height={plan.wallH} gap={JOB_GAP} padding={{ x: PAD, top: PAD }} align="start">
      {rows.map((r, i) => {
        const next = rows[i + 1];
        const rowH = next ? next[0].y - r[0].y - JOB_GAP : Math.max(...r.map((j) => j.h));
        const cells = [];
        for (let c = 0; c < plan.cols; c++) {
          const j = r.find((b) => b.col === c);
          cells.push(j ? <Blueprint key={j.job.id} box={j} look={look} /> : <Stack key={`e${c}`} width={plan.colW} height={1} />);
        }
        return <Row key={`row${i}`} height={rowH} gap={JOB_GAP} align="start">{cells}</Row>;
      })}
      {plan.jobs.length === 0 && (
        <Text size={13} color={C.ink} padding={20}>The wall is bare: no agents are on a job yet.</Text>
      )}
      <Spacer grow />
    </Stack>
  );
}

const DOT: Record<string, string> = { working: "#3f7cc0", done: C.green, needsYou: C.red, idle: C.gray, unavailable: "#b0aca4" };

function Roster({ plan }: { plan: Plan }) {
  const line = (r: RosterRow, i: number) => {
    if (r.kind === "job") {
      return (
        <Row key={`j${i}${r.job.id}`} width={plan.W - 16} height={ROW_H} gap={6} padding={{ x: 6 }} fill={C.blue} radius={2}>
          <Text size={11} weight="bold" color={C.chalk} lines={1}>{r.job.name.toUpperCase()}</Text>
          {r.job.branch && <Text size={10} font="mono" color="#a9c2bf" lines={1}>⎇ {r.job.branch}</Text>}
          <Spacer grow />
          <Text size={10} color="#a9c2bf">{r.job.crew} CREW</Text>
        </Row>
      );
    }
    if (r.kind === "card" && r.card) {
      return (
        <Row key={`c${i}${r.card.key}`} width={plan.W - 16} height={ROW_H} gap={6} padding={{ x: 12 }} fill="#f3ead2">
          {r.card.active ? <Pin color={C.brass} size={9} /> : <Shape kind="circle" width={5} height={5} fill="#00000040" decorative />}
          <Text size={11} weight="bold" color={C.ink} lines={1}>{r.card.name}</Text>
          <Spacer grow />
          {r.card.settled && r.card.photos.length > 0 && <Text size={10} weight="bold" color={C.red}>FILED</Text>}
        </Row>
      );
    }
    const p = r.photo as Photo;
    return (
      <Row key={`p${i}${p.key}`} width={plan.W - 16} height={ROW_H} gap={6} padding={{ x: 22 }} fill={C.paper} opacity={p.mood === "unavailable" ? 0.5 : 1} tooltip={identity(p)}
        menu={p.remembered ? [{ label: "Burn It", onPress: "burn", payload: p.tab, destructive: true }] : undefined}>
        {p.mood === "needsYou" ? <Pin color={C.red} size={8} /> : <Shape kind="circle" width={7} height={7} fill={DOT[p.mood] as `#${string}`} decorative />}
        <Text size={10} weight="bold" color={C.ink} lines={1}>{p.role}</Text>
        <Text size={10} color={C.ink} lines={1}>{p.title}</Text>
        <Spacer grow />
        <Text size={10} weight="bold" color={CAPTION_COLOR[p.mood] as `#${string}`} lines={1}>{p.mood === "needsYou" ? "ON THE DESK" : CAPTION[p.mood]}</Text>
      </Row>
    );
  };
  return (
    <Stack width={plan.W} height={plan.wallH} gap={0} padding={{ x: 8, top: 4 }} align="start">
      {plan.roster.map(line)}
      {plan.roster.length === 0 && <Text size={12} color={C.ink} padding={12}>No crew on the wall yet.</Text>}
      <Spacer grow />
    </Stack>
  );
}

function Request({ box, now }: { box: ReqBox; now: number | null }) {
  const p = box.photo;
  const a = age(p.since, now);
  return (
    <Row key={p.key} width={box.w} height={REQ_H} gap={8} padding={{ x: 8 }} fill={C.paper} radius={3} shadow={3} tooltip={identity(p)}>
      <Stack width={38} height={48} fill={C.photo} radius={2} align="center" decorative>
        <Silhouette w={38} h={48} />
      </Stack>
      <Stack gap={2} align="start" grow>
        <Row gap={6}>
          <Text size={10} weight="bold" color={C.red} lines={1}>NEEDS YOU</Text>
          {p.ask && <Text size={10} weight="bold" color={C.ink} lines={1}>{ASK_WORDS[p.ask] || p.ask.toUpperCase()}</Text>}
          <Spacer grow />
          {a && <Text size={10} color={C.inkSoft} lines={1}>{a}</Text>}
        </Row>
        <Text size={11} weight="bold" color={C.ink} lines={1}>{p.title}</Text>
        <Text size={10} color={C.inkSoft} lines={1}>{p.projectName} › {p.cardName} · {p.role}</Text>
        <Text size={10} font="mono" color={C.inkSoft} lines={1}>{p.address} · {program(p.agent)}</Text>
      </Stack>
    </Row>
  );
}

function Desk({ plan, board, look }: { plan: Plan; board: Board; look: Look }) {
  const rows: ReqBox[][] = [];
  for (const r of plan.reqs) {
    const last = rows[rows.length - 1];
    if (last && last[0].y === r.y) last.push(r);
    else rows.push([r]);
  }
  const overflow = plan.deskTotalRows > plan.deskRows;
  return (
    <Stack width={plan.W} height={plan.deskH} fill={C.desk} stroke={C.deskEdge} strokeWidth={2} gap={0} align="start" label="The Boss's Desk">
      <Row width={plan.W} height={DESK_HEAD} gap={8} padding={{ x: 12 }}>
        <Text size={12} weight="bold" color={C.paper}>THE BOSS'S DESK</Text>
        <Text size={10} color="#c9b98f" grow>{board.requests.length === 0 ? "nothing waiting" : `${board.requests.length} waiting on you`}</Text>
        {overflow && <Text size={10} color="#c9b98f">{plan.deskOffset + 1}–{Math.min(plan.deskTotalRows, plan.deskOffset + plan.deskRows)} of {plan.deskTotalRows} rows</Text>}
        {overflow && <Button label="Scroll the desk up" onPress="deskUp" disabled={plan.deskOffset === 0}>▲</Button>}
        {overflow && <Button label="Scroll the desk down" onPress="deskDown" disabled={plan.deskOffset + plan.deskRows >= plan.deskTotalRows}>▼</Button>}
      </Row>
      <Stack gap={DGAP} padding={{ x: DPAD, y: DPAD }} align="start">
        {rows.map((r, i) => (
          <Row key={`d${i}`} gap={DGAP} align="start">{r.map((b) => <Request key={b.photo.key} box={b} now={look.now} />)}</Row>
        ))}
        {board.requests.length === 0 && <Text size={11} color="#c9b98f">No one needs you. The crew is handling it.</Text>}
      </Stack>
      <Spacer grow />
    </Stack>
  );
}

export function Wall({ plan, board, look }: { plan: Plan; board: Board; look: Look }) {
  return (
    <Layer key="board" width={plan.W} height={plan.H} pointer onWheel="wheel" label="The Crew Board">
      <Stack width={plan.W} height={plan.H} gap={0} align="start">
        <Row width={plan.W} height={WALL_HEAD} gap={8} padding={{ x: PAD }} fill="#00000038" grow>
          <Text size={12} weight="bold" color="#fff4dc">{plan.compact ? "THE ROSTER" : "THE WALL"}</Text>
          <Text size={10} color="#f3e6c8">{board.jobs.length} jobs · {board.crew} crew</Text>
          <Spacer grow />
          {plan.pages > 1 && <Text size={10} color="#f3e6c8">page {plan.page + 1}/{plan.pages}</Text>}
          {plan.pages > 1 && <Button label="Previous wall page" onPress="pagePrev" disabled={plan.page === 0}>◀</Button>}
          {plan.pages > 1 && <Button label="Next wall page" onPress="pageNext" disabled={plan.page >= plan.pages - 1}>▶</Button>}
          <Button label={plan.folded ? "Unfold Wall" : "Fold Wall"} onPress="fold">{plan.folded ? "Unfold Wall" : "Fold Wall"}</Button>
        </Row>
        {plan.compact ? <Roster plan={plan} /> : <WallPage plan={plan} look={look} />}
        <Desk plan={plan} board={board} look={look} />
      </Stack>
      {plan.strings && (
        <Shape kind="path" width={plan.W} height={plan.H} d={plan.strings} stroke={C.red} strokeWidth={2} decorative />
      )}
    </Layer>
  );
}
