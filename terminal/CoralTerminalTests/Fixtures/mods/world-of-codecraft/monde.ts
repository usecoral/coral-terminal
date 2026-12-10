// The baked look of Valbrume, drawn in world points: ground, road, river, forest, buildings, and the
// windows that glow at night. Each piece is skipped when the camera can't see it.

import { Paint } from "./paint.js";
import { hash } from "./kit.js";
import { WORLD_W, ROAD_TOP, RIVER_Y, FIRE, BAND_TOP, BAND_BOTTOM } from "./lieux.js";

const GRASS = "#4e7a35", GRASS_HI = "#5f8f40", GRASS_LO = "#416a2c";
const ROAD = "#b8945e", ROAD_EDGE = "#8f6f42", PEBBLE = "#a3814f";
const WATER = "#3a6ea5", WATER_HI = "#6aa0d0", BANK = "#c9b07a";
const TRUNK = "#5a3b22", LEAF = "#2f5a2a", LEAF_HI = "#3f7034", LEAF_LO = "#244822";
const WOOD = "#7a4f26", GOLD = "#e0b850", DARK = "#2a1a10", GLOW = "#ffcf6a";

/** Art pixels (2 points) from an origin. */
function art(p: Paint, ox: number, oy: number) {
  return (x: number, y: number, w: number, h: number, c: string) => p.r(ox + x * 2, oy + y * 2, w * 2, h * 2, c);
}

function tree(p: Paint, x: number, base: number, big = false) {
  const s = big ? 1.4 : 1;
  if (!p.sees(x - 24 * s, base - 56 * s, 48 * s, 60 * s)) return;
  p.r(x - 3 * s, base - 14 * s, 6 * s, 14 * s, TRUNK);
  p.r(x - 17 * s, base - 40 * s, 34 * s, 26 * s, LEAF);
  p.r(x - 13 * s, base - 50 * s, 26 * s, 12 * s, LEAF_HI);
  p.r(x - 17 * s, base - 18 * s, 34 * s, 4 * s, LEAF_LO);
  p.r(x - 9 * s, base - 46 * s, 8 * s, 6 * s, "#4f8a3e");
}

