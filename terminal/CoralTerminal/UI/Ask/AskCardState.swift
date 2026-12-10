import CoralKit
import Observation
import SwiftUI

/// What a key did to a card.
enum AskKeyResult: Equatable, Sendable {
    /// Not for the card: let it go on (to the composer, the window, the menu).
    case ignored
    /// The card used it.
    case handled
    /// The card is answered with this.
    case answered(AskAnswer)

    var consumed: Bool { self != .ignored }

    var answer: AskAnswer? {
        if case .answered(let a) = self { return a }
        return nil
    }
}

/// One card's keyboard state: the focused option, what is picked, the step, the text fields, the open plan or
/// diff. Every change goes through `handle(_:)` (keys) or the action methods (mouse), which are plain and
/// testable; the views only read. Fields are drawn by the card itself and typed into here, so a card answers
/// with the keyboard alone and the composer keeps its own focus.
@Observable @MainActor
final class AskCardState {
    enum Field: Equatable, Sendable {
        /// Your own words for the current question (also the whole answer of a text-only question).
        case ownWords
        /// The note under the options (Q3) or under a plan (keep planning).
        case note
        /// A form field, by index (A5).
        case form(Int)
    }

    private(set) var request: AskRequest

    /// The same ask worked out further: a file change placed against the file on disk. What was opened stays;
    /// nothing else may change under a card that is up.
    func refresh(_ newer: AskRequest) {
        guard takes(newer) else { return }
        request = newer
    }

    /// `refresh` would take `newer`: a different copy of this same file change, not yet answered.
    func takes(_ newer: AskRequest) -> Bool {
        guard newer != request, newer.id == request.id, answer == nil, case .fileChange = request.content,
              case .fileChange = newer.content else { return false }
        return true
    }

    /// Called once, when the card is answered.
    @ObservationIgnored var onAnswer: (@MainActor (AskAnswer) -> Void)?
    /// A secret question: show the agent's own screen (the Terminal face).
    @ObservationIgnored var onFlipToTerminal: (@MainActor () -> Void)?

    private(set) var answer: AskAnswer?
    /// The text field the keys type into; nil when none.
    private(set) var field: Field?

    // Questions
    /// The current question; `questions.count` is the review step.
    private(set) var step = 0
    /// +1 after moving forward, -1 after going back (the step transition's direction).
    private(set) var stepDirection = 1
    private var focusByStep: [Int]
    private var pickedByStep: [Set<Int>]
    private var ownWordsByStep: [String]
    private var notesByStep: [String]
    private(set) var answers: [QuestionAnswer?]

    // Plans
    /// "Keep planning" chosen: the note field shows.
    private(set) var keepPlanning = false
    private(set) var planNote = ""
    private(set) var planExpanded = false

    // File changes
    private(set) var diffExpanded = false

    // Forms
    private(set) var formValues: [FormValue]

    init(request: AskRequest) {
        self.request = request
        let count = Self.questionAsk(request)?.questions.count ?? 0
        focusByStep = Array(repeating: 0, count: count)
        pickedByStep = Array(repeating: [], count: count)
        ownWordsByStep = Array(repeating: "", count: count)
        notesByStep = Array(repeating: "", count: count)
        answers = Array(repeating: nil, count: count)
        formValues = []

        switch request.content {
        case .questions(let q):
            for (i, preset) in q.preset.prefix(count).enumerated() {
                guard let preset else { continue }
                answers[i] = preset
                pickedByStep[i] = Set(preset.picks)
                ownWordsByStep[i] = preset.ownWords ?? ""
                notesByStep[i] = preset.note ?? ""
                let options = q.questions[i].options.count
                focusByStep[i] = preset.ownWords != nil && !q.questions[i].multiSelect ? options : preset.picks.first ?? 0
            }
            step = q.hasSteps ? (answers.firstIndex { $0 == nil } ?? count) : 0
            if step < count, q.questions[step].options.isEmpty { field = .ownWords }
        case .plan(let p):
            keepPlanning = p.startsKeepPlanning
            if keepPlanning { field = .note }
        case .form(let f):
            formValues = f.fields.map(\.value)
        default:
            break
        }
    }

