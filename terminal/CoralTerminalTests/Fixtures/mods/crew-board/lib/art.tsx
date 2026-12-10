// The Crew Board's paper, ink and props, drawn with shapes.
import { Stack, Row, Layer, Text, Shape, Spacer } from "coral/jsx";

export const C = {
  olive: "#3a3d24",
  chalk: "#dce9df",
  paper: "#f0e5c9",
  paperDim: "#d9cba3",
  ink: "#2a2620",
  inkSoft: "#5b5246",
  blue: "#243e49",
  blueEdge: "#7a999d",
  red: "#b3261e",
  green: "#2e7d32",
  brass: "#b08d2e",
  gray: "#8d8a83",
  desk: "#3b2b1f",
  deskEdge: "#5a4330",
  photo: "#2f2c28",
  tape: "#e9dcb4",
} as const;

export function Pin({ color, size = 12 }: { color: string; size?: number }) {
  return (
    <Layer width={size} height={size} decorative>
      <Shape kind="circle" width={size} height={size} fill={color as `#${string}`} shadow={2} />
      <Shape kind="circle" width={size / 3} height={size / 3} fill="#ffffff66" />
    </Layer>
  );
}

export function Silhouette({ w, h }: { w: number; h: number }) {
  const head = Math.round(h * 0.42);
  return (
    <Stack width={w} height={h} gap={2} align="center" decorative>
      <Spacer grow />
      <Shape kind="circle" width={head} height={head} fill="#5d574d" />
      <Shape kind="capsule" width={Math.round(head * 2.3)} height={Math.round(h * 0.28)} fill="#5d574d" />
    </Stack>
  );
}

export function Phone({ ringing }: { ringing: boolean }) {
  return (
    <Stack width={18} height={30} radius={4} fill="#1f1f1c" stroke="#6f6a5c" strokeWidth={1} padding={3} gap={2} align="center" decorative>
      <Shape width={12} height={9} radius={1} fill={ringing ? "#d9534f" : "#4f6b5a"} />
      <Row gap={1}>
        <Shape width={3} height={3} fill="#77736a" />
        <Shape width={3} height={3} fill="#77736a" />
        <Shape width={3} height={3} fill="#77736a" />
      </Row>
      <Row gap={1}>
        <Shape width={3} height={3} fill="#77736a" />
        <Shape width={3} height={3} fill="#77736a" />
        <Shape width={3} height={3} fill="#77736a" />
      </Row>
    </Stack>
  );
}
