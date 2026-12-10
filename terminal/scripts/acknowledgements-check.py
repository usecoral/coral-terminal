#!/usr/bin/env python3
"""T1.7: checks a built Coral Terminal against its acknowledgements, so the list can't drift from what ships.

    python3 -I terminal/scripts/acknowledgements-check.py "<path>/Coral Terminal.app" [--symbols <DWARF file>]

A release (archive) build strips the app binary, so pass its dSYM's DWARF file (`Coral Terminal.app.dSYM/Contents/
Resources/DWARF/Coral Terminal`) as `--symbols`: it keeps the full symbol table. Without it, the binary itself must
still have its symbols (a plain Release or Debug build).

Reads the manifest the app carries (Contents/Resources/Acknowledgements/acknowledgements.json) and checks:
  1. every part has its license text in the app and its evidence in the build (below);
  2. nothing ships that no part names: every member of the GhosttyKit and GhosttyVt archives belongs to a part or,
     for code the app must not carry (LGPL libintl, stb_image), defines no symbol the app has; every framework,
     resource bundle and non-system library a binary loads is a part's; and no Swift package the project resolves
     but doesn't list (supabase-swift and friends come with CoralKit) is linked; and every XPC service's resources
     are a part's or Coral's own (OWN_XPC_RESOURCES).

Evidence kinds: `symbol` (in the symbol table), `string` and `utf16` (bytes in the app binary, UTF-16BE for font
name tables), `zig` (a `l_<match>` symbol in GhosttyKit's Zig object), `member` (a GhosttyKit archive member), `xpc`
(in the symbol table of every XPC service, the mods runner), `path` (inside the app). Zig code keeps no symbol names or debug info in the linked app, so `zig` only shows the module is
in the object the app links whole, not that dead stripping kept some of it; parts with surviving strings use
`string` too. Exits 1 on any failure. Needs only the Xcode command line tools.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
XCFRAMEWORKS = os.path.join(HERE, "..", "Frameworks")
ARCHIVES = [
    os.path.join(XCFRAMEWORKS, "GhosttyKit.xcframework", "macos-arm64_x86_64", "ghostty-internal.a"),
    # Linked into coral-pty-host.
    os.path.join(XCFRAMEWORKS, "GhosttyVt.xcframework", "macos-arm64_x86_64", "libghostty-vt.a"),
]

# Each archive member: the part it belongs to, or "absent" for code the app must not link (each of its symbols is
# checked missing from the app). A member nothing here names fails the check: find its library first.
MEMBERS = [
    (r"ghostty_zcu|ghostty-vt-static_zcu|codepoint_width|index_of|vt|zig_macos|ext|base64", "ghostty"),
    (r"compiler_rt", "zig"),
    (r"CodeGen|Constant|GlslangToSpv|InReadableOrder|InfoSink|Initialize|IntermTraverse|Intermediate|Link|Logger"
     r"|ParseContextBase|ParseHelper|PoolAlloc|Pp\w*|RemoveTree|ResourceLimits|Scan|ShaderLang|SpirvIntrinsics"
     r"|SpvBuilder|SpvPostProcess|SymbolTable|Versions|attribute|disassemble|doc|glslang_\w+|intermOut|iomapper"
     r"|limits|linkValidate|ossource|parseConst|propagateNoContraction|reflection|resource_limits_c", "glslang"),
    (r"spirv_\w+", "spirvCross"),
    (r"adler32|compress|crc32|deflate|gz\w+|infback|inffast|inflate|inftrees|trees|uncompr|zutil", "zlib"),
    (r"autofit|bdf|cff|ft\w+|pcf|pfr|psaux|pshinter|psnames|raster|sdf|sfnt|smooth|svg|truetype|type1|type1cid"
     r"|type42|winfnt", "freetype"),
    (r"png\w*", "libpng"),
    (r"ascii|big5|cp1251|euc_\w+|gb18030|iso8859_\d+|koi8_r|onig_init|reg\w+|sjis\w*|st|unicode\w*|utf16_\w+"
     r"|utf32_\w+|utf8", "oniguruma"),
    (r"simdutf", "simdutf"),
    (r"highway_zcu|per_target|targets|abort", "highway"),
    (r"wuffs-v[\d.]+", "wuffs"),
    (r"imgui\w*", "imgui"),
    (r"dcimgui\w*", "dearBindings"),
    # GNU libintl (LGPL): bundled by Ghostty's build, dropped by a normal link (never -all_load or -force_load).
    (r"bindtextdom|compat|dcgettext|dcigettext|dcngettext|dgettext|dngettext|explodename|finddomain"
     r"|getlocalename_l-unsafe|gettext|hash-string|intl-compat|l10nflist|langprefs|loadmsgcat|localealias"
     r"|localename\S*|log|ngettext|plural\S*|setlocale\S*|textdomain|version", "absent"),
    (r"stb", "absent"),
]

# Swift modules of packages the project resolves but must not link (by mangled module prefix).
NOT_LINKED = ["$s8Supabase", "$s4Auth", "$s9PostgREST", "$s8Realtime", "$s7Storage", "$s9Functions", "$s6Crypto",
              "$s9SwiftASN1", "$s9HTTPTypes", "$s6Clocks", "$s17ConcurrencyExtras", "$s14IssueReporting",
              "$s9SwiftTerm"]


def run(*args):
    return subprocess.run(args, check=True, capture_output=True).stdout


def listing(path):
    return sorted(os.listdir(path)) if os.path.isdir(path) else []


def archive_members(path, scratch):
    """(member name, its defined global symbols) for each member of one slice of the universal archive at `path`,
    duplicate names kept apart."""
    thin = os.path.join(scratch, os.path.basename(path))
    run("lipo", "-thin", "arm64", path, "-output", thin)
    members, current = [], None
    for line in run("nm", "-g", "--defined-only", thin).decode("utf-8", "replace").splitlines():
        header = re.match(r"^.*\((.+\.o)\):$", line)
        if header:
            current = (header.group(1), set())
            members.append(current)
        elif current and line.strip():
            current[1].add(line.split()[-1])
    # A member that defines nothing still counts.
    named = {m for m, _ in members}
    for name in run("ar", "-t", thin).decode().split():
        if name.endswith(".o") and name not in named:
            members.append((name, set()))
    return thin, members


# What the XPC services carry that is Coral's own code, so no part names it.
OWN_XPC_RESOURCES = {"herdr-reader.js"}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("app")
    parser.add_argument("--symbols", help="the dSYM's DWARF file, for a stripped (archived) app")
    options = parser.parse_args()
    app = options.app.rstrip("/")
    ack = os.path.join(app, "Contents/Resources/Acknowledgements")
    binary = os.path.join(app, "Contents/MacOS", "Coral Terminal")
    failures = []
    try:
        parts = json.load(open(os.path.join(ack, "acknowledgements.json")))["parts"]
    except (OSError, ValueError, KeyError) as error:
        sys.exit(f"FAIL the app carries no readable acknowledgements.json ({error})")
    ids = {p["id"] for p in parts}

    data = open(binary, "rb").read()
    symbols = run("nm", "-a", options.symbols or binary).decode("utf-8", "replace")
    if "$s13CoralTerminal" not in symbols:
        sys.exit("FAIL the app binary is stripped: pass its dSYM's DWARF file with --symbols")
    defined = {line.split()[-1] for line in symbols.splitlines() if line.strip()}
    xpc_root = os.path.join(app, "Contents/XPCServices")
    services = [os.path.join(xpc_root, s) for s in listing(xpc_root) if s.endswith(".xpc")]
    service_binaries = [os.path.join(s, "Contents/MacOS", b) for s in services
                        for b in listing(os.path.join(s, "Contents/MacOS"))]
    service_symbols = [run("nm", "-a", b).decode("utf-8", "replace") for b in service_binaries]
    with tempfile.TemporaryDirectory() as scratch:
        kit, kit_members = archive_members(ARCHIVES[0], scratch)
        vt_members = archive_members(ARCHIVES[1], scratch)[1] if os.path.isfile(ARCHIVES[1]) else []
        subprocess.run(["ar", "-x", kit, "ghostty_zcu.o"], cwd=scratch, check=True)
        os.chmod(os.path.join(scratch, "ghostty_zcu.o"), 0o644)
        zig = run("nm", os.path.join(scratch, "ghostty_zcu.o")).decode("utf-8", "replace")

    # 1. Each part: its text and its evidence.
    for part in parts:
        text = os.path.join(ack, part["id"] + ".txt")
        if not os.path.isfile(text) or os.path.getsize(text) < 200:
            failures.append(f"{part['name']}: no license text in the app ({part['id']}.txt)")
        for evidence in part["evidence"]:
            kind, match = evidence["kind"], evidence["match"]
            found = {
                "symbol": lambda: match in symbols,
                "string": lambda: match.encode() in data,
                "utf16": lambda: match.encode("utf-16-be") in data,
                "zig": lambda: (" l_" + match) in zig,
                "member": lambda: any(m == match for m, _ in kit_members),
                "path": lambda: os.path.exists(os.path.join(app, match)),
                "xpc": lambda: bool(service_symbols) and all(match in s for s in service_symbols),
            }[kind]()
            if not found:
                failures.append(f"{part['name']}: listed, but the build has no {kind} {match!r} (still shipped?)")

    # 2. Nothing ships unlisted.
    for archive, members in [("GhosttyKit", kit_members), ("GhosttyVt", vt_members)]:
        for member, its_symbols in members:
            name = member[:-2]
            owner = next((o for pattern, o in MEMBERS if re.fullmatch(pattern, name)), None)
            if owner is None:
                failures.append(f"{archive} member {member} belongs to no part: find its library and list it")
            elif owner == "absent":
                linked = sorted(its_symbols & defined)
                if linked:
                    failures.append(f"{archive} member {member} is linked into the app ({linked[0]})")
            elif owner not in ids:
                failures.append(f"{archive} member {member} belongs to {owner}, which isn't listed")
    paths = {e["match"] for p in parts for e in p["evidence"] if e["kind"] == "path"}
    shipped = [f"Contents/Frameworks/{e}" for e in listing(os.path.join(app, "Contents/Frameworks"))]
    shipped += [f"Contents/Resources/{e}" for e in listing(os.path.join(app, "Contents/Resources"))
                if e.endswith(".bundle")]
    for entry in shipped:
        if entry not in paths:
            failures.append(f"{entry} ships, but no part names it")
    named = {os.path.basename(m) for m in paths if "/XPCServices/" in m}
    for service in services:
        for entry in listing(os.path.join(service, "Contents/Resources")):
            if entry.endswith(".js") and entry not in named and entry not in OWN_XPC_RESOURCES:
                failures.append(f"{os.path.basename(service)} carries {entry}, but no part names it")
    helpers = os.path.join(app, "Contents/Helpers")
    for path in [binary] + [os.path.join(helpers, h) for h in listing(helpers)] + service_binaries:
        for line in run("otool", "-L", "-arch", "arm64", path).decode().splitlines()[1:]:
            library = line.strip().split(" (")[0]
            if library.startswith(("/usr/lib/", "/System/")) or "@rpath/Sparkle.framework" in library:
                continue
            failures.append(f"{os.path.basename(path)} loads {library}, which no part names")
    for prefix in NOT_LINKED:
        if prefix in symbols:
            failures.append(f"Swift module {prefix[2:].lstrip('0123456789')} is linked, but isn't listed")

    print(f"{len(parts)} parts listed; {len(kit_members) + len(vt_members)} archive members checked")
    for failure in failures:
        print("FAIL", failure)
    if failures:
        sys.exit(1)
    print("OK: the list matches the build")


if __name__ == "__main__":
    main()
