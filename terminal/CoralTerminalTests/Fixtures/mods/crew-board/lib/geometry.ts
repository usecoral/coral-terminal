// Plans every box of the wall and the desk in points, so drawing, clicks and strings agree.
import type { Board, Card, Job, Photo } from "./model.js";

export const WALL_HEAD = 34;
export const PAD = 12;
export const JOB_GAP = 12;
export const BP_HEAD = 30;
export const BP_PAD = 8;
export const CARD_HEAD = 24;
export const CARD_PAD = 6;
export const CARD_GAP = 8;
export const PHOTO_GAP = 6;
export const MORE_H = 22;
export const BIG = { w: 92, h: 126, img: 56 };
export const SMALL = { w: 64, h: 104, img: 36 };
export const DESK_HEAD = 30;
export const DPAD = 10;
export const DGAP = 10;
export const REQ_H = 64;
export const ROW_H = 24;
export const COMPACT_W = 340;
const SHOWN = 8;
const MIN_COL = 196;

export type Box = { x: number; y: number; w: number; h: number };
export type PhotoBox = Box & { photo: Photo };
export type CardBox = Box & { card: Card; size: typeof BIG; photos: PhotoBox[]; more: number; moreBox: Box | null; expanded: boolean };
export type JobBox = Box & { job: Job; col: number; cont: boolean; cards: CardBox[] };
export type ReqBox = Box & { photo: Photo };
export type RosterRow = { y: number; kind: "job" | "card" | "photo"; job: Job; card?: Card; photo?: Photo };

export type Plan = {
  W: number;
  H: number;
  compact: boolean;
  folded: boolean;
  wallH: number;
  cols: number;
  colW: number;
  page: number;
  pages: number;
  jobs: JobBox[];
  roster: RosterRow[];
  rosterTotal: number;
  rosterOffset: number;
  deskTop: number;
  deskH: number;
  deskCols: number;
  deskRows: number;
  deskOffset: number;
  deskTotalRows: number;
  reqs: ReqBox[];
  strings: string;
  pins: { x: number; y: number }[];
};

export type View = { page: number; desk: number; list: number; expanded: Record<string, boolean>; folded: boolean; narrow: boolean };

function cardPlan(card: Card, w: number, size: typeof BIG, small: boolean, expanded: boolean, maxH: number) {
  const inner = w - CARD_PAD * 2;
  let perRow = Math.max(1, Math.floor((inner + PHOTO_GAP) / (size.w + PHOTO_GAP)));
  if (small) perRow = Math.min(perRow, 3);
  const n = card.photos.length;
  let shown = expanded ? n : Math.min(n, SHOWN);
  const rowsFor = (k: number) => Math.ceil(k / perRow);
  const heightFor = (k: number, more: boolean) =>
    CARD_HEAD + (k > 0 ? CARD_PAD * 2 + rowsFor(k) * size.h + (rowsFor(k) - 1) * PHOTO_GAP : 0) + (more ? MORE_H : 0);
  while (shown > 0 && heightFor(shown, shown < n || expanded) > maxH) shown = Math.max(0, (rowsFor(shown) - 1) * perRow);
  const more = n - shown;
  const hasMore = more > 0 || (expanded && n > SHOWN);
  return { perRow, shown, more, h: heightFor(shown, hasMore), hasMore };
}

function jobSize(job: Job, forceSmall: boolean): { size: typeof BIG; small: boolean } {
  const small = forceSmall || job.crew > SHOWN;
  return { size: small ? SMALL : BIG, small };
}

type Segment = { job: Job; cards: Card[]; cont: boolean; h: number };

// Splits a job's cards into chunks that each fit one page; the next chunk repeats the last card.
function chunks(job: Job, w: number, small: boolean, view: View, wallH: number): Segment[] {
  const { size } = jobSize(job, small);
  const cw = w - BP_PAD * 2;
  const limit = wallH - BP_HEAD - BP_PAD * 2 - PAD;
  const heights = job.cards.map((c) => cardPlan(c, cw, size, size === SMALL, !!view.expanded[c.key], limit).h);
  const out: Segment[] = [];
  let start = 0;
  while (start < job.cards.length) {
    let end = start;
    let h = BP_HEAD + BP_PAD * 2;
    while (end < job.cards.length && (end === start || h + CARD_GAP + heights[end] <= wallH - PAD)) {
      h += (end > start ? CARD_GAP : 0) + heights[end];
      end++;
    }
    out.push({ job, cards: job.cards.slice(start, end), cont: start > 0, h });
    if (end >= job.cards.length) break;
    start = end - start > 1 ? end - 1 : end;
  }
  if (out.length === 0) out.push({ job, cards: [], cont: false, h: BP_HEAD + BP_PAD * 2 });
  return out;
}

