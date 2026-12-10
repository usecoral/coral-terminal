// Heroes, drawn as 12 × 18 art pixels: a race (skin, ears, tusks, beard) and a class (garb, headgear, weapon).

import { Paint } from "./paint.js";
import type { Hero, Race, Cls } from "./kit.js";

const SKIN: Record<Race, string> = { elf: "#f2d6b3", orc: "#6f9a3a", human: "#d9a77c", undead: "#9fb3a1", dwarf: "#e3b48a" };
const HAIR: Record<Race, string> = { elf: "#ead27a", orc: "#2b2b2b", human: "#6b3f1f", undead: "#d6dcd6", dwarf: "#b5552a" };
const EYE: Record<Race, string> = { elf: "#2a4a7a", orc: "#d23a1a", human: "#2a1a10", undead: "#7ff0e0", dwarf: "#2a1a10" };
const GARB: Record<Cls, [string, string]> = {
  mage: ["#6a3fb5", "#4a2a85"],
  artificer: ["#8a5a2b", "#5e3c1b"],
  priest: ["#ece4c8", "#c9b98a"],
  ranger: ["#3f7a3a", "#2a5427"],
  rogue: ["#3b3446", "#26212e"],
  warrior: ["#8d99a6", "#5d6875"],
};
const BOOT = "#3a2414";
const STEEL = "#c9d1d9";
const WOOD = "#7a4f26";
const GOLD = "#e8c25a";

export type Pose = "stand" | "workA" | "workB" | "rest" | "walkA" | "walkB";

