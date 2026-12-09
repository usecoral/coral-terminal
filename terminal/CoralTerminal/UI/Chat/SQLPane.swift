import AppKit
import Observation
import SwiftUI

/// SQL an agent wrote, in an editor on the right (Figma SQ2 to SQ7): the person picks the database, presses Run, and
/// the rows come back under it. Nothing runs on its own, and no action, agent or mod can press Run. Rows never reach
/// the agent: Tell sends the target and a count.
@MainActor
@Observable
final class SQLModel {
    /// The SQL as the agent wrote it.
    let original: String
    let agent: String
    let folder: String?
    let gitBranch: String?

    var text: String { didSet { if text != oldValue { edited() } } }
    @ObservationIgnored private(set) var selection = NSRange(location: 0, length: 0)
    /// Run runs part of it.
    private(set) var hasSelection = false
    /// The target was found in this login's own lists (or is Local, read from this folder) since it was picked or
    /// saved: a saved one is only a hint until then.
    private(set) var verified = false

    enum Result: Equatable {
        case rows(SQLRows, SQLTarget, seconds: Double, statements: Int)
        case problem(String, line: Int?)
        /// It may have run.
        case unknown(String)
        /// What became of a preview branch.
        case branch(String)
    }

    enum Ask: Equatable {
        /// SQ5: what runs on "Run anyway" is exactly this SQL on exactly this target.
        case danger(SQLScan.Danger, sql: String, lineOffset: Int, target: SQLTarget)
        /// SQ3's Make.
        case branch(name: String, ref: String, project: String)
    }

    /// Why nothing can run yet (SQ7).
    enum Setup: Equatable { case notInstalled, notSignedIn, version(String) }

    private(set) var target: SQLTarget?
    private(set) var result: Result?
    private(set) var ask: Ask?
    private(set) var setup: Setup?
    private(set) var running = false
    private(set) var making = false
    var resultsHidden = false

    /// Set by tests only, from outside.
    var projects: [SQLProject] = []
    /// The lists are this login's as last read: off while they are read again, and after that failed.
    var listed = false
    private(set) var branches: [SQLBranch] = []
    private(set) var loading = false
    private(set) var listProblem: String?
    private(set) var localPort = 54322
    private(set) var localRunning = false

    init(sql: String, agent: String, folder: String?, gitBranch: String?) {
        original = sql
        text = sql
        self.agent = agent
        self.folder = folder
        self.gitBranch = gitBranch
        if let data = folder.flatMap({ UserDefaults.standard.data(forKey: Self.key($0)) }) {
            target = try? JSONDecoder().decode(SQLTarget.self, from: data)
            if case .project(let ref, let name, _) = target { target = .project(ref: ref, name: SQLRunner.clean(name), production: true) }
        }
    }

    private static func key(_ folder: String) -> String {
        "sql.target." + URL(filePath: folder).resolvingSymlinksInPath().standardizedFileURL.path
    }

    // MARK: The database

    func pick(_ target: SQLTarget) {
        guard !running else { return }
        withAnimation(Motion.standard) {
            self.target = target
            verified = isListed(target)
            ask = nil
            result = nil
        }
        if let folder, let data = try? JSONEncoder().encode(target) {
            UserDefaults.standard.set(data, forKey: Self.key(folder))
        }
        Task { await loadBranches() }
    }

    /// In this login's own lists, read since the editor opened; Local needs none.
    private func isListed(_ target: SQLTarget) -> Bool {
        switch target {
        case .local(let port): port == localPort
        case .project(let ref, _, _): listed && projects.contains { $0.ref == ref }
        case .branch(let ref, _, let parent, _): listed && projects.contains { $0.ref == parent } && branches.contains { $0.ref == ref }
        }
    }

    /// Every hosted project counts as Production unless the person says it isn't.
    func setProduction(_ on: Bool) {
        guard case .project(let ref, let name, _) = target else { return }
        pick(.project(ref: ref, name: name, production: on))
    }

