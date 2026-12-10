#!/usr/bin/env python3
"""Determinism lint for Swift tests (T0.11).

Usage: python3 -I terminal/scripts/test-lint.py [paths...]
Default path: terminal/CoralTerminalTests (found relative to this file).

Prints `file:line: rule: message` per hit. Exit 1 on any unexempted hit, else 0.
Exempt a hit with a comment on the same line or the line above:
    // lint: allow <rule>: <reason>
A reason is required. No reason means the hit stays.
"""
import os
import re
import sys

RULES = ("sleep-then-assert", "duration-assert", "fixed-port", "live-host")

SLEEP = re.compile(r"\b(Thread\.sleep|usleep|Task\.sleep)\s*\(|(?<![.\w])sleep\s*\(")
ASSERT = re.compile(r"\bXCTAssert\w*\s*\(|#expect\s*\(|#require\s*\(|\bXCTUnwrap\s*\(")
# Anything between sleep and assert that waits or polls for a condition.
WAITING = re.compile(
    r"\b(while|repeat|wait\w*|poll\w*|eventually|expectation|fulfill\w*|receive|"
    r"deadline|until|spin\w*|settle\w*)\b|\bfor\b.*\bwhere\b"
)
LOOP_HEAD = re.compile(r"^\s*(\}\s*)?(while|repeat|for)\b|\bwhile\b[^{]*\{|\bfor\b[^{]*\bwhere\b")
FUNC = re.compile(r"\bfunc\s+\w+")
LOOKAHEAD = 6

TIME_NOW = re.compile(
    r"timeIntervalSince\s*\((?!\s*1970)|CFAbsoluteTimeGetCurrent|DispatchTime\.now\(\)|"
    r"ContinuousClock|SuspendingClock|clock\.measure|"
    r"XCTAssert(Less|Greater)Than(OrEqual)?\s*\(\s*[\w.]*\b(elapsed|took|latency)\b|"
    r"uptimeNanoseconds|mach_absolute_time|ProcessInfo\.processInfo\.systemUptime"
)

LIVE_HOST = [
    (re.compile(r"HostSocket\.defaultPath\s*\("), "HostSocket.defaultPath() is the real user's socket; use a temp HOME"),
    (re.compile(r"HostSocket\.runFolder\s*\(\s*\)"), "HostSocket.runFolder() without home: is the real ~/.coral/run"),
    (re.compile(r"HostSocket\.runFolder\s*\((?!\s*home\s*:)"), "HostSocket.runFolder(...) needs home: a temp folder"),
    (re.compile(r"\bAgentGuard\.appSupportFolder\b"), "AgentGuard.appSupportFolder is the real Application Support folder"),
    (re.compile(r"\bTerminalDatabase\s*\(\s*\)"), "TerminalDatabase() with the default path opens the real database"),
    (re.compile(r"\bTerminalDatabase\.(shared|default|standard)\b"), "the shared TerminalDatabase is the real database"),
    (re.compile(r"\bNSHomeDirectory\s*\(\s*\)"), "NSHomeDirectory() is the real home folder"),
    (re.compile(r"homeDirectoryForCurrentUser"), "homeDirectoryForCurrentUser is the real home folder"),
    (re.compile(r"urls\s*\(\s*for:\s*\.applicationSupportDirectory"), "the real Application Support folder"),
    (re.compile(r"~/Library/Application Support/Coral Terminal"), "path of the real Coral Terminal data folder"),
]
# A real https URL only counts when something in the test uses it to connect.
NET_USE = re.compile(r"URLSession|URLRequest|dataTask|\.data\s*\(\s*from|NWConnection|\bcurl\b|\bwget\b|contentsOf\s*:|URL\s*\(\s*string")
URL_LIT = re.compile(r"https?://([A-Za-z0-9.\-]+)")
SAFE_HOSTS = re.compile(r"(^|\.)(example\.(com|org|net)|invalid|localhost|test|example)$|^x\.dev$")

NET_CONTEXT = re.compile(
    r"\bbind\s*\(|\blisten\s*\(|\bconnect\s*\(|NWListener|NWConnection|URLSession|http\.server|http-server|"
    r"\bnc\s+-l|sockaddr_in|SOCK_STREAM|SOCK_DGRAM|AF_INET|socket\s*\("
)
PORT_PATTERNS = [
    re.compile(r"\b(localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]):(?!0\b)\d{2,5}\b"),
    re.compile(r"\bsin_port\s*=\s*(in_port_t\s*\()?\s*(CFSwapInt16HostToBig|htons|UInt16\(bigEndian:)?\s*\(?\s*[1-9]\d*\b"),
    re.compile(r"\bhtons\s*\(\s*[1-9]\d*\s*\)"),
    re.compile(r"\bNWEndpoint\.Port\s*\(\s*(integerLiteral:\s*)?[1-9]\d*\s*\)"),
    re.compile(r"\bhttp\.server\s+[1-9]\d{2,4}\b"),
    re.compile(r"\bnc\s+-l\s+[1-9]\d{2,4}\b"),
    re.compile(r"\bport\s*:\s*(UInt16\s*\()?[1-9]\d{2,4}\b"),
]
PORT_NEEDS_CONTEXT = PORT_PATTERNS[-1:]  # `port: 3000` alone is often plain data
CONTEXT_RADIUS = 6

ALLOW = re.compile(r"//\s*lint:\s*allow\s+([a-z\-]+)\s*:\s*(\S.*)$")


