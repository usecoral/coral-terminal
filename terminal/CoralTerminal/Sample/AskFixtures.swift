import CoralKit
import Foundation

/// One sample ask per card in Figma's section 5 ("Every kind of ask"), in the cards' own words. Invented data:
/// the cast is the sample workspace's ("Claude 1", "Codex 3", project core-api); nothing comes from the user's
/// sessions. T0.10's recorded payloads replace these when they land.
struct AskFixture: Identifiable, Sendable {
    /// "Q1", "P2", "A7"
    let id: String
    /// "Pick one"
    let name: String
    let request: AskRequest

    /// "Q1 · Pick one"
    var title: String { "\(id) · \(name)" }
}

enum AskFixtures {
    static let claude = AskAgent(kind: .claudeCode, name: "Claude 1")
    static let codex = AskAgent(kind: .codex, name: "Codex 3")

    static let all: [AskFixture] = [
        q1, q2, q3, q4, q5, q6, q7, q8,
        p1, p2,
        a1, a2, a3, a4, a5, a6, a7,
    ]

    static func fixture(_ id: String) -> AskFixture? { all.first { $0.id == id } }

    /// The fixtures as the Sample menu and the gallery show them: `all`, or with Q3, P1 and Q8 swapped in place
    /// for their Hebrew versions (`HebrewSamples`).
    static func shown(hebrew: Bool) -> [AskFixture] {
        guard hebrew else { return all }
        return all.map { HebrewSamples.fixture($0.id) ?? $0 }
    }

    // MARK: Questions

    static let speedFix = QueueItem.Question(
        text: "How should search close the last 14 ms?", header: "Speed fix",
        options: [
            .init(label: "Cache hot queries", description: "Fastest fix. Uses about 40 MB more memory."),
            .init(label: "Rewrite the ranking step", description: "No extra memory. Takes longer to build."),
        ])

    static let q1 = AskFixture(id: "Q1", name: "Pick one", request: AskRequest(
        id: "Q1", agent: claude,
        content: .questions(QuestionAsk(questions: [speedFix], ownWordsRow: true))))

    static let q2 = AskFixture(id: "Q2", name: "Pick several", request: AskRequest(
        id: "Q2", agent: claude,
        content: .questions(QuestionAsk(questions: [QueueItem.Question(
            text: "Which checks should run before the PR?", header: "Checks",
            options: [
                .init(label: "Unit tests", description: "41 tests · about 20 s"),
                .init(label: "Type check", description: "tsc --noEmit · about 8 s"),
                .init(label: "Lint", description: "eslint on changed files"),
                .init(label: "End-to-end", description: "Playwright · about 4 min"),
            ],
            multiSelect: true)]))))

    static let q3 = AskFixture(id: "Q3", name: "Choices with a sketch", request: AskRequest(
        id: "Q3", agent: claude,
        content: .questions(QuestionAsk(
            questions: [QueueItem.Question(
                text: "Where should search results go?", header: "Layout",
                options: [
                    .init(label: "Command palette",
                          description: "Opens over the page. Fastest to reach; hides what is under it.",
                          preview: """
                          ┌─────────────────────────┐
                          │ > dark mode       esc   │
                          ├─────────────────────────┤
                          │ ▸ Settings › Theme      │
                          │ ▸ web-app · Claude 2    │
                          │ ▸ Docs › Appearance     │
                          └─────────────────────────┘
                          """),
                    .init(label: "Side panel",
                          description: "Stays open beside the page. Takes room from the page.",
                          preview: """
                          ┌──────────────────┬──────────────┐
                          │                  │ > dark mode  │
                          │   page content   │ ▸ Theme      │
                          │                  │ ▸ Appearance │
                          │                  │ ▸ Claude 2   │
                          └──────────────────┴──────────────┘
                          """),
                    .init(label: "Full page",
                          description: "Its own page with filters. Most room; you leave what you were on.",
                          preview: """
                          ┌──────────────────────────────────────────────────┐
                          │ Search: dark mode                    [ Filters ] │
                          ├──────────────────────────────────────────────────┤
                          │ Settings › Theme              settings · 2 days  │
                          │ web-app · Claude 2            agents · today     │
                          │ Docs › Appearance             docs · last week   │
                          └──────────────────────────────────────────────────┘
                          """),
                ])],
            notePlaceholder: "Add a note for Claude (optional)"))))

