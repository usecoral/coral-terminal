#!/usr/bin/env python3
"""Writes CoralTerminal/Resources/Themes/gallery-themes.json from site/lib/ghostty-themes.json (gallery themes).

Each Ghostty theme becomes Coral's strict theme shape (LookTheme), under the slug the site and the links use:

    [{"slug", "title", "license", "source", "theme": {"background", "foreground", "selection", "cursor", "ansi": [16]}}]

selection is Ghostty's selection-background, except where it equals the foreground (Ghostty inverts the text with
selection-foreground; Coral has no selection text color): then a 25% mix of the foreground into the background, so
selected text stays readable. The site's "Copy file" uses the same rule, so a copied file holds the same theme as the
bundled one (the same colors; the site lays the file out its own way).

Run from anywhere: python3 terminal/scripts/gallery-themes.py. The output is committed; the build never runs this.
"""
import json
import pathlib
import re
import sys

here = pathlib.Path(__file__).resolve().parent.parent
source = here.parent / "site" / "lib" / "ghostty-themes.json"
target = here / "CoralTerminal" / "Resources" / "Themes" / "gallery-themes.json"
HEX = re.compile(r"^#[0-9a-f]{6}$")


def slug(name):
    s = re.sub(r"[^a-z0-9]+", "-", name.lower())
    return re.sub(r"-+", "-", s).strip("-")


def color(text):
    text = text.lower()
    if not HEX.match(text):
        sys.exit(f"gallery-themes: not #rrggbb: {text!r}")
    return text


def mix(bg, fg, amount=0.25):
    b = [int(bg[i:i + 2], 16) for i in (1, 3, 5)]
    f = [int(fg[i:i + 2], 16) for i in (1, 3, 5)]
    # Round half up, as JavaScript's Math.round does for these positive values.
    return "#" + "".join(f"{int(x + (y - x) * amount + 0.5):02x}" for x, y in zip(b, f))


def main():
    themes = json.loads(source.read_text())["themes"]
    out, seen = [], set()
    for t in themes:
        s = slug(t["name"])
        if not s or s in seen or s in ("coral", "black") or len(s) > 40:
            sys.exit(f"gallery-themes: bad or repeated slug {s!r} for {t['name']!r}")
        seen.add(s)
        bg, fg = color(t["bg"]), color(t["fg"])
        sel = color(t["selBg"])
        if sel == fg:
            sel = mix(bg, fg)
        palette = [color(c) for c in t["palette"]]
        if len(palette) != 16:
            sys.exit(f"gallery-themes: {t['name']!r} has {len(palette)} ansi colors")
        theme = {"background": bg, "foreground": fg, "selection": sel, "cursor": color(t["cursor"]), "ansi": palette}
        out.append({"slug": s, "title": t["name"], "license": t["license"], "source": t["source"], "theme": theme})
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(json.dumps(out, ensure_ascii=False, indent=1) + "\n")
    print(f"gallery-themes: {len(out)} themes -> {target.relative_to(here.parent)}")


main()