def strip(line, in_str=None):
    """Blank string literals and drop a trailing // comment, so braces and words inside don't count.
    Returns the code and a version that keeps strings (for URL and path rules)."""
    out, keep, i, n = [], [], 0, len(line)
    while i < n:
        c = line[i]
        if c == "/" and line[i:i + 2] == "//":
            break
        if c == '"':
            j = i + 1
            while j < n and line[j] != '"':
                j += 2 if line[j] == "\\" else 1
            keep.append(line[i:j + 1])
            out.append('""')
            i = j + 1
            continue
        out.append(c)
        keep.append(c)
        i += 1
    return "".join(out), "".join(keep)


def exemptions(lines):
    """Map line index -> set of rules allowed there (same line or the line above)."""
    allowed = {}
    for i, line in enumerate(lines):
        m = ALLOW.search(line)
        if not m:
            continue
        rule = m.group(1)
        allowed.setdefault(i, set()).add(rule)
        if line.strip().startswith("//"):
            allowed.setdefault(i + 1, set()).add(rule)
    return allowed


def lint_text(path, text):
    raw = text.split("\n")
    code, kept = [], []
    in_block = False
    for line in raw:
        # Drop /* */ comments crudely; keep line count.
        if in_block:
            if "*/" in line:
                line = line.split("*/", 1)[1]
                in_block = False
            else:
                code.append("")
                kept.append("")
                continue
        if "/*" in line and "*/" not in line.split("/*", 1)[1]:
            line = line.split("/*", 1)[0]
            in_block = True
        c, k = strip(line)
        code.append(c)
        kept.append(k)

    allowed = exemptions(raw)
    hits = []

    def add(i, rule, msg):
        if rule in allowed.get(i, ()):
            return
        hits.append((path, i + 1, rule, msg))

    # Block stack: (header_line_index, is_loop, depth_before)
    stack = []
    loop_at = [False] * len(code)   # line is inside a loop block (or is a loop head)
    depth_at = [0] * len(code)
    for i, c in enumerate(code):
        depth_at[i] = len(stack)
        in_loop = any(s[1] for s in stack) or bool(LOOP_HEAD.search(c))
        loop_at[i] = in_loop
        for ch in c:
            if ch == "{":
                stack.append((i, bool(LOOP_HEAD.search(c)) and c.index(ch) >= 0))
            elif ch == "}":
                if stack:
                    stack.pop()
    # The line-level loop test above marks every block opened on a loop line as a loop. Good enough: a
    # `while x { ... }` opens one block on that line. Closures on the same line are rare.

    for i, c in enumerate(code):
        # sleep-then-assert
        if SLEEP.search(c) and not loop_at[i]:
            d0 = depth_at[i]
            seen = 0
            for j in range(i + 1, len(code)):
                cj = code[j]
                if not cj.strip():
                    continue
                if FUNC.search(cj) or depth_at[j] < d0:
                    break
                seen += 1
                if seen > LOOKAHEAD:
                    break
                if ASSERT.search(cj):
                    add(i, "sleep-then-assert",
                        f"sleep, then an assert at line {j + 1} with no wait or poll between; poll for the condition with a deadline")
                    break
                if WAITING.search(cj):
                    break
        # duration-assert: the assert line itself, or a variable holding a duration passed to an assert
        if ASSERT.search(c) and TIME_NOW.search(c):
            add(i, "duration-assert", "asserts on elapsed time; timing varies with load. Assert on behaviour, or give a wide written bound")
        # fixed-port
        for pat in PORT_PATTERNS:
            if pat.search(kept[i]):
                lo, hi = max(0, i - CONTEXT_RADIUS), min(len(code), i + CONTEXT_RADIUS + 1)
                ctx = "\n".join(kept[lo:hi])
                if pat in PORT_NEEDS_CONTEXT and not NET_CONTEXT.search(ctx):
                    continue
                add(i, "fixed-port", "literal port; bind port 0 and read the port back")
                break
        # live-host
        for pat, msg in LIVE_HOST:
            if pat.search(code[i]) or pat.search(kept[i]):
                # NSHomeDirectory inside an assert is a safety check that the test HOME is not the real one.
                if "NSHomeDirectory" in pat.pattern and ASSERT.search(c):
                    continue
                add(i, "live-host", msg)
                break
        else:
            if NET_USE.search(kept[i]):
                for m in URL_LIT.finditer(kept[i]):
                    if not SAFE_HOSTS.search(m.group(1)):
                        add(i, "live-host", f"real network host {m.group(1)}; use a local fake or example.com")
                        break

    # An allow comment without a reason is not an exemption: say so, so it is fixed.
    for i, line in enumerate(raw):
        if re.search(r"//\s*lint:\s*allow\b", line) and not ALLOW.search(line):
            hits.append((path, i + 1, "bad-exemption", "a `lint: allow` comment needs `<rule>: <reason>`"))
    hits.sort(key=lambda h: (h[1], h[2]))
    return hits


def swift_files(paths):
    for p in paths:
        if os.path.isfile(p):
            yield p
        else:
            for root, dirs, files in os.walk(p):
                dirs.sort()
                for f in sorted(files):
                    if f.endswith(".swift"):
                        yield os.path.join(root, f)


def main(argv):
    paths = argv or [os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "CoralTerminalTests")]
    hits = []
    for f in swift_files(paths):
        with open(f, encoding="utf-8", errors="replace") as fh:
            hits += lint_text(os.path.relpath(f), fh.read())
    for path, line, rule, msg in hits:
        print(f"{path}:{line}: {rule}: {msg}")
    if hits:
        print(f"{len(hits)} hit(s). Fix them or add `// lint: allow <rule>: <reason>`.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
