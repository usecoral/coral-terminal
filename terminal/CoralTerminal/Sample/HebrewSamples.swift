import CoralKit
import Foundation
import Observation

/// The Hebrew samples (U.7): Q3, P1 and Q8 as Claude Code sent them in Hebrew (recorded live, see
/// CoralTerminalTests/Fixtures/asks/he), and a short Hebrew conversation for the Claude 1 tab. They swap in
/// while the Sample menu's "Hebrew samples" is on, to check right-to-left text in the cards and the Chat face.
enum HebrewSamples {
    // MARK: Asks

    static let searchLayout = QueueItem.Question(
        text: "איפה להציג את תוצאות החיפוש?", header: "פריסה",
        options: [
            .init(label: "לוח פקודות",
                  description: "חלון קופץ מרכזי לחיפוש מהיר, שהלוגיקה שלו נמצאת ב-search.ts.",
                  preview: "┌──────────────────────┐\n│ ┌──────────────────┐ │\n│ │ חיפוש            │ │\n│ ├──────────────────┤ │\n│ │ תוצאה 1          │ │\n│ │ תוצאה 2          │ │\n│ └──────────────────┘ │\n└──────────────────────┘"),
            .init(label: "חלונית צד",
                  description: "עמודה קבועה בצד המסך שמציגה את התוצאות תוך כדי עבודה בתוכן הראשי.",
                  preview: "┌──────────────┬───────────┐\n│              │ תוצאות    │\n│   תוכן       │ ───────── │\n│   ראשי       │ תוצאה 1   │\n│              │ תוצאה 2   │\n└──────────────┴───────────┘"),
            .init(label: "עמוד מלא",
                  description: "מעבר לעמוד נפרד עם כל התוצאות והסינונים, ללא הגבלת שטח.",
                  preview: "┌────────────────────────┐\n│ חיפוש                  │\n│ ┌────────────────────┐ │\n│ │ שאילתה             │ │\n│ └────────────────────┘ │\n│ תוצאה 1                │\n│ תוצאה 2                │\n│ תוצאה 3                │\n└────────────────────────┘"),
        ],
        multiSelect: false)

    static let q3 = AskFixture(id: "Q3", name: "\(AskFixtures.q3.name) · Hebrew", request: AskRequest(
        id: "Q3", agent: AskFixtures.claude,
        content: .questions(QuestionAsk(questions: [searchLayout], notePlaceholder: "Add a note for Claude (optional)"))))

    static let plan = "# תוכנית: הוספת הקובץ notes.txt\n\n1. ליצור בתיקייה הנוכחית את הקובץ notes.txt.\n2. לכתוב בקובץ notes.txt שורה אחת עם הטקסט: שלום.\n3. לוודא את התוכן באמצעות הפקודה cat notes.txt.\n\n| קובץ | פעולה |\n|------|-------|\n| notes.txt | יצירה |\n"

    static let p1 = AskFixture(id: "P1", name: "\(AskFixtures.p1.name) · Hebrew", request: AskRequest(
        id: "P1", agent: AskFixtures.claude, content: .plan(PlanAsk(markdown: plan))))

    static let speedFix = QueueItem.Question(
        text: "איזו מהן לבנות?", header: "בחירה",
        options: [
            .init(label: "מטמון שאילתות", description: "p95 181 ms, תוספת של 40 MB"),
            .init(label: "שכתוב ranker.ts", description: "p95 193 ms, ללא תוספת זיכרון"),
        ],
        multiSelect: false)

    /// The reply just before Q8: a table, then a drawing with Hebrew labels.
    static let measured = "| אפשרות | p95 | תוספת זיכרון |\n|---|---|---|\n| שמירת שאילתות חמות במטמון | 181 ms | +40 MB |\n| שכתוב שלב הדירוג ב-ranker.ts | 193 ms | +0 MB |\n\n```\n┌──────────┐   ┌──────────┐   ┌──────────┐\n│  בקשה    │ → │   מטמון   │ → │  דירוג   │\n└──────────┘   └──────────┘   └──────────┘\n                    ↓ החטאה\n```"

    static let q8 = AskFixture(id: "Q8", name: "\(AskFixtures.q8.name) · Hebrew", request: AskRequest(
        id: "Q8", agent: AskFixtures.claude,
        content: .questions(QuestionAsk(questions: [speedFix], context: measured))))

    /// The Hebrew fixtures by id.
    static let fixtures = [q3, p1, q8]

    static func fixture(_ id: String) -> AskFixture? { fixtures.first { $0.id == id } }

    // MARK: Conversation

    /// What the Claude 1 tab's Chat face reads while Hebrew is on: a plan, its result, and a question that
    /// Q8 answers (its reply shows in the ask, as in English).
    static let conversation: [(user: Bool, minutesAgo: Int, text: String)] = [
        (true, 9, "תוסיף לתיקייה קובץ notes.txt עם שורה אחת: שלום. קודם תכין תוכנית."),
        (false, 8, plan),
        (true, 7, "מאשר, תבצע."),
        (false, 6, "נוצר הקובץ `notes.txt` עם השורה שלום. בדקתי עם `cat notes.txt`:\n\n```\nשלום\n```"),
        (true, 1, "החיפוש עדיין איטי. תמדוד שתי דרכים להוריד את p95 מתחת ל-200 ms ותגיד לי מה עדיף."),
    ]

    /// Writes the conversation as a Claude Code session file in the temp folder (written again each time) and
    /// returns it. Nothing else is read or written.
    static func conversationFile(now: Date = Date()) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "CoralTerminal-hebrew-sample")
        return try SampleChats.write(conversation, to: folder.appending(path: "hebrew-session.jsonl"), now: now)
    }

    // MARK: On or off

    /// Whether the Hebrew samples are on. Debug builds start with it on when launched with `-SampleHebrew`
    /// (any value but 0).
    @MainActor @Observable
    final class State {
        static let shared = State()

        var on: Bool

        init() {
            #if DEBUG
            let argument = LaunchArgument.string("SampleHebrew")
            on = argument != nil && argument != "0"
            #else
            on = false
            #endif
        }
    }
}