    static let badgeQuestions = [
        QueueItem.Question(
            text: "What should the badge show?", header: "Badge",
            options: [
                .init(label: "p95 latency", description: "The number the bench measures."),
                .init(label: "Requests per second", description: "How much load it takes."),
            ]),
        QueueItem.Question(
            text: "Where should the badge link to?", header: "Link",
            options: [
                .init(label: "The bench results page", description: "Shows how the number was measured."),
                .init(label: "Nowhere", description: "Plain badge, no link."),
            ]),
        QueueItem.Question(
            text: "When should the badge change color?", header: "Color",
            options: [
                .init(label: "Orange when over 200 ms", description: "Green under it."),
                .init(label: "Always green", description: "One color, no rule."),
            ]),
    ]

    static let q4 = AskFixture(id: "Q4", name: "Several questions", request: AskRequest(
        id: "Q4", agent: codex,
        content: .questions(QuestionAsk(questions: badgeQuestions, preset: [QuestionAnswer(picks: [0]), nil, nil]))))

    static let q5 = AskFixture(id: "Q5", name: "Check before sending", request: AskRequest(
        id: "Q5", agent: codex,
        content: .questions(QuestionAsk(
            questions: badgeQuestions,
            preset: [QuestionAnswer(picks: [0]), QuestionAnswer(picks: [0]), QuestionAnswer(picks: [0])]))))

    static let q6 = AskFixture(id: "Q6", name: "Just type", request: AskRequest(
        id: "Q6", agent: codex,
        content: .questions(QuestionAsk(questions: [QueueItem.Question(
            text: "Which license should the README name?", header: "License")]))))

    static let q7 = AskFixture(id: "Q7", name: "A secret", request: AskRequest(id: "Q7", agent: codex, content: .secret(SecretAsk(question: "Stripe test key for the checkout tests"))))

    static let q8 = AskFixture(id: "Q8", name: "A question after a table and a drawing", request: AskRequest(
        id: "Q8", agent: claude,
        content: .questions(QuestionAsk(
            questions: [QueueItem.Question(
                text: "Which one should I build?", header: "Speed fix",
                options: [.init(label: "Cache hot queries"), .init(label: "Rewrite ranking")])],
            context: """
            I measured both options on the bench:

            | Option | p95 | Memory | Build |
            |---|---|---|---|
            | Cache hot queries | 181 ms | +40 MB | 1 h |
            | Rewrite ranking | 193 ms | +0 MB | 1 day |

            ```
            request ──► normalize ──► cache? ── yes ──► return (2 ms)
                                        │
                                        no
                                        ▼
                                   rank (180 ms) ──► store ──► return
            ```
            """))))

    // MARK: Plans

    static let plan = """
    # Make search p95 under 200 ms

    1. Cache the 200 most common queries, keyed by the cleaned-up text.
    2. Fill the cache when the server starts.
    3. Run the bench again.

    | File | Change |
    |---|---|
    | `src/search/cache.ts` | new · about 60 lines |
    | `src/server.ts` | fill the cache on start |

    ```ts cache.ts
    const hot = new LRU<string, Result[]>({ max: 200 })
    ```

    ## Risks

    - The cache holds about 40 MB.
    - A query that changes its results waits up to 5 minutes to refresh.

    ## How to undo

    Remove `cache.ts` and the two lines in `server.ts`. Nothing else changes.
    """

    static let p1 = AskFixture(id: "P1", name: "A plan to approve", request: AskRequest(
        id: "P1", agent: claude, content: .plan(PlanAsk(markdown: plan))))

    static let p2 = AskFixture(id: "P2", name: "Keep planning, with a note", request: AskRequest(
        id: "P2", agent: claude, content: .plan(PlanAsk(markdown: plan, startsKeepPlanning: true))))

