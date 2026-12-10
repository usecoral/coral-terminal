// Coral's own tab strip (P4.6): tabs on top's row under the bar, drawn from this file by the same runner as any mod.
// This file says what the row holds and in what order. Coral draws each piece from the window as it is now: the open
// project, Overview, every tab and group (with its mark, status and needs you, its rename, drag and menu), "N more"
// and the put-away tabs, so nothing the person does waits on a draw. A piece Coral doesn't show now (no project, nothing
// out of sight) is nothing here. The tabs and "N more" are always in the row: they are how the person switches, and
// how a tab that needs them is found.
import { row } from "coral/primitives";
import { StripTabs } from "coral/strip-tabs";
import { StripButton } from "coral/strip-button";

type Kind = "project" | "home" | "more" | "away" | "new";

// Coral runs these for its own file only, as the native strip's clicks. A copy of it presses them in vain.
function press(name: string) {
  return { action: name };
}

function button(kind: Kind) {
  return StripButton({ key: kind, kind, action: press("strip." + kind) });
}

export function view() {
  return row({ gap: 4 },
    button("project"),
    button("home"),
    StripTabs({ key: "tabs" }),
    button("more"),
    button("away"),
    StripButton({ key: "new", kind: "new", action: press("strip.new"), padding: { leading: 4 } }));
}