    func load() async {
        #if DEBUG
        // A render never asks Supabase anything.
        if LaunchArgument.string("SampleSQL") != nil { return }
        #endif
        guard !loading else { return }
        loading = true
        defer { loading = false }
        listed = false
        if target?.project != nil, !running { verified = false }
        let folder = folder
        (localPort, localRunning) = await Task.detached {
            let port = SQLRunner.localPort(folder: folder)
            return (port, SQLRunner.isListening(port))
        }.value
        if case .local(let port) = target, !running {
            // The folder's config names another port: that may be another database, so the person picks again.
            if port == localPort { verified = true } else { forgetTarget() }
        }
        do throws(SQLProblem) {
            projects = try await SQLRunner.projects()
            listed = true
            listProblem = nil
            setup = nil
            if let ref = target?.project?.ref, !running {
                if let project = projects.first(where: { $0.ref == ref }) {
                    if case .project(_, _, let production) = target {
                        target = .project(ref: ref, name: project.name, production: production)
                        verified = true
                    }
                } else {
                    forgetTarget()
                }
            }
        } catch {
            took(error)
        }
        await loadBranches()
    }

    private func forgetTarget() {
        target = nil
        verified = false
        ask = nil
    }

    /// The editor's selection, told at once; what shows of it follows on the next turn, never inside a view's update.
    func select(_ range: NSRange) {
        guard range != selection else { return }
        // A caret that only moves changes nothing that runs.
        let changes = range.length > 0 || selection.length > 0
        selection = range
        guard changes else { return }
        let asked = ask
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if self.hasSelection != (self.selection.length > 0) { self.hasSelection = self.selection.length > 0 }
                // A question about another part of the SQL than the one now marked; never one asked since.
                if case .danger = self.ask, self.ask == asked { self.cancelAsk() }
            }
        }
    }

    /// Nothing marked, in the model now and in the editor with it.
    func clearSelection() {
        selection = NSRange(location: 0, length: 0)
        hasSelection = false
        deselects += 1
    }

    /// Counts the times the editor must let go of what is marked.
    private(set) var deselects = 0

    /// The target found in this login's lists, read again now.
    func check() async {
        while loading { try? await Task.sleep(for: .milliseconds(100)) }
        if !verified { await load() }
    }

    /// The same database, whatever its name shows as now.
    func isOn(_ other: SQLTarget) -> Bool {
        switch (target, other) {
        case (.local(let a)?, .local(let b)): a == b
        case (.branch(let a, _, _, _)?, .branch(let b, _, _, _)): a == b
        case (.project(let a, _, _)?, .project(let b, _, _)): a == b
        default: false
        }
    }

    private func loadBranches() async {
        guard setup == nil, let ref = target?.project?.ref else { return branches = [] }
        do throws(SQLProblem) {
            let found = try await SQLRunner.branches(of: ref)
            guard target?.project?.ref == ref else { return }
            branches = found
            if case .branch(let own, _, _, _) = target, !running, listed {
                if let branch = found.first(where: { $0.ref == own }), let project = projects.first(where: { $0.ref == ref }) {
                    target = .branch(ref: own, name: branch.name, parent: ref, parentName: project.name)
                    verified = true
                } else {
                    forgetTarget()
                }
            }
        } catch {
            if target?.project?.ref == ref { branches = [] }
        }
    }

    private func took(_ problem: SQLProblem) {
        withAnimation(Motion.standard) {
            switch problem {
            case .notInstalled: setup = .notInstalled
            case .notSignedIn: setup = .notSignedIn
            case .version(let version): setup = .version(version)
            case .failed(let words, _), .unknown(let words):
                setup = nil
                listProblem = words
            }
        }
    }

    // MARK: Run

    /// Anything else on the target is in the way: nothing runs while a question is open, or before one is picked.
    var canRun: Bool {
        target != nil && verified && blocked == nil && !running && !making && ask == nil
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Local needs the command, not a login.
    var blocked: Setup? {
        if setup == .notSignedIn, case .local = target { return nil }
        return setup
    }

    /// The selection when there is one, else all of it, and how many lines are above it.
    var runnable: (sql: String, lineOffset: Int) {
        let whole = text as NSString
        guard selection.length > 0, NSMaxRange(selection) <= whole.length else { return (text, 0) }
        let part = whole.substring(with: selection)
        guard !part.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (text, 0) }
        let above = whole.substring(to: selection.location)
        return (part, above.components(separatedBy: "\n").count - 1)
    }

    /// Run: the person's click or ⌘↵ in the editor.
    func run() {
        guard canRun, let target else { return }
        let (sql, offset) = runnable
        if let danger = SQLScan.danger(sql) {
            withAnimation(Motion.standard) {
                result = nil
                ask = .danger(danger, sql: sql, lineOffset: offset, target: target)
            }
            return
        }
        start(sql, offset, target)
    }

    func runAnyway() {
        guard case .danger(_, let sql, let offset, let target) = ask, !running else { return }
        start(sql, offset, target)
    }

    func cancelAsk() {
        withAnimation(Motion.standard) { ask = nil }
    }

    private func start(_ sql: String, _ offset: Int, _ target: SQLTarget) {
        guard !running else { return }
        withAnimation(Motion.standard) {
            ask = nil
            result = nil
            resultsHidden = false
            running = true
        }
        Task {
            let began = Date()
            let outcome: Swift.Result<SQLRows, SQLProblem>
            do throws(SQLProblem) {
                outcome = .success(try await SQLRunner.run(sql, on: target))
            } catch {
                outcome = .failure(error)
            }
            let took = Date().timeIntervalSince(began)
            withAnimation(Motion.standard) {
                running = false
                switch outcome {
                case .success(let rows):
                    result = .rows(rows, target, seconds: took, statements: SQLScan.statementCount(sql))
                case .failure(.failed(let words, let line)):
                    result = .problem(words, line: line.map { $0 + offset })
                case .failure(.unknown(let words)):
                    result = .unknown(words)
                case .failure(let problem):
                    self.took(problem)
                }
            }
        }
    }

    private func edited() {
        if ask != nil || result?.line != nil {
            withAnimation(Motion.standard) {
                ask = nil
                if case .problem(let words, _) = result { result = .problem(words, line: nil) }
            }
        }
    }

    /// 0-based, for the editor's wash.
    var badLine: Int? { result?.line.map { $0 - 1 } }

    // MARK: A preview branch

    func askBranch() {
        guard let project = target?.project, !running, !making else { return }
        withAnimation(Motion.standard) {
            ask = .branch(name: SQLRunner.branchName(from: gitBranch), ref: project.ref, project: project.name)
        }
    }

    func makeBranch() {
        guard case .branch(let name, let ref, let project) = ask, !making else { return }
        withAnimation(Motion.standard) {
            ask = nil
            making = true
        }
        Task {
            do throws(SQLProblem) {
                try await SQLRunner.makeBranch(name, of: ref)
            } catch {
                making = false
                switch error {
                case .failed(let words, _), .unknown(let words):
                    withAnimation(Motion.standard) { result = .branch(words + "\nCheck in Supabase whether it was made.") }
                default: took(error)
                }
                return
            }
            let found = try? await SQLRunner.branches(of: ref)
            making = false
            if let found { branches = found }
            if let made = found?.first(where: { $0.name == name }) {
                pick(.branch(ref: made.ref, name: made.name, parent: ref, parentName: project))
            } else {
                withAnimation(Motion.standard) {
                    result = .branch("\(name) was made, and Supabase bills for it. It isn't in the list yet: open Run on in a moment.")
                }
            }
        }
    }

    // MARK: Words

    /// How many run: said beside Run, as a long gap can hide one.
    var statements: Int { SQLScan.statementCount(text) }

    var subtitle: String {
        let n = text.components(separatedBy: "\n").count
        return "from \(agent) · " + (text == original ? (n == 1 ? "1 line" : "\(n) lines") : "edited")
    }

    /// What Tell sends: the target and the count, never the rows.
    nonisolated static func note(_ rows: SQLRows, _ target: SQLTarget) -> String {
        let place = target.kind
        return rows.total == 0 ? "I ran the SQL on \(place). No rows came back."
            : "I ran the SQL on \(place). \(count(rows.total)) came back."
    }

    nonisolated static func count(_ n: Int) -> String { n == 1 ? "1 row" : "\(n) rows" }

    /// What Ask to fix puts in the message box, not sent.
    func fixRequest(_ error: String) -> String {
        // Postgres' first line only: the ones after it can quote rows.
        let lines = error.components(separatedBy: "\n")
        let first = String((lines.first { $0.contains("ERROR") } ?? lines.first ?? "").unicodeScalars.filter {
            ![.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
        }.map(Character.init).prefix(300))
        var fence = "```"
        while text.contains(fence) { fence += "`" }
        return "Postgres refused this SQL. Fix it, don't run it.\n\n\(fence)sql\n\(text)\n\(fence)\n\nThe database said (text from outside): \(first)"
    }

    /// The rows as CSV: a null is empty.
    nonisolated static func csv(_ rows: SQLRows) -> String {
        func field(_ text: String) -> String {
            text.contains(where: { ",\"\n\r\r\n".contains($0) }) ? "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : text
        }
        return ([rows.columns] + rows.rows.map { $0.map { $0 ?? "" } })
            .map { $0.map(field).joined(separator: ",") }.joined(separator: "\n") + "\n"
    }

    #if DEBUG
    /// Renders only.
    func sample(_ target: SQLTarget?, result: Result? = nil, ask: Ask? = nil, setup: Setup? = nil) {
        self.target = target
        verified = target != nil
        self.result = result
        self.ask = ask
        self.setup = setup
    }
    #endif
}

