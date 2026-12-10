"""Counts what herdr's shared layout files say (see herdr-layouts-survey.sh). Reads JSON only."""
import collections
import json
import os
import sys


def px(node):
    size = node.get("size")
    return size.get("px") if isinstance(size, dict) else None


def walk(node, depth, used, facts):
    facts["nodes"] += 1
    facts["depth"] = max(facts["depth"], depth)
    used.add("type=" + str(node.get("type")))
    for key, value in node.items():
        used.add(key)
        if key == "background":
            kind = "image" if isinstance(value, dict) and "image" in value else "gradient" if isinstance(value, dict) else "color"
            used.add("background:" + kind)
        if key == "theme":
            used.add("theme:" + ("pair" if isinstance(value, dict) else "name"))
        if key == "floating" and isinstance(value, list):
            for block in value:
                if isinstance(block, dict):
                    used.update("floating." + k for k in block)
    content = node.get("content")
    if isinstance(content, dict):
        used.update("content." + k for k in content)
        if "mod" in content:
            facts["views"] += 1
            facts["mods"].add(str(content["mod"]))
        if "tab" in content or "terminal" in content or "agent" in content:
            facts["terminals"] += 1
        pane = content.get("pane")
        if isinstance(pane, dict):
            used.update("pane." + k for k in pane)
            if isinstance(pane.get("header"), dict):
                used.update("pane.header." + k for k in pane["header"])
    size = node.get("size")
    if isinstance(size, dict):
        used.update("size." + k for k in size)
    for child in node.get("children") or []:
        if isinstance(child, dict):
            walk(child, depth + 1, used, facts)


def main(folder):
    per = collections.Counter()
    rows = []
    seen = set()
    for name in sorted(os.listdir(folder)):
        if not name.endswith(".json"):
            continue
        try:
            with open(os.path.join(folder, name)) as file:
                root = json.load(file)
        except (OSError, ValueError):
            continue
        if not isinstance(root, dict) or "type" not in root:
            continue
        key = json.dumps(root, sort_keys=True)
        if key in seen:
            continue
        seen.add(key)
        used = set()
        facts = dict(nodes=0, depth=0, views=0, mods=set(), terminals=0)
        walk(root, 1, used, facts)
        per.update(used)
        kids = [c for c in (root.get("children") or []) if isinstance(c, dict)]
        first = kids[0] if kids else {}
        first_content = first.get("content") if isinstance(first.get("content"), dict) else {}
        own_bar = (root.get("type") == "column" and first.get("type") == "block" and px(first) is not None
                   and px(first) <= 96 and "mod" in first_content)
        rows.append(dict(root=root.get("type"), own_bar=own_bar, **facts))
    count = collections.Counter
    print("layouts (distinct, with a root type):", len(rows))
    print("root:", dict(count(r["root"] for r in rows)))
    print("root is a row (a column spans the window's full height):", sum(r["root"] == "row" for r in rows))
    print("root is a column whose first child is a view's strip of 96 px or less (the look's own bar):",
          sum(r["own_bar"] for r in rows))
    print("deepest:", max(r["depth"] for r in rows), "| most nodes:", max(r["nodes"] for r in rows),
          "| most view blocks:", max(r["views"] for r in rows))
    print("terminal blocks per layout:", dict(sorted(count(r["terminals"] for r in rows).items())))
    print("one view in two or more places:", sum(r["views"] > len(r["mods"]) for r in rows))
    print("\nlayouts that use each thing:")
    for key, uses in sorted(per.items(), key=lambda item: (-item[1], item[0])):
        print(f"{uses:4d}  {key}")


if __name__ == "__main__":
    main(sys.argv[1])
