#!/usr/bin/env python3
"""P8.10: pins herdr's own mods and layouts (herdrdev/herdr-app, `defaults/`) to one commit, by each file's size and
SHA-256, as Swift. Coral fetches only these files from GitHub at that commit and refuses any whose bytes differ.

    python3 -I terminal/scripts/herdr_own_pin.py <a herdr-app clone at the commit to pin>

Writes terminal/CoralTerminal/Parts/Herdr/HerdrOwnPin.swift. Takes what Coral reads of a mod (code, `mod.json`,
pictures, up to three folders down) and every `defaults/layouts/*.json`; fonts, sounds and notes are left out.
"""
import hashlib
import os
import subprocess
import sys

KEEP = {".js", ".ts", ".tsx", ".jsx", ".json", ".svg", ".png", ".jpg", ".jpeg", ".gif"}


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    clone = os.path.abspath(sys.argv[1])
    commit = subprocess.check_output(["git", "-C", clone, "rev-parse", "HEAD"], text=True).strip()
    listed = subprocess.check_output(["git", "-C", clone, "ls-files", "-z", "defaults/mods", "defaults/layouts"], text=True)
    rows = []
    for path in sorted(p for p in listed.split("\0") if p):
        inner = path[len("defaults/"):]
        parts = inner.split("/")
        ext = os.path.splitext(path)[1].lower()
        if ext not in KEEP or any(p.startswith(".") for p in parts):
            continue
        if parts[0] == "layouts" and (len(parts) != 2 or ext != ".json"):
            continue
        # mods/<id>/<up to three folders>/<file>
        if parts[0] == "mods" and len(parts) > 6:
            continue
        with open(os.path.join(clone, path), "rb") as f:
            data = f.read()
        rows.append((inner, len(data), hashlib.sha256(data).hexdigest()))
    here = os.path.dirname(os.path.abspath(__file__))
    out = os.path.join(here, "..", "CoralTerminal", "Parts", "Herdr", "HerdrOwnPin.swift")
    lines = [
        "#if MAKE_IT_YOURS",
        "// Written by terminal/scripts/herdr_own_pin.py from herdrdev/herdr-app; don't edit by hand.",
        "",
        "/// herdr's own mods and layouts (`defaults/` in herdrdev/herdr-app, Apache-2.0) as Coral fetches them: one commit, each",
        "/// file by its path under `defaults/`, its size and its SHA-256 (P8.10).",
        "enum HerdrOwnPin {",
        f'    static let commit = "{commit}"',
        "    static let files: [HerdrOwn.File] = [",
    ]
    for inner, size, digest in rows:
        lines.append(f'        .init(path: "{inner}", size: {size}, sha256: "{digest}"),')
    lines += ["    ]", "}", "#endif", ""]
    with open(out, "w") as f:
        f.write("\n".join(lines))
    print(f"{len(rows)} files at {commit[:7]} -> {os.path.relpath(out)}")


if __name__ == "__main__":
    main()