    private static func questionAsk(_ request: AskRequest) -> QuestionAsk? {
        if case .questions(let q) = request.content { return q }
        return nil
    }

    // MARK: Reading (questions)

    var questionAsk: QuestionAsk? { Self.questionAsk(request) }

    var isReview: Bool {
        guard let q = questionAsk, q.hasSteps else { return false }
        return step == q.questions.count
    }

    var currentQuestion: QueueItem.Question? {
        guard let q = questionAsk, q.questions.indices.contains(step) else { return nil }
        return q.questions[step]
    }

    /// The focused option; `options.count` is your own words.
    var focus: Int { focusByStep.indices.contains(step) ? focusByStep[step] : 0 }
    var picked: Set<Int> { pickedByStep.indices.contains(step) ? pickedByStep[step] : [] }
    var ownWords: String { ownWordsByStep.indices.contains(step) ? ownWordsByStep[step] : "" }
    var note: String { notesByStep.indices.contains(step) ? notesByStep[step] : "" }

    /// Your own words show: as the "Something else" row, or as a field once typed into.
    var showsOwnWords: Bool {
        guard let q = questionAsk, let question = currentQuestion, !question.options.isEmpty else { return false }
        return q.ownWordsRow || field == .ownWords || !ownWords.isEmpty
    }

    /// What the current step would answer now; nil when there is nothing to send yet.
    var pendingAnswer: QuestionAnswer? {
        guard let question = currentQuestion else { return nil }
        let n = question.options.count
        let words = Self.hasText(ownWords) ? ownWords : nil
        let note = Self.hasText(note) ? note : nil
        if n == 0 { return words.map { QuestionAnswer(ownWords: $0, note: note) } }
        if question.multiSelect {
            let picks = picked.sorted()
            guard !picks.isEmpty || words != nil else { return nil }
            return QuestionAnswer(picks: picks, ownWords: words, note: note)
        }
        if focus >= n { return words.map { QuestionAnswer(ownWords: $0, note: note) } }
        return QuestionAnswer(picks: [focus], note: note)
    }

    // MARK: Reading (forms)

    var formFocus: Int? {
        if case .form(let i) = field { return i }
        return nil
    }

    // MARK: Keys

    /// Feeds one key. Pure: no animation, no I/O.
    @discardableResult
    func handle(_ key: AskKey) -> AskKeyResult {
        guard answer == nil else { return .ignored }
        switch request.content {
        case .questions(let q):
            return isReview ? reviewKey(key, q) : questionKey(key, q)
        case .secret:
            guard key.isLetter("e", command: true) else { return .ignored }
            flipToTerminal()
            return .handled
        case .plan:
            return planKey(key)
        case .command(let p), .website(let p):
            return approvalKey(key, allow: .allowOnce, always: p.alwaysLabel != nil, diff: false)
        case .fileChange(let f):
            return approvalKey(key, allow: .allowOnce, always: f.alwaysTitle != nil, diff: true)
        case .tool(let t):
            return approvalKey(key, allow: .allowOnce, always: !t.production && t.alwaysTitle != nil, diff: false)
        case .autoModeStop:
            return approvalKey(key, allow: .allowOnce, always: false, diff: false)
        case .moreAccess:
            return approvalKey(key, allow: .allowForTask, always: false, diff: false)
        case .form(let f):
            return formKey(key, f)
        }
    }

    /// Pasted text goes into the focused field, or starts your own words (or the note) like typing does.
    func insert(_ text: String) {
        guard answer == nil, !text.isEmpty else { return }
        switch request.content {
        case .questions(let q) where !isReview:
            if field == nil { openTypingField(q) }
            if field == .note { notesByStep[step] += text } else if field == .ownWords { ownWordsByStep[step] += text }
        case .plan:
            keepPlanning = true
            field = .note
            planNote += text
        case .form(let f):
            let target = formFocus ?? f.fields.firstIndex { if case .text = $0.kind { true } else { false } }
            guard let target, case .text(let current) = formValues[target] else { return }
            field = .form(target)
            formValues[target] = .text(current + text)
            if formNeeds == target { formNeeds = nil }
        default:
            break
        }
    }

    // MARK: Questions

