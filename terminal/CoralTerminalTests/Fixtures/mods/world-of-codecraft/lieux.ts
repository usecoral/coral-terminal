// Valbrume's map: buildings, unit spots, the road and hit boxes. World units are points; art pixels are 2.

import type { Unit, Cls } from "./kit.js";

export const WORLD_W = 3000;
export const BAND_TOP = -400; // the lands drawn above the village (immersive mode)
export const BAND_BOTTOM = 800;
export const ROAD_Y = 250;
export const ROAD_TOP = 236;
export const RIVER_Y = 340;
export const FIRE = { x: 1880, y: 312 };

export interface Building { id: string; x: number; y: number; w: number; h: number; door: number; cls?: Cls; recruit?: boolean }

export const BUILDINGS: Building[] = [
  { id: "barracks", x: 90, y: 120, w: 160, h: 90, door: 170, cls: "warrior", recruit: true },
  { id: "townhall", x: 380, y: 74, w: 180, h: 136, door: 470 },
  { id: "tower", x: 760, y: 10, w: 64, h: 200, door: 792, cls: "mage", recruit: true },
  { id: "forge", x: 1010, y: 108, w: 160, h: 102, door: 1090, cls: "artificer", recruit: true },
  { id: "temple", x: 1300, y: 80, w: 180, h: 130, door: 1390, cls: "priest" },
  { id: "tavern", x: 1620, y: 102, w: 170, h: 108, door: 1700 },
  { id: "well", x: 1960, y: 178, w: 32, h: 32, door: 1976 },
  { id: "board", x: 2030, y: 170, w: 40, h: 40, door: 2050 },
  { id: "market", x: 2160, y: 140, w: 230, h: 70, door: 2275, cls: "rogue" },
  { id: "barn", x: 2480, y: 90, w: 150, h: 120, door: 2555, cls: "ranger" },
];

export const PLACE_OF: Record<Cls, string> = {
  mage: "tower", artificer: "forge", priest: "temple", ranger: "barn", rogue: "market", warrior: "barracks",
};

export function building(id: string): Building {
  return BUILDINGS.find((b) => b.id === id) || BUILDINGS[0];
}

/** Where a hero stands: at its building, or by the campfire when it rests. Shells guard the barracks. */
export function placeOf(u: Unit): string {
  if (u.hero.cls === "warrior") return "barracks";
  if (u.status === "idle") return "fire";
  return PLACE_OF[u.hero.cls];
}

const FIRE_ANGLES = [Math.PI, 0, Math.PI * 0.72, Math.PI * 0.28, Math.PI * 1.22, Math.PI * 1.78, Math.PI * 0.5, Math.PI * 1.5, Math.PI * 0.86, Math.PI * 0.14];

export interface Spot { x: number; y: number; place: string }

export function spotsOf(units: Unit[]): Record<string, Spot> {
  const groups: Record<string, Unit[]> = {};
  for (const u of units) {
    const k = placeOf(u);
    (groups[k] = groups[k] || []).push(u);
  }
  const out: Record<string, Spot> = {};
  for (const place of Object.keys(groups)) {
    const g = groups[place].slice().sort((a, b) => (a.id < b.id ? -1 : 1));
    g.forEach((u, i) => {
      if (place === "fire") {
        const ring = Math.floor(i / FIRE_ANGLES.length);
        const a = FIRE_ANGLES[i % FIRE_ANGLES.length];
        out[u.id] = { x: Math.round(FIRE.x + Math.cos(a) * (50 + ring * 26)), y: Math.round(FIRE.y + 6 + Math.sin(a) * (22 + ring * 12)), place };
      } else {
        const b = building(place);
        const col = i % 5, row = Math.floor(i / 5);
        const n = Math.min(5, g.length - row * 5);
        out[u.id] = { x: b.door + Math.round((col - (n - 1) / 2) * 26), y: 232 + row * 22, place };
      }
    });
  }
  return out;
}

/** The legs from one spot to another: straight when close, else along the road. */
export function routeOf(x0: number, y0: number, x1: number, y1: number): [number, number][] {
  if (Math.hypot(x1 - x0, y1 - y0) < 130) return [[x1, y1]];
  return [[x0, ROAD_Y], [x1, ROAD_Y], [x1, y1]];
}

export function buildingAt(x: number, y: number): Building | null {
  for (const b of BUILDINGS) if (x >= b.x && x <= b.x + b.w && y >= b.y && y <= b.y + b.h) return b;
  return null;
}
