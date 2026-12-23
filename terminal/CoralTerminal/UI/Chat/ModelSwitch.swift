import CoralHistory
import Foundation
import TerminalKit

/// An agent's effort levels, by the ids the agents write in their files ("xhigh").
enum Effort {
    /// From least to most. Codex's "persistent" is a way of working, not a step on this line.
    static let order = ["minimal", "low", "medium", "high", "xhigh", "max", "ultra"]

    static func name(_ id: String) -> String { id == "xhigh" ? "Extra high" : id.capitalized }

    /// The id an agent's own word stands for ("Extra high", "xHigh"); nil for a word that is no level.
    static func id(_ word: String) -> String? {
        let plain = ModelSwitch.plain(word)
        return plain == "extrahigh" ? "xhigh" : order.first { $0 == plain }
    }

    /// The levels a model offers, in order.
    static func levels(_ offered: [String]) -> [String] { order.filter(offered.contains) }
}

/// A change of the model or the effort picked in Chat's message box.
struct ModelChange: Equatable, Sendable {
    enum To: Equatable, Sendable {
        case effort(String)
        case model(ModelOption)
    }

    var to: To
    /// The agent also starts new chats on it. Off: this chat only.
    var forNewChats = false
    /// The person said yes to what Claude Code asks before it changes the model mid-chat.
    var confirmed = false
}

/// Changes a live agent's model or effort through the agent's own picker, as a person would: `/effort` or `/model`,
/// arrows to the pick, then the key for "this session only". (`/effort high` with the level in it would save it for
/// every new chat.) Every key goes in only after the screen shows the picker it is for; on anything else the picker is
/// closed with Esc and nothing changes. Screens as Claude Code 2.1.355 and Codex 0.180.0 draw them (2026-12-23).
@MainActor
enum ModelSwitch {
    /// The agents whose picker Coral knows.
    nonisolated static let kinds: Set<AgentKind> = [.claudeCode, .codex]

    enum Key: Equatable, Sendable { case up, down, left, right, enter, escape, session, space, backspace }

    enum Outcome: Equatable, Sendable {
        case done(SessionModel)
        /// Claude Code asks first: the next reply reads the whole chat again. Nothing changed yet.
        case asks
        case busy
        /// Something is typed in the agent's own prompt.
        case draft
        /// Nothing changed.
        case failed
        /// The pick went in, but the agent never said so.
        case unsure
    }

    struct Seams {
        var screen: @MainActor () -> String?
        /// Types a command and Return; false when it didn't go in.
        var type: @MainActor (String) async -> Bool
        /// False when the agent isn't in front any more.
        var press: @MainActor (Key) -> Bool
        var sleep: @MainActor (Duration) async -> Void
    }

    // MARK: The pickers