    private func questionKey(_ key: AskKey, _ q: QuestionAsk) -> AskKeyResult {
        guard let question = currentQuestion else { return .ignored }
        let n = question.options.count
        let multi = question.multiSelect

        if let field {
            switch field {
            case .ownWords:
                if key == .return { return commit(q) }
                if key == .escape { leaveField(n); return .handled }
                if key == .up, n > 0 {
                    self.field = nil
                    focusByStep[step] = multi ? n - 1 : max(0, n - 1)
                    return .handled
                }
                if key == .down, n > 0 { return .handled }
                if key == .tab, q.notePlaceholder != nil { self.field = .note; return .handled }
                if key == .tab || key == .right, q.hasSteps, n > 0 { return next(q) }
                if key == .backTab, q.hasSteps { back(q); return .handled }
                return edit(&ownWordsByStep[step], key, multiline: n == 0) ? .handled : .ignored
            case .note:
                if key == .return { return commit(q) }
                if key == .escape || key == .backTab { self.field = nil; return .handled }
                if key == .up || key == .down { move(key == .up ? -1 : 1, n: n); return .handled }
                return edit(&notesByStep[step], key, multiline: false) ? .handled : .ignored
            case .form:
                return .ignored
            }
        }

        if let i = key.optionIndex, i <= n {
            if i < n {
                if multi { toggle(i) }
                focusByStep[step] = i
                return .handled
            }
            if !multi, q.ownWordsRow {
                focusByStep[step] = n
                self.field = .ownWords
                return .handled
            }
        }
        switch key {
        case .up:
            move(-1, n: n)
            return .handled
        case .down:
            move(1, n: n)
            return .handled
        case .space:
            if multi, focus < n { toggle(focus) }
            return .handled
        case .return:
            return commit(q)
        case .tab:
            if q.notePlaceholder != nil { self.field = .note; return .handled }
            return q.hasSteps ? next(q) : .ignored
        case .right:
            return q.hasSteps ? next(q) : .ignored
        case .backTab, .left:
            guard q.hasSteps else { return .ignored }
            back(q)
            return .handled
        default:
            break
        }
        guard let c = key.typed, key.base != .space else { return .ignored }
        openTypingField(q)
        if self.field == .note { notesByStep[step].append(c) } else { ownWordsByStep[step].append(c) }
        return .handled
    }

    /// Typing with no field: the note when there is one (Q3), else your own words.
    private func openTypingField(_ q: QuestionAsk) {
        guard let question = currentQuestion else { return }
        if q.notePlaceholder != nil, !question.options.isEmpty {
            field = .note
            return
        }
        field = .ownWords
        if !question.multiSelect { focusByStep[step] = question.options.count }
    }

    private func leaveField(_ n: Int) {
        field = nil
        guard n > 0, let q = questionAsk, let question = currentQuestion, !question.multiSelect else { return }
        // Leaving an empty field that has no row of its own puts the focus back on the options.
        if focus >= n, !q.ownWordsRow, ownWords.isEmpty { focusByStep[step] = n - 1 }
    }

    private func move(_ delta: Int, n: Int) {
        guard let question = currentQuestion, n > 0 else { return }
        let last = !question.multiSelect && showsOwnWords ? n : n - 1
        let next = min(max(focus + delta, 0), last)
        focusByStep[step] = next
        if !question.multiSelect, next == n { field = .ownWords } else if field == .ownWords { field = nil }
    }

    private func toggle(_ i: Int) {
        if pickedByStep[step].contains(i) { pickedByStep[step].remove(i) } else { pickedByStep[step].insert(i) }
    }

    /// ↵: answers a single question, or keeps this step's answer and moves on.
    private func commit(_ q: QuestionAsk) -> AskKeyResult {
        guard let pending = pendingAnswer else { return .handled }
        guard q.hasSteps else { return finish(.questions([pending])) }
        answers[step] = pending
        return advance(q)
    }

    private func next(_ q: QuestionAsk) -> AskKeyResult {
        guard let pending = pendingAnswer else { return .handled }
        answers[step] = pending
        return advance(q)
    }