export function drawGround(p: Paint, top: number, bottom: number) {
  p.r(0, top, WORLD_W, bottom - top, GRASS);
  // tufts
  const x0 = Math.max(0, Math.floor(-p.ox / 56) * 56), x1 = Math.min(WORLD_W, x0 + p.W + 112);
  const y0 = Math.max(top, Math.floor(-p.oy / 56) * 56), y1 = Math.min(bottom, y0 + p.H + 112);
  for (let x = x0; x < x1; x += 56) for (let y = y0; y < y1; y += 56) {
    const h = hash(x + ":" + y);
    const tx = x + (h % 30), ty = y + ((h >>> 5) % 30);
    p.r(tx, ty, 2, 4, (h & 1) ? GRASS_HI : GRASS_LO);
    p.r(tx + 4, ty + 2, 2, 2, GRASS_HI);
  }

  // north lanes and the far forest (only seen in the immersive mode)
  if (top < 0) {
    p.r(462, BAND_TOP, 16, 74 - BAND_TOP, ROAD);
    p.r(1382, -120, 16, 200, ROAD);
    for (let y = BAND_TOP + 50; y < -10; y += 34) {
      for (let x = 10; x < WORLD_W; x += 38) {
        const h = hash("n" + x + ":" + y);
        const tx = x + (h % 18);
        if (Math.abs(tx - 470) < 26 || (Math.abs(tx - 1390) < 26 && y > -130)) continue;
        if (h % 7 === 0) continue;
        tree(p, tx, y + ((h >>> 4) % 10));
      }
    }
  }

  // the forest edge
  for (let i = 0; i < 80; i++) {
    const x = 10 + i * 38 + (hash("f" + i) % 12);
    tree(p, x, 40);
  }
  for (let i = 0; i < 80; i++) {
    const x = 29 + i * 38 + (hash("g" + i) % 12);
    if (x > 360 && x < 840) continue;
    tree(p, x, 72);
  }

  // the road and the paths to each door
  p.r(20, ROAD_TOP, WORLD_W - 40, 28, ROAD);
  p.r(20, ROAD_TOP, WORLD_W - 40, 2, ROAD_EDGE);
  p.r(20, ROAD_TOP + 26, WORLD_W - 40, 2, ROAD_EDGE);
  for (let x = 40; x < WORLD_W - 40; x += 23) {
    if (!p.sees(x, ROAD_TOP, 4, 28)) continue;
    const h = hash("r" + x);
    p.r(x, ROAD_TOP + 5 + (h % 18), 4, 2, PEBBLE);
  }
  for (const d of [170, 470, 792, 1090, 1390, 1700, 1976, 2050, 2275, 2555]) p.r(d - 8, 200, 16, ROAD_TOP - 200, ROAD);
  // to the campfire
  p.r(1872, ROAD_TOP + 28, 16, 20, ROAD);

  // the river and its banks
  p.r(0, RIVER_Y - 4, WORLD_W, 4, BANK);
  p.r(0, RIVER_Y, WORLD_W, 32, WATER);
  p.r(0, RIVER_Y + 32, WORLD_W, 4, BANK);
  for (let x = 0; x < WORLD_W; x += 37) {
    if (!p.sees(x, RIVER_Y, 20, 32)) continue;
    const h = hash("w" + x);
    p.r(x + (h % 20), RIVER_Y + 6 + ((h >>> 3) % 20), 10 + (h % 8), 2, WATER_HI);
  }
  // a lane south of the market, with its bridge
  p.r(2267, ROAD_TOP + 28, 16, RIVER_Y - ROAD_TOP - 32, ROAD);
  p.r(2259, RIVER_Y - 6, 32, 44, WOOD);
  for (let y = RIVER_Y - 6; y < RIVER_Y + 38; y += 6) p.r(2259, y, 32, 2, "#5e3c1b");
  if (bottom > 400) p.r(2267, RIVER_Y + 38, 16, bottom - RIVER_Y - 38, ROAD);

  // bushes on the south bank
  for (let x = 30; x < WORLD_W; x += 140) {
    const h = hash("b" + x);
    const bx = x + (h % 60);
    if (Math.abs(bx - 2275) < 40) continue;
    p.r(bx, 384, 22, 10, LEAF);
    p.r(bx + 4, 380, 14, 6, LEAF_HI);
  }

  // the south lands (immersive mode): oaks, rocks, fences and two more fields
  if (bottom > 400) {
    field(p, 2600, 440, 340, 120, "#d9c25a");
    field(p, 2180, 600, 260, 110, "#8fbf4a");
    for (let y = 430; y < bottom - 20; y += 70) {
      for (let x = 30; x < WORLD_W; x += 90) {
        const h = hash("s" + x + ":" + y);
        const tx = x + (h % 40), ty = y + ((h >>> 6) % 30);
        if (Math.abs(tx - 2275) < 50) continue;
        if (tx > 2560 && ty < 580) continue;
        if (tx > 2150 && tx < 2460 && ty > 580 && ty < 730) continue;
        const kind = h % 5;
        if (kind < 2) tree(p, tx, ty + 50, true);
        else if (kind === 2) { p.r(tx, ty + 30, 16, 10, "#8a8178"); p.r(tx + 2, ty + 28, 10, 4, "#a39a90"); }
        else if (kind === 3) { p.r(tx, ty + 30, 26, 12, LEAF); p.r(tx + 5, ty + 26, 16, 6, LEAF_HI); }
        else for (let f = 0; f < 4; f++) { p.r(tx + f * 14, ty + 30, 3, 14, "#a0743a"); if (f < 3) p.r(tx + f * 14, ty + 34, 14, 2, "#c08e4e"); }
      }
    }
  }

  // the fields by the barn
  field(p, 2660, 90, 300, 120, "#d9c25a");
}

function field(p: Paint, x: number, y: number, w: number, h: number, crop: string) {
  if (!p.sees(x - 6, y - 6, w + 12, h + 12)) return;
  p.r(x, y, w, h, "#6b4a2a");
  for (let yy = y + 6; yy < y + h - 4; yy += 12) p.r(x + 4, yy, w - 8, 4, crop);
  for (let xx = x - 4; xx <= x + w + 2; xx += 20) p.r(xx, y - 6, 3, 12, "#a0743a");
  p.r(x - 4, y - 4, w + 8, 2, "#c08e4e");
  for (let xx = x - 4; xx <= x + w + 2; xx += 20) p.r(xx, y + h - 4, 3, 12, "#a0743a");
  p.r(x - 4, y + h, w + 8, 2, "#c08e4e");
}

export interface Chimney { x: number; y: number }