    // MARK: Approvals

    static let a1 = AskFixture(id: "A1", name: "Run a command", request: AskRequest(
        id: "A1", agent: claude,
        content: .command(QueueItem.Permission(
            title: "Bash", detail: "npm test -- search --coverage", alwaysLabel: "Always npm test",
            folder: "core-api", branch: "wt/search-p95", reason: "Runs the search tests with coverage."))))

    static let a2 = AskFixture(id: "A2", name: "Change a file", request: AskRequest(
        id: "A2", agent: codex,
        content: .fileChange(FileChangeAsk(
            file: "README.md",
            diff: [
                " ## Install",
                "-Fast search for your API.",
                "+Fast search for your API. p95: 214 ms.",
                "+## Speed",
                "+Measured with npm run bench on Oct 11.",
                "+",
                "+| Endpoint | p95 |",
                "+| /search | 214 ms |",
                "+| /search?fuzzy=1 | 241 ms |",
                "+| /suggest | 38 ms |",
                " ",
                " Run `npm install` to start.",
                " ",
                " ## Config",
                "-Set `SEARCH_URL` in `.env`.",
                "+Set `SEARCH_URL` and `CACHE_SIZE` in `.env`. `CACHE_SIZE` is how many queries the cache keeps; the default, 200, covered 61% of last week's traffic.",
                "+",
                "+| Name | Default | What it does |",
                "+| SEARCH_URL | none | Where the index lives |",
                "+| CACHE_SIZE | 200 | Queries kept in memory |",
                " ",
                " ## Tests",
                "-Run `npm test`.",
                "+Run `npm test`. The bench runs with `npm run bench` and fails above 200 ms.",
                "+",
                "+```sh",
                "+npm run bench -- --runs 50",
                "+```",
                " ",
                " ## License",
                " MIT",
            ].joined(separator: "\n"),
            alwaysTitle: "Allow edits this session"))))

    static let a3 = AskFixture(id: "A3", name: "Open a website", request: AskRequest(
        id: "A3", agent: claude,
        content: .website(QueueItem.Permission(
            title: "WebFetch", detail: "https://supabase.com/docs/guides/database/indexes",
            alwaysLabel: "Always supabase.com", reason: "To read how to add an index."))))

    static let a4 = AskFixture(id: "A4", name: "Use a connected tool", request: AskRequest(
        id: "A4", agent: claude,
        content: .tool(ToolAsk(
            server: "Supabase", tool: "apply_migration",
            fields: [.init(label: "Project", value: "core-api"), .init(label: "Name", value: "add_search_index", mono: true)],
            code: .init(label: "SQL", text: "create index concurrently search_terms_idx\n  on search_terms (normalized);",
                        note: "Run on Preview first"),
            production: true, alwaysTitle: "Always apply_migration"))))

    static let a5 = AskFixture(id: "A5", name: "Fill a form", request: AskRequest(
        id: "A5", agent: claude,
        content: .form(FormAsk(server: "Linear", fields: [
            .init(label: "Team", kind: .choice(["Platform", "Search", "Web"]), value: .choice("Platform")),
            .init(label: "Title", kind: .text(placeholder: "Issue title"), value: .text("Search p95 over 200 ms")),
            .init(label: "Notify the team", kind: .toggle, value: .flag(true)),
        ]))))

    static let a6 = AskFixture(id: "A6", name: "Auto mode stopped a step", request: AskRequest(
        id: "A6", agent: claude,
        content: .autoModeStop(QueueItem.Permission(
            title: "Bash", detail: "git push --force origin main",
            reason: "force-pushing to main can erase other people\u{2019}s work."))))

    static let a7 = AskFixture(id: "A7", name: "More access", request: AskRequest(
        id: "A7", agent: codex,
        content: .moreAccess(MoreAccessAsk(
            rows: [.init(label: "Write", value: "~/.npm"), .init(label: "Network", value: "registry.npmjs.org")],
            reason: "To install the badge package. Outside core-api."))))
}