function pagesFor(board: Board, W: number, wallH: number, small: boolean, view: View) {
  const cols = Math.max(1, Math.min(3, board.jobs.length, Math.floor((W - PAD * 2 + JOB_GAP) / (MIN_COL + JOB_GAP))));
  const colW = Math.floor((W - PAD * 2 - JOB_GAP * (cols - 1)) / cols);
  const pages: { segs: Segment[]; col: number; top: number; rowH: number }[][] = [];
  let page: { segs: Segment[]; col: number; top: number; rowH: number }[] = [];
  let used = PAD;
  for (let i = 0; i < board.jobs.length; i += cols) {
    const rowJobs = board.jobs.slice(i, i + cols);
    const parts = rowJobs.map((j) => chunks(j, colW, small, view, wallH));
    const n = Math.max(...parts.map((p) => p.length));
    for (let k = 0; k < n; k++) {
      const segs = parts.map((p) => p[k]).filter(Boolean);
      const rowH = Math.max(...segs.map((s) => s.h));
      if (page.length > 0 && used + rowH > wallH) {
        pages.push(page);
        page = [];
        used = PAD;
      }
      segs.forEach((s) => page.push({ segs: [s], col: rowJobs.indexOf(s.job), top: used, rowH }));
      used += rowH + JOB_GAP;
    }
  }
  if (page.length > 0) pages.push(page);
  return { pages, colW, cols };
}

export function plan(board: Board, W: number, H: number, windowW: number, view: View): Plan {
  const compact = view.folded || (windowW > 0 && windowW < 1200) || W < 300;
  const deskH = compact ? Math.round(Math.min(Math.max(H * 0.45, 200), 380)) : Math.round(Math.min(Math.max(H * 0.32, 170), 300));
  let wallH = H - deskH - WALL_HEAD;
  const out: Plan = {
    W, H, compact, folded: view.folded, wallH, cols: 1, colW: W, page: 0, pages: 1, jobs: [], roster: [], rosterTotal: 0, rosterOffset: 0,
    deskTop: H - deskH, deskH, deskCols: 1, deskRows: 1, deskOffset: 0, deskTotalRows: 0, reqs: [], strings: "", pins: [],
  };
  // Short wall space folds the wall into the roster on its own.
  if (!compact && wallH < 150) out.compact = true;

  if (out.compact) {
    const rows: RosterRow[] = [];
    for (const job of board.jobs) {
      rows.push({ y: 0, kind: "job", job });
      for (const card of job.cards) {
        rows.push({ y: 0, kind: "card", job, card });
        for (const photo of card.photos) rows.push({ y: 0, kind: "photo", job, card, photo });
      }
    }
    const fit = Math.max(1, Math.floor((wallH - 8) / ROW_H));
    out.rosterTotal = rows.length;
    out.rosterOffset = Math.max(0, Math.min(view.list, rows.length - fit));
    out.pages = Math.max(1, Math.ceil(rows.length / fit));
    out.page = Math.floor(out.rosterOffset / fit);
    out.roster = rows.slice(out.rosterOffset, out.rosterOffset + fit).map((r, i) => ({ ...r, y: WALL_HEAD + 4 + i * ROW_H }));
  } else {
    let small = false;
    let laid = pagesFor(board, W, wallH, false, view);
    if (laid.pages.length > 1) {
      small = true;
      laid = pagesFor(board, W, wallH, true, view);
    }
    out.cols = laid.cols;
    out.colW = laid.colW;
    out.pages = Math.max(1, laid.pages.length);
    out.page = Math.max(0, Math.min(view.page, out.pages - 1));
    const page = laid.pages[out.page] || [];
    for (const item of page) {
      const seg = item.segs[0];
      const x = PAD + item.col * (laid.colW + JOB_GAP);
      const y = WALL_HEAD + item.top;
      const { size } = jobSize(seg.job, small);
      const cw = laid.colW - BP_PAD * 2;
      const limit = wallH - BP_HEAD - BP_PAD * 2 - PAD;
      const cards: CardBox[] = [];
      let cy = y + BP_HEAD + BP_PAD;
      for (const card of seg.cards) {
        const expanded = !!view.expanded[card.key];
        const cp = cardPlan(card, cw, size, size === SMALL, expanded, limit);
        const cx = x + BP_PAD;
        const photos: PhotoBox[] = card.photos.slice(0, cp.shown).map((photo, i) => ({
          photo,
          x: cx + CARD_PAD + (i % cp.perRow) * (size.w + PHOTO_GAP),
          y: cy + CARD_HEAD + CARD_PAD + Math.floor(i / cp.perRow) * (size.h + PHOTO_GAP),
          w: size.w,
          h: size.h,
        }));
        cards.push({
          card, x: cx, y: cy, w: cw, h: cp.h, size, photos, more: cp.more, expanded,
          moreBox: cp.hasMore ? { x: cx, y: cy + cp.h - MORE_H, w: cw, h: MORE_H } : null,
        });
        cy += cp.h + CARD_GAP;
      }
      out.jobs.push({ job: seg.job, col: item.col, cont: seg.cont, x, y, w: laid.colW, h: seg.h, cards });
    }
  }

  // The Boss's Desk.
  const deskW = W;
  out.deskCols = !out.compact && deskW >= 760 ? 2 : 1;
  const inner = deskH - DESK_HEAD - DPAD * 2;
  out.deskRows = Math.max(1, Math.floor((inner + DGAP) / (REQ_H + DGAP)));
  out.deskTotalRows = Math.ceil(board.requests.length / out.deskCols);
  out.deskOffset = Math.max(0, Math.min(view.desk, out.deskTotalRows - out.deskRows));
  const rw = Math.floor((deskW - DPAD * 2 - DGAP * (out.deskCols - 1)) / out.deskCols);
  board.requests.forEach((photo, i) => {
    const row = Math.floor(i / out.deskCols) - out.deskOffset;
    if (row < 0 || row >= out.deskRows) return;
    const col = i % out.deskCols;
    out.reqs.push({
      photo,
      x: DPAD + col * (rw + DGAP),
      y: out.deskTop + DESK_HEAD + DPAD + row * (REQ_H + DGAP),
      w: rw,
      h: REQ_H,
    });
  });

  // Red strings: only when both ends show and the desk doesn't overflow.
  const overflow = out.deskTotalRows > out.deskRows;
  if (!out.compact && !overflow) {
    const parts: string[] = [];
    let k = 0;
    for (const req of out.reqs) {
      let pin: PhotoBox | null = null;
      for (const j of out.jobs) for (const c of j.cards) for (const p of c.photos) if (p.photo.tab === req.photo.tab) pin = p;
      if (!pin) continue;
      const px = Math.round(pin.x + pin.w / 2);
      const py = Math.round(pin.y + 10);
      out.pins.push({ x: px, y: py });
      const lane = out.deskTop + 8 + (k % 4) * 4;
      const col = Math.round((req.x - DPAD) / (rw + DGAP));
      const mx = req.x - (col === 0 ? DPAD / 2 : DGAP / 2) + ((k % 2) * 2 - 1);
      const gy = req.y - (req.y === out.deskTop + DESK_HEAD + DPAD ? DPAD / 2 : DGAP / 2);
      const tx = Math.round(req.x + 18 + (k % 3) * 6);
      parts.push(`M${px} ${py} L${px} ${lane} L${mx} ${lane} L${mx} ${gy} L${tx} ${gy} L${tx} ${req.y}`);
      k++;
    }
    out.strings = parts.join(" ");
  }
  return out;
}

