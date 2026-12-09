# herdr_layouts_l5_count.py DIR: what the gallery's layouts put where Coral's bar items would go (P4.2 L5).
# DIR is the folder herdr-layouts-survey.sh downloaded into. The files are read as data, never run.
import json, sys, os, hashlib, collections
d = sys.argv[1]; seen = {}; C = collections.Counter
for f in sorted(os.listdir(d)):
    if not f.endswith(".json"): continue
    raw = open(os.path.join(d, f), "rb").read()
    seen.setdefault(hashlib.sha256(raw).hexdigest(), (f, raw))
OWN = {"tabs", "spaces", "agents", "workspace-chrome", "workspace-status", "pane", "files", "changes"}
files = 0; mods = C(); lay_mods = C(); tabs_h = C(); tabs_parent = C(); tabs_in_stack = 0; tabs_hidden = 0
first_strip_h = C(); strips = C(); rails = C(); no_tabs = 0; no_spaces_agents = 0; no_default_any = 0
tabs_w = C(); small = C(); tabs_place = C(); bottom_h = C(); status_h = C()
def px(n):
    s = n.get("size") or {}
    return s.get("px") if isinstance(s, dict) else None
def mod(n):
    c = n.get("content")
    return c.get("mod") if isinstance(c, dict) else None
for name, raw in seen.values():
    try: j = json.loads(raw)
    except Exception: continue
    root = j.get("root", j) if isinstance(j, dict) else None
    if not isinstance(root, dict) or "type" not in root: continue
    files += 1; used = set()
    def walk(n, parent, depth, idx, hidden, instack):
        global tabs_in_stack, tabs_hidden
        if not isinstance(n, dict): return
        hidden = hidden or bool(n.get("hidden"))
        m = mod(n)
        if m:
            used.add(m); mods[m] += 1
            if m == "tabs":
                tabs_h[px(n) if parent and parent.get("type") == "column" else None] += 1
                if parent and parent.get("type") == "row": tabs_w[px(n)] += 1
                tabs_parent[parent.get("type") if parent else None] += 1
                tabs_in_stack += instack; tabs_hidden += hidden
                kids = parent.get("children", []) if parent else []
                tabs_place["first" if idx == 0 else "last" if idx == len(kids) - 1 else "middle"] += 1
            if m == "workspace-status": status_h[px(n)] += 1
        # thin strips and rails: a block or a container given 64 px or less across its parent
        p = px(n)
        if parent and p is not None and p <= 64 and not hidden:
            (strips if parent.get("type") == "column" else rails)[int(p)] += 1
        kids = n.get("children", []) or []
        for i, c in enumerate(kids): walk(c, n, depth + 1, i, hidden, instack or n.get("type") == "stack")
    walk(root, None, 0, 0, False, False)
    for m in used: lay_mods[m] += 1
    if "tabs" not in used: no_tabs += 1
    if not ({"spaces", "agents"} & used): no_spaces_agents += 1
    if not (OWN - {"pane"}) & used: no_default_any += 1
    if root.get("type") == "column" and root.get("children"):
        f0 = root["children"][0]; l0 = root["children"][-1]
        if px(f0) is not None and px(f0) <= 96: first_strip_h[int(px(f0))] += 1
        if px(l0) is not None and px(l0) <= 96 and len(root["children"]) > 1: bottom_h[int(px(l0))] += 1
print("distinct layouts", files)
print("layouts using herdr's own mods:", {m: lay_mods[m] for m in sorted(OWN)})
print("layouts with no `tabs` mod", no_tabs, "| with neither spaces nor agents", no_spaces_agents, "| with none of herdr's own but pane", no_default_any)
print("`tabs` block: parent", dict(tabs_parent), "height in a column", sorted(tabs_h.items(), key=lambda x: -x[1])[:10], "width in a row", dict(tabs_w), "place", dict(tabs_place), "in a stack", tabs_in_stack, "hidden", tabs_hidden)
print("workspace-status height", sorted(status_h.items(), key=lambda x: -x[1])[:8])
print("root column: first child's height (<=96)", sorted(first_strip_h.items()), "last child's", sorted(bottom_h.items()))
print("thin strips (<=64 px tall in a column)", sorted(strips.items()))
print("thin rails (<=64 px wide in a row)", sorted(rails.items()))