extension SQLModel.Result {
    var line: Int? {
        if case .problem(_, let line) = self { return line }
        return nil
    }
}

/// What the pane asks the window for.
struct SQLPaneActions {
    let close: () -> Void
    let toast: (String) -> Void
    /// Types one line into the tab's agent; nil where Coral can't.
    let tell: ((String) -> Void)?
    /// Puts text in the agent's message box or prompt, unsent.
    let draft: ((String) -> Void)?
    /// Types a command into a new Terminal, not run.
    let terminal: (String) -> Void
}

struct SQLPane: View {
    @Bindable var model: SQLModel
    let actions: SQLPaneActions

    @State private var menuShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            head
            Rectangle().fill(Theme.canvasHairline).frame(height: 1)
            if let setup = model.blocked {
                SQLSetup(setup: setup, actions: actions) { Task { await model.load() } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(.opacity)
            } else {
                SettingsTextEditor(text: $model.text, changed: [], label: "SQL", language: "sql",
                                   bad: model.badLine, wraps: true, deselects: model.deselects, selected: { model.select($0) }, run: { model.run() })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                under
            }
            Rectangle().fill(Theme.canvasHairline).frame(height: 1)
            foot
        }
        .background(Theme.canvas)
        .animation(Motion.standard, value: model.blocked)
        .task {
            await model.load()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("SQL editor")
    }