    private func advance(_ q: QuestionAsk) -> AskKeyResult {
        stepDirection = 1
        field = nil
        // The next step still unanswered, else the review.
        let rest = answers.indices.filter { $0 > step && answers[$0] == nil }
        step = rest.first ?? (answers.firstIndex { $0 == nil } ?? q.questions.count)
        enterStep(q)
        return .handled
    }

    private func back(_ q: QuestionAsk) {
        guard step > 0 else { return }
        stepDirection = -1
        field = nil
        step -= 1
        enterStep(q)
    }

    private func enterStep(_ q: QuestionAsk) {
        guard q.questions.indices.contains(step) else { return }
        if q.questions[step].options.isEmpty { field = .ownWords }
    }

    // MARK: Review

    private func reviewKey(_ key: AskKey, _ q: QuestionAsk) -> AskKeyResult {
        if let i = key.optionIndex, i < q.questions.count {
            change(step: i)
            return .handled
        }
        switch key {
        case .return:
            return sendAnswers()
        case .left, .backTab:
            back(q)
            return .handled
        default:
            return .ignored
        }
    }

    // MARK: Plans

    private func planKey(_ key: AskKey) -> AskKeyResult {
        if key.isLetter("o", command: true) {
            planExpanded.toggle()
            return .handled
        }
        if keepPlanning {
            if key == .return {
                guard Self.hasText(planNote) else { return .handled }
                return finish(.plan(.keepPlanning, note: planNote))
            }
            if key == .escape {
                keepPlanning = false
                field = nil
                return .handled
            }
            return edit(&planNote, key, multiline: false) ? .handled : .ignored
        }
        switch key.optionIndex {
        case 0: return finish(.plan(.autoMode, note: nil))
        case 1: return finish(.plan(.askBeforeEdits, note: nil))
        case 2:
            keepPlanning = true
            field = .note
            return .handled
        default:
            break
        }
        guard let c = key.typed, key.base != .space else { return .ignored }
        keepPlanning = true
        field = .note
        planNote.append(c)
        return .handled
    }

    // MARK: Approvals

    private func approvalKey(_ key: AskKey, allow: PermissionChoice, always: Bool, diff: Bool) -> AskKeyResult {
        if key == .commandReturn { return finish(.permission(allow)) }
        if key == .optionCommandReturn { return always ? finish(.permission(.always)) : .ignored }
        if key == .commandDelete { return finish(.permission(.deny)) }
        if diff, key.isLetter("d", option: true) {
            diffExpanded.toggle()
            return .handled
        }
        return .ignored
    }

    // MARK: Forms

    /// ↵ sends, ⌘⌫ declines (in a text field it clears the text, as everywhere in the cards). Esc only leaves a
    /// field: it never answers.
    private func formKey(_ key: AskKey, _ f: FormAsk) -> AskKeyResult {
        let count = f.fields.count
        if key == .commandDelete, !formTextFocused(f) { return declineForm() }
        guard count > 0 else { return key == .return ? sendForm() : .ignored }
        if key == .tab {
            field = .form(formFocus.map { ($0 + 1) % count } ?? 0)
            return .handled
        }
        if key == .backTab {
            field = .form(formFocus.map { ($0 + count - 1) % count } ?? count - 1)
            return .handled
        }
        if key == .return { return sendForm() }
        guard let i = formFocus else {
            // Typing with nothing focused fills the first text field.
            guard key.typed != nil, key.base != .space,
                  let first = f.fields.firstIndex(where: { if case .text = $0.kind { true } else { false } })
            else { return .ignored }
            field = .form(first)
            return formKey(key, f)
        }
        if key == .escape {
            field = nil
            return .handled
        }
        switch f.fields[i].kind {
        case .text:
            guard case .text(var text) = formValues[i] else { return .ignored }
            let used = edit(&text, key, multiline: false)
            if used, formNeeds == i { formNeeds = nil }
            formValues[i] = .text(text)
            return used ? .handled : .ignored
        case .choice(let options):
            guard !options.isEmpty, case .choice(let current) = formValues[i] else { return .ignored }
            let at = options.firstIndex(of: current) ?? 0
            switch key {
            case .down, .space, .right:
                formValues[i] = .choice(options[(at + 1) % options.count])
            case .up, .left:
                formValues[i] = .choice(options[(at + options.count - 1) % options.count])
            default:
                return .ignored
            }
            return .handled
        case .toggle:
            guard key == .space, case .flag(let on) = formValues[i] else { return .ignored }
            formValues[i] = .flag(!on)
            return .handled
        }
    }