/** x, y: the top-left of the 12 × 18 grid, in paint units; k: paint units per art pixel. */
export function drawHero(p: Paint, x: number, y: number, k: number, h: Hero, pose: Pose) {
  const R = (ax: number, ay: number, w: number, hh: number, c: string) => p.r(x + ax * k, y + ay * k, w * k, hh * k, c);
  const skin = SKIN[h.race], [g, g2] = GARB[h.cls];
  const short = h.race === "dwarf" ? 2 : 0;
  const sit = pose === "rest" ? 3 : 0;
  const dy = short + sit;

  // legs
  if (pose === "rest") {
    R(2, 15, 8, 2, g2);
    R(1, 16, 2, 1, BOOT);
    R(9, 16, 2, 1, BOOT);
  } else if (pose === "walkA") {
    R(3, 14 + short / 2, 2, 3 - short / 2, g2); R(3, 17, 2, 1, BOOT);
    R(7, 14 + short / 2, 2, 2 - short / 2, g2); R(7, 16, 2, 1, BOOT);
  } else if (pose === "walkB") {
    R(3, 14 + short / 2, 2, 2 - short / 2, g2); R(3, 16, 2, 1, BOOT);
    R(7, 14 + short / 2, 2, 3 - short / 2, g2); R(7, 17, 2, 1, BOOT);
  } else {
    R(3, 14 + short / 2, 2, 3 - short / 2, g2); R(7, 14 + short / 2, 2, 3 - short / 2, g2);
    R(3, 17, 2, 1, BOOT); R(7, 17, 2, 1, BOOT);
  }

  // shield behind the left arm
  if (h.cls === "warrior") { R(0, 9 + dy, 3, 5, "#8c2a2a"); R(1, 10 + dy, 1, 3, GOLD); }

  // body and arms
  const bodyH = 6 - (short ? 1 : 0);
  R(3, 8 + dy, 6, bodyH, g);
  R(3, 11 + dy, 6, 1, h.cls === "priest" ? GOLD : g2);
  if (h.cls === "artificer") R(4, 9 + dy, 4, 4, "#c9a26a"); // apron
  if (h.cls === "priest") R(5, 8 + dy, 2, bodyH, GOLD);
  R(2, 8 + dy, 1, 4, g);
  R(9, 8 + dy, 1, 4, g);
  R(2, 12 + dy, 1, 1, skin);
  R(9, 12 + dy, 1, 1, skin);

  // head
  R(4, 3 + dy, 4, 5, skin);
  R(5, 5 + dy, 1, 1, EYE[h.race]);
  R(7, 5 + dy, 1, 1, EYE[h.race]);
  if (h.race === "elf") { R(3, 4 + dy, 1, 2, skin); R(8, 4 + dy, 1, 2, skin); R(2, 3 + dy, 1, 1, skin); R(9, 3 + dy, 1, 1, skin); }
  if (h.race === "orc") { R(5, 7 + dy, 1, 1, "#f4f0e0"); R(7, 7 + dy, 1, 1, "#f4f0e0"); R(3, 4 + dy, 1, 2, skin); R(8, 4 + dy, 1, 2, skin); }
  if (h.race === "dwarf") { R(4, 6 + dy, 4, 3, HAIR.dwarf); R(5, 9 + dy, 2, 1, HAIR.dwarf); }
  if (h.race === "undead") { R(4, 7 + dy, 4, 1, "#6c7c6e"); R(6, 6 + dy, 1, 1, "#6c7c6e"); }
  if (h.race === "human") R(4, 7 + dy, 4, 1, "#c48f66");

  // headgear
  switch (h.cls) {
    case "mage":
      R(3, 2 + dy, 6, 1, g2); R(4, 1 + dy, 4, 1, g); R(5, 0 + dy, 2, 1, g); R(6, -1 + dy, 1, 1, g); R(4, 2 + dy, 1, 1, GOLD);
      break;
    case "artificer":
      R(4, 2 + dy, 4, 2, "#5e3c1b"); R(4, 4 + dy, 4, 1, "#b08a3a"); R(5, 4 + dy, 1, 1, "#9fe0f0"); R(7, 4 + dy, 1, 1, "#9fe0f0");
      break;
    case "priest":
      R(4, 2 + dy, 4, 1, HAIR[h.race]); R(3, 0 + dy, 6, 1, GOLD); R(3, 0 + dy, 1, 1, "#fff2b0");
      break;
    case "ranger":
      R(3, 2 + dy, 6, 2, g); R(3, 3 + dy, 1, 4, g); R(8, 3 + dy, 1, 4, g); R(6, 1 + dy, 1, 1, "#c23a2a");
      break;
    case "rogue":
      R(3, 2 + dy, 6, 2, g2); R(3, 3 + dy, 1, 4, g2); R(8, 3 + dy, 1, 4, g2); R(4, 6 + dy, 4, 1, "#1a1620");
      break;
    case "warrior":
      R(3, 1 + dy, 6, 3, STEEL); R(6, 4 + dy, 1, 2, STEEL); R(3, 1 + dy, 6, 1, "#e9eef2"); R(5, 0 + dy, 2, 1, "#b3263e");
      break;
  }
  if (h.cls !== "warrior" && h.cls !== "ranger" && h.cls !== "rogue" && h.cls !== "artificer" && h.cls !== "mage") {
    // nothing more
  }

  // weapon in the right hand: up on workB
  const up = pose === "workB" ? -3 : 0;
  const wy = dy + up;
  switch (h.cls) {
    case "mage":
      R(10, 3 + wy, 1, 13, WOOD); R(10, 1 + wy, 2, 2, "#b58cff"); R(11, 1 + wy, 1, 1, "#f0e0ff");
      break;
    case "artificer":
      R(10, 8 + wy, 1, 6, WOOD); R(9, 7 + wy, 3, 2, STEEL);
      break;
    case "priest":
      R(10, 9 + wy, 1, 6, GOLD); R(9, 7 + wy, 3, 2, GOLD); R(10, 6 + wy, 1, 1, "#fff2b0");
      break;
    case "ranger":
      R(10, 6 + wy, 1, 1, WOOD); R(11, 7 + wy, 1, 7, WOOD); R(10, 14 + wy, 1, 1, WOOD); R(10, 7 + wy, 1, 7, "#e8e0c8");
      break;
    case "rogue":
      R(10, 11 + wy, 1, 3, STEEL); R(10, 14 + wy, 1, 1, WOOD); R(1, 12 + dy, 1, 2, STEEL);
      break;
    case "warrior":
      R(10, 4 + wy, 1, 8, STEEL); R(9, 12 + wy, 3, 1, GOLD); R(10, 13 + wy, 1, 2, WOOD);
      break;
  }
}

/** An ellipse outline in pixels: rx, ry in art pixels around (cx, cy). */
export function ring(p: Paint, cx: number, cy: number, rx: number, ry: number, k: number, c: string) {
  for (let a = 0; a < 32; a++) {
    const t = (a / 32) * Math.PI * 2;
    const px = Math.round(Math.cos(t) * rx), py = Math.round(Math.sin(t) * ry);
    p.r(cx + px * k - k / 2, cy + py * k - k / 2, k, k, c);
  }
}

const GLYPHS: Record<string, string[]> = {
  "!": ["1", "1", "1", "1", "0", "1"],
  "?": ["111", "001", "011", "010", "000", "010"],
  ".": ["0", "0", "0", "0", "0", "1"],
};

export function glyph(p: Paint, ch: string, x: number, y: number, k: number, c: string) {
  const g = GLYPHS[ch];
  if (!g) return;
  g.forEach((row, j) => { for (let i = 0; i < row.length; i++) if (row[i] === "1") p.r(x + i * k, y + j * k, k, k, c); });
}