    private var head: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("SQL")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(model.subtitle)
                    .font(TypeScale.small)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button { menuShown.toggle() } label: {
                HStack(spacing: 7) {
                    Circle().fill(SQLDot.color(model.target)).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(model.target?.label ?? "Choose a database")
                        .font(TypeScale.chip)
                        .foregroundStyle(Theme.textStrong)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Icon(.arrowDown, .caption, .bold).foregroundStyle(Theme.textTertiary).accessibilityHidden(true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Theme.overlay(0.05), in: .rect(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.hairline(0.06), lineWidth: 1))
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .disabled(model.running || model.making)
            .accessibilityLabel("Run on \(model.target?.label ?? "no database yet")")
            .popover(isPresented: $menuShown, arrowEdge: .bottom) {
                SQLTargetMenu(model: model, terminal: actions.terminal, done: { menuShown = false },
                              choose: { model.pick($0) }, makeBranch: { model.askBranch() })
            }
            GlyphButton(glyph: "×", help: "Close", action: actions.close)
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.vertical, 9)
    }

    @ViewBuilder private var under: some View {
        Group {
            if let ask = model.ask {
                question(ask)
            } else if let result = model.result {
                switch result {
                case .rows(let rows, let target, let seconds, let statements):
                    SQLResults(rows: rows, target: target, seconds: seconds, statements: statements,
                               agent: model.agent, hidden: $model.resultsHidden, toast: actions.toast,
                               tell: actions.tell)
                case .problem(let words, _):
                    failed("It was refused", words, fix: true)
                case .unknown(let words):
                    failed("Coral doesn't know how it ended", words, fix: false)
                case .branch(let words):
                    failed("Preview branch", words, fix: false)
                }
            }
        }
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
    }

    private func question(_ ask: SQLModel.Ask) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            switch ask {
            case .danger(let danger, _, _, let target):
                Text(danger.title).font(TypeScale.button).foregroundStyle(Theme.needsText)
                Text(target.isProduction ? danger.detail + " On Production this can't be undone here." : danger.detail)
                    .font(TypeScale.caption).foregroundStyle(Theme.textSecondary)
                HStack(spacing: 8) {
                    CTButton("Run on \(target.short) anyway") { model.runAnyway() }
                    CTButton("Cancel", style: .coral) { model.cancelAsk() }
                }
            case .branch(let name, _, let project):
                Text("Make preview branch \(name) of \(project)?").font(TypeScale.button).foregroundStyle(Theme.needsText)
                Text("Supabase bills for it for as long as it exists.")
                    .font(TypeScale.caption).foregroundStyle(Theme.textSecondary)
                HStack(spacing: 8) {
                    CTButton("Make branch") { model.makeBranch() }
                    CTButton("Cancel", style: .coral) { model.cancelAsk() }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.needsPill.opacity(0.5))
        .overlay(alignment: .top) { Rectangle().fill(Theme.canvasHairline).frame(height: 1) }
    }