    private func formTextFocused(_ f: FormAsk) -> Bool {
        guard let i = formFocus, f.fields.indices.contains(i), case .text = f.fields[i].kind else { return false }
        return true
    }

    // MARK: Actions (mouse and keys)

    /// A click on an option: single choice answers at once when there are no steps or notes; several toggles.
    func clickOption(_ i: Int) {
        guard answer == nil, let q = questionAsk, let question = currentQuestion else { return }
        let n = question.options.count
        if question.multiSelect {
            guard i < n else { return }
            toggle(i)
            focusByStep[step] = i
            return
        }
        focusByStep[step] = min(i, n)
        field = i >= n ? .ownWords : (field == .ownWords ? nil : field)
        if i < n, !q.hasSteps, q.notePlaceholder == nil { _ = commit(q) }
    }

    /// The primary button of a question card: Answer, Next or Send answers.
    func primaryQuestionAction() {
        guard answer == nil, let q = questionAsk else { return }
        _ = isReview ? sendAnswers() : commit(q)
    }

    func goBack() {
        guard answer == nil, let q = questionAsk else { return }
        back(q)
    }

    /// "Change" on the review step.
    func change(step i: Int) {
        guard let q = questionAsk, q.questions.indices.contains(i) else { return }
        stepDirection = -1
        field = nil
        step = i
        enterStep(q)
    }

    func focus(_ field: Field?) {
        guard answer == nil else { return }
        self.field = field
        if field == .ownWords, let question = currentQuestion, !question.multiSelect {
            focusByStep[step] = question.options.count
        }
        if field == .note, case .plan = request.content { keepPlanning = true }
    }

    func choosePlan(_ choice: PlanChoice) {
        guard answer == nil else { return }
        switch choice {
        case .autoMode, .askBeforeEdits:
            _ = finish(.plan(choice, note: nil))
        case .keepPlanning:
            if keepPlanning, Self.hasText(planNote) {
                _ = finish(.plan(.keepPlanning, note: planNote))
            } else {
                keepPlanning = true
                field = .note
            }
        }
    }

    func leaveKeepPlanning() {
        keepPlanning = false
        field = nil
    }

    func togglePlan() { planExpanded.toggle() }

    func toggleDiff() { diffExpanded.toggle() }

    func decide(_ choice: PermissionChoice) {
        guard answer == nil else { return }
        _ = finish(.permission(choice))
    }

    func setFormValue(_ value: FormValue, at i: Int) {
        guard answer == nil, formValues.indices.contains(i) else { return }
        formValues[i] = value
        if formNeeds == i { formNeeds = nil }
    }

    /// Send waits on this field: it is required and empty, or not the number it asks for. It goes as soon as the
    /// field changes.
    private(set) var formNeeds: Int?

    /// Sends each field by its reply key. A field that can't go yet (`formNeeds`) takes the focus instead.
    @discardableResult
    func sendForm() -> AskKeyResult {
        guard answer == nil, case .form(let f) = request.content else { return .ignored }
        var values: [String: FormValue] = [:]
        for (i, (input, value)) in zip(f.fields, formValues).enumerated() {
            let typed = if case .text(let t) = value { !t.trimmingCharacters(in: .whitespaces).isEmpty } else { false }
            if input.reply(value) == nil, input.required || (input.number != nil && typed) {
                formNeeds = i
                field = .form(i)
                return .handled
            }
            values[input.replyKey] = value
        }
        return finish(.form(.sent(values)))
    }

    @discardableResult
    func declineForm() -> AskKeyResult {
        guard answer == nil else { return .ignored }
        return finish(.form(.declined))
    }

    func flipToTerminal() {
        onFlipToTerminal?()
    }

