import Foundation

/// What the sample agents' Chat faces read: a short made-up conversation per sample tab, in line with its sidebar
/// row. Sample tabs never read the user's own sessions, unless a Debug build is launched with
/// `-SampleRealSessions 1` (then they read the newest ones on this Mac, as U did).
enum SampleChats {
    typealias Line = (user: Bool, minutesAgo: Int, text: String)

    static let conversations: [String: [Line]] = [
        "claude-1": [
            (true, 30, "Search is slow. Get p95 under 200 ms without adding memory."),
            (false, 28, "p95 is 412 ms now. Most of it is the ranking step in `ranker.ts`, which re-reads every match."),
            (true, 26, "Rewrite that query first."),
            (false, 6, "The query rewrite is in and tests pass. p95 is 214 ms.\n\nThe last 14 ms come from old build output in `src/`. I want to clear `src/` and rebuild it."),
        ],
        "codex-1": [
            (true, 12, "Add a latency badge to the README that shows the live p95."),
            (false, 10, "Added a badge that reads `/metrics/p95`. It renders on web and the tests pass."),
            (true, 9, "Make it go red above 200 ms."),
        ],
        "claude-2": [
            (true, 50, "Write the changelog for 2.0 from the merged PRs since 1.9."),
            (false, 41, "Done. `CHANGELOG.md` lists 31 changes, grouped by area:\n\n| Area | Changes |\n|---|---|\n| API | 12 |\n| Search | 9 |\n| Auth | 6 |\n| Docs | 4 |"),
        ],
        "codex-4": [
            (true, 60, "Bump the SDKs to their latest minor versions."),
            (false, 52, "7 packages bumped and the lockfile updated. The build is green."),
        ],
        "codex-2": [
            (true, 20, "The auth test fails about 1 run in 10. Find out why."),
            (false, 15, "It waited on the real clock, so a slow run timed out. It now uses a fake clock."),
            (true, 14, "Run it 50 times."),
            (false, 12, "50 of 50 passed."),
            (true, 11, "Write Dwight a reply, the login problem is fixed."),
            (false, 11, "Here's a reply to Dwight:\n\n```email\nTo: dwight@example.com\nSubject: Re: Can't sign in\n\nHi Dwight,\n\nYou were right, sign-in failed about one time in ten. We found the cause and fixed it.\n\nThe fix is live, so there's nothing to update on your side. If it happens again, reply here and I'll look the same day.\n\nBest,\nPam\n```\n\nNothing has been sent."),
            (true, 11, "Same in Hebrew, and a short update for Slack."),
            (false, 11, "```email\nTo: dwight@example.com\nSubject: ההתחברות תוקנה\n\nהיי דווייט,\n\nצדקת, ההתחברות נכשלה בערך פעם בעשר. מצאנו את הסיבה ותיקנו.\n\nתודה,\nפאם\n```\n\nFor the team channel:\n\n```message\nSign-in is fixed. The flaky auth test was waiting on the real clock; it now passes 50 of 50.\n```"),
        ],
        "claude-3": [
            (true, 25, "Move staging to the new stack, then retire the old one."),
            (false, 4, "The new stack is up and its health checks pass. Next is `terraform destroy` on the old one. That can't be undone, so I'm asking first."),
        ],
        "codex-3": [
            (true, 16, "Use the new dark colors on the settings screens."),
            (false, 3, "6 of 9 screens use the new colors. Doing Billing next."),
        ],
        "claude-4": [
            (true, 24, "Backfill the March events from the raw logs."),
            (false, 2, "11 of 31 days are done, 0 errors. About 40 minutes to go."),
        ],
    ]

    /// Whether sample tabs read the user's newest real sessions instead (Debug, `-SampleRealSessions 1`).
    static var realSessions: Bool {
        #if DEBUG
        let argument = LaunchArgument.string("SampleRealSessions")
        return argument != nil && argument != "0"
        #else
        return false
        #endif
    }

    /// The tab's made-up conversation as a Claude Code session file in the temp folder (written again each time).
    /// nil for a tab without one: a shell, or an agent added to a sample project. `extra`: more lines for its end,
    /// as the file's own objects (`SampleImages.chatLines`).
    static func file(for tabID: String, now: Date = Date(), extra: [[String: Any]] = []) -> URL? {
        guard let lines = conversations[tabID] else { return nil }
        let folder = FileManager.default.temporaryDirectory.appending(path: "CoralTerminal-sample-chats")
        return try? write(lines, to: folder.appending(path: "\(tabID).jsonl"), now: now, extra: extra)
    }

    /// Writes `lines`, then `extra`, as a Claude Code session file at `url` and returns it. Nothing else is read or
    /// written.
    static func write(_ lines: [Line], to url: URL, now: Date = Date(), extra: [[String: Any]] = []) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var out: [String] = []
        for (i, line) in lines.enumerated() {
            let at = stamp.string(from: now.addingTimeInterval(TimeInterval(-60 * line.minutesAgo)))
            let object: [String: Any] = line.user
                ? ["type": "user", "timestamp": at, "message": ["role": "user", "content": line.text]]
                : ["type": "assistant", "timestamp": at,
                   "message": ["id": "sample\(i)", "role": "assistant", "model": "claude-opus-4-8",
                               "content": [["type": "text", "text": line.text]], "usage": ["output_tokens": 1]]]
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
            out.append(String(decoding: data, as: UTF8.self))
        }
        for object in extra {
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
            out.append(String(decoding: data, as: UTF8.self))
        }
        try Data((out.joined(separator: "\n") + "\n").utf8).write(to: url, options: .atomic)
        return url
    }
}