export type Hit =
  | { kind: "photo"; photo: Photo }
  | { kind: "card"; card: Card }
  | { kind: "more"; card: Card; expanded: boolean }
  | { kind: "job"; job: Job }
  | { kind: "request"; photo: Photo }
  | null;

const inside = (b: Box, x: number, y: number) => x >= b.x && x <= b.x + b.w && y >= b.y && y <= b.y + b.h;

export function hit(p: Plan, x: number, y: number): Hit {
  for (const r of p.reqs) if (inside(r, x, y)) return { kind: "request", photo: r.photo };
  if (y >= p.deskTop) return null;
  if (p.compact) {
    const row = p.roster.find((r) => y >= r.y && y < r.y + ROW_H);
    if (!row) return null;
    if (row.kind === "photo" && row.photo) return { kind: "photo", photo: row.photo };
    if (row.kind === "card" && row.card) return { kind: "card", card: row.card };
    return { kind: "job", job: row.job };
  }
  for (const j of p.jobs) {
    for (const c of j.cards) {
      for (const ph of c.photos) if (inside(ph, x, y)) return { kind: "photo", photo: ph.photo };
      if (c.moreBox && inside(c.moreBox, x, y)) return { kind: "more", card: c.card, expanded: c.expanded };
      if (inside({ x: c.x, y: c.y, w: c.w, h: CARD_HEAD }, x, y)) return { kind: "card", card: c.card };
    }
    if (inside({ x: j.x, y: j.y, w: j.w, h: BP_HEAD }, x, y)) return { kind: "job", job: j.job };
  }
  return null;
}