    /// Q7: the secure field's value. U sends it nowhere; T3 hands it to the agent's reply here. It is never
    /// stored: the answer keeps only its length.
    func sendSecret(_ value: String) {
        guard answer == nil, request.content.isSecret, !value.isEmpty else { return }
        finish(.secret(characters: value.count))
    }

    @discardableResult
    private func sendAnswers() -> AskKeyResult {
        let given = answers.compactMap { $0 }
        guard given.count == answers.count else { return .handled }
        return finish(.questions(given))
    }

    private func finish(_ answer: AskAnswer) -> AskKeyResult {
        self.answer = answer
        field = nil
        onAnswer?(answer)
        return .answered(answer)
    }

    // MARK: Text

    /// Types `key` into `text`. ⌫ deletes a character, ⌥⌫ a word, ⌘⌫ everything; ⇧↵ adds a line only where
    /// the field takes several. False when the key isn't for text.
    private func edit(_ text: inout String, _ key: AskKey, multiline: Bool) -> Bool {
        switch key.base {
        case .delete:
            if key.command {
                text = ""
            } else if key.option {
                while text.last?.isWhitespace == true { text.removeLast() }
                while let last = text.last, !last.isWhitespace { text.removeLast() }
            } else if !text.isEmpty {
                text.removeLast()
            }
            return true
        case .space:
            guard !key.command, !key.control else { return false }
            text.append(" ")
            return true
        case .returnKey:
            guard multiline, key.shift, !key.command else { return false }
            text.append("\n")
            return true
        case .character:
            guard let c = key.typed else { return false }
            text.append(c)
            return true
        default:
            return false
        }
    }

    static func hasText(_ s: String) -> Bool {
        !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: SwiftUI keys

extension AskKey {
    /// The card's view of a SwiftUI key press; nil for keys the cards never use.
    @MainActor
    init?(_ press: KeyPress) {
        let m = press.modifiers
        let base: Base
        switch press.key {
        case .return: base = .returnKey
        case .escape: base = .escape
        case .tab: base = .tab
        case .upArrow: base = .up
        case .downArrow: base = .down
        case .leftArrow: base = .left
        case .rightArrow: base = .right
        case .space: base = .space
        case .delete: base = .delete
        default:
            // ⇧⇥ arrives as the back-tab character.
            if press.characters == "\u{19}" {
                self.init(base: .tab, shift: true)
                return
            }
            if m.contains(.option), !m.contains(.command), !m.contains(.control),
               String(press.key.character).lowercased() == "d" || press.characters == "\u{2202}" || press.characters == "\u{CE}"
                || NSApp.currentEvent?.shortcutKey == "d" {
                // ⌥D types "∂" (⇧⌥D "Î"), or nothing of ours on a Hebrew layout; the card wants the key marked D,
                // as `AskKey(event:)` reads it.
                base = .character("d")
            } else if press.characters == "\r" || press.characters == "\n" {
                base = .returnKey
            } else if press.characters == "\u{7F}" || press.characters == "\u{8}" {
                base = .delete
            } else if press.characters == " " {
                base = .space
            } else if let c = press.characters.first, press.characters.count == 1, Self.isPrintable(c) {
                base = .character(c)
            } else {
                return nil
            }
        }
        self.init(base: base, command: m.contains(.command), option: m.contains(.option),
                  shift: m.contains(.shift), control: m.contains(.control))
    }
}

extension AskCardState {
    /// Feeds a SwiftUI key press, animating whatever it changes. ⌘V pastes into the card's text.
    func handle(_ press: KeyPress, reduceMotion: Bool) -> KeyPress.Result {
        if press.modifiers == .command, press.characters.lowercased() == "v",
           let text = NSPasteboard.general.string(forType: .string), canType {
            withAnimation(AskStyle.motion(reduceMotion)) { insert(text) }
            return .handled
        }
        guard let key = AskKey(press) else { return .ignored }
        var result = AskKeyResult.ignored
        withAnimation(AskStyle.motion(reduceMotion)) { result = handle(key) }
        return result.consumed ? .handled : .ignored
    }

    /// Whether pasted text has somewhere to go.
    var canType: Bool {
        guard answer == nil else { return false }
        switch request.content {
        case .questions: return !isReview
        case .plan, .form: return true
        default: return false
        }
    }
}