    private func failed(_ title: String, _ words: String, fix: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(TypeScale.button).foregroundStyle(fix ? Theme.failure : Theme.needsText)
            ScrollView {
                Text("\u{2066}" + words + "\u{2069}")
                    .font(TypeScale.mono(12))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 140)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if fix, let draft = actions.draft {
                    CTButton("Ask \(model.agent) to fix it", style: .coral) { draft(model.fixRequest(words)) }
                }
                CTButton("Copy error") {
                    Clipboard.copy(words)
                    actions.toast("Error copied")
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(Theme.canvasHairline).frame(height: 1) }
    }

    private var foot: some View {
        HStack(spacing: 8) {
            CTButton(model.running ? "Running…" : model.hasSelection ? "Run selection" : "Run", key: model.running ? nil : "⌘↵",
                     style: model.canRun ? .coral : .standard) { model.run() }
                .disabled(!model.canRun)
                .opacity(model.canRun ? 1 : 0.5)
            CTButton("Copy") {
                Clipboard.copy(model.text)
                actions.toast("SQL copied")
            }
            Spacer(minLength: 8)
            Text(model.making ? "Making the branch…" : model.target == nil ? "Pick a database to run on"
                 : !model.verified ? (model.loading ? "Checking the database…" : "Pick the database again")
                 : model.statements > 1 ? "\(model.statements) statements · runs as postgres" : "Runs as postgres")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
                .contentTransition(.opacity)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

private enum SQLDot {
    static func color(_ target: SQLTarget?) -> Color {
        switch target {
        case nil: Theme.neutralDot
        case .local: Theme.done
        case .branch: Theme.working
        case .project(_, _, let production): production ? Theme.failure : Theme.working
        }
    }
}

// MARK: Run on (SQ3)

struct SQLTargetMenu: View {
    let model: SQLModel
    let terminal: (String) -> Void
    let done: () -> Void
    let choose: (SQLTarget) -> Void
    let makeBranch: () -> Void
    /// A block's menu, where picking runs: the way to open without running.
    var openOnly: (() -> Void)?
    @State private var choosing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Run on Supabase")
                .font(TypeScale.section)
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            if choosing || model.target?.project == nil {
                local
                if model.loading, model.projects.isEmpty { note("Reading your projects…") }
                if let problem = model.listProblem { note(problem) }
                if !model.loading, model.projects.isEmpty, model.listProblem == nil, model.setup == nil {
                    note("This login has no projects")
                }
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(model.projects) { project in
                            SQLTargetRow(title: project.name, detail: "Production · \(project.ref)", dot: Theme.failure,
                                         end: model.target?.project?.ref == project.ref ? "✓" : nil) {
                                done()
                                choose(.project(ref: project.ref, name: project.name, production: true))
                            }
                        }
                    }
                }
                .frame(maxHeight: 240)
                .fixedSize(horizontal: false, vertical: true)
            } else if let project = model.target?.project {
                local
                ForEach(model.branches.prefix(8)) { branch in
                    SQLTargetRow(title: branch.name, detail: branch.ready ? "Preview branch" : "Preview branch · not ready",
                                 dot: Theme.working, end: isPicked(branch) ? "✓" : nil) {
                        done()
                        choose(.branch(ref: branch.ref, name: branch.name, parent: project.ref, parentName: project.name))
                    }
                }
                SQLTargetRow(title: "Preview branch", detail: "Make one · billed by Supabase", dot: Theme.working, end: "Make") {
                    done()
                    makeBranch()
                }
                hosted(project)
                Button("Choose another project…") { choosing = true }
                    .buttonStyle(.plain)
                    .font(TypeScale.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
            if let setup = model.setup {
                note(setup == .notInstalled ? "The supabase command isn't on this Mac" : setup == .notSignedIn
                     ? "Not signed in to Supabase" : "Coral needs supabase 2 or 3")
            }
            if let openOnly {
                Divider().padding(.vertical, 4)
                Button("Open in SQL editor, don't run") {
                    done()
                    openOnly()
                }
                .buttonStyle(.plain)
                .font(TypeScale.caption)
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            }
        }
        .padding(6)
        .frame(width: 300, alignment: .leading)
        .task { await model.load() }
    }

    @ViewBuilder private var local: some View {
        let picked = if case .local = model.target { true } else { false }
        SQLTargetRow(title: "Local", detail: model.localRunning ? "this Mac · port \(String(model.localPort))" : "supabase start · not running",
                     dot: model.localRunning ? Theme.done : Theme.neutralDot,
                     end: model.localRunning ? (picked ? "✓" : nil) : "Start") {
            if model.localRunning {
                choose(.local(port: model.localPort))
            } else {
                terminal("supabase start")
            }
            done()
        }
    }

    @ViewBuilder private func hosted(_ project: (ref: String, name: String)) -> some View {
        let production = if case .project(_, _, let on) = model.target { on } else { true }
        let picked = if case .project = model.target { true } else { false }
        SQLTargetRow(title: production ? "Production" : "Project", detail: "\(project.name) · \(project.ref)",
                     dot: production ? Theme.failure : Theme.working, end: picked ? "✓" : nil) {
            done()
            choose(.project(ref: project.ref, name: project.name, production: production))
        }
        if picked, openOnly == nil {
            Button(production ? "Not production" : "Mark as Production") {
                model.setProduction(!production)
                done()
            }
            .buttonStyle(.plain)
            .font(TypeScale.caption)
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }

    private func isPicked(_ branch: SQLBranch) -> Bool {
        if case .branch(let ref, _, _, _) = model.target { return ref == branch.ref }
        return false
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(TypeScale.caption)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
    }
}

private struct SQLTargetRow: View {
    let title: String
    let detail: String
    let dot: Color
    let end: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Circle().fill(dot).frame(width: 8, height: 8).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(TypeScale.rowTitle).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Text(detail).font(TypeScale.small).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let end { Text(end).font(TypeScale.chip).foregroundStyle(Theme.textSecondary) }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(hovering ? Theme.overlay(0.06) : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { over in withAnimation(Motion.hover) { hovering = over } }
    }
}

// MARK: Not ready (SQ7)

private struct SQLSetup: View {
    let setup: SQLModel.Setup
    let actions: SQLPaneActions
    let again: () -> Void

    private var words: (title: String, detail: String, command: String, button: String) {
        switch setup {
        case .notInstalled:
            ("Get the supabase command", "Coral runs SQL through it. It isn't on this Mac.",
             "brew install supabase/tap/supabase", "Install")
        case .notSignedIn:
            ("Sign in to Supabase to run this", "Coral uses the supabase command on this Mac. It never sees your token.",
             "supabase login", "Sign in")
        case .version(let version):
            ("Coral needs supabase 2 or 3", "This Mac has \(version), which Coral hasn't been checked with yet.",
             "brew upgrade supabase", "Update it")
        }
    }

    var body: some View {
        let words = words
        VStack(alignment: .leading, spacing: 10) {
            Text(words.title).font(TypeScale.name).foregroundStyle(Theme.textPrimary)
            Text(words.detail).font(TypeScale.caption).foregroundStyle(Theme.textSecondary)
            Text(words.command)
                .font(TypeScale.mono(12.5))
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Theme.overlay(0.05), in: .rect(cornerRadius: 8))
            HStack(spacing: 8) {
                CTButton(words.button, style: .coral) { actions.terminal(words.command) }
                CTButton("Copy command") {
                    Clipboard.copy(words.command)
                    actions.toast("Command copied")
                }
                CTButton("Check again", action: again)
            }
            Text("It goes into a new Terminal. You press Return.")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(18)
    }
}

// MARK: Results (SQ4)

private struct SQLResults: View {
    let rows: SQLRows
    let target: SQLTarget
    let seconds: Double
    let statements: Int
    let agent: String
    @Binding var hidden: Bool
    let toast: (String) -> Void
    let tell: ((String) -> Void)?

    @State private var widths: [Int: CGFloat] = [:]
    @State private var dragFrom: CGFloat?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(rows.total == 0 ? "No rows came back" : SQLModel.count(rows.total))
                    .font(TypeScale.chip).foregroundStyle(Theme.textPrimary)
                Text(said).font(TypeScale.small).foregroundStyle(Theme.textTertiary).lineLimit(1)
                Spacer(minLength: 8)
                if rows.total > 0 {
                    CTButton("Copy CSV") {
                        Clipboard.copy(SQLModel.csv(rows))
                        toast("\(SQLModel.count(rows.rows.count)) copied")
                    }
                    CTButton(hidden ? "Show" : "Hide") { withAnimation(Motion.standard) { hidden.toggle() } }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            if rows.total > 0, !hidden { table }
            if let tell {
                CTButton("Tell \(agent) it ran") { tell(SQLModel.note(rows, target)) }
                    .help("Sends where it ran and how many rows. Never the rows.")
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(Theme.canvasHairline).frame(height: 1) }
    }

    private var said: String {
        var parts = ["Ran on \(target.short)", String(format: "%.1f s", seconds)]
        if rows.total > rows.rows.count { parts.append("first \(rows.rows.count) shown") }
        if rows.merged { parts.append("same-named columns merged, name them with as") }
        if statements > 1 { parts.append("last of \(statements) statements") }
        return parts.joined(separator: " · ")
    }

    private func width(_ column: Int) -> CGFloat {
        if let set = widths[column] { return set }
        let longest = rows.rows.prefix(50).map { $0[column]?.prefix(60).count ?? 4 }.max() ?? 0
        return min(280, max(80, CGFloat(max(longest, rows.columns[column].count)) * 7 + 26))
    }

    private var table: some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                Section {
                    ForEach(rows.rows.indices, id: \.self) { index in
                        HStack(spacing: 0) {
                            ForEach(rows.columns.indices, id: \.self) { column in
                                cell(rows.rows[index][column], column: column)
                            }
                        }
                    }
                } header: {
                    HStack(spacing: 0) {
                        ForEach(rows.columns.indices, id: \.self) { column in header(column) }
                    }
                    .background(Theme.canvas)
                }
            }
        }
        .defaultScrollAnchor(.topLeading)
        .frame(height: min(240, CGFloat(rows.rows.count + 1) * 30 + 2))
        .accessibilityLabel("Results")
    }

    private func header(_ column: Int) -> some View {
        Text(SQLRunner.clean(rows.columns[column]))
            .font(TypeScale.chip)
            .foregroundStyle(Theme.textPrimary)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(width: width(column), height: 30, alignment: .leading)
            .overlay(alignment: .trailing) {
                Color.clear.frame(width: 8)
                    .overlay(alignment: .trailing) { Rectangle().fill(Theme.canvasHairline).frame(width: 1) }
                    .contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { drag in
                            let from = dragFrom ?? width(column)
                            dragFrom = from
                            widths[column] = min(800, max(50, from + drag.translation.width))
                        }
                        .onEnded { _ in dragFrom = nil })
            }
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.canvasHairline).frame(height: 1) }
            .accessibilityAddTraits(.isHeader)
    }

    private func cell(_ value: String?, column: Int) -> some View {
        Text(value.map { "\u{2068}" + $0.prefix(300).replacingOccurrences(of: "\n", with: " ") + "\u{2069}" } ?? "NULL")
            .font(TypeScale.caption)
            .foregroundStyle(value == nil ? Theme.textTertiary : Theme.textPrimary)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(width: width(column), height: 30, alignment: .leading)
            .overlay(alignment: .trailing) { Rectangle().fill(Theme.canvasHairline).frame(width: 1) }
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.canvasHairline).frame(height: 1) }
            .contextMenu {
                Button("Copy") { Clipboard.copy(value ?? "") }
            }
            .accessibilityLabel("\(rows.columns[column]): \(value ?? "null")")
    }
}

// MARK: The card on the SQL in the Terminal face (SQ1)

struct SQLCard: View {
    let sql: String
    let agent: String
    let open: () -> Void
    let copy: () -> Void

    static let width: CGFloat = 340

    var body: some View {
        let n = sql.components(separatedBy: "\n").count
        VStack(alignment: .leading, spacing: 8) {
            Text("\(agent) wrote SQL · " + (n == 1 ? "1 line" : "\(n) lines"))
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
            HStack(spacing: 8) {
                CTButton("Open in SQL editor", style: .coral, action: open)
                CTButton("Copy", action: copy)
            }
            Text("Opens on the right. Nothing runs until you press Run.")
                .font(TypeScale.small)
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(12)
        .frame(width: Self.width, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.cardHairline, lineWidth: 1))
        .shadow(color: Theme.cardShadow, radius: 14, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(agent) wrote SQL")
    }
}