    struct Picker: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case effort, models, confirm, codexModels, codexEffort, codexMore }

        struct Row: Equatable, Sendable {
            var label: String
            var detail: String
        }

        var kind: Kind
        var title: String
        var rows: [Row] = []
        /// Where in `rows` the pointer is.
        var pointer: Int?
        /// Claude Code's effort line, and the level its mark is on.
        var levels: [String] = []
        var level: String?
        /// The key hints under it.
        var hint: String

        var pointed: Row? { pointer.map { rows[$0] } }
    }

    /// Letters, digits and dots, lowercase: "GPT-6.3-Astra" in the file is "GPT-6.3 Astra" on the screen.
    nonisolated static func plain(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "." }
    }

    nonisolated private static let titles: [(String, Picker.Kind)] = [
        ("Effort", .effort), ("Select model", .models), ("Switch model?", .confirm),
        ("Select Model and Effort", .codexModels), ("Select Reasoning Level for ", .codexEffort),
        ("Advanced Reasoning", .codexMore),
    ]

    /// The picker open at the bottom of `screen`; nil when there is none, or one Coral doesn't know.
    nonisolated static func picker(on screen: String) -> Picker? {
        let lines = screen.split(whereSeparator: \.isNewline).map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        // A narrow terminal wraps the hints onto more rows, anywhere in them.
        let hint = ChatLive.unwrapped(lines.suffix(3).joined(separator: " "))
        guard ["esc to cancel", "esc back"].contains(where: hint.lowercased().hasSuffix) else { return nil }
        var found: (at: Int, kind: Picker.Kind)?
        for (at, line) in lines.enumerated() {
            let line = line.trimmingCharacters(in: .whitespaces)
            for (title, kind) in titles where title.hasSuffix(" ") ? line.hasPrefix(title) : line == title { found = (at, kind) }
        }
        guard let found else { return nil }
        let claude = [.effort, .models, .confirm].contains(found.kind)
        guard hint.lowercased().hasSuffix(claude ? "esc to cancel" : "esc back") else { return nil }
        let body = lines[(found.at + 1)...]
        var picker = Picker(kind: found.kind, title: lines[found.at].trimmingCharacters(in: .whitespaces), hint: hint)
        for line in body {
            // Codex numbers its first nine rows only: "›     GPT-5.6 Terra      Legacy balanced model".
            guard let m = line.wholeMatch(of: /\s*([❯›]?)\s*\d{1,3}\.\s+(\S.*)/)
                    ?? (found.kind == .codexModels ? line.wholeMatch(of: /([› ]) {5}(\S.*?\s{2,}\S.*)/) : nil) else { continue }
            let text = String(m.2).trimmingCharacters(in: .whitespaces)
            let gap = text.range(of: #"\s{2,}"#, options: .regularExpression)
            if m.1 == "❯" || m.1 == "›" { picker.pointer = picker.rows.count }
            picker.rows.append(.init(label: String(text[..<(gap?.lowerBound ?? text.endIndex)]),
                                     detail: gap.map { String(text[$0.upperBound...]) } ?? ""))
        }
        switch found.kind {
        case .effort:
            guard let at = body.firstIndex(where: { $0.contains("▲") }), body.indices.contains(at + 1),
                  let mark = body[at].firstIndex(of: "▲") else { return nil }
            let column = body[at].distance(from: body[at].startIndex, to: mark)
            // The labels stand under the line, each centered on its step; "tab to toggle" follows them.
            let labels = body[at + 1].matches(of: /\S+/).compactMap { m -> (String, Int)? in
                guard let id = Effort.id(String(m.output)) else { return nil }
                let row = body[at + 1]
                let start = row.distance(from: row.startIndex, to: m.range.lowerBound)
                return (id, 2 * start + m.output.count - 1)
            }
            picker.levels = labels.map(\.0)
            picker.level = labels.min { abs($0.1 - 2 * column) < abs($1.1 - 2 * column) }?.0
            guard picker.level != nil else { return nil }
        case .models:
            // "● High effort ←/→ to adjust": the level the pointed model would run at.
            picker.level = body.lazy.compactMap { line in
                line.firstMatch(of: /([A-Za-z]+(?: high)?) effort\b.*to adjust/).flatMap { Effort.id(String($0.1)) }
            }.first
            guard picker.pointer != nil else { return nil }
        default:
            guard picker.pointer != nil else { return nil }
        }
        return picker
    }

    // MARK: Driving it

    nonisolated static let lookEvery: Duration = .milliseconds(60)

    /// `now`: what the agent runs on. `option`: that model as the agent's list has it.
    static func run(_ change: ModelChange, kind: AgentKind, now: SessionModel, seams: Seams) async -> Outcome {
        guard kinds.contains(kind), let screen = seams.screen() else { return .failed }
        guard picker(on: screen) == nil else { return .busy }
        var typed = false
        var watched = seams
        watched.type = { typed = await seams.type($0); return typed }
        let outcome = kind == .claudeCode ? await claude(change, now: now, seams: watched)
            : await codex(change, now: now, seams: watched)
        // The command never went in: what shows now isn't Coral's to close.
        guard typed else { return outcome }
        if case .done = outcome { return outcome }
        await close(kind, seams)
        return outcome
    }

    private static func claude(_ change: ModelChange, now: SessionModel, seams: Seams) async -> Outcome {
        var picked = now
        var said: [String]
        switch change.to {
        case .effort(let target):
            guard await seams.type("/effort"), var open = await wait(seams, 60, { $0.kind == .effort }) else { return .failed }
            guard let to = open.levels.firstIndex(of: target) else { return .failed }
            for _ in 0..<open.levels.count {
                guard let level = open.level, let at = open.levels.firstIndex(of: level), at != to else { break }
                guard seams.press(at < to ? .right : .left),
                      let next = await wait(seams, 20, { $0.kind == .effort && $0.level != level }) else { return .failed }
                open = next
            }
            guard open.level == target else { return .failed }
            picked.effort = target
            said = ["Set effort level to \(target)", "Kept effort level as \(target)"]
        case .model(let option):
            guard await seams.type("/model"), let open = await wait(seams, 60, { $0.kind == .models }) else { return .failed }
            let name = plain(option.name)
            // "Default" can name the same model: its own row is the pick, when there is one.
            func names(_ row: Picker.Row) -> Bool {
                plain(row.detail.components(separatedBy: " · ")[0]) == name || plain(row.label) == name
            }
            func isDefault(_ row: Picker.Row) -> Bool { row.label.hasPrefix("Default") }
            let onlyDefault = !open.rows.contains { names($0) && !isDefault($0) } && open.rows.contains(where: names)
            guard let at = await point(open, seams: seams, { names($0) && (onlyDefault || !isDefault($0)) }) else { return .failed }
            picked = SessionModel(name: option.name, effort: at.level)
            said = ["Set model to \(option.name)", "Kept model as \(option.name)"]
        }
        guard let open = seams.screen().flatMap({ picker(on: $0) }) else { return .failed }
        // Max is for this session only, and there Return is the key for it.
        let session = open.hint.contains("s to use this session only")
        guard session || open.hint.contains("enter to use this session only") else { return .failed }
        guard seams.press(session && !change.forNewChats ? .session : .enter) else { return .failed }
        said = said.map(squeezed)
        for _ in 0..<80 {
            await seams.sleep(lookEvery)
            guard let screen = seams.screen() else { return .unsure }
            if let ask = picker(on: screen) {
                guard ask.kind == .confirm else { continue }
                guard change.confirmed else { return .asks }
                // Never the "Yes" of anything else it may ask.
                guard ask.pointed?.label.hasPrefix("Yes, switch to ") == true, seams.press(.enter) else { return .failed }
                guard await gone(.confirm, seams) else { return .unsure }
                continue
            }
            let answer = squeezed(screen.components(separatedBy: "⎿").last ?? "")
            if said.contains(where: answer.hasPrefix) { return .done(picked) }
        }
        return .unsure
    }

    private static func codex(_ change: ModelChange, now: SessionModel, seams: Seams) async -> Outcome {
        guard await seams.type("/model"), let models = await wait(seams, 60, { $0.kind == .codexModels }) else { return .failed }
        var name = now.name
        var effort = now.effort
        switch change.to {
        case .effort(let level): effort = level
        case .model(let option):
            name = option.name
            // The new model doesn't have this level: its own default then.
            if !option.efforts.contains(effort ?? "") { effort = nil }
        }
        guard await point(models, seams: seams, { plain(bare($0.label)) == plain(name) }) != nil, seams.press(.enter),
              let levels = await wait(seams, 30, { $0.kind == .codexEffort && plain($0.title).hasSuffix(plain(name)) })
        else { return .failed }
        func level(_ row: Picker.Row) -> String? { Effort.id(bare(row.label)) }
        if effort == nil { effort = levels.rows.first { $0.label.contains("(default)") }.flatMap(level) }
        guard let effort else { return .failed }
        if levels.rows.contains(where: { level($0) == effort }) {
            guard await point(levels, seams: seams, { level($0) == effort }) != nil else { return .failed }
        } else {
            guard await point(levels, seams: seams, { $0.label.hasPrefix("More reasoning") }) != nil, seams.press(.enter),
                  let more = await wait(seams, 30, { $0.kind == .codexMore }),
                  await point(more, seams: seams, { level($0) == effort }) != nil else { return .failed }
        }
        guard let open = seams.screen().flatMap({ picker(on: $0) }), open.pointed.flatMap(level) == effort,
              open.hint.contains("s session"), seams.press(change.forNewChats ? .enter : .session) else { return .failed }
        for _ in 0..<60 {
            await seams.sleep(lookEvery)
            guard let screen = seams.screen() else { return .unsure }
            guard picker(on: screen) == nil else { continue }
            let answer = plain(screen.components(separatedBy: "• ").last ?? "")
            if answer.hasPrefix(plain("Model changed to \(name) \(effort)")) {
                return .done(SessionModel(name: name, effort: effort))
            }
        }
        return .unsure
    }

    /// "Medium (current)" is Medium.
    nonisolated private static func bare(_ label: String) -> String {
        label.replacingOccurrences(of: #"\s*\((current|default)\)"#, with: "", options: .regularExpression)
    }

    nonisolated private static func squeezed(_ text: String) -> String { text.filter { !$0.isWhitespace && $0 != "`" } }

    /// Moves the pointer onto the row `wanted`, one key at a time, each only after the last one showed. A long list
    /// scrolls: a row not in sight is looked for further down.
    private static func point(_ open: Picker, seams: Seams, _ wanted: (Picker.Row) -> Bool) async -> Picker? {
        var open = open
        var seen: Set<String> = []
        for _ in 0..<40 {
            guard let pointer = open.pointer, let row = open.pointed else { return nil }
            if wanted(row) { return open }
            let target = open.rows.firstIndex(where: wanted)
            // Past the end the pointer comes round to the top, or stays: the row isn't there.
            if target == nil, !seen.insert(row.label).inserted { return nil }
            let kind = open.kind
            guard seams.press((target ?? .max) < pointer ? .up : .down),
                  let next = await wait(seams, 20, { $0.kind == kind && $0.pointed != row }) else { return nil }
            open = next
        }
        return nil
    }

    private static func wait(_ seams: Seams, _ looks: Int, _ good: (Picker) -> Bool) async -> Picker? {
        for _ in 0..<looks {
            guard let screen = seams.screen() else { return nil }
            if let open = picker(on: screen), good(open) { return open }
            await seams.sleep(lookEvery)
        }
        return nil
    }

    private static func gone(_ kind: Picker.Kind, _ seams: Seams) async -> Bool {
        for _ in 0..<80 {
            await seams.sleep(lookEvery)
            guard let screen = seams.screen() else { return false }
            if picker(on: screen)?.kind != kind { return true }
        }
        return false
    }

    /// Esc while a picker shows (or a screen of the agent's own Coral can't read: only this command opened one), never
    /// on the prompt: there it means something else.
    /// Whether the words in the agent's prompt are its own grey suggestion: a typed space takes one away and leaves a
    /// draft where it is. The space is taken back.
    static func onlySuggests(_ kind: AgentKind, seams: Seams) async -> Bool {
        guard let screen = seams.screen(), ChatLive.inputEmpty(kind, screen: screen, anyWords: true),
              seams.press(.space) else { return false }
        var gone = false
        for _ in 0..<8 where !gone {
            await seams.sleep(lookEvery)
            gone = seams.screen().map { ChatLive.inputEmpty(kind, screen: $0) } == true
        }
        guard seams.press(.backspace) else { return false }
        await seams.sleep(lookEvery)
        return gone
    }

    private static func close(_ kind: AgentKind, _ seams: Seams) async {
        for _ in 0..<4 {
            guard let screen = seams.screen() else { return }
            let open = picker(on: screen)
            // Esc would stop an agent that went to work meanwhile.
            guard open != nil || !(ChatLive.working(kind, screen: screen)
                                   || ChatLive.inputEmpty(kind, screen: screen, anyWords: true)),
                  seams.press(.escape) else { return }
            for _ in 0..<15 {
                await seams.sleep(lookEvery)
                guard let now = seams.screen() else { return }
                if picker(on: now)?.kind != open?.kind || now != screen { break }
            }
        }
    }
}
