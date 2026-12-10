import Foundation

/// The changes view's sample data (U.6): every scope's changes for the agent tabs that changed something,
/// matching their inspector's Changes rows. T3.8 replaces it with real diffs.
enum SampleChanges {
    /// Every scope's changes for a tab; nil when the tab changed nothing (shells, idle agents).
    static func sets(for tab: String) -> [ChangeScope: ChangeSet]? {
        switch tab {
        case "claude-1": claudeOne()
        case "codex-1": codexOne()
        case "codex-2": codexTwo()
        default: nil
        }
    }

    /// What Sample > "Agent edits again" adds: the next hunk the tab's agent writes, in a file of its
    /// This turn changes.
    static func nextEdit(for tab: String) -> (path: String, hunk: Hunk)? {
        switch tab {
        case "claude-1":
            // After query.ts's last line (old 190 is past the end of the diff, new 216 after +26).
            var d = Draft(old: 190, new: 216)
            d.hunk(#"Line 190 · function warm()"#, [
                .keep(#"export function warm(): void {"#),
                .add(#"  for (const q of topQueries(20)) void search(q)"#, hl: ["topQueries(20)"]),
                .add(#"  stats.warmed += 20"#),
                .add(#"  log.debug("search cache warmed")"#),
                .keep(#"}"#),
            ])
            return ("src/search/query.ts", d.hunks[0])
        case "codex-1":
            var d = Draft(old: 0, new: 45) // an added file has no old lines
            d.hunk(#"Line 45 · alt text"#, [
                .add(#""#),
                .add(#"export function badgeAlt(badge: Badge): string {"#),
                .add(#"  return `${badge.label}: ${badge.value}`"#, hl: ["badge.label"]),
                .add(#"}"#),
            ])
            return ("src/badge.ts", d.hunks[0])
        case "codex-2":
            var d = Draft(old: 59, new: 66)
            d.hunk(#"Line 59 · it("ignores a clock that jumps back")"#, [
                .keep(#"  it("ignores a clock that jumps back", async () => {"#),
                .add(#"    const session = await login("ana")"#),
                .add(#"    vi.setSystemTime(Date.now() - 60 * 1000)"#, hl: ["- 60 * 1000"]),
                .add(#"    expect(session.expired).toBe(false)"#),
                .keep(#"  })"#),
            ])
            return ("test/auth.test.ts", d.hunks[0])
        default:
            return nil
        }
    }

    // MARK: Tabs

    private static let claude = ChangeAuthor(kind: .claudeCode, name: "Claude 1", when: "turn 3 · 2 min ago")
    private static let claudeEarlier = ChangeAuthor(kind: .claudeCode, name: "Claude 1", when: "turn 1 · 40 min ago")
    private static let codexEarlier = ChangeAuthor(kind: .codex, name: "Codex 1", when: "turn 2 · 4 min ago")
    private static let codexOneAuthor = ChangeAuthor(kind: .codex, name: "Codex 1", when: "turn 1 · 9 min ago")

    private static func claudeOne() -> [ChangeScope: ChangeSet] {
        let tests = "41 passed after these changes"
        let turn = [queryFile(), queryTestFile()]
        let query = queryFile()
        let since = ChangedFile(path: query.path, status: .modified, segments: Array(query.segments[6...]))
        let routes = routesFile()
        let uncommitted = [
            owned(queryFile(), by: claude), owned(queryTestFile(), by: claude), routes, owned(badgeFile(), by: codexEarlier),
            owned(readmeFile(), by: .you), lockfile(), binary(), largeFile(),
        ]
        let branch = uncommitted + [owned(docsFile(), by: claudeEarlier)]
        return [
            .thisTurn: ChangeSet(scope: .thisTurn, files: turn, tests: tests),
            .sinceLastLooked: ChangeSet(scope: .sinceLastLooked, files: [since], tests: tests),
            .uncommitted: ChangeSet(scope: .uncommitted, files: uncommitted, tests: tests),
            .branch: ChangeSet(scope: .branch, files: branch, tests: tests),
        ]
    }

    private static func codexOne() -> [ChangeScope: ChangeSet] {
        let tests = "12 passed after these changes"
        let turn = [readmeFile(), badgeFile()]
        let uncommitted = [owned(readmeFile(), by: codexOneAuthor), owned(badgeFile(), by: codexOneAuthor),
                           owned(gitignoreFile(), by: .you)]
        return [
            .thisTurn: ChangeSet(scope: .thisTurn, files: turn, tests: tests),
            .sinceLastLooked: ChangeSet(scope: .sinceLastLooked, files: [badgeFile()], tests: tests),
            .uncommitted: ChangeSet(scope: .uncommitted, files: uncommitted, tests: tests),
            .branch: ChangeSet(scope: .branch, files: uncommitted, tests: tests),
        ]
    }

    private static func codexTwo() -> [ChangeScope: ChangeSet] {
        let tests = "50 runs passed after these changes"
        let turn = [authFile()]
        return Dictionary(uniqueKeysWithValues: ChangeScope.allCases.map {
            ($0, ChangeSet(scope: $0, files: turn, tests: tests))
        })
    }

    /// The file with one writer: every hunk and the file's list say so.
    private static func owned(_ file: ChangedFile, by author: ChangeAuthor) -> ChangedFile {
        var file = file
        file.authors = [author]
        file.segments = file.segments.map {
            if case .hunk(var h) = $0 { h.author = author; return .hunk(h) }
            return $0
        }
        return file
    }

    // MARK: Files

    /// src/search/query.ts: +38 −12 in five hunks, the Figma design's file.
    private static func queryFile() -> ChangedFile {
        var d = Draft()
        d.hunk(#"Line 1 · imports"#, [
            .keep(#"import { db } from "../db""#),
            .keep(#"import { cache } from "./cache""#),
            .keep(#"import type { Hit, Row } from "./types""#),
            .drop(#"import { SQL } from "./sql""#),
            .add(#"import { SQL, RANK_SQL } from "./sql""#, hl: ["RANK_SQL"]),
            .add(#"import { topQueries } from "./top""#),
            .keep(#""#),
            .keep(#"const MAX_ROWS = 200"#),
            .keep(#"const stats = { warmed: 0, resets: 0, dropped: 0 }"#),
            .keep(#""#),
        ])
        d.gap(untilOld: 40)
        d.hunk(#"Line 40 · export async function search()"#, [
            .keep(#"export async function search(q: string) {"#),
            .drop(#"  const rows = await db.query(SQL, [q])"#, hl: ["q"]),
            .add(#"  const key = clean(q)"#),
            .add(#"  const hit = cache.get(key)"#),
            .add(#"  if (hit) return hit"#),
            .add(#"  const rows = await db.query(SQL, [key])"#, hl: ["key"]),
            .add(#"  cache.set(key, rows)"#),
            .keep(#"  return rows"#),
            .keep(#"}"#),
        ])
        d.gap(untilOld: 108)
        d.hunk(#"Line 108 · function clean()"#, [
            .keep(#"function clean(q: string) {"#),
            .drop(#"  return q.trim()"#),
            .add(#"  return q.trim().toLowerCase()"#, hl: [".toLowerCase()"]),
            .keep(#"}"#),
        ])
        d.gap(untilOld: 120)
        d.hunk(#"Line 120 · function toHit()"#, [
            .keep(#"function toHit(row: Row): Hit {"#),
            .drop(#"  return { id: row.id, title: row.title }"#),
            .add(#"  return {"#),
            .add(#"    id: row.id,"#),
            .add(#"    title: row.title,"#),
            .add(#"    score: row.score ?? 0,"#, hl: ["score: row.score ?? 0,"]),
            .add(#"  }"#),
            .keep(#"}"#),
        ])
        d.gap(untilOld: 140)
        d.hunk(#"Line 140 · export function invalidate()"#, [
            .keep(#"export function invalidate(prefix?: string) {"#),
            .drop(#"  if (prefix) {"#),
            .drop(#"    for (const key of cache.keys()) {"#),
            .drop(#"      if (key.startsWith(prefix)) cache.delete(key)"#),
            .drop(#"    }"#),
            .drop(#"  } else {"#),
            .drop(#"    cache.clear()"#),
            .drop(#"  }"#),
            .drop(#"  log.debug("search cache invalidated")"#),
            .add(#"  const started = performance.now()"#),
            .add(#"  if (!prefix) {"#),
            .add(#"    cache.clear()"#),
            .add(#"    stats.resets += 1"#),
            .add(#"    return"#),
            .add(#"  }"#),
            .add(#"  let dropped = 0"#),
            .add(#"  for (const key of cache.keys()) {"#),
            .add(#"    if (!key.startsWith(prefix)) continue"#),
            .add(#"    cache.delete(key)"#),
            .add(#"    dropped += 1"#),
            .add(#"  }"#),
            .add(#"  stats.dropped += dropped"#),
            .add(#"  log.debug("search cache invalidated", {"#),
            .add(#"    prefix,"#),
            .add(#"    dropped,"#),
            .add(#"    left: cache.size,"#),
            .add(#"  })"#),
            .add(#"  if (dropped > MAX_DROP_WARN) {"#),
            .add(#"    log.warn("search cache dropped a lot", { prefix, dropped })"#),
            .add(#"  }"#),
            .add(#"  scheduleWarm(prefix)"#),
            .add(#"  metrics.count("search.cache.invalidate")"#),
            .add(#"  metrics.gauge("search.cache.size", cache.size)"#),
            .add(#"  metrics.timing("search.cache.invalidate.ms", performance.now() - started)"#),
            .keep(#"}"#),
        ])
        return ChangedFile(path: "src/search/query.ts", status: .modified, segments: d.segments)
    }

    /// src/search/query.test.ts: +9.
    private static func queryTestFile() -> ChangedFile {
        var d = Draft(old: 22, new: 22)
        d.hunk(#"Line 22 · describe("search")"#, [
            .keep(#"describe("search", () => {"#),
            .keep(#"  beforeEach(() => cache.clear())"#),
            .add(#"  it("reuses the cached rows for the same query", async () => {"#),
            .add(#"    const spy = vi.spyOn(db, "query")"#),
            .add(#"    await search("Coral")"#),
            .add(#"    await search("coral")"#),
            .add(#"    expect(spy).toHaveBeenCalledTimes(1)"#, hl: ["toHaveBeenCalledTimes(1)"]),
            .add(#"  })"#),
            .add(#"  it("ignores case and spaces around the query", async () => {"#),
            .add(#"    expect(await search("  CORAL ")).toEqual(await search("coral"))"#),
            .add(#"  })"#),
            .keep(#"  it("finds a row by title", async () => {"#),
            .keep(#"    const rows = await search("coral")"#),
            .keep(#"    expect(rows[0].title).toBe("Coral")"#),
        ])
        return ChangedFile(path: "src/search/query.test.ts", status: .modified, segments: d.segments)
    }

    /// src/api/routes.ts: +12 −3, two hunks by two writers.
    private static func routesFile() -> ChangedFile {
        var d = Draft(old: 14, new: 14)
        d.hunk(#"Line 14 · router.get("/search")"#, [
            .keep(#"router.get("/search", async (req, res) => {"#),
            .drop(#"  const q = String(req.query.q)"#),
            .drop(#"  res.json(await search(q))"#),
            .add(#"  const q = String(req.query.q ?? "").slice(0, 200)"#, hl: [#".slice(0, 200)"#]),
            .add(#"  if (!q) return res.status(400).json({ error: "q is required" })"#),
            .add(#"  const started = Date.now()"#),
            .add(#"  const hits = await search(q)"#),
            .add(#"  res.set("Cache-Control", "private, max-age=30")"#),
            .add(#"  log.debug("search", { q, ms: Date.now() - started })"#),
            .add(#"  res.json(hits)"#),
            .keep(#"})"#),
        ], author: codexEarlier)
        d.gap(untilOld: 31)
        d.hunk(#"Line 31 · router.get("/suggest")"#, [
            .keep(#"router.get("/suggest", async (req, res) => {"#),
            .drop(#"  res.json(await suggest(String(req.query.q)))"#),
            .add(#"  const q = String(req.query.q ?? "").trim()"#),
            .add(#"  if (q.length < 2) return res.json([])"#),
            .add(#"  const hits = await search(q)"#),
            .add(#"  res.json(hits.slice(0, 5).map((h) => h.title))"#),
            .add(#"  // suggestions use the same cache as /search"#),
            .keep(#"})"#),
        ], author: claude)
        return ChangedFile(path: "src/api/routes.ts", status: .modified, segments: d.segments,
                           authors: [codexEarlier, claude])
    }

    /// src/badge.ts: a new file, +44.
    private static func badgeFile() -> ChangedFile {
        let source = [
            #"import { readFileSync, writeFileSync } from "node:fs""#,
            #"import { join } from "node:path""#,
            #""#,
            #"const WIDTH = 120"#,
            #"const HEIGHT = 20"#,
            #"const GOOD_MS = 200"#,
            #""#,
            #"export interface Badge {"#,
            #"  label: string"#,
            #"  value: string"#,
            #"  color: string"#,
            #"}"#,
            #""#,
            #"/** Reads the last bench run and turns it into a badge. */"#,
            #"export function latencyBadge(dir: string): Badge {"#,
            #"  const file = join(dir, "bench", "latest.json")"#,
            #"  const run = JSON.parse(readFileSync(file, "utf8"))"#,
            #"  const p95 = Math.round(run.p95)"#,
            #"  return {"#,
            #"    label: "search p95","#,
            #"    value: `${p95} ms`,"#,
            ##"    color: p95 <= GOOD_MS ? "#2e9e5b" : "#e5584a","##,
            #"  }"#,
            #"}"#,
            #""#,
            #"export function renderBadge(badge: Badge): string {"#,
            #"  const split = Math.round(WIDTH * 0.55)"#,
            #"  return ["#,
            #"    `<svg xmlns="http://www.w3.org/2000/svg" width="${WIDTH}" height="${HEIGHT}">`,"#,
            ##"    `  <rect width="${split}" height="${HEIGHT}" fill="#555"/>`,"##,
            #"    `  <rect x="${split}" width="${WIDTH - split}" height="${HEIGHT}" fill="${badge.color}"/>`,"#,
            ##"    `  <g fill="#fff" font-family="Verdana" font-size="11" text-anchor="middle">`,"##,
            #"    `    <text x="${split / 2}" y="14">${badge.label}</text>`,"#,
            #"    `    <text x="${split + (WIDTH - split) / 2}" y="14">${badge.value}</text>`,"#,
            #"    `  </g>`,"#,
            #"    "</svg>","#,
            #"  ].join("\n")"#,
            #"}"#,
            #""#,
            #"export function writeBadge(dir: string, out: string): void {"#,
            #"  const svg = renderBadge(latencyBadge(dir))"#,
            #"  writeFileSync(out, svg)"#,
            #"}"#,
            #"export default latencyBadge"#,
        ]
        var d = Draft(old: 0, new: 1)
        d.hunk(#"Line 1 · new file"#, source.map { .add($0) })
        return ChangedFile(path: "src/badge.ts", status: .added, segments: d.segments)
    }

    /// README.md: +6 −1.
    private static func readmeFile() -> ChangedFile {
        var d = Draft()
        d.hunk(#"Line 1 · intro"#, [
            .keep(#"# search-api"#),
            .keep(#""#),
            .drop(#"Fast search for the catalog."#),
            .add(#"Fast search for the catalog. Median under 60 ms, p95 under 200 ms."#, hl: ["p95 under 200 ms"]),
            .add(#""#),
            .add(#"![search p95](bench/badge.svg)"#),
            .add(#""#),
            .add(#"The badge is rebuilt on every bench run (`npm run bench`)."#),
            .add(#"Click it for the full latency report."#),
            .keep(#""#),
            .keep(#"## Install"#),
        ])
        return ChangedFile(path: "README.md", status: .modified, segments: d.segments)
    }

    /// .gitignore: +1.
    private static func gitignoreFile() -> ChangedFile {
        var d = Draft(old: 3, new: 3)
        d.hunk(#"Line 3 · ignore"#, [
            .keep(#"dist/"#),
            .keep(#".env"#),
            .add(#"bench/latest.json"#),
        ])
        return ChangedFile(path: ".gitignore", status: .modified, segments: d.segments)
    }

    /// test/auth.test.ts: +11 −4.
    private static func authFile() -> ChangedFile {
        var d = Draft(old: 18, new: 18)
        d.hunk(#"Line 18 · describe("session expiry")"#, [
            .keep(#"describe("session expiry", () => {"#),
            .add(#"  beforeEach(() => vi.useFakeTimers())"#, hl: ["vi.useFakeTimers()"]),
            .add(#"  afterEach(() => vi.useRealTimers())"#),
            .keep(#"  it("expires the session after 30 minutes", async () => {"#),
            .keep(#"    const session = await login("ana")"#),
            .drop(#"    await sleep(1_800_100)"#, hl: ["await sleep(1_800_100)"]),
            .add(#"    vi.advanceTimersByTime(30 * 60 * 1000 + 1)"#, hl: ["vi.advanceTimersByTime(30 * 60 * 1000 + 1)"]),
            .keep(#"    expect(session.expired).toBe(true)"#),
            .keep(#"  })"#),
        ])
        d.gap(untilOld: 40)
        d.hunk(#"Line 40 · it("keeps the session alive")"#, [
            .keep(#"  it("keeps the session alive while the user is active", async () => {"#),
            .keep(#"    const session = await login("ana")"#),
            .keep(#"    for (let i = 0; i < 5; i++) {"#),
            .drop(#"      await sleep(600_000)"#),
            .drop(#"      await touch(session)"#),
            .add(#"      vi.advanceTimersByTime(10 * 60 * 1000)"#),
            .add(#"      await touch(session)"#),
            .add(#"      expect(session.expired).toBe(false)"#),
            .keep(#"    }"#),
            .drop(#"    await sleep(100)"#),
            .add(#"    vi.advanceTimersByTime(100)"#),
            .add(#"    expect(await isActive(session)).toBe(true)"#),
            .add(#"    expect(clock.drift()).toBeLessThan(5)"#),
            .add(#"    expect(spy).not.toHaveBeenCalled()"#),
            .add(#"    expect(log.warnings).toEqual([])"#),
            .keep(#"  })"#),
        ])
        return ChangedFile(path: "test/auth.test.ts", status: .modified, segments: d.segments)
    }

    /// docs/search.md: a new file, +22.
    private static func docsFile() -> ChangedFile {
        let text = [
            "# Search", "", "How the catalog search works and why it is fast.", "",
            "## Query path", "",
            "1. The query is trimmed and lowercased by `clean()`.",
            "2. The cache is checked first, keyed by the cleaned query.",
            "3. On a miss, one SQL query runs and the rows are cached.", "",
            "## Cache", "",
            "- Holds the last 500 queries.",
            "- Cleared by `invalidate()` after an import.",
            "- Warmed by `warm()` for the top queries of the day.", "",
            "## Measuring", "",
            "Run `npm run bench`. The README badge shows the p95.", "",
            "Queries over 200 characters are cut.",
            "Empty queries return 400.",
        ]
        var d = Draft(old: 0, new: 1)
        d.hunk(#"Line 1 · new file"#, text.map { .add($0) })
        return ChangedFile(path: "docs/search.md", status: .added, segments: d.segments)
    }

    /// package-lock.json: two hunks, folded as a lockfile.
    private static func lockfile() -> ChangedFile {
        var d = Draft(old: 11, new: 11)
        d.hunk(#"Line 11 · node_modules/lru-cache"#, [
            .keep(#"    "node_modules/lru-cache": {"#),
            .drop(#"      "version": "10.2.0","#),
            .drop(#"      "resolved": "https://registry.npmjs.org/lru-cache/-/lru-cache-10.2.0.tgz","#),
            .drop(#"      "integrity": "sha512-2bIM8x+VAf6JT4bKKYXRW0y8C8w6rkmJ0OPWQ0yVLF0iXFTQe8bC5XJnQbrjoyD4Cq5eB5n1gm4N4kqVxvDsmA==","#),
            .add(#"      "version": "10.4.3","#),
            .add(#"      "resolved": "https://registry.npmjs.org/lru-cache/-/lru-cache-10.4.3.tgz","#),
            .add(#"      "integrity": "sha512-JNAzZcXrCt42VGLuYz0zfAzDfAvJWW6AfYlDBQyDV5DClI2m5sAmK+OIO7s59XfsRsWHp02jAJrRadPRGTt6SQ==","#),
            .keep(#"      "engines": {"#),
            .keep(#"        "node": "14 || >=16.14""#),
        ])
        d.gap(untilOld: 60)
        d.hunk(#"Line 60 · node_modules/vitest"#, [
            .keep(#"    "node_modules/vitest": {"#),
            .drop(#"      "version": "1.6.0","#),
            .drop(#"      "resolved": "https://registry.npmjs.org/vitest/-/vitest-1.6.0.tgz","#),
            .add(#"      "version": "2.1.4","#),
            .add(#"      "resolved": "https://registry.npmjs.org/vitest/-/vitest-2.1.4.tgz","#),
            .keep(#"      "dev": true,"#),
            .keep(#"      "bin": {"#),
        ])
        return ChangedFile(path: "package-lock.json", status: .modified, segments: d.segments, fold: .lockfile)
    }

    /// assets/badge.png: no text diff.
    private static func binary() -> ChangedFile {
        ChangedFile(path: "assets/badge.png", status: .modified, segments: [], fold: .binary("48 KB → 51 KB"))
    }

    /// src/search/rank.ts: 320 added and 40 removed lines, so it opens folded.
    private static func largeFile() -> ChangedFile {
        var d = Draft()
        d.hunk(#"Line 1 · weights"#, large(removed: 10, added: 100, from: 3, lead: ["// Term weights for ranking.", "const weights = new Map<string, number>()"]))
        d.gap(untilOld: 60)
        d.hunk(#"Line 60 · function score()"#, large(removed: 20, added: 120, from: 61, lead: ["export function score(hit: Hit): number {"]))
        d.gap(untilOld: 140)
        d.hunk(#"Line 140 · function sort()"#, large(removed: 10, added: 100, from: 141, lead: ["export function sortHits(hits: Hit[]): Hit[] {"]))
        return ChangedFile(path: "src/search/rank.ts", status: .modified, segments: d.segments, fold: .large)
    }

    private static func large(removed: Int, added: Int, from: Int, lead: [String]) -> [Draft.Op] {
        var ops: [Draft.Op] = lead.map { Draft.Op.keep($0) }
        for i in 0..<removed { ops.append(.drop(#"  weights.set("term\#(from + i)", 1)"#)) }
        for i in 0..<added { ops.append(.add(#"  weights.set("term\#(from + i)", \#(i % 7 + 1).\#(i % 10))"#)) }
        ops.append(.keep("}"))
        return ops
    }
}

// MARK: Building

/// Assembles a file's segments while it keeps the old and new line counters, so numbers are right by construction.
private struct Draft {
    enum Op {
        case keep(String)
        case add(String, hl: [String] = [])
        case drop(String, hl: [String] = [])
    }

    /// The next old and new line numbers.
    var old: Int
    var new: Int
    var segments: [FileSegment] = []

    init(old: Int = 1, new: Int = 1) {
        self.old = old
        self.new = new
    }

    var hunks: [Hunk] { segments.compactMap { if case .hunk(let h) = $0 { h } else { nil } } }

    mutating func hunk(_ header: String, _ ops: [Op], author: ChangeAuthor? = nil) {
        var lines: [DiffLine] = []
        for op in ops {
            switch op {
            case .keep(let text):
                lines.append(DiffLine(kind: .context, old: old, new: new, text: text))
                old += 1
                new += 1
            case .add(let text, let hl):
                lines.append(DiffLine(kind: .added, old: nil, new: new, text: text, changed: Self.ranges(text, hl)))
                new += 1
            case .drop(let text, let hl):
                lines.append(DiffLine(kind: .removed, old: old, new: nil, text: text, changed: Self.ranges(text, hl)))
                old += 1
            }
        }
        segments.append(.hunk(Hunk(header: header, lines: lines, author: author)))
    }

    /// Unchanged lines up to (not including) old line `target`.
    mutating func gap(untilOld target: Int) {
        var lines: [DiffLine] = []
        while old < target {
            lines.append(DiffLine(kind: .context, old: old, new: new, text: Self.filler(old)))
            old += 1
            new += 1
        }
        if !lines.isEmpty { segments.append(.gap(lines)) }
    }

    private static func filler(_ n: Int) -> String {
        switch n % 6 {
        case 0: "  const v\(n) = values[\(n % 9)]"
        case 1: "  if (!v\(n - 1)) return null"
        case 2: "  out.push(v\(n - 2))"
        case 3: ""
        case 4: "  // step \(n)"
        default: "  count += \(n % 4 + 1)"
        }
    }

    /// The last occurrence of each word, as character offsets in `text`.
    private static func ranges(_ text: String, _ words: [String]) -> [Range<Int>] {
        words.compactMap { word in
            guard let r = text.range(of: word, options: .backwards) else { return nil }
            return text.distance(from: text.startIndex, to: r.lowerBound)..<text.distance(from: text.startIndex, to: r.upperBound)
        }
    }
}