/** Each building into its own paint from mk, the night windows into glow; with the chimneys. */
export function drawBuildings(mk: () => Paint, glow: Paint): { parts: Paint[]; chimneys: Chimney[] } {
  const chimneys: Chimney[] = [];
  const parts: Paint[] = [];
  const probe = mk();
  const B = () => { const p = mk(); parts.push(p); return p; };
  const win = (R: ReturnType<typeof art>, G: ReturnType<typeof art>, x: number, y: number, w: number, h: number, dark = DARK, light = GLOW) => {
    R(x, y, w, h, dark);
    G(x, y, w, h, light);
  };

  // Barracks
  if (probe.sees(70, 110, 200, 110)) {
    const R = art(B(),90, 120), G = art(glow, 90, 120);
    R(-6, 2, 92, 43, "#77706a");
    R(0, 10, 80, 35, "#8a8178");
    for (let j = 0; j < 4; j++) R(0, 14 + j * 8, 80, 1, "#6f675f");
    for (let i = 0; i < 10; i++) R(i * 8 + 1, 6, 5, 4, "#8a8178");
    R(-6, 0, 14, 45, "#9a9188");
    R(72, 0, 14, 45, "#9a9188");
    for (let i = 0; i < 3; i++) { R(-6 + i * 5, -3, 3, 3, "#9a9188"); R(72 + i * 5, -3, 3, 3, "#9a9188"); }
    R(34, 28, 12, 17, "#3a2414");
    R(35, 27, 10, 1, "#3a2414");
    R(18, 14, 6, 13, "#8c2a2a"); R(20, 18, 2, 3, GOLD);
    R(56, 14, 6, 13, "#8c2a2a"); R(58, 18, 2, 3, GOLD);
    win(R, G, -1, 12, 2, 7); win(R, G, 77, 12, 2, 7);
    win(R, G, 8, 26, 3, 6); win(R, G, 68, 26, 3, 6);
    R(88, 30, 2, 15, WOOD); R(85, 32, 8, 6, "#c9a26a"); R(88, 28, 2, 3, "#c9a26a");
  }

  // Town hall with its belfry
  if (probe.sees(370, 60, 200, 160)) {
    const R = art(B(),380, 90), G = art(glow, 380, 90);
    R(0, 25, 90, 35, "#e3d3b0");
    for (const x of [0, 22, 44, 66, 88]) R(x, 25, 2, 35, "#5a3b22");
    R(0, 25, 90, 2, "#5a3b22"); R(0, 42, 90, 2, "#5a3b22");
    for (let j = 0; j < 8; j++) R(-4 + j * 4, 23 - j * 2, 98 - j * 8, 2, j % 2 ? "#7a3224" : "#8c3b2a");
    R(74, 4, 6, 14, "#6f675f");
    chimneys.push({ x: 380 + 77 * 2, y: 90 + 2 * 2 });
    R(37, 2, 16, 24, "#e3d3b0");
    R(37, 2, 2, 24, "#5a3b22"); R(51, 2, 2, 24, "#5a3b22");
    R(41, 6, 8, 8, DARK); R(43, 8, 4, 5, GOLD); R(44, 13, 2, 1, "#fff2b0");
    R(35, -2, 20, 4, "#7a3224"); R(39, -5, 12, 3, "#8c3b2a"); R(43, -8, 4, 3, "#7a3224");
    R(45, -12, 1, 4, "#3a2414"); R(46, -12, 5, 3, "#b3263e");
    R(40, 46, 10, 14, "#5a3b22"); R(44, 46, 2, 14, "#3a2414");
    win(R, G, 8, 30, 8, 8); win(R, G, 28, 30, 8, 8); win(R, G, 56, 30, 8, 8); win(R, G, 74, 30, 8, 8);
    win(R, G, 8, 47, 8, 7); win(R, G, 74, 47, 8, 7);
  }

  // Mage tower: round, violet cone
  if (probe.sees(740, 0, 110, 220)) {
    const R = art(B(),760, 10), G = art(glow, 760, 10);
    R(0, 30, 32, 70, "#9a93a8");
    for (let j = 0; j < 9; j++) R((j % 2) * 3, 34 + j * 8, 32 - (j % 2) * 3, 1, "#7f7890");
    R(0, 30, 4, 70, "#b3adbf");
    R(28, 30, 4, 70, "#7f7890");
    for (let j = 0; j < 15; j++) {
      const w = Math.max(2, 36 - j * 2.4);
      R(16 - w / 2, 30 - (j + 1) * 2, w, 2, j % 2 ? "#5a3299" : "#6a3fb5");
    }
    R(-2, 29, 36, 2, "#4a2a85");
    R(15, -3, 2, 3, "#b58cff");
    win(R, G, 13, 40, 6, 9, "#2a1a40", "#c9a0ff");
    win(R, G, 13, 60, 6, 9, "#2a1a40", "#c9a0ff");
    R(11, 86, 10, 14, "#3a2414"); R(12, 85, 8, 1, "#3a2414");
    R(6, 78, 2, 2, "#b58cff"); R(24, 70, 2, 2, "#b58cff");
  }

  // Forge workshop
  if (probe.sees(990, 90, 200, 130)) {
    const R = art(B(),1010, 120), G = art(glow, 1010, 120);
    R(0, 12, 80, 33, "#5f5850");
    for (let j = 0; j < 4; j++) R(0, 16 + j * 7, 80, 1, "#4f4943");
    for (let j = 0; j < 5; j++) R(-3 + j, 12 - (j + 1) * 2, 86 - j * 2, 2, j % 2 ? "#34313a" : "#3d3a40");
    R(60, -6, 10, 14, "#4a443e"); R(59, -7, 12, 2, "#3a3530");
    chimneys.push({ x: 1010 + 65 * 2, y: 120 - 8 * 2 });
    R(8, 22, 32, 23, DARK);
    R(10, 34, 28, 11, "#e0702a"); R(14, 38, 20, 7, "#ffb050");
    G(10, 30, 28, 15, "#ff9a3a");
    R(48, 36, 12, 3, "#3a3a3a"); R(51, 39, 6, 6, "#3a3a3a"); R(46, 36, 3, 2, "#3a3a3a");
    R(66, 20, 8, 8, "#b08a3a"); R(68, 22, 4, 4, "#5f5850");
    win(R, G, 50, 20, 8, 7);
  }

  // Temple of Dawn
  if (probe.sees(1290, 70, 210, 150)) {
    const R = art(B(),1300, 100), G = art(glow, 1300, 100);
    R(-4, 50, 98, 5, "#d8d0bc"); R(-2, 48, 94, 2, "#e0d8c4");
    R(0, 20, 90, 28, "#ece6d4");
    for (let i = 0; i < 6; i++) { R(4 + i * 16, 22, 5, 26, "#f7f3e6"); R(8 + i * 16, 22, 1, 26, "#cfc7b2"); }
    for (let j = 0; j < 7; j++) R(j * 6, 20 - (j + 1) * 2, 90 - j * 12, 2, j % 2 ? "#e0d8c0" : "#d6cdb2");
    R(39, 1, 12, 2, GOLD); R(37, 3, 16, 6, GOLD); R(39, 9, 12, 2, GOLD); R(41, 4, 8, 4, "#fff2b0");
    R(44, -3, 2, 3, GOLD); R(33, 5, 3, 2, GOLD); R(54, 5, 3, 2, GOLD);
    R(38, 30, 14, 18, "#8a6a24"); R(44, 30, 2, 18, "#6a4f18");
    win(R, G, 20, 28, 4, 8, "#3a3020", "#fff0b0"); win(R, G, 66, 28, 4, 8, "#3a3020", "#fff0b0");
  }

  // Tavern
  if (probe.sees(1600, 90, 220, 130)) {
    const R = art(B(),1620, 110), G = art(glow, 1620, 110);
    R(0, 20, 85, 30, "#9a6a3a");
    for (let j = 0; j < 5; j++) R(0, 23 + j * 6, 85, 1, "#7f5530");
    for (let j = 0; j < 9; j++) R(-4 + j * 2.5, 20 - (j + 1) * 2, 93 - j * 5, 2, j % 2 ? "#5a3022" : "#6b3a2a");
    R(68, -2, 7, 12, "#6f675f");
    chimneys.push({ x: 1620 + 71 * 2, y: 110 - 4 * 2 });
    R(38, 32, 10, 18, "#4a2a14"); R(46, 40, 1, 2, GOLD);
    R(52, 26, 1, 4, "#3a2414"); R(50, 30, 9, 7, "#c9a26a"); R(53, 31, 3, 4, GOLD); R(56, 32, 1, 2, GOLD);
    win(R, G, 8, 28, 10, 8); win(R, G, 24, 28, 8, 8); win(R, G, 64, 28, 10, 8);
    R(88, 40, 6, 10, WOOD); R(88, 43, 6, 1, "#3a2414"); R(88, 47, 6, 1, "#3a2414");
  }

  // The campfire
  if (probe.sees(FIRE.x - 30, FIRE.y - 30, 60, 50)) {
    const R = art(B(),FIRE.x, FIRE.y);
    for (let i = 0; i < 8; i++) {
      const a = (i / 8) * Math.PI * 2;
      R(Math.round(Math.cos(a) * 11) - 2, Math.round(Math.sin(a) * 5) - 1, 4, 3, "#8a8178");
    }
    R(-8, 0, 16, 3, WOOD); R(-6, -2, 4, 3, "#5e3c1b"); R(3, -2, 4, 3, "#5e3c1b");
    // logs to sit on
    R(-30, 9, 12, 3, WOOD); R(18, 9, 12, 3, WOOD);
  }

  // The well
  if (probe.sees(1950, 170, 50, 50)) {
    const R = art(B(),1960, 180);
    R(0, 6, 16, 9, "#8a8178"); R(0, 9, 16, 1, "#6f675f"); R(2, 6, 12, 2, "#2a4a7a");
    R(1, 1, 1, 6, WOOD); R(14, 1, 1, 6, WOOD); R(-1, -1, 18, 2, "#6b3a2a"); R(7, 1, 2, 3, "#5e3c1b");
  }

  // The notice board
  if (probe.sees(2020, 160, 60, 60)) {
    const R = art(B(),2030, 170);
    R(2, 6, 2, 14, WOOD); R(16, 6, 2, 14, WOOD);
    R(0, 2, 20, 11, "#9a6a3a"); R(0, 1, 20, 1, "#6b3a2a");
    R(2, 4, 4, 6, "#e9d8b0"); R(8, 3, 4, 7, "#e9d8b0"); R(14, 5, 4, 5, "#e9d8b0"); R(9, 4, 2, 1, "#b3263e");
  }

  // Market stalls
  if (probe.sees(2150, 130, 250, 90)) {
    const R = art(B(),2160, 140);
    const aw = ["#b3263e", "#2f5a9a", "#d9a92a"];
    const goods = [["#c23a2a", "#e0b850"], ["#6a3fb5", "#9fe0f0"], ["#3f7a3a", "#e8e0c8"]];
    for (let s = 0; s < 3; s++) {
      const x = s * 40;
      R(x, 6, 2, 25, WOOD); R(x + 31, 6, 2, 25, WOOD);
      R(x, 20, 33, 10, WOOD); R(x, 20, 33, 1, "#9a6a3a");
      R(x + 3, 17, 6, 3, goods[s][0]); R(x + 12, 17, 5, 3, goods[s][1]); R(x + 21, 16, 7, 4, goods[s][0]);
      for (let k = 0; k < 6; k++) R(x - 2 + k * 6, 1, 6, 6, k % 2 ? "#f1e6c8" : aw[s]);
      R(x - 2, 7, 37, 1, "#5a3b22");
    }
  }

  // Barn
  if (probe.sees(2470, 80, 170, 140)) {
    const R = art(B(),2480, 100), G = art(glow, 2480, 100);
    R(0, 20, 75, 35, "#9b2f22");
    for (let x = 4; x < 75; x += 6) R(x, 20, 1, 35, "#7f241a");
    for (let j = 0; j < 4; j++) R(-3 + j * 3, 20 - (j + 1) * 2, 81 - j * 6, 2, "#5a3b22");
    for (let j = 0; j < 5; j++) R(9 + j * 5, 12 - (j + 1) * 2, 57 - j * 10, 2, j % 2 ? "#4a3018" : "#5a3b22");
    R(25, 30, 25, 25, "#7a2418");
    R(25, 30, 25, 2, "#f1e6c8"); R(25, 30, 2, 25, "#f1e6c8"); R(48, 30, 2, 25, "#f1e6c8");
    for (let i = 0; i < 11; i++) { R(27 + i * 2, 32 + i * 2, 2, 2, "#f1e6c8"); R(46 - i * 2, 32 + i * 2, 2, 2, "#f1e6c8"); }
    R(32, 8, 11, 9, DARK); R(33, 13, 9, 4, "#d9c25a");
    win(R, G, 6, 30, 8, 7); win(R, G, 61, 30, 8, 7);
  }

  return { parts, chimneys };
}
