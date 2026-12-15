// Coral's own Running servers (P4.6): the list under the bar's Servers button, drawn from this file by the same
// runner as any mod. Coral keeps the card around it, the keys (↑ ↓ ↵ Esc) and what each press does; this file only
// draws, from `servers`, which Coral fills for its own piece. Ports, labels and names are other people's text (a
// process's words, a project's name): they are shown, never acted on.
import { stack } from "coral/primitives";
import { Header } from "coral/header";
import { Note } from "coral/note";
import { ListRow } from "coral/list-row";
import { MenuRow } from "coral/menu-row";
import { FilterChip } from "coral/filter-chip";
import { SmallButton } from "coral/small-button";
import { ProjectTitle } from "coral/project-title";

type Server = {
  id: string;
  /** ":3000", or "job" for a mod's job. */
  port: string;
  label: string;
  owner: string;
  /** "vite dev · started by Claude 1", "· started in Cursor", "· started outside Coral", "· stopped". */
  line: string;
  stopped: boolean;
  kind: "tab" | "outside" | "job";
  /** A real process, or one stopped from here: it has Open and Stop, or Start. A sample row has words only. */
  controls: boolean;
};

type Group = { id: string; name: string; color: string; servers: Server[] };

type Servers = {
  /** "<project> only" is on. */
  only: boolean;
  /** The open project's name. */
  project: string;
  groups: Group[];
};

const NONE: Servers = { only: false, project: "", groups: [] };

// Coral runs these for its own file only. A copy of it presses them in vain: stopping and starting stay the person's
// own click in Coral's list.
function press(name: string, server?: string) {
  return server === undefined ? { action: name } : { action: name, args: { server } };
}

function buttons(server: Server) {
  if (server.kind === "job") {
    return [SmallButton({ key: "toggle", label: "Stop", tip: "Stop " + server.label, action: press("server.stop", server.id) })];
  }
  if (!server.controls) return [];
  const out = [];
  if (!server.stopped) {
    out.push(SmallButton({ key: "preview", label: "Preview", tip: "Open localhost" + server.port + " beside its agent",
      action: press("server.preview", server.id) }));
    out.push(SmallButton({ key: "open", label: "Open", tip: "Open localhost" + server.port + " in your browser",
      action: press("server.open", server.id) }));
  }
  out.push(SmallButton({
    key: "toggle",
    label: server.stopped ? "Start" : "Stop",
    tip: server.stopped ? "Start " + server.port + " again" : "Stop " + server.port,
    action: press(server.stopped ? "server.start" : "server.stop", server.id),
  }));
  return out;
}

// Which row is lit is Coral's to say, by its key: ↑ ↓ and the pointer never wait on a draw.
function row(server: Server) {
  return MenuRow({
    key: server.id,
    label: server.port + ", " + server.line,
    action: press("servers.row", server.id),
    // A job's row is its Stop: on a right-click too.
    menu: server.kind === "job" ? [{ label: "Stop", action: press("server.stop", server.id) }] : undefined,
  },
    ListRow({ key: "line", value: server.port, label: server.line, opacity: server.stopped ? 0.6 : undefined }),
    ...buttons(server));
}

export function view(data: { servers?: Servers }) {
  const s = data.servers ?? NONE;
  const header = Header({ key: "header", title: "Running servers" },
    FilterChip({
      label: s.project + " only",
      on: s.only,
      tip: s.only ? "Show every project's servers" : "Show only this project's servers",
      action: press("servers.filter"),
    }));
  if (!s.groups.length) {
    return stack({ gap: 0 }, header,
      Note({ key: "empty", text: s.only ? "Nothing running in " + s.project : "Nothing running", style: "body", padding: { x: 8, y: 6 } }));
  }
  const groups = s.groups.map((group, g) => stack({ key: group.id, gap: 2 },
    ProjectTitle({ key: "title", name: group.name, placeColor: group.color, padding: { x: 8, top: g === 0 ? 0 : 8, bottom: 2 } }),
    ...group.servers.map(row)));
  return stack({ gap: 0 }, header, stack({ key: "list", gap: 2 }, ...groups));
}
